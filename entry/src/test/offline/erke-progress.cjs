'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const { createLoader } = require('./harness.cjs');

function cst(year, month, day, hour, minute, second) {
  return Date.UTC(year, month - 1, day, hour, minute, second || 0) -
    8 * 60 * 60 * 1000;
}

function currentTermInfo(loader) {
  const terms = loader.load('services/jxfw/JxfwTerms');
  const code = terms.currentTermCode(new Date());
  const startYear = Number.parseInt(code.slice(0, 4), 10);
  const term = code.endsWith('01') ? 1 : 2;
  return { code, startYear, term };
}

function makeCoursePayload(options) {
  const opts = options || {};
  const termNumber = opts.term;
  const otherTerm = termNumber === 1 ? 2 : 1;
  const schoolYear = opts.schoolYear === undefined ? 2 : opts.schoolYear;
  const rules = opts.rules || [
    { school_year: 1, term: 1, required_periods: 1, optional_periods: null },
    { school_year: schoolYear, term: termNumber, required_periods: 3, optional_periods: null },
    { school_year: schoolYear, term: otherTerm, required_periods: 10, optional_periods: null },
    { school_year: 3, term: termNumber, required_periods: 5, optional_periods: null },
    { school_year: schoolYear, term: termNumber, optional_periods: null },
    { school_year: schoolYear, term: termNumber, required_periods: 'bad', optional_periods: null },
    { school_year: 0, term: termNumber, required_periods: 2, optional_periods: null }
  ];
  const periods = opts.periods || [
    {
      id: 101,
      periods: 1.5,
      periodable_type: 'activity',
      periodable_id: 9001,
      top_activity_group_id: 1,
      activity_group_id: 11,
      school_year: schoolYear,
      is_active: true,
      term: { id: 202501, term: termNumber },
      created_at_datetime: '2025-12-01 10:00:00',
      periodable: {
        id: 9001,
        name: '活动一',
        started_at_datetime: '2025-11-20 14:30:45'
      }
    },
    {
      id: 102,
      periods: 0.5,
      periodable_type: 'activity',
      periodable_id: 9002,
      top_activity_group_id: 1,
      activity_group_id: 12,
      school_year: schoolYear,
      is_active: true,
      term: { id: 202501, term: termNumber },
      created_at_datetime: '2025-12-02 10:00:00',
      periodable: {
        id: 9002,
        name: '活动二',
        started_at_datetime: ''
      }
    },
    {
      id: 103,
      periods: 8,
      periodable_type: 'activity',
      periodable_id: 9003,
      top_activity_group_id: 1,
      activity_group_id: 13,
      school_year: schoolYear,
      is_active: false,
      term: { id: 202501, term: termNumber },
      created_at_datetime: '2025-12-03 10:00:00',
      periodable: { id: 9003, name: '无效明细' }
    },
    {
      id: 104,
      periods: 7,
      periodable_type: 'activity',
      periodable_id: 9004,
      top_activity_group_id: 1,
      activity_group_id: 14,
      school_year: schoolYear,
      is_active: true,
      term: { id: 202502, term: otherTerm },
      created_at_datetime: '2025-12-04 10:00:00',
      periodable: { id: 9004, name: '其它学期' }
    },
    {
      id: 105,
      periods: 9,
      periodable_type: 'activity',
      periodable_id: 9005,
      top_activity_group_id: 1,
      activity_group_id: 15,
      school_year: 3,
      is_active: true,
      term: { id: 202501, term: termNumber },
      created_at_datetime: '2025-12-05 10:00:00',
      periodable: { id: 9005, name: '其它学年' }
    }
  ];
  return {
    status: 200,
    result: {
      items: [{
        id: 1,
        name: '思想成长',
        min_periods_in_uni: 99,
        periods: periods,
        rules: rules
      }]
    }
  };
}

