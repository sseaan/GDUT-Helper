import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { Database } from '../../data/Database';
import { TimetableRepository } from '../../data/TimetableRepository';
import {
  COURSE_SOURCE_MANUAL,
  Course,
  CourseException,
  ExceptionType,
  Period,
  Semester
} from '../../domain/model/TimetableModels';
import { TimetableState } from '../../state/TimetableState';
import {
  WORK_STUDY_DEFAULT_COURSE_TITLE,
  WORK_STUDY_DEFAULT_EVALUATION,
  WORK_STUDY_SHIFT_ID_PREFIX,
  WorkStudyAdapter,
  WorkStudyAddShiftDraft,
  WorkStudyBrief,
  WorkStudyDelta,
  WorkStudyError,
  WorkStudyErrorKind,
  WorkStudyJobApplication,
  WorkStudyMonthCache,
  WorkStudyMonthSummary,
  WorkStudyRefreshResult,
  WorkStudyRemoteMonth,
  WorkStudySettings,
  WorkStudySnapshot,
  WorkStudySubmitOutcome,
  WorkStudySubmitPreview,
  WorkStudySubmitResult,
  WorkStudyTimesheetItem,
  WorkStudyUndoToken
} from './WorkStudyModels';
import {
  isIsoDate,
  isValidMonth,
  normalizeBrief,
  normalizeBriefValue,
  eligibleOnDutyJobs,
  occurrencesForMonth,
  planLocalToCloudSync,
  resolveJobApplication,
  summarizeMonth,
  todayIsoLocal
} from './WorkStudyLogic';
import { WorkStudySettingsStore } from './WorkStudySettings';

export interface WorkStudyMonthData {
  snapshot: WorkStudySnapshot;
  summary: WorkStudyMonthSummary;
}

function bumpTimetable(): void {
  try {
    TimetableState.bump();
  } catch (error) {
    // Headless/unit-test contexts may not install AppStorage.
  }
}

function cloneException(exception: CourseException): CourseException {
  return {
    id: exception.id,
    courseId: exception.courseId,
    week: exception.week,
    type: exception.type,
    newWeekday: exception.newWeekday,
    newStartPeriod: exception.newStartPeriod,
    newEndPeriod: exception.newEndPeriod,
    newRoom: exception.newRoom,
    note: exception.note,
    source: exception.source,
    createdAt: exception.createdAt,
    updatedAt: exception.updatedAt
  };
}

function copyItem(item: WorkStudyTimesheetItem): WorkStudyTimesheetItem {
  return {
    id: item.id,
    jobApplicationId: item.jobApplicationId,
    workDate: item.workDate,
    timeSequence: item.timeSequence.slice(),
    evaluation: item.evaluation,
    workingHours: item.workingHours
  };
}

function sumItemHours(items: WorkStudyTimesheetItem[]): number {
  let total: number = 0;
  for (const item of items) {
    total += normalizeBriefValue(item.workingHours);
  }
  return total;
}

function distinctDates(items: WorkStudyTimesheetItem[]): number {
  const dates: Set<string> = new Set<string>();
  for (const item of items) {
    dates.add(item.workDate);
  }
  return dates.size;
}

function normalizeRemoteMonth(
  raw: WorkStudyRemoteMonth,
  month: string,
  jobApplicationId: string,
  jobName: string,
  accountId: string,
  settings: WorkStudySettings
): WorkStudyMonthCache {
  const brief: WorkStudyBrief = normalizeBrief(raw.brief);
  const hourlyWage: number = brief.hourlyWage > 0 ? brief.hourlyWage
    : (settings.hourlyWage > 0 ? settings.hourlyWage : 0);
  const items: WorkStudyTimesheetItem[] = [];
  if (Array.isArray(raw.items)) {
    for (const item of raw.items) {
      if (item !== null && item !== undefined && isIsoDate(item.workDate)) {
        items.push(copyItem(item));
      }
    }
  }
  const briefHours: number = brief.workingHours > 0 ? brief.workingHours : sumItemHours(items);
  const briefWage: number = brief.wage > 0 ? brief.wage : briefHours * hourlyWage;
  const rawName: string = typeof raw.jobName === 'string' ? raw.jobName.trim() : '';
  return {
    month: month,
    jobApplicationId: jobApplicationId,
    jobName: rawName.length > 0 ? rawName : jobName,
    brief: {
      workDays: brief.workDays > 0 ? brief.workDays : distinctDates(items),
      hourlyWage: hourlyWage,
      workingHours: briefHours,
      wage: briefWage
    },
    items: items,
    accountId: accountId,
    lastSyncAt: Date.now()
  };
}

