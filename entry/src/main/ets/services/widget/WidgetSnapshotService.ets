import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { AgendaIndex } from '../../domain/agenda/AgendaEngine';
import {
  Course,
  CourseException,
  ExpandedCourse,
  Semester,
  weekdayLabel
} from '../../domain/model/TimetableModels';
import { DEFAULT_PERIOD_TIMES } from '../../domain/model/Periods';
import { TimetableRepository } from '../../data/TimetableRepository';

const FILE_NAME: string = 'widget_today.json';

export interface WidgetCourse {
  time: string;
  name: string;
  room: string;
}

export interface WidgetWeekDay {
  label: string;
  courses: WidgetCourse[];
}

export interface WidgetSnapshot {
  date: string;
  weekday: string;
  week: string;
  courses: WidgetCourse[];
  next: WidgetCourse;
  weekDays: WidgetWeekDay[];
  updatedAt: string;
}

interface WidgetWriteRequest {
  sequence: number;
  preloaded: boolean;
  semester: Semester | null;
  courses: Course[];
  exceptions: CourseException[];
}

interface WidgetWriteState {
  inFlight: Promise<void> | null;
  pending: WidgetWriteRequest | null;
  cancelled: boolean;
  sequence: number;
}

function timeText(ms: number): string {
  const date: Date = new Date(ms);
  return `${`${date.getHours()}`.padStart(2, '0')}:${`${date.getMinutes()}`.padStart(2, '0')}`;
}

function localWeekday(date: Date): number {
  return (date.getDay() + 6) % 7 + 1;
}

function utcDateWeekday(date: Date): number {
  return (date.getUTCDay() + 6) % 7 + 1;
}

function validPeriods(course: ExpandedCourse): boolean {
  const startIndex: number = course.startPeriod - 1;
  const endIndex: number = course.endPeriod - 1;
  return startIndex >= 0 && endIndex >= 0 &&
    startIndex < DEFAULT_PERIOD_TIMES.length && endIndex < DEFAULT_PERIOD_TIMES.length;
}

function coursesForDate(index: AgendaIndex, date: Date): ExpandedCourse[] {
  const result: ExpandedCourse[] = [];
  for (const course of index.coursesForDate(date)) {
    if (validPeriods(course)) {
      result.push(course);
    }
  }
  result.sort((a: ExpandedCourse, b: ExpandedCourse) => a.startPeriod - b.startPeriod);
  return result;
}

function widgetCourse(course: ExpandedCourse): WidgetCourse {
  return {
    time: DEFAULT_PERIOD_TIMES[course.startPeriod - 1][0],
    name: course.name,
    room: course.room
  };
}

function courseEndTime(course: ExpandedCourse, date: Date): number {
  const endParts: string[] = DEFAULT_PERIOD_TIMES[course.endPeriod - 1][1].split(':');
  const hour: number = Number.parseInt(endParts[0], 10);
  const minute: number = Number.parseInt(endParts[1], 10);
  return new Date(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate(), hour, minute).getTime();
}

function emptySnapshot(now: Date): WidgetSnapshot {
  return {
    date: `${now.getMonth() + 1}月${now.getDate()}日`,
    weekday: weekdayLabel(localWeekday(now)),
    week: '未设置学期',
    courses: [],
    next: { time: '', name: '暂无课程', room: '' },
    weekDays: [],
    updatedAt: timeText(now.getTime())
  };
}

