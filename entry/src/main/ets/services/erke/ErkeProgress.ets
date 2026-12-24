import { currentTermCode } from '../jxfw/JxfwTerms';
import {
  ErkeActivity,
  ErkeDashboard,
  ErkeModuleProgress,
  ErkeModuleRule,
  ErkePeriodRecord
} from './ErkeModels';
import {
  erkeModuleProgressPercent,
  formatErkeDateTime,
  formatErkePeriods,
  parseErkeDateTime
} from './ErkeLogic';

interface ErkeTermContext {
  schoolYear: number;
  term: number;
  code: string;
  academicStartYear: number;
}

interface ErkeSortEntry {
  record: ErkePeriodRecord;
  time: number;
  index: number;
}

function resolveCurrentTerm(entryYear: number,
  allowMissingEntryYear: boolean = false): ErkeTermContext | null {
  const code: string = currentTermCode().trim();
  const match: RegExpExecArray | null = /^(\d{4})(01|02)$/.exec(code);
  if (match === null) {
    return null;
  }
  const startYear: number = Number.parseInt(match[1], 10);
  if (!Number.isFinite(startYear)) {
    return null;
  }
  const schoolYear: number = Number.isFinite(entryYear) && entryYear > 0 &&
    startYear >= entryYear ? startYear - entryYear + 1 : 0;
  if (!allowMissingEntryYear && schoolYear <= 0) {
    return null;
  }
  return {
    schoolYear: schoolYear,
    term: match[2] === '01' ? 1 : 2,
    code: code,
    academicStartYear: startYear
  };
}

function roundPeriods(value: number): number {
  return Math.round(value * 100) / 100;
}

function findTermRule(rules: ErkeModuleRule[] | undefined,
  term: ErkeTermContext): ErkeModuleRule | null {
  if (rules === undefined) {
    return null;
  }
  for (const rule of rules) {
    if (rule === undefined || rule === null) {
      continue;
    }
    if (rule.schoolYear !== term.schoolYear || rule.term !== term.term) {
      continue;
    }
    if (typeof rule.requiredPeriods !== 'number' ||
      !Number.isFinite(rule.requiredPeriods) || rule.requiredPeriods < 0) {
      continue;
    }
    return rule;
  }
  return null;
}

function periodSortMinute(record: ErkePeriodRecord): number {
  const activityText: string = record.activityTimeText !== undefined
    ? record.activityTimeText.trim() : '';
  let parsed: number = activityText.length > 0
    ? parseErkeDateTime(activityText) : 0;
  if (parsed <= 0) {
    const createdText: string = record.createdAtText !== undefined
      ? record.createdAtText.trim() : '';
    parsed = createdText.length > 0 ? parseErkeDateTime(createdText) : 0;
  }
  if (parsed <= 0 || !Number.isFinite(parsed)) {
    return 0;
  }
  return Math.floor(parsed / 60000);
}

function activityStartTimeText(activity: ErkeActivity): string {
  if (activity.startTimeMs > 0 && Number.isFinite(activity.startTimeMs)) {
    return formatErkeDateTime(activity.startTimeMs);
  }
  const candidates: string[] = [
    typeof activity.startTimeText === 'string' ? activity.startTimeText : '',
    typeof activity.startTimeIso === 'string' ? activity.startTimeIso : ''
  ];
  for (const value of candidates) {
    const trimmed: string = value.trim();
    if (trimmed.length === 0) {
      continue;
    }
    const parsed: number = parseErkeDateTime(trimmed);
    if (parsed > 0) {
      return formatErkeDateTime(parsed);
    }
  }
  return '';
}

