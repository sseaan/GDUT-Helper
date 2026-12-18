import {
  Course,
  CourseException,
  ExpandedCourse,
  Period,
  Semester,
  weekdayLabel
} from '../../domain/model/TimetableModels';
import { DEFAULT_PERIOD_TIMES } from '../../domain/model/Periods';
import {
  buildExceptionMap,
  dateForWeekDay,
  expandWeekWithExceptionMap,
  isoDate,
  parseIsoDate
} from '../../domain/timetable/TimetableEngine';
import {
  WORK_STUDY_DEFAULT_COURSE_TITLE,
  WORK_STUDY_DEFAULT_EVALUATION,
  WORK_STUDY_GATE_EPSILON,
  WORK_STUDY_SHIFT_ID_PREFIX,
  WorkStudyBrief,
  WorkStudyCompareResult,
  WorkStudyDelta,
  WorkStudyJobApplication,
  WorkStudyMonthSummary,
  WorkStudyShift,
  WorkStudySnapshot,
  WorkStudySubmitEntry,
  WorkStudySyncPlan,
  WorkStudyTimesheetItem,
  emptyMonthSummary
} from './WorkStudyModels';

function pad2(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

function compareText(a: string, b: string): number {
  if (a < b) {
    return -1;
  }
  if (a > b) {
    return 1;
  }
  return 0;
}

export function isIsoDate(value: string): boolean {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    return false;
  }
  return isoDate(parseIsoDate(value)) === value;
}

export function isValidMonth(value: string): boolean {
  if (typeof value !== 'string' || !/^\d{4}-(0[1-9]|1[0-2])$/.test(value)) {
    return false;
  }
  return true;
}

/** Local business month (`YYYY-MM`) for a JS Date. */
export function monthOfLocal(date: Date = new Date()): string {
  return `${date.getFullYear()}-${pad2(date.getMonth() + 1)}`;
}

/** Local business date (`YYYY-MM-DD`) for a JS Date. */
export function todayIsoLocal(now: Date = new Date()): string {
  return `${now.getFullYear()}-${pad2(now.getMonth() + 1)}-${pad2(now.getDate())}`;
}

export function shiftMonth(month: string, delta: number): string {
  if (!isValidMonth(month)) {
    return monthOfLocal();
  }
  const year: number = Number.parseInt(month.substring(0, 4), 10);
  const monthIndex: number = Number.parseInt(month.substring(5, 7), 10) - 1;
  const target: Date = new Date(Date.UTC(year, monthIndex + delta, 1));
  return `${target.getUTCFullYear()}-${pad2(target.getUTCMonth() + 1)}`;
}

export function monthLabel(month: string): string {
  if (!isValidMonth(month)) {
    return month;
  }
  return `${month.substring(0, 4)}年${Number.parseInt(month.substring(5, 7), 10)}月`;
}

function parseTimeMinutes(value: string): number {
  if (typeof value !== 'string') {
    return -1;
  }
  const match: RegExpExecArray | null = /^(\d{1,2}):(\d{2})$/.exec(value.trim());
  if (match === null) {
    return -1;
  }
  const hours: number = Number.parseInt(match[1], 10);
  const minutes: number = Number.parseInt(match[2], 10);
  if (hours < 0 || hours > 23 || minutes < 0 || minutes > 59) {
    return -1;
  }
  return hours * 60 + minutes;
}

export function formatMinutes(minutes: number): string {
  const safe: number = Math.max(0, Math.min(23 * 60 + 59, Math.round(minutes)));
  return `${pad2(Math.floor(safe / 60))}:${pad2(safe % 60)}`;
}

function periodMinutes(snapshot: WorkStudySnapshot, periodIndex: number, isEnd: boolean): number {
  if (periodIndex < 1) {
    return -1;
  }
  const periods: Period[] = snapshot.periods === undefined ? [] : snapshot.periods;
  for (const period of periods) {
    if (period.index === periodIndex) {
      const parsed: number = parseTimeMinutes(isEnd ? period.endTime : period.startTime);
      if (parsed >= 0) {
        return parsed;
      }
    }
  }
  const fallbackIndex: number = periodIndex - 1;
  if (fallbackIndex >= 0 && fallbackIndex < DEFAULT_PERIOD_TIMES.length) {
    return parseTimeMinutes(isEnd ? DEFAULT_PERIOD_TIMES[fallbackIndex][1]
      : DEFAULT_PERIOD_TIMES[fallbackIndex][0]);
  }
  return -1;
}

