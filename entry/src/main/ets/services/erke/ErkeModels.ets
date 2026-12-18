/**
 * 第二课堂（二课 / 素拓）领域模型。
 *
 * 数据来自 erke.gdut.edu.cn 的原生 REST 接口；所有时间字段在解析层统一
 * 归一化为真实 epoch 毫秒（Asia/Shanghai 墙钟文本按 +08:00 解释）。
 */

export enum ErkeErrorKind {
  NETWORK = 'NETWORK',
  CREDENTIALS = 'CREDENTIALS',
  CAPTCHA = 'CAPTCHA',
  SMS = 'SMS',
  SESSION = 'SESSION',
  PROTOCOL = 'PROTOCOL',
  UNSUPPORTED = 'UNSUPPORTED'
}

export class ErkeError extends Error {
  readonly kind: ErkeErrorKind;

  constructor(message: string, kind: ErkeErrorKind = ErkeErrorKind.PROTOCOL) {
    super(message);
    this.name = 'ErkeError';
    this.kind = kind;
  }
}

/** 已确认的二课站点与 CAS 入口。 */
export const ERKE_BASE_URL: string = 'https://erke.gdut.edu.cn';
export const ERKE_CAS_SERVICE: string = 'https://erke.gdut.edu.cn/cgi/cas-login';
export const ERKE_SESSION_COOKIE: string = 'student-token';

/** 活动广场分页与首屏自动翻页上限（与公开客户端行为一致）。 */
export const ERKE_PAGE_SIZE: number = 45;
export const ERKE_SQUARE_MAX_AUTO_PAGES: number = 4;
export const ERKE_SQUARE_MIN_VISIBLE: number = 10;

/** 已确认路径；POST 报名请求体尚未核实，默认不发送。 */
export const ERKE_OVERVIEW_PATH: string = '/api/student/dashboard/index';
export const ERKE_COURSE_PATH: string = '/api/student/dashboard/course';
export const ERKE_PERIOD_PATH: string = '/api/student/dashboard/period';
export const ERKE_MY_ACTIVITY_PATH: string = '/api/student/activity/my';
export const ERKE_SQUARE_ACTIVITY_PATH: string = '/api/student/activity';
export const ERKE_PARTICIPATE_RECORD_PATH: string = '/api/student/activity/participate/record';
export const ERKE_APPLY_PATH: string = '/api/student/activity/apply';

export const ERKE_CAMPUS_ALL: number = 0;
export const ERKE_KNOWN_CAMPUS_IDS: number[] = [1, 2, 3, 4, 5];

export interface ErkeOverview {
  studentName: string;
  campusId: number;
  entryYear: number;
  status: string;
  collegeName: string;
  majorName: string;
  yearLimit: number;
  totalPeriods: number;
  activitiesCount: number;
  labourPeriods: number;
  canUseLabour: boolean;
}

export interface ErkeModuleRule {
  /** 入学后第几年（接口 school_year）。 */
  schoolYear: number;
  /** 1 第一学期，2 第二学期（接口 term）。 */
  term: number;
  requiredPeriods: number;
  optionalPeriods: number | null;
}

export interface ErkePeriodRecord {
  id: number;
  periods: number;
  topGroupId: number;
  groupId: number;
  termId: string;
  schoolYear: string;
  termLabel: string;
  activityId: number;
  activityName: string;
  sourceType: string;
  createdAtText: string;
  /** 活动实际开始日期文本（优先 periodable.started_at_datetime 或我的活动补全）。 */
  activityTimeText?: string;
  /** 入学后第几年（接口 row.school_year）。 */
  schoolYearOrdinal?: number;
  /** 1 第一学期，2 第二学期（接口 row.term.term）。 */
  termNumber?: number;
  /** 明细是否有效（接口 row.is_active）。 */
  isActive?: boolean;
}

export interface ErkeModuleProgress {
  id: number;
  name: string;
  minPeriods: number;
  maxPeriods: number;
  ratio: number;
  maxCredit: number;
  earnedPeriods: number;
  records: ErkePeriodRecord[];
  /** 各学年学期最低学时规则（接口 items[].rules[]）。 */
  rules?: ErkeModuleRule[];
  /** 入学年份，由服务从 overview.entryYear 汇入，用于推断当前学年。 */
  entryYear?: number;
}

