'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  MAIN_ETS,
  createLoader,
  createUtilKit,
  fixture
} = require('./harness.cjs');

function cst(year, month, day, hour, minute) {
  return Date.UTC(year, month - 1, day, hour, minute) - 8 * 60 * 60 * 1000;
}

function createMemoryStorage() {
  const map = new Map();
  return {
    map,
    get(key) {
      return map.get(key);
    },
    setOrCreate(key, value) {
      map.set(key, value);
    }
  };
}

function installStorage() {
  const previous = global.AppStorage;
  const storage = createMemoryStorage();
  global.AppStorage = storage;
  return {
    storage,
    restore() {
      if (previous === undefined) {
        delete global.AppStorage;
      } else {
        global.AppStorage = previous;
      }
    }
  };
}

function makeActivity(overrides) {
  return {
    id: 9001,
    name: '测试活动',
    host: '测试主办方',
    campusId: 1,
    topGroupId: 11,
    groupId: 1101,
    groupName: '测试社团',
    isLabour: false,
    periods: 1.5,
    address: '测试地点 A101',
    startTimeIso: '',
    startTimeText: '',
    startTimeMs: cst(2025, 12, 20, 14, 0),
    endTimeIso: '',
    endTimeText: '',
    endTimeMs: cst(2025, 12, 20, 16, 0),
    applyStartTimeIso: '',
    applyStartTimeText: '',
    applyStartTimeMs: cst(2025, 12, 1, 8, 0),
    applyEndTimeIso: '',
    applyEndTimeText: '',
    applyEndTimeMs: cst(2025, 12, 19, 23, 59),
    applyType: '个人报名',
    capacity: 50,
    enrolled: 12,
    applyStatus: '报名中',
    activityStatus: 'upcoming',
    coverUrl: '',
    isApplyNeedAudit: true,
    isApplied: false,
    ...(overrides || {})
  };
}

function makeOpenActivity(overrides) {
  return makeActivity({
    startTimeMs: cst(2099, 12, 20, 14, 0),
    endTimeMs: cst(2099, 12, 20, 16, 0),
    applyStartTimeMs: cst(2020, 12, 1, 8, 0),
    applyEndTimeMs: cst(2099, 12, 19, 23, 59),
    applyStatus: '报名中',
    activityStatus: 'upcoming',
    ...(overrides || {})
  });
}

function createErkeSimulation() {
  const termFirst = {
    id: 202501, start_year: 2025, end_year: 2026,
    school_year: '2025-2026', term: 1
  };
  const termSecond = {
    id: 202502, start_year: 2025, end_year: 2026,
    school_year: '2025-2026', term: 2
  };
  const moduleDefs = [
    { id: 1, name: '思想成长', min: 0, max: 4, ratio: 1.5, maxCredit: 2,
      values: [1.5, 1, 0.5], term: termFirst },
    { id: 2, name: '实践公益', min: 0, max: 2, ratio: 1.25, maxCredit: 1,
      values: [1.5, 1], term: termSecond },
    { id: 3, name: '创新创业', min: 0, max: 5, ratio: 0.6, maxCredit: 2.5,
      values: [1, 0.5, 0.5, 1], term: termFirst },
    { id: 4, name: '文化艺术', min: 0, max: 2, ratio: 0, maxCredit: 1,
      values: [0.5], term: termSecond },
    { id: 5, name: '劳动教育', min: 0, max: 3, ratio: 0.83, maxCredit: 1.5,
      values: [1, 0.5, 0.5, 0.5], term: termFirst }
  ];
  let nextDetailId = 5001;
  const modules = [];
  const moduleDetails = [];
  for (const def of moduleDefs) {
    const details = def.values.map((value, index) => {
      const id = nextDetailId++;
      const periodableId = 8000 + id;
      return {
        id,
        periodable_type: 'activity',
        periodable_id: periodableId,
        term_id: def.term.id,
        top_activity_group_id: def.id,
        activity_group_id: def.id * 100 + index + 1,
        participate_record_id: 7000 + id,
        periods: value,
        is_active: true,
        created_at: '2025-12-01T02:00:00.000000Z',
        school_year: '2025-2026',
        created_at_datetime: '2025-12-01 10:00:00',
        term: {
          id: def.term.id,
          start_year: def.term.start_year,
          end_year: def.term.end_year,
          school_year: def.term.school_year,
          term: def.term.term
        },
        periodable: {
          id: periodableId,
          name: `${def.name}活动${index + 1}`,
          started_at_datetime: '2025-12-01 09:00:00'
        }
      };
    });
    moduleDetails.push(details);
    modules.push({
      id: def.id,
      parent_id: 0,
      name: def.name,
      min_periods_in_uni: def.min,
      max_periods_in_uni: def.max,
      is_active: true,
      ratio: def.ratio,
      max_credit: def.maxCredit,
      periods: details,
      children: [],
      rules: [{ id: def.id * 10 + 1, name: '仿真规则' }]
    });
  }
  const groupOf = (id, name, items, periods, min, max, ratio, maxCredit) => ({
    id,
    parent_id: 0,
    name,
    min_periods_in_uni: min,
    max_periods_in_uni: max,
    ratio,
    max_credit: maxCredit,
    items,
    periods
  });
  const periodGroups = [
    groupOf(1, '思想成长', moduleDetails[0].concat(moduleDetails[1]), 5.5, 0, 4, 1.5, 2),
    groupOf(2, '实践公益', moduleDetails[2], 3, 0, 5, 0.6, 2.5),
    groupOf(3, '空分组', [], 0, 0, 0, 0, 0),
    groupOf(4, '劳动教育', moduleDetails[3].concat(moduleDetails[4]), 3, 0, 3, 0.83, 1.5)
  ];
  const overview = {
    name: '仿真学生',
    campus_id: 3,
    entry_year: 2023,
    status: '在读',
    periods: 11.5,
    labour_periods: 2.5,
    activities_count: 9,
    can_use_labour: true,
    college: { id: 21, name: '仿真学院' },
    major: { id: 31, name: '仿真专业', year_limit: 4 }
  };
  const course = {
    items: modules,
    total_labour_periods: 2.5,
    can_use_labour: true
  };
  const activityOne = {
    id: 9101,
    activity_group_id: 2101,
    top_activity_group_id: 21,
    host: '仿真主办方',
    campus_id: 2,
    department_id: 41,
    stu_org_id: 51,
    name: '仿真活动一',
    started_at: '2025-12-20T06:00:00.000000Z',
    ended_at: '2025-12-20T08:00:00.000000Z',
    address: '仿真地点 A101',
    periods: 2,
    content: '仿真活动详情正文，仅用于离线解析。',
    cover: { url: 'https://example.invalid/cover-a.jpg', path: '/storage/cover-a.jpg' },
    apply_type: '个人报名',
    is_apply_need_audit: true,
    apply_started_at: '2025-12-01T00:00:00.000000Z',
    apply_ended_at: '2025-12-19T15:59:00.000000Z',
    apply_limit: 60,
    is_location_limit: true,
    is_labour: false,
    participate_way: '线下参与',
    participate_type: '讲座',
    started_at_datetime: '2025-12-20 14:00:00',
    ended_at_datetime: '2025-12-20 16:00:00',
    apply_started_at_datetime: '2025-12-01 08:00:00',
    apply_ended_at_datetime: '2025-12-19 23:59:00',
    apply_status: '报名中',
    activity_status: 'upcoming',
    stu_org: { id: 51, name: '仿真社团' },
    department: { id: 41, name: '仿真部门' },
    group: { id: 2101, name: '仿真活动分组' }
  };
  const activityTwo = {
    id: 9102,
    activity_group_id: 2102,
    top_activity_group_id: 21,
    host: '仿真志愿队',
    campus_id: 4,
    department_id: 42,
    stu_org_id: 52,
    name: '仿真活动二',
    started_at: '2025-12-21T02:30:00.123456Z',
    ended_at: '2025-12-21T04:30:00.654321Z',
    address: '仿真地点 B202',
    periods: 1.5,
    content: '仿真活动二详情。',
    cover: { url: '', path: '/storage/cover-b.jpg' },
    apply_type: '团队报名',
    is_apply_need_audit: false,
    apply_started_at: '2025-12-02T01:00:00.000000Z',
    apply_ended_at: '2025-12-20T10:00:00.000000Z',
    apply_limit: 0,
    is_location_limit: false,
    is_labour: true,
    participate_way: '线上参与',
    participate_type: '培训',
    apply_started_at_datetime: '2025-12-02 09:00:00',
    apply_ended_at_datetime: '2025-12-20 18:00:00',
    apply_status: '已报名',
    activity_status: 'in_progress',
    stu_org: { id: 52, name: '仿真志愿队' },
    department: { id: 42, name: '仿真部门二' },
    group: { id: 2102, name: '仿真志愿分组' }
  };
  const activityPage = {
    current_page: 2,
    data: [activityOne, activityTwo],
    last_page: 4,
    per_page: 45,
    total: 135
  };
  const detail = Object.assign({}, activityOne, {
    students_count: 37,
    colleges: [
      { id: 1, name: '仿真学院A' },
      { id: 2, name: '仿真学院B' }
    ],
    student: {
      id: 93001, name: '隐私学生甲', phone: '13800000000',
      student_no: 'PRIVATE-SNO-001'
    },
    students: [
      { id: 93001, name: '隐私学生甲', phone: '13800000000',
        student_no: 'PRIVATE-SNO-001' },
      { id: 93002, name: '隐私学生乙', phone: '13900000000',
        student_no: 'PRIVATE-SNO-002' }
    ]
  });
  return {
    overview, course, periodGroups, activityOne, activityTwo,
    activityPage, detail, modules, moduleDetails
  };
}

function ok(result, code) {
  return {
    responseCode: 200,
    result: JSON.stringify({ code: code === undefined ? 200 : code, result: result })
  };
}

function rawResponse(body, responseCode) {
  return { responseCode: responseCode === undefined ? 200 : responseCode, result: body };
}

function realEnvelope(result, status) {
  return rawResponse(JSON.stringify({
    status: status === undefined ? 200 : status,
    result: result
  }), 200);
}

function settle(promise) {
  return promise.then(
    (value) => ({ ok: true, value }),
    (error) => ({ ok: false, error })
  );
}

async function waitUntil(predicate, label) {
  for (let i = 0; i < 50; i++) {
    if (predicate()) {
      return;
    }
    await new Promise((resolve) => setTimeout(resolve, 0));
  }
  throw new Error(`等待超时：${label}`);
}

function createErkeEnv(options) {
  const opts = options || {};
  const loader = createLoader();
  const state = {
    requests: [],
    responses: [],
    loginCalls: [],
    credLoads: 0,
    destroyed: 0,
    credentials: opts.credentials === undefined
      ? { username: 'test-user-1', password: 'test-password-1' }
      : opts.credentials,
    tokenSource: opts.tokenSource || ((username, password, count) => `sample-token-${count}`)
  };

  const fakeHttp = {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      return {
        request(url, requestOptions) {
          state.requests.push({ url, options: requestOptions });
          const next = state.responses.shift();
          if (next === undefined) {
            return Promise.reject(new Error('no mock response queued'));
          }
          if (typeof next === 'function') {
            const result = next(url, requestOptions);
            if (result && result.reject !== undefined) {
              return Promise.reject(new Error(String(result.reject)));
            }
            return Promise.resolve(result);
          }
          if (next.reject !== undefined) {
            return Promise.reject(new Error(String(next.reject)));
          }
          return Promise.resolve(next);
        },
        destroy() {
          state.destroyed++;
        }
      };
    }
  };
  loader.provide('@kit.NetworkKit', { http: fakeHttp });
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', createUtilKit());

  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        state.credLoads++;
        return state.credentials;
      },
      async save() {},
      async clear() {}
    },
    SavedCredentials: class SavedCredentials {}
  });
  loader.mock('services/jxfw/CasLoginService', {
    CasLoginService: {
      async loginForErke(username, password) {
        state.loginCalls.push({ username, password });
        const token = state.tokenSource(username, password, state.loginCalls.length);
        if (token instanceof Error) {
          throw token;
        }
        return token;
      }
    }
  });
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      async getCurrentSemester() {
        return null;
      },
      async listEvents() {
        return [];
      },
      async getEvent() {
        return null;
      },
      async upsertEvent() {}
    }
  });

  return { loader, state };
}

function loadCore(loader) {
  return {
    models: loader.load('services/erke/ErkeModels'),
    logic: loader.load('services/erke/ErkeLogic'),
    parser: loader.load('services/erke/ErkeParser'),
    schedule: loader.load('services/erke/ErkeSchedule'),
    session: loader.load('services/erke/ErkeSession'),
    auth: loader.load('services/erke/ErkeAuthService'),
    client: loader.load('services/erke/ErkeClient'),
    service: loader.load('services/erke/ErkeService')
  };
}

