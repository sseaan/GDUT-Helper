'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const os = require('node:os');
const { createLoader } = require('./harness.cjs');

const DAY_MS = 86400000;
const HOUR_MS = 3600000;
const MINUTE_MS = 60000;
const SEMESTER_START_MS = Date.UTC(2026, 7, 31);
const TOTAL_WEEKS = 20;
const BENCH_DAYS = TOTAL_WEEKS * 7;
const ROOM_COUNT = 100;
const OCCUPANCY_COUNT = 1000;

function positiveInt(name, fallback, min) {
  const raw = process.env[name];
  if (raw === undefined || raw === '') {
    return fallback;
  }
  const value = Number(raw);
  assert.ok(Number.isInteger(value) && value >= min, `${name} 必须是 >= ${min} 的整数`);
  return value;
}

function buildAgendaDataset() {
  const semester = {
    id: 'perf-sem',
    name: '2026秋',
    startDate: '2026-08-31',
    totalWeeks: TOTAL_WEEKS,
    termCode: '202601',
    isCurrent: true,
    createdAt: 1,
    updatedAt: 1
  };
  const courses = [];
  for (let i = 0; i < 100; i++) {
    const weeks = [];
    for (let week = 1; week <= TOTAL_WEEKS; week++) {
      if ((week + i) % 3 !== 0) {
        weeks.push(week);
      }
    }
    const startPeriod = 1 + ((i * 2) % 10);
    courses.push({
      id: `course-${i}`,
      semesterId: semester.id,
      name: `课程${i}`,
      teacher: `教师${i % 12}`,
      room: `R${100 + i}`,
      weekday: (i % 5) + 1,
      startPeriod,
      endPeriod: Math.min(12, startPeriod + 1),
      weeks,
      colorKey: i % 6,
      content: '',
      note: '',
      source: 'MANUAL',
      createdAt: 1,
      updatedAt: 1
    });
  }
  const exceptions = [];
  for (let i = 0; i < 100; i++) {
    const reschedule = i % 2 === 1;
    const newStart = 1 + ((i * 2) % 10);
    exceptions.push({
      id: `exc-${i}`,
      courseId: `course-${i}`,
      week: (i % TOTAL_WEEKS) + 1,
      type: reschedule ? 'RESCHEDULE' : 'CANCEL',
      newWeekday: reschedule ? ((i * 3) % 7) + 1 : 0,
      newStartPeriod: reschedule ? newStart : 0,
      newEndPeriod: reschedule ? Math.min(12, newStart + 1) : 0,
      newRoom: reschedule ? `R${500 + i}` : '',
      note: '',
      source: 'MANUAL',
      createdAt: 1,
      updatedAt: 1
    });
  }
  const events = [];
  for (let i = 0; i < 2000; i++) {
    // 200 个日期中有 140 个教学日，前后各 30 天含考试/日程。
    const dayOffset = ((i * 97 + 13) % (BENCH_DAYS + 60)) - 30;
    const startTime = SEMESTER_START_MS + dayOffset * DAY_MS +
      8 * HOUR_MS + (i % 12) * 5 * MINUTE_MS;
    events.push({
      id: `event-${i}`,
      semesterId: semester.id,
      title: `${i % 7 === 0 ? '考试' : '日程'}${i}`,
      startTime,
      endTime: startTime + (i % 3 === 0 ? 120 : 60) * MINUTE_MS,
      allDay: i % 11 === 0,
      location: `A${100 + (i % 20)}`,
      note: '',
      category: i % 7 === 0 ? 'EXAM' : 'EVENT',
      source: 'MANUAL',
      externalId: '',
      createdAt: 1,
      updatedAt: 1
    });
  }
  const dates = [];
  for (let day = 0; day < BENCH_DAYS; day++) {
    dates.push(new Date(SEMESTER_START_MS + day * DAY_MS));
  }
  return { semester, courses, exceptions, events, dates };
}

function buildClassroomDataset(models) {
  const types = [
    models.OccupancyType.COURSE,
    models.OccupancyType.BORROWED,
    models.OccupancyType.LOCKED,
    models.OccupancyType.EXAM,
    models.OccupancyType.OTHER
  ];
  const rooms = [];
  for (let i = 0; i < ROOM_COUNT; i++) {
    rooms.push(`room-${String(i).padStart(3, '0')}`);
  }
  const items = [];
  for (let i = 0; i < OCCUPANCY_COUNT; i++) {
    const roomIndex = Math.floor(i / 10);
    const start = ((i * 7) % 12) + 1;
    const periods = [];
    for (let step = 0; step < (i % 3) + 1 && start + step <= 12; step++) {
      periods.push(start + step);
    }
    items.push({
      id: `occ-${i}`,
      roomCode: rooms[roomIndex],
      roomName: `教室${roomIndex}`,
      periods,
      periodCode: '',
      courseName: i % 4 === 0 ? `课程${i}` : '',
      teacher: i % 4 === 0 ? `教师${i % 9}` : '',
      className: '',
      note: i % 5 === 0 ? `备注${i}` : '',
      type: types[i % types.length],
      count: 1 + (i % 3)
    });
  }
  return { rooms, items };
}