export interface ErkeActivity {
  id: number;
  name: string;
  host: string;
  campusId: number;
  topGroupId: number;
  groupId: number;
  groupName: string;
  isLabour: boolean;
  periods: number;
  address: string;
  startTimeIso: string;
  startTimeText: string;
  startTimeMs: number;
  endTimeIso: string;
  endTimeText: string;
  endTimeMs: number;
  applyStartTimeIso: string;
  applyStartTimeText: string;
  applyStartTimeMs: number;
  applyEndTimeIso: string;
  applyEndTimeText: string;
  applyEndTimeMs: number;
  applyType: string;
  capacity: number;
  enrolled: number;
  applyStatus: string;
  activityStatus: string;
  coverUrl: string;
  isApplyNeedAudit: boolean;
  isApplied: boolean;
}

export interface ErkeParticipateRecord {
  id: number;
  activityId: number;
  activityName: string;
  status: string;
  score: number;
  periods: number;
  createdAtText: string;
}

export interface ErkeActivityDetail {
  activity: ErkeActivity;
  content: string;
  departmentName: string;
  stuOrgName: string;
  colleges: string[];
  participateWay: string;
  participateType: string;
  isLocationLimit: boolean;
  isApplied: boolean;
  participateRecords: ErkeParticipateRecord[];
}

export interface ErkeActivityPage {
  items: ErkeActivity[];
  currentPage: number;
  lastPage: number;
  total: number;
}

export interface ErkeDashboardModules {
  modules: ErkeModuleProgress[];
  periodRecords: ErkePeriodRecord[];
}

export interface ErkeDashboard {
  overview: ErkeOverview;
  modules: ErkeModuleProgress[];
  periodRecords: ErkePeriodRecord[];
  fetchedAt: number;
}

export enum ErkePhase {
  IDLE = 'IDLE',
  LOADING = 'LOADING',
  ERROR = 'ERROR'
}

/** 页面/服务共享状态快照（只存在内存中，不落盘、不进备份）。 */
export interface ErkeState {
  overview: ErkeOverview | null;
  modules: ErkeModuleProgress[];
  periodRecords: ErkePeriodRecord[];
  myActivities: ErkeActivity[];
  myPage: ErkeActivityPage | null;
  squareActivities: ErkeActivity[];
  squarePage: ErkeActivityPage | null;
  phase: ErkePhase;
  message: string;
  lastSyncAt: number;
}

export enum ErkeApplyState {
  CAN_APPLY = 'CAN_APPLY',
  APPLIED = 'APPLIED',
  FULL = 'FULL',
  NOT_STARTED = 'NOT_STARTED',
  CLOSED = 'CLOSED'
}

export enum ErkeActivityVisualState {
  UPCOMING = 'upcoming',
  ONGOING = 'ongoing',
  ENDED = 'ended'
}

/** 活动广场排序；值与接口 `sortType` 对应，默认不传。 */
export enum ErkeActivitySort {
  DEFAULT = '',
  LATEST = '1',
  SOONEST = '2',
  MOST_PERIODS = '3'
}

/**
 * 活动状态筛选。当前值按公开 UI 顺序占位，接口参数名/枚举仍在核实中，
 * 后续协议确认后只需调整这一处映射。
 */
export enum ErkeActivityStatusFilter {
  ALL = '',
  APPLYING = '1',
  ONGOING = '2',
  ENDED = '3'
}

export interface ErkeActivityQuery {
  keyword: string;
  status: ErkeActivityStatusFilter;
  sort: ErkeActivitySort;
  campusId: number;
  pageSize: number;
}

export interface ErkeApplyPayload {
  path: string;
  body: string;
}

/** 只有在抓包/协议核实后提供该构造器，客户端才会发送报名 POST。 */
export interface ErkeApplyPayloadBuilder {
  build(activity: ErkeActivity): ErkeApplyPayload | null;
}

export interface ErkeApplyResult {
  message: string;
  needsAudit: boolean;
}

export interface ErkeDecoded {
  code: number;
  message: string;
  payload: Object | null;
  hasPayload: boolean;
}
