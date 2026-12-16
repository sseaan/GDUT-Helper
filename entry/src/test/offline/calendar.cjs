'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const { createLoader } = require('./harness.cjs');

let envSeq = 0;
let eventSeq = 0;

function deferred() {
  let resolve;
  const promise = new Promise((res) => { resolve = res; });
  return { promise, resolve };
}

function cloneEvent(event) {
  const copy = { ...event };
  if (event.location && typeof event.location === 'object') {
    copy.location = { ...event.location };
  }
  if (Array.isArray(event.reminderTime)) {
    copy.reminderTime = event.reminderTime.slice();
  }
  return copy;
}

function createPrefs() {
  const stores = new Map();
  const failGetKeys = new Set();
  const api = {
    failGetKeys,
    failGetPreferences: false,
    preferences: {
      async getPreferences(context, name) {
        if (api.failGetPreferences) {
          throw new Error('pref open failed');
        }
        return storeFor(name);
      }
    },
    stores,
    seed(name, key, value) {
      if (!stores.has(name)) {
        stores.set(name, new Map());
      }
      stores.get(name).set(key, value);
    },
    read(name, key, fallback) {
      const values = stores.get(name);
      return values && values.has(key) ? values.get(key) : fallback;
    }
  };
  function storeFor(name) {
    if (!stores.has(name)) {
      stores.set(name, new Map());
    }
    const values = stores.get(name);
    return {
      async get(key, fallback) {
        if (failGetKeys.has(key)) {
          throw new Error('pref get failed');
        }
        return values.has(key) ? values.get(key) : fallback;
      },
      async put(key, value) {
        values.set(key, value);
      },
      async delete(key) {
        values.delete(key);
      },
      async flush() {}
    };
  }
  return api;
}

