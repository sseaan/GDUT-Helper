'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  MAIN_ETS,
  createLoader,
  compileSnippet,
  fixture,
  createUtilKit,
  createCryptoKit,
  createPreferences,
  createVirtualFs,
  createDatabaseMock
} = require('./harness.cjs');

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function stubLoader(loader) {
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', createUtilKit());
}

/* ------------------------------------------------------------------ 1. 全量同步保护 */

function createSyncEnv(config) {
  const loader = createLoader();
  const prefs = createPreferences();
  const util = createUtilKit();
  const events = [];
  const courses = [];
  let sequence = 0;
  const semester = {
    id: 'sem-1', name: '2026秋', startDate: '2026-08-31', totalWeeks: 20,
    termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
  };

  class RdbPredicates {
    constructor(table) {
      this.conditions = [];
    }
    equalTo(field, value) {
      this.conditions.push((row) => row[field] === value);
      return this;
    }
    notIn(field, values) {
      this.conditions.push((row) => !(values || []).includes(row[field]));
      return this;
    }
    beginsWith(field, value) {
      this.conditions.push((row) => String(row[field] ?? '').startsWith(value));
      return this;
    }
    matches(row) {
      return this.conditions.every((test) => test(row));
    }
  }

  const eventStore = {
    async delete(predicates) {
      const kept = [];
      let removed = 0;
      for (const row of events) {
        if (predicates.matches(row)) {
          removed++;
        } else {
          kept.push(row);
        }
      }
      events.length = 0;
      events.push(...kept);
      return removed;
    }
  };

  stubLoader(loader);
  loader.provide('@kit.ArkData', {
    preferences: prefs.preferences,
    relationalStore: { RdbPredicates }
  });
  loader.mock('data/Database', createDatabaseMock(eventStore));

  const { JxfwParser } = loader.load('services/jxfw/JxfwParser');
  const { TimetableRepository } = loader.load('data/TimetableRepository');
  const weekCalls = [];
  const state = {
    lessonHtml: (config && config.lessonHtml) || fixture('jxfw-all-kb.sample.html'),
    weekJson: fixture('jxfw-week.sample.json'),
    weekJsonForWeek: (config && config.weekJsonForWeek) || null,
    examRaw: (config && config.examRaw) || fixture('jxfw-exams.sample.json')
  };

  class FakeJxfwClient {
    async fetchAllLessons() {
      return JxfwParser.parseLessons(state.lessonHtml);
    }
    async fetchWeekData(term, week) {
      weekCalls.push(week);
      if (state.weekJsonForWeek !== null) {
        return JxfwParser.parseWeek(state.weekJsonForWeek(week));
      }
      return JxfwParser.parseWeek(state.weekJson);
    }
    async fetchExamList() {
      return JxfwParser.parseExams(state.examRaw);
    }
  }
  loader.mock('services/jxfw/JxfwClient', { JxfwClient: FakeJxfwClient });

  function toRow(event) {
    return {
      id: event.id || `event-${++sequence}`,
      semester_id: event.semesterId,
      title: event.title,
      start_time: event.startTime,
      end_time: event.endTime,
      all_day: event.allDay ? 1 : 0,
      location: event.location,
      note: event.note,
      category: event.category,
      source: event.source,
      external_id: event.externalId,
      created_at: event.createdAt || 1,
      updated_at: event.updatedAt || 1
    };
  }
  function toEvent(row) {
    return {
      id: row.id, semesterId: row.semester_id, title: row.title,
      startTime: row.start_time, endTime: row.end_time, allDay: row.all_day === 1,
      location: row.location, note: row.note, category: row.category, source: row.source,
      externalId: row.external_id, createdAt: row.created_at, updatedAt: row.updated_at
    };
  }

  TimetableRepository.getCurrentSemester = async () => semester;
  TimetableRepository.getSemester = async (context, id) => id === semester.id ? semester : null;
  TimetableRepository.listCourses = async () => courses.filter((c) => c.semesterId === semester.id);
  TimetableRepository.listTombstones = async () => [];
  TimetableRepository.listEvents = async () => events.map(toEvent);
  TimetableRepository.saveCourse = async (context, course) => {
    const index = courses.findIndex((item) => item.id === course.id);
    if (index >= 0) {
      courses[index] = { ...course };
    } else {
      courses.push({ ...course });
    }
    return course.id;
  };
  TimetableRepository.deleteSyncedCourse = async (context, id) => {
    const index = courses.findIndex((item) => item.id === id);
    if (index >= 0) {
      courses.splice(index, 1);
    }
  };
  TimetableRepository.upsertEvent = async (context, event) => {
    const row = toRow(event);
    const index = events.findIndex((item) =>
      item.semester_id === row.semester_id && item.external_id === row.external_id);
    if (index >= 0) {
      row.id = events[index].id;
      events[index] = row;
    } else {
      events.push(row);
    }
  };
  TimetableRepository.updateSemesterStartDate = async () => {};
  TimetableRepository.updateSemesterTotalWeeks = async () => {};

  const { TimetableSyncService } = loader.load('services/sync/TimetableSyncService');
  const { IcsImportService } = loader.load('services/importexport/IcsImportService');
  const CourseContent = loader.load('domain/timetable/CourseContent');
  const engine = loader.load('domain/timetable/TimetableEngine');

  return {
    semester, events, courses, state, weekCalls, loader, CourseContent, engine,
    TimetableSyncService,
    async importIcs(text) {
      const preview = await IcsImportService.preview({}, text);
      return IcsImportService.apply({}, preview);
    },
    seedEvent(overrides) {
      events.push({
        id: `seed-${++sequence}`, semester_id: semester.id, title: '',
        start_time: 0, end_time: 0, all_day: 0, location: '', note: '',
        category: 'EXAM', source: 'IMPORT', external_id: '', created_at: 1, updated_at: 1,
        ...overrides
      });
    }
  };
}

function weekPayloadFor(week, contents, zcOverride) {
  const base = JSON.parse(fixture('jxfw-week.sample.json'));
  base.data[0] = base.data[0].map((lesson) => ({
    ...lesson,
    zc: zcOverride !== undefined ? zcOverride : `${week}`,
    sknrjj: (contents && contents[lesson.kcmc]) || ''
  }));
  return JSON.stringify(base);
}

function startDateForCurrentWeek(engine, week) {
  const now = new Date();
  const today = new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
  const monday = engine.mondayOf(today);
  return engine.isoDate(new Date(monday.getTime() - (week - 1) * 7 * 86400000));
}

