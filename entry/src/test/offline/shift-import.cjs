'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  MAIN_ETS,
  createLoader,
  createUtilKit
} = require('./harness.cjs');

const LOGIC_LOADER = createLoader();
const Logic = LOGIC_LOADER.load('services/workstudy/ShiftImportLogic');
const Engine = LOGIC_LOADER.load('domain/timetable/TimetableEngine');

function makeSemester(overrides) {
  return {
    id: 'sem-1',
    name: '2026-2027 第一学期',
    startDate: '2026-09-07',
    totalWeeks: 18,
    termCode: '202601',
    isCurrent: true,
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function makeCourse(overrides) {
  return {
    id: 'existing-1',
    semesterId: 'sem-1',
    name: '已有课程',
    teacher: '王老师',
    room: '教 101',
    weekday: 1,
    startPeriod: 1,
    endPeriod: 2,
    weeks: [1, 2, 3],
    colorKey: 0,
    content: '',
    note: '',
    source: 'IMPORT',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function cloneCourse(course) {
  return { ...course, weeks: course.weeks.slice() };
}

function cloneSemester(semester) {
  return { ...semester };
}

function trimSlash(value) {
  const text = String(value);
  return text.length > 1 && text.endsWith('/') ? text.slice(0, -1) : text;
}

function parentOf(value) {
  const text = trimSlash(value);
  const index = text.lastIndexOf('/');
  return index <= 0 ? '/' : text.slice(0, index);
}

function createPlatform() {
  const files = new Map();
  const dirs = new Set(['/']);
  const handles = new Map();
  const events = [];
  const rmdirCalls = [];
  let nextFd = 1;
  function ensureDir(path) {
    let current = trimSlash(path);
    while (current.length > 0 && !dirs.has(current)) {
      dirs.add(current);
      const parent = parentOf(current);
      if (parent === current) break;
      current = parent;
    }
  }
  function putFile(path, content) {
    const key = trimSlash(path);
    ensureDir(parentOf(key));
    const data = Buffer.isBuffer(content) ? Buffer.from(content) : Buffer.from(String(content), 'utf8');
    files.set(key, data);
  }
  function resolvePath(value) {
    if (typeof value === 'number' || (value && typeof value.fd === 'number')) {
      const handle = handles.get(typeof value === 'number' ? value : value.fd);
      return handle ? handle.path : null;
    }
    return trimSlash(value);
  }
  function deleteTree(path) {
    const key = trimSlash(path);
    for (const file of Array.from(files.keys())) {
      if (file === key || file.startsWith(`${key}/`)) files.delete(file);
    }
    for (const dir of Array.from(dirs)) {
      if (dir === key || dir.startsWith(`${key}/`)) dirs.delete(dir);
    }
  }
  const OpenMode = { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 };
  const fileIo = {
    OpenMode,
    openSync(path, mode) {
      events.push({ type: 'open', path });
      const key = trimSlash(path);
      const flags = mode || 0;
      const writable = (flags & OpenMode.WRITE_ONLY) !== 0;
      if (!writable && !files.has(key)) throw new Error(`文件不存在：${path}`);
      if (writable && (!files.has(key) || (flags & OpenMode.TRUNC) !== 0)) putFile(key, '');
      const fd = nextFd++;
      handles.set(fd, { path: key });
      return { fd, path: key };
    },
    closeSync(file) {
      const fd = typeof file === 'number' ? file : file.fd;
      events.push({ type: 'close', path: String(fd) });
      handles.delete(fd);
    },
    statSync(path) {
      events.push({ type: 'stat', path });
      const key = trimSlash(path);
      if (files.has(key)) return { size: files.get(key).length };
      if (dirs.has(key)) return { size: 0 };
      throw new Error(`文件不存在：${path}`);
    },
    readSync(fd, buffer) {
      const handle = handles.get(typeof fd === 'number' ? fd : fd.fd);
      if (!handle || !files.has(handle.path)) throw new Error('无效句柄');
      const data = files.get(handle.path);
      const target = new Uint8Array(buffer);
      const count = Math.min(data.length, target.length);
      target.set(data.subarray(0, count));
      return count;
    },
    writeSync(fd, text) {
      const handle = handles.get(typeof fd === 'number' ? fd : fd.fd);
      if (!handle) throw new Error('无效句柄');
      const data = Buffer.isBuffer(text) ? Buffer.from(text) : Buffer.from(String(text), 'utf8');
      putFile(handle.path, data);
      return data.length;
    },
    copyFileSync(source, destination) {
      const sourcePath = resolvePath(source);
      const destinationPath = resolvePath(destination);
      if (!sourcePath || !destinationPath || !files.has(sourcePath)) throw new Error('复制源或目标无效');
      putFile(destinationPath, files.get(sourcePath));
    },
    mkdirSync(path, recursion) {
      const key = trimSlash(path);
      if (dirs.has(key) || files.has(key)) throw new Error('已存在');
      if (recursion === true) ensureDir(key);
      else {
        if (!dirs.has(parentOf(key))) throw new Error('父目录不存在');
        dirs.add(key);
      }
    },
    listFileSync(path) {
      const key = trimSlash(path);
      if (!dirs.has(key)) throw new Error('目录不存在');
      const names = [];
      for (const file of files.keys()) {
        if (parentOf(file) === key) names.push(file.slice(file.lastIndexOf('/') + 1));
      }
      return names;
    },
    async rmdir(path) {
      rmdirCalls.push(trimSlash(path));
      deleteTree(path);
    }
  };
  const zlib = {
    async decompressFile(sourcePath, outputDir) {
      const archive = JSON.parse(files.get(trimSlash(sourcePath)).toString('utf8'));
      if (archive && archive.error) throw new Error(archive.error);
      for (const item of (archive && archive.files) || []) {
        putFile(`${trimSlash(outputDir)}/${String(item.path).replace(/^\/+/, '')}`, item.content ?? '');
      }
    }
  };
  const pickerState = { options: null, selectUris: [] };
  class DocumentSelectOptions {}
  class DocumentViewPicker {
    constructor(context) { this.context = context; }
    async select(options) {
      pickerState.options = options;
      return pickerState.selectUris.slice();
    }
  }
  return {
    fileIo, zlib, files, dirs, handles, events, rmdirCalls,
    picker: { DocumentViewPicker, DocumentViewOptions: DocumentSelectOptions, DocumentSelectOptions },
    pickerState, putFile
  };
}

function createServiceEnv(options) {
  const config = options || {};
  const platform = createPlatform();
  for (const [uri, content] of Object.entries(config.files || {})) {
    platform.putFile(uri, content);
  }
  const calls = {
    tx: 0,
    commits: 0,
    rollbacks: 0,
    getSemester: 0,
    listCourses: 0,
    saveCourse: 0,
    bump: 0,
    semesterTx: [],
    listTx: [],
    saveTx: [],
    saves: []
  };
  const state = {
    semester: config.semester !== undefined ? config.semester : makeSemester(),
    courses: (config.courses || []).map(cloneCourse)
  };
  const loader = createLoader();
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkData', { relationalStore: {} });
  loader.provide('@kit.CoreFileKit', { fileIo: platform.fileIo, picker: platform.picker });
  loader.provide('@kit.BasicServicesKit', { zlib: platform.zlib });
  loader.provide('@kit.ArkTS', config.uuid
    ? { util: { generateRandomUUID: () => config.uuid }, taskpool: createUtilKit().taskpool }
    : createUtilKit());
  loader.mock('state/TimetableState', {
    TimetableState: {
      bump() {
        calls.bump++;
      }
    }
  });
  const repository = {
    async getCurrentSemester(context, tx) {
      calls.getSemester++;
      calls.semesterTx.push(tx && tx.id ? tx.id : 0);
      return state.semester === null ? null : cloneSemester(state.semester);
    },
    async listCourses(context, semesterId, tx) {
      calls.listCourses++;
      calls.listTx.push(tx && tx.id ? tx.id : 0);
      return state.courses
        .filter((course) => course.semesterId === semesterId)
        .map(cloneCourse);
    },
    async saveCourse(context, course, tx) {
      calls.saveCourse++;
      calls.saveTx.push(tx && tx.id ? tx.id : 0);
      calls.saves.push(cloneCourse(course));
      if (config.failOnSaveAt && calls.saveCourse === config.failOnSaveAt) {
        throw new Error('模拟写入失败');
      }
      const index = state.courses.findIndex((item) => item.id === course.id);
      if (index >= 0) {
        throw new Error('测试拒绝覆盖已有记录');
      }
      state.courses.push(cloneCourse(course));
      return course.id;
    }
  };
  loader.mock('data/TimetableRepository', { TimetableRepository: repository });
  loader.mock('data/Database', {
    Database: {
      async transaction(context, work) {
        calls.tx++;
        const txId = calls.tx;
        const snapshot = state.courses.map(cloneCourse);
        try {
          const result = await work({ id: txId });
          calls.commits++;
          return result;
        } catch (error) {
          state.courses = snapshot;
          calls.rollbacks++;
          throw error;
        }
      }
    }
  });
  const serviceModule = loader.load('services/workstudy/ShiftImportService');
  return {
    state,
    calls,
    platform,
    Service: serviceModule.ShiftImportService,
    previewShiftImport: serviceModule.previewShiftImport,
    confirmShiftImport: serviceModule.confirmShiftImport,
    previewShiftImportFile: serviceModule.previewShiftImportFile
  };
}

async function rejectsWith(promise, pattern) {
  let thrown = null;
  try {
    await promise;
  } catch (error) {
    thrown = error;
  }
  assert.ok(thrown instanceof Error, '预期抛出错误');
  assert.match(thrown.message, pattern);
  return thrown;
}

module.exports = {
  tests: [
    ['排班导入：CSV 表头别名、引号与周次星期解析', async () => {
      const semester = makeSemester();
      const csv = '\uFEFF课程名,星期,节次,周次,地点,教师\r\n' +
        '"图书馆助理,晚班",周一,第1-2节,"1-8,10",图书馆 201,张老师\r\n' +
        '校园值班,星期三,3-4,1-16单周,行政楼,李老师\r\n' +
        '周六测试,星期六,5,双周,操场,\r\n';
      const parsed = Logic.parseShiftImportText(csv, semester);
      assert.deepEqual(parsed.errors, []);
      assert.equal(parsed.rows.length, 3);
      assert.equal(parsed.rows[0].name, '图书馆助理,晚班');
      assert.equal(parsed.rows[0].weekday, 1);
      assert.equal(parsed.rows[0].startPeriod, 1);
      assert.equal(parsed.rows[0].endPeriod, 2);
      assert.deepEqual(parsed.rows[0].weeks, [1, 2, 3, 4, 5, 6, 7, 8, 10]);
      assert.equal(parsed.rows[0].room, '图书馆 201');
      assert.equal(parsed.rows[0].teacher, '张老师');
      assert.equal(parsed.rows[1].weekday, 3);
      assert.deepEqual(parsed.rows[1].weeks, [1, 3, 5, 7, 9, 11, 13, 15]);
      assert.equal(parsed.rows[2].weekday, 6);
      assert.deepEqual(parsed.rows[2].weeks, [2, 4, 6, 8, 10, 12, 14, 16, 18]);
      assert.equal(parsed.rows[2].teacher, '');

      const aliases = '课程名称\t周几\t开始节次\t结束节次\t教学周\t教室\t老师\n' +
        '实验课\t周五\t5\t6\t1-2\t实验室\t王老师\n';
      const aliasParsed = Logic.parseShiftImportText(aliases, semester);
      assert.deepEqual(aliasParsed.errors, []);
      assert.equal(aliasParsed.rows[0].weekday, 5);
      assert.equal(aliasParsed.rows[0].startPeriod, 5);
      assert.equal(aliasParsed.rows[0].endPeriod, 6);
      assert.equal(aliasParsed.rows[0].room, '实验室');
    }],

    ['排班导入：日期 ISO 推导星期与学期周次', async () => {
      const semester = makeSemester();
      const tsv = '日期\t课程名\t节次\t地点\t教师\n' +
        '2026-09-09\t图书馆助理\t1-2\tA101\t张老师\n' +
        '2026-09-21\t校园值班\t3\tB202\t李老师\n';
      const parsed = Logic.parseShiftImportText(tsv, semester);
      assert.deepEqual(parsed.errors, []);
      assert.equal(parsed.rows.length, 2);
      assert.equal(parsed.rows[0].weekday, 3);
      assert.deepEqual(parsed.rows[0].weeks, [1]);
      assert.equal(parsed.rows[0].date, '2026-09-09');
      assert.equal(parsed.rows[1].weekday, 1);
      assert.deepEqual(parsed.rows[1].weeks, [3]);

      const bad = '日期\t课程名\t星期\t节次\t周次\n' +
        '2026-09-06\t开学前\t周一\t1-2\t1\n' +
        '2026-09-09\t星期冲突\t周一\t1-2\t1\n' +
        '2026-09-09\t周次不含\t周三\t1-2\t2-4\n' +
        '2026-02-30\t非法日期\t周一\t1-2\t1\n';
      const badParsed = Logic.parseShiftImportText(bad, semester);
      assert.equal(badParsed.rows.length, 0);
      assert.ok(badParsed.errors.some((item) => item.includes('早于')));
      assert.ok(badParsed.errors.some((item) => item.includes('星期与日期不一致')));
      assert.ok(badParsed.errors.some((item) => item.includes('不包含日期所在周')));
      assert.ok(badParsed.errors.some((item) => item.includes('ISO')));
    }],

    ['排班导入：非周一开学日期与 TimetableEngine 周次锚点一致', async () => {
      const semester = makeSemester({ startDate: '2026-09-09', totalWeeks: 18 });
      const dates = [
        '2026-09-07',
        '2026-09-09',
        '2026-09-13',
        '2026-09-14',
        '2026-09-20',
        '2026-10-18'
      ];
      const lines = ['日期\t课程名\t节次'];
      for (const date of dates) {
        lines.push(`${date}\t排班 ${date}\t1-2`);
      }
      const parsed = Logic.parseShiftImportText(lines.join('\n'), semester);
      assert.deepEqual(parsed.errors, []);
      assert.equal(parsed.rows.length, dates.length);
      for (let i = 0; i < dates.length; i++) {
        const row = parsed.rows[i];
        const expectedWeek = Engine.weekOf(semester.startDate, Engine.parseIsoDate(dates[i]));
        assert.deepEqual(row.weeks, [expectedWeek], `${dates[i]} 周次须与 TimetableEngine.weekOf 一致`);
        assert.equal(row.weekday, Logic.weekdayFromIsoDate(dates[i]));
      }
      assert.deepEqual(parsed.rows[0].weeks, [1]);
      assert.equal(parsed.rows[0].weekday, 1);
      assert.deepEqual(parsed.rows[2].weeks, [1]);
      assert.equal(parsed.rows[2].weekday, 7);
      assert.deepEqual(parsed.rows[3].weeks, [2]);
      assert.deepEqual(parsed.rows[4].weeks, [2]);

      const beforeWeek = Logic.parseShiftImportText(
        '日期\t课程名\t节次\n2026-09-06\t开学前\t1-2\n', semester);
      assert.equal(beforeWeek.rows.length, 0);
      assert.ok(beforeWeek.errors.some((item) => item.includes('早于')));
    }],

    ['排班导入：错误输入被拒绝且不产生可确认预览', async () => {
      const semester = makeSemester();
      const cases = [
        ['', /导入内容为空/],
        ['课程名\t星期\nA\t周一\n', /未找到表头/],
        ['课程名,星期,节次,周次\nA,周八,1-2,1-2\n', /星期无效/],
        ['课程名,星期,节次,周次\nA,周一,1-3-4,1-2\n', /节次无效/],
        ['课程名,星期,节次,周次\nA,周一,1-2,1-2-3\n', /周次无效/],
        ['课程名,星期,节次,周次\nA,周一,1-2,19\n', /超出当前学期范围/],
        ['课程名,星期,节次,周次\n,周一,1-2,1\n', /缺少课程名/],
        ['课程名,星期,节次,周次\n"未闭合,周一,1-2,1\n', /引号未闭合/],
        ['课程名,星期,节次,周次\nA,周一,1-2,1,多出\n', /列数多于表头/]
      ];
      for (const [text, pattern] of cases) {
        const parsed = Logic.parseShiftImportText(text, semester);
        assert.ok(parsed.errors.some((item) => pattern.test(item)),
          `预期错误 ${pattern}，实际 ${JSON.stringify(parsed.errors)}`);
        assert.equal(parsed.rows.length, 0);
      }
      const env = createServiceEnv();
      const preview = await env.Service.preview({}, '课程名,星期,节次,周次\nA,周八,1-2,1\n');
      assert.ok(preview.errors.length > 0);
      assert.equal(preview.canConfirm, false);
      await rejectsWith(env.Service.confirm({}, preview), /存在错误/);
      assert.equal(env.calls.saveCourse, 0);
    }],

    ['排班导入：预览冲突阻止确认且不覆盖已有课程', async () => {
      const existing = makeCourse();
      const env = createServiceEnv({ courses: [existing] });
      const text = '课程名\t星期\t节次\t周次\n冲突排班\t周一\t2-3\t2-4\n';
      const preview = await env.Service.preview({}, text);
      assert.deepEqual(preview.errors, []);
      assert.equal(preview.existingCourseCount, 1);
      assert.equal(preview.conflicts.length, 1);
      assert.equal(preview.conflicts[0].kind, 'existing');
      assert.equal(preview.conflicts[0].existingCourseId, 'existing-1');
      assert.equal(preview.conflicts[0].existingCourseName, '已有课程');
      assert.deepEqual(preview.conflicts[0].periods, [2]);
      assert.deepEqual(preview.conflicts[0].weeks, [2, 3]);
      assert.equal(preview.canConfirm, false);
      await rejectsWith(env.Service.confirm({}, preview), /冲突/);
      assert.equal(env.calls.tx, 0);
      assert.equal(env.calls.saveCourse, 0);
      assert.deepEqual(env.state.courses, [existing]);

      const batchEnv = createServiceEnv();
      const batchPreview = await batchEnv.Service.preview({},
        '课程名,星期,节次,周次\nA,周一,1-2,1-4\nB,周一,2-3,3-5\n');
      assert.equal(batchPreview.conflicts.length, 1);
      assert.equal(batchPreview.conflicts[0].kind, 'batch');
      assert.equal(batchPreview.conflicts[0].rowLine, 2);
      assert.equal(batchPreview.conflicts[0].otherRowLine, 3);
      assert.equal(batchPreview.canConfirm, false);
    }],

    ['排班导入：确认在单一事务写入且不覆盖已有记录', async () => {
      const existing = makeCourse({ id: 'shift:fixed-uuid', name: '已有排班', weekday: 3, weeks: [1] });
      const env = createServiceEnv({ uuid: 'fixed-uuid', courses: [existing] });
      const text = '课程名,星期,节次,周次,地点,教师\n' +
        '图书馆助理,周一,1-2,1-4,201,张老师\n' +
        '校园值班,周二,3-4,1-2,202,李老师\n';
      const preview = await env.Service.preview({}, text);
      assert.deepEqual(preview.errors, []);
      assert.deepEqual(preview.conflicts, []);
      assert.equal(preview.canConfirm, true);
      assert.equal(preview.semesterId, 'sem-1');

      const result = await env.Service.confirm({}, preview);
      assert.equal(result.importedCount, 2);
      assert.equal(result.semesterId, 'sem-1');
      assert.deepEqual(result.ids, result.courses.map((course) => course.id));
      assert.equal(env.calls.tx, 1);
      assert.equal(env.calls.commits, 1);
      assert.equal(env.calls.rollbacks, 0);
      assert.equal(env.calls.saveCourse, 2);
      assert.deepEqual(env.calls.saveTx, [1, 1]);
      assert.equal(env.calls.semesterTx[env.calls.semesterTx.length - 1], 1);
      assert.equal(env.calls.listTx[env.calls.listTx.length - 1], 1);
      assert.equal(env.calls.bump, 1);
      assert.equal(env.state.courses.length, 3);
      assert.deepEqual(env.state.courses[0], existing);
      for (const course of result.courses) {
        assert.ok(course.id.startsWith('shift:'));
        assert.equal(course.semesterId, 'sem-1');
        assert.equal(course.source, 'MANUAL');
        assert.equal(course.colorKey, 0);
        assert.equal(course.content, '');
        assert.ok(course.weeks.every((week, index, list) =>
          index === 0 || list[index - 1] < week));
      }
      assert.equal(result.courses[0].name, '图书馆助理');
      assert.deepEqual(result.courses[0].weeks, [1, 2, 3, 4]);
      assert.equal(result.courses[0].room, '201');
      assert.equal(result.courses[0].teacher, '张老师');
      assert.deepEqual(result.courses[1].weeks, [1, 2]);
      const existingIds = new Set([existing.id]);
      for (const id of result.ids) {
        assert.ok(!existingIds.has(id));
        existingIds.add(id);
      }
      assert.deepEqual(env.state.courses.slice(1), result.courses);
    }],

    ['排班导入：确认前复核当前学期并拒绝变更', async () => {
      const env = createServiceEnv();
      const text = '课程名,星期,节次,周次\n图书馆助理,周一,1-2,1-4\n';
      const preview = await env.Service.preview({}, text);
      assert.equal(preview.canConfirm, true);
      env.state.semester = makeSemester({ id: 'sem-2', name: '新学期' });
      await rejectsWith(env.Service.confirm({}, preview), /当前学期已变更/);
      assert.equal(env.calls.saveCourse, 0);
      assert.equal(env.calls.bump, 0);
      assert.equal(env.state.courses.length, 0);
      assert.equal(env.calls.rollbacks, 1);

      env.state.semester = null;
      const noSemesterPreview = await env.Service.preview({}, text);
      assert.ok(noSemesterPreview.errors.some((item) => item.includes('当前没有学期')));
      assert.equal(noSemesterPreview.canConfirm, false);
      await rejectsWith(env.Service.confirm({}, noSemesterPreview), /存在错误/);

      env.state.semester = makeSemester();
      const datePreview = await env.Service.preview({},
        '日期,课程名,节次\n2026-09-09,图书馆助理,1-2\n');
      assert.equal(datePreview.canConfirm, true);
      env.state.semester = makeSemester({ startDate: '2026-09-14' });
      await rejectsWith(env.Service.confirm({}, datePreview), /开学日期已变更/);
      assert.equal(env.calls.saveCourse, 0);
    }],

    ['排班导入：单事务中途失败整批回滚', async () => {
      const existing = makeCourse({ weekday: 5 });
      const env = createServiceEnv({ courses: [existing], failOnSaveAt: 2 });
      const text = '课程名,星期,节次,周次\n' +
        '图书馆助理,周一,1-2,1-4\n' +
        '校园值班,周二,3-4,1-2\n';
      const preview = await env.Service.preview({}, text);
      assert.equal(preview.canConfirm, true);
      await rejectsWith(env.Service.confirm({}, preview), /模拟写入失败/);
      assert.equal(env.calls.tx, 1);
      assert.equal(env.calls.commits, 0);
      assert.equal(env.calls.rollbacks, 1);
      assert.equal(env.calls.saveCourse, 2);
      assert.deepEqual(env.calls.saveTx, [1, 1]);
      assert.equal(env.calls.bump, 0);
      assert.equal(env.state.courses.length, 1);
      assert.deepEqual(env.state.courses[0], existing);
    }],

    ['排班导入：CSV/TSV 文件读取、岗位/文件标题兜底与清理', async () => {
      const env = createServiceEnv({
        files: {
          'file:///岗位排班.csv': '星期,节次,周次\n周一,1-2,1-2\n'
        }
      });
      const preview = await env.Service.previewFile({}, 'file:///岗位排班.csv');
      assert.deepEqual(preview.errors, []);
      assert.equal(preview.rows.length, 1);
      assert.equal(preview.rows[0].name, '岗位排班');
      assert.equal(env.platform.handles.size, 0, '文本文件句柄应关闭');
      assert.ok(env.platform.events.some((event) => event.type === 'stat'));

      const titled = await env.Service.previewFile({}, 'file:///岗位排班.csv', {
        jobTitle: '图书馆助理'
      });
      assert.equal(titled.rows[0].name, '图书馆助理');
      assert.equal(titled.canConfirm, true);
      const result = await env.Service.confirm({}, titled);
      assert.equal(result.importedCount, 1);
      assert.ok(result.ids[0].startsWith('shift:'));
      assert.equal(result.courses[0].source, 'MANUAL');

      const cancelled = env.Service.pickFile({});
      await rejectsWith(cancelled, /未选择文件/);
      env.platform.pickerState.selectUris = ['file:///岗位排班.csv'];
      const uri = await env.Service.pickFile({});
      assert.equal(uri, 'file:///岗位排班.csv');
      const filters = env.platform.pickerState.options.fileSuffixFilters.join(',');
      assert.ok(filters.includes('.csv') && filters.includes('.tsv') && filters.includes('.xlsx'));

      const bigEnv = createServiceEnv();
      bigEnv.platform.putFile('file:///big.csv', Buffer.alloc(5 * 1024 * 1024 + 1, 65));
      await rejectsWith(bigEnv.Service.previewFile({}, 'file:///big.csv'), /5MB 限制/);
      assert.equal(bigEnv.platform.handles.size, 0);
      await rejectsWith(env.Service.previewFile({}, 'file:///x.pdf'), /不支持的文件类型/);
    }],

    ['排班导入：文件人员列筛选，多人员未筛选拒绝', async () => {
      const tsv = '姓名\t课程名\t星期\t节次\t周次\n' +
        '张三\t图书馆助理\t周一\t1-2\t1-2\n' +
        '李四\t校园值班\t周二\t3-4\t1-2\n';
      const env = createServiceEnv({ files: { 'file:///值班.tsv': tsv } });
      const noFilter = await env.Service.previewFile({}, 'file:///值班.tsv');
      assert.equal(noFilter.canConfirm, false);
      assert.ok(noFilter.errors.some((item) => item.includes('多个人员')));
      const filtered = await env.Service.previewFile({}, 'file:///值班.tsv', {
        personName: '张三'
      });
      assert.deepEqual(filtered.errors, []);
      assert.equal(filtered.rows.length, 1);
      assert.equal(filtered.rows[0].name, '图书馆助理');
      const custom = createServiceEnv({
        files: {
          'file:///单人名.csv': '姓名,课程名,星期,节次,周次\n王五,图书馆助理,周一,1-2,1\n'
        }
      });
      const singlePreview = await custom.Service.previewFile({}, 'file:///单人名.csv');
      assert.deepEqual(singlePreview.errors, []);
      assert.equal(singlePreview.rows.length, 1);
      assert.equal(singlePreview.rows[0].name, '图书馆助理');
    }],

    ['排班导入：XLSX 文件经共享 XlsxParser 读取、临时目录清理并事务确认', async () => {
      const sharedXml = '<sst><si><t>图书馆助理</t></si><si><t>周一</t></si><si><t>1-2</t></si><si><t>1-4</t></si></sst>';
      const sheetXml = '<worksheet><sheetData>' +
        '<row r="1"><c r="A1" t="inlineStr"><is><t>课程名</t></is></c><c r="B1" t="inlineStr"><is><t>星期</t></is></c><c r="C1" t="inlineStr"><is><t>节次</t></is></c><c r="D1" t="inlineStr"><is><t>周次</t></is></c></row>' +
        '<row r="2"><c r="A2" t="s"><v>0</v></c><c r="B2" t="s"><v>1</v></c><c r="C2" t="s"><v>2</v></c><c r="D2" t="s"><v>3</v></c></row>' +
        '</sheetData></worksheet>';
      const env = createServiceEnv();
      env.platform.putFile('virtual:///shifts.xlsx', Buffer.from(JSON.stringify({
        files: [
          { path: 'xl/sharedStrings.xml', content: sharedXml },
          { path: 'xl/worksheets/sheet1.xml', content: sheetXml }
        ]
      }), 'utf8'));
      const preview = await env.Service.previewFile({}, 'virtual:///shifts.xlsx', {
        jobTitle: '图书馆岗位'
      });
      assert.deepEqual(preview.errors, []);
      assert.equal(preview.rows.length, 1);
      assert.equal(preview.rows[0].name, '图书馆助理');
      assert.equal(preview.rows[0].weekday, 1);
      assert.deepEqual(preview.rows[0].weeks, [1, 2, 3, 4]);
      assert.equal(env.platform.handles.size, 0, 'XLSX 文件句柄应关闭');
      assert.ok(env.platform.rmdirCalls.length > 0, 'XLSX 临时目录应清理');
      const result = await env.Service.confirm({}, preview);
      assert.equal(result.importedCount, 1);
      assert.ok(result.ids[0].startsWith('shift:'));
      assert.equal(result.courses[0].source, 'MANUAL');
    }],

    ['排班导入：页面接线与安全写入边界', async () => {
      const pageSource = fs.readFileSync(
        path.join(MAIN_ETS, 'pages/workstudy/ShiftImportPage.ets'), 'utf8');
      assert.ok(pageSource.includes('export struct ShiftImportPage'));
      assert.ok(pageSource.includes('onDone: () => void'));
      assert.ok(pageSource.includes('pasteboard.getSystemPasteboard'));
      assert.ok(pageSource.includes('PasteButton'));
      assert.ok(pageSource.includes('TextArea'));
      assert.ok(pageSource.includes('ShiftImportService.preview'));
      assert.ok(pageSource.includes('ShiftImportService.previewFile'));
      assert.ok(pageSource.includes('ShiftImportService.pickFile'));
      assert.ok(pageSource.includes('DocumentViewPicker'));
      assert.ok(pageSource.includes('.csv') && pageSource.includes('.tsv') && pageSource.includes('.xlsx'));
      assert.ok(pageSource.includes('ShiftImportService.confirm'));
      const indexSource = fs.readFileSync(path.join(MAIN_ETS, 'pages/Index.ets'), 'utf8');
      assert.ok(indexSource.includes("import { ShiftImportPage } from './workstudy/ShiftImportPage'"));
      assert.ok(indexSource.includes('ShiftImportPage({ onDone: () => this.stack.pop() })'));

      const logicSource = fs.readFileSync(
        path.join(MAIN_ETS, 'services/workstudy/ShiftImportLogic.ets'), 'utf8');
      const serviceSource = fs.readFileSync(
        path.join(MAIN_ETS, 'services/workstudy/ShiftImportService.ets'), 'utf8');
      const combined = `${logicSource}\n${serviceSource}`;
      assert.ok(!/CREATE\s+TABLE|ALTER\s+TABLE|DROP\s+TABLE/i.test(combined));
      assert.ok(!serviceSource.includes('deleteCourse'));
      assert.ok(!serviceSource.includes('updateCourse'));
      assert.ok(serviceSource.includes('Database.transaction'));
      assert.ok(serviceSource.includes('TimetableRepository.saveCourse'));
      assert.ok(serviceSource.includes("SHIFT_IMPORT_ID_PREFIX"));
      assert.ok(logicSource.includes("SHIFT_IMPORT_ID_PREFIX: string = 'shift:'"));
      assert.ok(logicSource.includes('resolveShiftImportTitle'));
      assert.ok(serviceSource.includes('COURSE_SOURCE_MANUAL'));
      assert.ok(serviceSource.includes('XlsxParser.parse'));
    }]
  ]
};
