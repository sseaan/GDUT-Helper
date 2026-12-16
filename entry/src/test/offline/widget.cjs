'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const { createLoader } = require('./harness.cjs');

function deferred() {
  let resolve;
  const promise = new Promise((res) => { resolve = res; });
  return { promise, resolve };
}

async function waitFor(predicate) {
  for (let i = 0; i < 100; i++) {
    if (predicate()) {
      return;
    }
    await new Promise((resolve) => setImmediate(resolve));
  }
  throw new Error('等待条件超时');
}

function createFileIo() {
  const files = new Map();
  const handles = new Map();
  let nextFd = 1;
  const io = {
    files,
    writes: 0,
    renames: 0,
    renameCalls: 0,
    failWriteOnce: false,
    failRenameOnce: false,
    onWrite: null,
    OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 },
    accessSync(uri) {
      return files.has(uri);
    },
    readTextSync(uri) {
      return files.has(uri) ? files.get(uri) : '';
    },
    openSync(uri, mode) {
      const fd = nextFd++;
      handles.set(fd, { uri });
      if (!files.has(uri) || (mode & io.OpenMode.TRUNC) !== 0) {
        files.set(uri, '');
      }
      return { fd, path: uri };
    },
    writeSync(target, value) {
      if (io.failWriteOnce) {
        io.failWriteOnce = false;
        throw new Error('simulated write failure');
      }
      const fd = typeof target === 'number' ? target : target.fd;
      const handle = handles.get(fd);
      if (!handle) {
        throw new Error('invalid fd');
      }
      const text = String(value);
      files.set(handle.uri, text);
      io.writes++;
      if (io.onWrite !== null) {
        const hook = io.onWrite;
        io.onWrite = null;
        hook(handle.uri);
      }
      return Buffer.byteLength(text, 'utf8');
    },
    closeSync(target) {
      const fd = typeof target === 'number' ? target : target.fd;
      handles.delete(fd);
    },
    unlinkSync(uri) {
      files.delete(uri);
    },
    renameSync(from, to) {
      io.renameCalls++;
      if (io.failRenameOnce) {
        io.failRenameOnce = false;
        throw new Error('simulated rename failure');
      }
      if (!files.has(from)) {
        throw new Error('missing temp file');
      }
      files.set(to, files.get(from));
      files.delete(from);
      io.renames++;
    },
    statSync(uri) {
      return { size: Buffer.byteLength(files.get(uri) || '', 'utf8') };
    }
  };
  return io;
}

function createEnv() {
  const loader = createLoader();
  const io = createFileIo();
  const context = { filesDir: `/data/widget-test-${Math.random().toString(16).slice(2)}` };
  const state = {
    semester: {
      id: 'sem-1',
      name: '2026秋',
      startDate: '2026-08-31',
      totalWeeks: 20,
      termCode: '202601',
      isCurrent: true,
      createdAt: 1,
      updatedAt: 1
    },
    courses: [],
    exceptions: [],
    events: [],
    calls: {
      getCurrentSemester: 0,
      listCourses: 0,
      listExceptions: 0,
      listEvents: 0
    },
    gates: {
      getCurrentSemester: null,
      listCourses: null,
      listExceptions: null
    }
  };
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.CoreFileKit', { fileIo: io });
  const repository = {
    async getCurrentSemester() {
      state.calls.getCurrentSemester++;
      const gate = state.gates.getCurrentSemester;
      state.gates.getCurrentSemester = null;
      if (gate !== null) {
        await gate;
      }
      return state.semester;
    },
    async listCourses() {
      state.calls.listCourses++;
      const gate = state.gates.listCourses;
      state.gates.listCourses = null;
      if (gate !== null) {
        await gate;
      }
      return state.courses;
    },
    async listExceptions() {
      state.calls.listExceptions++;
      const gate = state.gates.listExceptions;
      state.gates.listExceptions = null;
      if (gate !== null) {
        await gate;
      }
      return state.exceptions;
    },
    async listEvents() {
      state.calls.listEvents++;
      return state.events;
    }
  };
  loader.mock('data/TimetableRepository', { TimetableRepository: repository });
  const module = loader.load('services/widget/WidgetSnapshotService');
  return {
    loader,
    io,
    context,
    state,
    repository,
    service: module.WidgetSnapshotService
  };
}