function loadCourseEditProbe() {
  const loader = createLoader();
  stubLoader(loader);
  const prefs = createPreferences();
  loader.provide('@kit.ArkData', { preferences: prefs.preferences, relationalStore: {} });
  loader.mock('data/Database', createDatabaseMock({}));
  const contentModule = loader.load('domain/timetable/CourseContent');
  const engine = loader.load('domain/timetable/TimetableEngine');
  const source = fs.readFileSync(path.join(MAIN_ETS, 'pages/course/CourseEditPage.ets'), 'utf8');
  const start = source.indexOf('  private resolveEditWeek(');
  const end = source.indexOf('  private deleteCourse(', start);
  assert.ok(start >= 0 && end > start, '未找到 CourseEditPage 编辑方法');
  const methods = source.slice(start, end);
  const saved = [];
  let bumpCount = 0;
  let course = null;
  const repository = {
    async getSemester() {
      return {
        id: 'sem-1', name: '2026秋', startDate: '2026-08-31', totalWeeks: 20,
        termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
      };
    },
    async getCourse(context, id) {
      return id === (course && course.id) ? course : null;
    },
    async saveCourse(context, value) {
      saved.push({ ...value, weeks: value.weeks.slice() });
      return value.id || 'new-id';
    }
  };
  const Probe = compileSnippet(`class Probe {\n${methods}\n}`, {
    TimetableRepository: repository,
    TimetableState: {
      bump() {
        bumpCount++;
      }
    },
    weekOf: engine.weekOf,
    courseContentForWeek: contentModule.courseContentForWeek,
    setCourseContentForWeek: contentModule.setCourseContentForWeek
  }, 'Probe');
  return {
    Probe,
    contentModule,
    saved,
    bumps() {
      return bumpCount;
    },
    setCourse(value) {
      course = value;
    },
    make(param) {
      const probe = new Probe();
      Object.assign(probe, {
        param,
        semester: null,
        name: '', teacher: '', room: '', weekday: 1, startPeriod: 1, endPeriod: 2,
        selectedWeeks: [], colorKey: 0, createdAt: 0, note: '', content: '', source: 'MANUAL',
        loading: true, saving: false, originalContent: '', editWeek: 1,
        onDone() {},
        context() {
          return {};
        }
      });
      return probe;
    }
  };
}

function makeCourseFixture(overrides) {
  return {
    id: 'course-1', semesterId: 'sem-1', name: '高等数学A', teacher: '张老师', room: '教1-201',
    weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [16, 17], colorKey: 0,
    content: '', note: '', source: 'IMPORT', createdAt: 1, updatedAt: 1,
    ...(overrides || {})
  };
}

const ICS_EXAM = [
  'BEGIN:VCALENDAR',
  'BEGIN:VEVENT',
  'UID:one',
  'SUMMARY:模拟考试',
  'DTSTART:20260907T083000',
  'DURATION:PT2H',
  'END:VEVENT',
  'END:VCALENDAR'
].join('\r\n');