function recomputeBrief(
  items: WorkStudyTimesheetItem[],
  fallbackHourlyWage: number
): WorkStudyBrief {
  const hours: number = sumItemHours(items);
  const hourlyWage: number = fallbackHourlyWage > 0 ? fallbackHourlyWage : 0;
  return {
    workDays: distinctDates(items),
    hourlyWage: hourlyWage,
    workingHours: hours,
    wage: hours * hourlyWage
  };
}

function errorMessage(error: Object, fallback: string): string {
  if (error instanceof Error && error.message.trim().length > 0) {
    return error.message;
  }
  return fallback;
}

function buildAllDatesDelta(snapshot: WorkStudySnapshot, month: string): WorkStudyDelta {
  const shifts = occurrencesForMonth(snapshot, month, WORK_STUDY_DEFAULT_COURSE_TITLE);
  const dates: string[] = [];
  for (const shift of shifts) {
    if (dates.indexOf(shift.date) < 0) {
      dates.push(shift.date);
    }
  }
  dates.sort((a: string, b: string) => a < b ? -1 : (a > b ? 1 : 0));
  return { addedDates: dates, emptiedDates: [] };
}

/**
 * Local-first work-study service: local shift add/cancel/undo, monthly
 * summaries, cache-backed cloud comparison, preview and confirmed additive
 * reporting. Remote access is always through an injected adapter; the default
 * runtime adapter is unavailable and never performs network I/O.
 */
export class WorkStudyService {
  static async loadSnapshot(context: common.Context): Promise<WorkStudySnapshot> {
    return Database.transaction(context,
      async (tx: relationalStore.Transaction): Promise<WorkStudySnapshot> => {
        const semester: Semester | null =
          await TimetableRepository.getCurrentSemester(context, tx);
        if (semester === null) {
          return { semester: null, courses: [], exceptions: [], periods: [] };
        }
        const courses: Course[] =
          await TimetableRepository.listCourses(context, semester.id, tx);
        const exceptions: CourseException[] =
          await TimetableRepository.listExceptions(context, semester.id, tx);
        const periods: Period[] =
          await TimetableRepository.listPeriods(context, semester.id, tx);
        return {
          semester: semester,
          courses: courses,
          exceptions: exceptions,
          periods: periods
        };
      });
  }

  static async loadMonthData(
    context: common.Context,
    month: string,
    settings: WorkStudySettings,
    now: Date = new Date()
  ): Promise<WorkStudyMonthData> {
    const snapshot: WorkStudySnapshot = await WorkStudyService.loadSnapshot(context);
    const summary: WorkStudyMonthSummary = summarizeMonth(
      snapshot, month, settings.hourlyWage, WORK_STUDY_DEFAULT_COURSE_TITLE,
      settings.onePeriodOneHour, now);
    return { snapshot: snapshot, summary: summary };
  }

  static async addLocalShift(
    context: common.Context,
    draft: WorkStudyAddShiftDraft
  ): Promise<Course> {
    const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
    if (semester === null) {
      throw new Error('请先创建当前学期');
    }
    const name: string = typeof draft.name === 'string' ? draft.name.trim() : '';
    if (name.length === 0) {
      throw new Error('请填写排班名称');
    }
    const weekday: number = draft.weekday;
    const startPeriod: number = draft.startPeriod;
    const endPeriod: number = draft.endPeriod;
    if (!Number.isInteger(weekday) || weekday < 1 || weekday > 7) {
      throw new Error('星期无效');
    }
    if (!Number.isInteger(startPeriod) || !Number.isInteger(endPeriod) ||
      startPeriod < 1 || endPeriod > 12 || startPeriod > endPeriod) {
      throw new Error('节次无效');
    }
    const maxWeeks: number = Number.isInteger(semester.totalWeeks) && semester.totalWeeks > 0
      ? Math.min(semester.totalWeeks, 30) : 30;
    const weeks: number[] = [];
    if (Array.isArray(draft.weeks)) {
      for (const raw of draft.weeks) {
        if (Number.isInteger(raw) && raw >= 1 && raw <= maxWeeks && weeks.indexOf(raw) < 0) {
          weeks.push(raw);
        }
      }
    }
    weeks.sort((a: number, b: number) => a - b);
    if (weeks.length === 0) {
      throw new Error('请至少选择一个有效周次');
    }
    const now: number = Date.now();
    const id: string = `${WORK_STUDY_SHIFT_ID_PREFIX}${util.generateRandomUUID()}`;
    const course: Course = {
      id: id,
      semesterId: semester.id,
      name: name,
      teacher: typeof draft.teacher === 'string' ? draft.teacher.trim() : '',
      room: typeof draft.room === 'string' ? draft.room.trim() : '',
      weekday: weekday,
      startPeriod: startPeriod,
      endPeriod: endPeriod,
      weeks: weeks,
      colorKey: 0,
      content: '',
      note: typeof draft.note === 'string' ? draft.note.trim() : '',
      source: COURSE_SOURCE_MANUAL,
      createdAt: now,
      updatedAt: 0
    };
    const savedId: string = await TimetableRepository.saveCourse(context, course);
    bumpTimetable();
    if (savedId.length > 0 && savedId !== id) {
      course.id = savedId;
    }
    return course;
  }