async function withNow(ms, run) {
  const RealDate = global.Date;
  class FixedDate extends RealDate {
    constructor(...args) {
      if (args.length === 0) {
        super(ms);
      } else {
        super(...args);
      }
    }
    static now() {
      return ms;
    }
  }
  global.Date = FixedDate;
  try {
    return await run();
  } finally {
    global.Date = RealDate;
  }
}

function localMs(year, monthIndex, day, hour, minute) {
  return new Date(year, monthIndex, day, hour, minute, 0, 0).getTime();
}

function makeCourse(overrides) {
  return {
    id: 'course-1',
    semesterId: 'sem-1',
    name: '高等数学',
    teacher: '张老师',
    room: 'A101',
    weekday: 7,
    startPeriod: 1,
    endPeriod: 2,
    weeks: [1],
    colorKey: 0,
    content: '',
    note: '',
    source: 'MANUAL',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function tmpFiles(io) {
  return Array.from(io.files.keys()).filter((key) => key.endsWith('.tmp'));
}

const tests = [
  ['卡片快照：周日字段、按周展开课程表与下一节，不查询事件', async () => {
    const env = createEnv();
    const now = localMs(2026, 8, 6, 18, 0);
    env.state.courses = [
      makeCourse({ id: 'c1', name: '高等数学', weekday: 7, startPeriod: 1, endPeriod: 2, room: 'A101' }),
      makeCourse({ id: 'c2', name: '大学物理', weekday: 7, startPeriod: 5, endPeriod: 6, room: 'B202' }),
      makeCourse({
        id: 'c3', name: '线性代数', weekday: 1, startPeriod: 1, endPeriod: 2, room: 'A101'
      }),
      makeCourse({
        id: 'c4', name: '大学英语', weekday: 1, startPeriod: 3, endPeriod: 4, room: 'E505'
      }),
      makeCourse({
        id: 'c5', name: '离散数学', weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [2],
        room: 'D404'
      })
    ];
    env.state.exceptions = [{
      id: 'ex-1', courseId: 'c3', week: 1, type: 'RESCHEDULE',
      newWeekday: 7, newStartPeriod: 7, newEndPeriod: 8, newRoom: 'C303',
      note: '', source: 'MANUAL', createdAt: 1, updatedAt: 1
    }];
    env.state.events = [{
      id: 'event-1', semesterId: 'sem-1', title: '今日考试',
      startTime: now, endTime: now + 3600000, allDay: false, location: '考场',
      note: '', category: 'EXAM', source: 'MANUAL', externalId: '',
      createdAt: 1, updatedAt: 1
    }];

    await withNow(now, async () => {
      await env.service.write(env.context);
    });

    assert.deepEqual(env.state.calls, {
      getCurrentSemester: 1,
      listCourses: 1,
      listExceptions: 1,
      listEvents: 0
    });
    const snapshot = env.service.read(env.context);
    assert.ok(snapshot !== null);
    assert.equal(snapshot.date, '9月6日');
    assert.equal(snapshot.weekday, '周日');
    assert.equal(snapshot.week, '第 1 周');
    assert.equal(snapshot.updatedAt, '18:00');
    assert.deepEqual(snapshot.courses, [
      { time: '08:30', name: '高等数学', room: 'A101' },
      { time: '13:50', name: '大学物理', room: 'B202' },
      { time: '15:30', name: '线性代数', room: 'C303' }
    ]);
    assert.deepEqual(snapshot.next, {
      time: '08:30',
      name: '周一 离散数学',
      room: 'D404'
    });
    assert.equal(snapshot.weekDays.length, 7);
    assert.deepEqual(snapshot.weekDays.map((day) => day.label), ['一', '二', '三', '四', '五', '六', '日']);
    assert.deepEqual(snapshot.weekDays[0].courses, [
      { time: '10:25', name: '大学英语', room: 'E505' }
    ]);
    for (let i = 1; i < 6; i++) {
      assert.deepEqual(snapshot.weekDays[i].courses, []);
    }
    assert.deepEqual(snapshot.weekDays[6].courses, snapshot.courses);
    assert.equal(env.io.renames, 1);
    assert.deepEqual(tmpFiles(env.io), []);
  }],

  ['卡片预载：复用今日页数据零查库，今日未完课程为下一节，空学期可用', async () => {
    const env = createEnv();
    const now = localMs(2026, 8, 6, 9, 0);
    const semester = env.state.semester;
    const courses = [
      makeCourse({ id: 'a', name: '高等数学', weekday: 7, startPeriod: 1, endPeriod: 2 }),
      makeCourse({ id: 'b', name: '大学物理', weekday: 7, startPeriod: 3, endPeriod: 4, room: 'B202' })
    ];
    env.repository.getCurrentSemester = async () => {
      env.state.calls.getCurrentSemester++;
      throw new Error('不应查询学期');
    };
    env.repository.listCourses = async () => {
      env.state.calls.listCourses++;
      throw new Error('不应查询课程');
    };
    env.repository.listExceptions = async () => {
      env.state.calls.listExceptions++;
      throw new Error('不应查询例外');
    };
    env.repository.listEvents = async () => {
      env.state.calls.listEvents++;
      throw new Error('不应查询事件');
    };

    await withNow(now, async () => {
      await env.service.write(env.context, semester, courses, []);
      const snapshot = env.service.read(env.context);
      assert.ok(snapshot !== null);
      assert.equal(snapshot.weekday, '周日');
      assert.deepEqual(snapshot.courses, [
        { time: '08:30', name: '高等数学', room: 'A101' },
        { time: '10:25', name: '大学物理', room: 'B202' }
      ]);
      assert.deepEqual(snapshot.next, {
        time: '08:30',
        name: '高等数学',
        room: 'A101'
      });
      assert.deepEqual(env.state.calls, {
        getCurrentSemester: 0,
        listCourses: 0,
        listExceptions: 0,
        listEvents: 0
      });

      env.service.clear(env.context);
      assert.equal(env.service.read(env.context), null);
      await env.service.write(env.context, null, [], []);
      const empty = env.service.read(env.context);
      assert.ok(empty !== null);
      assert.equal(empty.weekday, '周日');
      assert.equal(empty.week, '未设置学期');
      assert.equal(empty.next.name, '暂无课程');
      assert.deepEqual(empty.weekDays, []);
      assert.deepEqual(env.state.calls, {
        getCurrentSemester: 0,
        listCourses: 0,
        listExceptions: 0,
        listEvents: 0
      });
    });
  }],

  ['卡片查询：并发写入合并为一次查库与一次原子落盘', async () => {
    const env = createEnv();
    const now = localMs(2026, 8, 6, 18, 0);
    env.state.courses = [
      makeCourse({ id: 'c1', name: '高等数学', weekday: 7, startPeriod: 1, endPeriod: 2 })
    ];
    const gate = deferred();
    env.state.gates.listCourses = gate.promise;

    await withNow(now, async () => {
      const first = env.service.write(env.context);
      const second = env.service.write(env.context);
      const third = env.service.write(env.context);
      await waitFor(() => env.state.calls.listCourses === 1);
      gate.resolve();
      await Promise.all([first, second, third]);
    });

    assert.deepEqual(env.state.calls, {
      getCurrentSemester: 1,
      listCourses: 1,
      listExceptions: 1,
      listEvents: 0
    });
    assert.equal(env.io.writes, 1);
    assert.equal(env.io.renames, 1);
    const snapshot = env.service.read(env.context);
    assert.ok(snapshot !== null);
    assert.equal(snapshot.courses.length, 1);
    assert.equal(snapshot.courses[0].name, '高等数学');
    assert.deepEqual(tmpFiles(env.io), []);
  }],

  ['卡片落盘：临时文件原子替换，替换失败保留旧快照并清理临时文件', async () => {
    const env = createEnv();
    const now = localMs(2026, 8, 6, 18, 0);
    const semester = env.state.semester;
    const oldCourses = [
      makeCourse({ id: 'old', name: '旧课程', weekday: 7, startPeriod: 1, endPeriod: 2 })
    ];
    const newCourses = [
      makeCourse({ id: 'new', name: '新课程', weekday: 7, startPeriod: 3, endPeriod: 4, room: 'B202' })
    ];

    await withNow(now, async () => {
      await env.service.write(env.context, semester, oldCourses, []);
      const oldText = env.io.files.get(env.service.path(env.context));
      assert.ok(typeof oldText === 'string' && oldText.length > 0);

      env.io.failRenameOnce = true;
      const renameCallsBefore = env.io.renameCalls;
      await env.service.write(env.context, semester, newCourses, []);
      assert.ok(env.io.renameCalls > renameCallsBefore);
      assert.equal(env.io.files.get(env.service.path(env.context)), oldText);
      assert.deepEqual(tmpFiles(env.io), []);

      env.io.failWriteOnce = true;
      await env.service.write(env.context, semester, newCourses, []);
      assert.equal(env.io.files.get(env.service.path(env.context)), oldText);
      assert.deepEqual(tmpFiles(env.io), []);

      await env.service.write(env.context, semester, newCourses, []);
      const snapshot = env.service.read(env.context);
      assert.ok(snapshot !== null);
      assert.equal(snapshot.courses[0].name, '新课程');
      assert.equal(snapshot.courses[0].time, '10:25');
      assert.deepEqual(tmpFiles(env.io), []);
    });
  }],

  ['卡片并发：新结果不被旧请求覆盖，清空后旧请求不复活且新写入保留', async () => {
    const env = createEnv();
    const now = localMs(2026, 8, 6, 18, 0);
    const semester = env.state.semester;
    const oldCourses = [
      makeCourse({ id: 'old', name: '旧课程', weekday: 7, startPeriod: 1, endPeriod: 2 })
    ];
    const newCourses = [
      makeCourse({ id: 'new', name: '新课程', weekday: 7, startPeriod: 3, endPeriod: 4, room: 'B202' })
    ];

    await withNow(now, async () => {
      const exceptionsGate = deferred();
      env.state.courses = oldCourses;
      env.state.gates.listExceptions = exceptionsGate.promise;
      const oldWrite = env.service.write(env.context);
      await waitFor(() => env.state.calls.listExceptions === 1);
      const newWrite = env.service.write(env.context, semester, newCourses, []);
      exceptionsGate.resolve();
      await Promise.all([oldWrite, newWrite]);

      let snapshot = env.service.read(env.context);
      assert.ok(snapshot !== null);
      assert.equal(snapshot.courses[0].name, '新课程');
      assert.equal(env.state.calls.listCourses, 1);
      assert.equal(env.io.writes, 1);
      assert.equal(env.io.renames, 1);

      env.service.clear(env.context);
      assert.equal(env.service.read(env.context), null);
      assert.equal(env.io.files.has(env.service.path(env.context)), false);

      const coursesGate = deferred();
      env.state.courses = oldCourses;
      env.state.gates.listCourses = coursesGate.promise;
      const oldAfterClear = env.service.write(env.context);
      await waitFor(() => env.state.calls.listCourses === 2);
      env.service.clear(env.context);
      assert.equal(env.service.read(env.context), null);
      await env.service.write(env.context, semester, newCourses, []);
      snapshot = env.service.read(env.context);
      assert.ok(snapshot !== null);
      assert.equal(snapshot.courses[0].name, '新课程');
      coursesGate.resolve();
      await oldAfterClear;
      snapshot = env.service.read(env.context);
      assert.ok(snapshot !== null);
      assert.equal(snapshot.courses[0].name, '新课程');
      assert.deepEqual(tmpFiles(env.io), []);

      env.service.clear(env.context);
      env.io.onWrite = () => env.service.clear(env.context);
      await env.service.write(env.context, semester, newCourses, []);
      assert.equal(env.service.read(env.context), null);
      assert.deepEqual(tmpFiles(env.io), []);
    });
  }]
];

module.exports = { tests };

if (require.main === module) {
  (async () => {
    const filters = process.argv.slice(2);
    const selected = filters.length === 0
      ? tests
      : tests.filter(([name]) => filters.some((filter) => name.includes(filter)));
    let failed = 0;
    for (const [name, run] of selected) {
      try {
        await Promise.race([
          run(),
          new Promise((resolve, reject) => {
            setTimeout(() => reject(new Error('测试超时（5000ms）')), 5000);
          })
        ]);
        console.log(`PASS  ${name}`);
      } catch (error) {
        failed++;
        console.log(`FAIL  ${name}`);
        console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 6).join('\n      ') : error}`);
      }
    }
    console.log(`\n${selected.length - failed} passed, ${failed} failed`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  })();
}