/**
 * Shift courses are manual timetable entries whose id starts with `shift:` or
 * whose name contains the shift keyword (default 排班). Imported/XLSX courses
 * are never treated as shifts.
 */
export function isShiftCourse(
  course: Course,
  courseTitle: string = WORK_STUDY_DEFAULT_COURSE_TITLE
): boolean {
  if (course === null || course === undefined) {
    return false;
  }
  const source: string = typeof course.source === 'string'
    ? course.source.trim().toUpperCase() : '';
  if (source.length > 0 && source !== 'MANUAL') {
    return false;
  }
  const id: string = typeof course.id === 'string' ? course.id.trim() : '';
  if (id.startsWith(WORK_STUDY_SHIFT_ID_PREFIX)) {
    return true;
  }
  const title: string = courseTitle.trim().length > 0
    ? courseTitle.trim() : WORK_STUDY_DEFAULT_COURSE_TITLE;
  const name: string = typeof course.name === 'string' ? course.name : '';
  return name.includes(title);
}

function shiftKeyword(courseTitle: string): string {
  return typeof courseTitle === 'string' && courseTitle.trim().length > 0
    ? courseTitle.trim() : WORK_STUDY_DEFAULT_COURSE_TITLE;
}

function slotValid(weekday: number, startPeriod: number, endPeriod: number): boolean {
  return Number.isInteger(weekday) && weekday >= 1 && weekday <= 7 &&
    Number.isInteger(startPeriod) && Number.isInteger(endPeriod) &&
    startPeriod >= 1 && startPeriod <= 12 &&
    endPeriod >= 1 && endPeriod <= 12 &&
    endPeriod >= startPeriod;
}

function makeShift(
  snapshot: WorkStudySnapshot,
  course: Course,
  item: ExpandedCourse,
  week: number,
  date: string
): WorkStudyShift | null {
  if (!slotValid(item.weekday, item.startPeriod, item.endPeriod)) {
    return null;
  }
  const startMinutes: number = periodMinutes(snapshot, item.startPeriod, false);
  const endMinutes: number = periodMinutes(snapshot, item.endPeriod, true);
  if (startMinutes < 0 || endMinutes < 0 || endMinutes <= startMinutes) {
    return null;
  }
  const periodCount: number = item.endPeriod - item.startPeriod + 1;
  const name: string = item.name.trim().length > 0 ? item.name.trim() : course.name;
  return {
    courseId: course.id,
    courseName: name,
    date: date,
    week: week,
    weekday: item.weekday,
    startPeriod: item.startPeriod,
    endPeriod: item.endPeriod,
    periodCount: periodCount,
    startTime: formatMinutes(startMinutes),
    endTime: formatMinutes(endMinutes),
    startMinutes: startMinutes,
    endMinutes: endMinutes,
    hours: (endMinutes - startMinutes) / 60,
    room: item.room,
    teacher: item.teacher,
    exceptionType: item.exceptionType,
    note: item.note,
    worked: false
  };
}

function sortShifts(shifts: WorkStudyShift[]): void {
  shifts.sort((a: WorkStudyShift, b: WorkStudyShift): number => {
    const dateOrder: number = compareText(a.date, b.date);
    if (dateOrder !== 0) {
      return dateOrder;
    }
    if (a.startMinutes !== b.startMinutes) {
      return a.startMinutes - b.startMinutes;
    }
    if (a.endMinutes !== b.endMinutes) {
      return a.endMinutes - b.endMinutes;
    }
    const nameOrder: number = compareText(a.courseName, b.courseName);
    if (nameOrder !== 0) {
      return nameOrder;
    }
    return compareText(a.courseId, b.courseId);
  });
}