function createFileIo() {
  const files = new Map();
  const handles = new Map();
  let nextFd = 1;
  const io = {
    files,
    writes: 0,
    renames: 0,
    failWriteOnce: false,
    failRenameOnce: false,
    failReadOnce: false,
    failAccessOnce: false,
    OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 },
    accessSync(uri) {
      if (io.failAccessOnce) {
        io.failAccessOnce = false;
        throw new Error('simulated access failure');
      }
      return files.has(uri);
    },
    readTextSync(uri) {
      if (io.failReadOnce) {
        io.failReadOnce = false;
        throw new Error('simulated read failure');
      }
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
    writeSync(fd, value) {
      if (io.failWriteOnce) {
        io.failWriteOnce = false;
        throw new Error('simulated write failure');
      }
      const handle = handles.get(typeof fd === 'number' ? fd : fd.fd);
      if (!handle) {
        throw new Error('invalid fd');
      }
      const text = String(value);
      files.set(handle.uri, text);
      io.writes++;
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
    readSync(fd, buffer) {
      const handle = handles.get(typeof fd === 'number' ? fd : fd.fd);
      const data = Buffer.from(handle && files.has(handle.uri) ? files.get(handle.uri) : '', 'utf8');
      new Uint8Array(buffer).set(data.subarray(0, buffer.byteLength));
      return data.length;
    },
    statSync(uri) {
      return { size: Buffer.byteLength(files.get(uri) || '', 'utf8') };
    }
  };
  return io;
}

function createFakeCalendar() {
  const events = new Map();
  const calls = [];
  let nextId = 100;
  const calendar = {
    events,
    calls,
    failAddTitles: new Set(),
    failUpdateIds: new Set(),
    failDeleteIds: new Set(),
    failGetEvents: false,
    addGate: null,
    seedEvent(event) {
      const id = typeof event.id === 'number' ? event.id : nextId++;
      events.set(id, cloneEvent({ ...event, id }));
      return id;
    },
    async addEvent(event) {
      calls.push({ op: 'add', event: cloneEvent(event) });
      if (calendar.failAddTitles.has(event.title)) {
        throw new Error('simulated add failure');
      }
      if (calendar.addGate !== null) {
        const gate = calendar.addGate;
        calendar.addGate = null;
        await gate;
      }
      const id = nextId++;
      events.set(id, cloneEvent({ ...event, id }));
      return id;
    },
    async updateEvent(event) {
      calls.push({ op: 'update', id: event.id, event: cloneEvent(event) });
      if (calendar.failUpdateIds.has(event.id)) {
        throw new Error('simulated update failure');
      }
      if (!events.has(event.id)) {
        throw new Error('event not found');
      }
      events.set(event.id, cloneEvent({ ...event, id: event.id }));
    },
    async deleteEvent(id) {
      calls.push({ op: 'delete', id });
      if (calendar.failDeleteIds.has(id)) {
        throw new Error('simulated delete failure');
      }
      if (!events.has(id)) {
        throw new Error('event not found');
      }
      events.delete(id);
    },
    async getEvents(filter) {
      if (calendar.failGetEvents) {
        throw new Error('simulated getEvents failure');
      }
      const ids = filter && Array.isArray(filter.ids) ? filter.ids : Array.from(events.keys());
      calls.push({ op: 'getEvents', ids: ids.slice() });
      const result = [];
      for (const id of ids) {
        if (events.has(id)) {
          result.push(cloneEvent(events.get(id)));
        }
      }
      return result;
    }
  };
  return calendar;
}

function createAppStorage() {
  const values = new Map();
  return {
    values,
    get(key) {
      return values.has(key) ? values.get(key) : undefined;
    },
    setOrCreate(key, value) {
      values.set(key, value);
    },
    set(key, value) {
      values.set(key, value);
    },
    clear() {
      values.clear();
    }
  };
}

function currentWeekday() {
  const now = new Date();
  const date = new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
  return (date.getUTCDay() + 6) % 7 + 1;
}

function mondayIso() {
  const now = new Date();
  const date = new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
  const offset = (date.getUTCDay() + 6) % 7;
  date.setUTCDate(date.getUTCDate() - offset);
  return `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, '0')}-${
    String(date.getUTCDate()).padStart(2, '0')}`;
}

function eventUtc(dayOffset, hour, minute) {
  const now = new Date();
  return Date.UTC(now.getFullYear(), now.getMonth(), now.getDate() + dayOffset, hour, minute, 0);
}

function agendaTime(ms) {
  const date = new Date(ms);
  return new Date(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate(),
    date.getUTCHours(), date.getUTCMinutes(), 0, 0).getTime();
}

function makeRepoEvent(overrides) {
  const base = {
    id: `evt-${++eventSeq}`,
    semesterId: 'sem-1',
    title: '默认日程',
    startTime: eventUtc(0, 9, 0),
    endTime: eventUtc(0, 10, 0),
    allDay: false,
    location: 'A101',
    note: '',
    category: 'EVENT',
    source: 'MANUAL',
    externalId: '',
    createdAt: 1,
    updatedAt: 1
  };
  return { ...base, ...(overrides || {}) };
}

function makeCourse(overrides) {
  const base = {
    id: `course-${++eventSeq}`,
    semesterId: 'sem-1',
    name: '高等数学',
    teacher: '张老师',
    room: '101',
    weekday: currentWeekday(),
    startPeriod: 1,
    endPeriod: 2,
    weeks: [1],
    colorKey: 0,
    content: '',
    note: '',
    source: 'MANUAL',
    createdAt: 1,
    updatedAt: 1
  };
  return { ...base, ...(overrides || {}) };
}

function legacySystemEvent(repoEvent, id) {
  return {
    id,
    type: 'NORMAL',
    title: repoEvent.title,
    startTime: agendaTime(repoEvent.startTime),
    endTime: agendaTime(repoEvent.endTime),
    isAllDay: repoEvent.allDay === true,
    location: { location: repoEvent.location },
    description: `${repoEvent.location.length > 0 ? `${repoEvent.location} · ` : ''}GDUT Helper`,
    reminderTime: [repoEvent.category === 'EXAM' ? 30 : 10]
  };
}

function createEnv() {
  envSeq++;
  const loader = createLoader();
  const prefs = createPrefs();
  const io = createFileIo();
  const calendar = createFakeCalendar();
  const appStorage = createAppStorage();
  global.AppStorage = appStorage;
  const filesDir = `/data/calendar-test-${envSeq}`;
  const context = { filesDir };
  const state = {
    semester: {
      id: 'sem-1', name: '2026秋', startDate: mondayIso(), totalWeeks: 20,
      termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
    },
    courses: [],
    exceptions: [],
    events: []
  };
  let permissionGranted = true;

  loader.provide('@kit.AbilityKit', {
    common: {},
    abilityAccessCtrl: {
      createAtManager() {
        return {
          async requestPermissionsFromUser() {
            return { authResults: permissionGranted ? [0, 0] : [-1, -1] };
          }
        };
      }
    }
  });
  loader.provide('@kit.ArkData', { preferences: prefs.preferences });
  loader.provide('@kit.CalendarKit', {
    calendarManager: {
      EventType: { NORMAL: 'NORMAL' },
      EventFilter: {
        filterById(ids) {
          return { ids: ids.slice() };
        }
      },
      getCalendarManager() {
        return {
          async getCalendar() {
            return calendar;
          }
        };
      }
    }
  });
  loader.provide('@kit.PerformanceAnalysisKit', {
    hilog: { info() {}, warn() {}, error() {}, debug() {} }
  });
  loader.provide('@kit.CoreFileKit', { fileIo: io });
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      getCurrentSemester: async () => state.semester,
      listCourses: async () => state.courses,
      listExceptions: async () => state.exceptions,
      listEvents: async () => state.events
    }
  });

  const serviceMod = loader.load('services/calendar/SystemCalendarSyncService');
  const statePath = `${filesDir}/calendar_sync_state.json`;
  const env = {
    loader,
    prefs,
    io,
    calendar,
    appStorage,
    context,
    state,
    statePath,
    service: serviceMod.SystemCalendarSyncService,
    CalendarSyncError: serviceMod.CalendarSyncError,
    CalendarSyncErrorCode: serviceMod.CalendarSyncErrorCode,
    setPermission(value) {
      permissionGranted = value;
    },
    seedEnabled(enabled) {
      prefs.seed('calendar_sync', 'calendarSyncEnabled', enabled);
    },
    seedLegacyIds(ids) {
      prefs.seed('calendar_sync', 'calendar_event_ids', JSON.stringify(ids));
    },
    resetAudit() {
      calendar.calls.length = 0;
      io.writes = 0;
      io.renames = 0;
    },
    countOps(op) {
      return calendar.calls.filter((call) => call.op === op).length;
    },
    ops(op) {
      return calendar.calls.filter((call) => call.op === op);
    },
    readStateEntries() {
      const text = io.files.get(statePath);
      if (text === undefined) {
        return null;
      }
      return JSON.parse(text).entries;
    },
    eventIdByTitle(title) {
      for (const [id, event] of calendar.events.entries()) {
        if (event.title === title) {
          return id;
        }
      }
      return -1;
    }
  };
  return env;
}