function clonePeriodRecord(record: ErkePeriodRecord): ErkePeriodRecord {
  const copy: ErkePeriodRecord = {
    id: record.id,
    periods: record.periods,
    topGroupId: record.topGroupId,
    groupId: record.groupId,
    termId: record.termId,
    schoolYear: record.schoolYear,
    termLabel: record.termLabel,
    activityId: record.activityId,
    activityName: record.activityName,
    sourceType: record.sourceType,
    createdAtText: record.createdAtText
  };
  if (record.activityTimeText !== undefined) {
    copy.activityTimeText = record.activityTimeText;
  }
  if (record.schoolYearOrdinal !== undefined) {
    copy.schoolYearOrdinal = record.schoolYearOrdinal;
  }
  if (record.termNumber !== undefined) {
    copy.termNumber = record.termNumber;
  }
  if (record.isActive !== undefined) {
    copy.isActive = record.isActive;
  }
  return copy;
}

/** 1 命中当前学期，0 可识别为其他学期，-1 无可用学期信息。 */
function recordTermRelation(record: ErkePeriodRecord,
  term: ErkeTermContext): number {
  const termNumber: number = record.termNumber === 1 || record.termNumber === 2
    ? record.termNumber : 0;
  const ordinal: number = typeof record.schoolYearOrdinal === 'number' &&
    Number.isInteger(record.schoolYearOrdinal) && record.schoolYearOrdinal > 0
    ? record.schoolYearOrdinal : 0;
  if (ordinal > 0 && termNumber > 0 && term.schoolYear > 0) {
    return ordinal === term.schoolYear && termNumber === term.term ? 1 : 0;
  }
  const yearMatch: RegExpExecArray | null = typeof record.schoolYear === 'string'
    ? /^(\d{4})/.exec(record.schoolYear.trim()) : null;
  const startYear: number = yearMatch === null
    ? 0 : Number.parseInt(yearMatch[1], 10);
  if (startYear > 0 && termNumber > 0) {
    return startYear === term.academicStartYear && termNumber === term.term ? 1 : 0;
  }
  const termId: string = typeof record.termId === 'string' ? record.termId.trim() : '';
  if (/^\d{4}(01|02)$/.test(termId)) return termId === term.code ? 1 : 0;
  return -1;
}

/**
 * 当前学期全部有效学时：仅基于仪表盘已有明细，不读取累计字段、不依赖最低规则。
 * 返回 null 表示无法判断/无可用数据，0 表示已确认的有效空学期。
 */
export function erkeCurrentTermPeriods(dashboard: ErkeDashboard | null): number | null {
  if (dashboard === null || dashboard === undefined) return null;
  const modules: ErkeModuleProgress[] = Array.isArray(dashboard.modules)
    ? dashboard.modules : [];
  const entryYear: number = dashboard.overview === null ||
    dashboard.overview === undefined ? 0 : dashboard.overview.entryYear;
  const term: ErkeTermContext | null = resolveCurrentTerm(entryYear, true);
  if (term === null) return null;
  let records: ErkePeriodRecord[] = Array.isArray(dashboard.periodRecords)
    ? dashboard.periodRecords : [];
  if (!records.some((record: ErkePeriodRecord) => record !== undefined &&
    record !== null && recordTermRelation(record, term) >= 0)) {
    let moduleRecords: ErkePeriodRecord[] = [];
    for (const module of modules) {
      if (module !== undefined && module !== null && Array.isArray(module.records)) {
        moduleRecords = moduleRecords.concat(module.records);
      }
    }
    if (!moduleRecords.some((record: ErkePeriodRecord) => record !== undefined &&
      record !== null && recordTermRelation(record, term) >= 0)) {
      return records.length === 0 && moduleRecords.length === 0 && modules.length > 0
        ? 0 : null;
    }
    records = moduleRecords;
  }
  const seenIds: Set<number> = new Set<number>();
  let identifiable: boolean = false;
  let earned: number = 0;
  for (const record of records) {
    if (record === undefined || record === null) continue;
    if (typeof record.id === 'number' && record.id > 0) {
      if (seenIds.has(record.id)) continue;
      seenIds.add(record.id);
    }
    const relation: number = recordTermRelation(record, term);
    if (relation < 0) continue;
    identifiable = true;
    if (relation === 0 || record.isActive === false) continue;
    if (typeof record.periods === 'number' && Number.isFinite(record.periods) &&
      record.periods > 0) earned += record.periods;
  }
  return identifiable ? roundPeriods(earned) : null;
}