function makeRecord(overrides) {
  return {
    id: 1,
    periods: 1,
    topGroupId: 1,
    groupId: 1,
    termId: '202501',
    schoolYear: '2',
    termLabel: '',
    activityId: 9001,
    activityName: '测试活动',
    sourceType: 'activity',
    createdAtText: '',
    schoolYearOrdinal: 2,
    termNumber: 1,
    isActive: true,
    ...(overrides || {})
  };
}

function makeActivity(overrides) {
  return {
    id: 9001,
    name: '测试活动',
    host: '',
    campusId: 1,
    topGroupId: 1,
    groupId: 1,
    groupName: '',
    isLabour: false,
    periods: 1,
    address: '',
    startTimeIso: '',
    startTimeText: '',
    startTimeMs: cst(2025, 12, 20, 14, 0),
    endTimeIso: '',
    endTimeText: '',
    endTimeMs: 0,
    applyStartTimeIso: '',
    applyStartTimeText: '',
    applyStartTimeMs: 0,
    applyEndTimeIso: '',
    applyEndTimeText: '',
    applyEndTimeMs: 0,
    applyType: '',
    capacity: 0,
    enrolled: 0,
    applyStatus: '',
    activityStatus: '',
    coverUrl: '',
    isApplyNeedAudit: false,
    isApplied: false,
    ...(overrides || {})
  };
}