const syncTests = [
  ['同步保护：正常同步保留新/旧 ICS 与其它学期考试', async () => {
    const env = createSyncEnv();
    await env.importIcs(ICS_EXAM);
    env.seedEvent({ external_id: 'ics:legacy', source: 'IMPORT', title: '旧版导入考试' });
    env.seedEvent({ external_id: 'jxfw-exam:202601:OLD', source: 'IMPORT', title: '过期教务考试' });
    env.seedEvent({ external_id: 'jxfw-exam:202502:OTHER', source: 'IMPORT', title: '其它学期考试' });

    const plan = await env.TimetableSyncService.previewFullSync({}, env.semester);
    assert.equal(plan.hasRemoteCourses, true);
    assert.equal(plan.examsLoaded, true);
    assert.equal(plan.exams.length, 2);
    await env.TimetableSyncService.applyFullSync({}, env.semester, plan);

    assert.equal(env.courses.length, 4);
    const ids = env.events.map((row) => row.external_id);
    assert.ok(ids.includes('ics:one'));
    assert.ok(ids.includes('ics:legacy'));
    assert.ok(ids.includes('jxfw-exam:202502:OTHER'));
    assert.ok(!ids.includes('jxfw-exam:202601:OLD'));
    assert.equal(ids.filter((id) => id.startsWith('jxfw-exam:202601:')).length, 2);
    assert.equal(env.events.find((row) => row.external_id === 'ics:one').source, 'ICS');
  }],

  ['同步保护：合法空考试列表清理旧教务考试但保留 ICS', async () => {
    const env = createSyncEnv({ examRaw: JSON.stringify({ total: 0, rows: [] }) });
    env.seedEvent({ external_id: 'ics:legacy', source: 'IMPORT', title: '旧版导入考试' });
    env.seedEvent({ external_id: 'jxfw-exam:202601:OLD', source: 'IMPORT', title: '过期教务考试' });
    env.seedEvent({ external_id: 'jxfw-exam:202502:OTHER', source: 'IMPORT', title: '其它学期考试' });

    const plan = await env.TimetableSyncService.previewFullSync({}, env.semester);
    assert.equal(plan.examsLoaded, true);
    assert.equal(plan.exams.length, 0);
    await env.TimetableSyncService.applyFullSync({}, env.semester, plan);

    const ids = env.events.map((row) => row.external_id);
    assert.ok(ids.includes('ics:legacy'));
    assert.ok(ids.includes('jxfw-exam:202502:OTHER'));
    assert.ok(!ids.includes('jxfw-exam:202601:OLD'));
  }],

  ['同步保护：无效或不完整考试响应保留旧考试', async () => {
    const firstRow = JSON.parse(fixture('jxfw-exams.sample.json')).rows[0];
    const cases = [
      ['error-envelope', JSON.stringify({ error: 'temporarily unavailable' })],
      ['broken-json', '{"total":2,"rows":['],
      ['partial-page', JSON.stringify({ total: 3, rows: [firstRow] })],
      ['missing-fields', JSON.stringify({ rows: [firstRow] })]
    ];
    for (const [label, examRaw] of cases) {
      const env = createSyncEnv({ examRaw });
      env.seedEvent({ external_id: 'ics:legacy', source: 'IMPORT', title: '旧版导入考试' });
      env.seedEvent({ external_id: 'jxfw-exam:202601:OLD', source: 'IMPORT', title: '旧教务考试' });

      const plan = await env.TimetableSyncService.previewFullSync({}, env.semester);
      assert.equal(plan.examsLoaded, false, label);
      assert.ok(plan.warnings.length > 0, label);
      await env.TimetableSyncService.applyFullSync({}, env.semester, plan);

      const ids = env.events.map((row) => row.external_id);
      assert.ok(ids.includes('jxfw-exam:202601:OLD'), label);
      assert.ok(ids.includes('ics:legacy'), label);
    }
  }],

  ['同步保护：缺 zcs 的异常课表拒绝应用且不清空课程', async () => {
    const env = createSyncEnv();
    const goodPlan = await env.TimetableSyncService.previewFullSync({}, env.semester);
    await env.TimetableSyncService.applyFullSync({}, env.semester, goodPlan);
    assert.equal(env.courses.length, 4);

    const broken = fixture('jxfw-all-kb.sample.html')
      .replace(/"zcs":\s*"[^"]*"/g, '"zcs": ""');
    assert.notEqual(broken, fixture('jxfw-all-kb.sample.html'));
    env.state.lessonHtml = broken;

    let rejected = false;
    let plan = null;
    try {
      plan = await env.TimetableSyncService.previewFullSync({}, env.semester);
    } catch (error) {
      rejected = true;
    }
    if (plan !== null) {
      assert.equal(plan.hasRemoteCourses, false);
      await env.TimetableSyncService.applyFullSync({}, env.semester, plan);
    }
    assert.ok(rejected || (plan !== null && plan.hasRemoteCourses === false));
    assert.equal(env.courses.length, 4);
  }],

  ['课程内容：按课程与实际周次隔离，空周不串用，手动与旧版兼容', async () => {
    const env = createSyncEnv();
    const content = env.CourseContent;
    const engine = env.engine;
    let tagged = content.setCourseContentForWeek('', 'IMPORT', 16, '第16周内容');
    tagged = content.setCourseContentForWeek(tagged, 'IMPORT', 17, '第17周内容');
    const imported = makeCourseFixture({ id: 'imp-tagged', content: tagged });
    const legacy = makeCourseFixture({
      id: 'imp-legacy', name: '旧版课程', content: '旧版无周次内容'
    });
    const manual = makeCourseFixture({
      id: 'manual', name: '手动课程', content: '手动内容', source: 'MANUAL'
    });

    assert.equal(content.resolveCourseContent(tagged, 'IMPORT', 16), '第16周内容');
    assert.equal(content.resolveCourseContent(tagged, 'IMPORT', 17), '第17周内容');
    assert.equal(content.resolveCourseContent(tagged, 'IMPORT', 18), '');
    assert.equal(content.resolveCourseContent('旧版无周次内容', 'IMPORT', 16), '');
    assert.equal(content.resolveCourseContent('手动内容', 'MANUAL', 16), '手动内容');

    const expanded16 = engine.expandWeek([imported, legacy, manual], [], 16);
    const expanded17 = engine.expandWeek([imported, legacy, manual], [], 17);
    const byName = (list, name) => list.find((item) => item.name === name);
    assert.equal(byName(expanded16, '高等数学A').content, '第16周内容');
    assert.equal(byName(expanded17, '高等数学A').content, '第17周内容');
    assert.equal(byName(expanded16, '旧版课程').content, '');
    assert.equal(byName(expanded17, '旧版课程').content, '');
    assert.equal(byName(expanded16, '手动课程').content, '手动内容');
    assert.equal(byName(expanded17, '手动课程').content, '手动内容');

    const merged = content.mergeWeekContentUpdates('旧版无周次内容', new Map([[16, '新16周']]));
    assert.equal(content.resolveCourseContent(merged, 'IMPORT', 16), '新16周');
    assert.equal(content.resolveCourseContent(merged, 'IMPORT', 17), '');
    assert.ok(merged.includes('旧版无周次内容'));
    assert.equal(content.setCourseContentForWeek('旧版无周次内容', 'IMPORT', 16, ''),
      '旧版无周次内容');

    const cleared = content.setCourseContentForWeek(tagged, 'IMPORT', 16, '');
    assert.equal(content.resolveCourseContent(cleared, 'IMPORT', 16), '');
    assert.equal(content.resolveCourseContent(cleared, 'IMPORT', 17), '第17周内容');
  }],

  ['同步：全量同步逐周保存授课内容，保留已获取其它周且不重复请求', async () => {
    const lessonHtml = fixture('jxfw-all-kb.sample.html')
      .replace(/"zcs": "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16"/g,
        '"zcs": "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17"');
    const buildWeek = (week) => {
      const contents = {
        1: { '高等数学A': '第1周内容' },
        15: { '高等数学A': '第15周内容' },
        16: { '高等数学A': '第16周内容' },
        17: { '高等数学A': '第17周内容' }
      };
      return weekPayloadFor(week, contents[week] || {});
    };
    const env = createSyncEnv({ lessonHtml, weekJsonForWeek: buildWeek });
    // 当前周设为第 3 周，验证全量同步仍覆盖第 16/17 周等实际排课周。
    env.semester.startDate = startDateForCurrentWeek(env.engine, 3);
    const content = env.CourseContent;

    const plan = await env.TimetableSyncService.previewFullSync({}, env.semester);
    assert.equal(new Set(env.weekCalls).size, env.weekCalls.length);
    assert.ok(env.weekCalls.includes(16));
    assert.ok(env.weekCalls.includes(17));
    for (const week of [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17]) {
      assert.ok(env.weekCalls.includes(week), `缺少第 ${week} 周抓取`);
    }
    const remoteMath = plan.add.find((item) => item.name === '高等数学A');
    assert.ok(remoteMath);
    assert.equal(content.resolveCourseContent(remoteMath.content, remoteMath.source, 1), '第1周内容');
    assert.equal(content.resolveCourseContent(remoteMath.content, remoteMath.source, 15), '第15周内容');
    assert.equal(content.resolveCourseContent(remoteMath.content, remoteMath.source, 16), '第16周内容');
    assert.equal(content.resolveCourseContent(remoteMath.content, remoteMath.source, 17), '第17周内容');
    assert.equal(content.resolveCourseContent(remoteMath.content, remoteMath.source, 5), '');
    await env.TimetableSyncService.applyFullSync({}, env.semester, plan);

    let saved = env.courses.find((item) => item.name === '高等数学A');
    saved.content = content.setCourseContentForWeek(saved.content, 'IMPORT', 10, '第10周已获取内容');
    env.weekCalls.length = 0;
    const repeat = await env.TimetableSyncService.previewFullSync({}, env.semester);
    assert.equal(repeat.update.length, 0);
    assert.equal(new Set(env.weekCalls).size, env.weekCalls.length);
    assert.equal(env.weekCalls.length, 17);

    env.state.weekJsonForWeek = (week) => weekPayloadFor(week,
      week === 17 ? { '高等数学A': '第17周更新内容' } : ({
        1: { '高等数学A': '第1周内容' },
        15: { '高等数学A': '第15周内容' },
        16: { '高等数学A': '第16周内容' }
      }[week] || {}));
    const changed = await env.TimetableSyncService.previewFullSync({}, env.semester);
    assert.equal(changed.update.length, 1);
    await env.TimetableSyncService.applyFullSync({}, env.semester, changed);
    saved = env.courses.find((item) => item.name === '高等数学A');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 10), '第10周已获取内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 16), '第16周内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 17), '第17周更新内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 5), '');
  }],

  ['同步：全量同步单周失败隔离且保留已缓存周内容', async () => {
    const lessonHtml = fixture('jxfw-all-kb.sample.html')
      .replace(/"zcs": "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16"/g,
        '"zcs": "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17"');
    let failWeek16 = false;
    let week17Content = '第17周内容';
    const buildWeek = (week) => {
      if (week === 16 && failWeek16) {
        throw new Error('模拟第16周网络失败');
      }
      if (week === 16) {
        return weekPayloadFor(16, { '高等数学A': '第16周缓存内容' });
      }
      if (week === 17) {
        return weekPayloadFor(17, { '高等数学A': week17Content });
      }
      return weekPayloadFor(week, {});
    };
    const env = createSyncEnv({ lessonHtml, weekJsonForWeek: buildWeek });
    env.semester.startDate = startDateForCurrentWeek(env.engine, 3);
    const first = await env.TimetableSyncService.previewFullSync({}, env.semester);
    await env.TimetableSyncService.applyFullSync({}, env.semester, first);
    let saved = env.courses.find((item) => item.name === '高等数学A');
    assert.equal(env.CourseContent.resolveCourseContent(saved.content, 'IMPORT', 16), '第16周缓存内容');
    assert.equal(env.CourseContent.resolveCourseContent(saved.content, 'IMPORT', 17), '第17周内容');

    failWeek16 = true;
    week17Content = '第17周更新内容';
    env.weekCalls.length = 0;
    const second = await env.TimetableSyncService.previewFullSync({}, env.semester);
    assert.equal(new Set(env.weekCalls).size, env.weekCalls.length);
    assert.ok(env.weekCalls.includes(16));
    await env.TimetableSyncService.applyFullSync({}, env.semester, second);
    saved = env.courses.find((item) => item.name === '高等数学A');
    assert.equal(env.CourseContent.resolveCourseContent(saved.content, 'IMPORT', 16), '第16周缓存内容');
    assert.equal(env.CourseContent.resolveCourseContent(saved.content, 'IMPORT', 17), '第17周更新内容');
  }],

  ['同步：按周接口 zc 明确不一致时不串用授课内容', async () => {
    const lessonHtml = fixture('jxfw-all-kb.sample.html')
      .replace(/"zcs": "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16"/g,
        '"zcs": "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17"');
    const buildWeek = (week) => {
      if (week === 16) {
        // zc 为数字时也要按请求周次正确匹配。
        return weekPayloadFor(16, { '高等数学A': '第16周正确内容' }, 16);
      }
      if (week === 17) {
        // zc 明确为数字 16，与请求第 17 周不一致，不能串用。
        return weekPayloadFor(17, { '高等数学A': '不应串用的内容' }, 16);
      }
      return weekPayloadFor(week, {});
    };
    const env = createSyncEnv({ lessonHtml, weekJsonForWeek: buildWeek });
    env.semester.startDate = startDateForCurrentWeek(env.engine, 3);
    const plan = await env.TimetableSyncService.previewFullSync({}, env.semester);
    assert.ok(env.weekCalls.includes(17));
    assert.equal(new Set(env.weekCalls).size, env.weekCalls.length);
    const remoteMath = plan.add.find((item) => item.name === '高等数学A');
    assert.ok(remoteMath);
    assert.ok(remoteMath.weeks.includes(17));
    assert.equal(env.CourseContent.resolveCourseContent(remoteMath.content,
      remoteMath.source, 16), '第16周正确内容');
    assert.equal(env.CourseContent.resolveCourseContent(remoteMath.content,
      remoteMath.source, 17), '');
    assert.equal(remoteMath.content.includes('不应串用的内容'), false);
  }],

  ['课程编辑与补课：不显示序列化周映射，保存只改所选周或保留其它周', async () => {
    const env = loadCourseEditProbe();
    const content = env.contentModule;
    let tagged = content.setCourseContentForWeek('', 'IMPORT', 16, '第16周内容');
    tagged = content.setCourseContentForWeek(tagged, 'IMPORT', 17, '第17周内容');
    const course = makeCourseFixture({ id: 'source', content: tagged });
    env.setCourse(course);

    const edit = env.make({ semesterId: 'sem-1', courseId: 'source', week: 17 });
    await edit.load();
    assert.equal(edit.content, '第17周内容');
    assert.equal(edit.content.includes('GDUT_WEEK_CONTENT'), false);
    edit.content = '第17周手工修改';
    await edit.save();
    const edited = env.saved[env.saved.length - 1];
    assert.equal(content.resolveCourseContent(edited.content, 'IMPORT', 16), '第16周内容');
    assert.equal(content.resolveCourseContent(edited.content, 'IMPORT', 17), '第17周手工修改');
    assert.equal(content.resolveCourseContent(edited.content, 'IMPORT', 18), '');

    const makeup = env.make({
      semesterId: 'sem-1', courseId: '', sourceCourseId: 'source', makeupWeek: 16
    });
    await makeup.load();
    assert.equal(makeup.content, '第16周内容');
    assert.equal(makeup.content.includes('GDUT_WEEK_CONTENT'), false);
    await makeup.save();
    const madeUp = env.saved[env.saved.length - 1];
    assert.equal(madeUp.source, 'MANUAL');
    assert.equal(madeUp.content, '第16周内容');
    assert.equal(madeUp.content.includes('GDUT_WEEK_CONTENT'), false);

    env.setCourse(makeCourseFixture({ id: 'legacy', content: '旧版无周次内容' }));
    const legacyEdit = env.make({ semesterId: 'sem-1', courseId: 'legacy', week: 17 });
    await legacyEdit.load();
    assert.equal(legacyEdit.content, '');
    await legacyEdit.save();
    assert.equal(env.saved[env.saved.length - 1].content, '旧版无周次内容');
  }]
];

