import {
  ERKE_CAMPUS_ALL,
  ERKE_KNOWN_CAMPUS_IDS,
  ERKE_PAGE_SIZE,
  ErkeActivity,
  ErkeActivityQuery,
  ErkeActivitySort,
  ErkeActivityStatusFilter,
  ErkeActivityVisualState,
  ErkeApplyState,
  ErkeModuleProgress,
  ErkePeriodRecord
} from './ErkeModels';

const SHANGHAI_OFFSET_MINUTES: number = 8 * 60;
const DAY_MS: number = 24 * 60 * 60 * 1000;
const DAYS_IN_MONTH: number[] = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];

function isLeapYear(year: number): boolean {
  return (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
}

function validDateParts(year: number, month: number, day: number,
  hour: number, minute: number, second: number): boolean {
  if (month < 1 || month > 12 || day < 1 || hour < 0 || hour > 23 ||
    minute < 0 || minute > 59 || second < 0 || second > 59) {
    return false;
  }
  let maxDay: number = DAYS_IN_MONTH[month - 1];
  if (month === 2 && isLeapYear(year)) {
    maxDay = 29;
  }
  return day <= maxDay;
}

/**
 * 解析毫秒 / ISO / `yyyy-MM-dd HH:mm` 文本。
 *
 * 无时区的 ISO 与文本按 Asia/Shanghai 墙钟解释，返回真实 epoch 毫秒；
 * 非法输入返回 0。数值毫秒直接视为 epoch 毫秒。
 */
export function parseErkeDateTime(value: number | string): number {
  if (typeof value === 'number') {
    return Number.isFinite(value) && value > 0 ? Math.trunc(value) : 0;
  }
  const text: string = value.trim();
  if (text.length === 0) {
    return 0;
  }
  if (/^-?\d+(?:\.\d+)?$/.test(text)) {
    const numeric: number = Number(text);
    return Number.isFinite(numeric) && numeric > 0 ? Math.trunc(numeric) : 0;
  }
  const match: RegExpExecArray | null =
    /^(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?(?:\.(\d{1,3}))?)?(?:\s*(Z|[+-]\d{2}:?\d{2}))?$/i
      .exec(text);
  if (match === null) {
    return 0;
  }
  const year: number = Number.parseInt(match[1], 10);
  const month: number = Number.parseInt(match[2], 10);
  const day: number = Number.parseInt(match[3], 10);
  const hour: number = match[4] === undefined ? 0 : Number.parseInt(match[4], 10);
  const minute: number = match[5] === undefined ? 0 : Number.parseInt(match[5], 10);
  const second: number = match[6] === undefined ? 0 : Number.parseInt(match[6], 10);
  const millisText: string = match[7] === undefined ? '0' : match[7].padEnd(3, '0');
  const millis: number = Number.parseInt(millisText, 10);
  if (!validDateParts(year, month, day, hour, minute, second)) {
    return 0;
  }
  const wallUtc: number = Date.UTC(year, month - 1, day, hour, minute, second, millis);
  const zone: string | undefined = match[8];
  if (zone === undefined) {
    return wallUtc - SHANGHAI_OFFSET_MINUTES * 60000;
  }
  if (zone.toUpperCase() === 'Z') {
    return wallUtc;
  }
  const sign: number = zone.charAt(0) === '-' ? -1 : 1;
  const compact: string = zone.substring(1).replace(':', '');
  const offsetHours: number = Number.parseInt(compact.substring(0, 2), 10);
  const offsetMinutes: number = Number.parseInt(compact.substring(2, 4), 10);
  if (Number.isNaN(offsetHours) || Number.isNaN(offsetMinutes) ||
    offsetHours > 23 || offsetMinutes > 59) {
    return 0;
  }
  const totalOffset: number = sign * (offsetHours * 60 + offsetMinutes);
  return wallUtc - totalOffset * 60000;
}

/** 将真实 epoch 毫秒转换为课表/日程使用的“上海墙钟编码为 UTC”时间戳。 */
export function toErkeBusinessTimestamp(epochMs: number): number {
  return epochMs + SHANGHAI_OFFSET_MINUTES * 60000;
}

/** 将真实 epoch 毫秒格式化为 Asia/Shanghai 的 `yyyy-MM-dd HH:mm`。 */
export function formatErkeDateTime(epochMs: number, fallbackText: string = ''): string {
  if (epochMs <= 0) {
    return fallbackText.trim();
  }
  const date: Date = new Date(epochMs + SHANGHAI_OFFSET_MINUTES * 60000);
  const year: string = `${date.getUTCFullYear()}`.padStart(4, '0');
  const month: string = `${date.getUTCMonth() + 1}`.padStart(2, '0');
  const day: string = `${date.getUTCDate()}`.padStart(2, '0');
  const hour: string = `${date.getUTCHours()}`.padStart(2, '0');
  const minute: string = `${date.getUTCMinutes()}`.padStart(2, '0');
  return `${year}-${month}-${day} ${hour}:${minute}`;
}

/** 学时最多保留两位小数，去掉无意义的尾零。 */
export function formatErkePeriods(value: number): string {
  if (!Number.isFinite(value)) {
    return '0';
  }
  const rounded: number = Math.round(value * 100) / 100;
  if (rounded === 0 || Math.abs(rounded) < 0.000001) {
    return '0';
  }
  return `${rounded}`;
}

export function erkeCampusLabel(campusId: number): string {
  if (campusId === ERKE_CAMPUS_ALL) {
    return '全部校区';
  }
  if (campusId === 1) {
    return '大学城校区';
  }
  if (campusId === 2) {
    return '东风路校区';
  }
  if (campusId === 3) {
    return '番禺校区';
  }
  if (campusId === 4) {
    return '龙洞校区';
  }
  if (campusId === 5) {
    return '揭阳校区';
  }
  return `校区 ${campusId}`;
}

/**
 * 校区筛选项：当前账号校区优先，其次「全部校区」，再 1–5 已知校区，
 * 最后补充活动里出现的未知校区 id。
 */
export function buildErkeCampusFilterIds(currentCampusId: number, activities: ErkeActivity[]): number[] {
  const result: number[] = [];
  const pushUnique = (id: number): void => {
    if (id >= 0 && result.indexOf(id) < 0) {
      result.push(id);
    }
  };
  if (currentCampusId > 0) {
    pushUnique(currentCampusId);
  }
  pushUnique(ERKE_CAMPUS_ALL);
  for (const id of ERKE_KNOWN_CAMPUS_IDS) {
    pushUnique(id);
  }
  for (const activity of activities) {
    if (activity.campusId > 0) {
      pushUnique(activity.campusId);
    }
  }
  return result;
}

export function filterErkeActivitiesByCampus(activities: ErkeActivity[], campusId: number): ErkeActivity[] {
  if (campusId <= 0) {
    return activities.slice();
  }
  return activities.filter((item: ErkeActivity) => item.campusId === campusId);
}

export function filterErkeActivitiesByKeyword(activities: ErkeActivity[], keyword: string): ErkeActivity[] {
  const needle: string = keyword.trim().toLowerCase();
  if (needle.length === 0) {
    return activities.slice();
  }
  return activities.filter((item: ErkeActivity) => {
    return item.name.toLowerCase().includes(needle) ||
      item.host.toLowerCase().includes(needle) ||
      item.groupName.toLowerCase().includes(needle) ||
      item.address.toLowerCase().includes(needle);
  });
}

function matchesErkeActivityStatus(activity: ErkeActivity,
  status: ErkeActivityStatusFilter, now: number): boolean {
  if (status === ErkeActivityStatusFilter.ALL) {
    return true;
  }
  const visual: ErkeActivityVisualState = resolveErkeActivityVisualState(activity, now);
  if (status === ErkeActivityStatusFilter.ONGOING) {
    return visual === ErkeActivityVisualState.ONGOING;
  }
  if (status === ErkeActivityStatusFilter.ENDED) {
    return visual === ErkeActivityVisualState.ENDED;
  }
  // 「报名中」按报名时间窗口判断，不能因为本人已报名/名额已满就忽略已截止。
  if (visual === ErkeActivityVisualState.ENDED || applyClosedStatus(activity.applyStatus)) {
    return false;
  }
  if (applyNotStartedStatus(activity.applyStatus)) {
    return false;
  }
  if (activity.applyStartTimeMs > 0 && now < activity.applyStartTimeMs) {
    return false;
  }
  if (activity.applyEndTimeMs > 0 && now > activity.applyEndTimeMs) {
    return false;
  }
  return true;
}

export function filterErkeActivitiesByStatus(activities: ErkeActivity[],
  status: ErkeActivityStatusFilter, now: number = Date.now()): ErkeActivity[] {
  if (status === ErkeActivityStatusFilter.ALL) {
    return activities.slice();
  }
  return activities.filter((item: ErkeActivity) =>
    matchesErkeActivityStatus(item, status, now));
}

interface ErkeSortableActivity {
  activity: ErkeActivity;
  index: number;
}

function compareKnownStartTime(left: ErkeActivity, right: ErkeActivity): number {
  const leftKnown: boolean = left.startTimeMs > 0;
  const rightKnown: boolean = right.startTimeMs > 0;
  if (leftKnown && rightKnown) {
    return left.startTimeMs - right.startTimeMs;
  }
  if (leftKnown) {
    return -1;
  }
  if (rightKnown) {
    return 1;
  }
  return 0;
}

/**
 * 本地排序兜底；同值保持服务端原始顺序，避免切换排序丢分页稳定性。
 * 「最新」沿用服务端已排序的返回顺序；模型无发布时间，不凭空按 id 重排。
 */
export function sortErkeActivities(activities: ErkeActivity[],
  sort: ErkeActivitySort, now: number = Date.now()): ErkeActivity[] {
  if (sort === ErkeActivitySort.DEFAULT || sort === ErkeActivitySort.LATEST) {
    return activities.slice();
  }
  const rows: ErkeSortableActivity[] = [];
  for (let i = 0; i < activities.length; i++) {
    rows.push({ activity: activities[i], index: i });
  }
  rows.sort((left: ErkeSortableActivity, right: ErkeSortableActivity) => {
    const a: ErkeActivity = left.activity;
    const b: ErkeActivity = right.activity;
    let order: number = 0;
    if (sort === ErkeActivitySort.SOONEST) {
      const leftEnded: boolean =
        resolveErkeActivityVisualState(a, now) === ErkeActivityVisualState.ENDED;
      const rightEnded: boolean =
        resolveErkeActivityVisualState(b, now) === ErkeActivityVisualState.ENDED;
      if (leftEnded !== rightEnded) {
        order = leftEnded ? 1 : -1;
      } else if (!leftEnded) {
        order = compareKnownStartTime(a, b);
      }
    } else if (sort === ErkeActivitySort.MOST_PERIODS) {
      order = b.periods - a.periods;
    }
    if (order === 0) {
      order = left.index - right.index;
    }
    return order;
  });
  const result: ErkeActivity[] = [];
  for (const row of rows) {
    result.push(row.activity);
  }
  return result;
}

/** 服务端可能忽略筛选参数，列表层统一按当前查询本地过滤作为兜底。 */
export function filterErkeActivitiesByQuery(activities: ErkeActivity[],
  query: ErkeActivityQuery, now: number = Date.now()): ErkeActivity[] {
  const byKeyword: ErkeActivity[] = filterErkeActivitiesByKeyword(activities, query.keyword);
  const byCampus: ErkeActivity[] = filterErkeActivitiesByCampus(byKeyword, query.campusId);
  return filterErkeActivitiesByStatus(byCampus, query.status, now);
}

export function applyErkeActivityQuery(activities: ErkeActivity[],
  query: ErkeActivityQuery, now: number = Date.now()): ErkeActivity[] {
  return sortErkeActivities(filterErkeActivitiesByQuery(activities, query, now), query.sort, now);
}

export function mergeErkeActivities(existing: ErkeActivity[], incoming: ErkeActivity[]): ErkeActivity[] {
  const result: ErkeActivity[] = existing.slice();
  for (const item of incoming) {
    if (result.findIndex((row: ErkeActivity) => row.id === item.id) < 0) {
      result.push(item);
    }
  }
  return result;
}

function statusToken(value: string): string {
  return value.trim().toLowerCase().replace(/[\s-]+/g, '_');
}

function visualStateFromStatus(value: string): ErkeActivityVisualState | null {
  const token: string = statusToken(value);
  if (token.length === 0) {
    return null;
  }
  if (token === 'ended' || token === 'end' || token === 'finished' || token === 'finish' ||
    token === 'closed' || token === 'complete' || token === 'completed' ||
    token.includes('已结束') || token.includes('已完成') || token.includes('结束')) {
    return ErkeActivityVisualState.ENDED;
  }
  if (token === 'ongoing' || token === 'active' || token === 'in_progress' ||
    token === 'inprogress' || token === 'started' || token === 'running' ||
    token.includes('进行中') || token.includes('活动中')) {
    return ErkeActivityVisualState.ONGOING;
  }
  if (token === 'upcoming' || token === 'not_started' || token === 'notstarted' ||
    token === 'pending' || token === 'waiting' || token === 'soon' ||
    token.includes('未开始') || token.includes('即将')) {
    return ErkeActivityVisualState.UPCOMING;
  }
  return null;
}

export function resolveErkeActivityVisualState(activity: ErkeActivity,
  now: number = Date.now()): ErkeActivityVisualState {
  const start: number = activity.startTimeMs;
  const end: number = activity.endTimeMs;
  if (start > 0 && end > 0) {
    if (now < start) {
      return ErkeActivityVisualState.UPCOMING;
    }
    if (now >= end) {
      return ErkeActivityVisualState.ENDED;
    }
    return ErkeActivityVisualState.ONGOING;
  }
  if (start > 0) {
    return now < start ? ErkeActivityVisualState.UPCOMING : ErkeActivityVisualState.ONGOING;
  }
  const fromStatus: ErkeActivityVisualState | null = visualStateFromStatus(activity.activityStatus);
  if (fromStatus !== null) {
    return fromStatus;
  }
  return ErkeActivityVisualState.UPCOMING;
}

function applyAppliedStatus(value: string): boolean {
  const token: string = statusToken(value);
  if (token.length === 0) {
    return false;
  }
  if (token.includes('未报名') || token.includes('已取消')) {
    return false;
  }
  if (token.includes('已报名') || token.includes('已申请') || token.includes('已参与') ||
    token.includes('已录取') || token.includes('报名成功')) {
    return true;
  }
  return token === 'applied' || token === 'enrolled' || token === 'joined' ||
    token === 'success' || token === 'registered' || token === 'accepted';
}

function applyClosedStatus(value: string): boolean {
  const token: string = statusToken(value);
  if (token.length === 0) {
    return false;
  }
  if (token.includes('未结束') || token.includes('未截止')) {
    return false;
  }
  if (token.includes('已结束') || token.includes('已截止') || token.includes('报名结束') ||
    token.includes('未通过') || token.includes('已拒绝') || token.includes('已取消')) {
    return true;
  }
  return token === 'closed' || token === 'ended' || token === 'finished' ||
    token === 'rejected' || token === 'canceled' || token === 'cancelled';
}

function applyNotStartedStatus(value: string): boolean {
  const token: string = statusToken(value);
  if (token.length === 0) {
    return false;
  }
  if (token.includes('未开始') || token.includes('未开放') || token.includes('未启动')) {
    return true;
  }
  return token === 'not_started' || token === 'notstarted' || token === 'pending' ||
    token === 'upcoming';
}

/**
 * 报名按钮状态：已报名 / 已结束 / 未开始 / 满员分别禁用，其余可报名。
 * `detailApplied` 用于详情接口单独的 `isApplied` 覆盖。
 */
export function resolveErkeApplyState(activity: ErkeActivity, now: number = Date.now(),
  detailApplied: boolean = false): ErkeApplyState {
  if (activity.isApplied || detailApplied || applyAppliedStatus(activity.applyStatus)) {
    return ErkeApplyState.APPLIED;
  }
  if (applyClosedStatus(activity.applyStatus)) {
    return ErkeApplyState.CLOSED;
  }
  if (resolveErkeActivityVisualState(activity, now) === ErkeActivityVisualState.ENDED) {
    return ErkeApplyState.CLOSED;
  }
  if (activity.applyEndTimeMs > 0 && now > activity.applyEndTimeMs) {
    return ErkeApplyState.CLOSED;
  }
  if (applyNotStartedStatus(activity.applyStatus)) {
    return ErkeApplyState.NOT_STARTED;
  }
  if (activity.applyStartTimeMs > 0 && now < activity.applyStartTimeMs) {
    return ErkeApplyState.NOT_STARTED;
  }
  const token: string = statusToken(activity.applyStatus);
  if (token.includes('已满') || token === 'full') {
    return ErkeApplyState.FULL;
  }
  if (activity.capacity > 0 && activity.enrolled >= activity.capacity) {
    return ErkeApplyState.FULL;
  }
  return ErkeApplyState.CAN_APPLY;
}

export function erkeApplyStateLabel(state: ErkeApplyState): string {
  if (state === ErkeApplyState.CAN_APPLY) {
    return '报名';
  }
  if (state === ErkeApplyState.APPLIED) {
    return '已报名';
  }
  if (state === ErkeApplyState.FULL) {
    return '名额已满';
  }
  if (state === ErkeApplyState.NOT_STARTED) {
    return '报名未开始';
  }
  return '报名已结束';
}

export function erkeApplyDisabled(state: ErkeApplyState): boolean {
  return state !== ErkeApplyState.CAN_APPLY;
}

export function erkeVisualStateLabel(state: ErkeActivityVisualState): string {
  if (state === ErkeActivityVisualState.ONGOING) {
    return '进行中';
  }
  if (state === ErkeActivityVisualState.ENDED) {
    return '已结束';
  }
  return '即将开始';
}

export function filterErkePeriodRecords(records: ErkePeriodRecord[],
  module: ErkeModuleProgress | null): ErkePeriodRecord[] {
  if (module === null) {
    return records.slice();
  }
  return records.filter((record: ErkePeriodRecord) =>
    record.topGroupId === module.id || record.groupId === module.id);
}

export function erkeModuleProgressPercent(module: ErkeModuleProgress): number {
  if (module.minPeriods > 0) {
    const percent: number = module.earnedPeriods / module.minPeriods * 100;
    return Math.max(0, Math.min(100, percent));
  }
  if (module.ratio > 0) {
    const ratio: number = module.ratio > 1 ? module.ratio : module.ratio * 100;
    return Math.max(0, Math.min(100, ratio));
  }
  return 0;
}

export function buildErkeMyActivityQueryString(page: number, pageSize: number = ERKE_PAGE_SIZE): string {
  const safePage: number = page > 0 ? page : 1;
  const safeSize: number = pageSize > 0 ? pageSize : ERKE_PAGE_SIZE;
  return `page=${safePage}&pageSize=${safeSize}`;
}

/**
 * 活动广场查询参数。`sortType` 已按调研映射；关键词/状态/校区参数名与
 * 状态枚举值待协议补充后只需修改本函数。
 */
export function buildErkeActivityQueryString(query: ErkeActivityQuery, page: number): string {
  const parts: string[] = [];
  const safePage: number = page > 0 ? page : 1;
  const safeSize: number = query.pageSize > 0 ? query.pageSize : ERKE_PAGE_SIZE;
  parts.push(`page=${safePage}`);
  parts.push(`pageSize=${safeSize}`);
  const keyword: string = query.keyword.trim();
  if (keyword.length > 0) {
    parts.push(`keyword=${encodeURIComponent(keyword)}`);
  }
  if (query.status !== ErkeActivityStatusFilter.ALL) {
    parts.push(`status=${encodeURIComponent(query.status)}`);
  }
  if (query.sort !== ErkeActivitySort.DEFAULT) {
    parts.push(`sortType=${encodeURIComponent(query.sort)}`);
  }
  if (query.campusId > 0) {
    parts.push(`campusId=${query.campusId}`);
  }
  return parts.join('&');
}

/** 仅用于测试/展示的默认查询对象。 */
export function defaultErkeActivityQuery(campusId: number = ERKE_CAMPUS_ALL): ErkeActivityQuery {
  return {
    keyword: '',
    status: ErkeActivityStatusFilter.ALL,
    sort: ErkeActivitySort.DEFAULT,
    campusId: campusId,
    pageSize: ERKE_PAGE_SIZE
  };
}

export function erkeActivityDurationMs(activity: ErkeActivity): number {
  if (activity.startTimeMs <= 0 || activity.endTimeMs <= 0 || activity.endTimeMs <= activity.startTimeMs) {
    return 0;
  }
  return activity.endTimeMs - activity.startTimeMs;
}

export function erkeDayRangeMs(date: Date): number[] {
  const start: number = Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate());
  return [start, start + DAY_MS];
}
