import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import {
  Course,
  CourseException,
  Event,
  ExceptionType,
  Semester
} from '../../domain/model/TimetableModels';
import { JxfwParser } from '../jxfw/JxfwParser';
import { JxfwClient } from '../jxfw/JxfwClient';
import {
  JxfwError,
  JxfwErrorKind,
  JxfwExam,
  JxfwLesson,
  JxfwWeek,
  JxfwWeekLesson,
  SyncSummary
} from '../jxfw/JxfwModels';
import { TimetableRepository } from '../../data/TimetableRepository';
import { Database } from '../../data/Database';
import { CoursePalette } from '../../common/CoursePalette';
import { SyncPlan } from '../../domain/model/SyncPlan';
import {
  mergeCourseContents,
  mergeCourseWeekContent,
  mergeWeekContentUpdates
} from '../../domain/timetable/CourseContent';

/** Imports the GDUT jxfw timetable and exams with deterministic IDs. */
export class TimetableSyncService {
  static async fullSync(context: common.Context, semester: Semester): Promise<SyncSummary> {
    const plan: SyncPlan = await TimetableSyncService.previewFullSync(context, semester);
    return TimetableSyncService.applyFullSync(context, semester, plan);
  }

  /** Fetches and diffs remote data without writing anything. */
  static async previewFullSync(context: common.Context, semester: Semester): Promise<SyncPlan> {
    const term: string = semester.termCode.trim();
    if (term.length === 0) {
      throw new JxfwError('请先填写教务学期代码', JxfwErrorKind.PROTOCOL);
    }
    const client: JxfwClient = new JxfwClient();
    const lessons: JxfwLesson[] = await client.fetchAllLessons(term);
    if (lessons.length === 0) {
      throw new JxfwError('教务系统未返回该学期课表，可能尚未发布或登录已失效', JxfwErrorKind.PROTOCOL);
    }

    const remoteCourses: Course[] = [];
    const remoteKeys: string[] = [];
    const scheduledWeeks: number[] = [1];
    for (const lesson of lessons) {
      const course: Course | null = TimetableSyncService.toCourse(semester, term, lesson);
      if (course === null) {
        throw new JxfwError('教务课表包含无效课程，已取消本次同步', JxfwErrorKind.PROTOCOL);
      }
      if (remoteKeys.indexOf(course.id) >= 0) {
        continue;
      }
      remoteKeys.push(course.id);
      remoteCourses.push(course);
      for (const week of course.weeks) {
        if (scheduledWeeks.indexOf(week) < 0) {
          scheduledWeeks.push(week);
        }
      }
    }
    if (remoteCourses.length === 0) {
      throw new JxfwError('教务系统未返回有效课程，已取消本次同步', JxfwErrorKind.PROTOCOL);
    }

    // 覆盖远程课程实际排课的周次并集，每批 3 个并行抓取，每周只抓一次；
    // 单周失败不影响其它周，也不覆盖已有的其它周缓存内容。
    scheduledWeeks.sort((a: number, b: number) => a - b);
    const weekPool: Map<number, JxfwWeek> = new Map<number, JxfwWeek>();
    const batchSize: number = 3;
    for (let offset = 0; offset < scheduledWeeks.length; offset += batchSize) {
      const batch: number[] = scheduledWeeks.slice(offset, offset + batchSize);
      const results: (JxfwWeek | null)[] = await Promise.all(batch.map(
        async (week: number): Promise<JxfwWeek | null> => {
          try {
            return await client.fetchWeekData(term, week);
          } catch (error) {
            // 单周失败只损失该周授课内容，其它周继续。
            return null;
          }
        }));
      for (let index = 0; index < batch.length; index++) {
        const weekData: JxfwWeek | null = results[index];
        if (weekData !== null) {
          weekPool.set(batch[index], weekData);
        }
      }
    }
    const firstWeek: JxfwWeek | undefined = weekPool.get(1);
    const startDate: string = firstWeek === undefined ? '' : JxfwParser.firstMonday(firstWeek);
    TimetableSyncService.applyWeekContent(remoteCourses, weekPool);
    TimetableSyncService.assignColors(remoteCourses);
    let totalWeeks: number = 0;
    for (const course of remoteCourses) {
      for (const week of course.weeks) {
        if (week > totalWeeks && week <= 30) {
          totalWeeks = week;
        }
      }
    }

    const existing: Course[] = (await TimetableRepository.listCourses(context, semester.id))
      .filter((course: Course) => course.source === 'IMPORT');
    const tombstones: string[] = await TimetableRepository.listTombstones(context, semester.id);
    const add: Course[] = [];
    const update: Course[] = [];
    const remove: Course[] = [];

    for (const remote of remoteCourses) {
      if (tombstones.indexOf(remote.id) >= 0) {
        continue;
      }
      const current: Course | undefined =
        existing.find((course: Course) => course.id === remote.id);
      if (current === undefined) {
        add.push(remote);
        continue;
      }
      // 仅合并本次抓到的周；其它周内容与旧版未带周次的值都保留且不串用。
      const mergedContent: string = mergeCourseContents(current.content, remote.content);
      if (!TimetableSyncService.sameCourse(current, remote) || mergedContent !== current.content) {
        update.push({
          id: current.id,
          semesterId: current.semesterId,
          name: remote.name,
          teacher: remote.teacher,
          room: remote.room,
          weekday: remote.weekday,
          startPeriod: remote.startPeriod,
          endPeriod: remote.endPeriod,
          weeks: remote.weeks,
          colorKey: remote.colorKey,
          content: mergedContent,
          note: remote.note,
          source: 'IMPORT',
          createdAt: current.createdAt,
          updatedAt: current.updatedAt
        });
      }
    }

    for (const current of existing) {
      if (remoteKeys.indexOf(current.id) < 0 && tombstones.indexOf(current.id) < 0) {
        remove.push(current);
      }
    }

    const warnings: string[] = [];
    let exams: Event[] = [];
    let examsLoaded: boolean = false;
    try {
      const examList: JxfwExam[] = await client.fetchExamList(term);
      const parsedExams: Event[] = [];
      for (const exam of examList) {
        const event: Event | null = TimetableSyncService.toExamEvent(semester.id, term, exam);
        if (event === null) {
          throw new JxfwError('教务考试数据包含无效时间', JxfwErrorKind.PROTOCOL);
        }
        parsedExams.push(event);
      }
      exams = parsedExams;
      examsLoaded = true;
    } catch (error) {
      exams = [];
      examsLoaded = false;
      const message: string = error instanceof Error ? error.message : '考试数据同步失败';
      warnings.push(message);
    }

    return {
      add: add,
      update: update,
      remove: remove,
      exams: exams,
      examsLoaded: examsLoaded,
      hasRemoteCourses: remoteCourses.length > 0,
      startDate: startDate,
      totalWeeks: totalWeeks,
      warnings: warnings
    };
  }