/* ------------------------------------------------------------------ 2. 备份兼容与校验 */

function createBackupEnv() {
  const loader = createLoader();
  const prefs = createPreferences();
  const vfs = createVirtualFs();
  stubLoader(loader);
  loader.provide('@kit.CoreFileKit', { fileIo: vfs.fs, picker: vfs.picker });
  loader.provide('@kit.ArkData', { preferences: prefs.preferences, relationalStore: {} });
  loader.provide('@kit.CryptoArchitectureKit', createCryptoKit());
  loader.mock('data/Database', createDatabaseMock({}));
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      listSemesters: async () => [], listPeriods: async () => [], listAllCourses: async () => [],
      listAllExceptions: async () => [], listAllEvents: async () => [], listTombstones: async () => []
    }
  });
  loader.mock('state/AppearanceSettings', {
    AppearanceSettings: { apply() {} },
    IMMERSIVE_KEY: 'immersiveEnabled',
    HANDEDNESS_KEY: 'handednessEnabled',
    MATERIAL_LEVEL_KEY: 'materialLevel',
    ThemeMode: { SYSTEM: 'system', LIGHT: 'light', DARK: 'dark' }
  });
  loader.mock('state/DisplaySettings', {
    DisplaySettings: {},
    SHOW_COURSE_CONTENT_KEY: 'showCourseContent',
    CAMPUS_NEWS_ENABLED_KEY: 'campusNewsEnabled',
    CAMPUS_DATA_ENABLED_KEY: 'campusDataEnabled',
    LOCAL_NOTIFICATIONS_ENABLED_KEY: 'localNotificationsEnabled',
    SELECTION_ENABLED_KEY: 'selectionEnabled',
    ELECTRICITY_ENABLED_KEY: 'electricityEnabled'
  });
  loader.mock('common/ThemeColor', {
    THEME_COLOR_KEY: 'themeColorId',
    ThemeColor: { normalize: (value) => value || 'harmony' }
  });
  for (const [file, name] of [
    ['services/calendar/SystemCalendarSyncService', 'SystemCalendarSyncService'],
    ['services/reminder/ReminderService', 'ReminderService'],
    ['services/grades/GradeService', 'GradeService'],
    ['services/tzcs/TzcsCache', 'TzcsCacheService'],
    ['services/widget/WidgetSnapshotService', 'WidgetSnapshotService'],
    ['services/jwcwx/JwcwxCache', 'JwcwxCache']
  ]) {
    loader.mock(file, { [name]: {} });
  }
  loader.mock('services/selection/SelectionRepository', {
    SelectionRepository: { findTask: async () => null, listQueue: async () => [] }
  });
  const { BackupService } = loader.load('services/backup/BackupService');
  return { BackupService, vfs };
}

