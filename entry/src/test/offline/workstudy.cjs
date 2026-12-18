'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  createLoader,
  createPreferences,
  createUtilKit,
  MAIN_ETS
} = require('./harness.cjs');

function approx(actual, expected, epsilon, label) {
  const delta = Math.abs(actual - expected);
  assert.ok(delta <= (epsilon === undefined ? 1e-6 : epsilon),
    `${label || '数值'}: 期望 ${expected}，实际 ${actual}（差 ${delta}）`);
}

function semester(overrides) {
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

function course(id, overrides) {
  return {
    id,
    semesterId: 'sem-1',
    name: '排班',
    teacher: '',
    room: '',
    weekday: 1,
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

function exception(id, courseId, week, type, overrides) {
  return {
    id,
    courseId,
    week,
    type,
    newWeekday: 0,
    newStartPeriod: 0,
    newEndPeriod: 0,
    newRoom: '',
    note: '',
    source: 'MANUAL',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function period(index, startTime, endTime, semesterId = 'sem-1') {
  return { semesterId, index, startTime, endTime };
}

function snapshot(overrides) {
  return {
    semester: semester(),
    courses: [],
    exceptions: [],
    periods: [],
    ...(overrides || {})
  };
}

function plainCourse(item) {
  return { ...item, weeks: item.weeks.slice() };
}

function plainException(item) {
  return { ...item };
}

const PURE_LOADER = createLoader();
PURE_LOADER.provide('@kit.NetworkKit', {
  http: {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      throw new Error('离线测试禁止真实网络请求');
    }
  }
});
PURE_LOADER.mock('services/jxfw/CasLoginService', {
  CasLoginService: {
    async loginForService() {
      throw new Error('离线测试禁止真实 CAS 登录');
    }
  }
});
PURE_LOADER.mock('services/jxfw/CredentialsStore', {
  CredentialsStore: {
    async load() { return null; }
  }
});
const Logic = PURE_LOADER.load('services/workstudy/WorkStudyLogic');
const Models = PURE_LOADER.load('services/workstudy/WorkStudyModels');
const Cloud = PURE_LOADER.load('services/workstudy/WorkStudyCloudAdapter');

function createSettingsEnv() {
  const loader = createLoader();
  const prefs = createPreferences();
  let account = '3120000000';
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkData', { preferences: prefs.preferences });
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        return account.length === 0 ? null : { username: account, password: 'test-password' };
      }
    }
  });
  const store = loader.load('services/workstudy/WorkStudySettings');
  return {
    loader,
    store: store.WorkStudySettingsStore,
    sanitizeMonthCache: store.sanitizeMonthCache,
    prefs,
    setAccount(value) { account = value; }
  };
}

function createServiceEnv(data) {
  const initial = data || {};
  const loader = createLoader();
  const prefs = createPreferences();
  const calls = {
    tx: 0,
    bump: 0,
    saveCourse: [],
    saveException: [],
    deleteException: [],
    getException: 0
  };
  const repo = {
    semester: initial.semester !== undefined ? initial.semester : semester(),
    courses: (initial.courses || []).map(plainCourse),
    exceptions: (initial.exceptions || []).map(plainException),
    periods: (initial.periods || []).map((item) => ({ ...item }))
  };
  let exceptionSeq = 1;
  const repository = {
    async getCurrentSemester() {
      return repo.semester === null ? null : { ...repo.semester };
    },
    async listCourses(ctx, semesterId) {
      return repo.courses.filter((item) => item.semesterId === semesterId).map(plainCourse);
    },
    async listExceptions(ctx, semesterId) {
      const ids = new Set(repo.courses
        .filter((item) => item.semesterId === semesterId)
        .map((item) => item.id));
      return repo.exceptions.filter((item) => ids.has(item.courseId)).map(plainException);
    },
    async listPeriods(ctx, semesterId) {
      return repo.periods.filter((item) => item.semesterId === semesterId)
        .sort((a, b) => a.index - b.index).map((item) => ({ ...item }));
    },
    async saveCourse(ctx, item) {
      calls.saveCourse.push(item);
      const copy = plainCourse(item);
      const index = repo.courses.findIndex((existing) => existing.id === copy.id);
      if (index >= 0) {
        repo.courses[index] = copy;
      } else {
        repo.courses.push(copy);
      }
      return copy.id;
    },
    async getException(ctx, courseId, week) {
      calls.getException++;
      const found = repo.exceptions.find((item) =>
        item.courseId === courseId && item.week === week);
      return found === undefined ? null : plainException(found);
    },
    async saveException(ctx, item) {
      calls.saveException.push(item);
      const index = repo.exceptions.findIndex((existing) =>
        existing.courseId === item.courseId && existing.week === item.week);
      const id = index >= 0 ? repo.exceptions[index].id
        : (item.id || `exc-${exceptionSeq++}`);
      const stored = { ...item, id };
      if (index >= 0) {
        repo.exceptions[index] = stored;
      } else {
        repo.exceptions.push(stored);
      }
      return id;
    },
    async deleteExceptionById(ctx, id) {
      calls.deleteException.push(id);
      repo.exceptions = repo.exceptions.filter((item) => item.id !== id);
    }
  };
  const database = {
    async transaction(ctx, work) {
      calls.tx++;
      return await work({ id: calls.tx });
    }
  };
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', createUtilKit());
  loader.provide('@kit.ArkData', {
    preferences: prefs.preferences,
    relationalStore: { RdbPredicates: class RdbPredicates {} }
  });
  let account = '3120000000';
  loader.mock('data/Database', { Database: database });
  loader.mock('data/TimetableRepository', { TimetableRepository: repository });
  loader.mock('state/TimetableState', { TimetableState: { bump() { calls.bump++; } } });
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        return account.length === 0 ? null : { username: account, password: 'test-password' };
      }
    }
  });
  const serviceModule = loader.load('services/workstudy/WorkStudyService');
  const settingsModule = loader.load('services/workstudy/WorkStudySettings');
  return {
    loader,
    service: serviceModule.WorkStudyService,
    store: settingsModule.WorkStudySettingsStore,
    prefs,
    calls,
    repo,
    setAccount(value) { account = value; }
  };
}