function collectShiftOccurrences(
  snapshot: WorkStudySnapshot,
  monthFilter: string,
  courseTitle: string
): WorkStudyShift[] {
  const result: WorkStudyShift[] = [];
  if (snapshot === null || snapshot === undefined || snapshot.semester === null ||
    snapshot.semester === undefined) {
    return result;
  }
  const semester: Semester = snapshot.semester;
  const startDate: string = typeof semester.startDate === 'string' ? semester.startDate.trim() : '';
  if (!isIsoDate(startDate)) {
    return result;
  }
  const totalWeeks: number = Number.isInteger(semester.totalWeeks) && semester.totalWeeks > 0
    ? Math.min(semester.totalWeeks, 60) : 0;
  if (totalWeeks === 0) {
    return result;
  }
  const courses: Course[] = snapshot.courses === undefined ? [] : snapshot.courses;
  const exceptions: CourseException[] =
    snapshot.exceptions === undefined ? [] : snapshot.exceptions;
  if (courses.length === 0) {
    return result;
  }
  const courseMap: Map<string, Course> = new Map<string, Course>();
  for (const course of courses) {
    courseMap.set(course.id, course);
  }
  const exceptionMap = buildExceptionMap(exceptions);
  const keyword: string = shiftKeyword(courseTitle);
  for (let week: number = 1; week <= totalWeeks; week++) {
    const expanded: ExpandedCourse[] =
      expandWeekWithExceptionMap(courses, exceptionMap, week);
    for (const item of expanded) {
      const course: Course | undefined = courseMap.get(item.courseId);
      if (course === undefined || !isShiftCourse(course, keyword)) {
        continue;
      }
      if (!slotValid(item.weekday, item.startPeriod, item.endPeriod)) {
        continue;
      }
      const date: string = isoDate(dateForWeekDay(startDate, week, item.weekday));
      if (monthFilter.length > 0 && !date.startsWith(`${monthFilter}-`)) {
        continue;
      }
      const shift: WorkStudyShift | null = makeShift(snapshot, course, item, week, date);
      if (shift !== null) {
        result.push(shift);
      }
    }
  }
  sortShifts(result);
  return result;
}

/** All non-cancelled shift occurrences inside one local month. */
export function occurrencesForMonth(
  snapshot: WorkStudySnapshot,
  month: string,
  courseTitle: string = WORK_STUDY_DEFAULT_COURSE_TITLE
): WorkStudyShift[] {
  if (!isValidMonth(month)) {
    return [];
  }
  return collectShiftOccurrences(snapshot, month, courseTitle);
}

function localDateTimeMs(date: string, minutes: number): number {
  const parts: string[] = date.split('-');
  if (parts.length !== 3) {
    return 0;
  }
  const year: number = Number.parseInt(parts[0], 10);
  const month: number = Number.parseInt(parts[1], 10);
  const day: number = Number.parseInt(parts[2], 10);
  const hours: number = Math.floor(minutes / 60);
  const minute: number = minutes % 60;
  return new Date(year, month - 1, day, hours, minute, 0, 0).getTime();
}

export function isShiftWorked(shift: WorkStudyShift, now: Date = new Date()): boolean {
  return localDateTimeMs(shift.date, shift.endMinutes) <= now.getTime();
}

export function shiftBillableHours(
  shift: WorkStudyShift,
  onePeriodOneHour: boolean = false
): number {
  return onePeriodOneHour ? shift.periodCount : shift.hours;
}

/**
 * Monthly hours/wage summary. Only current-semester shift courses are counted;
 * a shift is "worked" once its local end time is <= now.
 */