const backupTests = [
  ['备份：当前 schema5 导出可回读，篡改与缺校验和拒绝', async () => {
    const { BackupService, vfs } = createBackupEnv();
    const uri = await BackupService.exportToFile({});
    const text = vfs.files.get(uri);
    const bundle = JSON.parse(text);
    assert.equal(bundle.format, 'gdut-helper-backup');
    assert.equal(bundle.version, 2);
    assert.equal(bundle.schemaVersion, 5);
    assert.ok(typeof bundle.checksum === 'string' && bundle.checksum.length > 0);

    const parsed = await BackupService.parseBundle(text);
    assert.equal(parsed.version, 2);
    assert.equal(parsed.schemaVersion, 5);
    assert.equal(parsed.selectionTask, null);
    assert.deepEqual(parsed.selectionQueue, []);

    const tampered = { ...bundle, exportedAt: bundle.exportedAt + 1 };
    await assert.rejects(() => BackupService.parseBundle(JSON.stringify(tampered)), /校验失败/);
    const missing = { ...bundle };
    delete missing.checksum;
    await assert.rejects(() => BackupService.parseBundle(JSON.stringify(missing)), /缺少校验和/);
  }],

  ['备份：历史 v2/schema4 与 v1 兼容，篡改和缺校验和拒绝', async () => {
    const { BackupService } = createBackupEnv();
    const schema4Text = fixture('backup-v2-schema4.json');
    const schema4 = await BackupService.parseBundle(schema4Text);
    assert.equal(schema4.version, 2);
    assert.equal(schema4.schemaVersion, 4);
    assert.equal(schema4.selectionTask, null);
    assert.deepEqual(schema4.selectionQueue, []);

    const schema4Raw = JSON.parse(schema4Text);
    await assert.rejects(
      () => BackupService.parseBundle(JSON.stringify({ ...schema4Raw, grades: 'tampered' })),
      /校验失败/);
    const schema4NoChecksum = { ...schema4Raw };
    delete schema4NoChecksum.checksum;
    await assert.rejects(
      () => BackupService.parseBundle(JSON.stringify(schema4NoChecksum)),
      /缺少校验和/);

    const v1Text = fixture('backup-v1.json');
    const v1 = await BackupService.parseBundle(v1Text);
    assert.equal(v1.version, 2);
    assert.equal(v1.selectionTask, null);
    const v1Raw = JSON.parse(v1Text);
    await assert.rejects(
      () => BackupService.parseBundle(JSON.stringify({ ...v1Raw, exportedAt: v1Raw.exportedAt + 1 })),
      /校验失败/);

    const v1NoChecksum = { ...v1Raw };
    delete v1NoChecksum.checksum;
    const legacy = await BackupService.parseBundle(JSON.stringify(v1NoChecksum));
    assert.equal(legacy.version, 2);
    assert.deepEqual(legacy.selectionQueue, []);
  }]
];

/* ------------------------------------------------------------------ 3. CalDAV 失败与重试 */

function createCalDavEnv(events, initialIndex) {
  const loader = createLoader();
  const prefs = createPreferences();
  stubLoader(loader);
  loader.provide('@kit.ArkData', { preferences: prefs.preferences });
  const { CalDavError } = loader.load('services/caldav/CalDavModels');
  const calls = [];
  const indexArgs = [];
  let index = initialIndex.map((entry) => ({ ...entry }));
  let saved = null;
  const failPut = new Set();
  const failDelete = new Set();

  const client = {
    normalize(value) {
      const trimmed = value.trim();
      return trimmed.length === 0 ? '' : (trimmed.endsWith('/') ? trimmed : `${trimmed}/`);
    },
    resourceName(uid) {
      return `${uid}.ics`;
    },
    async putResource(config, password, name) {
      calls.push(['PUT', name]);
      if (failPut.has(name)) {
        throw new CalDavError('simulated put failure');
      }
    },
    async deleteResource(config, password, name) {
      calls.push(['DELETE', name]);
      if (failDelete.has(name)) {
        throw new CalDavError('simulated delete failure');
      }
    }
  };
  const calendarIndex = {
    targetKey(url, username) {
      return `${client.normalize(url)}\n${username.trim()}`;
    },
    fileName(url, username) {
      return `caldav_${username.trim() || 'anon'}.json`;
    },
    async load(context, url, username) {
      indexArgs.push(['load', url, username]);
      return index.map((entry) => ({ ...entry }));
    },
    async save(context, url, username, entries) {
      indexArgs.push(['save', url, username]);
      saved = entries.map((entry) => ({ ...entry }));
      index = entries.map((entry) => ({ ...entry }));
    },
    async clear(context, url, username) {
      indexArgs.push(['clear', url, username]);
      saved = [];
      index = [];
    }
  };
  const settings = {
    async load() {
      return {
        url: 'https://cal.example/u/', username: 'alice', enabled: true,
        lastEtag: '', lastPushedAt: 0, lastEventCount: 0
      };
    },
    async password() {
      return '';
    },
    async savePushStatus(context, url, username, pushedAt, count) {
      calls.push(['SAVE_STATUS', url, username, count]);
      return true;
    }
  };
  const semester = {
    id: 'sem-1', name: '2026秋', startDate: '2026-08-31', totalWeeks: 20,
    termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
  };

  loader.mock('data/TimetableRepository', { TimetableRepository: { getCurrentSemester: async () => semester } });
  loader.mock('services/importexport/IcsExportService', { IcsExportService: { buildEvents: async () => events } });
  loader.mock('services/caldav/CalDavClient', { CalDavClient: client });
  loader.mock('services/caldav/CalDavIndex', { CalDavIndex: calendarIndex });
  loader.mock('services/caldav/CalDavSettings', { CalDavSettings: settings });
  const { CalDavSyncService } = loader.load('services/caldav/CalDavSyncService');
  return {
    service: CalDavSyncService,
    calls,
    indexArgs,
    failPut,
    failDelete,
    network() {
      return calls.filter((call) => call[0] === 'PUT' || call[0] === 'DELETE');
    },
    savedIndex() {
      return saved || [];
    }
  };
}

function makeIcsItem(uid, hash) {
  return { uid, summary: uid, body: 'BEGIN:VEVENT', hash };
}