const tests = [
  ['二课纯逻辑：时间解析、学时格式、校区与状态判断', async () => {
    const loader = createLoader();
    const logic = loader.load('services/erke/ErkeLogic');
    const models = loader.load('services/erke/ErkeModels');

    const expected = cst(2025, 12, 20, 14, 0);
    assert.equal(logic.parseErkeDateTime('2025-12-20 14:00'), expected);
    assert.equal(logic.parseErkeDateTime('2025-12-20T14:00:00+08:00'), expected);
    assert.equal(logic.parseErkeDateTime('2025-12-20T06:00:00Z'), expected);
    assert.equal(logic.parseErkeDateTime(expected), expected);
    assert.equal(logic.parseErkeDateTime('2025-02-30 10:00'), 0);
    assert.equal(logic.parseErkeDateTime('not-a-date'), 0);
    assert.equal(logic.parseErkeDateTime(''), 0);
    assert.equal(logic.parseErkeDateTime(0), 0);
    assert.equal(logic.formatErkeDateTime(expected), '2025-12-20 14:00');
    assert.equal(logic.formatErkeDateTime(0, '原始时间'), '原始时间');
    assert.equal(logic.formatErkeDateTime(0), '');

    assert.equal(logic.formatErkePeriods(1.5), '1.5');
    assert.equal(logic.formatErkePeriods(2), '2');
    assert.equal(logic.formatErkePeriods(0.1 + 0.2), '0.3');
    assert.equal(logic.formatErkePeriods(1.256), '1.26');
    assert.equal(logic.formatErkePeriods(Number.NaN), '0');
    assert.equal(logic.formatErkePeriods(-0), '0');

    assert.equal(logic.erkeCampusLabel(0), '全部校区');
    assert.equal(logic.erkeCampusLabel(1), '大学城校区');
    assert.equal(logic.erkeCampusLabel(5), '揭阳校区');
    assert.equal(logic.erkeCampusLabel(9), '校区 9');

    const activities = [
      makeActivity({ id: 1, campusId: 9, startTimeMs: 1000, endTimeMs: 2000 }),
      makeActivity({ id: 2, campusId: 1, startTimeMs: 1000, endTimeMs: 2000 }),
      makeActivity({ id: 3, campusId: 3, startTimeMs: 1000, endTimeMs: 2000 }),
      makeActivity({ id: 4, campusId: 9, startTimeMs: 1000, endTimeMs: 2000 })
    ];
    assert.deepEqual(logic.buildErkeCampusFilterIds(3, activities), [3, 0, 1, 2, 4, 5, 9]);
    assert.deepEqual(logic.buildErkeCampusFilterIds(0, []), [0, 1, 2, 3, 4, 5]);
    assert.deepEqual(
      logic.filterErkeActivitiesByCampus(activities, 9).map((item) => item.id), [1, 4]);
    assert.equal(logic.filterErkeActivitiesByCampus(activities, 0).length, 4);
    assert.equal(logic.filterErkeActivitiesByKeyword(activities, '测试主办方').length, 4);
    assert.equal(logic.filterErkeActivitiesByKeyword(activities, '不存在').length, 0);

    const merged = logic.mergeErkeActivities(
      [makeActivity({ id: 1, name: '旧' })],
      [makeActivity({ id: 1, name: '新' }), makeActivity({ id: 2, name: '二' })]);
    assert.equal(merged.length, 2);
    assert.equal(merged[0].name, '旧');

    const visual = makeActivity({
      startTimeMs: cst(2025, 12, 20, 14, 0),
      endTimeMs: cst(2025, 12, 20, 16, 0)
    });
    assert.equal(logic.resolveErkeActivityVisualState(visual, cst(2025, 12, 20, 13, 0)),
      models.ErkeActivityVisualState.UPCOMING);
    assert.equal(logic.resolveErkeActivityVisualState(visual, cst(2025, 12, 20, 15, 0)),
      models.ErkeActivityVisualState.ONGOING);
    assert.equal(logic.resolveErkeActivityVisualState(visual, cst(2025, 12, 20, 16, 0)),
      models.ErkeActivityVisualState.ENDED);
    assert.equal(logic.resolveErkeActivityVisualState(
      makeActivity({ startTimeMs: 0, endTimeMs: 0, activityStatus: 'finished' })),
      models.ErkeActivityVisualState.ENDED);
    assert.equal(logic.resolveErkeActivityVisualState(
      makeActivity({ startTimeMs: 0, endTimeMs: 0, activityStatus: 'in_progress' })),
      models.ErkeActivityVisualState.ONGOING);
    assert.equal(logic.resolveErkeActivityVisualState(
      makeActivity({ startTimeMs: 0, endTimeMs: 0, activityStatus: 'active' })),
      models.ErkeActivityVisualState.ONGOING);

    const applyNow = cst(2025, 12, 10, 12, 0);
    const canApply = makeActivity();
    assert.equal(logic.resolveErkeApplyState(canApply, applyNow),
      models.ErkeApplyState.CAN_APPLY);
    assert.equal(logic.resolveErkeApplyState(canApply, applyNow, true),
      models.ErkeApplyState.APPLIED);
    assert.equal(logic.resolveErkeApplyState(
      makeActivity({ applyStatus: '已报名' }), applyNow), models.ErkeApplyState.APPLIED);
    assert.equal(logic.resolveErkeApplyState(
      makeActivity({ capacity: 20, enrolled: 20 }), applyNow), models.ErkeApplyState.FULL);
    assert.equal(logic.resolveErkeApplyState(
      makeActivity({ applyStartTimeMs: cst(2025, 12, 11, 8, 0) }), applyNow),
      models.ErkeApplyState.NOT_STARTED);
    assert.equal(logic.resolveErkeApplyState(
      makeActivity({ applyEndTimeMs: cst(2025, 12, 9, 8, 0) }), applyNow),
      models.ErkeApplyState.CLOSED);
    assert.equal(logic.resolveErkeApplyState(
      makeActivity({
        startTimeMs: cst(2025, 11, 30, 14, 0),
        endTimeMs: cst(2025, 11, 30, 16, 0)
      }), applyNow),
      models.ErkeApplyState.CLOSED);
    assert.equal(logic.erkeApplyStateLabel(models.ErkeApplyState.CAN_APPLY), '报名');
    assert.equal(logic.erkeApplyStateLabel(models.ErkeApplyState.APPLIED), '已报名');
    assert.equal(logic.erkeApplyStateLabel(models.ErkeApplyState.FULL), '名额已满');
    assert.equal(logic.erkeApplyStateLabel(models.ErkeApplyState.NOT_STARTED), '报名未开始');
    assert.equal(logic.erkeApplyStateLabel(models.ErkeApplyState.CLOSED), '报名已结束');
    assert.equal(logic.erkeApplyDisabled(models.ErkeApplyState.CAN_APPLY), false);
    assert.equal(logic.erkeApplyDisabled(models.ErkeApplyState.FULL), true);

    assert.equal(logic.buildErkeMyActivityQueryString(2, 45), 'page=2&pageSize=45');
    const query = {
      keyword: '讲座 活动',
      status: models.ErkeActivityStatusFilter.APPLYING,
      sort: models.ErkeActivitySort.MOST_PERIODS,
      campusId: 3,
      pageSize: 45
    };
    assert.equal(logic.buildErkeActivityQueryString(query, 2),
      'page=2&pageSize=45&keyword=%E8%AE%B2%E5%BA%A7%20%E6%B4%BB%E5%8A%A8&status=1&sortType=3&campusId=3');
    assert.equal(logic.erkeModuleProgressPercent({
      id: 1, name: '模块', minPeriods: 2, maxPeriods: 4, ratio: 0, maxCredit: 1,
      earnedPeriods: 1.5, records: []
    }), 75);
  }],

  ['二课解析：result/code 包装、分页、详情、错误与会话识别', async () => {
    const loader = createLoader();
    const parser = loader.load('services/erke/ErkeParser');
    const models = loader.load('services/erke/ErkeModels');
    const logic = loader.load('services/erke/ErkeLogic');

    const overview = parser.ErkeParser.parseOverview(fixture('erke-overview.sample.json'));
    assert.equal(overview.studentName, '测试学生');
    assert.equal(overview.campusId, 1);
    assert.equal(overview.entryYear, 2024);
    assert.equal(overview.totalPeriods, 6.5);
    assert.equal(overview.activitiesCount, 7);
    assert.equal(overview.labourPeriods, 2);
    assert.equal(overview.canUseLabour, true);

    const modules = parser.ErkeParser.parseDashboardModules(fixture('erke-modules.sample.json'));
    assert.equal(modules.modules.length, 2);
    assert.equal(modules.modules[0].name, '思想成长');
    assert.equal(modules.modules[0].earnedPeriods, 1.5);
    assert.equal(modules.modules[0].records.length, 1);
    assert.equal(modules.periodRecords.length, 2);
    assert.equal(logic.filterErkePeriodRecords(modules.periodRecords, modules.modules[0]).length, 1);
    assert.equal(parser.ErkeParser.parsePeriodRecords(fixture('erke-modules.sample.json')).length, 2);

    const page = parser.ErkeParser.parseActivityPage(fixture('erke-activities.sample.json'), 1);
    assert.equal(page.items.length, 2);
    assert.equal(page.currentPage, 1);
    assert.equal(page.lastPage, 2);
    assert.equal(page.total, 3);
    assert.equal(page.items[0].startTimeMs, cst(2025, 12, 20, 14, 0));
    assert.equal(page.items[0].endTimeMs, cst(2025, 12, 20, 16, 0));
    assert.equal(page.items[0].applyStartTimeMs, cst(2025, 12, 1, 8, 0));
    assert.equal(page.items[0].applyEndTimeMs, 1766073600000);
    assert.equal(page.items[0].isApplyNeedAudit, true);
    assert.equal(page.items[1].isLabour, true);
    assert.equal(page.items[1].capacity, 20);
    assert.equal(page.items[1].enrolled, 20);
    assert.equal(page.items[1].campusId, 9);

    const detail = parser.ErkeParser.parseActivityDetail(fixture('erke-detail.sample.json'));
    assert.equal(detail.activity.id, 9001);
    assert.equal(detail.activity.periods, 1.5);
    assert.equal(detail.content, '测试活动详情正文，仅用于离线解析样例。');
    assert.deepEqual(detail.colleges, ['测试学院A', '测试学院B']);
    assert.equal(detail.isLocationLimit, true);
    assert.equal(detail.isApplied, false);
    assert.equal(detail.participateRecords.length, 1);
    assert.equal(detail.participateRecords[0].status, '已签到');

    const sparse = parser.ErkeParser.parseOverview(JSON.stringify({
      result: {
        student_name: '测试学生B',
        campus_id: '3',
        total_periods: '2.5',
        activities_count: '4',
        labour_periods: '0.5',
        can_use_labour: 1
      }
    }));
    assert.equal(sparse.studentName, '测试学生B');
    assert.equal(sparse.campusId, 3);
    assert.equal(sparse.totalPeriods, 2.5);
    assert.equal(sparse.canUseLabour, true);

    const emptyPage = parser.ErkeParser.parseActivityPage(JSON.stringify({ code: 200, result: [] }));
    assert.deepEqual(emptyPage.items, []);
    assert.equal(emptyPage.total, 0);
    assert.equal(emptyPage.currentPage, 1);
    assert.equal(emptyPage.lastPage, 1);

    assert.equal(parser.ErkeParser.parseMessage(JSON.stringify({ code: 200, result: '报名成功' })),
      '报名成功');
    assert.equal(parser.ErkeParser.parseMessage(JSON.stringify({ code: 200, msg: '操作成功', result: null })),
      '操作成功');

    assert.throws(() => parser.ErkeParser.decode(JSON.stringify({ code: 401, result: '登录已失效' })),
      (error) => error instanceof models.ErkeError && error.kind === models.ErkeErrorKind.SESSION);
    assert.throws(() => parser.ErkeParser.decode('<html>authserver/login</html>'),
      (error) => error instanceof models.ErkeError && error.kind === models.ErkeErrorKind.SESSION);
    assert.throws(() => parser.ErkeParser.decode(JSON.stringify({ code: 500, msg: '服务异常' })),
      (error) => error instanceof models.ErkeError && error.kind === models.ErkeErrorKind.PROTOCOL &&
        error.message.includes('服务异常'));
    assert.throws(() => parser.ErkeParser.decode('not json'),
      (error) => error instanceof models.ErkeError && error.kind === models.ErkeErrorKind.PROTOCOL);
    assert.throws(() => parser.ErkeParser.parseOverview(JSON.stringify({ code: 200, result: { foo: 1 } })),
      (error) => error instanceof models.ErkeError && error.kind === models.ErkeErrorKind.PROTOCOL);
    assert.throws(() => parser.ErkeParser.parseActivityPage(JSON.stringify({ code: 200, result: { foo: 1 } })),
      (error) => error instanceof models.ErkeError && error.kind === models.ErkeErrorKind.PROTOCOL);
  }],

  ['二课仿真解析：status 信封、overview、5 模块 14 明细与分组展开', async () => {
    const loader = createLoader();
    const parser = loader.load('services/erke/ErkeParser');
    const models = loader.load('services/erke/ErkeModels');
    const logic = loader.load('services/erke/ErkeLogic');
    const sim = createErkeSimulation();

    const decoded = parser.ErkeParser.decode(JSON.stringify({
      status: 200, result: { ok: true }
    }));
    assert.equal(decoded.code, 200);
    assert.equal(decoded.payload.ok, true);
    assert.equal(parser.ErkeParser.decode(JSON.stringify({ status: 1, result: [] })).code, 1);
    assert.throws(
      () => parser.ErkeParser.decode(JSON.stringify({ status: 401, result: '会话失效' })),
      (error) => error instanceof models.ErkeError &&
        error.kind === models.ErkeErrorKind.SESSION);
    assert.throws(
      () => parser.ErkeParser.decode(JSON.stringify({ status: 500, msg: '服务异常' })),
      (error) => error instanceof models.ErkeError &&
        error.kind === models.ErkeErrorKind.PROTOCOL && error.message.includes('服务异常'));
    assert.throws(
      () => parser.ErkeParser.decode(JSON.stringify({ status: false, result: 'x' })),
      (error) => error instanceof models.ErkeError &&
        error.kind === models.ErkeErrorKind.PROTOCOL);

    const overview = parser.ErkeParser.parseOverview(
      JSON.stringify({ status: 200, result: sim.overview }));
    assert.equal(overview.studentName, '仿真学生');
    assert.equal(overview.campusId, 3);
    assert.equal(overview.entryYear, 2023);
    assert.equal(overview.status, '在读');
    assert.equal(overview.collegeName, '仿真学院');
    assert.equal(overview.majorName, '仿真专业');
    assert.equal(overview.yearLimit, 4);
    assert.equal(overview.totalPeriods, 11.5);
    assert.equal(overview.labourPeriods, 2.5);
    assert.equal(overview.activitiesCount, 9);
    assert.equal(overview.canUseLabour, true);

    const directOverview = parser.ErkeParser.parseOverview({
      name: '直接学生',
      status: '在读',
      periods: 1,
      college: { id: 1, name: '直接学院' },
      major: { id: 2, name: '直接专业', year_limit: 5 }
    });
    assert.equal(directOverview.studentName, '直接学生');
    assert.equal(directOverview.status, '在读');
    assert.equal(directOverview.collegeName, '直接学院');
    assert.equal(directOverview.majorName, '直接专业');
    assert.equal(directOverview.yearLimit, 5);
    assert.equal(directOverview.totalPeriods, 1);

    const modulesResult = parser.ErkeParser.parseDashboardModules(
      JSON.stringify({ status: 200, result: sim.course }));
    assert.equal(modulesResult.modules.length, 5);
    assert.equal(modulesResult.modules.reduce((sum, item) => sum + item.records.length, 0), 14);
    assert.equal(modulesResult.periodRecords.length, 14);
    assert.equal(modulesResult.modules[0].name, '思想成长');
    assert.equal(modulesResult.modules[0].minPeriods, 0);
    assert.equal(modulesResult.modules[0].maxPeriods, 4);
    assert.equal(modulesResult.modules[0].ratio, 1.5);
    assert.equal(modulesResult.modules[0].maxCredit, 2);
    assert.ok(Math.abs(modulesResult.modules[0].earnedPeriods - 3) < 1e-9);
    assert.equal(modulesResult.modules[0].records.length, 3);
    const firstRecord = modulesResult.modules[0].records[0];
    assert.equal(firstRecord.id, 5001);
    assert.equal(firstRecord.periods, 1.5);
    assert.equal(firstRecord.topGroupId, 1);
    assert.equal(firstRecord.groupId, 101);
    assert.equal(firstRecord.termId, '202501');
    assert.equal(firstRecord.schoolYear, '2025-2026');
    assert.equal(firstRecord.termLabel, '2025-2026学年第一学期');
    assert.equal(firstRecord.activityId, 13001);
    assert.equal(firstRecord.activityName, '思想成长活动1');
    assert.equal(firstRecord.sourceType, 'activity');
    assert.equal(firstRecord.createdAtText, '2025-12-01 10:00');
    const secondTermRecord = modulesResult.modules[1].records[0];
    assert.equal(secondTermRecord.termId, '202502');
    assert.equal(secondTermRecord.termLabel, '2025-2026学年第二学期');
    assert.equal(
      logic.filterErkePeriodRecords(modulesResult.periodRecords, modulesResult.modules[0]).length, 3);

    const tinyModules = parser.ErkeParser.parseDashboardModules(JSON.stringify({
      status: 200,
      result: {
        items: [{
          id: 99,
          name: '校验模块',
          min_periods_in_uni: 2,
          max_periods_in_uni: 6,
          ratio: 0.5,
          max_credit: 3,
          periods: [{
            id: 9901,
            periods: 1.25,
            top_activity_group_id: 99,
            activity_group_id: 9901,
            term_id: 1,
            school_year: '2025-2026',
            term: {
              id: 1, start_year: 2025, end_year: 2026,
              school_year: '2025-2026', term: '1'
            },
            periodable_id: 9900,
            periodable: { id: 9900, name: '校验活动' }
          }]
        }]
      }
    }));
    assert.equal(tinyModules.modules[0].minPeriods, 2);
    assert.equal(tinyModules.modules[0].maxPeriods, 6);
    assert.equal(tinyModules.modules[0].earnedPeriods, 1.25);

    const grouped = parser.ErkeParser.parsePeriodRecords(
      JSON.stringify({ status: 200, result: sim.periodGroups }));
    assert.equal(grouped.length, 14);
    assert.equal(grouped.some((item) => item.id >= 1 && item.id <= 4), false);
    assert.equal(grouped.filter((item) => item.periods <= 0).length, 0);
    assert.equal(grouped.filter((item) => item.activityName.length === 0).length, 0);
    assert.equal(grouped[0].activityName, '思想成长活动1');
    assert.equal(grouped.filter((item) => item.topGroupId === 1).length, 3);
    assert.equal(grouped.filter((item) => item.topGroupId === 5).length, 4);

    const single = parser.ErkeParser.parsePeriodRecords(
      JSON.stringify({ status: 200, result: sim.moduleDetails[0][0] }));
    assert.equal(single.length, 1);
    assert.equal(single[0].activityName, '思想成长活动1');
    assert.equal(single[0].periods, 1.5);
  }],

  ['二课仿真解析：Laravel 分页活动、详情字段与隐私隔离', async () => {
    const loader = createLoader();
    const parser = loader.load('services/erke/ErkeParser');
    const models = loader.load('services/erke/ErkeModels');
    const logic = loader.load('services/erke/ErkeLogic');
    const sim = createErkeSimulation();

    const page = parser.ErkeParser.parseActivityPage(
      JSON.stringify({ status: 200, result: sim.activityPage }), 2);
    assert.equal(page.items.length, 2);
    assert.equal(page.currentPage, 2);
    assert.equal(page.lastPage, 4);
    assert.equal(page.total, 135);
    const first = page.items[0];
    assert.equal(first.id, 9101);
    assert.equal(first.name, '仿真活动一');
    assert.equal(first.host, '仿真主办方');
    assert.equal(first.campusId, 2);
    assert.equal(first.topGroupId, 21);
    assert.equal(first.groupId, 2101);
    assert.equal(first.groupName, '仿真活动分组');
    assert.equal(first.isLabour, false);
    assert.equal(first.periods, 2);
    assert.equal(first.address, '仿真地点 A101');
    assert.equal(first.startTimeIso, '2025-12-20T06:00:00.000000Z');
    assert.equal(first.startTimeMs, cst(2025, 12, 20, 14, 0));
    assert.equal(first.endTimeMs, cst(2025, 12, 20, 16, 0));
    assert.equal(first.applyStartTimeIso, '2025-12-01T00:00:00.000000Z');
    assert.equal(first.applyStartTimeMs, cst(2025, 12, 1, 8, 0));
    assert.equal(first.applyEndTimeMs, cst(2025, 12, 19, 23, 59));
    assert.equal(first.applyType, '个人报名');
    assert.equal(first.capacity, 60);
    assert.equal(first.applyStatus, '报名中');
    assert.equal(first.activityStatus, 'upcoming');
    assert.equal(first.coverUrl, 'https://example.invalid/cover-a.jpg');
    assert.equal(first.isApplyNeedAudit, true);
    assert.equal(first.isApplied, false);
    const second = page.items[1];
    assert.equal(second.groupName, '仿真志愿分组');
    assert.equal(second.isLabour, true);
    assert.equal(second.capacity, 0);
    assert.equal(second.coverUrl, '/storage/cover-b.jpg');
    assert.equal(second.startTimeMs, cst(2025, 12, 21, 10, 30) + 123);
    assert.equal(second.endTimeMs, cst(2025, 12, 21, 12, 30) + 654);
    assert.equal(second.applyStartTimeMs, cst(2025, 12, 2, 9, 0));
    assert.equal(second.applyEndTimeMs, cst(2025, 12, 20, 18, 0));
    assert.equal(second.isApplyNeedAudit, false);
    assert.equal(second.activityStatus, 'in_progress');

    const noLastPage = parser.ErkeParser.parseActivityPage(JSON.stringify({
      status: 200,
      result: {
        current_page: 1,
        data: [sim.activityOne],
        per_page: 10,
        total: 25
      }
    }));
    assert.equal(noLastPage.currentPage, 1);
    assert.equal(noLastPage.lastPage, 3);
    assert.equal(noLastPage.total, 25);
    assert.equal(noLastPage.items.length, 1);

    const detail = parser.ErkeParser.parseActivityDetail(
      JSON.stringify({ status: 200, result: sim.detail }));
    assert.equal(detail.activity.id, 9101);
    assert.equal(detail.activity.name, '仿真活动一');
    assert.equal(detail.activity.topGroupId, 21);
    assert.equal(detail.activity.groupId, 2101);
    assert.equal(detail.activity.groupName, '仿真活动分组');
    assert.equal(detail.activity.enrolled, 37);
    assert.equal(detail.activity.capacity, 60);
    assert.equal(detail.activity.periods, 2);
    assert.equal(detail.activity.startTimeMs, cst(2025, 12, 20, 14, 0));
    assert.equal(detail.activity.coverUrl, 'https://example.invalid/cover-a.jpg');
    assert.equal(detail.content, '仿真活动详情正文，仅用于离线解析。');
    assert.equal(detail.departmentName, '仿真部门');
    assert.equal(detail.stuOrgName, '仿真社团');
    assert.deepEqual(detail.colleges, ['仿真学院A', '仿真学院B']);
    assert.equal(detail.participateWay, '线下参与');
    assert.equal(detail.participateType, '讲座');
    assert.equal(detail.isLocationLimit, true);
    assert.equal(detail.isApplied, false);
    assert.equal(detail.participateRecords.length, 0);
    const serialized = JSON.stringify(detail);
    for (const secret of ['隐私学生甲', '隐私学生乙', '13800000000',
      '13900000000', 'PRIVATE-SNO-001', 'PRIVATE-SNO-002']) {
      assert.equal(serialized.includes(secret), false);
    }
    assert.equal(Object.prototype.hasOwnProperty.call(detail, 'student'), false);
    assert.equal(Object.prototype.hasOwnProperty.call(detail, 'students'), false);
    assert.equal(
      logic.resolveErkeApplyState(detail.activity, cst(2025, 12, 10, 12, 0), detail.isApplied),
      models.ErkeApplyState.CAN_APPLY);
  }],

  ['二课仿真读取：status 信封下 dashboard 聚合 5 模块 14 明细', async () => {
    const appStorage = installStorage();
    try {
      const sim = createErkeSimulation();
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      env.state.responses.push(
        realEnvelope(sim.overview),
        realEnvelope(sim.course),
        realEnvelope(sim.periodGroups)
      );
      const dashboard = await core.service.ErkeService.loadDashboard(true);
      assert.equal(dashboard.overview.studentName, '仿真学生');
      assert.equal(dashboard.overview.collegeName, '仿真学院');
      assert.equal(dashboard.overview.majorName, '仿真专业');
      assert.equal(dashboard.overview.yearLimit, 4);
      assert.equal(dashboard.modules.length, 5);
      assert.equal(dashboard.modules.reduce((sum, item) => sum + item.records.length, 0), 14);
      assert.equal(dashboard.periodRecords.length, 14);
      assert.ok(dashboard.periodRecords.every((item) =>
        item.activityName.length > 0 && item.periods > 0));
      assert.equal(env.state.requests.length, 3);
      assert.equal(env.state.requests[0].url,
        'https://erke.gdut.edu.cn/api/student/dashboard/index');
      assert.equal(env.state.requests[1].url,
        'https://erke.gdut.edu.cn/api/student/dashboard/course');
      assert.equal(env.state.requests[2].url,
        'https://erke.gdut.edu.cn/api/student/dashboard/period');

      const fallbackEnv = createErkeEnv();
      const fallbackCore = loadCore(fallbackEnv.loader);
      fallbackEnv.state.responses.push(
        realEnvelope(sim.overview),
        realEnvelope(sim.course),
        realEnvelope([{
          id: 1, parent_id: 0, name: '空分组', min_periods_in_uni: 0,
          max_periods_in_uni: 0, ratio: 0, max_credit: 0, items: [], periods: 0
        }])
      );
      const fallback = await fallbackCore.service.ErkeService.loadDashboard(true);
      assert.equal(fallback.periodRecords.length, 14);
      assert.ok(fallback.periodRecords.every((item) => item.activityName.length > 0));
    } finally {
      appStorage.restore();
    }
  }],

  ['二课日程纯逻辑：确定性 ID、全天规则、备注与去重', async () => {
    const loader = createLoader();
    const schedule = loader.load('services/erke/ErkeSchedule');
    const parser = loader.load('services/erke/ErkeParser');
    const activities = parser.ErkeParser.parseActivityPage(fixture('erke-activities.sample.json')).items;
    const activity = activities[0];

    const event = schedule.buildErkeScheduleEvent(activity, 'sem-1');
    assert.ok(event !== null);
    assert.equal(event.id, 'erke-activity/9001');
    assert.equal(event.externalId, 'erke-activity/9001');
    assert.equal(event.semesterId, 'sem-1');
    assert.equal(event.title, '测试讲座活动');
    assert.equal(event.allDay, false);
    assert.equal(event.startTime, Date.UTC(2025, 11, 20, 14, 0));
    assert.equal(event.endTime, Date.UTC(2025, 11, 20, 16, 0));
    assert.equal(event.location, '测试教学楼 A101');
    assert.equal(event.source, 'IMPORT');
    assert.equal(event.category, 'GENERAL');
    assert.equal(event.reminderMinutes, 30);
    assert.ok(event.note.includes('主办：测试主办方'));
    assert.ok(event.note.includes('学时：1.5'));
    assert.ok(event.note.includes('地点：测试教学楼 A101'));

    const longActivity = makeActivity({
      id: 1001,
      startTimeMs: cst(2025, 12, 20, 9, 0),
      endTimeMs: cst(2025, 12, 20, 12, 1)
    });
    const longEvent = schedule.buildErkeScheduleEvent(longActivity, 'sem-1');
    assert.equal(longEvent.allDay, true);
    assert.equal(longEvent.startTime, Date.UTC(2025, 11, 20, 0, 0));
    assert.equal(longEvent.endTime, Date.UTC(2025, 11, 20, 23, 59));

    const exactThreeHours = makeActivity({
      id: 1002,
      startTimeMs: cst(2025, 12, 20, 9, 0),
      endTimeMs: cst(2025, 12, 20, 12, 0)
    });
    assert.equal(schedule.buildErkeScheduleEvent(exactThreeHours, 'sem-1').allDay, false);

    const crossDay = makeActivity({
      id: 1003,
      startTimeMs: cst(2025, 12, 20, 23, 0),
      endTimeMs: cst(2025, 12, 21, 1, 0)
    });
    const crossEvent = schedule.buildErkeScheduleEvent(crossDay, 'sem-1');
    assert.equal(crossEvent.allDay, true);
    assert.equal(crossEvent.startTime, Date.UTC(2025, 11, 20, 0, 0));
    assert.equal(crossEvent.endTime, Date.UTC(2025, 11, 21, 23, 59));

    const changeSet = schedule.buildErkeScheduleChangeSet(activity, 'sem-1', []);
    assert.equal(changeSet.create, true);
    assert.equal(changeSet.duplicate, false);
    assert.equal(changeSet.reason, schedule.ErkeScheduleReason.OK);

    const duplicate = schedule.buildErkeScheduleChangeSet(activity, 'sem-1', [event]);
    assert.equal(duplicate.create, false);
    assert.equal(duplicate.duplicate, true);
    assert.equal(duplicate.event, null);
    assert.equal(duplicate.existingId, event.id);

    const duplicateByExternal = schedule.buildErkeScheduleChangeSet(activity, 'sem-1', [{
      ...event,
      id: 'another-id',
      externalId: 'erke-activity/9001'
    }]);
    assert.equal(duplicateByExternal.duplicate, true);
    assert.equal(duplicateByExternal.existingId, 'another-id');

    const invalid = schedule.buildErkeScheduleChangeSet(
      makeActivity({ id: 2001, endTimeMs: 0 }), 'sem-1', []);
    assert.equal(invalid.create, false);
    assert.equal(invalid.reason, schedule.ErkeScheduleReason.INVALID_TIME);
    assert.equal(schedule.buildErkeScheduleEvent(activity, ''), null);
  }],

  ['二课认证与读取：内存令牌、401 刷新、错误分类与账号隔离', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      env.state.responses.push(
        ok(fixture('erke-overview.sample.json').length > 0
          ? JSON.parse(fixture('erke-overview.sample.json')).result : {}),
        ok(JSON.parse(fixture('erke-modules.sample.json')).result),
        ok(JSON.parse(fixture('erke-modules.sample.json')).result.periods)
      );
      const dashboard = await core.service.ErkeService.loadDashboard(true);
      assert.equal(dashboard.overview.studentName, '测试学生');
      assert.equal(dashboard.modules.length, 2);
      assert.equal(dashboard.periodRecords.length, 2);
      assert.equal(env.state.loginCalls.length, 1);
      assert.deepEqual(env.state.loginCalls[0],
        { username: 'test-user-1', password: 'test-password-1' });
      assert.equal(env.state.requests.length, 3);
      assert.equal(env.state.requests[0].url,
        'https://erke.gdut.edu.cn/api/student/dashboard/index');
      assert.equal(env.state.requests[0].options.method, 'GET');
      assert.equal(env.state.requests[0].options.header.Authorization, 'Bearer sample-token-1');
      assert.equal(env.state.requests[0].url.includes('sample-token'), false);
      assert.equal(env.state.destroyed, 3);
      assert.equal(core.session.ErkeSession.getAccount(), 'test-user-1');
      assert.equal(core.session.ErkeSession.isLoggedIn(), true);

      // 缓存命中不应再次登录/请求。
      const cached = await core.service.ErkeService.loadDashboard(false);
      assert.equal(cached.overview.studentName, '测试学生');
      assert.equal(env.state.loginCalls.length, 1);
      assert.equal(env.state.requests.length, 3);

      // 退出页面释放后令牌不残留，再次读取需重新换取令牌。
      core.service.ErkeService.release();
      assert.equal(core.session.ErkeSession.isLoggedIn(), false);
      assert.equal(core.service.ErkeService.cachedDashboard(), null);
      env.state.responses.push(ok(JSON.parse(fixture('erke-overview.sample.json')).result));
      await new core.client.ErkeClient().fetchOverview();
      assert.equal(env.state.loginCalls.length, 2);
      assert.equal(env.state.requests[3].options.header.Authorization, 'Bearer sample-token-2');

      // 401 自动刷新一次并重试。
      const retryEnv = createErkeEnv();
      const retryCore = loadCore(retryEnv.loader);
      retryEnv.state.responses.push(
        rawResponse('', 401),
        ok(JSON.parse(fixture('erke-overview.sample.json')).result)
      );
      const retried = await new retryCore.client.ErkeClient().fetchOverview();
      assert.equal(retried.studentName, '测试学生');
      assert.equal(retryEnv.state.loginCalls.length, 2);
      assert.equal(retryEnv.state.requests.length, 2);
      assert.equal(retryEnv.state.requests[0].options.header.Authorization, 'Bearer sample-token-1');
      assert.equal(retryEnv.state.requests[1].options.header.Authorization, 'Bearer sample-token-2');

      for (const location of ['/cgi/cas-login', 'https://authserver.gdut.edu.cn/authserver/login?service=x',
        'https://example.org/cgi/cas-login']) {
        const redirectEnv = createErkeEnv();
        const redirectCore = loadCore(redirectEnv.loader);
        redirectEnv.state.responses.push(
          { responseCode: 302, header: { Location: location }, result: '' },
          ok(JSON.parse(fixture('erke-overview.sample.json')).result)
        );
        const response = await settle(new redirectCore.client.ErkeClient().fetchOverview());
        const trusted = !location.includes('example.org');
        assert.equal(response.ok, trusted);
        assert.equal(redirectEnv.state.loginCalls.length, trusted ? 2 : 1);
        assert.ok(redirectEnv.state.requests.every(req => req.url.startsWith('https://erke.gdut.edu.cn/api/')));
      }

      // 业务 code=401 也触发静默重登并刷新详情缓存。
      const businessEnv = createErkeEnv();
      const businessCore = loadCore(businessEnv.loader);
      businessEnv.state.responses.push(
        rawResponse(JSON.stringify({ code: 401, result: '会话失效' }), 200),
        ok(JSON.parse(fixture('erke-detail.sample.json')).result)
      );
      const detail = await new businessCore.client.ErkeClient().fetchActivityDetail(9001);
      assert.equal(detail.activity.name, '测试讲座活动');
      assert.equal(businessEnv.state.loginCalls.length, 2);

      // 连续 401 只刷新一次并清空会话。
      const failEnv = createErkeEnv();
      const failCore = loadCore(failEnv.loader);
      failEnv.state.responses.push(rawResponse('', 401), rawResponse('', 401));
      await assert.rejects(
        new failCore.client.ErkeClient().fetchOverview(),
        (error) => error instanceof failCore.models.ErkeError &&
          error.kind === failCore.models.ErkeErrorKind.SESSION);
      assert.equal(failEnv.state.loginCalls.length, 2);
      assert.equal(failCore.session.ErkeSession.isLoggedIn(), false);

      // 账号隔离：凭据账号变化后旧缓存不返回，重新使用新账号用户信息登录。
      const switchEnv = createErkeEnv();
      const switchCore = loadCore(switchEnv.loader);
      switchEnv.state.responses.push(
        ok(JSON.parse(fixture('erke-overview.sample.json')).result),
        ok(JSON.parse(fixture('erke-modules.sample.json')).result),
        ok(JSON.parse(fixture('erke-modules.sample.json')).result.periods)
      );
      await switchCore.service.ErkeService.loadDashboard(true);
      assert.equal(switchCore.service.ErkeService.cachedDashboard().overview.studentName, '测试学生');
      switchEnv.state.credentials = { username: 'test-user-2', password: 'test-password-2' };
      switchEnv.state.responses.push(
        ok({
          studentName: '测试学生2',
          campusId: 3,
          totalPeriods: 1,
          activitiesCount: 1,
          labourPeriods: 0,
          canUseLabour: false
        }),
        ok({ modules: [], periods: [] }),
        ok([])
      );
      const second = await switchCore.service.ErkeService.loadDashboard(false);
      assert.equal(second.overview.studentName, '测试学生2');
      assert.equal(switchEnv.state.loginCalls.length, 2);
      assert.deepEqual(switchEnv.state.loginCalls[1],
        { username: 'test-user-2', password: 'test-password-2' });
      assert.equal(switchCore.service.ErkeService.cachedDashboard().overview.campusId, 3);

      // 缺少已保存凭据时不发起网络请求。
      const noCredEnv = createErkeEnv({ credentials: null });
      const noCredCore = loadCore(noCredEnv.loader);
      await assert.rejects(
        noCredCore.service.ErkeService.loadDashboard(true),
        (error) => error instanceof noCredCore.models.ErkeError &&
          error.kind === noCredCore.models.ErkeErrorKind.CREDENTIALS);
      assert.equal(noCredEnv.state.loginCalls.length, 0);
      assert.equal(noCredEnv.state.requests.length, 0);

      // 网络/HTTP/协议错误分类。
      const netEnv = createErkeEnv();
      const netCore = loadCore(netEnv.loader);
      netEnv.state.responses.push({ reject: 'socket closed' });
      await assert.rejects(
        new netCore.client.ErkeClient().fetchOverview(),
        (error) => error instanceof netCore.models.ErkeError &&
          error.kind === netCore.models.ErkeErrorKind.NETWORK);
      netEnv.state.responses.push(rawResponse('', 500));
      await assert.rejects(
        new netCore.client.ErkeClient().fetchOverview(),
        (error) => error instanceof netCore.models.ErkeError &&
          error.kind === netCore.models.ErkeErrorKind.NETWORK);
      netEnv.state.responses.push(rawResponse('', 403));
      await assert.rejects(
        new netCore.client.ErkeClient().fetchOverview(),
        (error) => error instanceof netCore.models.ErkeError &&
          error.kind === netCore.models.ErkeErrorKind.PROTOCOL);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课分页与门面：我的活动、广场首屏最多四页、详情缓存', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      const page1 = JSON.parse(fixture('erke-activities.sample.json')).result;
      const page2 = {
        items: [Object.assign({}, page1.items[0], { id: 9003, name: '测试活动三', campusId: 3 })],
        currentPage: 2,
        lastPage: 2,
        total: 3
      };
      env.state.responses.push(ok(page1), ok(page2));
      const first = await core.service.ErkeService.loadMyActivities(1, 45);
      assert.equal(first.items.length, 2);
      assert.equal(first.lastPage, 2);
      assert.equal(env.state.requests[0].url,
        'https://erke.gdut.edu.cn/api/student/activity/my?page=1&pageSize=45');
      const second = await core.service.ErkeService.loadMyActivities(2, 45);
      assert.equal(second.items[0].id, 9003);

      const squareEnv = createErkeEnv();
      const squareCore = loadCore(squareEnv.loader);
      const squarePage1 = {
        items: [
          makeOpenActivity({ id: 1, campusId: 2 }),
          makeOpenActivity({ id: 2, campusId: 2 }),
          makeOpenActivity({ id: 3, campusId: 2 }),
          makeOpenActivity({ id: 4, campusId: 2 }),
          makeOpenActivity({ id: 5, campusId: 2 }),
          makeOpenActivity({ id: 6, campusId: 2 })
        ],
        currentPage: 1,
        lastPage: 4,
        total: 12
      };
      const squarePage2 = {
        items: [
          makeOpenActivity({ id: 2, campusId: 2 }),
          makeOpenActivity({ id: 7, campusId: 2 }),
          makeOpenActivity({ id: 8, campusId: 2 }),
          makeOpenActivity({ id: 9, campusId: 2 }),
          makeOpenActivity({ id: 10, campusId: 2 })
        ],
        currentPage: 2,
        lastPage: 4,
        total: 12
      };
      squareEnv.state.responses.push(ok(squarePage1), ok(squarePage2));
      const query = {
        keyword: '测试',
        status: core.models.ErkeActivityStatusFilter.APPLYING,
        sort: core.models.ErkeActivitySort.SOONEST,
        campusId: 2,
        pageSize: 45
      };
      const firstScreen = await squareCore.service.ErkeService.loadSquareFirstScreen(query);
      assert.equal(firstScreen.items.length, 10);
      assert.equal(firstScreen.currentPage, 2);
      assert.equal(firstScreen.lastPage, 4);
      assert.equal(squareEnv.state.requests.length, 2);
      assert.equal(squareEnv.state.requests[0].url,
        'https://erke.gdut.edu.cn/api/student/activity?page=1&pageSize=45&keyword=%E6%B5%8B%E8%AF%95&status=1&sortType=2&campusId=2');
      assert.equal(squareEnv.state.requests[1].url.includes('page=2'), true);

      // 每页可见不足 10 条时最多自动连拉 4 页。
      const maxEnv = createErkeEnv();
      const maxCore = loadCore(maxEnv.loader);
      for (let page = 1; page <= 4; page++) {
        maxEnv.state.responses.push(ok({
          items: [makeOpenActivity({ id: page, campusId: 2 })],
          currentPage: page,
          lastPage: 5,
          total: 5
        }));
      }
      const maxResult = await maxCore.service.ErkeService.loadSquareFirstScreen(query);
      assert.equal(maxEnv.state.requests.length, 4);
      assert.equal(maxResult.items.length, 4);
      assert.equal(maxResult.currentPage, 4);
      assert.equal(maxResult.lastPage, 5);

      // 详情请求与缓存。
      const detailEnv = createErkeEnv();
      const detailCore = loadCore(detailEnv.loader);
      detailEnv.state.responses.push(
        ok(JSON.parse(fixture('erke-detail.sample.json')).result)
      );
      const detail = await detailCore.service.ErkeService.loadDetail(9001);
      assert.equal(detail.activity.id, 9001);
      assert.equal(detailEnv.state.requests[0].url,
        'https://erke.gdut.edu.cn/api/student/activity/9001');
      const again = await detailCore.service.ErkeService.loadDetail(9001);
      assert.equal(again.activity.id, 9001);
      assert.equal(detailEnv.state.requests.length, 1);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课广场筛选：本地按报名窗口/状态/校区/关键词/排序兜底', () => {
    const loader = createLoader();
    const logic = loader.load('services/erke/ErkeLogic');
    const models = loader.load('services/erke/ErkeModels');
    const now = cst(2026, 12, 24, 12, 0);
    const activities = [
      makeOpenActivity({
        id: 101, name: '未来志愿讲座', host: '甲', campusId: 1, periods: 1.5,
        startTimeMs: cst(2026, 12, 25, 14, 0), endTimeMs: cst(2026, 12, 25, 16, 0),
        applyStartTimeMs: cst(2026, 12, 20, 8, 0), applyEndTimeMs: cst(2026, 12, 24, 20, 0)
      }),
      makeOpenActivity({
        id: 102, name: '进行中志愿', host: '乙', campusId: 2, periods: 3,
        startTimeMs: cst(2026, 12, 24, 9, 0), endTimeMs: cst(2026, 12, 24, 18, 0),
        applyStartTimeMs: cst(2026, 12, 20, 8, 0), applyEndTimeMs: cst(2026, 12, 23, 20, 0),
        applyStatus: '已报名', activityStatus: 'in_progress'
      }),
      makeOpenActivity({
        id: 103, name: '已结束志愿', host: '丙', campusId: 1, periods: 2,
        startTimeMs: cst(2026, 12, 20, 9, 0), endTimeMs: cst(2026, 12, 20, 12, 0),
        applyStartTimeMs: cst(2026, 12, 10, 8, 0), applyEndTimeMs: cst(2026, 12, 19, 20, 0),
        applyStatus: '已结束', activityStatus: 'finished'
      }),
      makeOpenActivity({
        id: 104, name: '已截止已报名志愿', host: '丁', campusId: 1, periods: 4,
        startTimeMs: cst(2026, 12, 27, 9, 0), endTimeMs: cst(2026, 12, 27, 12, 0),
        applyStartTimeMs: cst(2026, 12, 20, 8, 0), applyEndTimeMs: cst(2026, 12, 23, 20, 0),
        applyStatus: '已报名', isApplied: true
      }),
      makeOpenActivity({
        id: 105, name: '名额已满报名中志愿', host: '戊', campusId: 2, periods: 2.5,
        startTimeMs: cst(2026, 12, 26, 9, 0), endTimeMs: cst(2026, 12, 26, 12, 0),
        applyStartTimeMs: cst(2026, 12, 20, 8, 0), applyEndTimeMs: cst(2026, 12, 26, 8, 0),
        applyStatus: '已满', capacity: 10, enrolled: 10
      }),
      makeOpenActivity({
        id: 106, name: '尚未开始报名志愿', host: '己', campusId: 1, periods: 1,
        startTimeMs: cst(2026, 12, 28, 9, 0), endTimeMs: cst(2026, 12, 28, 12, 0),
        applyStartTimeMs: cst(2026, 12, 26, 8, 0), applyEndTimeMs: cst(2026, 12, 27, 20, 0),
        applyStatus: '未开始'
      })
    ];
    const idsOf = (items) => items.map((item) => item.id);
    assert.deepEqual(idsOf(logic.filterErkeActivitiesByStatus(
      activities, models.ErkeActivityStatusFilter.APPLYING, now)), [101, 105]);
    assert.deepEqual(idsOf(logic.filterErkeActivitiesByStatus(
      activities, models.ErkeActivityStatusFilter.ONGOING, now)), [102]);
    assert.deepEqual(idsOf(logic.filterErkeActivitiesByStatus(
      activities, models.ErkeActivityStatusFilter.ENDED, now)), [103]);
    const baseQuery = {
      keyword: '', status: models.ErkeActivityStatusFilter.ALL,
      sort: models.ErkeActivitySort.DEFAULT, campusId: 0, pageSize: 45
    };
    assert.deepEqual(idsOf(logic.applyErkeActivityQuery(activities, {
      ...baseQuery, keyword: '讲座', status: models.ErkeActivityStatusFilter.APPLYING, campusId: 1
    }, now)), [101]);
    assert.deepEqual(idsOf(logic.applyErkeActivityQuery(activities, {
      ...baseQuery, status: models.ErkeActivityStatusFilter.APPLYING, campusId: 2
    }, now)), [105]);
    assert.deepEqual(idsOf(logic.applyErkeActivityQuery(activities, {
      ...baseQuery, sort: models.ErkeActivitySort.MOST_PERIODS
    }, now)), [104, 102, 105, 103, 101, 106]);
    assert.deepEqual(idsOf(logic.applyErkeActivityQuery(activities, {
      ...baseQuery, sort: models.ErkeActivitySort.SOONEST
    }, now)), [102, 101, 105, 104, 106, 103]);
    assert.deepEqual(idsOf(logic.applyErkeActivityQuery(activities, {
      ...baseQuery, sort: models.ErkeActivitySort.LATEST
    }, now)), [101, 102, 103, 104, 105, 106]);
  }],

  ['二课广场本地筛选：服务端忽略参数时首屏按本地匹配翻页并保留原始分页', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      const query = {
        keyword: '志愿', status: core.models.ErkeActivityStatusFilter.APPLYING,
        sort: core.models.ErkeActivitySort.MOST_PERIODS, campusId: 2, pageSize: 45
      };
      const page1 = {
        items: [
          makeOpenActivity({ id: 201, name: '未来志愿A', campusId: 2, periods: 1 }),
          makeOpenActivity({ id: 202, name: '未来讲座B', campusId: 2, periods: 5 }),
          makeOpenActivity({ id: 203, name: '未来志愿C', campusId: 1, periods: 4 }),
          makeOpenActivity({
            id: 204, name: '未来志愿D', campusId: 2, periods: 2,
            applyEndTimeMs: cst(2020, 1, 1, 0, 0)
          })
        ],
        currentPage: 1, lastPage: 3, total: 120
      };
      const page2 = {
        items: [
          makeOpenActivity({ id: 205, name: '未来志愿E', campusId: 2, periods: 3 }),
          makeOpenActivity({ id: 206, name: '未来志愿F', campusId: 2, periods: 2.5 }),
          makeOpenActivity({ id: 201, name: '未来志愿A', campusId: 2, periods: 1 })
        ],
        currentPage: 2, lastPage: 3, total: 120
      };
      const page3 = {
        items: [
          makeOpenActivity({ id: 207, name: '未来志愿G', campusId: 2, periods: 2 })
        ],
        currentPage: 3, lastPage: 3, total: 120
      };
      env.state.responses.push(ok(page1), ok(page2), ok(page3));
      const firstScreen = await core.service.ErkeService.loadSquareFirstScreen(query);
      assert.equal(env.state.requests.length, 3);
      assert.equal(env.state.requests[0].url,
        'https://erke.gdut.edu.cn/api/student/activity?page=1&pageSize=45&keyword=%E5%BF%97%E6%84%BF&status=1&sortType=3&campusId=2');
      assert.equal(env.state.requests[1].url.includes('page=2'), true);
      assert.equal(env.state.requests[2].url.includes('page=3'), true);
      // 服务层保留合并后的原始 items（含其它校区/关键词/已截止项），供页面动态校区菜单和统一筛选排序。
      assert.deepEqual(firstScreen.items.map((item) => item.id),
        [201, 202, 203, 204, 205, 206, 207]);
      assert.equal(firstScreen.currentPage, 3);
      assert.equal(firstScreen.lastPage, 3);
      assert.equal(firstScreen.total, 120);
      const visible = core.logic.applyErkeActivityQuery(
        firstScreen.items, query, cst(2026, 12, 24, 12, 0));
      assert.deepEqual(visible.map((item) => item.id), [205, 206, 207, 201]);

      const rawEnv = createErkeEnv();
      const rawCore = loadCore(rawEnv.loader);
      rawEnv.state.responses.push(ok({
        items: [
          makeOpenActivity({ id: 301, name: '无关活动', campusId: 1, periods: 9 }),
          makeOpenActivity({ id: 302, name: '未来志愿H', campusId: 2, periods: 8 })
        ],
        currentPage: 2, lastPage: 5, total: 77
      }));
      const rawPage = await rawCore.service.ErkeService.loadSquare(query, 2);
      assert.equal(rawEnv.state.requests[0].url.includes('page=2'), true);
      assert.deepEqual(rawPage.items.map((item) => item.id), [301, 302]);
      assert.equal(rawPage.currentPage, 2);
      assert.equal(rawPage.lastPage, 5);
      assert.equal(rawPage.total, 77);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课广场交互：筛选胶囊 @Prop、列表 key、条件变更清空与复用加载更多', () => {
    const pageSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/erke/ErkePage.ets'), 'utf8');
    assert.ok(pageSource.includes('struct ErkeSquareFilterPill'));
    assert.ok(pageSource.includes('@Prop label: string'));
    assert.ok(pageSource.includes('@Prop optionLabels: string[]'));
    assert.equal(pageSource.includes('filterPill('), false);
    assert.equal(pageSource.includes('campusMenu('), false);
    assert.equal(pageSource.includes('statusMenu('), false);
    assert.equal(pageSource.includes('sortMenu('), false);
    assert.equal(pageSource.includes('loadMoreButton('), false);
    assert.ok(pageSource.includes('applyErkeActivityQuery(this.squareActivities, this.currentSquareQuery(), this.nowMs)'));
    assert.ok(pageSource.includes('private squareQueryKey: string = \'\';'));

    const myStart = pageSource.indexOf('mySection() {');
    const myEnd = pageSource.indexOf('squareSection() {', myStart);
    assert.ok(myStart >= 0 && myEnd > myStart);
    const mySection = pageSource.slice(myStart, myEnd);
    assert.ok(mySection.includes('ErkeLoadMoreButton({'));
    assert.ok(mySection.includes('loading: this.myAppending'));
    assert.ok(mySection.includes('this.loadMoreMy()'));

    const squareStart = pageSource.indexOf('squareSection() {');
    const squareEnd = pageSource.indexOf('private detailTitle(', squareStart);
    assert.ok(squareStart >= 0 && squareEnd > squareStart);
    const square = pageSource.slice(squareStart, squareEnd);
    assert.ok(square.includes('label: this.campusPillLabel()'));
    assert.ok(square.includes('label: this.statusPillLabel()'));
    assert.ok(square.includes('label: this.sortPillLabel()'));
    assert.ok(square.includes('this.squareItemKey(activity)'));
    assert.ok(square.includes('Text(this.squareError)'));
    assert.match(square,
      /if \(this\.squareVisible\(\)\.length === 0\)[\s\S]*?\} else \{[\s\S]*?ForEach\(this\.squareVisible\(\)[\s\S]*?\}\s*if \(this\.squareHasMore\) \{\s*ErkeLoadMoreButton/);

    const keyStart = pageSource.indexOf('private squareQuerySignature()');
    const keyEnd = pageSource.indexOf('private filteredPeriodRecords()', keyStart);
    assert.ok(keyStart >= 0 && keyEnd > keyStart);
    const keySource = pageSource.slice(keyStart, keyEnd);
    assert.ok(keySource.includes('appliedSquareKeyword'));
    assert.ok(keySource.includes('squareStatus'));
    assert.ok(keySource.includes('squareSort'));
    assert.ok(keySource.includes('squareCampusId'));
    assert.ok(keySource.includes('squareItemKey'));
    assert.ok(keySource.includes('activity.startTimeMs'));
    assert.ok(keySource.includes('activity.applyStatus'));
    assert.ok(keySource.includes('this.visualState(activity)'));

    const loadStart = pageSource.indexOf('private async loadSquare(');
    const loadEnd = pageSource.indexOf('private loadMoreSquare(', loadStart);
    assert.ok(loadStart >= 0 && loadEnd > loadStart);
    const load = pageSource.slice(loadStart, loadEnd);
    assert.ok(load.includes('++this.squareRequestId'));
    assert.ok(load.includes('requestId !== this.squareRequestId'));
    assert.ok(load.includes('const queryChanged: boolean = reset && this.squareQueryKey !== queryKey;'));
    const resetStart = load.indexOf('if (reset) {');
    const firstAwait = load.indexOf('await ErkeService.loadSquareFirstScreen');
    assert.ok(resetStart >= 0 && firstAwait > resetStart);
    const resetBlock = load.slice(resetStart, firstAwait);
    const resetChange = resetBlock.indexOf('if (queryChanged) {');
    assert.ok(resetChange >= 0);
    assert.equal(resetBlock.slice(0, resetChange).includes('this.squareActivities = [];'), false);
    const resetChangedBlock = resetBlock.slice(resetChange);
    assert.ok(resetChangedBlock.includes('this.squareActivities = [];'));
    assert.ok(resetChangedBlock.includes('this.squarePage = 1;'));
    assert.ok(resetChangedBlock.includes('this.squareHasMore = false;'));
    const catchStart = load.indexOf('} catch (error) {');
    const catchEnd = load.indexOf('} finally {', catchStart);
    const catchSource = load.slice(catchStart, catchEnd);
    const catchChange = catchSource.indexOf('if (queryChanged) {');
    assert.ok(catchChange >= 0);
    assert.equal(catchSource.slice(0, catchChange).includes('this.squareActivities = [];'), false);
    const catchChangedBlock = catchSource.slice(catchChange);
    assert.ok(catchChangedBlock.includes('this.squareActivities = [];'));
    assert.ok(catchChangedBlock.includes('this.squarePage = 1;'));
    assert.ok(catchChangedBlock.includes('this.squareHasMore = false;'));
  }],

  ['二课报名门禁：未核实请求体不发写请求并保留禁用提示', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      core.client.ErkeClient.configureApplyPayloadBuilder(null);
      const activity = makeActivity({
        startTimeMs: cst(2099, 12, 20, 14, 0),
        endTimeMs: cst(2099, 12, 20, 16, 0),
        applyStartTimeMs: cst(2020, 12, 1, 8, 0),
        applyEndTimeMs: cst(2099, 12, 19, 23, 59)
      });
      assert.equal(core.models.ERKE_OFFICIAL_URL, undefined);
      assert.equal(core.models.ERKE_CAS_SERVICE, 'https://erke.gdut.edu.cn/cgi/cas-login');
      await assert.rejects(
        core.service.ErkeService.applyActivity(activity, false),
        (error) => error instanceof core.models.ErkeError &&
          error.kind === core.models.ErkeErrorKind.UNSUPPORTED &&
          error.message.includes('未发送报名请求') &&
          !error.message.includes('官网'));
      assert.equal(env.state.requests.length, 0);
      assert.equal(env.state.loginCalls.length, 0);

      // 非报名中状态在本地直接拒绝，不发请求。
      await assert.rejects(
        core.service.ErkeService.applyActivity(makeActivity({
          capacity: 10,
          enrolled: 10,
          startTimeMs: cst(2099, 12, 20, 14, 0),
          endTimeMs: cst(2099, 12, 20, 16, 0),
          applyStartTimeMs: cst(2020, 12, 1, 8, 0),
          applyEndTimeMs: cst(2099, 12, 19, 23, 59)
        }), false),
        (error) => error instanceof core.models.ErkeError &&
          error.kind === core.models.ErkeErrorKind.PROTOCOL);
      assert.equal(env.state.requests.length, 0);

      // 仅在显式提供已核实构造器后才发送 POST。
      let builtActivityId = 0;
      core.client.ErkeClient.configureApplyPayloadBuilder({
        build(target) {
          builtActivityId = target.id;
          return {
            path: '/api/student/activity/apply',
            body: JSON.stringify({ id: target.id })
          };
        }
      });
      env.state.responses.push(ok('报名成功'));
      const result = await core.service.ErkeService.applyActivity(activity, false);
      assert.equal(result.message, '报名成功');
      assert.equal(result.needsAudit, true);
      assert.equal(builtActivityId, 9001);
      assert.equal(env.state.requests.length, 1);
      assert.equal(env.state.requests[0].options.method, 'POST');
      assert.equal(env.state.requests[0].url, 'https://erke.gdut.edu.cn/api/student/activity/apply');
      assert.equal(env.state.requests[0].options.extraData, JSON.stringify({ id: 9001 }));
      assert.equal(env.state.requests[0].options.header.Authorization, 'Bearer sample-token-1');
      core.client.ErkeClient.configureApplyPayloadBuilder(null);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课竞态：release 使晚到 CAS 失效且不 setToken', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      let resolveLogin = null;
      const loginGate = new Promise((resolve) => { resolveLogin = resolve; });
      env.state.tokenSource = () => loginGate;
      const core = loadCore(env.loader);
      const pending = settle(core.service.ErkeService.loadDashboard(true));
      await waitUntil(() => env.state.loginCalls.length === 1, 'CAS 登录开始');
      assert.equal(typeof resolveLogin, 'function');

      core.service.ErkeService.release();
      resolveLogin('late-token-after-release');
      const outcome = await pending;

      assert.equal(outcome.ok, false);
      assert.ok(outcome.error instanceof core.models.ErkeError);
      assert.equal(outcome.error.kind, core.models.ErkeErrorKind.SESSION);
      assert.equal(core.session.ErkeSession.isLoggedIn(), false);
      assert.equal(core.session.ErkeSession.getToken(), '');
      assert.equal(core.session.ErkeSession.getAccount(), '');
      assert.equal(env.state.requests.length, 0);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课竞态：换号时 pending 旧认证结果不得覆盖新账号令牌', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      let resolveUser1 = null;
      const user1Login = new Promise((resolve) => { resolveUser1 = resolve; });
      env.state.tokenSource = (username) => {
        if (username === 'test-user-1') {
          return user1Login;
        }
        return 'token-user-2';
      };
      const core = loadCore(env.loader);
      const oldPending = settle(core.auth.ErkeAuthService.currentToken());
      await waitUntil(() => env.state.loginCalls.length === 1, '旧账号登录开始');
      assert.equal(typeof resolveUser1, 'function');

      env.state.credentials = { username: 'test-user-2', password: 'test-password-2' };
      const newToken = await core.auth.ErkeAuthService.currentToken();
      assert.equal(newToken, 'token-user-2');
      assert.equal(env.state.loginCalls.length, 2);
      assert.equal(core.session.ErkeSession.getAccount(), 'test-user-2');
      assert.equal(core.session.ErkeSession.getToken(), 'token-user-2');

      resolveUser1('late-token-user-1');
      const outcome = await oldPending;
      assert.equal(outcome.ok, false);
      assert.ok(outcome.error instanceof core.models.ErkeError);
      assert.equal(outcome.error.kind, core.models.ErkeErrorKind.SESSION);
      assert.equal(core.session.ErkeSession.isLoggedIn(), true);
      assert.equal(core.session.ErkeSession.getAccount(), 'test-user-2');
      assert.equal(core.session.ErkeSession.getToken(), 'token-user-2');
    } finally {
      appStorage.restore();
    }
  }],

  ['二课竞态：旧 dashboard 晚到不写入新账号缓存', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      let releaseOverview = null;
      const overviewGate = new Promise((resolve) => {
        releaseOverview = () => resolve(
          ok(JSON.parse(fixture('erke-overview.sample.json')).result));
      });
      env.state.responses.push(() => overviewGate);
      const oldPending = settle(core.service.ErkeService.loadDashboard(true));
      await waitUntil(() => env.state.requests.length === 1, '旧 dashboard 请求开始');

      env.state.credentials = { username: 'test-user-2', password: 'test-password-2' };
      const newToken = await core.auth.ErkeAuthService.currentToken();
      assert.equal(newToken, 'sample-token-2');
      assert.equal(core.session.ErkeSession.getAccount(), 'test-user-2');

      releaseOverview();
      const stale = await oldPending;
      assert.equal(stale.ok, false);
      assert.ok(stale.error instanceof core.models.ErkeError);
      assert.equal(stale.error.kind, core.models.ErkeErrorKind.SESSION);
      assert.equal(core.service.ErkeService.cachedDashboard(), null);

      env.state.responses.push(
        ok({
          studentName: '测试学生2',
          campusId: 3,
          entryYear: 2024,
          status: '在读',
          collegeName: '',
          majorName: '',
          yearLimit: 4,
          totalPeriods: 1,
          activitiesCount: 1,
          labourPeriods: 0,
          canUseLabour: false
        }),
        ok({ modules: [], periods: [] }),
        ok([])
      );
      const fresh = await core.service.ErkeService.loadDashboard(true);
      assert.equal(fresh.overview.studentName, '测试学生2');
      assert.equal(core.service.ErkeService.cachedDashboard().overview.studentName, '测试学生2');
      assert.equal(env.state.requests.length, 4);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课竞态：旧 detail 晚到不写入新账号缓存', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      let releaseDetail = null;
      const detailGate = new Promise((resolve) => {
        releaseDetail = () => resolve(
          ok(JSON.parse(fixture('erke-detail.sample.json')).result));
      });
      env.state.responses.push(() => detailGate);
      const oldPending = settle(core.service.ErkeService.loadDetail(9001));
      await waitUntil(() => env.state.requests.length === 1, '旧 detail 请求开始');

      env.state.credentials = { username: 'test-user-2', password: 'test-password-2' };
      const newToken = await core.auth.ErkeAuthService.currentToken();
      assert.equal(newToken, 'sample-token-2');
      assert.equal(core.session.ErkeSession.getAccount(), 'test-user-2');

      releaseDetail();
      const stale = await oldPending;
      assert.equal(stale.ok, false);
      assert.ok(stale.error instanceof core.models.ErkeError);
      assert.equal(stale.error.kind, core.models.ErkeErrorKind.SESSION);

      const freshPayload = JSON.parse(fixture('erke-detail.sample.json')).result;
      freshPayload.activity.name = '新账号详情';
      env.state.responses.push(ok(freshPayload));
      const fresh = await core.service.ErkeService.loadDetail(9001);
      assert.equal(fresh.activity.name, '新账号详情');
      assert.equal(env.state.requests.length, 2);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课写请求：已核实 builder 路径受限且 POST 401 不重试', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      const activity = makeActivity({
        startTimeMs: cst(2099, 12, 20, 14, 0),
        endTimeMs: cst(2099, 12, 20, 16, 0),
        applyStartTimeMs: cst(2020, 12, 1, 8, 0),
        applyEndTimeMs: cst(2099, 12, 19, 23, 59)
      });
      const rejectedPaths = [
        '/api/student/activity/delete',
        '/api/student/activity/apply/extra',
        'https://erke.gdut.edu.cn/api/student/activity/apply'
      ];
      for (const path of rejectedPaths) {
        core.client.ErkeClient.configureApplyPayloadBuilder({
          build() {
            return { path, body: JSON.stringify({ id: 9001 }) };
          }
        });
        await assert.rejects(
          core.service.ErkeService.applyActivity(activity, false),
          (error) => error instanceof core.models.ErkeError &&
            error.kind === core.models.ErkeErrorKind.PROTOCOL
        );
      }
      assert.equal(env.state.requests.length, 0);
      assert.equal(env.state.loginCalls.length, 0);

      core.client.ErkeClient.configureApplyPayloadBuilder({
        build(target) {
          return {
            path: '/api/student/activity/apply',
            body: JSON.stringify({ id: target.id })
          };
        }
      });
      env.state.responses.push(
        rawResponse('', 401),
        ok('不应重试成功')
      );
      await assert.rejects(
        core.service.ErkeService.applyActivity(activity, false),
        (error) => error instanceof core.models.ErkeError &&
          error.kind === core.models.ErkeErrorKind.SESSION
      );
      assert.equal(env.state.requests.length, 1);
      assert.equal(env.state.requests[0].options.method, 'POST');
      assert.equal(env.state.requests[0].url,
        'https://erke.gdut.edu.cn/api/student/activity/apply');
      assert.equal(env.state.loginCalls.length, 1);
      assert.equal(core.session.ErkeSession.isLoggedIn(), false);
      core.client.ErkeClient.configureApplyPayloadBuilder(null);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课本地日程：当前学期、写入、去重与修订递增', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const repoState = {
        semester: {
          id: 'sem-1', name: '2026秋', startDate: '2026-08-31', totalWeeks: 20,
          termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
        },
        events: [],
        writes: []
      };
      env.loader.mock('data/TimetableRepository', {
        TimetableRepository: {
          async getCurrentSemester() {
            return repoState.semester;
          },
          async listEvents() {
            return repoState.events.slice();
          },
          async getEvent(context, id) {
            return repoState.events.find((item) => item.id === id) || null;
          },
          async upsertEvent(context, event) {
            repoState.writes.push(event);
            const index = repoState.events.findIndex((item) => item.id === event.id);
            if (index >= 0) {
              repoState.events[index] = event;
            } else {
              repoState.events.push(event);
            }
          }
        }
      });
      const core = loadCore(env.loader);
      const activity = makeActivity({ id: 9001 });
      const first = await core.service.ErkeService.addActivityToSchedule({}, activity);
      assert.equal(first.added, true);
      assert.equal(first.duplicate, false);
      assert.equal(first.eventId, 'erke-activity/9001');
      assert.equal(first.event.id, 'erke-activity/9001');
      assert.equal(first.event.externalId, 'erke-activity/9001');
      assert.equal(first.event.source, 'IMPORT');
      assert.equal(first.event.reminderMinutes, 30);
      assert.equal(first.event.allDay, false);
      assert.equal(first.event.startTime, Date.UTC(2025, 11, 20, 14, 0));
      assert.equal(repoState.writes.length, 1);
      assert.equal(appStorage.storage.get('timetableRevision'), 1);

      const second = await core.service.ErkeService.addActivityToSchedule({}, activity);
      assert.equal(second.added, false);
      assert.equal(second.duplicate, true);
      assert.equal(second.eventId, 'erke-activity/9001');
      assert.equal(repoState.writes.length, 1);
      assert.equal(appStorage.storage.get('timetableRevision'), 1);

      const secondActivity = makeActivity({
        id: 9002,
        name: '跨天活动',
        startTimeMs: cst(2025, 12, 20, 23, 0),
        endTimeMs: cst(2025, 12, 21, 1, 0)
      });
      const third = await core.service.ErkeService.addActivityToSchedule({}, secondActivity);
      assert.equal(third.added, true);
      assert.equal(third.event.allDay, true);
      assert.equal(repoState.writes.length, 2);
      assert.equal(appStorage.storage.get('timetableRevision'), 2);

      repoState.semester = null;
      await assert.rejects(
        core.service.ErkeService.addActivityToSchedule({}, activity),
        (error) => error instanceof core.models.ErkeError &&
          error.message.includes('当前学期'));
      assert.equal(repoState.writes.length, 2);
      repoState.semester = {
        id: 'sem-1', name: '2026秋', startDate: '2026-08-31', totalWeeks: 20,
        termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
      };

      const invalid = makeActivity({ id: 9003, endTimeMs: 0 });
      await assert.rejects(
        core.service.ErkeService.addActivityToSchedule({}, invalid),
        (error) => error instanceof core.models.ErkeError &&
          error.message.includes('时间无效'));
      assert.equal(repoState.writes.length, 2);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课详情：富文本转为纯文本，保留段落与活动时间，过滤后端内部字段', () => {
    const format = createLoader().load('pages/erke/ErkeDetailFormat');
    const text = format.cleanErkeDetailText(
      '<p>活动&amp;说明</p><script>ignore()</script>第二段<br>第三段', true);
    assert.match(text, /活动&说明\n+第二段\n+第三段/);
    assert.doesNotMatch(text, /ignore|<|>/);
    assert.equal(format.cleanErkeDetailText('App\\Models\\Activity'), '');
    assert.equal(format.cleanErkeDetailText('  [object Object]  '), '');
    const activity = makeActivity({ groupName: '活动类别', applyType: 'internal_type' });
    const { core, extra } = format.buildErkeDetailInfoSections({
      activity, departmentName: '', stuOrgName: '', colleges: [],
      participateWay: 'internal_way', participateType: '42', isApplied: false
    }, cst(2025, 12, 22, 12, 0));
    const rows = [...core, ...extra];
    assert.ok(core.some(row => row.label === '分类' && row.value === '活动类别'));
    assert.equal([...core, ...extra].some(row => row.label === '组织'), false);
    assert.equal([...core, ...extra].some(row => row.value === '测试社团'), false);
    const missingCategory = format.buildErkeDetailInfoSections({
      activity: makeActivity({ groupName: '' }), departmentName: '部门',
      stuOrgName: '不显示组织', colleges: [], participateWay: '', participateType: '',
      isApplied: false
    }, cst(2025, 12, 22, 12, 0));
    assert.ok(missingCategory.core.some(row => row.label === '分类' && row.value === '未提供'));
    assert.equal([...missingCategory.core, ...missingCategory.extra]
      .some(row => row.label === '组织' || row.value === '不显示组织'), false);
    assert.ok(core.some(row => row.label === '时间' && row.value.includes('14:00') && row.value.includes('16:00')));
    assert.ok(rows.some(row => row.label === '地点' && row.value === activity.address));
    assert.doesNotMatch(JSON.stringify(rows), /internal_type|internal_way|可报名|社团/);
  }],

  ['二课模块进度卡片：紧凑布局、40vp 触达与筛选列语义', () => {
    const pageSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/erke/ErkePage.ets'), 'utf8');
    const start = pageSource.indexOf('modulesCard() {');
    assert.ok(start >= 0, '缺少 modulesCard');
    const cellStart = pageSource.indexOf(
      'moduleCell(module: ErkeModuleProgress) {', start);
    assert.ok(cellStart > start, '缺少 moduleCell');
    const cellEnd = pageSource.indexOf('periodCard() {', cellStart);
    assert.ok(cellEnd > cellStart, '缺少 periodCard');
    const card = pageSource.slice(start, cellStart);
    const cell = pageSource.slice(cellStart, cellEnd);
    const keyStart = pageSource.indexOf('private moduleKey(');
    assert.ok(keyStart >= 0, '缺少 moduleKey');
    const keyEnd = pageSource.indexOf('private moduleRowKey(', keyStart);
    assert.ok(keyEnd > keyStart, '缺少 moduleRowKey');
    const moduleKey = pageSource.slice(keyStart, keyEnd);

    // 卡片保持单层玻璃材质、主题圆角与紧凑内边距。
    assert.ok(card.includes('.padding({ left: 12, right: 12, top: 10, bottom: 10 })'));
    assert.equal(card.includes('AppTheme.CARD_PADDING'), false);
    assert.ok(card.includes(".backgroundColor($r('app.color.profile_card_bg'))"));
    assert.ok(card.includes('.backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)'));
    assert.ok(card.includes(".border({ width: 0.5, color: '#66FFFFFF' })"));
    assert.ok(card.includes('.borderRadius(AppTheme.CARD_RADIUS)'));
    assert.ok(card.includes('.fontSize(AppTheme.FONT_BODY)'));

    // 标题与列头合并到同一行，保留点击提示与当前学期语义。
    assert.equal((card.match(/Text\('模块进度'\)/g) || []).length, 1);
    assert.ok(card.includes("Text('累计 / 本学期')"));
    assert.ok(card.includes("'点击模块查看明细'"));
    assert.ok(card.includes("'再次点击取消筛选'"));
    assert.ok(card.includes('this.selectedModuleId > 0'));
    assert.ok(card.includes('.alignItems(VerticalAlign.Bottom)'));

    // 模块按三列动态成行（通常 6 项为双行三列），不足三项补等宽占位。
    assert.match(pageSource,
      /private moduleRows\(\): ErkeModuleProgress\[\]\[\] \{\s*return buildErkeModuleRows\(this\.modules\);/);
    assert.ok(card.includes('ForEach(this.moduleRows(), (row: ErkeModuleProgress[]) => {'));
    assert.ok(card.includes('Row({ space: 8 })'));
    assert.ok(card.includes('ForEach(row, (module: ErkeModuleProgress) => {'));
    assert.ok(card.includes('this.moduleCell(module)'));
    assert.ok(card.includes('row.length < 3'));
    assert.ok(card.includes('row.length < 2'));
    assert.equal((card.match(/Blank\(\)\.layoutWeight\(1\)/g) || []).length, 2);
    assert.ok(card.includes('.alignItems(VerticalAlign.Top)'));

    // 展示名对所有模块去除末尾“活动”，进度卡与选中学时标题共用且不改原始数据。
    assert.match(pageSource,
      /private moduleDisplayName\(module: ErkeModuleProgress\): string \{\s*const name: string = erkeModuleDisplayName\(module\.name\);/);
    assert.ok(pageSource.includes('erkeModuleDisplayName(module.name)'));
    assert.ok(pageSource.includes("return found === undefined ? '全部模块' : this.moduleDisplayName(found);"));
    assert.equal(pageSource.includes('双创实训活动'), false);

    // 刷新后进度同步：key 覆盖累计/最低/规则与回退 ratio 进度。
    assert.ok(moduleKey.includes('module.earnedPeriods'));
    assert.ok(moduleKey.includes('module.minPeriods'));
    assert.ok(moduleKey.includes('module.ratio'));
    assert.ok(moduleKey.includes('erkeTermSummary(module)'));
    assert.ok(moduleKey.includes('resolveErkeModuleProgressPercent(module)'));
    assert.match(pageSource,
      /private moduleRowKey\(row: ErkeModuleProgress\[\]\): string \{\s*return row\.map\(\(module: ErkeModuleProgress\) => this\.moduleKey\(module\)\)\.join\('\|'\);/);

    // 单元格保持 40vp 以上触达、小屏多行截断、三列等宽与选中态。
    assert.ok(cell.includes('.layoutWeight(1)'));
    assert.ok(cell.includes('.constraintSize({ minHeight: 64 })'));
    assert.equal(cell.includes('minHeight: 44'), false);
    assert.ok(cell.includes('.padding({ left: 4, right: 4, top: 6, bottom: 6 })'));
    assert.ok(cell.includes('.alignItems(HorizontalAlign.Center)'));
    assert.match(cell,
      /Text\(this\.moduleDisplayName\(module\)\)\s+\.fontSize\(AppTheme\.FONT_CAPTION\)/);
    assert.match(cell, /Progress\(\{[\s\S]*?value: resolveErkeModuleProgressPercent\(module\)[\s\S]*?total: 100[\s\S]*?type: ProgressType\.Linear/);
    assert.ok(cell.includes(".width('100%')"));
    assert.ok(cell.includes('.height(6)'));
    assert.ok(cell.includes('.color(this.brandTextColor)'));
    assert.ok(cell.includes('.backgroundColor(ThemeColor.alpha(this.brandColor, 0.12))'));
    assert.ok(cell.includes('.style({ strokeWidth: 4 })'));
    assert.ok(cell.includes('Text(erkeTermSummary(module))'));
    assert.ok(cell.includes('formatErkePeriods(module.earnedPeriods)'));
    assert.match(cell, /Text\(erkeTermSummary\(module\)\)[\s\S]*?\.maxLines\(2\)/);
    assert.ok(cell.includes('.textAlign(TextAlign.Center)'));
    assert.ok(cell.includes('.textOverflow({ overflow: TextOverflow.Ellipsis })'));
    assert.ok(cell.includes('this.selectedModuleId === module.id'));
    assert.ok(cell.includes('.onClick(() => this.toggleModule(module))'));
    assert.ok(cell.includes('ThemeColor.alpha(this.brandColor, 0.08)'));
    assert.ok(cell.includes('.borderRadius(10)'));
  }],

  ['二课学时明细标题：紧凑筛选标签、40vp 触达与清除筛选', () => {
    const pageSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/erke/ErkePage.ets'), 'utf8');
    const start = pageSource.indexOf('periodCard() {');
    const end = pageSource.indexOf('if (this.sortedPeriodRecords()', start);
    assert.ok(start >= 0 && end > start, '缺少 periodCard 标题行');
    const header = pageSource.slice(start, end);

    assert.ok(header.includes("Text('学时明细')"));
    assert.ok(header.includes('Blank()'));
    assert.ok(header.includes("Text('全部模块')"));
    assert.ok(header.includes('AppTheme.TEXT_TERTIARY'));
    assert.ok(header.includes('Text(this.selectedModuleName())'));
    assert.ok(header.includes('.fontSize(AppTheme.FONT_CAPTION)'));
    assert.ok(header.includes('.flexShrink(1)'));
    assert.ok(header.includes('.maxLines(1)'));
    assert.ok(header.includes('.textOverflow({ overflow: TextOverflow.Ellipsis })'));
    assert.ok(header.includes("SymbolGlyph($r('sys.symbol.xmark'))"));
    assert.ok(header.includes('.height(28)'));
    assert.ok(header.includes('.height(40)'));
    assert.ok(header.includes('.constraintSize({ minHeight: 40 })'));
    assert.ok(header.includes(".constraintSize({ maxWidth: '62%' })"));
    assert.ok(header.includes('.backgroundColor(ThemeColor.alpha(this.brandColor, 0.12))'));
    assert.ok(header.includes('.borderRadius(14)'));
    assert.ok(header.includes('.alignItems(VerticalAlign.Center)'));
    assert.equal(header.includes('.lineHeight('), false);
    assert.equal(header.includes("Text('全部')"), false);
    assert.ok(header.includes(".accessibilityText('显示全部模块学时')"));
    assert.ok(header.includes('this.selectedModuleId = 0;'));
    assert.ok(header.includes('this.ensurePeriodActivityTimes();'));
  }],

  ['二课页面与安全：接口导出、退出清理、确认报名与凭据不落盘', async () => {
    const pageSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/erke/ErkePage.ets'), 'utf8');
    assert.ok(pageSource.includes('export struct ErkePage'));
    assert.ok(pageSource.includes('onOpenSync: () => void = () => {}'));
    assert.ok(pageSource.includes('aboutToDisappear(): void'));
    assert.ok(pageSource.includes('ErkeService.release()'));
    assert.ok(pageSource.includes('showAlertDialog'));
    assert.ok(pageSource.includes('confirmApply()'));
    assert.equal(pageSource.includes('ERKE_OFFICIAL_URL'), false);
    assert.equal(pageSource.includes('openOfficial'), false);
    assert.equal(pageSource.includes('官网'), false);
    assert.equal(pageSource.includes('测试学生信息缺失'), false);
    assert.doesNotMatch(pageSource, /this\.overview\.(studentName|entryYear|yearLimit)|Text\('第二课堂'\)/);
    assert.match(pageSource, /this\.overview\.collegeName/);
    assert.match(pageSource, /this\.overview\.majorName/);
    assert.match(pageSource, /this\.overviewCard\(\)\s+(?:if[^\n]+\s+)?this\.modulesCard\(\)/);
    assert.equal(pageSource.match(/this\.modulesCard\(\)/g).length, 1);
    assert.match(pageSource, /erkeTermSummary\(module\)/);
    assert.match(pageSource, /sortErkePeriods\(withTimes, true\)/);
    assert.doesNotMatch(pageSource, /日期正序|日期倒序|periodsNewestFirst/);
    assert.match(pageSource, /private detailExtraRows\(\): ErkeDetailInfoRow\[\] \{\s*return this\.detailSections\(\)\.extra;/);
    assert.doesNotMatch(pageSource, /label: '组织'/);
    assert.ok(pageSource.includes('bindSheet(this.showDetail'));
    assert.ok(pageSource.includes('活动广场'));
    assert.ok(pageSource.includes('我的活动'));
    assert.match(pageSource, /'我的活动'[^\n]*'学时明细'[^\n]*'活动广场'/);
    const capsule = fs.readFileSync(path.join(MAIN_ETS, 'components/ErkeCapsule.ets'), 'utf8');
    assert.match(capsule, /\.systemMaterial\(/);
    assert.match(capsule, /\.animation\(/);
    assert.match(capsule, /\.accessibilitySelected\(/);
    assert.match(pageSource + capsule, /\.bindMenu\(/);
    assert.ok(pageSource.includes('immersiveTitleBar'));
    assert.ok(pageSource.includes('titleBarAction'));
    assert.ok(pageSource.includes("titleBarAction('刷新'"));
    assert.ok(pageSource.includes('refreshCurrent()'));
    assert.ok(pageSource.includes('加入本地日程'));
    assert.ok(pageSource.includes('erkeApplyStateLabel'));
    assert.ok(pageSource.includes('UNSUPPORTED'));
    assert.ok(pageSource.includes('加载更多'));
    assert.ok(pageSource.includes('报名未开始') === false); // 标签来自 ErkeLogic

    const serviceFiles = [
      'ErkeModels.ets', 'ErkeLogic.ets', 'ErkeParser.ets', 'ErkeSession.ets',
      'ErkeAuthService.ets', 'ErkeClient.ets', 'ErkeSchedule.ets', 'ErkeService.ets', 'ErkeProgress.ets'
    ];
    for (const name of serviceFiles) {
      const source = fs.readFileSync(path.join(MAIN_ETS, 'services/erke', name), 'utf8');
      assert.equal(source.includes('hilog'), false, `${name} 不应写日志`);
      assert.equal(source.includes('console.'), false, `${name} 不应写控制台日志`);
      assert.equal(source.includes('preferences'), false, `${name} 不应使用 Preferences 存令牌`);
      assert.equal(source.includes('AssetStore'), false, `${name} 不应持久化令牌`);
    }
    const authSource = fs.readFileSync(
      path.join(MAIN_ETS, 'services/erke/ErkeAuthService.ets'), 'utf8');
    assert.ok(authSource.includes('loginForErke'));
    assert.ok(authSource.includes('CredentialsStore.load'));
    assert.equal(authSource.includes('CredentialsStore.save'), false);
    const clientSource = fs.readFileSync(
      path.join(MAIN_ETS, 'services/erke/ErkeClient.ets'), 'utf8');
    assert.ok(clientSource.includes('Authorization'));
    assert.ok(clientSource.includes('Bearer ${token}'));
    assert.ok(clientSource.includes('configureApplyPayloadBuilder'));
    assert.ok(clientSource.includes('UNSUPPORTED'));

    const logic = createLoader().load('services/erke/ErkeLogic');
    assert.equal(logic.erkeApplyStateLabel(createLoader().load('services/erke/ErkeModels').ErkeApplyState.NOT_STARTED),
      '报名未开始');
  }],


  ['二课个人缓存：72 小时跨页面复用、分页/学时补全、过期刷新与失败不续期', async () => {
    const appStorage = installStorage();
    const originalNow = Date.now;
    let now = Date.UTC(2025, 0, 1, 0, 0, 0);
    Date.now = () => now;
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      const overview = JSON.parse(fixture('erke-overview.sample.json')).result;
      const modules = JSON.parse(fixture('erke-modules.sample.json')).result;
      const page1 = JSON.parse(fixture('erke-activities.sample.json')).result;
      const page2 = {
        items: [Object.assign({}, page1.items[0], { id: 9003, name: '测试活动三' })],
        currentPage: 2,
        lastPage: 2,
        total: 3
      };
      env.state.responses.push(
        ok(overview), ok(modules), ok(modules.periods), ok(page1), ok(page2));
      const firstDashboard = await core.service.ErkeService.loadDashboard(true);
      assert.equal(firstDashboard.fetchedAt, now);
      assert.equal(env.state.loginCalls.length, 1);
      const firstPage = await core.service.ErkeService.loadMyActivities(1, 45);
      const secondPage = await core.service.ErkeService.loadMyActivities(2, 45);
      assert.equal(firstPage.items.length, 2);
      assert.equal(secondPage.items[0].id, 9003);
      assert.equal(env.state.requests.length, 5);
      assert.equal(env.state.loginCalls.length, 1);

      // release 释放 token/详情但保留个人缓存；同账号重进不认证、不请求。
      core.service.ErkeService.release();
      assert.equal(core.session.ErkeSession.isLoggedIn(), false);
      assert.equal(core.service.ErkeService.cachedDashboard(), null);
      now += 72 * 60 * 60 * 1000 - 1;
      const cachedDashboard = await core.service.ErkeService.loadDashboard(false);
      assert.equal(cachedDashboard.fetchedAt, firstDashboard.fetchedAt);
      assert.equal(cachedDashboard.overview.studentName, '测试学生');
      const cachedPage1 = await core.service.ErkeService.loadMyActivities(1, 45);
      const cachedPage2 = await core.service.ErkeService.loadMyActivities(2, 45);
      assert.equal(cachedPage1.items.length, 2);
      assert.equal(cachedPage2.items[0].id, 9003);
      assert.equal(env.state.loginCalls.length, 1);
      assert.equal(env.state.requests.length, 5);
      const progress = env.loader.load('services/erke/ErkeProgress');
      const enriched = progress.withErkeActivityTimes(
        cachedDashboard.periodRecords, cachedPage1.items);
      assert.equal(enriched[0].activityTimeText, '2025-12-20 14:00');

      // 过期后失败保留旧快照且不续期；下次自动访问仍重试。
      now += 2;
      env.state.responses.push({ reject: 'socket closed' });
      await assert.rejects(
        core.service.ErkeService.loadDashboard(false),
        (error) => error instanceof core.models.ErkeError &&
          error.kind === core.models.ErkeErrorKind.NETWORK);
      const staleDashboard = await core.service.ErkeService.cachedDashboardSnapshot();
      assert.ok(staleDashboard !== null);
      assert.equal(staleDashboard.fetchedAt, firstDashboard.fetchedAt);
      const requestsAfterFailure = env.state.requests.length;
      const loginAfterFailure = env.state.loginCalls.length;
      assert.equal(loginAfterFailure, 2);
      env.state.responses.push(ok(overview), ok(modules), ok(modules.periods));
      const refreshed = await core.service.ErkeService.loadDashboard(false);
      assert.equal(refreshed.fetchedAt, now);
      assert.equal(env.state.requests.length, requestsAfterFailure + 3);
      assert.equal(env.state.loginCalls.length, loginAfterFailure);

      // 手动刷新在有效期内仍强制拉取。
      env.state.responses.push(ok(overview), ok(modules), ok(modules.periods));
      const forced = await core.service.ErkeService.loadDashboard(true);
      assert.equal(forced.fetchedAt, now);
      assert.equal(env.state.requests.length, requestsAfterFailure + 6);

      // 我的活动同样过期失败保留旧值、过期成功更新；强制刷新使后续页缓存失效。
      now += 72 * 60 * 60 * 1000 + 1;
      env.state.responses.push({ reject: 'socket closed' });
      await assert.rejects(
        core.service.ErkeService.loadMyActivities(1, 45),
        (error) => error instanceof core.models.ErkeError &&
          error.kind === core.models.ErkeErrorKind.NETWORK);
      const stalePage = await core.service.ErkeService.cachedMyActivities(1, 45);
      assert.ok(stalePage !== null);
      assert.equal(stalePage.items.length, 2);
      const pageRequestsBefore = env.state.requests.length;
      env.state.responses.push(ok({
        items: [Object.assign({}, page1.items[0], { name: '新首屏活动' })],
        currentPage: 1,
        lastPage: 3,
        total: 3
      }));
      const refreshedPage = await core.service.ErkeService.loadMyActivities(1, 45);
      assert.equal(refreshedPage.items[0].name, '新首屏活动');
      assert.equal(env.state.requests.length, pageRequestsBefore + 1);
      const freshPageCached = await core.service.ErkeService.loadMyActivities(1, 45);
      assert.equal(freshPageCached.items[0].name, '新首屏活动');
      assert.equal(env.state.requests.length, pageRequestsBefore + 1);
      env.state.responses.push(ok({
        items: [Object.assign({}, page1.items[0], { name: '强制刷新活动' })],
        currentPage: 1,
        lastPage: 1,
        total: 1
      }));
      const forcedPage = await core.service.ErkeService.loadMyActivities(1, 45, true);
      assert.equal(forcedPage.items[0].name, '强制刷新活动');
      assert.equal(env.state.requests.length, pageRequestsBefore + 2);
      env.state.responses.push(ok({
        items: [Object.assign({}, page1.items[0], { id: 9004, name: '新第二页' })],
        currentPage: 2,
        lastPage: 2,
        total: 2
      }));
      const pagedAgain = await core.service.ErkeService.loadMyActivities(2, 45);
      assert.equal(pagedAgain.items[0].id, 9004);
      assert.equal(env.state.requests.length, pageRequestsBefore + 3);
    } finally {
      Date.now = originalNow;
      appStorage.restore();
    }
  }],

  ['二课个人缓存归属：快照校验已存账号、换号/登出/Jxfw 世代失效', async () => {
    const appStorage = installStorage();
    try {
      const env = createErkeEnv();
      const core = loadCore(env.loader);
      const overview = JSON.parse(fixture('erke-overview.sample.json')).result;
      const modules = JSON.parse(fixture('erke-modules.sample.json')).result;
      const page1 = JSON.parse(fixture('erke-activities.sample.json')).result;
      env.state.responses.push(ok(overview), ok(modules), ok(modules.periods), ok(page1));
      await core.service.ErkeService.loadDashboard(true);
      await core.service.ErkeService.loadMyActivities(1, 45);

      env.state.credentials = { username: 'test-user-2', password: 'test-password-2' };
      assert.equal(await core.service.ErkeService.cachedDashboardSnapshot(), null);
      assert.equal(await core.service.ErkeService.cachedMyActivities(1, 45), null);
      env.state.responses.push(
        ok({
          studentName: '测试学生2',
          campusId: 3,
          entryYear: 2024,
          status: '在读',
          collegeName: '',
          majorName: '',
          yearLimit: 4,
          totalPeriods: 1,
          activitiesCount: 1,
          labourPeriods: 0,
          canUseLabour: false
        }),
        ok({ modules: [], periods: [] }),
        ok([]),
        ok(page1)
      );
      const second = await core.service.ErkeService.loadDashboard(false);
      assert.equal(second.overview.studentName, '测试学生2');
      assert.equal(env.state.loginCalls.length, 2);
      const secondPage = await core.service.ErkeService.loadMyActivities(1, 45);
      assert.equal(secondPage.items.length, 2);
      assert.equal(env.state.requests.length, 8);

      env.state.credentials = null;
      assert.equal(await core.service.ErkeService.cachedDashboardSnapshot(), null);
      assert.equal(await core.service.ErkeService.cachedMyActivities(1, 45), null);
      await assert.rejects(
        core.service.ErkeService.loadDashboard(false),
        (error) => error instanceof core.models.ErkeError &&
          error.kind === core.models.ErkeErrorKind.CREDENTIALS);
      assert.equal(env.state.loginCalls.length, 2);
      assert.equal(env.state.requests.length, 8);

      env.state.credentials = { username: 'test-user-1', password: 'test-password-1' };
      env.state.responses.push(ok(overview), ok(modules), ok(modules.periods));
      await core.service.ErkeService.loadDashboard(false);
      assert.equal(env.state.loginCalls.length, 3);
      assert.equal(env.state.requests.length, 11);

      // 页面已销毁时登出/换号通过 Jxfw 世代变化使旧缓存失效。
      const jxfw = env.loader.load('services/jxfw/JxfwSession').JxfwSession;
      const beforeEpoch = jxfw.epoch();
      jxfw.clear();
      assert.equal(jxfw.epoch(), beforeEpoch + 1);
      assert.equal(await core.service.ErkeService.cachedDashboardSnapshot(), null);
      assert.equal(await core.service.ErkeService.cachedMyActivities(1, 45), null);
      env.state.responses.push(ok(overview), ok(modules), ok(modules.periods));
      const afterEpoch = await core.service.ErkeService.loadDashboard(false);
      assert.equal(afterEpoch.overview.studentName, '测试学生');
      assert.equal(env.state.requests.length, 14);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课个人缓存竞态：读取凭据期间 release 不重启认证，并发刷新不误杀', async () => {
    const appStorage = installStorage();
    try {
      // release 发生在读取已存账号 await 期间：不得继续启动登录/请求。
      const env = createErkeEnv();
      let releaseCred = null;
      const credGate = new Promise((resolve) => { releaseCred = resolve; });
      let loads = 0;
      env.loader.mock('services/jxfw/CredentialsStore', {
        CredentialsStore: {
          async load() {
            loads++;
            if (loads === 1) {
              await credGate;
            }
            return env.state.credentials;
          },
          async save() {},
          async clear() {}
        },
        SavedCredentials: class SavedCredentials {}
      });
      const core = loadCore(env.loader);
      const pending = settle(core.service.ErkeService.loadDashboard(false));
      await waitUntil(() => loads === 1, '凭据读取开始');
      core.service.ErkeService.release();
      releaseCred();
      const outcome = await pending;
      assert.equal(outcome.ok, false);
      assert.ok(outcome.error instanceof core.models.ErkeError);
      assert.equal(outcome.error.kind, core.models.ErkeErrorKind.SESSION);
      assert.equal(env.state.loginCalls.length, 0);
      assert.equal(env.state.requests.length, 0);

      // 同账号页面重进后，仪表盘与我的活动并发刷新共享首次登录，不因会话修订变化误杀。
      const concurrentEnv = createErkeEnv();
      const overview = JSON.parse(fixture('erke-overview.sample.json')).result;
      const modules = JSON.parse(fixture('erke-modules.sample.json')).result;
      const page1 = JSON.parse(fixture('erke-activities.sample.json')).result;
      concurrentEnv.state.responses.push(
        ok(overview), ok(modules), ok(modules.periods), ok(page1));
      let secondCred = null;
      const secondGate = new Promise((resolve) => { secondCred = resolve; });
      let credIndex = 0;
      concurrentEnv.loader.mock('services/jxfw/CredentialsStore', {
        CredentialsStore: {
          load() {
            credIndex++;
            if (credIndex === 2) {
              return secondGate.then(() => concurrentEnv.state.credentials);
            }
            return Promise.resolve(concurrentEnv.state.credentials);
          },
          async save() {},
          async clear() {}
        },
        SavedCredentials: class SavedCredentials {}
      });
      const concurrentCore = loadCore(concurrentEnv.loader);
      const dashboardPending =
        settle(concurrentCore.service.ErkeService.loadDashboard(false));
      const myPending =
        settle(concurrentCore.service.ErkeService.loadMyActivities(1, 45));
      await waitUntil(() => concurrentEnv.state.requests.length >= 1, '仪表盘首次认证开始请求');
      secondCred();
      const [dashboardOutcome, myOutcome] = await Promise.all([dashboardPending, myPending]);
      assert.equal(dashboardOutcome.ok, true);
      assert.equal(myOutcome.ok, true);
      assert.equal(concurrentEnv.state.loginCalls.length, 1);
      assert.equal(concurrentEnv.state.requests.length, 4);
    } finally {
      appStorage.restore();
    }
  }],

  ['二课入口与路由：二课/体测服务卡片交换与 Index 路由注入', async () => {
    const campusSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/campus/CampusPage.ets'), 'utf8');
    assert.ok(campusSource.includes('onOpenErke: () => void = () => {}'));
    assert.equal(campusSource.includes('onOpenPhysical'), false);
    assert.ok(campusSource.includes("$r('app.string.campus_erke')"));
    assert.ok(campusSource.includes("$r('app.string.campus_erke_desc')"));
    assert.ok(campusSource.includes('() => this.onOpenErke()'));
    assert.equal(campusSource.includes('campus_physical'), false);

    const moreSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/campus/MoreServicesPage.ets'), 'utf8');
    assert.ok(moreSource.includes('onOpenPhysical: () => void = () => {}'));
    assert.ok(moreSource.includes("$r('app.string.campus_physical')"));
    assert.ok(moreSource.includes("$r('app.string.campus_physical_desc')"));
    assert.ok(moreSource.includes('() => this.onOpenPhysical()'));
    assert.equal(moreSource.includes('onOpenErke'), false);
    assert.equal(moreSource.includes('campus_erke'), false);

    const indexSource = fs.readFileSync(path.join(MAIN_ETS, 'pages/Index.ets'), 'utf8');
    assert.ok(indexSource.includes("import { ErkePage } from './erke/ErkePage'"));
    assert.ok(indexSource.includes("name === 'erke'"));
    assert.ok(indexSource.includes(
      "ErkePage({ onOpenSync: () => this.stack.pushPathByName('sync', null) })"));
    assert.ok(indexSource.includes("name === 'physical'"));
    assert.ok(indexSource.includes(
      "PhysicalTestPage({ onOpenLogin: () => this.stack.pushPathByName('tzcs-login', null) })"));

    const campusCallStart = indexSource.indexOf('CampusPage({');
    assert.ok(campusCallStart >= 0);
    const campusCall = indexSource.slice(campusCallStart, indexSource.indexOf('})', campusCallStart));
    assert.ok(campusCall.includes("onOpenErke: () => this.stack.pushPathByName('erke', null)"));
    assert.equal(campusCall.includes('onOpenPhysical'), false);

    const moreCallStart = indexSource.indexOf('MoreServicesPage({');
    assert.ok(moreCallStart >= 0);
    const moreCall = indexSource.slice(moreCallStart, indexSource.indexOf('})', moreCallStart));
    assert.ok(moreCall.includes("onOpenPhysical: () => this.stack.pushPathByName('physical', null)"));
    assert.equal(moreCall.includes('onOpenErke'), false);
  }],

  ['校园入口卡片指标：只读缓存、可见刷新与独立会话隔离', async () => {
    const cardPath = path.join(MAIN_ETS, 'components/CampusServiceCard.ets');
    assert.ok(fs.existsSync(cardPath), '应提供带指标的共用卡片组件');
    const cardSource = fs.readFileSync(cardPath, 'utf8');
    assert.ok(cardSource.includes('@Prop metric: string'));
    assert.ok(cardSource.includes('@Prop metricLabel: string'));
    assert.ok(cardSource.includes('export struct CampusServiceCard'));
    assert.ok(cardSource.includes('.height(118)'));
    assert.ok(cardSource.includes('TextOverflow.Ellipsis'));
    assert.ok(cardSource.includes('.accessibilityText(this.metricAccessibility())'));
    assert.ok(cardSource.includes(".accessibilityLevel('no')"));

    const campusSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/campus/CampusPage.ets'), 'utf8');
    assert.ok(campusSource.includes("import { CampusServiceCard } from '../../components/CampusServiceCard';"));
    assert.ok(campusSource.includes("import { GradeService } from '../../services/grades/GradeService';"));
    assert.ok(campusSource.includes("import { ErkeService } from '../../services/erke/ErkeService';"));
    assert.ok(campusSource.includes("@Prop @Watch('onVisibleChange') visible: boolean = false;"));
    assert.ok(campusSource.includes('GradeService.cardGpa(this.context())'));
    assert.ok(campusSource.includes('ErkeService.cardTermPeriods()'));
    assert.ok(campusSource.includes("metricLabel: '加权均绩'"));
    assert.ok(campusSource.includes("metricLabel: '本学期'"));
    assert.ok(campusSource.includes('resetCardMetrics'));
    assert.ok(campusSource.includes('cardResultCurrent'));
    assert.ok(campusSource.includes('if (this.visible) {\n      this.loadCardMetrics();'));
    assert.equal(campusSource.includes('GradeService.sync'), false, '卡片不得触发成绩抓取');
    assert.equal(campusSource.includes('ErkeService.loadDashboard'), false, '卡片不得触发二课抓取');

    const moreSource = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/campus/MoreServicesPage.ets'), 'utf8');
    assert.ok(moreSource.includes("import { CampusServiceCard } from '../../components/CampusServiceCard';"));
    assert.ok(moreSource.includes("import { EvaluationService } from '../../services/evaluation/EvaluationService';"));
    assert.ok(moreSource.includes("import { TzcsCacheService } from '../../services/tzcs/TzcsCache';"));
    assert.ok(moreSource.includes('EvaluationService.cardProgress()'));
    assert.ok(moreSource.includes('TzcsCacheService.cardScore(this.context())'));
    assert.ok(moreSource.includes("metricLabel: '已评'"));
    assert.ok(moreSource.includes("metricLabel: '总分'"));
    assert.ok(moreSource.includes("@StorageLink('jxfwSessionRevision')"));
    assert.ok(moreSource.includes("@StorageLink('tzcsSessionRevision')"));
    assert.ok(moreSource.includes('.onShown(() => this.onDestinationShown())'));
    assert.ok(moreSource.includes('.onHidden(() => this.onDestinationHidden())'));
    assert.ok(moreSource.includes('this.loadDashboard(false);'));
    const shownStart = moreSource.indexOf('private onDestinationShown(): void {');
    assert.ok(shownStart >= 0);
    const shownBody = moreSource.slice(shownStart, moreSource.indexOf('}', shownStart));
    assert.ok(shownBody.includes('loadCardMetrics'));
    assert.equal(shownBody.includes('loadDashboard'), false, 'onShown 返回不得重复拉取校园数据');
    const hiddenStart = moreSource.indexOf('private onDestinationHidden(): void {');
    assert.ok(hiddenStart >= 0);
    const hiddenBody = moreSource.slice(hiddenStart, moreSource.indexOf('}', hiddenStart));
    assert.equal(hiddenBody.includes('requestSeq'), false, 'onHidden 不得打断校园数据请求');
    assert.equal(hiddenBody.includes('loading'), false, 'onHidden 不得改动校园数据 loading');
    assert.ok(moreSource.includes('this.evalSeq !== seq'));
    assert.ok(moreSource.includes('this.physicalSeq !== seq'));
    assert.equal(moreSource.includes('EvaluationService.loadItems'), false, '卡片不得拉取教评名单');
    assert.equal(moreSource.includes('TzcsClient'), false, '卡片不得触发体测网络请求');

    const indexSource = fs.readFileSync(path.join(MAIN_ETS, 'pages/Index.ets'), 'utf8');
    const campusCallStart = indexSource.indexOf('CampusPage({');
    assert.ok(campusCallStart >= 0);
    const campusCall = indexSource.slice(campusCallStart, indexSource.indexOf('})', campusCallStart));
    assert.ok(campusCall.includes('visible: this.pageVisible && this.navBarVisible && this.currentTab === 3'));
  }]
];

if (require.main === module) {
  const timeoutMs = Number(process.env.OFFLINE_TEST_TIMEOUT_MS || 5000);
  (async () => {
    let failed = 0;
    for (const [name, run] of tests) {
      let timer;
      try {
        await Promise.race([
          run(),
          new Promise((resolve, reject) => {
            timer = setTimeout(() => reject(new Error(`测试超时（${timeoutMs}ms）`)), timeoutMs);
          })
        ]);
        console.log(`PASS  ${name}`);
      } catch (error) {
        failed++;
        console.log(`FAIL  ${name}`);
        console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 5).join('\n      ') : error}`);
      } finally {
        clearTimeout(timer);
      }
    }
    console.log(`\n${tests.length - failed} passed, ${failed} failed`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  })();
}

module.exports = { tests };