  static async cancelShiftOccurrence(
    context: common.Context,
    courseId: string,
    date: string
  ): Promise<WorkStudyUndoToken> {
    if (typeof courseId !== 'string' || courseId.trim().length === 0) {
      throw new Error('缺少排班课程');
    }
    if (!isIsoDate(date)) {
      throw new Error('排班日期无效');
    }
    const snapshot: WorkStudySnapshot = await WorkStudyService.loadSnapshot(context);
    if (snapshot.semester === null) {
      throw new Error('当前没有学期');
    }
    const month: string = date.substring(0, 7);
    const shifts = occurrencesForMonth(snapshot, month, WORK_STUDY_DEFAULT_COURSE_TITLE);
    let week: number = 0;
    for (const shift of shifts) {
      if (shift.courseId === courseId && shift.date === date) {
        week = shift.week;
        break;
      }
    }
    if (week <= 0) {
      throw new Error('未找到可请假的排班，可能已请假或已调整');
    }
    const existing: CourseException | null =
      await TimetableRepository.getException(context, courseId, week);
    const previous: CourseException | null = existing === null ? null : cloneException(existing);
    const exception: CourseException = {
      id: '',
      courseId: courseId,
      week: week,
      type: ExceptionType.CANCEL,
      newWeekday: 0,
      newStartPeriod: 0,
      newEndPeriod: 0,
      newRoom: '',
      note: '请假',
      source: COURSE_SOURCE_MANUAL,
      createdAt: 0,
      updatedAt: 0
    };
    const exceptionId: string =
      await TimetableRepository.saveException(context, exception);
    bumpTimetable();
    return {
      courseId: courseId,
      week: week,
      date: date,
      previous: previous,
      exceptionId: exceptionId
    };
  }

  static async undoCancelShift(
    context: common.Context,
    token: WorkStudyUndoToken
  ): Promise<void> {
    if (token === null || token === undefined || typeof token.courseId !== 'string' ||
      !Number.isInteger(token.week) || token.week <= 0) {
      throw new Error('撤销状态无效');
    }
    const current: CourseException | null =
      await TimetableRepository.getException(context, token.courseId, token.week);
    if (current === null || current.id !== token.exceptionId ||
      current.type !== ExceptionType.CANCEL) {
      throw new Error('请假状态已变化，无法撤销');
    }
    if (token.previous !== null && token.previous !== undefined) {
      await TimetableRepository.saveException(context, cloneException(token.previous));
    } else {
      await TimetableRepository.deleteExceptionById(context, token.exceptionId);
    }
    bumpTimetable();
  }

