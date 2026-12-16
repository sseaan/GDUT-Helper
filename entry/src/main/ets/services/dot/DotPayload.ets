import {
  Course,
  CourseException,
  Event,
  Semester
} from '../../domain/model/TimetableModels';
import {
  buildExceptionMap,
  expandWeekWithExceptionMap,
  isoDate,
  parseIsoDate
} from '../../domain/timetable/TimetableEngine';
import { stableHash } from '../../common/StableHash';

export interface DotLesson {
  id: string;
  name: string;
  room: string;
  weekday: number;
  start_period: number;
  end_period: number;
  weeks: number[];
}

export interface DotExam {
  id: string;
  course: string;
  room: string;
  start: string;
  end: string;
}

export interface DotTimetablePayload {
  term: string;
  term_label: string;
  start_date: string;
  total_weeks: number;
  lessons: DotLesson[];
  exams: DotExam[];
}

interface DotExamCandidate {
  id: string;
  course: string;
  room: string;
  start: string;
  end: string;
  startMs: number;
  endMs: number;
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

function isIntegerInRange(value: number, min: number, max: number): boolean {
  return typeof value === 'number' && !Number.isNaN(value) &&
    Math.floor(value) === value && value >= min && value <= max;
}

function isBlank(value: string): boolean {
  return value.trim().length === 0;
}

function isValidSlot(weekday: number, startPeriod: number, endPeriod: number): boolean {
  return isIntegerInRange(weekday, 1, 7) &&
    isIntegerInRange(startPeriod, 1, 12) &&
    isIntegerInRange(endPeriod, 1, 12) &&
    endPeriod >= startPeriod;
}

function isValidIsoDate(value: string): boolean {
  return /^\d{4}-\d{2}-\d{2}$/.test(value) &&
    isoDate(parseIsoDate(value)) === value;
}

function inferredTerm(startDate: string): string {
  const year: number = Number.parseInt(startDate.substring(0, 4), 10);
  const month: number = Number.parseInt(startDate.substring(5, 7), 10);
  if (month >= 8) {
    return `${year}01`;
  }
  if (month === 1) {
    return `${year - 1}01`;
  }
  return `${year - 1}02`;
}

function examCourseName(title: string): string {
  const value: string = title.trim();
  if (!value.endsWith('考试')) {
    return value;
  }
  const stripped: string = value.substring(0, value.length - 2).trim();
  return stripped.length > 0 ? stripped : value;
}

/**
 * Builds the deterministic timetable payload for one persisted semester snapshot.
 * The caller must read the semester, courses, exceptions and events from one
 * database transaction so the snapshot cannot mix mid-sync data.
 */
export function buildDotPayload(
  semester: Semester,
  courses: Course[],
  exceptions: CourseException[],
  events: Event[]
): string {
  const startDate: string = typeof semester.startDate === 'string' ? semester.startDate.trim() : '';
  if (!isValidIsoDate(startDate)) {
    throw new Error('当前学期开学日期无效，无法上传课表');
  }
  const rawTerm: string = typeof semester.termCode === 'string' ? semester.termCode.trim() : '';
  const term: string = rawTerm.length > 0 ? rawTerm : inferredTerm(startDate);
  if (isBlank(term)) {
    throw new Error('无法确定当前学期代码，请先设置学期');
  }
  const termLabel: string = typeof semester.name === 'string' ? semester.name.trim() : '';
  if (isBlank(termLabel)) {
    throw new Error('当前学期名称无效，无法上传课表');
  }
  const totalWeeks: number = semester.totalWeeks;
  if (!isIntegerInRange(totalWeeks, 1, 53)) {
    throw new Error('当前学期总周数无效，无法上传课表');
  }

  for (const course of courses) {
    if (typeof course.id !== 'string' || isBlank(course.id)) {
      throw new Error('课程标识无效，无法上传课表');
    }
    if (typeof course.name !== 'string' || isBlank(course.name)) {
      throw new Error('课程名称不能为空，无法上传课表');
    }
    if (!Array.isArray(course.weeks)) {
      throw new Error('课程周次无效，无法上传课表');
    }
    for (const week of course.weeks) {
      if (!isIntegerInRange(week, 1, 53)) {
        throw new Error('课程周次无效，无法上传课表');
      }
    }
    if (!isValidSlot(course.weekday, course.startPeriod, course.endPeriod)) {
      throw new Error('课程星期或节次无效，无法上传课表');
    }
  }

  const exceptionMap: Map<string, CourseException> = buildExceptionMap(exceptions);
  const lessonByKey: Map<string, DotLesson> = new Map<string, DotLesson>();
  const lessons: DotLesson[] = [];
  const assignedCourseIds: Set<string> = new Set<string>();
  for (let week = 1; week <= totalWeeks; week++) {
    const expanded = expandWeekWithExceptionMap(courses, exceptionMap, week);
    for (const item of expanded) {
      const weekday: number = item.weekday;
      const startPeriod: number = item.startPeriod;
      const endPeriod: number = item.endPeriod;
      if (!isValidSlot(weekday, startPeriod, endPeriod)) {
        throw new Error('课程星期或节次无效，无法上传课表');
      }
      const name: string = typeof item.name === 'string' ? item.name.trim() : '';
      if (isBlank(name)) {
        throw new Error('课程名称不能为空，无法上传课表');
      }
      const room: string = typeof item.room === 'string' ? item.room : '';
      const courseId: string = typeof item.courseId === 'string' ? item.courseId.trim() : '';
      if (isBlank(courseId)) {
        throw new Error('课程标识无效，无法上传课表');
      }
      const key: string = [courseId, name, room, weekday, startPeriod, endPeriod]
        .join('\u001f');
      const existing: DotLesson | undefined = lessonByKey.get(key);
      if (existing !== undefined) {
        if (existing.weeks.indexOf(week) < 0) {
          existing.weeks.push(week);
        }
        continue;
      }
      let id: string = courseId;
      if (assignedCourseIds.has(courseId)) {
        id = `${courseId}#${stableHash(key)}`;
      } else {
        assignedCourseIds.add(courseId);
      }
      const lesson: DotLesson = {
        id: id,
        name: name,
        room: room,
        weekday: weekday,
        start_period: startPeriod,
        end_period: endPeriod,
        weeks: [week]
      };
      lessonByKey.set(key, lesson);
      lessons.push(lesson);
    }
  }
  lessons.sort((a: DotLesson, b: DotLesson): number => {
    if (a.weekday !== b.weekday) {
      return a.weekday - b.weekday;
    }
    if (a.start_period !== b.start_period) {
      return a.start_period - b.start_period;
    }
    if (a.end_period !== b.end_period) {
      return a.end_period - b.end_period;
    }
    let text: number = compareText(a.name, b.name);
    if (text !== 0) {
      return text;
    }
    text = compareText(a.room, b.room);
    if (text !== 0) {
      return text;
    }
    return compareText(a.id, b.id);
  });

  const examCandidates: DotExamCandidate[] = [];
  for (const event of events) {
    if (event.category !== 'EXAM') {
      continue;
    }
    const startMs: number = event.startTime;
    const endMs: number = event.endTime;
    if (typeof startMs !== 'number' || typeof endMs !== 'number' ||
      !Number.isFinite(startMs) || !Number.isFinite(endMs) ||
      startMs <= 0 || endMs <= startMs) {
      throw new Error('考试时间无效，无法上传课表');
    }
    const startDateObj: Date = new Date(startMs);
    const endDateObj: Date = new Date(endMs);
    if (Number.isNaN(startDateObj.getTime()) || Number.isNaN(endDateObj.getTime())) {
      throw new Error('考试时间无效，无法上传课表');
    }
    const course: string = examCourseName(typeof event.title === 'string' ? event.title : '');
    if (isBlank(course)) {
      throw new Error('考试课程名称不能为空，无法上传课表');
    }
    const id: string = typeof event.id === 'string' ? event.id.trim() : '';
    if (isBlank(id)) {
      throw new Error('考试标识无效，无法上传课表');
    }
    const room: string = typeof event.location === 'string' ? event.location : '';
    examCandidates.push({
      id: id,
      course: course,
      room: room,
      start: startDateObj.toISOString(),
      end: endDateObj.toISOString(),
      startMs: startMs,
      endMs: endMs
    });
  }
  examCandidates.sort((a: DotExamCandidate, b: DotExamCandidate): number => {
    if (a.startMs !== b.startMs) {
      return a.startMs - b.startMs;
    }
    if (a.endMs !== b.endMs) {
      return a.endMs - b.endMs;
    }
    let text: number = compareText(a.id, b.id);
    if (text !== 0) {
      return text;
    }
    text = compareText(a.course, b.course);
    if (text !== 0) {
      return text;
    }
    return compareText(a.room, b.room);
  });
  const exams: DotExam[] = [];
  for (const candidate of examCandidates) {
    exams.push({
      id: candidate.id,
      course: candidate.course,
      room: candidate.room,
      start: candidate.start,
      end: candidate.end
    });
  }

  const payload: DotTimetablePayload = {
    term: term,
    term_label: termLabel,
    start_date: startDate,
    total_weeks: totalWeeks,
    lessons: lessons,
    exams: exams
  };
  return JSON.stringify(payload);
}