export interface ErkeTermProgress {
  /** 是否已结合 entryYear/当前学期推断出当前学期（即使没有规则）。 */
  resolved: boolean;
  /** 当前学期是否存在有效最低学时规则。 */
  hasRule: boolean;
  /** 当前学期有效已获学时（两位小数）。 */
  earned: number;
  /** 当前学期最低学时（两位小数）。 */
  required: number;
  /** 距离最低学时差额，可为负。 */
  gap: number;
  /** 当前学期完成度 0–100；无规则时为 0，规则最低学时为 0 时视为已达标 100。 */
  percent: number;
}

function emptyErkeTermProgress(resolved: boolean): ErkeTermProgress {
  return {
    resolved: resolved,
    hasRule: false,
    earned: 0,
    required: 0,
    gap: 0,
    percent: 0
  };
}

/**
 * 计算当前学期最低学时数值进度，供摘要文案与进度条共用，不解析展示文案。
 *
 * 由 currentTermCode() 与模块上的 entryYear 推断当前学年序号/学期，
 * 只匹配本学期规则并累计同学期 is_active 明细；缺失信息不猜测。
 */
export function erkeTermProgress(module: ErkeModuleProgress): ErkeTermProgress {
  const entryYear: number = module.entryYear === undefined ? 0 : module.entryYear;
  const term: ErkeTermContext | null = resolveCurrentTerm(entryYear);
  if (term === null) {
    return emptyErkeTermProgress(false);
  }
  const rule: ErkeModuleRule | null = findTermRule(module.rules, term);
  if (rule === null) {
    return emptyErkeTermProgress(true);
  }
  let earned: number = 0;
  const records: ErkePeriodRecord[] = module.records === undefined ? [] : module.records;
  for (const record of records) {
    if (record === undefined || record === null) {
      continue;
    }
    if (record.isActive === false) {
      continue;
    }
    if (record.schoolYearOrdinal !== term.schoolYear ||
      record.termNumber !== term.term) {
      continue;
    }
    if (typeof record.periods === 'number' && Number.isFinite(record.periods) &&
      record.periods > 0) {
      earned += record.periods;
    }
  }
  const earnedValue: number = roundPeriods(earned);
  const requiredValue: number = roundPeriods(rule.requiredPeriods);
  const gap: number = roundPeriods(requiredValue - earnedValue);
  const percent: number = requiredValue > 0
    ? Math.max(0, Math.min(100, earnedValue / requiredValue * 100))
    : 100;
  return {
    resolved: true,
    hasRule: true,
    earned: earnedValue,
    required: requiredValue,
    gap: gap,
    percent: percent
  };
}

/**
 * 当前学期最低学时摘要。
 */
export function erkeTermSummary(module: ErkeModuleProgress): string {
  const progress: ErkeTermProgress = erkeTermProgress(module);
  if (!progress.resolved) {
    return '无法判断';
  }
  if (!progress.hasRule) {
    return '本学期无规则';
  }
  const earnedText: string = formatErkePeriods(progress.earned);
  const requiredText: string = formatErkePeriods(progress.required);
  if (progress.gap <= 0) {
    return `${earnedText} / ${requiredText} · 已达标`;
  }
  return `${earnedText} / ${requiredText} · 差 ${formatErkePeriods(progress.gap)} 学时`;
}

/**
 * 进度条数值：优先当前学期已获/最低，无法得到本学期规则时回退模块整体进度。
 */
export function resolveErkeModuleProgressPercent(module: ErkeModuleProgress): number {
  const term: ErkeTermProgress = erkeTermProgress(module);
  if (term.hasRule) {
    return term.percent;
  }
  return erkeModuleProgressPercent(module);
}