export function summarizeMonth(
  snapshot: WorkStudySnapshot,
  month: string,
  hourlyWage: number,
  courseTitle: string = WORK_STUDY_DEFAULT_COURSE_TITLE,
  onePeriodOneHour: boolean = false,
  now: Date = new Date()
): WorkStudyMonthSummary {
  const rate: number = typeof hourlyWage === 'number' && Number.isFinite(hourlyWage) &&
    hourlyWage >= 0 ? hourlyWage : 0;
  if (!isValidMonth(month)) {
    return emptyMonthSummary(month, rate);
  }
  const shifts: WorkStudyShift[] = occurrencesForMonth(snapshot, month, courseTitle);
  if (shifts.length === 0) {
    return emptyMonthSummary(month, rate);
  }
  let totalHours: number = 0;
  let workedHours: number = 0;
  const resolved: WorkStudyShift[] = [];
  for (const shift of shifts) {
    const hours: number = shiftBillableHours(shift, onePeriodOneHour);
    const worked: boolean = isShiftWorked(shift, now);
    const copy: WorkStudyShift = {
      courseId: shift.courseId,
      courseName: shift.courseName,
      date: shift.date,
      week: shift.week,
      weekday: shift.weekday,
      startPeriod: shift.startPeriod,
      endPeriod: shift.endPeriod,
      periodCount: shift.periodCount,
      startTime: shift.startTime,
      endTime: shift.endTime,
      startMinutes: shift.startMinutes,
      endMinutes: shift.endMinutes,
      hours: shift.hours,
      room: shift.room,
      teacher: shift.teacher,
      exceptionType: shift.exceptionType,
      note: shift.note,
      worked: worked
    };
    resolved.push(copy);
    totalHours += hours;
    if (worked) {
      workedHours += hours;
    }
  }
  return {
    month: month,
    hourlyWage: rate,
    workedHours: workedHours,
    workedWage: workedHours * rate,
    totalHours: totalHours,
    estimatedWage: totalHours * rate,
    shifts: resolved
  };
}

interface ShiftDayGroup {
  date: string;
  shifts: WorkStudyShift[];
}

/**
 * Builds date-grouped submission entries from a monthly summary.
 * Days already present in `existingDates` are skipped entirely.
 */
export function planFromLocalShifts(
  summary: WorkStudyMonthSummary,
  existingDates: string[],
  evaluation: string = WORK_STUDY_DEFAULT_EVALUATION,
  onePeriodOneHour: boolean = false,
  onlyWorked: boolean = false,
  maxDate: string | null = null
): WorkStudySubmitEntry[] {
  const existing: Set<string> = new Set<string>();
  if (Array.isArray(existingDates)) {
    for (const date of existingDates) {
      if (typeof date === 'string' && date.length > 0) {
        existing.add(date);
      }
    }
  }
  const cutoff: string = typeof maxDate === 'string' && maxDate.length > 0 ? maxDate : '';
  const groups: Map<string, ShiftDayGroup> = new Map<string, ShiftDayGroup>();
  const shifts: WorkStudyShift[] = summary === null || summary === undefined ||
    !Array.isArray(summary.shifts) ? [] : summary.shifts;
  for (const shift of shifts) {
    if (cutoff.length > 0 && shift.date > cutoff) {
      continue;
    }
    if (onlyWorked && shift.worked !== true) {
      continue;
    }
    if (existing.has(shift.date)) {
      continue;
    }
    let group: ShiftDayGroup | undefined = groups.get(shift.date);
    if (group === undefined) {
      group = { date: shift.date, shifts: [] };
      groups.set(shift.date, group);
    }
    group.shifts.push(shift);
  }
  const dates: string[] = new Array<string>();
  groups.forEach((_value: ShiftDayGroup, key: string) => {
    dates.push(key);
  });
  dates.sort((a: string, b: string) => compareText(a, b));
  const evalValue: string = typeof evaluation === 'string' && evaluation.trim().length > 0
    ? evaluation.trim() : WORK_STUDY_DEFAULT_EVALUATION;
  const result: WorkStudySubmitEntry[] = [];
  for (const date of dates) {
    const group: ShiftDayGroup | undefined = groups.get(date);
    if (group === undefined) {
      continue;
    }
    group.shifts.sort((a: WorkStudyShift, b: WorkStudyShift): number => {
      if (a.startMinutes !== b.startMinutes) {
        return a.startMinutes - b.startMinutes;
      }
      if (a.endMinutes !== b.endMinutes) {
        return a.endMinutes - b.endMinutes;
      }
      return compareText(a.courseId, b.courseId);
    });
    const sequences: string[] = [];
    let totalMinutes: number = 0;
    let previousEnd: number = 0;
    for (const shift of group.shifts) {
      let startMinutes: number = shift.startMinutes;
      let endMinutes: number = shift.endMinutes;
      if (onePeriodOneHour) {
        const actual: number = Math.max(0, shift.endMinutes - shift.startMinutes);
        const target: number = Math.max(0, shift.periodCount) * 60;
        const extra: number = Math.max(0, target - actual);
        const front: number = Math.floor(extra / 2);
        const back: number = extra - front;
        startMinutes = shift.startMinutes - front;
        endMinutes = shift.endMinutes + back;
        if (startMinutes < previousEnd) {
          startMinutes = previousEnd;
        }
        if (startMinutes < 0) {
          startMinutes = 0;
        }
        if (endMinutes > 23 * 60 + 59) {
          endMinutes = 23 * 60 + 59;
        }
        if (endMinutes < startMinutes) {
          endMinutes = startMinutes;
        }
        previousEnd = endMinutes;
      }
      sequences.push(`${formatMinutes(startMinutes)} - ${formatMinutes(endMinutes)}`);
      totalMinutes += Math.max(0, endMinutes - startMinutes);
    }
    result.push({
      workDate: date,
      timeSequence: sequences,
      evaluation: evalValue,
      workingHours: totalMinutes / 60
    });
  }
  return result;
}

