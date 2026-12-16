import {
  Conflict,
  Course,
  CourseException,
  ExceptionType,
  ExpandedCourse,
  displayCourseName
} from '../model/TimetableModels';
import { DEFAULT_PERIOD_TIMES } from '../model/Periods';
import { resolveCourseContent } from './CourseContent';

/** Date-only helpers; all arithmetic uses UTC to avoid DST shifts. */
export function parseIsoDate(value: string): Date {
  const parts: string[] = value.split('-');
  if (parts.length !== 3) {
    return new Date(Date.UTC(1970, 0, 1));
  }
  return new Date(Date.UTC(Number.parseInt(parts[0], 10), Number.parseInt(parts[1], 10) - 1,
    Number.parseInt(parts[2], 10)));
}

export function isoDate(date: Date): string {
  const year: string = `${date.getUTCFullYear()}`.padStart(4, '0');
  const month: string = `${date.getUTCMonth() + 1}`.padStart(2, '0');
  const day: string = `${date.getUTCDate()}`.padStart(2, '0');
  return `${year}-${month}-${day}`;
}

export function todayIso(): string {
  const now: Date = new Date();
  return isoDate(new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate())));
}

export function mondayOf(date: Date): Date {
  const day: number = date.getUTCDay();
  const offset: number = (day + 6) % 7;
  return new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate() - offset));
}

export function daysBetween(start: Date, end: Date): number {
  return Math.round((end.getTime() - start.getTime()) / 86400000);
}

export function weekOf(semesterStart: string, date: Date): number {
  const startMonday: Date = mondayOf(parseIsoDate(semesterStart));
  const targetMonday: Date = mondayOf(date);
  return Math.floor(daysBetween(startMonday, targetMonday) / 7) + 1;
}

export function dateForWeekDay(semesterStart: string, week: number, weekday: number): Date {
  const startMonday: Date = mondayOf(parseIsoDate(semesterStart));
  return new Date(Date.UTC(startMonday.getUTCFullYear(), startMonday.getUTCMonth(),
    startMonday.getUTCDate() + (week - 1) * 7 + (weekday - 1)));
}

export function weekDateRange(semesterStart: string, week: number): string {
  const start: Date = dateForWeekDay(semesterStart, week, 1);
  const end: Date = dateForWeekDay(semesterStart, week, 7);
  return `${start.getUTCMonth() + 1}/${start.getUTCDate()} – ${end.getUTCMonth() + 1}/${end.getUTCDate()}`;
}

function exceptionKey(courseId: string, week: number): string {
  return `${courseId}\u001f${week}`;
}

/** Builds (courseId, week) -> first exception map for one snapshot. */
export function buildExceptionMap(
  exceptions: CourseException[]
): Map<string, CourseException> {
  const map: Map<string, CourseException> = new Map<string, CourseException>();
  for (const item of exceptions) {
    const key: string = exceptionKey(item.courseId, item.week);
    if (!map.has(key)) {
      map.set(key, item);
    }
  }
  return map;
}

/**
 * Expands all courses for one week using a prebuilt exception map.
 * The first exception for a (course, week) pair wins; CANCEL removes the
 * course and RESCHEDULE overrides only positive/non-empty fields. A RESCHEDULE
 * for a week outside the course's normal week set is a makeup class.
 */
export function expandWeekWithExceptionMap(
  courses: Course[],
  exceptionMap: Map<string, CourseException>,
  week: number
): ExpandedCourse[] {
  const result: ExpandedCourse[] = [];
  for (const course of courses) {
    const exception: CourseException | undefined = exceptionMap.get(exceptionKey(course.id, week));

    if (exception !== undefined && exception.type === ExceptionType.CANCEL) {
      continue;
    }

    const normallyActive: boolean = course.weeks.indexOf(week) >= 0;
    if (!normallyActive && exception === undefined) {
      continue;
    }

    const content: string = resolveCourseContent(course.content, course.source, week);
    if (exception !== undefined && exception.type === ExceptionType.RESCHEDULE) {
      result.push({
        courseId: course.id,
        exceptionId: exception.id,
        week: week,
        name: displayCourseName(course.name),
        teacher: course.teacher,
        room: exception.newRoom.length > 0 ? exception.newRoom : course.room,
        weekday: exception.newWeekday > 0 ? exception.newWeekday : course.weekday,
        startPeriod: exception.newStartPeriod > 0 ? exception.newStartPeriod : course.startPeriod,
        endPeriod: exception.newEndPeriod > 0 ? exception.newEndPeriod : course.endPeriod,
        colorKey: course.colorKey,
        content: content,
        isException: true,
        exceptionType: exception.type,
        note: exception.note
      });
    } else {
      result.push({
        courseId: course.id,
        exceptionId: '',
        week: week,
        name: displayCourseName(course.name),
        teacher: course.teacher,
        room: course.room,
        weekday: course.weekday,
        startPeriod: course.startPeriod,
        endPeriod: course.endPeriod,
        colorKey: course.colorKey,
        content: content,
        isException: false,
        exceptionType: '',
        note: course.note
      });
    }
  }
  return result;
}

/**
 * Expands all courses for one week, applying CANCEL and RESCHEDULE exceptions.
 * A RESCHEDULE exception for a week outside the course's normal week set is a
 * makeup class and is included.
 */
export function expandWeek(
  courses: Course[],
  exceptions: CourseException[],
  week: number
): ExpandedCourse[] {
  return expandWeekWithExceptionMap(courses, buildExceptionMap(exceptions), week);
}

/** True when the course's end period on the given date has already passed. */
export function isCourseEndedOn(date: Date, endPeriod: number, now: Date = new Date()): boolean {
  const today: Date = new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
  const target: Date = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()));
  if (target.getTime() < today.getTime()) {
    return true;
  }
  if (target.getTime() > today.getTime()) {
    return false;
  }
  const index: number = Math.min(endPeriod - 1, DEFAULT_PERIOD_TIMES.length - 1);
  if (index < 0) {
    return false;
  }
  const endParts: string[] = DEFAULT_PERIOD_TIMES[index][1].split(':');
  if (endParts.length !== 2) {
    return false;
  }
  const endMinutes: number = Number.parseInt(endParts[0], 10) * 60 + Number.parseInt(endParts[1], 10);
  return now.getHours() * 60 + now.getMinutes() >= endMinutes;
}

export function coursesOnDate(
  courses: Course[],
  exceptions: CourseException[],
  semesterStart: string,
  date: Date,
  totalWeeks: number
): ExpandedCourse[] {
  const week: number = weekOf(semesterStart, date);
  if (week < 1 || week > totalWeeks) {
    return [];
  }
  const weekday: number = (date.getUTCDay() + 6) % 7 + 1;
  const expanded: ExpandedCourse[] = expandWeek(courses, exceptions, week);
  return expanded.filter((course: ExpandedCourse) => course.weekday === weekday);
}

/** Pairs of overlapping courses on the same weekday. */
export function detectConflicts(courses: ExpandedCourse[]): Conflict[] {
  const result: Conflict[] = [];
  for (let i = 0; i < courses.length; i++) {
    for (let j = i + 1; j < courses.length; j++) {
      const first: ExpandedCourse = courses[i];
      const second: ExpandedCourse = courses[j];
      if (first.weekday !== second.weekday) {
        continue;
      }
      if (first.startPeriod <= second.endPeriod && second.startPeriod <= first.endPeriod) {
        const period: number = Math.max(first.startPeriod, second.startPeriod);
        result.push({
          weekday: first.weekday,
          period: period,
          first: first,
          second: second
        });
      }
    }
  }
  return result;
}