  static async refreshMonth(
    context: common.Context,
    month: string,
    adapter: WorkStudyAdapter | null
  ): Promise<WorkStudyRefreshResult> {
    if (!isValidMonth(month)) {
      return {
        month: month,
        remote: null,
        fromCache: false,
        supported: false,
        error: '月份格式应为 YYYY-MM',
        lastSyncAt: 0
      };
    }
    const cached: WorkStudyMonthCache | null =
      await WorkStudySettingsStore.loadMonth(context, month);
    if (adapter === null || adapter === undefined || !adapter.isSupported()) {
      return {
        month: month,
        remote: cached,
        fromCache: cached !== null,
        supported: false,
        error: cached !== null
          ? '云端接口尚未接入，当前显示离线缓存'
          : '云端接口尚未接入，请通过学校融合门户核对并使用手工核对清单',
        lastSyncAt: cached === null ? 0 : cached.lastSyncAt
      };
    }
    try {
      const settings: WorkStudySettings = await WorkStudySettingsStore.load(context);
      const jobs: WorkStudyJobApplication[] = await adapter.fetchJobs(50);
      const configuredJobId: string = settings.jobId.trim();
      const job: WorkStudyJobApplication | null =
        resolveJobApplication(jobs, configuredJobId);
      if (job === null) {
        const eligible: WorkStudyJobApplication[] = eligibleOnDutyJobs(jobs);
        if (configuredJobId.length === 0 && eligible.length > 1) {
          throw new WorkStudyError(
            '存在多个在岗岗位，请在勤工俭学设置中填写岗位 ID 后再核对',
            WorkStudyErrorKind.JOB);
        }
        throw new WorkStudyError(
          '未找到可自助报送的在岗岗位（需 status=on-duty 且 job.is_self_report=true）',
          WorkStudyErrorKind.JOB);
      }
      const accountId: string = await WorkStudySettingsStore.currentAccount(context);
      if (accountId.length === 0) {
        throw new WorkStudyError('未找到当前统一认证账号，不能保存或复用云端缓存',
          WorkStudyErrorKind.CREDENTIALS);
      }
      const applicationId: string = job.id.length > 0 ? job.id : job.jobId;
      const raw: WorkStudyRemoteMonth = await adapter.fetchTimesheet(month, applicationId);
      const cache: WorkStudyMonthCache = normalizeRemoteMonth(
        raw, month, applicationId, job.jobName, accountId, settings);
      await WorkStudySettingsStore.saveMonth(context, cache);
      return {
        month: month,
        remote: cache,
        fromCache: false,
        supported: true,
        error: '',
        lastSyncAt: cache.lastSyncAt
      };
    } catch (error) {
      const message: string = errorMessage(
        error as Object, '核对云端工时失败，请稍后重试');
      return {
        month: month,
        remote: cached,
        fromCache: cached !== null,
        supported: true,
        error: message,
        lastSyncAt: cached === null ? 0 : cached.lastSyncAt
      };
    }
  }

  static async previewSubmission(
    context: common.Context,
    month: string,
    includeFuture: boolean,
    onePeriodOneHour: boolean,
    evaluation: string,
    remote: WorkStudyMonthCache | null,
    now: Date = new Date()
  ): Promise<WorkStudySubmitPreview> {
    const settings: WorkStudySettings = await WorkStudySettingsStore.load(context);
    const snapshot: WorkStudySnapshot = await WorkStudyService.loadSnapshot(context);
    const today: string = todayIsoLocal(now);
    const evalValue: string = typeof evaluation === 'string' && evaluation.trim().length > 0
      ? evaluation.trim() : WORK_STUDY_DEFAULT_EVALUATION;
    const hourlyWage: number = settings.hourlyWage;
    const summary: WorkStudyMonthSummary = summarizeMonth(
      snapshot, month, hourlyWage, WORK_STUDY_DEFAULT_COURSE_TITLE,
      onePeriodOneHour, now);
    const delta: WorkStudyDelta = buildAllDatesDelta(snapshot, month);
    const remoteItems: WorkStudyTimesheetItem[] = remote === null ? [] : remote.items;
    const remoteHours: number = remote === null ? 0 : remote.brief.workingHours;
    const plan = planLocalToCloudSync(
      snapshot, month, delta, remoteItems, hourlyWage, onePeriodOneHour,
      today, WORK_STUDY_DEFAULT_COURSE_TITLE, remoteHours, evalValue, includeFuture);
    return {
      month: month,
      today: today,
      includeFuture: includeFuture,
      onePeriodOneHour: onePeriodOneHour,
      evaluation: evalValue,
      hourlyWage: hourlyWage,
      remoteKnown: remote !== null && remote.jobApplicationId.trim().length > 0,
      jobName: remote === null ? '' : remote.jobName,
      jobApplicationId: remote === null ? '' : remote.jobApplicationId,
      summary: summary,
      plan: plan
    };
  }