const caldavTests = [
  ['CalDAV：PUT 全失败暂停删除，重试成功后清理并保持零请求', async () => {
    const env = createCalDavEnv(
      [makeIcsItem('new', 'b')],
      [{ uid: 'old', name: 'old.ics', hash: 'a' }]
    );
    env.failPut.add('new.ics');
    await assert.rejects(() => env.service.push({}), /simulated/);
    assert.deepEqual(env.network(), [['PUT', 'new.ics']]);
    assert.deepEqual(env.savedIndex().map((entry) => entry.uid), ['old']);

    env.calls.length = 0;
    env.failPut.clear();
    const result = await env.service.push({});
    assert.deepEqual(env.network(), [['PUT', 'new.ics'], ['DELETE', 'old.ics']]);
    assert.deepEqual(
      { events: result.events, uploaded: result.uploaded, deleted: result.deleted, unchanged: result.unchanged, failed: result.failed },
      { events: 1, uploaded: 1, deleted: 1, unchanged: 0, failed: 0 });
    assert.deepEqual(env.savedIndex().map((entry) => entry.uid), ['new']);
    assert.ok(env.indexArgs.some((args) => args[0] === 'load' && args[1] === 'https://cal.example/u/' && args[2] === 'alice'));
    assert.ok(env.indexArgs.some((args) => args[0] === 'save' && args[1] === 'https://cal.example/u/' && args[2] === 'alice'));

    env.calls.length = 0;
    const repeat = await env.service.push({});
    assert.deepEqual(env.network(), []);
    assert.equal(repeat.uploaded, 0);
    assert.equal(repeat.deleted, 0);
    assert.equal(repeat.unchanged, 1);
  }],

  ['CalDAV：部分 PUT 失败保留成功项与旧索引，重试仅重传失败项', async () => {
    const env = createCalDavEnv(
      [makeIcsItem('a', 'ha'), makeIcsItem('b', 'hb')],
      [{ uid: 'old', name: 'old.ics', hash: 'a' }]
    );
    env.failPut.add('b.ics');
    const partial = await env.service.push({});
    assert.equal(partial.uploaded, 1);
    assert.equal(partial.failed, 1);
    assert.equal(partial.deleted, 0);
    assert.ok(!env.network().some((call) => call[0] === 'DELETE'));
    assert.deepEqual(env.savedIndex().map((entry) => entry.uid).sort(), ['a', 'old']);

    env.calls.length = 0;
    env.failPut.clear();
    const retry = await env.service.push({});
    assert.deepEqual(env.network(), [['PUT', 'b.ics'], ['DELETE', 'old.ics']]);
    assert.deepEqual(
      { events: retry.events, uploaded: retry.uploaded, deleted: retry.deleted, unchanged: retry.unchanged, failed: retry.failed },
      { events: 2, uploaded: 1, deleted: 1, unchanged: 1, failed: 0 });
    assert.deepEqual(env.savedIndex().map((entry) => entry.uid).sort(), ['a', 'b']);
  }],

  ['CalDAV：已有 UID 重传失败保留旧映射，重试后更新', async () => {
    const env = createCalDavEnv(
      [makeIcsItem('a', 'new')],
      [
        { uid: 'a', name: 'a.ics', hash: 'old' },
        { uid: 'old', name: 'old.ics', hash: 'a' }
      ]
    );
    env.failPut.add('a.ics');
    await assert.rejects(() => env.service.push({}), /simulated/);
    assert.deepEqual(env.network(), [['PUT', 'a.ics']]);
    assert.equal(env.savedIndex().find((entry) => entry.uid === 'a').hash, 'old');
    assert.ok(env.savedIndex().some((entry) => entry.uid === 'old'));

    env.calls.length = 0;
    env.failPut.clear();
    await env.service.push({});
    assert.deepEqual(env.network(), [['PUT', 'a.ics'], ['DELETE', 'old.ics']]);
    assert.equal(env.savedIndex().find((entry) => entry.uid === 'a').hash, 'new');
    assert.deepEqual(env.savedIndex().map((entry) => entry.uid), ['a']);
  }],

  ['CalDAV：DELETE 失败保留旧映射，重试后清理', async () => {
    const env = createCalDavEnv(
      [makeIcsItem('new', 'b')],
      [{ uid: 'old', name: 'old.ics', hash: 'a' }]
    );
    env.failDelete.add('old.ics');
    const first = await env.service.push({});
    assert.equal(first.uploaded, 1);
    assert.equal(first.deleted, 0);
    assert.equal(first.failed, 1);
    assert.deepEqual(env.network(), [['PUT', 'new.ics'], ['DELETE', 'old.ics']]);
    assert.deepEqual(env.savedIndex().map((entry) => entry.uid).sort(), ['new', 'old']);

    env.calls.length = 0;
    env.failDelete.clear();
    const retry = await env.service.push({});
    assert.deepEqual(env.network(), [['DELETE', 'old.ics']]);
    assert.equal(retry.uploaded, 0);
    assert.equal(retry.deleted, 1);
    assert.equal(retry.unchanged, 1);
    assert.equal(retry.failed, 0);
    assert.deepEqual(env.savedIndex().map((entry) => entry.uid), ['new']);
  }]
];

/* ------------------------------------------------------------------ 5. ICS 时间/时长/取消/来源 */

async function createIcsEnv() {
  const loader = createLoader();
  const prefs = createPreferences();
  stubLoader(loader);
  loader.provide('@kit.ArkData', { preferences: prefs.preferences });
  loader.mock('data/Database', createDatabaseMock({}));
  const semester = {
    id: 'sem-1', name: '2026秋', startDate: '2026-08-31', totalWeeks: 20,
    termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
  };
  const stored = [];
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      getCurrentSemester: async () => semester,
      getSemester: async (context, id) => id === semester.id ? semester : null,
      listEvents: async () => stored,
      upsertEvent: async (context, event) => {
        stored.push(event);
      }
    }
  });
  const { IcsParser } = loader.load('services/importexport/IcsParser');
  const { IcsImportService } = loader.load('services/importexport/IcsImportService');
  const { agendaForDate } = loader.load('domain/agenda/AgendaEngine');
  const engine = loader.load('domain/timetable/TimetableEngine');
  return { IcsParser, IcsImportService, agendaForDate, engine, semester, stored };
}

function icsEvent(properties) {
  return [
    'BEGIN:VCALENDAR', 'BEGIN:VEVENT', 'UID:one', 'SUMMARY:模拟考试',
    properties, 'END:VEVENT', 'END:VCALENDAR'
  ].join('\r\n');
}

function localHourMinute(ms) {
  const date = new Date(ms);
  return `${date.getHours()}:${String(date.getMinutes()).padStart(2, '0')}`;
}

const icsTests = [
  ['ICS：浮动/TZID/UTC 时间、DURATION、全天、取消与来源', async () => {
    const env = await createIcsEnv();
    const day = env.engine.parseIsoDate('2026-09-07');
    const asEvent = (event) => ({
      id: 'evt', semesterId: env.semester.id, title: event.title,
      startTime: event.startTime, endTime: event.endTime, allDay: event.allDay,
      location: event.location, note: event.note, category: 'EXAM', source: 'ICS',
      externalId: event.externalId, createdAt: 1, updatedAt: 1
    });
    const agendaStart = (event) => {
      const items = env.agendaForDate([], [], [asEvent(event)], env.semester, day);
      assert.equal(items.length, 1);
      return items[0];
    };

    const starts = [
      ['floating', 'DTSTART:20260907T083000'],
      ['tzid', 'DTSTART;TZID=Asia/Shanghai:20260907T083000'],
      ['utc', 'DTSTART:20260907T003000Z'],
      ['utc-tzid', 'DTSTART;TZID=UTC:20260907T003000']
    ];
    for (const [label, start] of starts) {
      const parsed = env.IcsParser.parse(icsEvent(`${start}\r\nDURATION:PT2H`));
      assert.equal(parsed.events.length, 1, label);
      assert.equal(parsed.events[0].endTime - parsed.events[0].startTime, 2 * 3600000, label);
      const item = agendaStart(parsed.events[0]);
      assert.equal(localHourMinute(item.startTime), '8:30', label);
      assert.equal(item.endTime - item.startTime, 2 * 3600000, label);
    }

    const allDayParsed = env.IcsParser.parse(icsEvent('DTSTART;VALUE=DATE:20260907')).events;
    assert.equal(allDayParsed.length, 1);
    assert.equal(allDayParsed[0].allDay, true);
    assert.equal(allDayParsed[0].endTime - allDayParsed[0].startTime, 86400000);
    const allDayItems = env.agendaForDate([], [], [asEvent(allDayParsed[0])], env.semester, day);
    assert.equal(allDayItems.length, 1);
    assert.equal(allDayItems[0].allDay, true);
    const localDate = new Date(allDayItems[0].startTime);
    assert.deepEqual([localDate.getFullYear(), localDate.getMonth() + 1, localDate.getDate()], [2026, 9, 7]);
    const previousDay = env.engine.parseIsoDate('2026-09-06');
    assert.equal(env.agendaForDate([], [], [asEvent(allDayParsed[0])], env.semester, previousDay).length, 0);

    const cancelled = env.IcsParser.parse(icsEvent('DTSTART:20260907T083000\r\nSTATUS:CANCELLED'));
    assert.equal(cancelled.events.length, 0);

    const preview = await env.IcsImportService.preview({}, icsEvent('DTSTART:20260907T083000\r\nDURATION:PT2H'));
    await env.IcsImportService.apply({}, preview);
    assert.equal(env.stored.length, 1);
    assert.equal(env.stored[0].source, 'ICS');
    assert.notEqual(env.stored[0].source, 'IMPORT');
    assert.equal(env.stored[0].category, 'EXAM');
    assert.equal(env.stored[0].externalId, 'ics:one');
  }]
];