function buildSnapshot(
  semester: Semester | null,
  courses: Course[],
  exceptions: CourseException[]
): WidgetSnapshot {
  const now: Date = new Date();
  if (semester === null) {
    return emptySnapshot(now);
  }
  const index: AgendaIndex = new AgendaIndex(courses, exceptions, [], semester);
  const today: Date = new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
  const todayCourses: ExpandedCourse[] = coursesForDate(index, today);
  const courseItems: WidgetCourse[] = [];
  let next: WidgetCourse = { time: '', name: '今日暂无课程', room: '' };
  for (const course of todayCourses) {
    const mapped: WidgetCourse = widgetCourse(course);
    if (courseItems.length < 3) {
      courseItems.push(mapped);
    }
    if (next.time.length === 0 && courseEndTime(course, today) > now.getTime()) {
      next = mapped;
    }
  }
  if (next.time.length === 0) {
    for (let offset = 1; offset <= 7 && next.time.length === 0; offset++) {
      const date: Date = new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate() + offset));
      const dayCourses: ExpandedCourse[] = coursesForDate(index, date);
      if (dayCourses.length > 0) {
        const mapped: WidgetCourse = widgetCourse(dayCourses[0]);
        next = {
          time: mapped.time,
          name: `${weekdayLabel(utcDateWeekday(date))} ${mapped.name}`,
          room: mapped.room
        };
      }
    }
  }
  const weekDays: WidgetWeekDay[] = [];
  const weekdayIndex: number = (today.getUTCDay() + 6) % 7;
  const labels: string[] = ['一', '二', '三', '四', '五', '六', '日'];
  for (let dayIndex = 0; dayIndex < 7; dayIndex++) {
    const date: Date = new Date(Date.UTC(now.getFullYear(), now.getMonth(),
      now.getDate() - weekdayIndex + dayIndex));
    const dayCourses: ExpandedCourse[] = coursesForDate(index, date);
    const mappedCourses: WidgetCourse[] = [];
    for (const course of dayCourses) {
      if (mappedCourses.length < 3) {
        mappedCourses.push(widgetCourse(course));
      }
    }
    weekDays.push({ label: labels[dayIndex], courses: mappedCourses });
  }
  return {
    date: `${now.getMonth() + 1}月${now.getDate()}日`,
    weekday: weekdayLabel(localWeekday(now)),
    week: currentWeekLabel(semester, today),
    courses: courseItems,
    next: next,
    weekDays: weekDays,
    updatedAt: timeText(now.getTime())
  };
}

export class WidgetSnapshotService {
  private static states: Map<string, WidgetWriteState> = new Map<string, WidgetWriteState>();

  static path(context: common.Context): string {
    return `${context.filesDir}/${FILE_NAME}`;
  }

  /**
   * 兼容原有无参调用；TodayPage 可直接传入已读取的数据避免重复查库。
   * 同一进程内并发写入合并为一次刷新，清空后旧请求不会复活快照。
   */
  static write(
    context: common.Context,
    semester?: Semester | null,
    courses?: Course[],
    exceptions?: CourseException[]
  ): Promise<void> {
    const path: string = WidgetSnapshotService.path(context);
    let state: WidgetWriteState | undefined = WidgetSnapshotService.states.get(path);
    if (state === undefined) {
      state = { inFlight: null, pending: null, cancelled: false, sequence: 0 };
      WidgetSnapshotService.states.set(path, state);
    }
    const preloaded: boolean = semester !== undefined;
    if (state.inFlight !== null) {
      if (preloaded) {
        state.sequence++;
        state.pending = {
          sequence: state.sequence,
          preloaded: true,
          semester: semester === undefined ? null : semester,
          courses: courses === undefined ? [] : courses,
          exceptions: exceptions === undefined ? [] : exceptions
        };
      }
      return state.inFlight;
    }
    state.sequence++;
    const request: WidgetWriteRequest = {
      sequence: state.sequence,
      preloaded: preloaded,
      semester: semester === undefined ? null : semester,
      courses: courses === undefined ? [] : courses,
      exceptions: exceptions === undefined ? [] : exceptions
    };
    const inFlight: Promise<void> =
      WidgetSnapshotService.drain(context, path, state, request);
    state.inFlight = inFlight;
    return inFlight;
  }

  private static isCurrent(state: WidgetWriteState, request: WidgetWriteRequest): boolean {
    return !state.cancelled && request.sequence === state.sequence;
  }

  private static async drain(
    context: common.Context,
    path: string,
    state: WidgetWriteState,
    first: WidgetWriteRequest
  ): Promise<void> {
    let current: WidgetWriteRequest | null = first;
    while (current !== null) {
      if (WidgetSnapshotService.isCurrent(state, current)) {
        try {
          await WidgetSnapshotService.process(context, state, current);
        } catch (error) {
          // Widget snapshot is best effort; never block app startup.
        }
      }
      if (state.cancelled) {
        current = null;
        break;
      }
      const next: WidgetWriteRequest | null = state.pending;
      state.pending = null;
      if (next !== null && WidgetSnapshotService.isCurrent(state, next)) {
        current = next;
      } else {
        current = null;
      }
    }
    state.inFlight = null;
    if (WidgetSnapshotService.states.get(path) === state) {
      WidgetSnapshotService.states.delete(path);
    }
  }