function loadRealSources() {
  const loader = createLoader();
  return {
    agenda: loader.load('domain/agenda/AgendaEngine'),
    classroom: loader.load('services/jwcwx/ClassroomOccupancyIndex'),
    models: loader.load('services/jwcwx/JwcwxModels')
  };
}

function assertSorted(items) {
  for (let i = 1; i < items.length; i++) {
    const previous = items[i - 1];
    const current = items[i];
    if (previous.allDay !== current.allDay) {
      assert.equal(previous.allDay, true, '全天日程应排在非全天之前');
    } else {
      assert.ok(previous.startTime <= current.startTime, '同日日程应按开始时间升序');
    }
  }
}

function agendaDigest(counts) {
  let total = 0;
  let weighted = 0;
  for (let i = 0; i < counts.length; i++) {
    total += counts[i];
    weighted += counts[i] * (i + 1);
  }
  return `${total}:${weighted}`;
}

function verifyAgenda(env, data) {
  assert.equal(data.courses.length, 100);
  assert.equal(data.exceptions.length, 100);
  assert.equal(data.events.length, 2000);
  assert.equal(data.dates.length, 140);
  const index = new env.agenda.AgendaIndex(
    data.courses, data.exceptions, data.events, data.semester);
  const counts = [];
  let courseDays = 0;
  for (let day = 0; day < data.dates.length; day++) {
    const date = data.dates[day];
    const calendarItems = index.forCalendarDate(date);
    assert.deepEqual(calendarItems, index.forDate(date),
      `校内第 ${day + 1} 天 forCalendarDate 应与 forDate 等价`);
    assertSorted(calendarItems);
    counts.push(calendarItems.length);
    if (calendarItems.some((item) => item.kind === env.agenda.AgendaKind.COURSE)) {
      courseDays++;
    }
  }
  assert.ok(courseDays > 0, '校内样本应包含课程');
  assert.ok(counts.some((count) => count > 0), '校内样本应包含日程');
  const digest = agendaDigest(counts);

  const outsideExamDays = new Map();
  for (const event of data.events) {
    const start = new Date(event.startTime);
    const utcDay = Date.UTC(start.getUTCFullYear(), start.getUTCMonth(), start.getUTCDate());
    const dayOffset = Math.round((utcDay - SEMESTER_START_MS) / DAY_MS);
    if (event.category === 'EXAM' && (dayOffset < 0 || dayOffset >= data.dates.length)) {
      outsideExamDays.set(dayOffset, event);
    }
  }
  const before = [...outsideExamDays.keys()].filter((offset) => offset < 0).sort((a, b) => a - b)[0];
  const after = [...outsideExamDays.keys()]
    .filter((offset) => offset >= data.dates.length).sort((a, b) => a - b)[0];
  assert.notEqual(before, undefined, '样本应含开学前考试');
  assert.notEqual(after, undefined, '样本应含教学周结束后考试');
  for (const offset of [before, after]) {
    const date = new Date(SEMESTER_START_MS + offset * DAY_MS);
    assert.deepEqual(index.forDate(date), [], 'forDate 保持学期外空结果');
    const calendarItems = index.forCalendarDate(date);
    assert.ok(calendarItems.length > 0, '学期外考试应按业务日显示');
    assert.equal(calendarItems.some((item) => item.kind === env.agenda.AgendaKind.COURSE), false);
    assert.equal(calendarItems.some((item) => item.kind === env.agenda.AgendaKind.EXAM), true);
    assert.equal(calendarItems.length, index.eventsForDate(date).length);
    assertSorted(calendarItems);
  }
  return { digest };
}

function runAgendaSample(env, data) {
  const started = process.hrtime.bigint();
  const index = new env.agenda.AgendaIndex(
    data.courses, data.exceptions, data.events, data.semester);
  const counts = [];
  for (const date of data.dates) {
    counts.push(index.forCalendarDate(date).length);
  }
  const elapsedMs = Number(process.hrtime.bigint() - started) / 1e6;
  return { elapsedMs, digest: agendaDigest(counts) };
}

function classroomChecksum(index, data) {
  let checksum = 0;
  for (const room of data.rooms) {
    const items = index.itemsForRoom(room);
    checksum += items.length;
    const free = index.freePeriods(room);
    checksum += free.length + index.freePeriodCount(room);
    checksum += index.freePeriodText(room).length + index.summary(room).length;
    checksum += index.isAllFree(room) ? 1 : 0;
    for (let period = 1; period <= 12; period++) {
      const occupied = index.isOccupied(room, period);
      checksum += (occupied ? 1 : 0) + (index.isFree(room, period) ? 1 : 0);
      checksum += index.occupancyAt(room, period) === null ? 0 : 1;
      checksum += index.colorAt(room, period).length;
      checksum += free.length + items.length;
    }
  }
  return checksum;
}

