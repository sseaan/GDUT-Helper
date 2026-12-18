import {
  ErkeActivity,
  ErkeActivityDetail,
  ErkeActivityPage,
  ErkeDashboardModules,
  ErkeDecoded,
  ErkeError,
  ErkeErrorKind,
  ErkeModuleProgress,
  ErkeModuleRule,
  ErkeOverview,
  ErkeParticipateRecord,
  ErkePeriodRecord
} from './ErkeModels';
import { formatErkeDateTime, parseErkeDateTime } from './ErkeLogic';

interface ErkeTimeValue {
  iso: string;
  text: string;
  resolved: number;
}

const SUCCESS_CODES: number[] = [0, 1, 200];

function asRecord(value: Object | null | undefined): Record<string, Object> | null {
  if (value === null || value === undefined) {
    return null;
  }
  if (Array.isArray(value)) {
    return null;
  }
  if (typeof value === 'object') {
    return value as Record<string, Object>;
  }
  return null;
}

function hasKey(record: Record<string, Object>, key: string): boolean {
  return Object.keys(record).indexOf(key) >= 0;
}

function firstValue(records: Record<string, Object>[], keys: string[]): Object | undefined {
  for (const record of records) {
    for (const key of keys) {
      if (hasKey(record, key)) {
        const value: Object | undefined = record[key];
        if (value !== undefined && value !== null) {
          return value;
        }
      }
    }
  }
  return undefined;
}

function firstValueOne(record: Record<string, Object>, keys: string[]): Object | undefined {
  return firstValue([record], keys);
}

function textValue(value: Object | undefined | null): string {
  if (value === undefined || value === null) {
    return '';
  }
  if (typeof value === 'string') {
    return value.trim();
  }
  if (typeof value === 'number') {
    return Number.isFinite(value) ? `${value}` : '';
  }
  if (typeof value === 'boolean') {
    return value ? 'true' : 'false';
  }
  return '';
}

function numberValue(value: Object | undefined | null): number {
  if (value === undefined || value === null) {
    return 0;
  }
  if (typeof value === 'number') {
    return Number.isFinite(value) ? value : 0;
  }
  if (typeof value === 'string') {
    const trimmed: string = value.trim().replace(/,/g, '').replace(/%$/, '');
    if (trimmed.length === 0) {
      return 0;
    }
    const parsed: number = Number(trimmed);
    return Number.isFinite(parsed) ? parsed : 0;
  }
  return 0;
}

function boolValue(value: Object | undefined | null): boolean {
  if (value === undefined || value === null) {
    return false;
  }
  if (typeof value === 'boolean') {
    return value;
  }
  if (typeof value === 'number') {
    return value === 1;
  }
  if (typeof value === 'string') {
    const token: string = value.trim().toLowerCase();
    return token === 'true' || token === '1' || token === 'yes' ||
      token === '是' || token === '有' || token === '已报名';
  }
  return false;
}

function firstText(record: Record<string, Object>, keys: string[]): string {
  return textValue(firstValueOne(record, keys));
}

function firstTextFrom(records: Record<string, Object>[], keys: string[]): string {
  return textValue(firstValue(records, keys));
}

function nestedNameValue(value: Object | undefined | null): string {
  if (value === undefined || value === null) {
    return '';
  }
  if (typeof value === 'string') {
    return value.trim();
  }
  const record: Record<string, Object> | null = asRecord(value);
  if (record !== null) {
    return firstText(record, ['name', 'title', 'label']);
  }
  return '';
}

function firstNameFrom(record: Record<string, Object>, keys: string[]): string {
  for (const key of keys) {
    if (!hasKey(record, key)) {
      continue;
    }
    const name: string = nestedNameValue(record[key]);
    if (name.length > 0) {
      return name;
    }
  }
  return '';
}

function firstNestedNameFrom(records: Record<string, Object>[], keys: string[]): string {
  for (const record of records) {
    const name: string = firstNameFrom(record, keys);
    if (name.length > 0) {
      return name;
    }
  }
  return '';
}

function nestedChildNumber(record: Record<string, Object>, parentKeys: string[],
  childKeys: string[], fallback: number = 0): number {
  for (const parentKey of parentKeys) {
    if (!hasKey(record, parentKey)) {
      continue;
    }
    const nested: Record<string, Object> | null = asRecord(record[parentKey]);
    if (nested === null) {
      continue;
    }
    const value: Object | undefined = firstValueOne(nested, childKeys);
    if (value !== undefined && value !== null) {
      return numberValue(value);
    }
  }
  return fallback;
}