function createFakeAdapter(options) {
  const opts = options || {};
  const state = {
    jobs: opts.jobs !== undefined ? opts.jobs : [{
      id: 'app-1',
      jobId: 'job-1',
      jobName: '图书馆助理',
      status: 'on-duty',
      isSelfReport: true,
      createdAt: '',
      updatedAt: ''
    }],
    months: opts.months || {},
    failJobs: opts.failJobs || null,
    failFetch: opts.failFetch || null,
    failSubmit: opts.failSubmit || null,
    autoUpdate: opts.autoUpdate !== false,
    supported: opts.supported !== false
  };
  const calls = {
    jobs: [],
    fetch: [],
    submit: [],
    deleteCalls: 0,
    reset: 0
  };
  function ensureMonth(month, jobId) {
    if (!state.months[month]) {
      state.months[month] = {
        month,
        jobApplicationId: jobId,
        jobName: '图书馆助理',
        brief: { workDays: 0, hourlyWage: 23.7, workingHours: 0, wage: 0 },
        items: []
      };
    }
    return state.months[month];
  }
  const adapter = {
    isSupported() {
      return state.supported;
    },
    resetSession() {
      calls.reset++;
    },
    async fetchBaseInfo() {
      return { name: '测试学生', studentNumber: '3120000000' };
    },
    async fetchJobs(pageSize) {
      calls.jobs.push(pageSize);
      if (state.failJobs) {
        throw state.failJobs;
      }
      return state.jobs.map((item) => ({ ...item }));
    },
    async fetchTimesheet(month, jobApplicationId) {
      calls.fetch.push({ month, jobApplicationId });
      if (state.failFetch) {
        throw state.failFetch;
      }
      const remote = ensureMonth(month, jobApplicationId);
      return {
        ...remote,
        brief: { ...remote.brief },
        items: remote.items.map((item) => ({ ...item, timeSequence: item.timeSequence.slice() }))
      };
    },
    async submitEntries(month, jobApplicationId, entries, localTotalHours) {
      calls.submit.push({
        month,
        jobApplicationId,
        entries: entries.map((item) => ({ ...item, timeSequence: item.timeSequence.slice() })),
        localTotalHours
      });
      if (state.failSubmit) {
        throw state.failSubmit;
      }
      const remote = ensureMonth(month, jobApplicationId);
      let addedHours = 0;
      let addedDates = 0;
      if (state.autoUpdate) {
        const existingDates = new Set(remote.items.map((item) => item.workDate));
        for (const entry of entries) {
          if (existingDates.has(entry.workDate)) {
            throw new Error('测试适配器拒绝覆盖已有日期');
          }
          existingDates.add(entry.workDate);
          remote.items.push({
            id: `remote-${entry.workDate}`,
            jobApplicationId,
            workDate: entry.workDate,
            timeSequence: entry.timeSequence.slice(),
            evaluation: entry.evaluation,
            workingHours: entry.workingHours
          });
          addedHours += entry.workingHours;
          addedDates++;
        }
        remote.brief.workingHours += addedHours;
        remote.brief.workDays += addedDates;
        remote.brief.wage = remote.brief.workingHours * remote.brief.hourlyWage;
      }
      return {
        submittedCount: entries.length,
        timesheet: remote.items.map((item) => ({ ...item, timeSequence: item.timeSequence.slice() })),
        brief: { ...remote.brief }
      };
    }
  };
  return { adapter, calls, state };
}

function createRpcHarness(handler) {
  const requests = [];
  const transport = {
    async request(request) {
      const snapshotRequest = {
        method: request.method,
        route: request.route,
        query: { ...request.query },
        body: request.body === null ? null : { ...request.body }
      };
      requests.push(snapshotRequest);
      return await handler(snapshotRequest, requests.length);
    }
  };
  return { transport, requests };
}

const tests = [];

function test(name, run) {
  tests.push([`勤工俭学：${name}`, run]);
}

test('月统计只计手动排班并适配停课与调课', async () => {
  const courses = [
    course('shift:1', { name: '图书馆助理', weekday: 1, weeks: [1, 2] }),
    course('manual-meal', { name: '食堂排班', weekday: 2, weeks: [1] }),
    course('import-shift', { name: '排班培训', source: 'IMPORT', weekday: 3, weeks: [1] }),
    course('xlsx-shift', { name: '排班', source: 'XLSX', weekday: 4, weeks: [1] }),
    course('manual-normal', { name: '高等数学', source: 'MANUAL', weekday: 5, weeks: [1] })
  ];
  const exceptions = [
    exception('e1', 'shift:1', 2, 'CANCEL'),
    exception('e2', 'manual-meal', 1, 'RESCHEDULE', {
      newWeekday: 4,
      newStartPeriod: 5,
      newEndPeriod: 6,
      newRoom: 'B201',
      note: '调班'
    })
  ];
  const snap = snapshot({ courses, exceptions });
  const now = new Date(2026, 8, 8, 12, 0, 0);
  const summary = Logic.summarizeMonth(snap, '2026-09', 23.7, '排班', false, now);
  assert.equal(summary.shifts.length, 2);
  assert.deepEqual(summary.shifts.map((item) => item.date), ['2026-09-07', '2026-09-10']);
  const moved = summary.shifts.find((item) => item.date === '2026-09-10');
  assert.equal(moved.courseId, 'manual-meal');
  assert.equal(moved.room, 'B201');
  assert.equal(moved.weekday, 4);
  assert.equal(moved.startTime, '13:50');
  assert.equal(moved.endTime, '15:25');
  approx(summary.totalHours, 190 / 60, 1e-6, '总工时');
  approx(summary.workedHours, 95 / 60, 1e-6, '已上工工时');
  approx(summary.estimatedWage, (190 / 60) * 23.7, 1e-6, '预计工资');
  approx(summary.workedWage, (95 / 60) * 23.7, 1e-6, '已上工工资');
  assert.equal(summary.shifts[0].worked, true);
  assert.equal(moved.worked, false);

  const noSemester = Logic.summarizeMonth(
    snapshot({ semester: null, courses }), '2026-09', 23.7, '排班', false, now);
  assert.equal(noSemester.totalHours, 0);
  assert.equal(noSemester.shifts.length, 0);

  const importedOnly = Logic.summarizeMonth(
    snapshot({ courses: [course('x', { name: '排班', source: 'IMPORT' })] }),
    '2026-09', 23.7, '排班', false, now);
  assert.equal(importedOnly.totalHours, 0);
});

test('1节课1小时统计与补报对称扩充', async () => {
  const periods = [
    period(5, '13:45', '14:30'),
    period(6, '14:40', '15:25'),
    period(7, '15:35', '16:05')
  ];
  const snap = snapshot({
    periods,
    courses: [course('shift:three', {
      name: '排班',
      weekday: 1,
      startPeriod: 5,
      endPeriod: 7,
      weeks: [1]
    })]
  });
  const now = new Date(2026, 8, 30, 12, 0, 0);
  const summary = Logic.summarizeMonth(snap, '2026-09', 20, '排班', true, now);
  assert.equal(summary.shifts.length, 1);
  approx(summary.shifts[0].hours, 140 / 60, 1e-6, '实际时长');
  approx(summary.totalHours, 3.0, 1e-6, '按节次数统计');
  approx(summary.workedHours, 3.0, 1e-6, '已上工');
  approx(summary.estimatedWage, 60, 1e-6, '工资');

  const plan = Logic.planFromLocalShifts(summary, [], 'well', true);
  assert.equal(plan.length, 1);
  assert.deepEqual(plan[0], {
    workDate: '2026-09-07',
    timeSequence: ['13:25 - 16:25'],
    evaluation: 'well',
    workingHours: 3
  });

  const normalSummary = Logic.summarizeMonth(snap, '2026-09', 20, '排班', false, now);
  approx(normalSummary.totalHours, 140 / 60, 1e-6, '默认实际时长');
  const normalPlan = Logic.planFromLocalShifts(normalSummary, [], 'good', false);
  assert.equal(normalPlan[0].timeSequence[0], '13:45 - 16:05');
  assert.equal(normalPlan[0].evaluation, 'good');
  approx(normalPlan[0].workingHours, 140 / 60, 1e-6, '默认补报工时');
});

