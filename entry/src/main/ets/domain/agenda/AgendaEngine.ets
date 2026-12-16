import {
  Course,
  CourseException,
  Event,
  ExpandedCourse,
  Semester
} from '../model/TimetableModels';
import { DEFAULT_PERIOD_TIMES } from '../model/Periods';
import {
  buildExceptionMap,
  expandWeekWithExceptionMap,
  isoDate,
  weekOf
} from '../timetable/TimetableEngine';

export enum AgendaKind {
  COURSE = 'COURSE',
  EXAM = 'EXAM',
  EVENT = 'EVENT'
}

export interface AgendaItem {
  id: string;
  kind: AgendaKind;
  title: string;
  subtitle: string;
  location: string;
  startTime: number;
  endTime: number;
  allDay: boolean;
  colorKey: number;
  course: ExpandedCourse | null;
  event: Event | null;
}

function parseTime(text: string): number[] {
  const parts: string[] = text.split(':');
  if (parts.length !== 2) {
    return [0, 0];
  }
  return [Number.parseInt(parts[0], 10), Number.parseInt(parts[1], 10)];
}

function localTimestamp(date: Date, hour: number, minute: number): number {
  return new Date(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate(), hour, minute).getTime();
}

function eventTimestamp(ms: number): number {
  const date: Date = new Date(ms);
  return new Date(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate(),
    date.getUTCHours(), date.getUTCMinutes()).getTime();
}

function weekdayIndex(date: Date): number {
  return (date.getUTCDay() + 6) % 7;
}

function courseItem(course: ExpandedCourse, date: Date, week: number): AgendaItem | null {
  const startIndex: number = course.startPeriod - 1;
  const endIndex: number = course.endPeriod - 1;
  if (startIndex < 0 || endIndex < 0 ||
    startIndex >= DEFAULT_PERIOD_TIMES.length || endIndex >= DEFAULT_PERIOD_TIMES.length) {
    return null;
  }
  const startParts: number[] = parseTime(DEFAULT_PERIOD_TIMES[startIndex][0]);
  const endParts: number[] = parseTime(DEFAULT_PERIOD_TIMES[endIndex][1]);
  return {
    id: `course:${course.courseId}:${course.exceptionId}:${week}`,
    kind: AgendaKind.COURSE,
    title: course.name,
    subtitle: `第 ${course.startPeriod}–${course.endPeriod} 节${course.teacher.length > 0 ? ' · ' + course.teacher : ''}`,
    location: course.room,
    startTime: localTimestamp(date, startParts[0], startParts[1]),
    endTime: localTimestamp(date, endParts[0], endParts[1]),
    allDay: false,
    colorKey: course.colorKey,
    course: course,
    event: null
  };
}

function eventItem(event: Event): AgendaItem {
  return {
    id: `event:${event.id}`,
    kind: event.category === 'EXAM' ? AgendaKind.EXAM : AgendaKind.EVENT,
    title: event.title,
    subtitle: event.category === 'EXAM' ? '考试' : '日程',
    location: event.location,
    startTime: eventTimestamp(event.startTime),
    endTime: eventTimestamp(event.endTime),
    allDay: event.allDay,
    colorKey: 0,
    course: null,
    event: event
  };
}

function sortItems(items: AgendaItem[]): void {
  items.sort((a: AgendaItem, b: AgendaItem) => {
    if (a.allDay !== b.allDay) {
      return a.allDay ? -1 : 1;
    }
    return a.startTime - b.startTime;
  });
}

/**
 * One-snapshot agenda index: events are grouped once by UTC date, courses are
 * expanded lazily once per requested week and bucketed by weekday. No global
 * cache is kept across snapshots.
 */
export class AgendaIndex {
  private courses: Course[];
  private semesterStart: string;
  private totalWeeks: number;
  private exceptions: Map<string, CourseException>;
  private eventsByDay: Map<string, Event[]>;
  private weekCourses: Map<number, ExpandedCourse[][]>;

  constructor(courses: Course[], exceptions: CourseException[], events: Event[], semester: Semester) {
    this.courses = courses.slice();
    this.semesterStart = semester.startDate;
    this.totalWeeks = semester.totalWeeks;
    this.exceptions = buildExceptionMap(exceptions);
    this.eventsByDay = new Map<string, Event[]>();
    this.weekCourses = new Map<number, ExpandedCourse[][]>();
    for (const event of events) {
      const key: string = isoDate(new Date(event.startTime));
      const list: Event[] | undefined = this.eventsByDay.get(key);
      if (list === undefined) {
        this.eventsByDay.set(key, [event]);
      } else {
        list.push(event);
      }
    }
  }

  private validWeek(date: Date): number {
    const week: number = weekOf(this.semesterStart, date);
    return week >= 1 && week <= this.totalWeeks ? week : 0;
  }

  private weekTable(week: number): ExpandedCourse[][] {
    const cached: ExpandedCourse[][] | undefined = this.weekCourses.get(week);
    if (cached !== undefined) {
      return cached;
    }
    const grouped: ExpandedCourse[][] = [[], [], [], [], [], [], []];
    const expanded: ExpandedCourse[] =
      expandWeekWithExceptionMap(this.courses, this.exceptions, week);
    for (const course of expanded) {
      if (course.weekday >= 1 && course.weekday <= 7) {
        grouped[course.weekday - 1].push(course);
      }
    }
    this.weekCourses.set(week, grouped);
    return grouped;
  }

  coursesForDate(date: Date): ExpandedCourse[] {
    const week: number = this.validWeek(date);
    if (week === 0) {
      return [];
    }
    return this.weekTable(week)[weekdayIndex(date)].slice();
  }

  eventsForDate(date: Date): Event[] {
    const list: Event[] | undefined = this.eventsByDay.get(isoDate(date));
    return list === undefined ? [] : list.slice();
  }

  private itemsForDate(date: Date, week: number): AgendaItem[] {
    const items: AgendaItem[] = [];
    if (week > 0) {
      for (const course of this.weekTable(week)[weekdayIndex(date)]) {
        const item: AgendaItem | null = courseItem(course, date, week);
        if (item !== null) {
          items.push(item);
        }
      }
    }
    const dayEvents: Event[] | undefined = this.eventsByDay.get(isoDate(date));
    if (dayEvents !== undefined) {
      for (const event of dayEvents) {
        items.push(eventItem(event));
      }
    }
    sortItems(items);
    return items;
  }

  forDate(date: Date): AgendaItem[] {
    const week: number = this.validWeek(date);
    if (week === 0) {
      return [];
    }
    return this.itemsForDate(date, week);
  }

  /**
   * Calendar view: courses stay limited to teaching weeks, while exams and
   * ordinary events remain visible on their UTC business date outside the
   * semester so markers and the selected-day list always agree.
   */
  forCalendarDate(date: Date): AgendaItem[] {
    return this.itemsForDate(date, this.validWeek(date));
  }
}

export function agendaForDate(
  courses: Course[],
  exceptions: CourseException[],
  events: Event[],
  semester: Semester,
  date: Date
): AgendaItem[] {
  return new AgendaIndex(courses, exceptions, events, semester).forDate(date);
}
