import { currentTermCode } from '../jxfw/JxfwTerms';
import {
  ErkeActivity,
  ErkeModuleProgress,
  ErkeModuleRule,
  ErkePeriodRecord
} from './ErkeModels';
import { formatErkeDateTime, formatErkePeriods, parseErkeDateTime } from './ErkeLogic';

interface ErkeTermContext {
  schoolYear: number;
  term: number;
}

interface ErkeSortEntry {
  record: ErkePeriodRecord;
  time: number;
  index: number;
}

function resolveCurrentTerm(entryYear: number): ErkeTermContext | null {
  if (!Number.isFinite(entryYear) || entryYear <= 0) {
    return null;
  }
  const code: string = currentTermCode().trim();
  const match: RegExpExecArray | null = /^(\d{4})(01|02)$/.exec(code);
  if (match === null) {
    return null;
  }
  const startYear: number = Number.parseInt(match[1], 10);
  if (!Number.isFinite(startYear) || startYear < entryYear) {
    return null;
  }
  const schoolYear: number = startYear - entryYear + 1;
  if (schoolYear <= 0) {
    return null;
  }
  return {
    schoolYear: schoolYear,
    term: match[2] === '01' ? 1 : 2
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

/**
 * 当前学期最低学时摘要。
 *
 * 由 currentTermCode() 与模块上的 entryYear 推断当前学年序号/学期，
 * 只匹配本学期规则并累计同学期 is_active 明细；缺失信息不猜测。
 */
export function erkeTermSummary(module: ErkeModuleProgress): string {
  const entryYear: number = module.entryYear === undefined ? 0 : module.entryYear;
  const term: ErkeTermContext | null = resolveCurrentTerm(entryYear);
  if (term === null) {
    return '无法判断';
  }
  const rule: ErkeModuleRule | null = findTermRule(module.rules, term);
  if (rule === null) {
    return '本学期无规则';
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
  const earnedText: string = formatErkePeriods(earnedValue);
  const requiredText: string = formatErkePeriods(requiredValue);
  if (gap <= 0) {
    return `${earnedText} / ${requiredText} · 已达标`;
  }
  return `${earnedText} / ${requiredText} · 差 ${formatErkePeriods(gap)} 学时`;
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