test('同日多段排班合并与 existing/maxDate/onlyWorked 过滤', async () => {
  const courses = [
    course('shift:morning', {
      name: '排班A', weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [1]
    }),
    course('shift:afternoon', {
      name: '排班B', weekday: 1, startPeriod: 5, endPeriod: 6, weeks: [1]
    })
  ];
  const snap = snapshot({ courses });
  const early = Logic.summarizeMonth(snap, '2026-09', 23.7, '排班', false,
    new Date(2026, 8, 7, 14, 0, 0));
  const grouped = Logic.planFromLocalShifts(early, []);
  assert.equal(grouped.length, 1);
  assert.equal(grouped[0].workDate, '2026-09-07');
  assert.deepEqual(grouped[0].timeSequence, ['08:30 - 10:05', '13:50 - 15:25']);
  approx(grouped[0].workingHours, 190 / 60, 1e-6, '同日合计');
  assert.equal(grouped[0].evaluation, 'well');

  assert.deepEqual(Logic.planFromLocalShifts(early, ['2026-09-07']), []);
  assert.deepEqual(Logic.planFromLocalShifts(early, [], 'well', false, false, '2026-09-06'), []);
  assert.equal(Logic.planFromLocalShifts(early, [], 'well', false, false, '2026-09-07').length, 1);

  const onlyWorked = Logic.planFromLocalShifts(early, [], 'well', false, true);
  assert.equal(onlyWorked.length, 1);
  assert.deepEqual(onlyWorked[0].timeSequence, ['08:30 - 10:05']);
  approx(onlyWorked[0].workingHours, 95 / 60, 1e-6, '只报已上工');

  const noneWorked = Logic.summarizeMonth(snap, '2026-09', 23.7, '排班', false,
    new Date(2026, 8, 7, 9, 0, 0));
  assert.deepEqual(Logic.planFromLocalShifts(noneWorked, [], 'well', false, true), []);
});

test('1节课1小时同日不重叠且限制在 00:00–23:59', async () => {
  const periods = [
    period(1, '00:10', '00:40'),
    period(2, '10:00', '10:45'),
    period(3, '10:50', '11:35'),
    period(12, '23:30', '23:59')
  ];
  const courses = [
    course('shift:edge-start', { name: '排班1', weekday: 2, startPeriod: 1, endPeriod: 1, weeks: [1] }),
    course('shift:first', { name: '排班2', weekday: 1, startPeriod: 2, endPeriod: 2, weeks: [1] }),
    course('shift:second', { name: '排班3', weekday: 1, startPeriod: 3, endPeriod: 3, weeks: [1] }),
    course('shift:edge-end', { name: '排班4', weekday: 3, startPeriod: 12, endPeriod: 12, weeks: [1] })
  ];
  const snap = snapshot({ periods, courses });
  const summary = Logic.summarizeMonth(snap, '2026-09', 23.7, '排班', true,
    new Date(2026, 8, 30, 12, 0, 0));
  const plan = Logic.planFromLocalShifts(summary, [], 'well', true);
  assert.deepEqual(plan.map((item) => item.workDate),
    ['2026-09-07', '2026-09-08', '2026-09-09']);
  assert.deepEqual(plan[0].timeSequence, ['09:53 - 10:53', '10:53 - 11:43']);
  approx(plan[0].workingHours, 110 / 60, 1e-6, '不重叠合计');
  assert.deepEqual(plan[1].timeSequence, ['00:00 - 00:55']);
  approx(plan[1].workingHours, 55 / 60, 1e-6, '起点钳制');
  assert.deepEqual(plan[2].timeSequence, ['23:15 - 23:59']);
  approx(plan[2].workingHours, 44 / 60, 1e-6, '终点钳制');
});

test('快照 diff 识别新增/增次/清空且忽略切学期与普通课程', async () => {
  const before = snapshot({
    courses: [
      course('shift:a', { weekday: 1, weeks: [1, 2] }),
      course('shift:b', { weekday: 3, weeks: [1] })
    ]
  });
  const after = snapshot({
    courses: [
      course('shift:a', { weekday: 1, weeks: [1] }),
      course('shift:c', { weekday: 1, weeks: [1] }),
      course('manual-normal', { name: '普通课程', source: 'MANUAL', weekday: 4, weeks: [1] }),
      course('import-shift', { name: '排班', source: 'IMPORT', weekday: 5, weeks: [1] })
    ]
  });
  const delta = Logic.diffLocalShiftSnapshots(before, after, '排班');
  assert.deepEqual(delta.addedDates, ['2026-09-07']);
  assert.deepEqual(delta.emptiedDates, ['2026-09-09', '2026-09-14']);

  const switched = Logic.diffLocalShiftSnapshots(before,
    snapshot({ semester: semester({ id: 'sem-2' }), courses: after.courses }), '排班');
  assert.deepEqual(switched, { addedDates: [], emptiedDates: [] });
  const missing = Logic.diffLocalShiftSnapshots(before,
    snapshot({ semester: null, courses: [] }), '排班');
  assert.deepEqual(missing, { addedDates: [], emptiedDates: [] });
});

test('严格单调闸门与云端对比口径', async () => {
  assert.equal(Logic.canPushToCloud(2, 2), false);
  assert.equal(Logic.canPushToCloud(2.00005, 2), false);
  assert.equal(Logic.canPushToCloud(2.0002, 2), true);
  assert.equal(Logic.canPushToCloud(3, 2), true);
  assert.equal(Logic.canPushToCloud(1, 2), false);
  assert.equal(Logic.canPushToCloud(Number.NaN, 2), false);

  const summary = {
    month: '2026-09',
    hourlyWage: 23.7,
    workedHours: 2,
    workedWage: 47.4,
    totalHours: 3,
    estimatedWage: 71.1,
    shifts: []
  };
  assert.deepEqual(Logic.compareWithRemote(summary, 3.04),
    { remoteHours: 3.04, localHours: 3, isMatched: true });
  assert.deepEqual(Logic.compareWithRemote(summary, 2.04),
    { remoteHours: 2.04, localHours: 2, isMatched: true });
  assert.deepEqual(Logic.compareWithRemote(summary, 2.5),
    { remoteHours: 2.5, localHours: 2, isMatched: false });
  assert.equal(Logic.compareWithRemote(summary, 3.06).isMatched, false);
});

test('planLocalToCloudSync 仅补缺失日期、跳过未来且不删除', async () => {
  const snap = snapshot({
    courses: [course('shift:mon', { weekday: 1, weeks: [1, 2, 3] })]
  });
  const remoteItems = [{
    id: 'r1',
    jobApplicationId: 'app-1',
    workDate: '2026-09-07',
    timeSequence: ['08:30 - 10:05'],
    evaluation: 'well',
    workingHours: 95 / 60
  }];
  const delta = {
    addedDates: ['2026-09-07', '2026-09-14', '2026-09-21', '2026-08-31'],
    emptiedDates: ['2026-09-28']
  };
  const plan = Logic.planLocalToCloudSync(
    snap, '2026-09', delta, remoteItems, 23.7, false,
    '2026-09-15', '排班', 1.0, 'good');
  assert.equal(plan.allowed, true);
  assert.deepEqual(plan.existingDates, ['2026-09-07']);
  assert.deepEqual(plan.toDeleteIds, []);
  assert.deepEqual(plan.toSubmit.map((entry) => entry.workDate), ['2026-09-14']);
  assert.equal(plan.toSubmit[0].evaluation, 'good');
  approx(plan.localHours, 190 / 60, 1e-6, '截至今日本地工时');

  const equal = Logic.planLocalToCloudSync(
    snap, '2026-09', delta, remoteItems, 23.7, false,
    '2026-09-15', '排班', 190 / 60);
  assert.equal(equal.allowed, false);
  assert.deepEqual(equal.toSubmit, []);
  assert.deepEqual(equal.toDeleteIds, []);

  const higher = Logic.planLocalToCloudSync(
    snap, '2026-09', delta, remoteItems, 23.7, false,
    '2026-09-15', '排班', 4.0);
  assert.equal(higher.allowed, false);

  const future = Logic.planLocalToCloudSync(
    snap, '2026-09', delta, remoteItems, 23.7, false,
    '2026-09-15', '排班', 1.0, 'well', true);
  assert.deepEqual(future.toSubmit.map((entry) => entry.workDate),
    ['2026-09-14', '2026-09-21']);

  const onlyFutureDelta = { addedDates: ['2026-09-21'], emptiedDates: [] };
  const none = Logic.planLocalToCloudSync(
    snap, '2026-09', onlyFutureDelta, remoteItems, 23.7, false,
    '2026-09-15', '排班', 1.0);
  assert.equal(none.allowed, true);
  assert.deepEqual(none.toSubmit, []);
});

