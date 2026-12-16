'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { MAIN_ETS, createLoader, createUtilKit, compileSnippet } = require('./harness.cjs');

function utcDate(year, month, day) {
  return new Date(Date.UTC(year, month - 1, day));
}

function baseSemester(overrides) {
  return {
    id: 'sem-1',
    name: '2026秋',
    startDate: '2026-08-31',
    totalWeeks: 3,
    termCode: '202601',
    isCurrent: true,
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function makeCourse(id, overrides) {
  return {
    id,
    semesterId: 'sem-1',
    name: id,
    teacher: '',
    room: '101',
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

function makeException(id, courseId, week, type, overrides) {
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

function makeEvent(id, startTime, overrides) {
  return {
    id,
    semesterId: 'sem-1',
    title: id,
    startTime,
    endTime: startTime + 60 * 60 * 1000,
    allDay: false,
    location: 'A101',
    note: '',
    category: 'EVENT',
    source: 'MANUAL',
    externalId: '',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function createAgendaEnv() {
  const loader = createLoader();
  const { AgendaIndex, AgendaKind, agendaForDate } = loader.load('domain/agenda/AgendaEngine');
  const engine = loader.load('domain/timetable/TimetableEngine');
  return { loader, AgendaIndex, AgendaKind, agendaForDate, engine };
}

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

async function flushAsync() {
  await new Promise((resolve) => setImmediate(resolve));
}

function loadCalendarPageProbe() {
  const loader = createLoader();
  const { AgendaIndex } = loader.load('domain/agenda/AgendaEngine');
  const engine = loader.load('domain/timetable/TimetableEngine');
  const renderKey = loader.load('common/RenderKey');
  const source = fs.readFileSync(path.join(MAIN_ETS, 'pages/calendar/CalendarPage.ets'), 'utf8');
  const start = source.indexOf('private invalidateAgendaIndex()');
  const end = source.indexOf('@Builder', start);
  assert.ok(start >= 0 && end > start, '未找到 CalendarPage 日程相关方法');
  const members = source.slice(start, end).trimEnd();
  const repository = {
    async getCurrentSemester() { throw new Error('repository not configured'); },
    async listCourses() { throw new Error('repository not configured'); },
    async listExceptions() { throw new Error('repository not configured'); },
    async listEvents() { throw new Error('repository not configured'); }
  };
  const Probe = compileSnippet(`class Probe {\n${members}\n}`, {
    AgendaIndex,
    TimetableRepository: repository,
    contentSignature: renderKey.contentSignature,
    isCourseEndedOn: engine.isCourseEndedOn,
    isoDate: engine.isoDate,
    weekOf: engine.weekOf,
    todayUtc: () => {
      const now = new Date();
      return new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
    }
  }, 'Probe');
  return { loader, Probe, repository, source };
}

function makeCalendarProbe(env, overrides) {
  const probe = new env.Probe();
  Object.assign(probe, {
    semester: null,
    selectedTime: Date.UTC(2026, 8, 10),
    revision: 1,
    courses: [],
    exceptions: [],
    dbEvents: [],
    agendaIndex: null,
    agendaIndexRevision: -1,
    agendaIndexSemester: null,
    agendaIndexCourses: null,
    agendaIndexExceptions: null,
    agendaIndexEvents: null,
    selectedAgendaIndex: null,
    selectedAgendaTime: 0,
    selectedAgendaItems: [],
    markerRevision: 0,
    loadToken: 0,
    nowMs: 0,
    ...(overrides || {})
  });
  probe.context = () => ({});
  return probe;
}

function createDeferredRepository() {
  const calls = { semester: [], courses: [], exceptions: [], events: [] };
  const repository = {
    getCurrentSemester() {
      const request = deferred();
      calls.semester.push(request);
      return request.promise;
    },
    listCourses() {
      const request = deferred();
      calls.courses.push(request);
      return request.promise;
    },
    listExceptions() {
      const request = deferred();
      calls.exceptions.push(request);
      return request.promise;
    },
    listEvents() {
      const request = deferred();
      calls.events.push(request);
      return request.promise;
    }
  };
  return { repository, calls };
}

const tests = [
  ['AgendaIndex：逐日等价 agendaForDate/expandWeek，保留首条异常、停课、补课与顺序', async () => {
    const env = createAgendaEnv();
    const semester = baseSemester();
    const courses = [
      makeCourse('c1', {
        name: '高等数学（1）', teacher: '张老师', room: '101', weekday: 1,
        startPeriod: 1, endPeriod: 2, weeks: [1, 2], colorKey: 1
      }),
      makeCourse('c2', {
        name: '大学英语', room: '202', weekday: 1, startPeriod: 3, endPeriod: 4, weeks: [1]
      }),
      makeCourse('c3', { name: '已停课', weekday: 3, weeks: [1] }),
      makeCourse('c4', { name: '调课', weekday: 2, startPeriod: 1, endPeriod: 2, weeks: [1] }),
      makeCourse('c5', {
        name: '补课', weekday: 5, startPeriod: 5, endPeriod: 6, weeks: [2], room: '505'
      }),
      makeCourse('c6', { name: '首条停课', weekday: 4, weeks: [1] }),
      makeCourse('c7', {
        name: '首条调课', weekday: 1, startPeriod: 5, endPeriod: 6, weeks: [1], room: '原教室'
      }),
      makeCourse('c8', { name: '越界节次', weekday: 1, startPeriod: 99, endPeriod: 100, weeks: [1] })
    ];
    const exceptions = [
      makeException('c6-cancel', 'c6', 1, 'CANCEL'),
      makeException('c6-resched-later', 'c6', 1, 'RESCHEDULE', {
        newWeekday: 4, newStartPeriod: 1, newEndPeriod: 2, newRoom: '不应生效'
      }),
      makeException('c7-first', 'c7', 1, 'RESCHEDULE', {
        newWeekday: 1, newStartPeriod: 7, newEndPeriod: 8, newRoom: '新教室', note: 'first'
      }),
      makeException('c7-second', 'c7', 1, 'RESCHEDULE', {
        newWeekday: 2, newStartPeriod: 1, newEndPeriod: 2, newRoom: '后教室', note: 'second'
      }),
      makeException('c3-cancel', 'c3', 1, 'CANCEL'),
      makeException('c4-move', 'c4', 1, 'RESCHEDULE', {
        newWeekday: 4, newStartPeriod: 5, newEndPeriod: 6, newRoom: '404'
      }),
      makeException('c5-makeup', 'c5', 1, 'RESCHEDULE', {
        newWeekday: 1, newStartPeriod: 9, newEndPeriod: 10, newRoom: '补课教室', note: '补课'
      })
    ];
    const events = [
      makeEvent('ev-normal', Date.UTC(2026, 7, 31, 9, 0), { title: '日程一', location: 'A101' }),
      makeEvent('ev-all-day', Date.UTC(2026, 7, 31, 0, 0), {
        title: '考试一', location: 'B202', category: 'EXAM', allDay: true,
        endTime: Date.UTC(2026, 8, 1, 0, 0)
      }),
      makeEvent('ev-late', Date.UTC(2026, 8, 2, 14, 0), { title: '周三考试', category: 'EXAM' })
    ];
    const index = new env.AgendaIndex(courses, exceptions, events, semester);
    const monday = utcDate(2026, 8, 31);

    const mondayCourses = index.coursesForDate(monday);
    assert.deepEqual(
      mondayCourses.map((course) => [
        course.courseId, course.exceptionId, course.weekday, course.startPeriod,
        course.endPeriod, course.room, course.isException, course.note
      ]),
      [
        ['c1', '', 1, 1, 2, '101', false, ''],
        ['c2', '', 1, 3, 4, '202', false, ''],
        ['c5', 'c5-makeup', 1, 9, 10, '补课教室', true, '补课'],
        ['c7', 'c7-first', 1, 7, 8, '新教室', true, 'first'],
        ['c8', '', 1, 99, 100, '101', false, '']
      ]);

    const mondayItems = index.forDate(monday);
    assert.deepEqual(
      mondayItems.map((item) => item.id),
      [
        'event:ev-all-day',
        'course:c1::1',
        'event:ev-normal',
        'course:c2::1',
        'course:c7:c7-first:1',
        'course:c5:c5-makeup:1'
      ]);
    assert.equal(mondayItems[1].title, '高等数学');
    assert.equal(mondayItems[1].kind, env.AgendaKind.COURSE);
    assert.equal(mondayItems[1].subtitle, '第 1–2 节 · 张老师');
    assert.equal(mondayItems[0].allDay, true);
    assert.equal(mondayItems[0].kind, env.AgendaKind.EXAM);

    const thursdayCourses = index.coursesForDate(utcDate(2026, 9, 3));
    assert.deepEqual(thursdayCourses.map((course) => course.courseId), ['c4']);
    assert.equal(thursdayCourses[0].startPeriod, 5);
    assert.equal(thursdayCourses[0].room, '404');
    assert.equal(index.coursesForDate(utcDate(2026, 9, 2)).some((course) => course.courseId === 'c3'), false);

    for (let offset = -10; offset <= semester.totalWeeks * 7 + 14; offset++) {
      const date = new Date(Date.UTC(2026, 7, 31 + offset));
      const label = `offset ${offset}`;
      assert.deepEqual(index.forDate(date), env.agendaForDate(courses, exceptions, events, semester, date), label);
      const week = env.engine.weekOf(semester.startDate, date);
      if (week >= 1 && week <= semester.totalWeeks) {
        const weekday = (date.getUTCDay() + 6) % 7 + 1;
        const expected = env.engine.expandWeek(courses, exceptions, week)
          .filter((course) => course.weekday === weekday);
        assert.deepEqual(index.coursesForDate(date), expected, label);
      } else {
        assert.deepEqual(index.coursesForDate(date), [], label);
      }
    }
  }],

  ['AgendaIndex：事件按 UTC 日期分组且不受学期限制，forDate 保持学期外空结果', async () => {
    const env = createAgendaEnv();
    const semester = baseSemester({ totalWeeks: 2 });
    const events = [
      makeEvent('in-1', Date.UTC(2026, 8, 7, 8, 0)),
      makeEvent('in-2', Date.UTC(2026, 8, 7, 7, 0), { allDay: true, startTime: Date.UTC(2026, 8, 7, 0, 0), endTime: Date.UTC(2026, 8, 8, 0, 0) }),
      makeEvent('utc-boundary', Date.UTC(2026, 8, 6, 20, 0)),
      makeEvent('before', Date.UTC(2026, 0, 1, 12, 0)),
      makeEvent('after', Date.UTC(2027, 2, 1, 23, 30))
    ];
    const index = new env.AgendaIndex([], [], events, semester);

    assert.deepEqual(index.eventsForDate(utcDate(2026, 9, 7)).map((event) => event.id), ['in-1', 'in-2']);
    assert.deepEqual(index.eventsForDate(utcDate(2026, 9, 6)).map((event) => event.id), ['utc-boundary']);
    assert.deepEqual(index.eventsForDate(utcDate(2026, 1, 1)).map((event) => event.id), ['before']);
    assert.deepEqual(index.eventsForDate(utcDate(2027, 3, 1)).map((event) => event.id), ['after']);
    assert.deepEqual(index.eventsForDate(utcDate(2027, 3, 2)), []);

    for (const date of [utcDate(2026, 1, 1), utcDate(2027, 3, 1), utcDate(2026, 8, 30), utcDate(2026, 9, 14)]) {
      assert.deepEqual(index.forDate(date), []);
      assert.deepEqual(index.forDate(date), env.agendaForDate([], [], events, semester, date));
    }
    const inside = index.forDate(utcDate(2026, 9, 7));
    assert.deepEqual(inside.map((item) => item.id), ['event:in-2', 'event:in-1']);
    assert.deepEqual(inside, env.agendaForDate([], [], events, semester, utcDate(2026, 9, 7)));
    const eventItems = inside.map((item) => item.event && item.event.id).filter(Boolean);
    assert.deepEqual(eventItems, ['in-2', 'in-1']);
  }],

  ['AgendaIndex：按需每周只展开一次、异常建映射一次，仅限单次快照且不跨实例缓存', async () => {
    const env = createAgendaEnv();
    const semester = baseSemester({ totalWeeks: 2 });
    const course = makeCourse('lazy', { weekday: 1, weeks: [1, 2] });
    let weekReads = 0;
    Object.defineProperty(course, 'weeks', {
      enumerable: true,
      configurable: true,
      get() {
        weekReads++;
        return [1, 2];
      }
    });
    const exception = makeException('exc-1', 'other', 1, 'RESCHEDULE', {
      newWeekday: 2, newStartPeriod: 3, newEndPeriod: 4, newRoom: 'R'
    });
    let exceptionCourseIdReads = 0;
    let exceptionWeekReads = 0;
    Object.defineProperty(exception, 'courseId', {
      enumerable: true,
      configurable: true,
      get() {
        exceptionCourseIdReads++;
        return 'other';
      }
    });
    Object.defineProperty(exception, 'week', {
      enumerable: true,
      configurable: true,
      get() {
        exceptionWeekReads++;
        return 1;
      }
    });
    const event = makeEvent('ev', Date.UTC(2026, 7, 31, 9, 0));
    const index = new env.AgendaIndex([course], [exception], [event], semester);
    assert.equal(exceptionCourseIdReads, 1);
    assert.equal(exceptionWeekReads, 1);

    assert.equal(index.coursesForDate(utcDate(2026, 8, 31)).length, 1);
    assert.equal(weekReads, 1);
    assert.equal(index.coursesForDate(utcDate(2026, 9, 1)).length, 0);
    assert.equal(index.forDate(utcDate(2026, 8, 31)).length, 2);
    assert.equal(weekReads, 1);
    assert.equal(index.coursesForDate(utcDate(2026, 9, 7)).length, 1);
    assert.equal(weekReads, 2);
    assert.equal(index.coursesForDate(utcDate(2026, 9, 13)).length, 0);
    assert.equal(weekReads, 2);
    assert.equal(exceptionCourseIdReads, 1);
    assert.equal(exceptionWeekReads, 1);

    const inputCourses = [course];
    const inputExceptions = [exception];
    const inputEvents = [event];
    const snapshot = new env.AgendaIndex(inputCourses, inputExceptions, inputEvents, semester);
    const before = snapshot.forDate(utcDate(2026, 8, 31));
    inputCourses.push(makeCourse('added', { weekday: 1, weeks: [1] }));
    inputExceptions.push(makeException('cancel-lazy', 'lazy', 1, 'CANCEL'));
    inputEvents.push(makeEvent('added-event', Date.UTC(2026, 7, 31, 10, 0)));
    assert.deepEqual(snapshot.forDate(utcDate(2026, 8, 31)), before);
    assert.deepEqual(snapshot.eventsForDate(utcDate(2026, 8, 31)).map((item) => item.id), ['ev']);
    assert.deepEqual(snapshot.coursesForDate(utcDate(2026, 8, 31)).map((item) => item.courseId), ['lazy']);

    const nextIndex = new env.AgendaIndex(inputCourses, inputExceptions, inputEvents, semester);
    assert.deepEqual(nextIndex.coursesForDate(utcDate(2026, 8, 31)).map((item) => item.courseId), ['added']);
    assert.deepEqual(nextIndex.eventsForDate(utcDate(2026, 8, 31)).map((item) => item.id), ['ev', 'added-event']);

    const returnedCourses = snapshot.coursesForDate(utcDate(2026, 8, 31));
    const returnedEvents = snapshot.eventsForDate(utcDate(2026, 8, 31));
    returnedCourses.length = 0;
    returnedEvents.length = 0;
    assert.equal(snapshot.coursesForDate(utcDate(2026, 8, 31)).length, 1);
    assert.equal(snapshot.eventsForDate(utcDate(2026, 8, 31)).length, 1);
  }],

  ['AgendaIndex：整学期 ICS 导出/CalDAV 条目保持 UID、排序、时区与稳定指纹', async () => {
    const loader = createLoader();
    const semester = baseSemester({ totalWeeks: 2 });
    const courses = [
      makeCourse('c1', { name: '高等数学', teacher: '张老师', room: '101', weekday: 1, weeks: [1, 2] })
    ];
    const exceptions = [];
    const events = [
      makeEvent('in', Date.UTC(2026, 8, 1, 9, 0), { title: '学期内日程' }),
      makeEvent('out', Date.UTC(2027, 0, 1, 9, 0), { title: '学期外日程' })
    ];
    loader.provide('@kit.AbilityKit', { common: {} });
    loader.provide('@kit.ArkTS', createUtilKit());
    loader.provide('@kit.CoreFileKit', { fileIo: {}, picker: {} });
    loader.mock('data/TimetableRepository', {
      TimetableRepository: {
        getCurrentSemester: async () => semester,
        listCourses: async () => courses,
        listExceptions: async () => exceptions,
        listEvents: async () => events
      }
    });
    const { IcsExportService } = loader.load('services/importexport/IcsExportService');
    const content = await IcsExportService.build({});
    const lines = content.split('\r\n');
    const uids = lines.filter((line) => line.startsWith('UID:'));
    assert.deepEqual(uids, [
      'UID:course:c1::1@gdut-helper',
      'UID:event:in@gdut-helper',
      'UID:course:c1::2@gdut-helper'
    ]);
    assert.ok(lines.includes('DTSTART;TZID=Asia/Shanghai:20260831T083000'));
    assert.ok(lines.includes('DTSTART;TZID=Asia/Shanghai:20260901T090000'));
    assert.ok(lines.includes('DTSTART;TZID=Asia/Shanghai:20260907T083000'));
    assert.equal(lines.some((line) => line.startsWith('SUMMARY:学期外日程')), false);

    const first = await IcsExportService.buildEvents({});
    const second = await IcsExportService.buildEvents({});
    assert.deepEqual(first.map((item) => item.uid), [
      'course:c1::1@gdut-helper-caldav',
      'event:in@gdut-helper-caldav',
      'course:c1::2@gdut-helper-caldav'
    ]);
    assert.deepEqual(first.map((item) => item.hash), second.map((item) => item.hash));
    assert.ok(first.every((item) => item.body.includes('BEGIN:VTIMEZONE')));
    assert.ok(first.every((item) => item.body.includes('TZID:Asia/Shanghai')));
  }],

  ['Agenda：Calendar 入口显示学期前后考试与普通事件，课程仍限教学周且红点与列表一致', async () => {
    const env = createAgendaEnv();
    const pageEnv = loadCalendarPageProbe();
    const semester = baseSemester({ totalWeeks: 3 });
    const courses = [
      makeCourse('c-teach', {
        name: '学期内课程', weekday: 1, weeks: [1, 2, 3, 4]
      })
    ];
    const events = [
      makeEvent('exam-before', Date.UTC(2026, 7, 20, 9, 0), {
        title: '开学前考试', category: 'EXAM'
      }),
      makeEvent('event-before', Date.UTC(2026, 7, 21, 10, 0), { title: '开学前日程' }),
      makeEvent('exam-week4', Date.UTC(2026, 8, 21, 9, 0), {
        title: '考试周考试', category: 'EXAM'
      }),
      makeEvent('event-week4', Date.UTC(2026, 8, 21, 8, 0), {
        title: '考试周日程', category: 'EVENT'
      }),
      makeEvent('exam-after', Date.UTC(2027, 2, 1, 14, 0), {
        title: '学期后考试', category: 'EXAM'
      }),
      makeEvent('event-inside', Date.UTC(2026, 7, 31, 10, 0), { title: '开学日日程' })
    ];
    const index = new env.AgendaIndex(courses, [], events, semester);
    const before = utcDate(2026, 8, 20);
    const beforeEvent = utcDate(2026, 8, 21);
    const inside = utcDate(2026, 8, 31);
    const examWeek = utcDate(2026, 9, 21);
    const after = utcDate(2027, 3, 1);

    // 原 forDate 仍保持学期外空结果（同步/提醒/导出约束）
    assert.deepEqual(index.forDate(before), []);
    assert.deepEqual(index.forDate(examWeek), []);
    assert.deepEqual(index.forDate(after), []);

    assert.deepEqual(index.forCalendarDate(before).map((item) => item.id), ['event:exam-before']);
    assert.deepEqual(index.forCalendarDate(beforeEvent).map((item) => item.id), ['event:event-before']);
    assert.deepEqual(index.forCalendarDate(after).map((item) => item.id), ['event:exam-after']);
    // 同日多场按时间排序，且超出 totalWeeks 的考试周不显示课程
    const week4Items = index.forCalendarDate(examWeek);
    assert.deepEqual(week4Items.map((item) => item.id), [
      'event:event-week4',
      'event:exam-week4'
    ]);
    assert.equal(week4Items.some((item) => item.kind === env.AgendaKind.COURSE), false);
    assert.deepEqual(index.coursesForDate(examWeek), []);
    const insideItems = index.forCalendarDate(inside);
    assert.deepEqual(insideItems.map((item) => item.id), [
      'course:c-teach::1',
      'event:event-inside'
    ]);

    // 真实 CalendarPage 方法：红点与选中日列表一致，普通事件红点保留
    const probe = makeCalendarProbe(pageEnv, {
      semester,
      courses,
      exceptions: [],
      dbEvents: events,
      selectedTime: examWeek.getTime()
    });
    assert.equal(probe.hasExamOn(examWeek), true);
    assert.deepEqual(probe.agenda().map((item) => item.id), [
      'event:event-week4',
      'event:exam-week4'
    ]);
    assert.equal(probe.hasCoursesOn(examWeek), false);
    assert.equal(probe.hasExamOn(beforeEvent), true);
    probe.selectedTime = beforeEvent.getTime();
    assert.deepEqual(probe.agenda().map((item) => item.id), ['event:event-before']);
    assert.equal(probe.hasExamOn(inside), true);
    assert.equal(probe.hasCoursesOn(inside), true);
    probe.selectedTime = inside.getTime();
    assert.deepEqual(probe.agenda().map((item) => item.id), [
      'course:c-teach::1',
      'event:event-inside'
    ]);
  }],

  ['Agenda：同日多场考试与普通事件全部显示，全天优先且按 UTC 业务日期分组', async () => {
    const env = createAgendaEnv();
    const pageEnv = loadCalendarPageProbe();
    const semester = baseSemester({ totalWeeks: 2 });
    const examDay = utcDate(2026, 9, 25);
    const events = [
      makeEvent('exam-b', Date.UTC(2026, 8, 25, 10, 0), { title: '考试B', category: 'EXAM' }),
      makeEvent('event-a', Date.UTC(2026, 8, 25, 8, 30), { title: '普通日程A' }),
      makeEvent('exam-all-day', Date.UTC(2026, 8, 25, 0, 0), {
        title: '全天考试', category: 'EXAM', allDay: true,
        endTime: Date.UTC(2026, 8, 26, 0, 0)
      }),
      makeEvent('exam-a', Date.UTC(2026, 8, 25, 9, 0), { title: '考试A', category: 'EXAM' })
    ];
    const index = new env.AgendaIndex([], [], events, semester);
    assert.deepEqual(index.eventsForDate(examDay).map((event) => event.id), [
      'exam-b', 'event-a', 'exam-all-day', 'exam-a'
    ]);
    assert.deepEqual(index.forCalendarDate(examDay).map((item) => item.id), [
      'event:exam-all-day',
      'event:event-a',
      'event:exam-a',
      'event:exam-b'
    ]);

    const boundary = makeEvent('boundary', Date.UTC(2026, 8, 25, 20, 0), {
      title: '晚间考试', category: 'EXAM'
    });
    const boundaryIndex = new env.AgendaIndex([], [], [boundary], semester);
    assert.deepEqual(boundaryIndex.forCalendarDate(examDay).map((item) => item.id), ['event:boundary']);
    assert.deepEqual(boundaryIndex.forCalendarDate(utcDate(2026, 9, 26)), []);

    const probe = makeCalendarProbe(pageEnv, {
      semester,
      dbEvents: events,
      selectedTime: examDay.getTime()
    });
    assert.equal(probe.hasExamOn(examDay), true);
    assert.equal(probe.agenda().length, 4);
  }],

  ['CalendarPage：同条数更新刷新标记与选中日缓存，日期更换后红点与列表一致', async () => {
    const pageEnv = loadCalendarPageProbe();
    const semester = baseSemester({ totalWeeks: 3 });
    const oldDay = utcDate(2026, 9, 10);
    const newDay = utcDate(2026, 9, 11);
    const source = {
      semester,
      courses: [makeCourse('c1', { name: '课程', weekday: 1, weeks: [1, 2] })],
      exceptions: [],
      events: [makeEvent('old-ev', Date.UTC(2026, 8, 10, 9, 0), { title: '旧日程' })]
    };
    pageEnv.repository.getCurrentSemester = async () => source.semester;
    pageEnv.repository.listCourses = async () => source.courses;
    pageEnv.repository.listExceptions = async () => source.exceptions;
    pageEnv.repository.listEvents = async () => source.events;
    const probe = makeCalendarProbe(pageEnv, { selectedTime: oldDay.getTime() });
    await probe.load();
    assert.deepEqual(probe.agenda().map((item) => item.id), ['event:old-ev']);
    assert.equal(probe.markerRevision, 1);
    assert.ok(pageEnv.source.includes('${this.markerRevision}'));

    // 同条数替换：课程 weekday 变化 + 同一天日程换标题/ID
    source.courses = [makeCourse('c1', { name: '课程', weekday: 2, weeks: [1, 2] })];
    source.events = [makeEvent('new-ev', Date.UTC(2026, 8, 10, 9, 0), { title: '新日程' })];
    await probe.load();
    assert.equal(probe.markerRevision, 2);
    assert.deepEqual(probe.agenda().map((item) => item.id), ['event:new-ev']);
    assert.equal(probe.agenda()[0].title, '新日程');

    // 同条数只更换日期（普通事件）：标记刷新，选中日缓存不串旧数据
    source.events = [makeEvent('new-ev', Date.UTC(2026, 8, 11, 9, 0), { title: '新日程' })];
    await probe.load();
    assert.equal(probe.markerRevision, 3);
    assert.deepEqual(probe.agenda(), []);
    assert.equal(probe.hasExamOn(oldDay), false);
    assert.equal(probe.hasExamOn(newDay), true);
    probe.selectedTime = newDay.getTime();
    assert.deepEqual(probe.agenda().map((item) => item.id), ['event:new-ev']);

    // 标记 key 已用于月视图与周条 ForEach，确保同条数更新时节点重建
    assert.ok((pageEnv.source.match(/\$\{this\.markerRevision\}/g) || []).length >= 3);
  }],

  ['CalendarPage：确认月份保留日号并处理闰年短月跨年，关闭弹窗且不切换模式', async () => {
    const pageEnv = loadCalendarPageProbe();
    const cases = [
      { from: [2026, 0, 31], target: [2026, 1], expected: [2026, 1, 28], mode: 'month' },
      { from: [2028, 0, 31], target: [2028, 1], expected: [2028, 1, 29], mode: 'month' },
      { from: [2026, 2, 31], target: [2026, 3], expected: [2026, 3, 30], mode: 'month' },
      { from: [2026, 11, 15], target: [2027, 0], expected: [2027, 0, 15], mode: 'week' }
    ];
    for (const item of cases) {
      const probe = makeCalendarProbe(pageEnv, {
        selectedTime: Date.UTC(...item.from),
        mode: item.mode,
        monthPickerVisible: true,
        weekStripWidth: 0
      });
      probe.confirmMonthSelection(...item.target);
      assert.equal(probe.selectedTime, Date.UTC(...item.expected));
      assert.equal(probe.monthPickerVisible, false);
      assert.equal(probe.mode, item.mode);
    }

    const cancelProbe = makeCalendarProbe(pageEnv, {
      selectedTime: Date.UTC(2026, 11, 31),
      mode: 'week',
      monthPickerVisible: true,
      weekStripWidth: 0
    });
    cancelProbe.closeMonthPicker();
    assert.equal(cancelProbe.monthPickerVisible, false);
    assert.equal(cancelProbe.selectedTime, Date.UTC(2026, 11, 31));
    assert.equal(cancelProbe.mode, 'week');
  }],

  ['CalendarPage：旧 load 乱序不覆盖新快照，失败/无学期清理旧数据与缓存', async () => {
    const raceEnv = loadCalendarPageProbe();
    const deferredRepo = createDeferredRepository();
    raceEnv.repository.getCurrentSemester = deferredRepo.repository.getCurrentSemester;
    raceEnv.repository.listCourses = deferredRepo.repository.listCourses;
    raceEnv.repository.listExceptions = deferredRepo.repository.listExceptions;
    raceEnv.repository.listEvents = deferredRepo.repository.listEvents;
    const oldSemester = baseSemester({ id: 'old-sem', name: '旧学期' });
    const newSemester = baseSemester({ id: 'new-sem', name: '新学期' });
    const oldCourses = [makeCourse('old-course', { semesterId: 'old-sem' })];
    const newCourses = [makeCourse('new-course', { semesterId: 'new-sem' })];
    const newEvents = [makeEvent('new-event', Date.UTC(2026, 8, 10, 9, 0), { semesterId: 'new-sem' })];
    const probe = makeCalendarProbe(raceEnv, { selectedTime: Date.UTC(2026, 8, 10) });

    const oldLoad = probe.load();
    assert.equal(deferredRepo.calls.semester.length, 1);
    deferredRepo.calls.semester[0].resolve(oldSemester);
    await flushAsync();
    assert.equal(deferredRepo.calls.courses.length, 1);

    const newLoad = probe.load();
    assert.equal(deferredRepo.calls.semester.length, 2);
    deferredRepo.calls.semester[1].resolve(newSemester);
    await flushAsync();
    assert.equal(deferredRepo.calls.courses.length, 2);
    deferredRepo.calls.courses[1].resolve(newCourses);
    await flushAsync();
    assert.equal(deferredRepo.calls.exceptions.length, 1);
    deferredRepo.calls.exceptions[0].resolve([]);
    await flushAsync();
    assert.equal(deferredRepo.calls.events.length, 1);
    deferredRepo.calls.events[0].resolve(newEvents);
    await newLoad;
    assert.equal(probe.semester, newSemester);
    assert.equal(probe.courses, newCourses);
    assert.deepEqual(probe.dbEvents, newEvents);
    assert.deepEqual(probe.agenda().map((item) => item.id), ['event:new-event']);
    const markerAfterNew = probe.markerRevision;

    // 旧请求现在才拿到 listCourses 结果，不能再改写新快照，也不再继续请求后续数据
    deferredRepo.calls.courses[0].resolve(oldCourses);
    await oldLoad;
    assert.equal(probe.semester, newSemester);
    assert.equal(probe.courses, newCourses);
    assert.equal(probe.markerRevision, markerAfterNew);
    assert.equal(deferredRepo.calls.exceptions.length, 1);
    assert.equal(deferredRepo.calls.events.length, 1);
    assert.deepEqual(probe.agenda().map((item) => item.id), ['event:new-event']);

    // 无学期 / 失败：清空旧学期、课程、例外、日程与选中日缓存
    const clearEnv = loadCalendarPageProbe();
    const staleSemester = baseSemester();
    const staleCourses = [makeCourse('stale-course')];
    const staleExceptions = [makeException('stale-exc', 'stale-course', 1, 'CANCEL')];
    const staleEvents = [makeEvent('stale-event', Date.UTC(2026, 8, 10, 9, 0))];
    const clearProbe = makeCalendarProbe(clearEnv, {
      semester: staleSemester,
      courses: staleCourses,
      exceptions: staleExceptions,
      dbEvents: staleEvents,
      selectedTime: Date.UTC(2026, 8, 10)
    });
    assert.deepEqual(clearProbe.agenda().map((item) => item.id), ['event:stale-event']);
    assert.notEqual(clearProbe.selectedAgendaIndex, null);
    clearEnv.repository.getCurrentSemester = async () => null;
    await clearProbe.load();
    assert.equal(clearProbe.semester, null);
    assert.deepEqual(clearProbe.courses, []);
    assert.deepEqual(clearProbe.exceptions, []);
    assert.deepEqual(clearProbe.dbEvents, []);
    assert.equal(clearProbe.selectedAgendaIndex, null);
    assert.equal(clearProbe.selectedAgendaTime, 0);
    assert.deepEqual(clearProbe.selectedAgendaItems, []);
    assert.deepEqual(clearProbe.agenda(), []);

    // 重新种入旧数据后制造失败，失败也不能留下旧学期或旧日程
    Object.assign(clearProbe, {
      semester: staleSemester,
      courses: staleCourses,
      exceptions: staleExceptions,
      dbEvents: staleEvents,
      agendaIndex: null,
      selectedAgendaIndex: null,
      selectedAgendaTime: 0,
      selectedAgendaItems: []
    });
    assert.equal(clearProbe.hasExamOn(utcDate(2026, 9, 10)), true);
    clearEnv.repository.getCurrentSemester = async () => staleSemester;
    clearEnv.repository.listCourses = async () => staleCourses;
    clearEnv.repository.listExceptions = async () => staleExceptions;
    clearEnv.repository.listEvents = async () => { throw new Error('读取日程失败'); };
    await clearProbe.load();
    assert.equal(clearProbe.semester, null);
    assert.deepEqual(clearProbe.courses, []);
    assert.deepEqual(clearProbe.exceptions, []);
    assert.deepEqual(clearProbe.dbEvents, []);
    assert.deepEqual(clearProbe.agenda(), []);
    assert.equal(clearProbe.hasExamOn(utcDate(2026, 9, 10)), false);
  }]
];

module.exports = { tests };

if (require.main === module) {
  const timeoutMs = Number(process.env.OFFLINE_TEST_TIMEOUT_MS || 5000);
  (async () => {
    const filters = process.argv.slice(2);
    const selected = filters.length === 0
      ? tests
      : tests.filter(([name]) => filters.some((filter) => name.includes(filter)));
    let failed = 0;
    for (const [name, run] of selected) {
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
        console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 4).join('\n      ') : error}`);
      } finally {
        clearTimeout(timer);
      }
    }
    console.log(`\n${selected.length - failed} passed, ${failed} failed`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  })();
}