function verifyClassroom(env, data) {
  assert.equal(data.rooms.length, ROOM_COUNT);
  assert.equal(data.items.length, OCCUPANCY_COUNT);
  const Index = env.classroom.ClassroomOccupancyIndex;
  const index = Index.build(data.items);
  for (const room of data.rooms) {
    const items = index.itemsForRoom(room);
    assert.equal(items.length, 10);
    const free = index.freePeriods(room);
    assert.equal(index.freePeriodCount(room), free.length);
    assert.equal(index.isAllFree(room), free.length === 12);
    assert.ok(index.freePeriodText(room).length > 0);
    assert.ok(index.summary(room).length > 0);
    for (let period = 1; period <= 12; period++) {
      const occupied = index.isOccupied(room, period);
      assert.equal(index.isFree(room, period), !occupied);
      const first = index.occupancyAt(room, period);
      if (occupied) {
        assert.notEqual(first, null);
      } else {
        assert.equal(first, null);
      }
      assert.ok(index.colorAt(room, period).startsWith('#'));
    }
  }
  assert.deepEqual(index.itemsForRoom('missing-room'), []);
  assert.equal(index.freePeriodText('missing-room'), '1-12');
  assert.equal(index.isAllFree('missing-room'), true);
  return { digest: `${classroomChecksum(index, data)}:${data.rooms.length}:${data.items.length}` };
}

function runClassroomSample(env, data) {
  const Index = env.classroom.ClassroomOccupancyIndex;
  const started = process.hrtime.bigint();
  const index = Index.build(data.items);
  const checksum = classroomChecksum(index, data);
  const elapsedMs = Number(process.hrtime.bigint() - started) / 1e6;
  return { elapsedMs, digest: `${checksum}:${data.rooms.length}:${data.items.length}` };
}

function percentile(sorted, fraction) {
  if (sorted.length === 1) {
    return sorted[0];
  }
  const position = (sorted.length - 1) * fraction;
  const base = Math.floor(position);
  const rest = position - base;
  const next = sorted[Math.min(base + 1, sorted.length - 1)];
  return sorted[base] + (next - sorted[base]) * rest;
}

function summarize(times) {
  const sorted = times.slice().sort((a, b) => a - b);
  assert.equal(sorted.length, times.length);
  assert.ok(times.every((value) => Number.isFinite(value) && value >= 0));
  return {
    median: percentile(sorted, 0.5),
    p95: percentile(sorted, 0.95),
    min: sorted[0],
    max: sorted[sorted.length - 1]
  };
}

function measure(label, warmup, sampleCount, sample, expectedDigest) {
  for (let i = 0; i < warmup; i++) {
    const result = sample();
    assert.equal(result.digest, expectedDigest, `${label} 预热结果不一致`);
  }
  const times = [];
  for (let i = 0; i < sampleCount; i++) {
    const result = sample();
    assert.equal(result.digest, expectedDigest, `${label} 第 ${i + 1} 次结果不一致`);
    times.push(result.elapsedMs);
  }
  const stats = summarize(times);
  console.log(`${label}: median=${stats.median.toFixed(3)} ms, p95=${stats.p95.toFixed(3)} ms ` +
    `(min=${stats.min.toFixed(3)}, max=${stats.max.toFixed(3)})`);
  return stats;
}

function run() {
  const warmup = positiveInt('PERF_WARMUP', 5, 0);
  const sampleCount = positiveInt('PERF_SAMPLES', 25, 1);
  const env = loadRealSources();
  const agendaData = buildAgendaDataset();
  const agendaExpected = verifyAgenda(env, agendaData);
  const classroomData = buildClassroomDataset(env.models);
  const classroomExpected = verifyClassroom(env, classroomData);

  console.log('离线主机微基准（真实 ArkTS 源码经 harness 转译；非设备帧耗时，不以时间阈值判定通过）');
  console.log(`Node ${process.version} | TZ=${process.env.TZ} | ${process.platform} ${process.arch} | ` +
    `${(os.cpus()[0] && os.cpus()[0].model) || 'unknown CPU'}`);
  console.log(`warmup=${warmup}, samples=${sampleCount}; median=P50, p95=线性插值；每轮均含建索引`);
  console.log('结果断言：校内 140 天 forCalendarDate 与 forDate 深比较一致；学期外前后考试可见且无课程；' +
    '100 教室 × 10 条占用索引不变量与重复采样摘要一致');
  measure('AgendaIndex.forCalendarDate 140天（100课/100例外/2000事件，含建索引）',
    warmup, sampleCount, () => runAgendaSample(env, agendaData), agendaExpected.digest);
  measure('ClassroomOccupancyIndex 查询（100教室/1000占用，含建索引）',
    warmup, sampleCount, () => runClassroomSample(env, classroomData), classroomExpected.digest);
  console.log('断言全部通过（无耗时阈值）');
}

if (require.main === module) {
  try {
    run();
  } catch (error) {
    console.error(error && error.stack ? error.stack : error);
    process.exitCode = 1;
  }
}

module.exports = { buildAgendaDataset, run };