/**
 * 模块展示名：去除首尾空白及末尾“活动”后缀，保留名称中间的活动；
 * 仅含“活动”时保持原样，不改动原始模块/活动数据。
 */
export function erkeModuleDisplayName(name: string): string {
  if (typeof name !== 'string') {
    return '';
  }
  const trimmed: string = name.trim();
  if (trimmed.length <= 2 || !trimmed.endsWith('活动')) {
    return trimmed;
  }
  return trimmed.slice(0, trimmed.length - 2).trim();
}

/**
 * 按三列将模块切分为网格行，保持原顺序与引用且不修改输入数组。
 * 无模块返回空数组；最后一行不足三项时由界面补齐等宽占位。
 */
export function buildErkeModuleRows(modules: ErkeModuleProgress[]): ErkeModuleProgress[][] {
  const rows: ErkeModuleProgress[][] = [];
  if (!Array.isArray(modules) || modules.length === 0) {
    return rows;
  }
  for (let index = 0; index < modules.length; index += 3) {
    rows.push(modules.slice(index, index + 3));
  }
  return rows;
}

/**
 * 按分钟粒度排序学时明细，不修改输入数组。
 *
 * 优先活动开始时间（activityTimeText），缺失时退回入账时间（createdAtText），
 * 无日期记录始终放末尾；相同时间保持原始顺序。
 */
export function sortErkePeriods(records: ErkePeriodRecord[],
  newestFirst: boolean = true): ErkePeriodRecord[] {
  const entries: ErkeSortEntry[] = [];
  for (let index = 0; index < records.length; index++) {
    const record: ErkePeriodRecord = records[index];
    entries.push({
      record: record,
      time: periodSortMinute(record),
      index: index
    });
  }
  entries.sort((left: ErkeSortEntry, right: ErkeSortEntry): number => {
    const leftMissing: boolean = left.time <= 0;
    const rightMissing: boolean = right.time <= 0;
    if (leftMissing && rightMissing) {
      return left.index - right.index;
    }
    if (leftMissing) {
      return 1;
    }
    if (rightMissing) {
      return -1;
    }
    if (left.time !== right.time) {
      return newestFirst ? right.time - left.time : left.time - right.time;
    }
    return left.index - right.index;
  });
  const result: ErkePeriodRecord[] = [];
  for (const entry of entries) {
    result.push(entry.record);
  }
  return result;
}

/**
 * 用“我的活动”的真实开始日期补全缺失的 activityTimeText。
 *
 * 按 activityId 匹配 activity.id，仅填补缺失项；始终返回新数组和记录副本，
 * 不修改原始记录或数组。
 */
export function withErkeActivityTimes(records: ErkePeriodRecord[],
  activities: ErkeActivity[]): ErkePeriodRecord[] {
  const activityById: Map<number, ErkeActivity> = new Map<number, ErkeActivity>();
  for (const activity of activities) {
    if (activity === undefined || activity === null) {
      continue;
    }
    if (typeof activity.id !== 'number' || activity.id <= 0) {
      continue;
    }
    if (!activityById.has(activity.id)) {
      activityById.set(activity.id, activity);
    }
  }
  const result: ErkePeriodRecord[] = [];
  for (const record of records) {
    const copy: ErkePeriodRecord = clonePeriodRecord(record);
    const existingText: string = record.activityTimeText !== undefined
      ? record.activityTimeText.trim() : '';
    if (existingText.length === 0 && typeof record.activityId === 'number' &&
      record.activityId > 0) {
      const activity: ErkeActivity | undefined = activityById.get(record.activityId);
      if (activity !== undefined) {
        const timeText: string = activityStartTimeText(activity);
        if (timeText.length > 0) {
          copy.activityTimeText = timeText;
        }
      }
    }
    result.push(copy);
  }
  return result;
}