  /** Writes a previewed plan and returns the stable summary used by the UI. */
  static async applyFullSync(
    context: common.Context,
    semester: Semester,
    plan: SyncPlan,
    tx?: relationalStore.Transaction
  ): Promise<SyncSummary> {
    if (tx !== undefined) {
      return TimetableSyncService.applyFullSyncInTx(context, semester, plan, tx);
    }
    return Database.transaction(context,
      (transaction: relationalStore.Transaction): Promise<SyncSummary> =>
        TimetableSyncService.applyFullSyncInTx(context, semester, plan, transaction));
  }

  private static async applyFullSyncInTx(
    context: common.Context,
    semester: Semester,
    plan: SyncPlan,
    tx: relationalStore.Transaction
  ): Promise<SyncSummary> {
    if (!plan.hasRemoteCourses) {
      throw new JxfwError('教务课表数据无效，已取消本次同步', JxfwErrorKind.PROTOCOL);
    }
    const current: Semester | null =
      await TimetableRepository.getSemester(context, semester.id, tx);
    if (current === null || current.termCode.trim() !== semester.termCode.trim()) {
      throw new JxfwError('学期已变更，已取消本次同步', JxfwErrorKind.PROTOCOL);
    }
    for (const course of plan.add) {
      await TimetableRepository.saveCourse(context,
        TimetableSyncService.copyCourseForSemester(course, semester.id), tx);
    }
    for (const course of plan.update) {
      await TimetableRepository.saveCourse(context,
        TimetableSyncService.copyCourseForSemester(course, semester.id), tx);
    }
    for (const course of plan.remove) {
      await TimetableRepository.deleteSyncedCourse(context, course.id, tx);
    }
    if (plan.examsLoaded) {
      const externalIds: string[] = [];
      for (const event of plan.exams) {
        const exam: Event = TimetableSyncService.copyEventForSemester(event, semester.id);
        await TimetableRepository.upsertEvent(context, exam, tx);
        externalIds.push(exam.externalId);
      }
      await TimetableRepository.deleteExamEventsExcept(context, semester.id, externalIds,
        semester.termCode, tx);
    }
    if (plan.startDate.length > 0 && plan.startDate !== semester.startDate) {
      await TimetableRepository.updateSemesterStartDate(context, semester.id, plan.startDate, tx);
    }
    if (plan.totalWeeks > semester.totalWeeks) {
      await TimetableRepository.updateSemesterTotalWeeks(context, semester.id, plan.totalWeeks, tx);
    }
    return {
      added: plan.add.length,
      updated: plan.update.length,
      deleted: plan.remove.length,
      exams: plan.exams.length,
      startDate: plan.startDate,
      warnings: plan.warnings
    };
  }

