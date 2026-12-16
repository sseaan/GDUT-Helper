import { Course } from '../model/TimetableModels';

/**
 * Imported courses store per-week 授课内容 in the existing `content` column:
 *   @@GDUT_WEEK_CONTENT_V1@@{"weeks":{"16":"...","17":"..."},"legacy":"..."}
 *
 * - `weeks` is keyed by the actual semester week; a missing week is empty and
 *   must never fall back to another week.
 * - `legacy` keeps an old untagged value for data compatibility, but weekly
 *   reads never expose it (the old value has no reliable week association).
 * - Non-IMPORT courses keep plain course-level content as before.
 */
export const WEEK_CONTENT_MARKER: string = '@@GDUT_WEEK_CONTENT_V1@@';

const MAX_WEEK: number = 30;

interface StoredCourseContent {
  weeks: Record<string, string>;
  legacy?: string;
}

function validWeek(week: number): boolean {
  return typeof week === 'number' && Number.isFinite(week) &&
    Math.floor(week) === week && week >= 1 && week <= MAX_WEEK;
}

function decodeCourseContent(content: string): StoredCourseContent {
  if (typeof content !== 'string' || content.length === 0) {
    return { weeks: {} };
  }
  if (!content.startsWith(WEEK_CONTENT_MARKER)) {
    return { weeks: {}, legacy: content };
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(content.substring(WEEK_CONTENT_MARKER.length)) as Object;
  } catch (error) {
    return { weeks: {}, legacy: content };
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' ||
    Array.isArray(parsed)) {
    return { weeks: {}, legacy: content };
  }
  const root: Record<string, Object> = parsed as Record<string, Object>;
  const weeks: Record<string, string> = {};
  const rawWeeks: Object | undefined = root['weeks'];
  if (rawWeeks !== undefined && rawWeeks !== null && typeof rawWeeks === 'object' &&
    !Array.isArray(rawWeeks)) {
    const records: Record<string, Object> = rawWeeks as Record<string, Object>;
    for (const key of Object.keys(records)) {
      const week: number = /^[1-9]\d*$/.test(key) ? Number.parseInt(key, 10) : 0;
      const value: Object = records[key];
      if (validWeek(week) && typeof value === 'string' && value.trim().length > 0) {
        weeks[key] = value;
      }
    }
  }
  const result: StoredCourseContent = { weeks: weeks };
  const legacyValue: Object | undefined = root['legacy'];
  if (typeof legacyValue === 'string' && legacyValue.length > 0) {
    result.legacy = legacyValue;
  }
  return result;
}

function encodeCourseContent(value: StoredCourseContent): string {
  const stored: StoredCourseContent = { weeks: value.weeks };
  if (value.legacy !== undefined && value.legacy.length > 0) {
    stored.legacy = value.legacy;
  }
  if (Object.keys(stored.weeks).length === 0) {
    return stored.legacy !== undefined ? stored.legacy : '';
  }
  // JSON.stringify orders integer-index keys ascending, so no manual sort is needed.
  return WEEK_CONTENT_MARKER + JSON.stringify(stored);
}

function writeWeek(
  target: StoredCourseContent,
  week: number,
  value: string,
  allowClear: boolean
): boolean {
  if (!validWeek(week)) {
    return false;
  }
  const key: string = `${week}`;
  const current: string | undefined = target.weeks[key];
  if (value.length === 0) {
    if (!allowClear || current === undefined) {
      return false;
    }
    const remaining: Record<string, string> = {};
    for (const existing of Object.keys(target.weeks)) {
      if (existing !== key) {
        remaining[existing] = target.weeks[existing];
      }
    }
    target.weeks = remaining;
    return true;
  }
  if (current === value) {
    return false;
  }
  target.weeks[key] = value;
  return true;
}

function mergeInto(
  existingContent: string,
  source: StoredCourseContent,
  trimSource: boolean
): string {
  const target: StoredCourseContent = decodeCourseContent(existingContent);
  let changed: boolean = false;
  for (const key of Object.keys(source.weeks)) {
    const week: number = Number.parseInt(key, 10);
    const raw: string = source.weeks[key];
    const value: string = trimSource ? raw.trim() : raw;
    if (writeWeek(target, week, value, false)) {
      changed = true;
    }
  }
  if (source.legacy !== undefined && source.legacy.length > 0 &&
    (target.legacy === undefined || target.legacy.length === 0)) {
    target.legacy = source.legacy;
    changed = true;
  }
  return changed ? encodeCourseContent(target) : existingContent;
}

/** Resolves the content visible for one course in one actual semester week. */
export function resolveCourseContent(content: string, source: string, week: number): string {
  if (typeof content !== 'string' || content.length === 0) {
    return '';
  }
  if (source !== 'IMPORT') {
    return content;
  }
  if (!content.startsWith(WEEK_CONTENT_MARKER) || !validWeek(week)) {
    // Old untagged 教务 content has no week association; never share it across weeks.
    return '';
  }
  const value: string | undefined = decodeCourseContent(content).weeks[`${week}`];
  return value === undefined ? '' : value;
}

export function courseContentForWeek(course: Course, week: number): string {
  return resolveCourseContent(course.content, course.source, week);
}

/**
 * Sets/clears one week of an IMPORT course while preserving every other week
 * and any legacy value. Non-IMPORT courses continue to store plain content.
 */
export function setCourseContentForWeek(
  existingContent: string,
  source: string,
  week: number,
  content: string
): string {
  if (source !== 'IMPORT') {
    return content;
  }
  if (!validWeek(week)) {
    return existingContent;
  }
  const value: string = typeof content === 'string' ? content.trim() : '';
  const target: StoredCourseContent = decodeCourseContent(existingContent);
  return writeWeek(target, week, value, true) ?
    encodeCourseContent(target) : existingContent;
}

/** Applies non-empty per-week content updates without touching other weeks. */
export function mergeWeekContentUpdates(
  existingContent: string,
  updates: Map<number, string>
): string {
  const weeks: Record<string, string> = {};
  updates.forEach((value: string, week: number) => {
    if (validWeek(week) && typeof value === 'string') {
      weeks[`${week}`] = value;
    }
  });
  return mergeInto(existingContent, { weeks: weeks }, true);
}

export function mergeCourseWeekContent(
  existingContent: string,
  week: number,
  content: string
): string {
  const weeks: Record<string, string> = {};
  if (validWeek(week) && typeof content === 'string') {
    weeks[`${week}`] = content;
  }
  return mergeInto(existingContent, { weeks: weeks }, true);
}

/**
 * Merges freshly synced content into an existing course:
 * - incoming per-week entries win for their own weeks;
 * - existing entries for weeks not present in the incoming data are preserved;
 * - existing legacy/manual text is retained and never spread to other weeks.
 */
export function mergeCourseContents(existingContent: string, incomingContent: string): string {
  if (typeof incomingContent !== 'string' || incomingContent.length === 0) {
    return existingContent;
  }
  const incoming: StoredCourseContent = decodeCourseContent(incomingContent);
  if (Object.keys(incoming.weeks).length === 0) {
    return existingContent.length > 0 ? existingContent : incomingContent;
  }
  return mergeInto(existingContent, incoming, false);
}