test('周次解析与手工核对导出', async () => {
  assert.deepEqual(Logic.parseWeekSpec('1-3, 2, 8~9, 99，5', 10), [1, 2, 3, 5, 8, 9]);
  assert.deepEqual(Logic.parseWeekSpec('', 10), []);
  assert.deepEqual(Logic.parseWeekSpec('bad', 10), []);
  const snap = snapshot({
    courses: [course('shift:1', { weekday: 1, weeks: [1] })]
  });
  const summary = Logic.summarizeMonth(snap, '2026-09', 23.7, '排班', false,
    new Date(2026, 8, 30, 12, 0, 0));
  const plan = Logic.planLocalToCloudSync(
    snap, '2026-09', { addedDates: ['2026-09-07'], emptiedDates: [] }, [],
    23.7, false, '2026-09-30', '排班', 0);
  const text = Logic.buildManualSubmitText(summary, plan, false);
  assert.ok(text.includes('2026-09-07'));
  assert.ok(text.includes('待补报明细'));
  assert.ok(text.includes('08:30 - 10:05'));
  assert.ok(text.includes('well'));
});

test('设置默认值、保存与 24 个月缓存清理', async () => {
  const env = createSettingsEnv();
  const ctx = {};
  const defaults = await env.store.load(ctx);
  assert.deepEqual(defaults, { hourlyWage: 23.7, jobId: '', onePeriodOneHour: false });
  await env.store.save(ctx, { hourlyWage: 25.5, jobId: ' job-1 ', onePeriodOneHour: true });
  assert.deepEqual(await env.store.load(ctx),
    { hourlyWage: 25.5, jobId: 'job-1', onePeriodOneHour: true });
  const prefsStore = await env.prefs.preferences.getPreferences(ctx, 'workstudy_settings');
  assert.equal(await prefsStore.get('workStudyHourlyWage', 0), 25.5);
  assert.equal(await prefsStore.get('workStudyJobId', ''), 'job-1');
  assert.equal(await prefsStore.get('workStudyOnePeriodOneHour', false), true);

  const monthKeys = [];
  for (let index = 0; index < 26; index++) {
    const date = new Date(Date.UTC(2024, 0 + index, 1));
    const uniqueMonth = `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, '0')}`;
    monthKeys.push(uniqueMonth);
    const saved = await env.store.saveMonth(ctx, {
      month: uniqueMonth,
      jobApplicationId: 'app-1',
      jobName: '岗位',
      brief: { workDays: 1, hourlyWage: 23.7, workingHours: 2, wage: 47.4 },
      items: [],
      accountId: '3120000000',
      lastSyncAt: index + 1
    });
    assert.equal(saved, true);
  }
  const months = await env.store.loadMonths(ctx);
  assert.equal(Object.keys(months).length, 24);
  assert.equal(months[monthKeys[0]], undefined);
  assert.equal(months[monthKeys[1]], undefined);
  assert.ok(months[monthKeys[2]]);
  assert.ok(months[monthKeys[25]]);

  const malformed = env.sanitizeMonthCache({
    month: '2026-09',
    jobApplicationId: 'app-1',
    jobName: '岗位',
    accountId: '3120000000',
    brief: { workDays: -1, hourlyWage: 'x', workingHours: 2, wage: -5 },
    items: [
      { id: 'bad', workDate: '2026-13-40', workingHours: 1 },
      { id: 'ok', jobApplicationId: 'app-1', workDate: '2026-09-07',
        timeSequence: ['09:00 - 10:00', ''], evaluation: 'well', workingHours: 1.5 }
    ],
    lastSyncAt: -9
  });
  assert.ok(malformed);
  assert.equal(malformed.items.length, 1);
  assert.deepEqual(malformed.items[0].timeSequence, ['09:00 - 10:00']);
  assert.equal(malformed.brief.workDays, 0);
  assert.equal(malformed.brief.hourlyWage, 0);
  assert.equal(malformed.brief.wage, 0);
  assert.equal(malformed.lastSyncAt, 0);

  assert.equal(await env.store.saveMonth(ctx, { month: 'bad' }), false);
  const removedMonth = monthKeys[25];
  const keptMonth = monthKeys[24];
  assert.equal(await env.store.clearMonth(ctx, removedMonth), true);
  assert.equal(await env.store.loadMonth(ctx, removedMonth), null);
  assert.ok(await env.store.loadMonth(ctx, keptMonth));
  assert.equal(await env.store.clearAll(ctx), true);
  assert.deepEqual(await env.store.loadMonths(ctx), {});
});

test('本地添加排班与请假撤销（含原调课恢复与陈旧撤销拒绝）', async () => {
  const env = createServiceEnv({ courses: [] });
  const ctx = {};
  const created = await env.service.addLocalShift(ctx, {
    name: ' 图书馆排班 ',
    weekday: 2,
    startPeriod: 5,
    endPeriod: 7,
    weeks: [2, 1, 2, 99],
    room: ' 201 ',
    teacher: ' 张老师 ',
    note: ''
  });
  assert.ok(created.id.startsWith('shift:'));
  assert.equal(created.name, '图书馆排班');
  assert.equal(created.source, 'MANUAL');
  assert.deepEqual(created.weeks, [1, 2]);
  assert.equal(created.room, '201');
  assert.equal(created.teacher, '张老师');
  assert.equal(env.repo.courses.length, 1);
  assert.equal(env.calls.bump, 1);

  await assert.rejects(() => env.service.addLocalShift(ctx, {
    name: '排班', weekday: 1, startPeriod: 3, endPeriod: 2, weeks: [1], room: '', teacher: '', note: ''
  }), /节次/);
  await assert.rejects(() => env.service.addLocalShift(ctx, {
    name: '', weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [1], room: '', teacher: '', note: ''
  }), /名称/);
  await assert.rejects(() => env.service.addLocalShift(ctx, {
    name: '排班', weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [], room: '', teacher: '', note: ''
  }), /周次/);

  const env2 = createServiceEnv({
    courses: [course('shift:1', { name: '排班', weekday: 1, weeks: [1, 2] })]
  });
  const token = await env2.service.cancelShiftOccurrence(ctx, 'shift:1', '2026-09-07');
  assert.equal(token.week, 1);
  assert.equal(token.previous, null);
  assert.equal(env2.repo.exceptions.length, 1);
  assert.equal(env2.repo.exceptions[0].type, 'CANCEL');
  const data = await env2.service.loadMonthData(ctx, '2026-09',
    { hourlyWage: 23.7, jobId: '', onePeriodOneHour: false },
    new Date(2026, 8, 30, 12, 0, 0));
  assert.deepEqual(data.summary.shifts.map((item) => item.date), ['2026-09-14']);

  await assert.rejects(() => env2.service.cancelShiftOccurrence(ctx, 'shift:1', '2026-09-07'),
    /未找到/);
  await env2.service.undoCancelShift(ctx, token);
  assert.equal(env2.repo.exceptions.length, 0);
  const restored = await env2.service.loadMonthData(ctx, '2026-09',
    { hourlyWage: 23.7, jobId: '', onePeriodOneHour: false },
    new Date(2026, 8, 30, 12, 0, 0));
  assert.deepEqual(restored.summary.shifts.map((item) => item.date),
    ['2026-09-07', '2026-09-14']);

  const env3 = createServiceEnv({
    courses: [course('shift:1', { name: '排班', weekday: 1, weeks: [1, 2] })],
    exceptions: [exception('old-reschedule', 'shift:1', 2, 'RESCHEDULE', {
      newWeekday: 3,
      newStartPeriod: 5,
      newEndPeriod: 6,
      newRoom: 'C303'
    })]
  });
  const token2 = await env3.service.cancelShiftOccurrence(ctx, 'shift:1', '2026-09-16');
  assert.ok(token2.previous);
  assert.equal(token2.previous.type, 'RESCHEDULE');
  assert.equal(env3.repo.exceptions[0].type, 'CANCEL');
  await env3.service.undoCancelShift(ctx, token2);
  assert.equal(env3.repo.exceptions[0].type, 'RESCHEDULE');
  assert.equal(env3.repo.exceptions[0].weekday, undefined);
  assert.equal(env3.repo.exceptions[0].newWeekday, 3);
  assert.equal(env3.repo.exceptions[0].newRoom, 'C303');
  const restored2 = await env3.service.loadMonthData(ctx, '2026-09',
    { hourlyWage: 23.7, jobId: '', onePeriodOneHour: false },
    new Date(2026, 8, 30, 12, 0, 0));
  assert.deepEqual(restored2.summary.shifts.map((item) => item.date),
    ['2026-09-07', '2026-09-16']);

  await assert.rejects(() => env3.service.undoCancelShift(ctx, {
    ...token2,
    exceptionId: 'stale-id'
  }), /状态已变化/);
});