  /**
   * Rebuilds this week's exceptions from the jxfw weekly endpoint.
   * Week-level exceptions for synced courses are replaced by server truth.
   */
  static async syncWeek(
    context: common.Context,
    semester: Semester,
    week: number
  ): Promise<SyncSummary> {
    const term: string = semester.termCode.trim();
    if (term.length === 0) {
      throw new JxfwError('请先填写教务学期代码', JxfwErrorKind.PROTOCOL);
    }
    const client: JxfwClient = new JxfwClient();
    const weekData: JxfwWeek = await client.fetchWeekData(term, week);
    if (weekData.lessons.length === 0) {
      throw new JxfwError(`第 ${week} 周没有返回课程数据`, JxfwErrorKind.PROTOCOL);
    }
    if (TimetableSyncService.lessonsForWeek(weekData, week).length === 0) {
      throw new JxfwError(`第 ${week} 周返回的课程周次与请求不一致`, JxfwErrorKind.PROTOCOL);
    }
    return Database.transaction(context,
      (tx: relationalStore.Transaction): Promise<SyncSummary> =>
        TimetableSyncService.applyWeekInTx(context, semester, week, weekData, tx));
  }

  private static async applyWeekInTx(
    context: common.Context,
    semester: Semester,
    week: number,
    weekData: JxfwWeek,
    tx: relationalStore.Transaction
  ): Promise<SyncSummary> {
    const courses: Course[] = (await TimetableRepository.listCourses(context, semester.id, tx))
      .filter((course: Course) => course.source === 'IMPORT');
    const weekLessons: JxfwWeekLesson[] = TimetableSyncService.lessonsForWeek(weekData, week);
    const weekExceptions: CourseException[] =
      await TimetableRepository.listExceptions(context, semester.id, tx);
    const manualCourseIds: string[] = weekExceptions
      .filter((item: CourseException) => item.week === week && item.source === 'MANUAL')
      .map((item: CourseException) => item.courseId);
    await TimetableRepository.deleteExceptionsForWeek(context, semester.id, week, tx);

    let added: number = 0;
    let updated: number = 0;
    const warnings: string[] = [];
    const seenNames: string[] = [];
    for (const course of courses) {
      if (course.weeks.indexOf(week) < 0 || manualCourseIds.indexOf(course.id) >= 0) {
        continue;
      }
      const candidates: JxfwWeekLesson[] = weekLessons.filter((lesson: JxfwWeekLesson) =>
        JxfwParser.normalizeCourseName(lesson.kcmc) === course.name);
      let match: JxfwWeekLesson | undefined = candidates.find((lesson) => {
        const p = JxfwParser.periods(lesson.jcdm2);
        const w = Number.parseInt(lesson.xq, 10);
        return p.length > 0 && w === course.weekday &&
          p[0] === course.startPeriod && p[p.length - 1] === course.endPeriod;
      });
      if (match === undefined && candidates.length === 1) {
        match = candidates[0];
      }
      if (match === undefined && candidates.length > 1) {
        if (warnings.indexOf(course.name) < 0) {
          warnings.push(`同名课程存在多个时段，跳过：${course.name}`);
        }
        continue;
      }
      if (match === undefined) {
        if (course.weeks.indexOf(week) >= 0) {
          await TimetableRepository.saveException(context, {
            id: '',
            courseId: course.id,
            week: week,
            type: ExceptionType.CANCEL,
            newWeekday: 0,
            newStartPeriod: 0,
            newEndPeriod: 0,
            newRoom: '',
            note: '教务按周同步',
            source: 'SYNC',
            createdAt: 0,
            updatedAt: 0
          }, tx);
          added++;
        }
        continue;
      }
      seenNames.push(JxfwParser.normalizeCourseName(match.kcmc));
      const periods: number[] = JxfwParser.periods(match.jcdm2);
      const weekday: number = Number.parseInt(match.xq, 10);
      const room: string = JxfwParser.normalizeRoom(match.jxcdmc);
      if (periods.length === 0 || weekday < 1 || weekday > 7) {
        continue;
      }
      if (match.sknrjj.length > 0) {
        const nextContent: string = mergeCourseWeekContent(course.content, week, match.sknrjj);
        if (nextContent !== course.content) {
          await TimetableRepository.updateCourseContent(context, course.id, nextContent, tx);
        }
      }
      const roomChanged: boolean = room.length > 0 && !TimetableSyncService.sameRoom(course.room, room);
      const changed: boolean = weekday !== course.weekday ||
        periods[0] !== course.startPeriod ||
        periods[periods.length - 1] !== course.endPeriod ||
        roomChanged;
      if (changed) {
        await TimetableRepository.saveException(context, {
          id: '',
          courseId: course.id,
          week: week,
          type: ExceptionType.RESCHEDULE,
          newWeekday: weekday,
          newStartPeriod: periods[0],
          newEndPeriod: periods[periods.length - 1],
          newRoom: room,
          note: '教务按周同步',
          source: 'SYNC',
          createdAt: 0,
          updatedAt: 0
        }, tx);
        updated++;
      }
    }
    for (const lesson of weekLessons) {
      const lessonName: string = JxfwParser.normalizeCourseName(lesson.kcmc);
      if (seenNames.indexOf(lessonName) < 0 && warnings.indexOf(lessonName) < 0) {
        warnings.push(`未匹配课程：${lessonName}`);
      }
    }
    return {
      added: added,
      updated: updated,
      deleted: 0,
      exams: 0,
      startDate: weekData.days.length > 0 ? weekData.days[0].rq : '',
      warnings: warnings
    };
  }