  private static async process(
    context: common.Context,
    state: WidgetWriteState,
    request: WidgetWriteRequest
  ): Promise<void> {
    try {
      if (!WidgetSnapshotService.isCurrent(state, request)) {
        return;
      }
      let semester: Semester | null;
      let courses: Course[];
      let exceptions: CourseException[];
      if (request.preloaded) {
        semester = request.semester;
        courses = request.courses;
        exceptions = request.exceptions;
      } else {
        semester = await TimetableRepository.getCurrentSemester(context);
        if (!WidgetSnapshotService.isCurrent(state, request)) {
          return;
        }
        if (semester === null) {
          const empty: WidgetSnapshot = buildSnapshot(null, [], []);
          WidgetSnapshotService.writeText(context, JSON.stringify(empty), state, request);
          return;
        }
        courses = await TimetableRepository.listCourses(context, semester.id);
        if (!WidgetSnapshotService.isCurrent(state, request)) {
          return;
        }
        exceptions = await TimetableRepository.listExceptions(context, semester.id);
        if (!WidgetSnapshotService.isCurrent(state, request)) {
          return;
        }
      }
      const snapshot: WidgetSnapshot = buildSnapshot(semester, courses, exceptions);
      if (!WidgetSnapshotService.isCurrent(state, request)) {
        return;
      }
      WidgetSnapshotService.writeText(context, JSON.stringify(snapshot), state, request);
    } catch (error) {
      // Widget snapshot is best effort; never block app startup.
    }
  }

  private static writeText(
    context: common.Context,
    text: string,
    state: WidgetWriteState,
    request: WidgetWriteRequest
  ): void {
    const path: string = WidgetSnapshotService.path(context);
    const temp: string = `${path}.tmp`;
    try {
      if (fs.accessSync(temp)) {
        fs.unlinkSync(temp);
      }
    } catch (error) {
      // 没有遗留临时文件属于正常情况。
    }
    try {
      const file = fs.openSync(temp,
        fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file);
      }
      if (!WidgetSnapshotService.isCurrent(state, request)) {
        try {
          if (fs.accessSync(temp)) {
            fs.unlinkSync(temp);
          }
        } catch (cleanupError) {
          // 清理临时文件失败不覆盖取消语义。
        }
        return;
      }
      if (typeof fs.renameSync === 'function') {
        fs.renameSync(temp, path);
      } else {
        const target = fs.openSync(path,
          fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(target.fd, text);
        } finally {
          fs.closeSync(target);
        }
        fs.unlinkSync(temp);
      }
    } catch (error) {
      try {
        if (fs.accessSync(temp)) {
          fs.unlinkSync(temp);
        }
      } catch (cleanupError) {
        // 清理临时文件失败不覆盖原始错误。
      }
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('写入组件快照失败');
    }
  }

  static clear(context: common.Context): void {
    const path: string = WidgetSnapshotService.path(context);
    const state: WidgetWriteState | undefined = WidgetSnapshotService.states.get(path);
    if (state !== undefined) {
      state.cancelled = true;
      state.pending = null;
      WidgetSnapshotService.states.delete(path);
    }
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (error) {
      // Widget snapshot cleanup is best effort.
    }
    try {
      const temp: string = `${path}.tmp`;
      if (fs.accessSync(temp)) {
        fs.unlinkSync(temp);
      }
    } catch (error) {
      // Widget snapshot cleanup is best effort.
    }
  }

  static read(context: common.Context): WidgetSnapshot | null {
    try {
      const path: string = WidgetSnapshotService.path(context);
      if (!fs.accessSync(path)) {
        return null;
      }
      return JSON.parse(fs.readTextSync(path)) as WidgetSnapshot;
    } catch (error) {
      return null;
    }
  }
}

function currentWeekLabel(semester: Semester, today: Date): string {
  const start: Date = new Date(Date.UTC(
    Number.parseInt(semester.startDate.substring(0, 4), 10),
    Number.parseInt(semester.startDate.substring(5, 7), 10) - 1,
    Number.parseInt(semester.startDate.substring(8, 10), 10)
  ));
  const diff: number = Math.floor((today.getTime() - start.getTime()) / (7 * 86400000));
  const week: number = diff + 1;
  return week >= 1 && week <= semester.totalWeeks ? `第 ${week} 周` : '假期';
}