test('协议适配器解析包装器并只发送新增字段（无 id、无删除）', async () => {
  const handler = (request) => {
    if (request.route === Cloud.WORK_STUDY_ROUTE_JOBS) {
      return {
        status: 'SUCCESS',
        result: {
          data: [
            { id: 'app-1', status: 'on-duty', job: { id: 'job-9', name: '图书馆助理', is_self_report: true } },
            { id: 'app-2', status: 'on-duty', job: { id: 'job-10', name: '不可自助', is_self_report: false } }
          ]
        }
      };
    }
    if (request.route === Cloud.WORK_STUDY_ROUTE_TIMESHEET_ITEMS) {
      return {
        status: 'SUCCESS',
        result: {
          brief: { work_days: 2, hourly_wage: 23.7, working_hours: 4, wage: 94.8 },
          items: [
            { id: 't1', job_application_id: 'app-1', work_date: '2026-09-07',
              time_sequence: ['09:00 - 10:00'], evaluation: 'well', working_hours: 1.5 }
          ]
        }
      };
    }
    if (request.route === Cloud.WORK_STUDY_ROUTE_TIMESHEET_EDIT) {
      return {
        status: 'SUCCESS',
        result: {
          brief: { workDays: 2, hourlyWage: 23.7, workingHours: 5.5, wage: 130.35 },
          items: [
            { id: 't1', jobApplicationId: 'app-1', workDate: '2026-09-07',
              timeSequence: ['09:00 - 10:00'], evaluation: 'well', workingHours: 1.5 },
            { id: 't2', jobApplicationId: 'app-1', workDate: '2026-09-14',
              timeSequence: ['08:30 - 10:05'], evaluation: 'well', workingHours: 4 }
          ]
        }
      };
    }
    return { status: 'FAIL', result: '未预期路由' };
  };
  const rpc = createRpcHarness(handler);
  const adapter = new Cloud.WorkStudyProtocolAdapter(rpc.transport);
  assert.equal(adapter.isSupported(), true);

  const jobs = await adapter.fetchJobs(50);
  assert.equal(jobs.length, 2);
  assert.equal(jobs[0].isSelfReport, true);
  assert.equal(jobs[1].isSelfReport, false);
  assert.equal(Logic.resolveJobApplication(jobs, '').id, 'app-1');
  assert.equal(Logic.resolveJobApplication(jobs, 'job-9').id, 'app-1');
  assert.equal(Logic.resolveJobApplication(jobs, 'app-2'), null);
  assert.equal(Logic.canSelfReportJob(jobs[1]), false);

  const remote = await adapter.fetchTimesheet('2026-09', 'app-1');
  assert.equal(remote.month, '2026-09');
  assert.equal(remote.jobApplicationId, 'app-1');
  assert.equal(remote.brief.workingHours, 4);
  assert.equal(remote.items.length, 1);
  assert.equal(remote.items[0].workDate, '2026-09-07');
  assert.deepEqual(remote.items[0].timeSequence, ['09:00 - 10:00']);
  assert.equal(remote.items[0].workingHours, 1.5);
  assert.equal(rpc.requests[1].method, 'GET');
  assert.equal(rpc.requests[1].route, Cloud.WORK_STUDY_ROUTE_TIMESHEET_ITEMS);
  assert.deepEqual(rpc.requests[1].query, { month: '2026-09', job_application_id: 'app-1' });

  const submitted = await adapter.submitEntries('2026-09', 'app-1', [{
    workDate: '2026-09-14',
    timeSequence: ['08:30 - 10:05'],
    evaluation: 'well',
    workingHours: 95 / 60
  }], 95 / 60);
  assert.equal(submitted.submittedCount, 1);
  assert.equal(submitted.timesheet.length, 2);
  assert.equal(submitted.brief.workingHours, 5.5);
  const editRequest = rpc.requests[2];
  assert.equal(editRequest.method, 'POST');
  assert.equal(editRequest.route, Cloud.WORK_STUDY_ROUTE_TIMESHEET_EDIT);
  assert.deepEqual(Object.keys(editRequest.body).sort(),
    ['evaluation', 'job_application_id', 'time_sequence', 'work_date']);
  assert.equal(editRequest.body.id, undefined);
  assert.equal(editRequest.body.job_application_id, 'app-1');
  assert.equal(editRequest.body.work_date, '2026-09-14');
  assert.deepEqual(editRequest.body.time_sequence, ['08:30 - 10:05']);
  assert.equal(editRequest.body.evaluation, 'well');
  assert.ok(rpc.requests.every((item) => !item.route.includes('delete')));

  const beforeCount = rpc.requests.length;
  await assert.rejects(() => adapter.submitEntries('2026-09', 'app-1', [{
    workDate: '2026-09-14', timeSequence: [], evaluation: 'well', workingHours: 1
  }]), /时间段/);
  await assert.rejects(() => adapter.submitEntries('2026-09', 'app-1', [{
    workDate: '2026-09-14', timeSequence: ['08:30 - 09:00'], evaluation: '', workingHours: 1
  }]), /考核/);
  await assert.rejects(() => adapter.submitEntries('2026-09', 'app-1', [{
    workDate: 'bad-date', timeSequence: ['08:30 - 09:00'], evaluation: 'well', workingHours: 1
  }]), /日期/);
  assert.equal(rpc.requests.length, beforeCount, '无效条目不应发送请求');

  assert.throws(() => Cloud.parseWorkStudyTimesheet('{bad json', '2026-09', 'app-1'),
    /有效 JSON/);
});