function firstNumber(record: Record<string, Object>, keys: string[], fallback: number = 0): number {
  const value: Object | undefined = firstValueOne(record, keys);
  if (value === undefined || value === null) {
    return fallback;
  }
  const parsed: number = numberValue(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function firstNumberFrom(records: Record<string, Object>[], keys: string[], fallback: number = 0): number {
  const value: Object | undefined = firstValue(records, keys);
  if (value === undefined || value === null) {
    return fallback;
  }
  const parsed: number = numberValue(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function firstBool(record: Record<string, Object>, keys: string[]): boolean {
  return boolValue(firstValueOne(record, keys));
}

function firstBoolFrom(records: Record<string, Object>[], keys: string[]): boolean {
  return boolValue(firstValue(records, keys));
}

function looksIso(text: string): boolean {
  return text.includes('T') || text.toUpperCase().endsWith('Z') ||
    /[+-]\d{2}:?\d{2}$/.test(text);
}

function parseErkeDateTimeLoose(value: string): number {
  const trimmed: string = value.trim();
  if (trimmed.length === 0) {
    return 0;
  }
  // Laravel 的 ISO 时间可能带 6 位小数秒，先截到毫秒再交给通用解析器。
  const normalized: string = trimmed.replace(/(\.\d{3})\d+/, '$1');
  return parseErkeDateTime(normalized);
}

function readTimeValue(record: Record<string, Object>, isoKeys: string[],
  generalKeys: string[], textKeys: string[], msKeys: string[]): ErkeTimeValue {
  let iso: string = firstText(record, isoKeys);
  let text: string = firstText(record, textKeys);
  let msRaw: Object | undefined = firstValueOne(record, msKeys);
  if (msRaw === undefined) {
    const general: Object | undefined = firstValueOne(record, generalKeys);
    if (general !== undefined) {
      if (typeof general === 'number') {
        msRaw = general;
      } else if (typeof general === 'string') {
        const trimmed: string = general.trim();
        if (trimmed.length > 0) {
          if (/^-?\d+(?:\.\d+)?$/.test(trimmed)) {
            msRaw = trimmed;
          } else if (looksIso(trimmed)) {
            if (iso.length === 0) {
              iso = trimmed;
            }
            if (text.length === 0) {
              text = trimmed;
            }
          } else if (text.length === 0) {
            text = trimmed;
          }
        }
      }
    }
  }
  let resolved: number = 0;
  if (msRaw !== undefined) {
    if (typeof msRaw === 'number') {
      resolved = parseErkeDateTime(msRaw);
    } else if (typeof msRaw === 'string') {
      resolved = parseErkeDateTimeLoose(msRaw);
    }
  }
  // 真实接口同时返回 ISO 与 *_datetime 墙钟文本，优先使用 *_datetime 文本。
  if (resolved <= 0 && text.length > 0) {
    resolved = parseErkeDateTimeLoose(text);
  }
  if (resolved <= 0 && iso.length > 0) {
    resolved = parseErkeDateTimeLoose(iso);
  }
  return { iso: iso, text: text, resolved: resolved };
}

function extractList(value: Object | null, keys: string[]): Object[] | null {
  if (value === null) {
    return null;
  }
  if (Array.isArray(value)) {
    return value as Object[];
  }
  const record: Record<string, Object> | null = asRecord(value);
  if (record === null) {
    return null;
  }
  for (const key of keys) {
    if (!hasKey(record, key)) {
      continue;
    }
    const raw: Object | undefined = record[key];
    if (raw === undefined || raw === null) {
      return [];
    }
    if (Array.isArray(raw)) {
      return raw as Object[];
    }
    const nested: Record<string, Object> | null = asRecord(raw);
    if (nested !== null) {
      const nestedKeys: string[] = ['items', 'list', 'rows', 'records', 'data'];
      for (const nestedKey of nestedKeys) {
        if (hasKey(nested, nestedKey) && Array.isArray(nested[nestedKey])) {
          return nested[nestedKey] as Object[];
        }
      }
    }
    return [];
  }
  return null;
}

function timeTextValue(value: Object | undefined): string {
  if (value === undefined || value === null) {
    return '';
  }
  if (typeof value === 'string') {
    const trimmed: string = value.trim();
    if (trimmed.length === 0) {
      return '';
    }
    const parsed: number = parseErkeDateTimeLoose(trimmed);
    return parsed > 0 ? formatErkeDateTime(parsed) : trimmed;
  }
  if (typeof value === 'number') {
    const parsed: number = parseErkeDateTime(value);
    return parsed > 0 ? formatErkeDateTime(parsed) : '';
  }
  return '';
}

function firstTimeText(record: Record<string, Object>, keys: string[]): string {
  for (const key of keys) {
    if (!hasKey(record, key)) {
      continue;
    }
    const value: Object | undefined = record[key];
    if (value === undefined || value === null) {
      continue;
    }
    const text: string = timeTextValue(value);
    if (text.length > 0) {
      return text;
    }
  }
  return '';
}

function nonNegativeNumberValue(value: Object | undefined | null): number | null {
  if (value === undefined || value === null) {
    return null;
  }
  if (typeof value === 'number') {
    return Number.isFinite(value) && value >= 0 ? value : null;
  }
  if (typeof value === 'string') {
    const trimmed: string = value.trim();
    if (trimmed.length === 0) {
      return null;
    }
    const parsed: number = Number(trimmed);
    return Number.isFinite(parsed) && parsed >= 0 ? parsed : null;
  }
  return null;
}

function positiveIntegerValue(value: Object | undefined | null): number {
  if (typeof value === 'number') {
    return Number.isInteger(value) && value > 0 ? value : 0;
  }
  if (typeof value === 'string') {
    const trimmed: string = value.trim();
    if (!/^\d+$/.test(trimmed)) {
      return 0;
    }
    const parsed: number = Number.parseInt(trimmed, 10);
    return Number.isInteger(parsed) && parsed > 0 ? parsed : 0;
  }
  return 0;
}

function termSemesterText(value: Object | undefined): string {
  if (value === undefined || value === null) {
    return '';
  }
  if (typeof value === 'number') {
    if (value === 1) {
      return '第一学期';
    }
    if (value === 2) {
      return '第二学期';
    }
    if (value === 3) {
      return '第三学期';
    }
    return `${value}学期`;
  }
  if (typeof value === 'string') {
    const token: string = value.trim();
    if (token.length === 0) {
      return '';
    }
    if (token.includes('学期')) {
      return token;
    }
    if (/^\d+$/.test(token)) {
      const numeric: number = Number.parseInt(token, 10);
      if (numeric === 1) {
        return '第一学期';
      }
      if (numeric === 2) {
        return '第二学期';
      }
      if (numeric === 3) {
        return '第三学期';
      }
      return `第${numeric}学期`;
    }
    return token;
  }
  return '';
}

function schoolYearFromTerm(record: Record<string, Object>,
  term: Record<string, Object> | null): string {
  const direct: string = firstText(record, ['schoolYear', 'school_year', 'xn']);
  if (direct.length > 0) {
    return direct;
  }
  if (term === null) {
    return '';
  }
  const fromTerm: string = firstText(term, ['school_year', 'schoolYear', 'xn']);
  if (fromTerm.length > 0) {
    return fromTerm;
  }
  const startYear: number = firstNumber(term, ['start_year', 'startYear'], 0);
  const endYear: number = firstNumber(term, ['end_year', 'endYear'], 0);
  if (startYear > 0 && endYear > 0) {
    return `${startYear}-${endYear}`;
  }
  return '';
}

function termLabelFromTerm(record: Record<string, Object>,
  term: Record<string, Object> | null): string {
  const direct: string = firstText(record,
    ['termLabel', 'term_label', 'termName', 'term_name']);
  if (direct.length > 0) {
    return direct;
  }
  if (term === null) {
    return '';
  }
  const schoolYear: string = schoolYearFromTerm(record, term);
  const semester: string = termSemesterText(firstValueOne(term,
    ['term', 'term_name', 'termName', 'name']));
  if (schoolYear.length > 0 && semester.length > 0) {
    if (semester.includes(schoolYear)) {
      return semester;
    }
    if (schoolYear.endsWith('学年')) {
      return `${schoolYear}${semester}`;
    }
    return `${schoolYear}学年${semester}`;
  }
  if (semester.length > 0) {
    return semester;
  }
  return schoolYear;
}

function periodTermNumber(term: Record<string, Object> | null): number {
  if (term === null) {
    return 0;
  }
  const value: number = positiveIntegerValue(firstValueOne(term, ['term']));
  return value === 1 || value === 2 ? value : 0;
}

function periodSchoolYearOrdinal(raw: Record<string, Object>): number {
  return positiveIntegerValue(firstValueOne(raw, ['school_year', 'schoolYear']));
}

function periodIsActive(raw: Record<string, Object>): boolean {
  const value: Object | undefined = firstValueOne(raw, ['is_active', 'isActive']);
  if (value === undefined || value === null) {
    return true;
  }
  return boolValue(value);
}

function periodActivityTimeText(periodable: Record<string, Object> | null): string {
  if (periodable === null) {
    return '';
  }
  return firstTimeText(periodable, ['started_at_datetime']);
}

function parsePeriodRecord(raw: Record<string, Object>): ErkePeriodRecord {
  const term: Record<string, Object> | null = asRecord(firstValueOne(raw, ['term']));
  const periodable: Record<string, Object> | null = asRecord(firstValueOne(raw, ['periodable']));
  let termId: string = firstText(raw, ['termId', 'term_id']);
  if (termId.length === 0 && term !== null) {
    termId = firstText(term, ['id']);
  }
  const schoolYear: string = schoolYearFromTerm(raw, term);
  const termLabel: string = termLabelFromTerm(raw, term);
  let activityId: number = firstNumber(raw, ['activityId', 'activity_id']);
  if (activityId <= 0) {
    activityId = firstNumber(raw, ['periodable_id', 'periodableId']);
  }
  if (activityId <= 0 && periodable !== null) {
    activityId = firstNumber(periodable, ['id']);
  }
  let activityName: string = firstText(raw,
    ['activityName', 'activity_name', 'name', 'title']);
  if (activityName.length === 0 && periodable !== null) {
    activityName = firstText(periodable, ['name', 'title']);
  }
  let sourceType: string = firstText(raw, ['sourceType', 'source_type', 'source', 'type']);
  if (sourceType.length === 0) {
    sourceType = firstText(raw, ['periodable_type', 'periodableType']);
  }
  let createdAtText: string = firstTimeText(raw,
    ['createdAtText', 'created_at_text', 'created_at_datetime', 'createdAt',
      'created_at', 'createdTime', 'created_time', 'time']);
  if (createdAtText.length === 0 && periodable !== null) {
    createdAtText = firstTimeText(periodable,
      ['started_at_datetime', 'started_at', 'start_time', 'startedAt']);
  }
  const activityTimeText: string = periodActivityTimeText(periodable);
  const parsed: ErkePeriodRecord = {
    id: firstNumber(raw, ['id', 'recordId', 'record_id']),
    periods: firstNumber(raw, ['periods', 'period', 'hours', 'hour']),
    topGroupId: firstNumber(raw,
      ['topGroupId', 'top_group_id', 'top_activity_group_id', 'topActivityGroupId',
        'topGroup', 'top_group']),
    groupId: firstNumber(raw,
      ['groupId', 'group_id', 'activity_group_id', 'activityGroupId', 'group']),
    termId: termId,
    schoolYear: schoolYear,
    termLabel: termLabel,
    activityId: activityId,
    activityName: activityName,
    sourceType: sourceType,
    createdAtText: createdAtText,
    schoolYearOrdinal: periodSchoolYearOrdinal(raw),
    termNumber: periodTermNumber(term),
    isActive: periodIsActive(raw)
  };
  if (activityTimeText.length > 0) {
    parsed.activityTimeText = activityTimeText;
  }
  return parsed;
}

function isPeriodGroupRecord(record: Record<string, Object>): boolean {
  if (hasKey(record, 'items')) {
    return true;
  }
  const hasGroupMetrics: boolean = hasKey(record, 'min_periods_in_uni') ||
    hasKey(record, 'max_periods_in_uni') || hasKey(record, 'children') ||
    hasKey(record, 'rules');
  if (hasGroupMetrics && !hasKey(record, 'periodable_type') &&
    !hasKey(record, 'periodable_id') && !hasKey(record, 'top_activity_group_id') &&
    !hasKey(record, 'activity_group_id')) {
    return true;
  }
  return false;
}

function hasPeriodRecordShape(record: Record<string, Object>): boolean {
  if (hasKey(record, 'periodable_type') || hasKey(record, 'periodable_id') ||
    hasKey(record, 'top_activity_group_id') || hasKey(record, 'activity_group_id') ||
    hasKey(record, 'periodable') || hasKey(record, 'term') || hasKey(record, 'term_id') ||
    hasKey(record, 'created_at_datetime')) {
    return true;
  }
  if (hasKey(record, 'topGroupId') || hasKey(record, 'top_group_id') ||
    hasKey(record, 'groupId') || hasKey(record, 'group_id') ||
    hasKey(record, 'activityName') || hasKey(record, 'activity_name') ||
    hasKey(record, 'termLabel') || hasKey(record, 'term_label') ||
    hasKey(record, 'schoolYear') || hasKey(record, 'school_year') ||
    hasKey(record, 'activityId') || hasKey(record, 'activity_id')) {
    return true;
  }
  if (typeof record['periods'] === 'number' && !isPeriodGroupRecord(record)) {
    return true;
  }
  return false;
}

function collectPeriodRecords(entries: Object[], output: ErkePeriodRecord[]): void {
  for (const entry of entries) {
    const record: Record<string, Object> | null = asRecord(entry);
    if (record === null) {
      continue;
    }
    if (isPeriodGroupRecord(record)) {
      const itemsRaw: Object | undefined = record['items'];
      if (Array.isArray(itemsRaw)) {
        collectPeriodRecords(itemsRaw as Object[], output);
      } else if (!hasKey(record, 'items') && Array.isArray(record['periods'])) {
        collectPeriodRecords(record['periods'] as Object[], output);
      }
      continue;
    }
    if (!hasPeriodRecordShape(record) && !hasKey(record, 'id')) {
      continue;
    }
    output.push(parsePeriodRecord(record));
  }
}

function parsePeriodRecordList(items: Object[]): ErkePeriodRecord[] {
  const result: ErkePeriodRecord[] = [];
  collectPeriodRecords(items, result);
  return result;
}

function looksLikeModule(record: Record<string, Object>): boolean {
  return hasKey(record, 'minPeriods') || hasKey(record, 'min_periods') ||
    hasKey(record, 'min_periods_in_uni') || hasKey(record, 'max_periods_in_uni') ||
    hasKey(record, 'earnedPeriods') || hasKey(record, 'earned_periods') ||
    hasKey(record, 'maxCredit') || hasKey(record, 'max_credit') ||
    hasKey(record, 'maxPeriods') || hasKey(record, 'max_periods');
}

function modulePeriodRecords(raw: Record<string, Object>): ErkePeriodRecord[] {
  const keys: string[] = ['records', 'periodRecords', 'period_records', 'periods', 'items', 'list'];
  for (const key of keys) {
    if (!hasKey(raw, key)) {
      continue;
    }
    const value: Object | undefined = raw[key];
    if (Array.isArray(value)) {
      return parsePeriodRecordList(value as Object[]);
    }
  }
  return [];
}

function moduleEarnedPeriods(raw: Record<string, Object>,
  records: ErkePeriodRecord[]): number {
  const explicit: Object | undefined = firstValueOne(raw,
    ['earnedPeriods', 'earned_periods', 'earned', 'finishedPeriods', 'finished_periods']);
  if (explicit !== undefined && explicit !== null && !Array.isArray(explicit)) {
    return numberValue(explicit);
  }
  const periodsRaw: Object | undefined = raw['periods'];
  if (periodsRaw !== undefined && periodsRaw !== null && !Array.isArray(periodsRaw)) {
    if (typeof periodsRaw === 'number') {
      return numberValue(periodsRaw);
    }
    if (typeof periodsRaw === 'string' && periodsRaw.trim().length > 0) {
      return numberValue(periodsRaw);
    }
  }
  let total: number = 0;
  for (const record of records) {
    total += record.periods;
  }
  return total;
}

function parseModuleRules(raw: Record<string, Object>): ErkeModuleRule[] {
  const rulesRaw: Object | undefined = raw['rules'];
  if (rulesRaw === undefined || rulesRaw === null || !Array.isArray(rulesRaw)) {
    return [];
  }
  const result: ErkeModuleRule[] = [];
  for (const entry of rulesRaw as Object[]) {
    const record: Record<string, Object> | null = asRecord(entry);
    if (record === null) {
      continue;
    }
    const schoolYear: number = positiveIntegerValue(
      firstValueOne(record, ['school_year', 'schoolYear']));
    const term: number = positiveIntegerValue(firstValueOne(record, ['term']));
    if (schoolYear <= 0 || (term !== 1 && term !== 2)) {
      continue;
    }
    const required: number | null = nonNegativeNumberValue(
      firstValueOne(record, ['required_periods', 'requiredPeriods']));
    if (required === null) {
      continue;
    }
    const optional: number | null = nonNegativeNumberValue(
      firstValueOne(record, ['optional_periods', 'optionalPeriods']));
    result.push({
      schoolYear: schoolYear,
      term: term,
      requiredPeriods: required,
      optionalPeriods: optional
    });
  }
  return result;
}

function parseModule(raw: Record<string, Object>): ErkeModuleProgress {
  const records: ErkePeriodRecord[] = modulePeriodRecords(raw);
  return {
    id: firstNumber(raw, ['id', 'groupId', 'group_id', 'topGroupId', 'top_group_id']),
    name: firstText(raw, ['name', 'moduleName', 'module_name', 'groupName', 'group_name', 'title']),
    minPeriods: firstNumber(raw,
      ['minPeriods', 'min_periods', 'min_periods_in_uni', 'requirePeriods', 'require_periods']),
    maxPeriods: firstNumber(raw,
      ['maxPeriods', 'max_periods', 'max_periods_in_uni', 'limitPeriods', 'limit_periods']),
    ratio: firstNumber(raw, ['ratio', 'progressRatio', 'progress_ratio', 'rate']),
    maxCredit: firstNumber(raw, ['maxCredit', 'max_credit', 'maxScore', 'max_score', 'credit']),
    earnedPeriods: moduleEarnedPeriods(raw, records),
    records: records,
    rules: parseModuleRules(raw),
    entryYear: 0
  };
}

function coverUrlFromRecord(raw: Record<string, Object>): string {
  const direct: string = firstText(raw,
    ['coverUrl', 'cover_url', 'image', 'imageUrl', 'image_url', 'poster']);
  if (direct.length > 0) {
    return direct;
  }
  if (!hasKey(raw, 'cover')) {
    return '';
  }
  const coverRaw: Object | undefined = raw['cover'];
  if (typeof coverRaw === 'string') {
    return coverRaw.trim();
  }
  const cover: Record<string, Object> | null = asRecord(coverRaw);
  if (cover === null) {
    return '';
  }
  const url: string = firstText(cover, ['url', 'fullUrl', 'full_url']);
  if (url.length > 0) {
    return url;
  }
  return firstText(cover, ['path', 'filePath', 'file_path']);
}

function parseActivityRecord(raw: Record<string, Object>): ErkeActivity {
  const start: ErkeTimeValue = readTimeValue(raw,
    ['startTimeIso', 'start_time_iso', 'startAtIso', 'start_at_iso'],
    ['startTime', 'start_time', 'startAt', 'start_at', 'beginTime', 'begin_time',
      'activityStartTime', 'activity_start_time', 'startDate', 'start_date',
      'started_at', 'startedAt', 'started_at_datetime', 'startedAtDatetime'],
    ['startTimeText', 'start_time_text', 'started_at_datetime', 'startedAtDatetime'],
    ['startTimeMs', 'start_time_ms', 'startTimestamp', 'start_timestamp']);
  const end: ErkeTimeValue = readTimeValue(raw,
    ['endTimeIso', 'end_time_iso', 'endAtIso', 'end_at_iso'],
    ['endTime', 'end_time', 'endAt', 'end_at', 'finishTime', 'finish_time',
      'activityEndTime', 'activity_end_time', 'endDate', 'end_date',
      'ended_at', 'endedAt', 'ended_at_datetime', 'endedAtDatetime'],
    ['endTimeText', 'end_time_text', 'ended_at_datetime', 'endedAtDatetime'],
    ['endTimeMs', 'end_time_ms', 'endTimestamp', 'end_timestamp']);
  const applyStart: ErkeTimeValue = readTimeValue(raw,
    ['applyStartTimeIso', 'apply_start_time_iso', 'applyStartAtIso', 'apply_start_at_iso'],
    ['applyStartTime', 'apply_start_time', 'applyStartAt', 'apply_start_at',
      'applyBeginTime', 'apply_begin_time', 'enrollStartTime', 'enroll_start_time',
      'signupStartTime', 'signup_start_time',
      'apply_started_at', 'applyStartedAt', 'apply_started_at_datetime',
      'applyStartedAtDatetime'],
    ['applyStartTimeText', 'apply_start_time_text', 'apply_started_at_datetime',
      'applyStartedAtDatetime'],
    ['applyStartTimeMs', 'apply_start_time_ms']);
  const applyEnd: ErkeTimeValue = readTimeValue(raw,
    ['applyEndTimeIso', 'apply_end_time_iso', 'applyEndAtIso', 'apply_end_at_iso'],
    ['applyEndTime', 'apply_end_time', 'applyEndAt', 'apply_end_at',
      'applyFinishTime', 'apply_finish_time', 'enrollEndTime', 'enroll_end_time',
      'signupEndTime', 'signup_end_time',
      'apply_ended_at', 'applyEndedAt', 'apply_ended_at_datetime',
      'applyEndedAtDatetime'],
    ['applyEndTimeText', 'apply_end_time_text', 'apply_ended_at_datetime',
      'applyEndedAtDatetime'],
    ['applyEndTimeMs', 'apply_end_time_ms']);
  return {
    id: firstNumber(raw, ['id', 'activityId', 'activity_id']),
    name: firstText(raw, ['name', 'activityName', 'activity_name', 'title']),
    host: firstText(raw, ['host', 'hostName', 'host_name', 'organizer', 'organizeName', 'organize_name']),
    campusId: firstNumber(raw, ['campusId', 'campus_id', 'campus']),
    topGroupId: firstNumber(raw,
      ['topGroupId', 'top_group_id', 'top_activity_group_id', 'topActivityGroupId',
        'topGroup', 'top_group']),
    groupId: firstNumber(raw,
      ['groupId', 'group_id', 'activity_group_id', 'activityGroupId', 'group']),
    groupName: firstNameFrom(raw,
      ['groupName', 'group_name', 'clubName', 'club_name', 'stuOrgName', 'stu_org_name',
        'group', 'stu_org', 'stuOrg']),
    isLabour: firstBool(raw, ['isLabour', 'is_labour', 'labour', 'isLabor']),
    periods: firstNumber(raw, ['periods', 'period', 'periodNum', 'period_num', 'creditPeriods']),
    address: firstText(raw, ['address', 'location', 'place', 'activityAddress', 'activity_address', 'venue']),
    startTimeIso: start.iso,
    startTimeText: start.text,
    startTimeMs: start.resolved,
    endTimeIso: end.iso,
    endTimeText: end.text,
    endTimeMs: end.resolved,
    applyStartTimeIso: applyStart.iso,
    applyStartTimeText: applyStart.text,
    applyStartTimeMs: applyStart.resolved,
    applyEndTimeIso: applyEnd.iso,
    applyEndTimeText: applyEnd.text,
    applyEndTimeMs: applyEnd.resolved,
    applyType: firstText(raw, ['applyType', 'apply_type', 'signupType', 'signup_type']),
    capacity: firstNumber(raw,
      ['capacity', 'quota', 'maxPeople', 'max_people', 'limitCount', 'limit_count',
        'maxNumber', 'max_number', 'peopleLimit', 'people_limit',
        'apply_limit', 'applyLimit']),
    enrolled: firstNumber(raw,
      ['enrolled', 'appliedCount', 'applied_count', 'applyCount', 'apply_count',
        'joinCount', 'join_count', 'currentCount', 'current_count', 'participantCount',
        'students_count', 'studentsCount']),
    applyStatus: firstText(raw, ['applyStatus', 'apply_status', 'signupStatus', 'signup_status',
      'enrollStatus', 'enroll_status']),
    activityStatus: firstText(raw, ['activityStatus', 'activity_status', 'status', 'state']),
    coverUrl: coverUrlFromRecord(raw),
    isApplyNeedAudit: firstBool(raw,
      ['isApplyNeedAudit', 'is_apply_need_audit', 'needAudit', 'need_audit', 'isAudit', 'is_audit']),
    isApplied: firstBool(raw, ['isApplied', 'is_applied', 'applied', 'hasApplied', 'has_applied'])
  };
}

function parseParticipateRecord(raw: Record<string, Object>): ErkeParticipateRecord {
  return {
    id: firstNumber(raw, ['id', 'recordId', 'record_id']),
    activityId: firstNumber(raw, ['activityId', 'activity_id']),
    activityName: firstText(raw, ['activityName', 'activity_name', 'name', 'title']),
    status: firstText(raw, ['status', 'statusText', 'status_text', 'participateStatus', 'participate_status']),
    score: firstNumber(raw, ['score', 'rating', 'grade']),
    periods: firstNumber(raw, ['periods', 'period', 'hours']),
    createdAtText: timeTextValue(firstValueOne(raw,
      ['createdAtText', 'created_at_text', 'createdAt', 'created_at', 'time', 'createdTime']))
  };
}

function parseParticipateRecordList(items: Object[]): ErkeParticipateRecord[] {
  const result: ErkeParticipateRecord[] = [];
  for (const item of items) {
    const record: Record<string, Object> | null = asRecord(item);
    if (record !== null) {
      result.push(parseParticipateRecord(record));
    }
  }
  return result;
}

function looksSessionMessage(message: string): boolean {
  const token: string = message.trim().toLowerCase();
  if (token.length === 0) {
    return false;
  }
  if (token.includes('未登录') || token.includes('请登录') || token.includes('请先登录') ||
    token.includes('登录已过期') || token.includes('登录失效') || token.includes('登录过期') ||
    token.includes('重新登录') || token.includes('未授权') || token.includes('未认证') ||
    token.includes('认证失败')) {
    return true;
  }
  if (token.includes('unauthorized') || token.includes('unauthenticated') ||
    token.includes('session expired') || token.includes('login required')) {
    return true;
  }
  if ((token.includes('token') || token.includes('会话') || token.includes('凭证')) &&
    (token.includes('失效') || token.includes('过期') || token.includes('无效') || token.includes('错误'))) {
    return true;
  }
  return false;
}

function isSuccessCode(code: number): boolean {
  return SUCCESS_CODES.indexOf(code) >= 0;
}

function isStatusCodeToken(value: string): boolean {
  const token: string = value.trim().toLowerCase();
  if (token.length === 0) {
    return false;
  }
  if (/^-?\d+$/.test(token)) {
    return true;
  }
  return token === 'success' || token === 'ok' || token === 'true' ||
    token === 'false' || token === 'error' || token === 'fail' || token === 'failed';
}

function extractPeriodList(value: Object): Object[] | null {
  if (Array.isArray(value)) {
    return value as Object[];
  }
  const record: Record<string, Object> | null = asRecord(value);
  if (record === null) {
    return null;
  }
  const keys: string[] = ['items', 'list', 'rows', 'records', 'periodRecords',
    'period_records', 'periods', 'data'];
  for (const key of keys) {
    if (!hasKey(record, key)) {
      continue;
    }
    const raw: Object | undefined = record[key];
    if (Array.isArray(raw)) {
      return raw as Object[];
    }
    const nested: Record<string, Object> | null = asRecord(raw);
    if (nested !== null) {
      const nestedKeys: string[] = ['items', 'list', 'rows', 'records', 'data', 'periods'];
      for (const nestedKey of nestedKeys) {
        if (hasKey(nested, nestedKey) && Array.isArray(nested[nestedKey])) {
          return nested[nestedKey] as Object[];
        }
      }
    }
  }
  return null;
}

function supportsListPayloadKeys(record: Record<string, Object>): boolean {
  const keys: string[] = ['items', 'list', 'rows', 'records', 'activities', 'data', 'result',
    'modules', 'courses', 'periods', 'periodRecords', 'period_records', 'participateRecords',
    'participate_records'];
  for (const key of keys) {
    if (hasKey(record, key)) {
      return true;
    }
  }
  return false;
}

export class ErkeParser {
  /**
   * 解析 `{status, result}` 与旧版 `{code, result}`（同时兼容 `data`/`msg`/`message` 包装）。
   * 错误码、401/419 或登录/会话文案统一抛出带分类的 ErkeError。
   */
  static decode(input: string | Object): ErkeDecoded {
    let root: Object;
    if (typeof input === 'string') {
      const trimmed: string = input.trim();
      if (trimmed.length === 0) {
        throw new ErkeError('二课接口返回了空响应', ErkeErrorKind.PROTOCOL);
      }
      if (trimmed.startsWith('<') || trimmed.includes('authserver/login') ||
        trimmed.includes('/cgi/cas-login')) {
        throw new ErkeError('二课会话已失效，请重新登录', ErkeErrorKind.SESSION);
      }
      try {
        root = JSON.parse(trimmed) as Object;
      } catch (error) {
        throw new ErkeError('二课接口返回了无法解析的数据', ErkeErrorKind.PROTOCOL);
      }
    } else {
      root = input;
    }
    if (Array.isArray(root)) {
      return { code: 200, message: '', payload: root, hasPayload: true };
    }
    const record: Record<string, Object> | null = asRecord(root);
    if (record === null) {
      throw new ErkeError('二课接口返回了无法解析的数据', ErkeErrorKind.PROTOCOL);
    }

    let hasCode: boolean = hasKey(record, 'code') || hasKey(record, 'statusCode') ||
      hasKey(record, 'errcode');
    let code: number = 200;
    let codeRaw: Object | undefined = firstValueOne(record, ['code', 'statusCode', 'errcode']);
    if (!hasCode && hasKey(record, 'status')) {
      const statusRaw: Object | undefined = record['status'];
      const structuralStatus: boolean = hasKey(record, 'result') || hasKey(record, 'data') ||
        typeof statusRaw === 'number' || typeof statusRaw === 'boolean' ||
        (typeof statusRaw === 'string' && isStatusCodeToken(statusRaw));
      if (structuralStatus) {
        hasCode = true;
        codeRaw = statusRaw;
      }
    }
    if (hasCode && codeRaw !== undefined && codeRaw !== null) {
      if (typeof codeRaw === 'number') {
        code = codeRaw;
      } else if (typeof codeRaw === 'boolean') {
        code = codeRaw ? 200 : 500;
      } else if (typeof codeRaw === 'string') {
        const token: string = codeRaw.trim();
        if (/^-?\d+$/.test(token)) {
          code = Number.parseInt(token, 10);
        } else {
          const lower: string = token.toLowerCase();
          code = lower === 'success' || lower === 'ok' || lower === 'true' ? 200 : 500;
        }
      } else {
        code = 500;
      }
    }

    let message: string = firstText(record,
      ['msg', 'message', 'error', 'errmsg', 'error_msg', 'errorMessage', 'error_message']);
    const hasResultKey: boolean = hasKey(record, 'result');
    const hasDataKey: boolean = hasKey(record, 'data');
    const rawPayload: Object | undefined = hasResultKey ? record['result'] :
      (hasDataKey ? record['data'] : undefined);
    let payload: Object | null = null;
    let hasPayload: boolean = false;
    if (rawPayload !== undefined && rawPayload !== null) {
      if (typeof rawPayload === 'string') {
        const trimmed: string = rawPayload.trim();
        if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
          (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
          try {
            payload = JSON.parse(trimmed) as Object;
            hasPayload = true;
          } catch (error) {
            message = message.length > 0 ? message : trimmed;
          }
        } else {
          message = message.length > 0 ? message : trimmed;
        }
      } else if (typeof rawPayload === 'number' || typeof rawPayload === 'boolean') {
        message = message.length > 0 ? message : `${rawPayload}`;
      } else {
        payload = rawPayload;
        hasPayload = true;
      }
    } else if (hasResultKey || hasDataKey) {
      hasPayload = true;
    }

    const successFlag: Object | undefined = firstValueOne(record, ['success', 'ok']);
    let explicitFailure: boolean = false;
    if (successFlag !== undefined) {
      if (typeof successFlag === 'boolean' && !successFlag) {
        explicitFailure = true;
      } else if (typeof successFlag === 'string') {
        const token: string = successFlag.trim().toLowerCase();
        explicitFailure = token === 'false' || token === '0' || token === 'no';
      } else if (typeof successFlag === 'number' && successFlag === 0) {
        explicitFailure = true;
      }
    }
    const failed: boolean = (hasCode && !isSuccessCode(code)) || explicitFailure;
    if (code === 401 || code === 419 || (failed && looksSessionMessage(message))) {
      throw new ErkeError(message.length > 0 ? message : '二课会话已失效，请重新登录',
        ErkeErrorKind.SESSION);
    }
    if (failed) {
      throw new ErkeError(message.length > 0 ? message : '二课接口返回错误', ErkeErrorKind.PROTOCOL);
    }
    if (!hasResultKey && !hasDataKey && !hasCode && !hasKey(record, 'success') &&
      !hasKey(record, 'ok') && !hasKey(record, 'msg') && !hasKey(record, 'message')) {
      // 直接传入领域对象（测试或内部调用）时原样作为 payload。
      payload = record;
      hasPayload = true;
    } else if (!hasPayload && supportsListPayloadKeys(record)) {
      payload = record;
      hasPayload = true;
    }
    return { code: code, message: message, payload: payload, hasPayload: hasPayload };
  }

  static parseMessage(input: string | Object): string {
    return ErkeParser.decode(input).message;
  }

  private static requirePayload(decoded: ErkeDecoded, label: string): Object {
    if (!decoded.hasPayload || decoded.payload === null) {
      throw new ErkeError(`${label}数据格式异常`, ErkeErrorKind.PROTOCOL);
    }
    return decoded.payload;
  }

  static parseOverview(input: string | Object): ErkeOverview {
    const payload: Object = ErkeParser.requirePayload(ErkeParser.decode(input), '二课概览');
    let record: Record<string, Object> | null = asRecord(payload);
    if (record === null) {
      throw new ErkeError('二课概览数据格式异常', ErkeErrorKind.PROTOCOL);
    }
    const knownKeys: string[] = ['studentName', 'student_name', 'xm', 'name', 'totalPeriods',
      'total_periods', 'periods', 'collegeName', 'college_name', 'college', 'campusId', 'campus_id',
      'activitiesCount', 'activities_count', 'entryYear', 'entry_year', 'majorName', 'major_name',
      'major', 'year_limit', 'labourPeriods', 'labour_periods', 'status'];
    let found: boolean = false;
    for (const key of knownKeys) {
      if (hasKey(record, key)) {
        found = true;
        break;
      }
    }
    if (!found) {
      const nested: Record<string, Object> | null = asRecord(firstValueOne(record,
        ['overview', 'student', 'info']));
      if (nested !== null) {
        record = nested;
      } else {
        throw new ErkeError('二课概览数据格式异常', ErkeErrorKind.PROTOCOL);
      }
    }
    let yearLimit: number = firstNumber(record, ['yearLimit', 'year_limit', 'xznx'], 0);
    if (yearLimit <= 0) {
      yearLimit = nestedChildNumber(record, ['major'], ['year_limit', 'yearLimit'], 0);
    }
    return {
      studentName: firstText(record, ['studentName', 'student_name', 'xm', 'name']),
      campusId: firstNumber(record, ['campusId', 'campus_id', 'xqid']),
      entryYear: firstNumber(record, ['entryYear', 'entry_year', 'nj']),
      status: firstText(record, ['status', 'studentStatus', 'student_status']),
      collegeName: firstNameFrom(record,
        ['collegeName', 'college_name', 'departmentName', 'department_name', 'college']),
      majorName: firstNameFrom(record,
        ['majorName', 'major_name', 'specialityName', 'speciality_name', 'major']),
      yearLimit: yearLimit,
      totalPeriods: firstNumber(record, ['totalPeriods', 'total_periods', 'periods']),
      activitiesCount: firstNumber(record, ['activitiesCount', 'activities_count', 'activityCount', 'activity_count']),
      labourPeriods: firstNumber(record, ['labourPeriods', 'labour_periods', 'laborPeriods', 'labor_periods']),
      canUseLabour: firstBool(record, ['canUseLabour', 'can_use_labour', 'canUseLabor', 'can_use_labor'])
    };
  }

  static parsePeriodRecords(input: string | Object): ErkePeriodRecord[] {
    const decoded: ErkeDecoded = ErkeParser.decode(input);
    const payload: Object = ErkeParser.requirePayload(decoded, '二课学时明细');
    const list: Object[] | null = extractPeriodList(payload);
    if (list !== null) {
      return parsePeriodRecordList(list);
    }
    const record: Record<string, Object> | null = asRecord(payload);
    if (record !== null) {
      if (isPeriodGroupRecord(record)) {
        return [];
      }
      if (hasPeriodRecordShape(record) || hasKey(record, 'id')) {
        return [parsePeriodRecord(record)];
      }
    }
    throw new ErkeError('二课学时明细数据格式异常', ErkeErrorKind.PROTOCOL);
  }

  static parseDashboardModules(input: string | Object): ErkeDashboardModules {
    const decoded: ErkeDecoded = ErkeParser.decode(input);
    const payload: Object = ErkeParser.requirePayload(decoded, '二课模块进度');
    const moduleList: Object[] | null = extractList(payload,
      ['modules', 'courses', 'courseList', 'course_list', 'list', 'items']);
    const payloadRecord: Record<string, Object> | null = asRecord(payload);
    const topRecordList: Object[] | null = payloadRecord === null ? null :
      extractList(payloadRecord,
        ['periods', 'periodRecords', 'period_records', 'periodList', 'period_list', 'records']);
    let sourceModules: Object[] | null = moduleList;
    if (sourceModules === null) {
      const record: Record<string, Object> | null = asRecord(payload);
      if (record !== null && looksLikeModule(record)) {
        sourceModules = [record];
      }
    }
    if (sourceModules === null && topRecordList === null) {
      throw new ErkeError('二课模块数据格式异常', ErkeErrorKind.PROTOCOL);
    }
    const modules: ErkeModuleProgress[] = [];
    const flattened: ErkePeriodRecord[] = [];
    const safeModules: Object[] = sourceModules === null ? [] : sourceModules;
    for (const item of safeModules) {
      const record: Record<string, Object> | null = asRecord(item);
      if (record === null) {
        continue;
      }
      const module: ErkeModuleProgress = parseModule(record);
      modules.push(module);
      for (const periodRecord of module.records) {
        flattened.push(periodRecord);
      }
    }
    const periodRecords: ErkePeriodRecord[] = topRecordList !== null
      ? parsePeriodRecordList(topRecordList) : flattened;
    return { modules: modules, periodRecords: periodRecords };
  }

  static parseModules(input: string | Object): ErkeModuleProgress[] {
    return ErkeParser.parseDashboardModules(input).modules;
  }

  static parseActivity(input: Record<string, Object>): ErkeActivity {
    return parseActivityRecord(input);
  }

  static parseActivityPage(input: string | Object, fallbackPage: number = 1): ErkeActivityPage {
    const decoded: ErkeDecoded = ErkeParser.decode(input);
    const payload: Object = ErkeParser.requirePayload(decoded, '二课活动列表');
    const list: Object[] | null = extractList(payload,
      ['items', 'list', 'rows', 'records', 'activities', 'data']);
    if (list === null) {
      throw new ErkeError('二课活动列表数据格式异常', ErkeErrorKind.PROTOCOL);
    }
    const items: ErkeActivity[] = [];
    for (const item of list) {
      const record: Record<string, Object> | null = asRecord(item);
      if (record !== null) {
        items.push(parseActivityRecord(record));
      }
    }
    const record: Record<string, Object> | null = asRecord(payload);
    if (record === null) {
      const page: number = fallbackPage > 0 ? fallbackPage : 1;
      return { items: items, currentPage: page, lastPage: page, total: items.length };
    }
    let currentPage: number = firstNumber(record,
      ['currentPage', 'current_page', 'page', 'pageNum', 'page_num', 'pageNo', 'page_no'], fallbackPage);
    if (currentPage <= 0) {
      currentPage = fallbackPage > 0 ? fallbackPage : 1;
    }
    const pageSize: number = firstNumber(record,
      ['pageSize', 'page_size', 'per_page', 'perPage', 'size', 'limit', 'rows'], 45);
    let total: number = firstNumber(record, ['total', 'totalCount', 'total_count', 'count'], items.length);
    if (total < items.length) {
      total = items.length;
    }
    let lastPage: number = firstNumber(record,
      ['lastPage', 'last_page', 'totalPage', 'total_page', 'pages', 'pageCount', 'page_count'], 0);
    if (lastPage <= 0) {
      if (total > items.length && pageSize > 0) {
        lastPage = Math.max(currentPage, Math.ceil(total / pageSize));
      } else {
        lastPage = currentPage;
      }
    }
    if (lastPage < currentPage) {
      lastPage = currentPage;
    }
    return { items: items, currentPage: currentPage, lastPage: lastPage, total: total };
  }

  static parseActivities(input: string | Object): ErkeActivity[] {
    return ErkeParser.parseActivityPage(input).items;
  }

  static parseActivityDetail(input: string | Object): ErkeActivityDetail {
    const decoded: ErkeDecoded = ErkeParser.decode(input);
    const payload: Object = ErkeParser.requirePayload(decoded, '二课活动详情');
    const payloadRecord: Record<string, Object> | null = asRecord(payload);
    if (payloadRecord === null) {
      throw new ErkeError('二课活动详情数据格式异常', ErkeErrorKind.PROTOCOL);
    }
    let activityRecord: Record<string, Object> = payloadRecord;
    let detailRecord: Record<string, Object> = payloadRecord;
    const nestedActivity: Record<string, Object> | null = asRecord(firstValueOne(payloadRecord,
      ['activity', 'activityInfo', 'activity_info']));
    if (nestedActivity !== null) {
      activityRecord = nestedActivity;
    }
    const nestedDetail: Record<string, Object> | null = asRecord(firstValueOne(payloadRecord,
      ['detail', 'activityDetail', 'activity_detail']));
    if (nestedDetail !== null) {
      detailRecord = nestedDetail;
      if (nestedActivity === null) {
        const innerActivity: Record<string, Object> | null = asRecord(firstValueOne(nestedDetail,
          ['activity', 'activityInfo', 'activity_info']));
        activityRecord = innerActivity !== null ? innerActivity : nestedDetail;
      }
    }
    const activity: ErkeActivity = parseActivityRecord(activityRecord);
    if (activity.id <= 0) {
      activity.id = firstNumberFrom([detailRecord, payloadRecord], ['activityId', 'activity_id', 'id']);
    }
    if (activity.name.length === 0) {
      activity.name = firstTextFrom([detailRecord, payloadRecord],
        ['activityName', 'activity_name', 'name', 'title']);
    }
    const sources: Record<string, Object>[] = [detailRecord, payloadRecord, activityRecord];
    const isApplied: boolean = firstBoolFrom(sources,
      ['isApplied', 'is_applied', 'applied', 'hasApplied', 'has_applied']);
    activity.isApplied = activity.isApplied || isApplied;
    if (activity.enrolled <= 0) {
      const enrolled: number = firstNumberFrom(sources,
        ['students_count', 'studentsCount', 'enrolled', 'appliedCount', 'applied_count',
          'applyCount', 'apply_count', 'joinCount', 'join_count', 'participantCount'], 0);
      if (enrolled > 0) {
        activity.enrolled = enrolled;
      }
    }
    const collegesRaw: Object | undefined = firstValue(sources,
      ['colleges', 'collegeNames', 'college_names', 'collegeList', 'college_list']);
    const colleges: string[] = [];
    if (Array.isArray(collegesRaw)) {
      for (const item of collegesRaw as Object[]) {
        if (typeof item === 'string') {
          const trimmed: string = item.trim();
          if (trimmed.length > 0) {
            colleges.push(trimmed);
          }
        } else {
          const itemRecord: Record<string, Object> | null = asRecord(item);
          if (itemRecord !== null) {
            const name: string = firstText(itemRecord, ['name', 'collegeName', 'college_name', 'title']);
            if (name.length > 0) {
              colleges.push(name);
            }
          }
        }
      }
    } else if (typeof collegesRaw === 'string') {
      for (const part of collegesRaw.split(/[,，、;；]/)) {
        const trimmed: string = part.trim();
        if (trimmed.length > 0) {
          colleges.push(trimmed);
        }
      }
    }
    let participateRaw: Object[] | null = extractList(detailRecord,
      ['participateRecords', 'participate_records', 'participateRecordList', 'records']);
    if (participateRaw === null) {
      participateRaw = extractList(payloadRecord,
        ['participateRecords', 'participate_records', 'participateRecordList', 'records']);
    }
    const participateRecords: ErkeParticipateRecord[] = participateRaw === null
      ? [] : parseParticipateRecordList(participateRaw);
    return {
      activity: activity,
      content: firstTextFrom(sources,
        ['content', 'activityContent', 'activity_content', 'description', 'intro', 'introduction', 'detail']),
      departmentName: firstNestedNameFrom(sources,
        ['departmentName', 'department_name', 'department']),
      stuOrgName: firstNestedNameFrom(sources,
        ['stuOrgName', 'stu_org_name', 'clubName', 'club_name', 'organizationName',
          'organization_name', 'stu_org', 'stuOrg', 'group']),
      colleges: colleges,
      participateWay: firstTextFrom(sources,
        ['participateWay', 'participate_way', 'joinWay', 'join_way']),
      participateType: firstTextFrom(sources, ['participateType', 'participate_type']),
      isLocationLimit: firstBoolFrom(sources,
        ['isLocationLimit', 'is_location_limit', 'locationLimit', 'location_limit']),
      isApplied: isApplied,
      participateRecords: participateRecords
    };
  }

  static parseParticipateRecords(input: string | Object): ErkeParticipateRecord[] {
    const decoded: ErkeDecoded = ErkeParser.decode(input);
    const payload: Object = ErkeParser.requirePayload(decoded, '二课参与记录');
    const list: Object[] | null = extractList(payload,
      ['items', 'list', 'rows', 'records', 'participateRecords', 'participate_records', 'data']);
    if (list === null) {
      const record: Record<string, Object> | null = asRecord(payload);
      if (record !== null && supportsListPayloadKeys(record)) {
        return [];
      }
      if (record !== null && (hasKey(record, 'activityId') || hasKey(record, 'activityName') ||
        hasKey(record, 'status'))) {
        return [parseParticipateRecord(record)];
      }
      throw new ErkeError('二课参与记录数据格式异常', ErkeErrorKind.PROTOCOL);
    }
    return parseParticipateRecordList(list);
  }
}