  /**
   * 每门课只遍历自己的 weeks，并把该周 sknrjj 写入自己的周键；
   * 空周/缺失周不向其它周回退，已有其它周内容由合并函数保留。
   */
  private static applyWeekContent(courses: Course[], weeks: Map<number, JxfwWeek>): void {
    for (const course of courses) {
      const updates: Map<number, string> = new Map<number, string>();
      for (const week of course.weeks) {
        const data: JxfwWeek | undefined = weeks.get(week);
        if (data === undefined) {
          continue;
        }
        const match: JxfwWeekLesson | undefined =
          TimetableSyncService.matchWeekLesson(course, data, week);
        if (match !== undefined) {
          const content: string = match.sknrjj.trim();
          if (content.length > 0) {
            updates.set(week, content);
          }
        }
      }
      if (updates.size > 0) {
        course.content = mergeWeekContentUpdates(course.content, updates);
      }
    }
  }

  private static lessonsForWeek(weekData: JxfwWeek, week: number): JxfwWeekLesson[] {
    return weekData.lessons.filter((lesson: JxfwWeekLesson) =>
      TimetableSyncService.lessonBelongsToWeek(lesson, week));
  }

  /** zc 明确写了其它周次时不能把该条记录/授课内容串用给请求周（兼容数字/字符串）。 */
  private static lessonBelongsToWeek(lesson: JxfwWeekLesson, week: number): boolean {
    const raw: string = String(lesson.zc ?? '').trim();
    if (raw.length === 0) {
      return true;
    }
    const weeks: number[] = JxfwParser.weeks(raw);
    return weeks.indexOf(week) >= 0;
  }