const tests = [
  ['日历同步：后台刷新读取持久开关，连续前台无变化零增删改', async () => {
    const env = createEnv();
    env.state.events.push(
      makeRepoEvent({ id: 'e1', title: '日程一', location: 'A101', category: 'EVENT' }),
      makeRepoEvent({
        id: 'e2', title: '考试一', location: 'B202', category: 'EXAM',
        startTime: eventUtc(0, 14, 0), endTime: eventUtc(0, 16, 0)
      })
    );
    env.seedEnabled(true);
    assert.equal(env.appStorage.get('calendarSyncEnabled'), undefined);

    const count = await env.service.refresh(env.context);
    assert.equal(count, 2);
    assert.equal(env.service.lastSyncedCount(), 2);
    assert.equal(env.appStorage.get('calendarSyncEnabled'), true);
    assert.equal(env.calendar.events.size, 2);
    const first = env.calendar.events.get(env.eventIdByTitle('日程一'));
    assert.equal(first.description, 'A101 · GDUT Helper');
    assert.deepEqual(first.reminderTime, [10]);
    const exam = env.calendar.events.get(env.eventIdByTitle('考试一'));
    assert.deepEqual(exam.reminderTime, [30]);

    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.io.writes, 0);
    assert.equal(env.io.renames, 0);
    assert.equal(env.service.lastErrorText(), '');
  }],

  ['日历同步：业务键排除 exceptionId，实际内容不变零增删改', async () => {
    const env = createEnv();
    const course = makeCourse({ id: 'course-stable', name: '稳定课程', weeks: [1] });
    env.state.courses.push(course);
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    const originalId = env.eventIdByTitle('稳定课程');
    assert.ok(originalId > 0);

    env.resetAudit();
    env.state.exceptions.push({
      id: 'exception-1', courseId: course.id, week: 1, type: 'RESCHEDULE',
      newWeekday: 0, newStartPeriod: 0, newEndPeriod: 0, newRoom: '', note: '',
      source: 'MANUAL', createdAt: 1, updatedAt: 1
    });
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.io.writes, 0);
    assert.equal(env.io.renames, 0);

    env.state.exceptions[0].id = 'exception-regenerated-2';
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.eventIdByTitle('稳定课程'), originalId);
  }],

  ['日历同步：内容变更用 updateEvent，新增删除仅动差异', async () => {
    const env = createEnv();
    env.state.events.push(
      makeRepoEvent({ id: 'a', title: '日程A', location: 'A101' }),
      makeRepoEvent({ id: 'b', title: '日程B', location: 'B202' })
    );
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    const idA = env.eventIdByTitle('日程A');
    const idB = env.eventIdByTitle('日程B');

    env.state.events.find((item) => item.id === 'a').title = '日程A改';
    env.state.events.find((item) => item.id === 'a').location = 'C303';
    env.resetAudit();
    const updated = await env.service.refresh(env.context);
    assert.equal(updated, 2);
    assert.equal(env.countOps('update'), 1);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('delete'), 0);
    const updateCall = env.ops('update')[0];
    assert.equal(updateCall.id, idA);
    assert.equal(updateCall.event.title, '日程A改');
    assert.equal(updateCall.event.description, 'C303 · GDUT Helper');
    assert.equal(env.calendar.events.get(idA).title, '日程A改');
    assert.equal(env.calendar.events.get(idB).title, '日程B');

    env.state.events = env.state.events.filter((item) => item.id !== 'b');
    env.state.events.push(makeRepoEvent({ id: 'c', title: '日程C', location: 'D404' }));
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('add'), 1);
    assert.equal(env.countOps('delete'), 1);
    assert.equal(env.ops('add')[0].event.title, '日程C');
    assert.equal(env.ops('delete')[0].id, idB);
    assert.equal(env.calendar.events.has(idB), false);
    assert.equal(env.readStateEntries().length, 2);
  }],

  ['日历同步：单条更新失败保留旧指纹重试，刷新接口抛出部分失败', async () => {
    const env = createEnv();
    env.state.events.push(makeRepoEvent({ id: 'a', title: '待更新', location: 'A101' }));
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    const id = env.eventIdByTitle('待更新');
    env.state.events[0].title = '更新后';

    env.calendar.failUpdateIds.add(id);
    env.resetAudit();
    const partial = await env.service.refresh(env.context);
    assert.equal(partial, 0);
    assert.ok(env.service.lastErrorText().includes('部分'));
    assert.equal(env.countOps('update'), 1);
    assert.equal(env.calendar.events.get(id).title, '待更新');
    assert.equal(env.readStateEntries()[0].eventId, id);
    await assert.rejects(
      () => env.service.refreshIfEnabled(env.context),
      (error) => error instanceof env.CalendarSyncError &&
        error.code === env.CalendarSyncErrorCode.PARTIAL_FAILED);

    env.calendar.failUpdateIds.clear();
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('update'), 1);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.calendar.events.get(id).title, '更新后');
    assert.equal(env.service.lastSyncedCount(), 1);
    assert.equal(env.service.lastErrorText(), '');
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('update') + env.countOps('add') + env.countOps('delete'), 0);
    assert.equal(env.io.writes, 0);
  }],

  ['日历同步：真实删除失败持久保留 ID 可重试，成功项不重复处理', async () => {
    const env = createEnv();
    env.state.events.push(
      makeRepoEvent({ id: 'a', title: '保留A', location: 'A101' }),
      makeRepoEvent({ id: 'b', title: '待删B', location: 'B202' })
    );
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    const idB = env.eventIdByTitle('待删B');
    env.state.events = env.state.events.filter((item) => item.id !== 'b');

    env.calendar.failDeleteIds.add(idB);
    env.resetAudit();
    const count = await env.service.refresh(env.context);
    assert.equal(count, 1);
    assert.equal(env.countOps('delete'), 1);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.calendar.events.has(idB), true);
    assert.ok(env.readStateEntries().some((entry) => entry.eventId === idB));
    assert.ok(env.service.lastErrorText().includes('部分'));
    await assert.rejects(
      () => env.service.refreshIfEnabled(env.context),
      (error) => error instanceof env.CalendarSyncError &&
        error.code === env.CalendarSyncErrorCode.PARTIAL_FAILED);

    env.calendar.failDeleteIds.clear();
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('delete'), 1);
    assert.equal(env.countOps('add') + env.countOps('update'), 0);
    assert.equal(env.calendar.events.has(idB), false);
    assert.equal(env.readStateEntries().length, 1);
    assert.equal(env.service.lastSyncedCount(), 1);
    assert.equal(env.service.lastErrorText(), '');
  }],

  ['日历同步：removeSynced 失败抛可辨识错误并保留剩余 ID，不碰其他事件', async () => {
    const env = createEnv();
    env.state.events.push(
      makeRepoEvent({ id: 'a', title: '清理A', location: 'A101' }),
      makeRepoEvent({ id: 'b', title: '清理B', location: 'B202' })
    );
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    const idB = env.eventIdByTitle('清理B');
    env.calendar.seedEvent({
      id: 500, type: 'NORMAL', title: '非本应用事件', startTime: 1, endTime: 2,
      isAllDay: false, location: { location: '' }, description: '用户自己创建', reminderTime: []
    });
    env.calendar.failDeleteIds.add(idB);
    env.resetAudit();

    let failure = null;
    try {
      await env.service.removeSynced(env.context);
    } catch (error) {
      failure = error;
    }
    assert.ok(failure instanceof env.CalendarSyncError);
    assert.equal(failure.code, env.CalendarSyncErrorCode.REMOVE_FAILED);
    assert.equal(failure.remaining, 1);
    assert.ok(failure.message.includes('清理失败'));
    assert.equal(env.calendar.events.has(500), true);
    assert.equal(env.calendar.events.has(idB), true);
    assert.equal(env.readStateEntries().length, 1);
    assert.equal(env.readStateEntries()[0].eventId, idB);
    assert.ok(env.service.lastErrorText().includes('清理'));
    assert.equal(env.ops('delete').some((call) => call.id === 500), false);

    env.calendar.failDeleteIds.clear();
    env.resetAudit();
    await env.service.removeSynced(env.context);
    assert.equal(env.countOps('delete'), 1);
    assert.equal(env.countOps('add') + env.countOps('update'), 0);
    assert.equal(env.calendar.events.has(idB), false);
    assert.equal(env.calendar.events.has(500), true);
    assert.deepEqual(env.readStateEntries(), []);
    assert.equal(env.service.lastErrorText(), '');
  }],

  ['日历同步：外部删除会重建，非本应用事件不被改删，查询失败不盲改', async () => {
    const env = createEnv();
    env.state.events.push(
      makeRepoEvent({ id: 'a', title: '外部删除A', location: 'A101' }),
      makeRepoEvent({ id: 'b', title: '外部保护B', location: 'B202' })
    );
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    const oldA = env.eventIdByTitle('外部删除A');
    const oldB = env.eventIdByTitle('外部保护B');

    env.calendar.events.delete(oldA);
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.countOps('add'), 1);
    const newA = env.eventIdByTitle('外部删除A');
    assert.notEqual(newA, oldA);
    assert.ok(env.readStateEntries().some((entry) => entry.eventId === newA));

    const foreign = cloneEvent(env.calendar.events.get(oldB));
    foreign.title = '用户手动事件';
    foreign.description = '非本应用创建';
    env.calendar.events.set(oldB, foreign);
    env.state.events.find((item) => item.id === 'b').title = '保护后B';
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.countOps('add'), 1);
    assert.equal(env.calendar.events.get(oldB).title, '用户手动事件');
    assert.equal(env.ops('update').length + env.ops('delete').length, 0);
    const newB = env.eventIdByTitle('保护后B');
    assert.ok(newB > 0 && newB !== oldB);

    env.state.events.find((item) => item.id === 'a').title = '查询失败变更';
    const stateBefore = env.io.files.get(env.statePath);
    env.calendar.failGetEvents = true;
    env.resetAudit();
    await assert.rejects(
      () => env.service.refreshIfEnabled(env.context),
      (error) => error instanceof env.CalendarSyncError &&
        error.code === env.CalendarSyncErrorCode.PARTIAL_FAILED);
    assert.equal(env.countOps('add') + env.countOps('update') + env.countOps('delete'), 0);
    assert.equal(env.io.files.get(env.statePath), stateBefore);

    env.calendar.failGetEvents = false;
    env.state.events = env.state.events.filter((item) => item.id !== 'a');
    env.calendar.events.delete(newA);
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('delete') + env.countOps('add') + env.countOps('update'), 0);
    assert.equal(env.readStateEntries().length, 1);
  }],

  ['日历同步：旧 ID 映射按标记与内容接管，匹配事件不重建', async () => {
    const env = createEnv();
    const keep = makeRepoEvent({ id: 'adopt', title: '可接管日程', location: 'A101' });
    env.state.events.push(keep);
    const oldObsolete = makeRepoEvent({ id: 'old', title: '旧过期日程', location: 'B202' });
    env.calendar.seedEvent(legacySystemEvent(keep, 101));
    env.calendar.seedEvent(legacySystemEvent(oldObsolete, 102));
    env.calendar.seedEvent({
      id: 500, type: 'NORMAL', title: '其他事件', startTime: 1, endTime: 2,
      isAllDay: false, location: { location: '' }, description: '其他应用', reminderTime: []
    });
    env.seedEnabled(true);
    env.seedLegacyIds([101, 102]);
    env.resetAudit();

    const count = await env.service.refresh(env.context);
    assert.equal(count, 1);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 1);
    assert.equal(env.ops('delete')[0].id, 102);
    assert.equal(env.calendar.events.has(101), true);
    assert.equal(env.calendar.events.has(102), false);
    assert.equal(env.calendar.events.has(500), true);
    const entries = env.readStateEntries();
    assert.equal(entries.length, 1);
    assert.equal(entries[0].key, 'event:adopt');
    assert.equal(entries[0].eventId, 101);
    assert.equal(env.prefs.read('calendar_sync', 'calendar_event_ids', ''), '');

    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('add') + env.countOps('update') + env.countOps('delete'), 0);
    assert.equal(env.io.writes, 0);
  }],

  ['日历同步：旧映射无法接管时先新增后删旧，新增失败保留旧 ID 重试', async () => {
    const env = createEnv();
    const fresh = makeRepoEvent({ id: 'fresh', title: '全新日程', location: 'A101' });
    env.state.events.push(fresh);
    const old = makeRepoEvent({ id: 'old', title: '旧版不同日程', location: 'B202' });
    env.calendar.seedEvent(legacySystemEvent(old, 201));
    env.seedEnabled(true);
    env.seedLegacyIds([201]);
    env.calendar.failAddTitles.add('全新日程');
    env.resetAudit();

    const failed = await env.service.refresh(env.context);
    assert.equal(failed, 0);
    assert.equal(env.countOps('add'), 1);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.calendar.events.has(201), true);
    assert.ok(env.service.lastErrorText().includes('部分'));
    const pending = env.readStateEntries();
    assert.equal(pending.length, 1);
    assert.equal(pending[0].eventId, 201);
    assert.equal(pending[0].key, 'legacy:201');
    assert.equal(env.prefs.read('calendar_sync', 'calendar_event_ids', ''), '');

    env.calendar.failAddTitles.clear();
    env.resetAudit();
    const retried = await env.service.refresh(env.context);
    assert.equal(retried, 1);
    assert.equal(env.countOps('add'), 1);
    assert.equal(env.countOps('delete'), 1);
    assert.equal(env.ops('delete')[0].id, 201);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.calendar.events.has(201), false);
    const entries = env.readStateEntries();
    assert.equal(entries.length, 1);
    assert.equal(entries[0].key, 'event:fresh');
    assert.ok(entries[0].eventId !== 201);

    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('add') + env.countOps('update') + env.countOps('delete'), 0);
    assert.equal(env.io.writes, 0);
  }],

  ['日历同步：同步中添加与关闭竞态，关闭等待并清理已新增事件', async () => {
    const env = createEnv();
    env.state.events.push(makeRepoEvent({ id: 'race', title: '竞态日程', location: 'A101' }));
    env.seedEnabled(true);
    const gate = deferred();
    env.calendar.addGate = gate.promise;
    const refreshPromise = env.service.refresh(env.context);
    for (let i = 0; i < 20 && env.countOps('add') === 0; i++) {
      await new Promise((resolve) => setImmediate(resolve));
    }
    assert.equal(env.countOps('add'), 1);
    const disablePromise = env.service.setEnabled(env.context, false);
    await new Promise((resolve) => setImmediate(resolve));
    gate.resolve();
    const count = await refreshPromise;
    assert.equal(count, 1);
    const disabled = await disablePromise;
    assert.equal(disabled, true);
    assert.equal(env.prefs.read('calendar_sync', 'calendarSyncEnabled', true), false);
    assert.equal(env.appStorage.get('calendarSyncEnabled'), false);
    assert.equal(env.calendar.events.size, 0);
    assert.deepEqual(env.readStateEntries(), []);
    assert.equal(env.service.lastErrorText(), '');
    assert.equal(env.service.lastSyncedCount(), 0);
  }],

  ['日历同步：禁用清理失败保留映射，前台重试失败抛错成功后再清理', async () => {
    const env = createEnv();
    env.state.events.push(makeRepoEvent({ id: 'd', title: '禁用待清理', location: 'A101' }));
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    const id = env.eventIdByTitle('禁用待清理');
    env.calendar.seedEvent({
      id: 500, type: 'NORMAL', title: '其他应用事件', startTime: 1, endTime: 2,
      isAllDay: false, location: { location: '' }, description: '不要删除', reminderTime: []
    });
    env.calendar.failDeleteIds.add(id);
    env.resetAudit();

    const ok = await env.service.setEnabled(env.context, false);
    assert.equal(ok, false);
    assert.equal(env.prefs.read('calendar_sync', 'calendarSyncEnabled', true), false);
    assert.equal(env.appStorage.get('calendarSyncEnabled'), false);
    assert.ok(env.service.lastErrorText().includes('清理'));
    assert.equal(env.calendar.events.has(id), true);
    assert.equal(env.readStateEntries().length, 1);
    assert.equal(env.readStateEntries()[0].eventId, id);

    env.resetAudit();
    await assert.rejects(
      () => env.service.refreshIfEnabled(env.context),
      (error) => error instanceof env.CalendarSyncError &&
        error.code === env.CalendarSyncErrorCode.REMOVE_FAILED);
    assert.equal(env.calendar.events.has(id), true);
    assert.equal(env.readStateEntries().length, 1);
    assert.equal(env.countOps('add') + env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 1);

    env.calendar.failDeleteIds.clear();
    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('delete'), 1);
    assert.equal(env.countOps('add') + env.countOps('update'), 0);
    assert.equal(env.calendar.events.has(id), false);
    assert.equal(env.calendar.events.has(500), true);
    assert.deepEqual(env.readStateEntries(), []);
    assert.equal(env.service.lastErrorText(), '');
    assert.equal(env.service.lastSyncedCount(), 0);

    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('add') + env.countOps('update') + env.countOps('delete'), 0);
    assert.equal(env.io.writes, 0);
  }],

  ['日历同步：拒绝权限保持开关关闭一致，授权后正常开关', async () => {
    const env = createEnv();
    env.seedEnabled(true);
    env.appStorage.setOrCreate('calendarSyncEnabled', true);
    env.setPermission(false);
    const denied = await env.service.setEnabled(env.context, true);
    assert.equal(denied, false);
    assert.equal(env.prefs.read('calendar_sync', 'calendarSyncEnabled', true), false);
    assert.equal(env.appStorage.get('calendarSyncEnabled'), false);
    assert.ok(env.service.lastErrorText().includes('权限'));
    assert.equal(env.calendar.calls.length, 0);

    env.setPermission(true);
    env.state.events.push(makeRepoEvent({ id: 'p', title: '授权后同步', location: 'A101' }));
    const enabled = await env.service.setEnabled(env.context, true);
    assert.equal(enabled, true);
    assert.equal(env.prefs.read('calendar_sync', 'calendarSyncEnabled', false), true);
    assert.equal(env.appStorage.get('calendarSyncEnabled'), true);
    assert.equal(env.calendar.events.size, 1);
    assert.equal(env.service.lastSyncedCount(), 1);
    assert.equal(env.service.lastErrorText(), '');

    const disabled = await env.service.setEnabled(env.context, false);
    assert.equal(disabled, true);
    assert.equal(env.prefs.read('calendar_sync', 'calendarSyncEnabled', true), false);
    assert.equal(env.appStorage.get('calendarSyncEnabled'), false);
    assert.equal(env.calendar.events.size, 0);
    assert.equal(env.service.lastErrorText(), '');
  }],

  ['日历同步：保持 21 天与 80 条上限', async () => {
    const env = createEnv();
    for (let i = 0; i < 90; i++) {
      env.state.events.push(makeRepoEvent({
        id: `cap-${i}`,
        title: `上限-${i}`,
        location: 'A101',
        startTime: eventUtc(0, 8 + (i % 10), i % 60),
        endTime: eventUtc(0, 8 + (i % 10), i % 60 + 1)
      }));
    }
    env.seedEnabled(true);
    await env.service.refresh(env.context);
    assert.equal(env.calendar.events.size, 80);
    assert.equal(env.service.lastSyncedCount(), 80);

    const far = createEnv();
    far.state.events.push(makeRepoEvent({
      id: 'far',
      title: '21天外日程',
      startTime: eventUtc(22, 9, 0),
      endTime: eventUtc(22, 10, 0)
    }));
    far.seedEnabled(true);
    await far.service.refresh(far.context);
    assert.equal(far.calendar.events.size, 0);
  }],

  ['日历同步：存储损坏/版本错误/旧偏好异常 fail closed，不重复添加或丢索引', async () => {
    const corruptCases = [
      ['损坏 JSON', (env) => env.io.files.set(env.statePath, '{"version":1')],
      ['版本不支持', (env) => env.io.files.set(env.statePath, JSON.stringify({ version: 99, entries: [] }))],
      ['文件读取失败', (env) => {
        env.io.files.set(env.statePath, JSON.stringify({ version: 1, entries: [] }));
        env.io.failReadOnce = true;
      }],
      ['旧偏好损坏', (env) => {
        env.prefs.seed('calendar_sync', 'calendar_event_ids', 'not-json');
      }],
      ['旧偏好读取失败', (env) => {
        env.prefs.seed('calendar_sync', 'calendar_event_ids', '[101]');
        env.prefs.failGetKeys.add('calendar_event_ids');
      }]
    ];
    for (const [label, prepare] of corruptCases) {
      const env = createEnv();
      env.state.events.push(makeRepoEvent({ id: 's', title: `存储测试-${label}`, location: 'A101' }));
      env.seedEnabled(true);
      prepare(env);
      const stateBefore = env.io.files.get(env.statePath);
      const legacyBefore = env.prefs.read('calendar_sync', 'calendar_event_ids', '');
      env.resetAudit();
      await assert.rejects(() => env.service.refresh(env.context), Error, label);
      assert.equal(env.countOps('add') + env.countOps('update') + env.countOps('delete'), 0, label);
      assert.equal(env.calendar.events.size, 0, label);
      assert.equal(env.io.files.get(env.statePath), stateBefore, label);
      assert.equal(env.prefs.read('calendar_sync', 'calendar_event_ids', ''), legacyBefore, label);
    }
  }],

  ['日历同步：读取持久开关失败不清空日历', async () => {
    const env = createEnv();
    const old = makeRepoEvent({ id: 'old', title: '不应被清空', location: 'A101' });
    env.calendar.seedEvent(legacySystemEvent(old, 301));
    env.io.files.set(env.statePath, JSON.stringify({
      version: 1,
      entries: [{ key: 'event:old', fingerprint: 'old-fp', eventId: 301 }]
    }));
    env.prefs.seed('calendar_sync', 'calendarSyncEnabled', true);
    env.prefs.failGetKeys.add('calendarSyncEnabled');
    const stateBefore = env.io.files.get(env.statePath);
    env.resetAudit();
    await assert.rejects(() => env.service.refresh(env.context), Error);
    assert.equal(env.calendar.events.has(301), true);
    assert.equal(env.countOps('add') + env.countOps('update') + env.countOps('delete'), 0);
    assert.equal(env.io.files.get(env.statePath), stateBefore);
    await assert.rejects(() => env.service.refreshIfEnabled(env.context), Error);
    assert.equal(env.calendar.events.has(301), true);
  }],

  ['日历同步：外部新增成功但本地保存失败时暂存补写，重试不重复添加', async () => {
    const env = createEnv();
    env.state.events.push(makeRepoEvent({ id: 'p', title: '暂存补写', location: 'A101' }));
    env.seedEnabled(true);
    env.io.failWriteOnce = true;
    await assert.rejects(() => env.service.refresh(env.context), /simulated write failure/);
    assert.equal(env.countOps('add'), 1);
    assert.equal(env.calendar.events.size, 1);
    const createdId = env.eventIdByTitle('暂存补写');
    assert.ok(createdId > 0);
    assert.equal(env.io.files.has(env.statePath), false);

    env.resetAudit();
    await env.service.refreshIfEnabled(env.context);
    assert.equal(env.countOps('add'), 0);
    assert.equal(env.countOps('update'), 0);
    assert.equal(env.countOps('delete'), 0);
    assert.equal(env.calendar.events.size, 1);
    assert.equal(env.calendar.events.has(createdId), true);
    const entries = env.readStateEntries();
    assert.equal(entries.length, 1);
    assert.equal(entries[0].eventId, createdId);
    assert.equal(env.service.lastErrorText(), '');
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
        console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 5).join('\n      ') : error}`);
      }
    }
    console.log(`\n${selected.length - failed} passed, ${failed} failed`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  })();
}