function dateCounts(
  snapshot: WorkStudySnapshot,
  courseTitle: string
): Map<string, number> {
  const counts: Map<string, number> = new Map<string, number>();
  const shifts: WorkStudyShift[] = collectShiftOccurrences(snapshot, '', courseTitle);
  for (const shift of shifts) {
    const current: number | undefined = counts.get(shift.date);
    counts.set(shift.date, current === undefined ? 1 : current + 1);
  }
  return counts;
}

/**
 * Compares two snapshots' shift dates. Switching semesters (or a missing
 * semester on either side) yields an empty delta to avoid mass deletions.
 */
export function diffLocalShiftSnapshots(
  before: WorkStudySnapshot,
  after: WorkStudySnapshot,
  courseTitle: string = WORK_STUDY_DEFAULT_COURSE_TITLE
): WorkStudyDelta {
  const empty: WorkStudyDelta = { addedDates: [], emptiedDates: [] };
  if (before === null || before === undefined || after === null || after === undefined) {
    return empty;
  }
  if (before.semester === null || before.semester === undefined ||
    after.semester === null || after.semester === undefined) {
    return empty;
  }
  if (before.semester.id !== after.semester.id) {
    return empty;
  }
  const beforeCounts: Map<string, number> = dateCounts(before, courseTitle);
  const afterCounts: Map<string, number> = dateCounts(after, courseTitle);
  const allDates: Set<string> = new Set<string>();
  beforeCounts.forEach((_value: number, key: string) => allDates.add(key));
  afterCounts.forEach((_value: number, key: string) => allDates.add(key));
  const addedDates: string[] = [];
  const emptiedDates: string[] = [];
  allDates.forEach((date: string) => {
    const oldCount: number = beforeCounts.get(date) === undefined ? 0 : beforeCounts.get(date) as number;
    const newCount: number = afterCounts.get(date) === undefined ? 0 : afterCounts.get(date) as number;
    if (newCount > oldCount) {
      addedDates.push(date);
    }
    if (oldCount > 0 && newCount === 0) {
      emptiedDates.push(date);
    }
  });
  addedDates.sort((a: string, b: string) => compareText(a, b));
  emptiedDates.sort((a: string, b: string) => compareText(a, b));
  return { addedDates: addedDates, emptiedDates: emptiedDates };
}

/** Strict monotonic gate: local hours must exceed remote hours beyond epsilon. */
export function canPushToCloud(localHours: number, remoteHours: number): boolean {
  if (typeof localHours !== 'number' || !Number.isFinite(localHours)) {
    return false;
  }
  if (typeof remoteHours !== 'number' || !Number.isFinite(remoteHours)) {
    return false;
  }
  return localHours > remoteHours + WORK_STUDY_GATE_EPSILON;
}