const tests = [
  ['二课学期规则解析：rules 与 periods 真实字段及活动时间', async () => {
    const loader = createLoader();
    const parser = loader.load('services/erke/ErkeParser');
    const progress = loader.load('services/erke/ErkeProgress');
    const term = currentTermInfo(loader);

    const payload = makeCoursePayload({ term: term.term });
    const parsed = parser.ErkeParser.parseDashboardModules(JSON.stringify(payload));
    assert.equal(parsed.modules.length, 1);
    const module = parsed.modules[0];
    assert.equal(module.minPeriods, 99);
    assert.equal(module.entryYear, 0);
    assert.equal(module.rules.length, 4);
    assert.deepEqual(module.rules[1], {
      schoolYear: 2,
      term: term.term,
      requiredPeriods: 3,
      optionalPeriods: null
    });
    assert.equal(module.rules.some((rule) => rule.requiredPeriods === 0), false);
    assert.equal(module.records.length, 5);

    const first = module.records[0];
    assert.equal(first.schoolYearOrdinal, 2);
    assert.equal(first.termNumber, term.term);
    assert.equal(first.isActive, true);
    assert.equal(first.activityTimeText, '2025-11-20 14:30');
    assert.equal(first.createdAtText, '2025-12-01 10:00');
    const second = module.records[1];
    assert.equal(second.activityTimeText, undefined);
    const inactive = module.records[2];
    assert.equal(inactive.isActive, false);
    assert.equal(progress.erkeTermSummary(module), '无法判断');

    module.entryYear = term.startYear - 1;
    assert.equal(progress.erkeTermSummary(module), '2 / 3 · 差 1 学时');

    const periodPayload = {
      status: 200,
      result: [{
        id: 501,
        periods: 1.5,
        periodable_type: 'activity',
        periodable_id: 9001,
        school_year: 2,
        is_active: true,
        term: { id: 202501, term: term.term },
        created_at_datetime: '2025-12-01 10:00:00',
        periodable: {
          id: 9001,
          name: '活动一',
          started_at_datetime: ''
        }
      }]
    };
    const records = parser.ErkeParser.parsePeriodRecords(JSON.stringify(periodPayload));
    assert.equal(records.length, 1);
    assert.equal(records[0].schoolYearOrdinal, 2);
    assert.equal(records[0].termNumber, term.term);
    assert.equal(records[0].isActive, true);
    assert.equal(records[0].activityTimeText, undefined);
  }],

  ['二课学期摘要：达标、差学时、无规则、无法判断与小数精度', async () => {
    const loader = createLoader();
    const parser = loader.load('services/erke/ErkeParser');
    const progress = loader.load('services/erke/ErkeProgress');
    const term = currentTermInfo(loader);
    const entryYear = term.startYear - 1;

    const parsed = parser.ErkeParser.parseDashboardModules(
      JSON.stringify(makeCoursePayload({ term: term.term })));
    const module = parsed.modules[0];
    module.entryYear = entryYear;
    assert.equal(progress.erkeTermSummary(module), '2 / 3 · 差 1 学时');

    const metModule = {
      id: 2,
      name: '已达标模块',
      minPeriods: 100,
      maxPeriods: 0,
      ratio: 0,
      maxCredit: 0,
      earnedPeriods: 100,
      entryYear: entryYear,
      rules: [{
        schoolYear: 2,
        term: term.term,
        requiredPeriods: 3,
        optionalPeriods: null
      }],
      records: [
        makeRecord({
          schoolYearOrdinal: 2,
          termNumber: term.term,
          periods: 1.5,
          isActive: true
        }),
        makeRecord({
          schoolYearOrdinal: 2,
          termNumber: term.term,
          periods: 1.5,
          isActive: true
        }),
        makeRecord({
          schoolYearOrdinal: 2,
          termNumber: term.term === 1 ? 2 : 1,
          periods: 50,
          isActive: true
        }),
        makeRecord({
          schoolYearOrdinal: 2,
          termNumber: term.term,
          periods: 50,
          isActive: false
        })
      ]
    };
    assert.equal(progress.erkeTermSummary(metModule), '3 / 3 · 已达标');

    const decimalModule = {
      ...metModule,
      rules: [{
        schoolYear: 2,
        term: term.term,
        requiredPeriods: 0.3,
        optionalPeriods: null
      }],
      records: [
        makeRecord({ schoolYearOrdinal: 2, termNumber: term.term, periods: 0.1 }),
        makeRecord({ schoolYearOrdinal: 2, termNumber: term.term, periods: 0.2 })
      ]
    };
    assert.equal(progress.erkeTermSummary(decimalModule), '0.3 / 0.3 · 已达标');

    const noRuleModule = {
      ...metModule,
      rules: [{
        schoolYear: 3,
        term: term.term,
        requiredPeriods: 3,
        optionalPeriods: null
      }]
    };
    assert.equal(progress.erkeTermSummary(noRuleModule), '本学期无规则');

    const emptyRulesModule = { ...metModule, rules: [] };
    assert.equal(progress.erkeTermSummary(emptyRulesModule), '本学期无规则');

    const missingRequiredModule = {
      ...metModule,
      rules: [{
        schoolYear: 2,
        term: term.term,
        optionalPeriods: null
      }]
    };
    assert.equal(progress.erkeTermSummary(missingRequiredModule), '本学期无规则');

    const noEntryYearModule = { ...metModule, entryYear: undefined };
    assert.equal(progress.erkeTermSummary(noEntryYearModule), '无法判断');
    assert.equal(progress.erkeTermSummary({ ...metModule, entryYear: 0 }), '无法判断');
    assert.equal(progress.erkeTermSummary({ ...metModule, entryYear: NaN }), '无法判断');
    assert.equal(progress.erkeTermSummary({ ...metModule, entryYear: term.startYear + 1 }),
      '无法判断');
  }],

  ['二课服务汇入 entryYear 并供学期摘要使用', async () => {
    const loader = createLoader();
    const term = currentTermInfo(loader);
    const parser = loader.load('services/erke/ErkeParser');
    const parsedModules = parser.ErkeParser.parseDashboardModules(
      JSON.stringify(makeCoursePayload({ term: term.term })));
    const overview = {
      studentName: '测试学生',
      campusId: 1,
      entryYear: term.startYear - 1,
      status: '在读',
      collegeName: '',
      majorName: '',
      yearLimit: 4,
      totalPeriods: 0,
      activitiesCount: 0,
      labourPeriods: 0,
      canUseLabour: false
    };
    loader.provide('@kit.AbilityKit', { common: {} });
    loader.mock('data/TimetableRepository', {
      TimetableRepository: {
        async getCurrentSemester() { return null; },
        async listEvents() { return []; },
        async getEvent() { return null; },
        async upsertEvent() {}
      }
    });
    loader.mock('state/TimetableState', {
      TimetableState: { bump() {} }
    });
    loader.mock('services/erke/ErkeAuthService', {
      ErkeAuthService: {
        async currentToken() { return 'test-token'; },
        releaseSession() {}
      }
    });
    loader.mock('services/erke/ErkeSession', {
      ErkeSession: {
        getAccount() { return 'test-user'; },
        getRevision() { return 1; },
        isLoggedIn() { return true; },
        getToken() { return 'test-token'; }
      }
    });
    loader.mock('services/erke/ErkeClient', {
      ErkeClient: class {
        async fetchOverview() { return overview; }
        async fetchDashboardModules() { return parsedModules; }
        async fetchPeriodRecords() { return []; }
      }
    });

    const service = loader.load('services/erke/ErkeService');
    const progress = loader.load('services/erke/ErkeProgress');
    const dashboard = await service.ErkeService.loadDashboard(true);
    assert.equal(dashboard.modules.length, 1);
    assert.equal(dashboard.modules[0].entryYear, overview.entryYear);
    assert.equal(progress.erkeTermSummary(dashboard.modules[0]), '2 / 3 · 差 1 学时');
    const cached = service.ErkeService.cachedDashboard();
    assert.ok(cached !== null);
    assert.equal(cached.modules[0].entryYear, overview.entryYear);
    service.ErkeService.clearCache();
  }],

  ['二课明细排序：活动时间优先、缺失回退、无日期置底与稳定顺序', async () => {
    const loader = createLoader();
    const progress = loader.load('services/erke/ErkeProgress');

    const records = [
      makeRecord({
        id: 1,
        activityTimeText: '2025-12-20 10:00',
        createdAtText: '2025-12-25 10:00'
      }),
      makeRecord({
        id: 2,
        activityTimeText: '2025-12-21 09:00',
        createdAtText: '2025-12-01 10:00'
      }),
      makeRecord({
        id: 3,
        activityTimeText: undefined,
        createdAtText: '2025-12-20 10:00'
      }),
      makeRecord({
        id: 4,
        activityTimeText: undefined,
        createdAtText: ''
      }),
      makeRecord({
        id: 5,
        activityTimeText: undefined,
        createdAtText: 'not-a-date'
      }),
      makeRecord({
        id: 6,
        activityTimeText: '2025-12-20 10:00:30',
        createdAtText: '2025-12-02 10:00'
      }),
      makeRecord({
        id: 7,
        activityTimeText: 'not-a-date',
        createdAtText: '2025-12-22 08:00'
      }),
      makeRecord({
        id: 8,
        activityTimeText: '2025-12-20 10:00',
        createdAtText: '2025-12-26 10:00'
      })
    ];
    const originalIds = records.map((item) => item.id);

    const newest = progress.sortErkePeriods(records, true);
    assert.deepEqual(newest.map((item) => item.id), [7, 2, 1, 3, 6, 8, 4, 5]);
    assert.notEqual(newest, records);
    assert.deepEqual(records.map((item) => item.id), originalIds);
    assert.equal(newest.length, records.length);

    const defaultNewest = progress.sortErkePeriods(records, undefined);
    assert.deepEqual(defaultNewest.map((item) => item.id),
      newest.map((item) => item.id));

    const oldest = progress.sortErkePeriods(records, false);
    assert.deepEqual(oldest.map((item) => item.id), [1, 3, 6, 8, 2, 7, 4, 5]);

    const identical = [
      makeRecord({ id: 11, createdAtText: '2025-12-20 10:00' }),
      makeRecord({ id: 12, createdAtText: '2025-12-20 10:00' }),
      makeRecord({ id: 13, createdAtText: '2025-12-20 10:00' })
    ];
    assert.deepEqual(
      progress.sortErkePeriods(identical, true).map((item) => item.id),
      [11, 12, 13]);
    assert.deepEqual(
      progress.sortErkePeriods(identical, false).map((item) => item.id),
      [11, 12, 13]);
    assert.equal(new Set(newest).size, records.length);
  }],

  ['二课活动时间补全：按 activityId 仅填补缺失且不修改原记录', async () => {
    const loader = createLoader();
    const progress = loader.load('services/erke/ErkeProgress');
    const term = currentTermInfo(loader);

    const records = [
      makeRecord({
        id: 1,
        activityId: 9001,
        activityTimeText: undefined,
        createdAtText: '2025-12-25 10:00',
        schoolYearOrdinal: 2,
        termNumber: term.term,
        isActive: true
      }),
      makeRecord({
        id: 2,
        activityId: 9002,
        activityTimeText: '2025-12-24 08:00',
        createdAtText: '2025-12-01 10:00'
      }),
      makeRecord({
        id: 3,
        activityId: 9003,
        activityTimeText: undefined,
        createdAtText: '2025-12-23 10:00'
      }),
      makeRecord({
        id: 4,
        activityId: 9004,
        activityTimeText: undefined,
        createdAtText: '2025-12-22 10:00'
      }),
      makeRecord({
        id: 5,
        activityId: 9001,
        activityTimeText: '',
        createdAtText: '2025-12-21 10:00'
      }),
      makeRecord({
        id: 6,
        activityId: 9005,
        activityTimeText: undefined,
        createdAtText: '2025-12-20 10:00'
      })
    ];
    const activities = [
      makeActivity({ id: 9001, startTimeMs: cst(2025, 12, 20, 14, 0, 45) }),
      makeActivity({ id: 9002, startTimeMs: cst(2025, 12, 18, 9, 0) }),
      makeActivity({ id: 9004, startTimeMs: 0, startTimeText: '', startTimeIso: '' }),
      makeActivity({
        id: 9005,
        startTimeMs: 0,
        startTimeText: '2025-12-19 07:30:45',
        startTimeIso: ''
      })
    ];

    const result = progress.withErkeActivityTimes(records, activities);
    assert.notEqual(result, records);
    assert.equal(result.length, records.length);
    for (let i = 0; i < result.length; i++) {
      assert.notEqual(result[i], records[i]);
      assert.equal(result[i].id, records[i].id);
      assert.equal(result[i].periods, records[i].periods);
      assert.equal(result[i].activityName, records[i].activityName);
      assert.equal(result[i].createdAtText, records[i].createdAtText);
      assert.equal(result[i].schoolYearOrdinal, records[i].schoolYearOrdinal);
      assert.equal(result[i].termNumber, records[i].termNumber);
      assert.equal(result[i].isActive, records[i].isActive);
    }
    assert.equal(result[0].activityTimeText, '2025-12-20 14:00');
    assert.equal(result[1].activityTimeText, '2025-12-24 08:00');
    assert.equal(result[2].activityTimeText, undefined);
    assert.equal(result[3].activityTimeText, undefined);
    assert.equal(result[4].activityTimeText, '2025-12-20 14:00');
    assert.equal(result[5].activityTimeText, '2025-12-19 07:30');

    assert.equal(records[0].activityTimeText, undefined);
    assert.equal(records[1].activityTimeText, '2025-12-24 08:00');
    assert.equal(records[4].activityTimeText, '');
    assert.equal(records[5].activityTimeText, undefined);

    const sorted = progress.sortErkePeriods(result, true);
    assert.deepEqual(sorted.map((item) => item.id), [2, 3, 4, 1, 5, 6]);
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
