import {
  Course,
  CourseException,
  Period,
  Semester
} from '../../domain/model/TimetableModels';

export const WORK_STUDY_DEFAULT_HOURLY_WAGE: number = 23.7;
export const WORK_STUDY_DEFAULT_COURSE_TITLE: string = '排班';
export const WORK_STUDY_SHIFT_ID_PREFIX: string = 'shift:';
export const WORK_STUDY_DEFAULT_EVALUATION: string = 'well';
export const WORK_STUDY_OFFICIAL_PORTAL_URL: string = 'https://ehall.gdut.edu.cn/index.html#/';
export const WORK_STUDY_MAX_CACHED_MONTHS: number = 24;
export const WORK_STUDY_FRESH_MS: number = 60 * 1000;
export const WORK_STUDY_GATE_EPSILON: number = 0.0001;

/** One consistent local timetable snapshot used by all work-study calculations. */
export interface WorkStudySnapshot {
  semester: Semester | null;
  courses: Course[];
  exceptions: CourseException[];
  periods?: Period[];
}

export enum WorkStudyPhase {
  IDLE = 'IDLE',
  LOADING = 'LOADING',
  SUBMITTING = 'SUBMITTING',
  ERROR = 'ERROR'
}

export enum WorkStudyErrorKind {
  UNSUPPORTED = 'UNSUPPORTED',
  NETWORK = 'NETWORK',
  CREDENTIALS = 'CREDENTIALS',
  SESSION = 'SESSION',
  PROTOCOL = 'PROTOCOL',
  JOB = 'JOB',
  REMOTE_REQUIRED = 'REMOTE_REQUIRED',
  GATE = 'GATE',
  SUBMIT = 'SUBMIT'
}

export class WorkStudyError extends Error {
  readonly kind: WorkStudyErrorKind;

  constructor(message: string, kind: WorkStudyErrorKind = WorkStudyErrorKind.PROTOCOL) {
    super(message);
    this.kind = kind;
  }
}

export interface WorkStudyStudentInfo {
  name: string;
  studentNumber: string;
}

export interface WorkStudyJobApplication {
  id: string;
  jobId: string;
  jobName: string;
  status: string;
  isSelfReport: boolean;
  createdAt: string;
  updatedAt: string;
}

export interface WorkStudyTimesheetItem {
  id: string;
  jobApplicationId: string;
  workDate: string;
  timeSequence: string[];
  evaluation: string;
  workingHours: number;
}

export interface WorkStudyBrief {
  workDays: number;
  hourlyWage: number;
  workingHours: number;
  wage: number;
}

/** Raw cloud month payload returned by an adapter (without local cache timestamp). */
export interface WorkStudyRemoteMonth {
  month: string;
  jobApplicationId: string;
  jobName: string;
  brief: WorkStudyBrief;
  items: WorkStudyTimesheetItem[];
}

/** Cached cloud month; only kept on device and never written to logs or backups. */
export interface WorkStudyMonthCache extends WorkStudyRemoteMonth {
  accountId: string;
  lastSyncAt: number;
}

export interface WorkStudySubmitEntry {
  workDate: string;
  timeSequence: string[];
  evaluation: string;
  workingHours: number;
}

export interface WorkStudySubmitResult {
  submittedCount: number;
  timesheet: WorkStudyTimesheetItem[];
  brief?: WorkStudyBrief | null;
}

/**
 * Cloud adapter contract. Implementations own authentication/session details;
 * this module never stores credentials and never logs personal timesheets.
 */
export interface WorkStudyAdapter {
  isSupported(): boolean;
  resetSession(): void;
  fetchBaseInfo(): Promise<WorkStudyStudentInfo>;
  fetchJobs(pageSize: number): Promise<WorkStudyJobApplication[]>;
  fetchTimesheet(month: string, jobApplicationId: string): Promise<WorkStudyRemoteMonth>;
  submitEntries(
    month: string,
    jobApplicationId: string,
    entries: WorkStudySubmitEntry[],
    localTotalHours: number
  ): Promise<WorkStudySubmitResult>;
}

export interface WorkStudySettings {
  hourlyWage: number;
  jobId: string;
  onePeriodOneHour: boolean;
}

export interface WorkStudyShift {
  courseId: string;
  courseName: string;
  date: string;
  week: number;
  weekday: number;
  startPeriod: number;
  endPeriod: number;
  periodCount: number;
  startTime: string;
  endTime: string;
  startMinutes: number;
  endMinutes: number;
  hours: number;
  room: string;
  teacher: string;
  exceptionType: string;
  note: string;
  worked: boolean;
}

export interface WorkStudyMonthSummary {
  month: string;
  hourlyWage: number;
  workedHours: number;
  workedWage: number;
  totalHours: number;
  estimatedWage: number;
  shifts: WorkStudyShift[];
}

export interface WorkStudyDelta {
  addedDates: string[];
  emptiedDates: string[];
}

export interface WorkStudySyncPlan {
  allowed: boolean;
  reason: string;
  localHours: number;
  remoteHours: number;
  existingDates: string[];
  toSubmit: WorkStudySubmitEntry[];
  toDeleteIds: string[];
}

export interface WorkStudyCompareResult {
  remoteHours: number;
  localHours: number;
  isMatched: boolean;
}

export interface WorkStudyRefreshResult {
  month: string;
  remote: WorkStudyMonthCache | null;
  fromCache: boolean;
  supported: boolean;
  error: string;
  lastSyncAt: number;
}

export interface WorkStudySubmitPreview {
  month: string;
  today: string;
  includeFuture: boolean;
  onePeriodOneHour: boolean;
  evaluation: string;
  hourlyWage: number;
  remoteKnown: boolean;
  jobName: string;
  jobApplicationId: string;
  summary: WorkStudyMonthSummary;
  plan: WorkStudySyncPlan;
}

export interface WorkStudySubmitOutcome {
  submittedCount: number;
  entries: WorkStudySubmitEntry[];
  remote: WorkStudyMonthCache | null;
  message: string;
}

export interface WorkStudyUndoToken {
  courseId: string;
  week: number;
  date: string;
  previous: CourseException | null;
  exceptionId: string;
}

export interface WorkStudyAddShiftDraft {
  name: string;
  weekday: number;
  startPeriod: number;
  endPeriod: number;
  weeks: number[];
  room: string;
  teacher: string;
  note: string;
}

export function emptyBrief(): WorkStudyBrief {
  return { workDays: 0, hourlyWage: 0, workingHours: 0, wage: 0 };
}

export function emptyMonthSummary(
  month: string,
  hourlyWage: number
): WorkStudyMonthSummary {
  return {
    month: month,
    hourlyWage: hourlyWage,
    workedHours: 0,
    workedWage: 0,
    totalHours: 0,
    estimatedWage: 0,
    shifts: []
  };
}

export function defaultWorkStudySettings(): WorkStudySettings {
  return {
    hourlyWage: WORK_STUDY_DEFAULT_HOURLY_WAGE,
    jobId: '',
    onePeriodOneHour: false
  };
}