  static async confirmSubmission(
    context: common.Context,
    month: string,
    includeFuture: boolean,
    onePeriodOneHour: boolean,
    evaluation: string,
    adapter: WorkStudyAdapter | null,
    now: Date = new Date()
  ): Promise<WorkStudySubmitOutcome> {
    if (!isValidMonth(month)) {
      throw new WorkStudyError('月份格式应为 YYYY-MM', WorkStudyErrorKind.PROTOCOL);
    }
    if (adapter === null || adapter === undefined || !adapter.isSupported()) {
      throw new WorkStudyError(
        '学工系统接口尚未接入，不能写入云端；请复制核对清单到官方入口手工填报',
        WorkStudyErrorKind.UNSUPPORTED);
    }
    const fresh: WorkStudyRefreshResult =
      await WorkStudyService.refreshMonth(context, month, adapter);
    if (fresh.error.length > 0 || fresh.remote === null || fresh.fromCache) {
      throw new WorkStudyError(
        `无法核对云端最新工时，未执行报送${fresh.error.length > 0 ? '：' + fresh.error : ''}`,
        WorkStudyErrorKind.NETWORK);
    }
    const remote: WorkStudyMonthCache = fresh.remote;
    if (remote.jobApplicationId.trim().length === 0) {
      throw new WorkStudyError('尚未取得岗位申请 ID，不能报送', WorkStudyErrorKind.JOB);
    }
    const preview: WorkStudySubmitPreview = await WorkStudyService.previewSubmission(
      context, month, includeFuture, onePeriodOneHour, evaluation, remote, now);
    const plan = preview.plan;
    if (!plan.allowed) {
      throw new WorkStudyError(plan.reason, WorkStudyErrorKind.GATE);
    }
    if (plan.toSubmit.length === 0) {
      return {
        submittedCount: 0,
        entries: [],
        remote: remote,
        message: '没有需要补报的日期'
      };
    }
    let result: WorkStudySubmitResult;
    try {
      result = await adapter.submitEntries(
        month, remote.jobApplicationId, plan.toSubmit, plan.localHours);
    } catch (error) {
      throw new WorkStudyError(
        `报送结果未确认，请刷新云端核对后再决定是否补报：${errorMessage(error as Object, '请稍后重试')}`,
        WorkStudyErrorKind.SUBMIT);
    }
    if (result === null || result === undefined ||
      typeof result.submittedCount !== 'number' ||
      !Number.isInteger(result.submittedCount) || result.submittedCount < 0) {
      throw new WorkStudyError('报送结果未明确确认，请刷新云端核对',
        WorkStudyErrorKind.SUBMIT);
    }
    const submittedCount: number = result.submittedCount;
    if (submittedCount !== plan.toSubmit.length) {
      throw new WorkStudyError(
        `报送确认数量（${submittedCount}）与计划（${plan.toSubmit.length}）不一致，请刷新云端核对，不会自动重试`,
        WorkStudyErrorKind.SUBMIT);
    }
    const settings: WorkStudySettings = await WorkStudySettingsStore.load(context);
    let updatedItems: WorkStudyTimesheetItem[] = [];
    let fetchedBrief: WorkStudyBrief | null = null;
    let fetchedJobName: string = '';
    if (result.timesheet !== undefined && Array.isArray(result.timesheet) &&
      result.timesheet.length > 0) {
      for (const item of result.timesheet) {
        updatedItems.push(copyItem(item));
      }
      if (result.brief !== undefined && result.brief !== null) {
        fetchedBrief = normalizeBrief(result.brief);
      }
    } else {
      try {
        const fetched: WorkStudyRemoteMonth =
          await adapter.fetchTimesheet(month, remote.jobApplicationId);
        if (Array.isArray(fetched.items) && fetched.items.length > 0) {
          for (const item of fetched.items) {
            updatedItems.push(copyItem(item));
          }
          fetchedBrief = normalizeBrief(fetched.brief);
          fetchedJobName = fetched.jobName;
        }
      } catch (error) {
        // Fall back to merging submitted entries below so dates cannot be resubmitted.
      }
    }
    if (updatedItems.length === 0) {
      const dates: Set<string> = new Set<string>();
      for (const item of remote.items) {
        dates.add(item.workDate);
        updatedItems.push(copyItem(item));
      }
      for (const entry of plan.toSubmit) {
        if (dates.has(entry.workDate)) {
          continue;
        }
        dates.add(entry.workDate);
        updatedItems.push({
          id: `local-submitted:${month}:${entry.workDate}`,
          jobApplicationId: remote.jobApplicationId,
          workDate: entry.workDate,
          timeSequence: entry.timeSequence.slice(),
          evaluation: entry.evaluation,
          workingHours: entry.workingHours
        });
      }
    }
    const fallbackHourlyWage: number = fetchedBrief !== null && fetchedBrief.hourlyWage > 0
      ? fetchedBrief.hourlyWage
      : (remote.brief.hourlyWage > 0 ? remote.brief.hourlyWage : settings.hourlyWage);
    const brief: WorkStudyBrief = fetchedBrief !== null
      ? fetchedBrief : recomputeBrief(updatedItems, fallbackHourlyWage);
    const updated: WorkStudyMonthCache = {
      month: month,
      jobApplicationId: remote.jobApplicationId,
      jobName: remote.jobName.length > 0 ? remote.jobName : fetchedJobName,
      brief: brief,
      items: updatedItems,
      accountId: remote.accountId,
      lastSyncAt: Date.now()
    };
    await WorkStudySettingsStore.saveMonth(context, updated);
    return {
      submittedCount: submittedCount,
      entries: plan.toSubmit,
      remote: updated,
      message: submittedCount > 0 ? `已补报 ${submittedCount} 天` : '没有需要补报的日期'
    };
  }
}