/** Sum of billable local shift hours for dates in the month up to and including today. */
export function localHoursUpToDate(
  snapshot: WorkStudySnapshot,
  month: string,
  today: string,
  onePeriodOneHour: boolean = false,
  courseTitle: string = WORK_STUDY_DEFAULT_COURSE_TITLE
): number {
  const shifts: WorkStudyShift[] = occurrencesForMonth(snapshot, month, courseTitle);
  const cutoff: string = isIsoDate(today) ? today : '';
  let total: number = 0;
  for (const shift of shifts) {
    if (cutoff.length > 0 && shift.date > cutoff) {
      continue;
    }
    total += shiftBillableHours(shift, onePeriodOneHour);
  }
  return total;
}

/**
 * Plans only additive submissions for dates added locally, up to today, that
 * are missing from the remote timesheet. It never plans overwrites/deletions
 * and refuses unless local hours through today are strictly above remote hours.
 */
export function planLocalToCloudSync(
  snapshot: WorkStudySnapshot,
  month: string,
  delta: WorkStudyDelta,
  remoteItems: WorkStudyTimesheetItem[],
  hourlyWage: number,
  onePeriodOneHour: boolean = false,
  today: string = todayIsoLocal(),
  courseTitle: string = WORK_STUDY_DEFAULT_COURSE_TITLE,
  remoteTotalHours: number = 0,
  evaluation: string = WORK_STUDY_DEFAULT_EVALUATION,
  includeFuture: boolean = false
): WorkStudySyncPlan {
  const existingSet: Set<string> = new Set<string>();
  if (Array.isArray(remoteItems)) {
    for (const item of remoteItems) {
      if (item !== null && item !== undefined && typeof item.workDate === 'string' &&
        item.workDate.trim().length > 0) {
        existingSet.add(item.workDate.trim());
      }
    }
  }
  const existingDates: string[] = [];
  existingSet.forEach((date: string) => existingDates.push(date));
  existingDates.sort((a: string, b: string) => compareText(a, b));
  const todayValue: string = isIsoDate(today) ? today : todayIsoLocal();
  const remoteValue: number = typeof remoteTotalHours === 'number' &&
    Number.isFinite(remoteTotalHours) ? remoteTotalHours : 0;
  const localHours: number = localHoursUpToDate(
    snapshot, month, todayValue, onePeriodOneHour, courseTitle);
  const allowed: boolean = canPushToCloud(localHours, remoteValue);
  if (!allowed) {
    return {
      allowed: false,
      reason: '本地截至今日工时未超过云端工时，不能报送',
      localHours: localHours,
      remoteHours: remoteValue,
      existingDates: existingDates,
      toSubmit: [],
      toDeleteIds: []
    };
  }
  if (!isValidMonth(month) || delta === null || delta === undefined ||
    !Array.isArray(delta.addedDates)) {
    return {
      allowed: true,
      reason: '没有需要补报的日期',
      localHours: localHours,
      remoteHours: remoteValue,
      existingDates: existingDates,
      toSubmit: [],
      toDeleteIds: []
    };
  }
  const shifts: WorkStudyShift[] = occurrencesForMonth(snapshot, month, courseTitle);
  const localDateSet: Set<string> = new Set<string>();
  for (const shift of shifts) {
    localDateSet.add(shift.date);
  }
  const candidateDates: Set<string> = new Set<string>();
  for (const rawDate of delta.addedDates) {
    if (typeof rawDate !== 'string' || !isIsoDate(rawDate)) {
      continue;
    }
    if (!rawDate.startsWith(`${month}-`)) {
      continue;
    }
    if (!includeFuture && rawDate > todayValue) {
      continue;
    }
    if (existingSet.has(rawDate)) {
      continue;
    }
    if (!localDateSet.has(rawDate)) {
      continue;
    }
    candidateDates.add(rawDate);
  }
  if (candidateDates.size === 0) {
    return {
      allowed: true,
      reason: '没有需要补报的日期',
      localHours: localHours,
      remoteHours: remoteValue,
      existingDates: existingDates,
      toSubmit: [],
      toDeleteIds: []
    };
  }
  const summary: WorkStudyMonthSummary = summarizeMonth(
    snapshot, month, hourlyWage, courseTitle, onePeriodOneHour, new Date());
  const cutoff: string | null = includeFuture ? null : todayValue;
  const rawEntries: WorkStudySubmitEntry[] = planFromLocalShifts(
    summary, existingDates, evaluation, onePeriodOneHour, false, cutoff);
  const toSubmit: WorkStudySubmitEntry[] = rawEntries.filter(
    (entry: WorkStudySubmitEntry) => candidateDates.has(entry.workDate));
  return {
    allowed: true,
    reason: toSubmit.length === 0 ? '没有需要补报的日期' : `可补报 ${toSubmit.length} 天`,
    localHours: localHours,
    remoteHours: remoteValue,
    existingDates: existingDates,
    toSubmit: toSubmit,
    toDeleteIds: []
  };
}