test('解析安全回归：错误/空载荷拒绝、岗位嵌套与在岗筛选、提交明确确认', async () => {
  assert.throws(() => Cloud.parseWorkStudyTimesheet(
    { status: 'FAIL', result: '会话异常' }, '2026-09', 'app-1'), /会话异常/);
  assert.throws(() => Cloud.parseWorkStudyTimesheet(
    { status: 'SUCCESS', result: null }, '2026-09', 'app-1'), /缺少结果/);
  assert.throws(() => Cloud.parseWorkStudyTimesheet(
    { status: 'SUCCESS', result: { items: [] } }, '2026-09', 'app-1'), /工时汇总/);
  assert.throws(() => Cloud.parseWorkStudyTimesheet(
    { status: 'SUCCESS', result: { brief: { workDays: 0 } } }, '2026-09', 'app-1'), /排班记录/);
  assert.throws(() => Cloud.parseWorkStudyTimesheet('', '2026-09', 'app-1'), /响应为空/);

  const parsedJobs = Cloud.parseWorkStudyJobs({
    status: 'SUCCESS',
    result: {
      data: [
        { id: 'app-pending', status: 'pending', job: { id: 'job-p', name: '待审岗位', is_self_report: true } },
        { id: 'app-rejected', status: 'rejected', job: { id: 'job-r', name: '已拒岗位', is_self_report: true } },
        { id: 'app-a', status: 'on-duty', job: { id: 'job-a', name: '岗位A', is_self_report: true } },
        { id: 'app-b', status: 'on-duty', job: { id: 'job-b', name: '岗位B', is_self_report: true } }
      ]
    }
  });
  assert.equal(parsedJobs[2].jobName, '岗位A');
  assert.equal(parsedJobs[2].jobId, 'job-a');
  assert.equal(parsedJobs[2].isSelfReport, true);
  assert.equal(Logic.resolveJobApplication(parsedJobs, ''), null);
  assert.equal(Logic.resolveJobApplication(parsedJobs, 'job-a').id, 'app-a');
  assert.equal(Logic.resolveJobApplication(parsedJobs, 'app-pending'), null);
  assert.equal(Logic.resolveJobApplication(parsedJobs, 'app-rejected'), null);

  const rpc = createRpcHarness(() => ({ status: 'FAIL', result: '业务失败' }));
  const adapter = new Cloud.WorkStudyProtocolAdapter(rpc.transport);
  const entry = {
    workDate: '2026-09-14',
    timeSequence: ['08:30 - 10:05'],
    evaluation: 'well',
    workingHours: 95 / 60
  };
  await assert.rejects(() => adapter.submitEntries('2026-09', 'app-1', [entry], 1),
    /未明确确认报送成功/);
  assert.equal(rpc.requests.length, 1, '提交失败后不得重试');
  const rpcNoStatus = createRpcHarness(() => ({ res: { result: {} } }));
  const adapterNoStatus = new Cloud.WorkStudyProtocolAdapter(rpcNoStatus.transport);
  await assert.rejects(() => adapterNoStatus.submitEntries('2026-09', 'app-1', [entry], 1),
    /未明确确认报送成功/);
  assert.equal(rpcNoStatus.requests.length, 1);
});

test('云端缓存按账号与岗位隔离，未知账号不复用', async () => {
  const env = createSettingsEnv();
  const ctx = {};
  const cacheA = {
    month: '2026-09', jobApplicationId: 'app-a', jobName: '岗位A',
    brief: { workDays: 1, hourlyWage: 23.7, workingHours: 2, wage: 47.4 },
    items: [], accountId: '3120000000', lastSyncAt: 100
  };
  const cacheB = {
    month: '2026-09', jobApplicationId: 'app-b', jobName: '岗位B',
    brief: { workDays: 2, hourlyWage: 23.7, workingHours: 4, wage: 94.8 },
    items: [], accountId: '3120000000', lastSyncAt: 200
  };
  assert.equal(await env.store.saveMonth(ctx, cacheA), true);
  assert.equal(await env.store.saveMonth(ctx, cacheB), true);
  assert.equal((await env.store.loadMonth(ctx, '2026-09', 'app-a')).jobName, '岗位A');
  assert.equal((await env.store.loadMonth(ctx, '2026-09', 'app-b')).jobName, '岗位B');
  assert.equal((await env.store.loadMonth(ctx, '2026-09')).jobApplicationId, 'app-b');
  env.setAccount('other-account');
  assert.equal(await env.store.loadMonth(ctx, '2026-09'), null);
  assert.deepEqual(await env.store.loadMonths(ctx), {});
  assert.equal(await env.store.saveMonth(ctx, { ...cacheA, accountId: '3120000000' }), false);
  env.setAccount('');
  assert.equal(await env.store.loadMonth(ctx, '2026-09'), null);
  env.setAccount('3120000000');
  assert.equal((await env.store.loadMonth(ctx, '2026-09', 'app-a')).jobName, '岗位A');
});

test('不可用适配器默认拒绝且不声明支持', async () => {
  const adapter = new Cloud.UnavailableWorkStudyAdapter();
  assert.equal(adapter.isSupported(), false);
  await assert.rejects(() => adapter.fetchJobs(50), (error) =>
    error instanceof Models.WorkStudyError && error.kind === Models.WorkStudyErrorKind.UNSUPPORTED);
  await assert.rejects(() => adapter.fetchTimesheet('2026-09', 'app-1'), /学工系统接口尚未接入/);
  await assert.rejects(() => adapter.submitEntries('2026-09', 'app-1', [], 0),
    /学工系统接口尚未接入/);
  Cloud.WorkStudyCloudRuntime.resetAdapter();
  assert.equal(Cloud.WorkStudyCloudRuntime.adapter().isSupported(), false);
  const fake = { isSupported: () => true };
  Cloud.WorkStudyCloudRuntime.setAdapter(fake);
  assert.equal(Cloud.WorkStudyCloudRuntime.adapter(), fake);
  Cloud.WorkStudyCloudRuntime.resetAdapter();
  assert.equal(Cloud.WorkStudyCloudRuntime.adapter().isSupported(), false);
  assert.ok(Models.WORK_STUDY_OFFICIAL_PORTAL_URL.includes('ehall.gdut.edu.cn'));
});