  /** 名字 + 星期 + 节次精确匹配；不中时退让到星期重叠、最后退让到同名唯一。 */
  private static matchWeekLesson(
    course: Course,
    week: JxfwWeek,
    requestedWeek: number
  ): JxfwWeekLesson | undefined {
    const sameName: JxfwWeekLesson[] = TimetableSyncService.lessonsForWeek(week, requestedWeek)
      .filter((lesson: JxfwWeekLesson) =>
        JxfwParser.normalizeCourseName(lesson.kcmc) === course.name);
    if (sameName.length === 0) {
      return undefined;
    }
    const exact: JxfwWeekLesson | undefined = sameName.find((lesson: JxfwWeekLesson) => {
      const periods: number[] = JxfwParser.periods(lesson.jcdm2);
      const weekday: number = Number.parseInt(lesson.xq, 10);
      return periods.length > 0 && weekday === course.weekday &&
        periods[0] === course.startPeriod && periods[periods.length - 1] === course.endPeriod;
    });
    if (exact !== undefined) {
      return exact;
    }
    const overlapping: JxfwWeekLesson | undefined = sameName.find((lesson: JxfwWeekLesson) => {
      const periods: number[] = JxfwParser.periods(lesson.jcdm2);
      const weekday: number = Number.parseInt(lesson.xq, 10);
      if (periods.length === 0 || weekday !== course.weekday) {
        return false;
      }
      return periods[0] <= course.endPeriod && course.startPeriod <= periods[periods.length - 1];
    });
    if (overlapping !== undefined) {
      return overlapping;
    }
    return sameName.length === 1 ? sameName[0] : undefined;
  }

  /** Distinct colors for distinct course names; same course keeps one color. */
  private static assignColors(courses: Course[]): void {
    const names: string[] = [];
    for (const course of courses) {
      if (names.indexOf(course.name) < 0) {
        names.push(course.name);
      }
    }
    names.sort();
    for (const course of courses) {
      course.colorKey = names.indexOf(course.name) % CoursePalette.SIZE;
    }
  }