/**
 * Cloud comparison tolerance is 0.05 h. When matched, prefer the full-month
 * estimate over worked hours; otherwise fall back to worked hours.
 */
export function compareWithRemote(
  summary: WorkStudyMonthSummary,
  remoteHours: number
): WorkStudyCompareResult {
  const remote: number = typeof remoteHours === 'number' && Number.isFinite(remoteHours)
    ? remoteHours : 0;
  const totalMatched: boolean = Math.abs(summary.totalHours - remote) < 0.05;
  const workedMatched: boolean = Math.abs(summary.workedHours - remote) < 0.05;
  return {
    remoteHours: remote,
    localHours: totalMatched ? summary.totalHours : summary.workedHours,
    isMatched: totalMatched || workedMatched
  };
}

function normalizedJobStatus(status: string): string {
  return typeof status === 'string'
    ? status.trim().toLowerCase().replace(/_/g, '-') : '';
}

/** Only applications explicitly in on-duty status are selectable. */
export function isOnDutyJob(job: WorkStudyJobApplication): boolean {
  if (job === null || job === undefined) {
    return false;
  }
  const status: string = normalizedJobStatus(job.status);
  return status === 'on-duty' || status === 'onduty';
}

/** Only self-report jobs (is_self_report=true) can be used for self-service reporting. */
export function canSelfReportJob(job: WorkStudyJobApplication): boolean {
  return job !== null && job !== undefined && job.isSelfReport === true;
}

/** Selectable on-duty self-report applications. */
export function eligibleOnDutyJobs(jobs: WorkStudyJobApplication[]): WorkStudyJobApplication[] {
  if (!Array.isArray(jobs)) {
    return [];
  }
  return jobs.filter((job: WorkStudyJobApplication) =>
    canSelfReportJob(job) && isOnDutyJob(job));
}

/**
 * Resolves the active self-report on-duty job application. Pending, rejected,
 * resigned and unknown statuses are always rejected. With multiple eligible
 * jobs and no configured id, returns null so the caller can ask the user to
 * choose a job instead of silently picking one.
 */
export function resolveJobApplication(
  jobs: WorkStudyJobApplication[],
  jobId: string = ''
): WorkStudyJobApplication | null {
  const candidates: WorkStudyJobApplication[] = eligibleOnDutyJobs(jobs);
  const wanted: string = typeof jobId === 'string' ? jobId.trim() : '';
  if (wanted.length > 0) {
    for (const job of candidates) {
      if (job.id === wanted || job.jobId === wanted) {
        return job;
      }
    }
    return null;
  }
  return candidates.length === 1 ? candidates[0] : null;
}