test('云端刷新解析岗位（需 is_self_report）并保存/回退缓存', async () => {
  const env = createServiceEnv({
    courses: [course('shift:mon', { weekday: 1, weeks: [1, 2, 3] })]
  });
  const ctx = {};
  const cached = {
    month: '2026-09',
    jobApplicationId: 'cached-app',
    jobName: '缓存岗位',
    brief: { workDays: 1, hourlyWage: 23.7, workingHours: 1, wage: 23.7 },
    items: [{
      id: 'old', jobApplicationId: 'cached-app', workDate: '2026-09-07',
      timeSequence: ['08:30 - 10:05'], evaluation: 'well', workingHours: 95 / 60
    }],
    accountId: '3120000000',
    lastSyncAt: 100
  };
  assert.equal(await env.store.saveMonth(ctx, cached), true);

  const offline = await env.service.refreshMonth(ctx, '2026-09', null);
  assert.equal(offline.supported, false);
  assert.equal(offline.fromCache, true);
  assert.ok(offline.remote);
  assert.equal(offline.remote.jobName, '缓存岗位');
  assert.ok(offline.error.length > 0);

  const fake1 = createFakeAdapter({
    jobs: [
      { id: 'app-no', jobId: 'job-no', jobName: '不可自助', status: 'on-duty', isSelfReport: false, createdAt: '', updatedAt: '' },
      { id: 'app-yes', jobId: 'job-yes', jobName: '图书馆助理', status: 'on-duty', isSelfReport: true, createdAt: '', updatedAt: '' }
    ],
    months: {
      '2026-09': {
        month: '2026-09', jobApplicationId: '', jobName: '', brief: { workDays: 2, hourlyWage: 0, workingHours: 4, wage: 0 },
        items: [{ id: 't1', jobApplicationId: 'app-yes', workDate: '2026-09-07',
          timeSequence: ['09:00 - 10:00'], evaluation: 'well', workingHours: 2 }]
      }
    }
  });
  const refreshed = await env.service.refreshMonth(ctx, '2026-09', fake1.adapter);
  assert.equal(refreshed.supported, true);
  assert.equal(refreshed.error, '');
  assert.equal(refreshed.fromCache, false);
  assert.equal(fake1.calls.fetch[0].jobApplicationId, 'app-yes');
  assert.equal(refreshed.remote.jobApplicationId, 'app-yes');
  assert.equal(refreshed.remote.jobName, '图书馆助理');
  assert.equal(refreshed.remote.brief.hourlyWage, 23.7);
  assert.equal(refreshed.remote.brief.wage, 4 * 23.7);
  const saved = await env.store.loadMonth(ctx, '2026-09');
  assert.equal(saved.jobApplicationId, 'app-yes');
  assert.equal(saved.items.length, 1);

  const fakeNone = createFakeAdapter({
    jobs: [{ id: 'app-no', jobId: 'job-no', jobName: '不可自助', status: 'on-duty', isSelfReport: false, createdAt: '', updatedAt: '' }]
  });
  const rejected = await env.service.refreshMonth(ctx, '2026-09', fakeNone.adapter);
  assert.ok(rejected.error.includes('is_self_report=true'));
  assert.equal(rejected.remote.jobApplicationId, 'app-yes', '失败时回退缓存且不覆盖');
  assert.equal(fakeNone.calls.fetch.length, 0);

  const fakeFail = createFakeAdapter({ failFetch: new Error('网络断开') });
  const failed = await env.service.refreshMonth(ctx, '2026-09', fakeFail.adapter);
  assert.equal(failed.error, '网络断开');
  assert.equal(failed.fromCache, true);
  assert.equal(failed.remote.jobApplicationId, 'app-yes');
});

test('补报预览/确认严格单调、跳过已有日期、绝不删除并可幂等重试', async () => {
  const env = createServiceEnv({
    courses: [course('shift:mon', { weekday: 1, weeks: [1, 2, 3] })]
  });
  const ctx = {};
  const now = new Date(2026, 8, 15, 12, 0, 0);
  const fake = createFakeAdapter({
    months: {
      '2026-09': {
        month: '2026-09',
        jobApplicationId: 'app-1',
        jobName: '图书馆助理',
        brief: { workDays: 1, hourlyWage: 23.7, workingHours: 95 / 60, wage: (95 / 60) * 23.7 },
        items: [{
          id: 'existing-1',
          jobApplicationId: 'app-1',
          workDate: '2026-09-07',
          timeSequence: ['08:30 - 10:05'],
          evaluation: 'well',
          workingHours: 95 / 60
        }]
      }
    }
  });

  const preview = await env.service.previewSubmission(
    ctx, '2026-09', false, false, 'well', fake.state.months['2026-09'], now);
  assert.equal(preview.remoteKnown, true);
  assert.equal(preview.plan.allowed, true);
  assert.deepEqual(preview.plan.toSubmit.map((entry) => entry.workDate), ['2026-09-14']);
  assert.deepEqual(preview.plan.toDeleteIds, []);
  approx(preview.plan.localHours, 190 / 60, 1e-6, '截至今日本地工时');

  const previewFuture = await env.service.previewSubmission(
    ctx, '2026-09', true, false, 'well', fake.state.months['2026-09'], now);
  assert.deepEqual(previewFuture.plan.toSubmit.map((entry) => entry.workDate),
    ['2026-09-14', '2026-09-21']);

  const unknownRemotePreview = await env.service.previewSubmission(
    ctx, '2026-09', false, false, 'well', null, now);
  assert.equal(unknownRemotePreview.remoteKnown, false);
  assert.deepEqual(unknownRemotePreview.plan.toSubmit.map((entry) => entry.workDate),
    ['2026-09-07', '2026-09-14']);

  const outcome = await env.service.confirmSubmission(
    ctx, '2026-09', false, false, 'well', fake.adapter, now);
  assert.equal(outcome.submittedCount, 1);
  assert.deepEqual(outcome.entries.map((entry) => entry.workDate), ['2026-09-14']);
  assert.equal(fake.calls.submit.length, 1);
  assert.equal(fake.calls.submit[0].jobApplicationId, 'app-1');
  assert.deepEqual(fake.calls.submit[0].entries.map((entry) => entry.workDate), ['2026-09-14']);
  assert.equal(fake.calls.deleteCalls, 0);
  approx(fake.calls.submit[0].localTotalHours, 190 / 60, 1e-6, '提交时本地工时');
  assert.equal(fake.state.months['2026-09'].items.length, 2);

  await assert.rejects(() => env.service.confirmSubmission(
    ctx, '2026-09', false, false, 'well', fake.adapter, now), /未超过云端工时/);
  assert.equal(fake.calls.submit.length, 1, '再次确认不得覆盖已有远端日期');

  const higherFake = createFakeAdapter({
    months: {
      '2026-09': {
        month: '2026-09', jobApplicationId: 'app-1', jobName: '图书馆助理',
        brief: { workDays: 3, hourlyWage: 23.7, workingHours: 10, wage: 237 },
        items: []
      }
    }
  });
  await assert.rejects(() => env.service.confirmSubmission(
    ctx, '2026-09', false, false, 'well', higherFake.adapter, now), /未超过云端工时/);
  assert.equal(higherFake.calls.submit.length, 0);

  const unsupported = await env.service.refreshMonth(
    ctx, '2026-09', new Cloud.UnavailableWorkStudyAdapter());
  assert.equal(unsupported.supported, false);
  await assert.rejects(() => env.service.confirmSubmission(
    ctx, '2026-09', false, false, 'well', new Cloud.UnavailableWorkStudyAdapter(), now),
    /不能写入云端/);

  const failFake = createFakeAdapter({
    months: {
      '2026-09': {
        month: '2026-09', jobApplicationId: 'app-1', jobName: '图书馆助理',
        brief: { workDays: 1, hourlyWage: 23.7, workingHours: 1, wage: 23.7 },
        items: [{
          id: 'e', jobApplicationId: 'app-1', workDate: '2026-09-07',
          timeSequence: ['08:30 - 10:05'], evaluation: 'well', workingHours: 95 / 60
        }]
      }
    },
    failSubmit: new Error('写入失败')
  });
  await assert.rejects(() => env.service.confirmSubmission(
    ctx, '2026-09', false, false, 'well', failFake.adapter, now), /报送结果未确认.*写入失败/);
  assert.equal(failFake.state.months['2026-09'].items.length, 1);
  const cachedAfterFailure = await env.store.loadMonth(ctx, '2026-09');
  assert.ok(cachedAfterFailure);
  assert.equal(cachedAfterFailure.items.find((item) => item.workDate === '2026-09-14'), undefined);

  const failFetchFake = createFakeAdapter({ failFetch: new Error('断网') });
  await assert.rejects(() => env.service.confirmSubmission(
    ctx, '2026-09', false, false, 'well', failFetchFake.adapter, now), /无法核对云端最新工时/);
  assert.equal(failFetchFake.calls.submit.length, 0);
});