  private static toCourse(
    semester: Semester,
    term: string,
    lesson: JxfwLesson
  ): Course | null {
    const periods: number[] = JxfwParser.periods(lesson.jcdm2);
    const weeks: number[] = JxfwParser.weeks(lesson.zcs);
    const weekday: number = Number.parseInt(lesson.xq, 10);
    if (periods.length === 0 || weeks.length === 0 || weekday < 1 || weekday > 7) {
      return null;
    }
    const slot: string = `${weekday}-${periods[0]}-${periods[periods.length - 1]}`;
    const key: string = lesson.kcrwdm.trim().length > 0
      ? `${lesson.kcrwdm.trim()}-${slot}`
      : `${lesson.kcmc}-${slot}`;
    return {
      id: `jxfw:${term}:${key}`,
      semesterId: semester.id,
      name: JxfwParser.normalizeCourseName(lesson.kcmc),
      teacher: JxfwParser.cleanTeacher(lesson.teaxms).replace(/[,，]+/g, ' / ').replace(/\s*\/\s*$/, ''),
      room: JxfwParser.normalizeRoom(lesson.jxcdmcs),
      weekday: weekday,
      startPeriod: periods[0],
      endPeriod: periods[periods.length - 1],
      weeks: weeks,
      colorKey: JxfwParser.colorKey(lesson.kcmc),
      content: lesson.sknrjj.trim(),
      note: lesson.jxbmc,
      source: 'IMPORT',
      createdAt: 0,
      updatedAt: 0
    };
  }

  private static toExamEvent(
    semesterId: string,
    term: string,
    exam: JxfwExam
  ): Event | null {
    const times: number[] = JxfwParser.examTimes(exam.ksrq, exam.kssj);
    if (times[0] <= 0 || times[1] <= times[0]) {
      return null;
    }
    const place: string = exam.kscdmc.trim();
    return {
      id: '',
      semesterId: semesterId,
      title: `${exam.kcmc} 考试`,
      startTime: times[0],
      endTime: times[1],
      allDay: false,
      location: place,
      note: `${exam.ksaplxmc}${exam.xqmc.length > 0 ? ' · ' + exam.xqmc : ''}`,
      category: 'EXAM',
      source: 'IMPORT',
      externalId: `jxfw-exam:${term}:${exam.ksrcdm}`,
      createdAt: 0,
      updatedAt: 0
    };
  }

  private static sameCourse(a: Course, b: Course): boolean {
    return a.name === b.name &&
      a.teacher === b.teacher &&
      a.room === b.room &&
      a.weekday === b.weekday &&
      a.startPeriod === b.startPeriod &&
      a.endPeriod === b.endPeriod &&
      a.note === b.note &&
      a.colorKey === b.colorKey &&
      TimetableSyncService.sameNumbers(a.weeks, b.weeks);
  }

  private static copyCourseForSemester(course: Course, semesterId: string): Course {
    return {
      id: course.id,
      semesterId: semesterId,
      name: course.name,
      teacher: course.teacher,
      room: course.room,
      weekday: course.weekday,
      startPeriod: course.startPeriod,
      endPeriod: course.endPeriod,
      weeks: course.weeks.slice(),
      colorKey: course.colorKey,
      content: course.content,
      note: course.note,
      source: course.source,
      createdAt: course.createdAt,
      updatedAt: course.updatedAt
    };
  }

  private static copyEventForSemester(event: Event, semesterId: string): Event {
    return {
      id: event.id,
      semesterId: semesterId,
      title: event.title,
      startTime: event.startTime,
      endTime: event.endTime,
      allDay: event.allDay,
      location: event.location,
      note: event.note,
      category: event.category,
      source: event.source,
      externalId: event.externalId,
      createdAt: event.createdAt,
      updatedAt: event.updatedAt
    };
  }

  private static sameRoom(base: string, weekly: string): boolean {
    if (weekly.length === 0) {
      return true;
    }
    const baseRooms: string[] = base.split(' / ');
    const weeklyRooms: string[] = weekly.split(' / ');
    for (const room of weeklyRooms) {
      if (room.length > 0 && baseRooms.indexOf(room) < 0) {
        return false;
      }
    }
    return true;
  }

  private static sameNumbers(a: number[], b: number[]): boolean {
    if (a.length !== b.length) {
      return false;
    }
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) {
        return false;
      }
    }
    return true;
  }
}