/** Parses compact week specs such as `1-16,18`, `1~8` or `1，2，3`. */
export function parseWeekSpec(text: string, totalWeeks: number = 0): number[] {
  const upper: number = Number.isInteger(totalWeeks) && totalWeeks > 0
    ? Math.min(totalWeeks, 60) : 60;
  const normalized: string = typeof text === 'string'
    ? text.replace(/[，、;；]/g, ',').replace(/[~～—–]/g, '-') : '';
  const result: number[] = [];
  const parts: string[] = normalized.split(',');
  for (const rawPart of parts) {
    const part: string = rawPart.trim();
    if (part.length === 0) {
      continue;
    }
    const dash: number = part.indexOf('-');
    if (dash > 0) {
      const left: number = Number.parseInt(part.substring(0, dash).trim(), 10);
      const right: number = Number.parseInt(part.substring(dash + 1).trim(), 10);
      if (Number.isNaN(left) || Number.isNaN(right)) {
        continue;
      }
      const start: number = Math.max(1, Math.min(left, right));
      const end: number = Math.min(upper, Math.max(left, right));
      for (let week: number = start; week <= end; week++) {
        if (result.indexOf(week) < 0) {
          result.push(week);
        }
      }
    } else {
      const week: number = Number.parseInt(part, 10);
      if (Number.isNaN(week) || week < 1 || week > upper) {
        continue;
      }
      if (result.indexOf(week) < 0) {
        result.push(week);
      }
    }
  }
  result.sort((a: number, b: number) => a - b);
  return result;
}

function safeFixed(value: number, digits: number = 2): string {
  const safe: number = typeof value === 'number' && Number.isFinite(value) ? value : 0;
  return safe.toFixed(digits);
}

/** Human-readable monthly summary for manual verification / clipboard export. */
export function buildManualSummaryText(
  summary: WorkStudyMonthSummary,
  plan: WorkStudySyncPlan | null = null,
  onePeriodOneHour: boolean = false
): string {
  const lines: string[] = [];
  lines.push(`勤工俭学 ${summary.month}`);
  lines.push(`已上工 ${safeFixed(summary.workedHours)}h · ${safeFixed(summary.workedWage)}元`);
  lines.push(`本月预计 ${safeFixed(summary.totalHours)}h · ${safeFixed(summary.estimatedWage)}元`);
  if (plan !== null) {
    lines.push(`本地截至今日 ${safeFixed(plan.localHours)}h · 云端 ${safeFixed(plan.remoteHours)}h · 待补报 ${plan.toSubmit.length} 天`);
    if (plan.reason.length > 0) {
      lines.push(`核对结果：${plan.reason}`);
    }
  }
  lines.push('');
  lines.push('日期\t星期\t时间段\t工时\t状态\t课程\t地点');
  for (const shift of summary.shifts) {
    lines.push([
      shift.date,
      weekdayLabel(shift.weekday),
      `${shift.startTime}-${shift.endTime}`,
      safeFixed(shiftBillableHours(shift, onePeriodOneHour)),
      shift.worked ? '已上工' : '未上工',
      shift.courseName,
      shift.room
    ].join('\t'));
  }
  return lines.join('\n');
}

/** Tab-separated local plan/entries for manual entry into the official system. */
export function buildSubmitEntriesText(entries: WorkStudySubmitEntry[]): string {
  const lines: string[] = ['日期\t时间段\t工时\t考核'];
  for (const entry of entries) {
    lines.push([
      entry.workDate,
      entry.timeSequence.join(', '),
      safeFixed(entry.workingHours, 2),
      entry.evaluation
    ].join('\t'));
  }
  return lines.join('\n');
}

export function buildManualSubmitText(
  summary: WorkStudyMonthSummary,
  plan: WorkStudySyncPlan | null = null,
  onePeriodOneHour: boolean = false
): string {
  const lines: string[] = [buildManualSummaryText(summary, plan, onePeriodOneHour)];
  if (plan !== null && plan.toSubmit.length > 0) {
    lines.push('');
    lines.push('待补报明细（仅缺失日期，不覆盖云端已有）：');
    lines.push(buildSubmitEntriesText(plan.toSubmit));
  }
  return lines.join('\n');
}

/** Normalizes remote brief values into non-negative finite numbers. */
export function normalizeBriefValue(value: number): number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : 0;
}

export function normalizeBrief(brief: WorkStudyBrief | null | undefined): WorkStudyBrief {
  if (brief === null || brief === undefined) {
    return { workDays: 0, hourlyWage: 0, workingHours: 0, wage: 0 };
  }
  return {
    workDays: normalizeBriefValue(brief.workDays),
    hourlyWage: normalizeBriefValue(brief.hourlyWage),
    workingHours: normalizeBriefValue(brief.workingHours),
    wage: normalizeBriefValue(brief.wage)
  };
}