test('页面导出接口与安全边界（不改路由/导入文件）', async () => {
  const source = fs.readFileSync(
    path.join(MAIN_ETS, 'pages/workstudy/WorkStudyPage.ets'), 'utf8');
  assert.ok(source.includes('export struct WorkStudyPage'));
  assert.ok(source.includes('onOpenSync: () => void'));
  assert.ok(source.includes('onOpenImport: () => void'));
  assert.ok(source.includes('this.onOpenImport()'));
  assert.ok(source.includes('WorkStudyCloudRuntime.adapter()'));
  assert.ok(source.includes('官方入口核对'));
  assert.ok(source.includes('复制核对清单'));
  assert.ok(!source.includes('xsgl.gdut.edu.cn'));
  assert.ok(!source.includes('@kit.NetworkKit'));
  const serviceFiles = fs.readdirSync(path.join(MAIN_ETS, 'services/workstudy'));
  for (const file of serviceFiles) {
    if (!file.endsWith('.ets')) {
      continue;
    }
    const text = fs.readFileSync(path.join(MAIN_ETS, 'services/workstudy', file), 'utf8');
    assert.ok(!text.includes('@kit.NetworkKit'), `${file} 不应直接发起未验证物理路径请求`);
    assert.ok(!text.includes('https://xsgl'), `${file} 不应猜测 xsgl 域名`);
  }
});

test('页面视觉约束：语义底色/状态色、材质卡与 >=40 原生按钮', () => {
  const work = fs.readFileSync(
    path.join(MAIN_ETS, 'pages/workstudy/WorkStudyPage.ets'), 'utf8');
  const importPage = fs.readFileSync(
    path.join(MAIN_ETS, 'pages/workstudy/ShiftImportPage.ets'), 'utf8');

  function methodArguments(source, method) {
    const results = [];
    const needle = `.${method}(`;
    let index = 0;
    while ((index = source.indexOf(needle, index)) >= 0) {
      const open = index + needle.length - 1;
      let depth = 0;
      let cursor = open;
      for (; cursor < source.length; cursor++) {
        const ch = source[cursor];
        if (ch === '(') {
          depth++;
        } else if (ch === ')') {
          depth--;
          if (depth === 0) {
            break;
          }
        }
      }
      assert.ok(cursor < source.length, `${method} 调用括号未闭合`);
      results.push(source.slice(open + 1, cursor));
      index = cursor + 1;
    }
    return results;
  }

  function materialCardCount(source) {
    const needle = ".backgroundColor($r('app.color.profile_card_bg'))";
    let count = 0;
    let at = 0;
    while ((at = source.indexOf(needle, at)) >= 0) {
      count++;
      const chainTail = source.slice(at, at + 160);
      assert.ok(chainTail.includes(
        '.backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)'),
        'profile_card_bg 卡片应使用 COMPONENT_ULTRA_THICK 材质');
      at += needle.length;
    }
    return count;
  }

  function nativeButtonHeights(source) {
    const buttons = [];
    const pattern = /(^|[^\w])(PasteButton|Button)\s*\(/g;
    let match;
    while ((match = pattern.exec(source)) !== null) {
      const callStart = match.index + match[1].length;
      const open = source.indexOf('(', callStart);
      let depth = 0;
      let cursor = open;
      for (; cursor < source.length; cursor++) {
        const ch = source[cursor];
        if (ch === '(') {
          depth++;
        } else if (ch === ')') {
          depth--;
          if (depth === 0) {
            break;
          }
        }
      }
      assert.ok(cursor < source.length, `${match[2]} 调用括号未闭合`);
      let chainEnd = cursor + 1;
      while (true) {
        let i = chainEnd;
        while (i < source.length && /\s/.test(source[i])) {
          i++;
        }
        if (source[i] !== '.') {
          break;
        }
        i++;
        while (i < source.length && /[A-Za-z0-9_]/.test(source[i])) {
          i++;
        }
        while (i < source.length && /\s/.test(source[i])) {
          i++;
        }
        if (source[i] !== '(') {
          break;
        }
        let callDepth = 0;
        for (; i < source.length; i++) {
          if (source[i] === '(') {
            callDepth++;
          } else if (source[i] === ')') {
            callDepth--;
            if (callDepth === 0) {
              i++;
              break;
            }
          }
        }
        chainEnd = i;
      }
      const chain = source.slice(cursor + 1, chainEnd);
      const heightMatch = chain.match(/\.height\(\s*(\d+(?:\.\d+)?)\s*\)/);
      assert.ok(heightMatch, `${match[2]} 缺少显式数字高度`);
      buttons.push({
        label: source.slice(callStart, Math.min(cursor + 1, callStart + 48))
          .replace(/\s+/g, ' '),
        height: Number(heightMatch[1])
      });
      pattern.lastIndex = cursor + 1;
    }
    return buttons;
  }

  const literalColor = /#[0-9a-fA-F]{3,8}\b|\brgba?\s*\(|\bhsla?\s*\(/;
  for (const [label, source] of [['WorkStudyPage', work], ['ShiftImportPage', importPage]]) {
    for (const method of ['backgroundColor', 'fontColor']) {
      const args = methodArguments(source, method);
      assert.ok(args.length > 0, `${label} 应使用 ${method}`);
      for (const arg of args) {
        assert.equal(literalColor.test(arg), false,
          `${label} ${method} 不应硬编码浅色底或状态色：${arg}`);
      }
    }
    assert.ok(source.includes("$r('app.color.status_fail')"),
      `${label} 错误状态应使用语义状态色`);
    assert.ok(source.includes("$r('app.color.status_blocked')"),
      `${label} 阻塞状态应使用语义状态色`);
  }

  assert.ok(materialCardCount(work) >= 4, 'WorkStudyPage 材质卡片不足');
  assert.ok(materialCardCount(importPage) >= 2, 'ShiftImportPage 材质卡片不足');

  assert.ok(work.includes(
    "import { RoundIconButton } from '../../components/RoundIconButton';"));
  assert.equal((work.match(/RoundIconButton\(\{/g) || []).length, 2);
  assert.ok(work.includes("icon: $r('sys.symbol.chevron_left')"));
  assert.ok(work.includes("icon: $r('sys.symbol.chevron_right')"));
  const sheetAt = work.indexOf(
    '.bindSheet(this.showSheet, this.sheetBuilder(), {');
  assert.ok(sheetAt >= 0);
  const sheetEnd = work.indexOf('onDisappear:', sheetAt);
  assert.ok(sheetEnd > sheetAt);
  assert.ok(work.slice(sheetAt, sheetEnd).includes(
    'blurStyle: BlurStyle.COMPONENT_ULTRA_THICK'));

  const workButtons = nativeButtonHeights(work);
  const importButtons = nativeButtonHeights(importPage);
  assert.ok(workButtons.length >= 10, 'WorkStudyPage 原生按钮数量异常');
  assert.ok(importButtons.length >= 4, 'ShiftImportPage 原生按钮数量异常');
  for (const item of workButtons.concat(importButtons)) {
    assert.ok(Number.isFinite(item.height) && item.height >= 40,
      `原生按钮高度应 >= 40：${item.label} -> ${item.height}`);
  }
});

async function main() {
  let failed = 0;
  for (const [name, run] of tests) {
    try {
      await run();
      console.log(`PASS  ${name}`);
    } catch (error) {
      failed++;
      console.log(`FAIL  ${name}`);
      console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 5).join('\n      ') : error}`);
    }
  }
  console.log(`\n${tests.length - failed} passed, ${failed} failed`);
  if (failed > 0) {
    process.exitCode = 1;
  }
}

module.exports = { tests };

if (require.main === module) {
  main().catch((error) => {
    console.error(error);
    process.exitCode = 1;
  });
}