/* ------------------------------------------------------------------ 6. 空教室乱序响应 */

function loadClassroomProbe() {
  const loader = createLoader();
  const models = loader.load('services/jwcwx/JwcwxModels');
  const occupancyIndex = loader.load('services/jwcwx/ClassroomOccupancyIndex');
  const engine = loader.load('domain/timetable/TimetableEngine');
  const periods = loader.load('domain/model/Periods');
  const source = fs.readFileSync(path.join(MAIN_ETS, 'pages/classroom/EmptyClassroomPage.ets'), 'utf8');
  const structStart = source.indexOf('export struct EmptyClassroomPage');
  const firstBuilder = source.indexOf('@Builder', structStart);
  assert.ok(structStart >= 0 && firstBuilder > structStart, '页面结构未找到');
  const members = source.slice(structStart, firstBuilder)
    .replace('export struct EmptyClassroomPage', 'class Probe')
    .replace(/@(?:State|Prop|Link|Consume|Provide|Observed|ObjectLink|Watch|StorageLink|StorageProp)(?:\([^)]*\))?\s*/g, '');
  const code = `${members}\n}`;
  const cacheState = {
    savedOccupancy: new Map(),
    savedRooms: new Map(),
    cachedOccupancy: new Map(),
    cachedRooms: new Map()
  };
  const cache = {
    async saveBuildings() {},
    async loadBuildings() { return []; },
    async saveRooms(context, building, rooms) { cacheState.savedRooms.set(building, rooms); },
    async loadRooms(context, building) { return cacheState.cachedRooms.get(building) || []; },
    async saveOccupancy(context, building, date, items) {
      cacheState.savedOccupancy.set(`${building}|${date}`, items);
    },
    async loadOccupancy(context, building, date) {
      return cacheState.cachedOccupancy.get(`${building}|${date}`) || [];
    },
    async loadOccupancyIfPresent(context, building, date) {
      const key = `${building}|${date}`;
      return cacheState.cachedOccupancy.has(key) ? cacheState.cachedOccupancy.get(key) : null;
    }
  };
  const deps = {
    TimetableRepository: { getCurrentSemester: async () => null },
    JwcwxClient: class {},
    JwcwxCache: cache,
    JwcwxError: models.JwcwxError,
    JwcwxErrorKind: models.JwcwxErrorKind,
    OccupancyType: models.OccupancyType,
    ClassroomOccupancyIndex: occupancyIndex.ClassroomOccupancyIndex,
    isoDate: engine.isoDate,
    mondayOf: engine.mondayOf,
    parseIsoDate: engine.parseIsoDate,
    weekOf: engine.weekOf,
    DEFAULT_PERIOD_TIMES: periods.DEFAULT_PERIOD_TIMES
  };
  const prefix = "const PERIODS = [1,2,3,4,5,6,7,8,9,10,11,12];\n" +
    "const WEEKDAYS = ['一','二','三','四','五','六','日'];\n";
  const Probe = compileSnippet(`${prefix}${code}`, deps, 'Probe');
  return { Probe, models, cacheState };
}

function makeClassroomProbe(env, building, date) {
  const requests = [];
  const roomCalls = [];
  const client = {
    async fetchRooms(code) {
      roomCalls.push(code);
      return [{ code: `room-${code}`, name: '教室', capacity: 30 }];
    },
    fetchOccupancy(code, day) {
      const deferredRequest = deferred();
      requests.push({ building: code, date: day, ...deferredRequest });
      return deferredRequest.promise;
    }
  };
  const probe = new env.Probe();
  Object.assign(probe, {
    client,
    selectedBuildingCode: building,
    selectedDate: date,
    rooms: [{ code: `room-${building}`, name: '教室', capacity: 30 }],
    roomsBuildingCode: building,
    occupancyDataKey: '',
    requestSeq: 0,
    occupancies: [],
    loading: false,
    error: '',
    offline: false,
    needLogin: false,
    context: () => ({})
  });
  return { probe, requests, roomCalls };
}

function occupancyItem(id) {
  return {
    id, roomCode: 'room-B1', roomName: '教室', periods: [1], periodCode: '01',
    courseName: '', teacher: '', className: '', note: '', type: 'COURSE', count: 1
  };
}

const classroomTests = [
  ['空教室：切日后旧响应晚到不覆盖当前列表与缓存', async () => {
    const env = loadClassroomProbe();
    const { probe, requests, roomCalls } = makeClassroomProbe(env, 'B1', 'Mon');
    const pMon = probe.loadOccupancy();
    assert.equal(requests.length, 1);
    assert.deepEqual([requests[0].building, requests[0].date], ['B1', 'Mon']);
    assert.deepEqual(roomCalls, []);

    probe.selectedDate = 'Tue';
    const pTue = probe.loadOccupancy();
    assert.equal(requests.length, 2);
    assert.deepEqual([requests[1].building, requests[1].date], ['B1', 'Tue']);
    requests[1].resolve([occupancyItem('tue')]);
    await pTue;
    assert.deepEqual(probe.occupancies.map((item) => item.id), ['tue']);

    requests[0].resolve([occupancyItem('mon')]);
    await pMon;
    assert.equal(probe.selectedDate, 'Tue');
    assert.deepEqual(probe.occupancies.map((item) => item.id), ['tue']);
    assert.deepEqual(env.cacheState.savedOccupancy.get('B1|Tue').map((item) => item.id), ['tue']);
    const monSaved = env.cacheState.savedOccupancy.get('B1|Mon');
    if (monSaved) {
      assert.deepEqual(monSaved.map((item) => item.id), ['mon']);
    }
  }],

  ['空教室：旧请求失败不污染当前状态或回退旧缓存', async () => {
    const env = loadClassroomProbe();
    env.cacheState.cachedOccupancy.set('B1|Mon', [occupancyItem('old-cache')]);
    const { probe, requests } = makeClassroomProbe(env, 'B1', 'Mon');
    const pMon = probe.loadOccupancy();
    probe.selectedDate = 'Tue';
    const pTue = probe.loadOccupancy();
    requests[1].resolve([occupancyItem('tue')]);
    await pTue;
    requests[0].reject(new env.models.JwcwxError('旧请求失败', env.models.JwcwxErrorKind.NETWORK));
    await pMon;

    assert.equal(probe.selectedDate, 'Tue');
    assert.deepEqual(probe.occupancies.map((item) => item.id), ['tue']);
    assert.equal(probe.error, '');
    assert.equal(probe.offline, false);
    assert.equal(probe.needLogin, false);
    assert.deepEqual(env.cacheState.savedOccupancy.get('B1|Tue').map((item) => item.id), ['tue']);
  }],

  ['空教室：同键旧响应不覆盖较新响应', async () => {
    const env = loadClassroomProbe();
    const { probe, requests } = makeClassroomProbe(env, 'B1', 'Mon');
    const first = probe.loadOccupancy();
    const second = probe.loadOccupancy();
    assert.equal(requests.length, 2);
    requests[1].resolve([occupancyItem('newer')]);
    await second;
    requests[0].resolve([occupancyItem('older')]);
    await first;
    assert.deepEqual(probe.occupancies.map((item) => item.id), ['newer']);
    assert.deepEqual(env.cacheState.savedOccupancy.get('B1|Mon').map((item) => item.id), ['newer']);
  }],

  ['空教室：快速换楼旧响应不覆盖新楼与缓存', async () => {
    const env = loadClassroomProbe();
    const { probe, requests, roomCalls } = makeClassroomProbe(env, 'B1', 'Mon');
    const pB1 = probe.loadOccupancy();
    probe.selectedBuildingCode = 'B2';
    const pB2 = probe.loadOccupancy();
    await new Promise((resolve) => setImmediate(resolve));
    assert.ok(roomCalls.includes('B2'));
    const b2Req = requests.find((request) => request.building === 'B2');
    assert.ok(b2Req);
    b2Req.resolve([occupancyItem('b2')]);
    await pB2;
    assert.deepEqual(probe.occupancies.map((item) => item.id), ['b2']);
    assert.equal(probe.roomsBuildingCode, 'B2');

    requests.find((request) => request.building === 'B1').resolve([occupancyItem('b1')]);
    await pB1;
    assert.equal(probe.selectedBuildingCode, 'B2');
    assert.deepEqual(probe.occupancies.map((item) => item.id), ['b2']);
    assert.deepEqual(env.cacheState.savedOccupancy.get('B2|Mon').map((item) => item.id), ['b2']);
    const b1Saved = env.cacheState.savedOccupancy.get('B1|Mon');
    if (b1Saved) {
      assert.deepEqual(b1Saved.map((item) => item.id), ['b1']);
    }
  }],

  ['空教室：缺缓存不伪装成离线空缓存，空缓存可离线回读', async () => {
    const missingEnv = loadClassroomProbe();
    const missing = makeClassroomProbe(missingEnv, 'B1', 'Mon');
    missing.probe.selectedDate = 'Tue';
    const missingLoad = missing.probe.loadOccupancy();
    missing.requests[0].reject(
      new missingEnv.models.JwcwxError('network down', missingEnv.models.JwcwxErrorKind.NETWORK));
    await missingLoad;
    assert.deepEqual(missing.probe.occupancies, []);
    assert.equal(missing.probe.occupancyReady, false);
    assert.equal(missing.probe.offline, false);
    assert.equal(missing.probe.error, 'network down');

    const emptyEnv = loadClassroomProbe();
    emptyEnv.cacheState.cachedOccupancy.set('B1|Tue', []);
    const empty = makeClassroomProbe(emptyEnv, 'B1', 'Mon');
    empty.probe.selectedDate = 'Tue';
    const emptyLoad = empty.probe.loadOccupancy();
    empty.requests[0].reject(
      new emptyEnv.models.JwcwxError('network down', emptyEnv.models.JwcwxErrorKind.NETWORK));
    await emptyLoad;
    assert.deepEqual(empty.probe.occupancies, []);
    assert.equal(empty.probe.occupancyReady, true);
    assert.equal(empty.probe.offline, true);
    assert.ok(empty.probe.error.includes('本地缓存'));
  }]
];

/* ------------------------------------------------------------------ 7. 外观色板与动态选中 */

const appearanceTests = [
  ['外观：主题色色板动态选中持久化', async () => {
    const loader = createLoader();
    const { ThemeColor, ThemeColorId } = loader.load('common/ThemeColor');
    const source = fs.readFileSync(path.join(MAIN_ETS, 'pages/profile/AppearancePage.ets'), 'utf8');
    assert.ok(source.includes('ThemeColor.alpha(this.brandColor, 0.08)'), '选中底色应保持动态主题色');
    assert.ok(source.includes('this.themeColorId === option.id ? this.brandTextColor : AppTheme.TEXT_PRIMARY'),
      '色板文字应保持选中态与深色模式语义色');

    const structStart = source.indexOf('export struct AppearancePage');
    const firstBuilder = source.indexOf('@Builder', structStart);
    assert.ok(structStart >= 0 && firstBuilder > structStart, '外观页结构未找到');
    const members = source.slice(structStart, firstBuilder)
      .replace('export struct AppearancePage', 'class Probe')
      .replace(/@(?:State|Prop|Link|Consume|Provide|Observed|ObjectLink|Watch|StorageLink|StorageProp)(?:\([^)]*\))?\s*/g, '');
    const writes = [];
    const context = {};
    const ThemeMode = { SYSTEM: 'system', LIGHT: 'light', DARK: 'dark' };
    const AppearanceSettings = {
      async load() { return ThemeMode.SYSTEM; },
      themeColorId() { return ThemeColor.DEFAULT; },
      immersiveEnabled() { return true; },
      materialLevel() { return 10; },
      handednessEnabled() { return true; },
      async set() {},
      async setThemeColor(ctx, id) { writes.push({ context: ctx, id }); },
      async setMaterialLevel() {}
    };
    const Probe = compileSnippet(`${members}\n}`, { AppearanceSettings, ThemeColor, ThemeMode }, 'Probe');
    const probe = new Probe();
    probe.context = () => context;
    await probe.selectThemeColor(ThemeColorId.GDUT);
    assert.equal(probe.themeColorId, ThemeColorId.GDUT);
    assert.equal(probe.brandColor, ThemeColor.GDUT_RED);
    assert.equal(probe.onBrandColor, ThemeColor.onBrand(ThemeColorId.GDUT));
    await probe.selectThemeColor(ThemeColorId.GOKE);
    assert.equal(probe.themeColorId, ThemeColorId.GOKE);
    assert.equal(probe.brandColor, ThemeColor.GOKE_MINT);
    assert.equal(probe.onBrandColor, ThemeColor.onBrand(ThemeColorId.GOKE));
    assert.equal(probe.onBrandColor, '#182A26');
    assert.deepEqual(writes.map((write) => write.id), [ThemeColorId.GDUT, ThemeColorId.GOKE]);
    assert.ok(writes.every((write) => write.context === context));
  }]
];

const tests = [
  ...syncTests,
  ...backupTests,
  ...caldavTests,
  ...icsTests,
  ...classroomTests,
  ...appearanceTests
];

module.exports = { tests };
