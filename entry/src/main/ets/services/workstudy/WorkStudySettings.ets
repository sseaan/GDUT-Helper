import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import {
  WORK_STUDY_DEFAULT_HOURLY_WAGE,
  WORK_STUDY_MAX_CACHED_MONTHS,
  WorkStudyBrief,
  WorkStudyMonthCache,
  WorkStudySettings,
  WorkStudyTimesheetItem,
  defaultWorkStudySettings
} from './WorkStudyModels';
import {
  isIsoDate,
  isValidMonth,
  normalizeBriefValue
} from './WorkStudyLogic';
import { CredentialsStore, SavedCredentials } from '../jxfw/CredentialsStore';

const STORE_NAME: string = 'workstudy_settings';
const KEY_HOURLY_WAGE: string = 'workStudyHourlyWage';
const KEY_JOB_ID: string = 'workStudyJobId';
const KEY_ONE_PERIOD_ONE_HOUR: string = 'workStudyOnePeriodOneHour';

const CACHE_STORE_NAME: string = 'workstudy_cache';
const CACHE_KEY: string = 'cachedMonths';

function normalizeWage(value: Object): number {
  return typeof value === 'number' && Number.isFinite(value) && value > 0
    ? value : WORK_STUDY_DEFAULT_HOURLY_WAGE;
}

function validString(value: Object): string {
  return typeof value === 'string' ? value : '';
}

function validNumber(value: Object, fallback: number = 0): number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : fallback;
}

function sanitizeTimeSequence(value: Object): string[] {
  const result: string[] = [];
  if (!Array.isArray(value)) {
    return result;
  }
  for (const item of value as Object[]) {
    if (typeof item === 'string' && item.trim().length > 0) {
      result.push(item.trim());
    }
  }
  return result;
}

function sanitizeItem(raw: Object): WorkStudyTimesheetItem | null {
  if (raw === null || raw === undefined || typeof raw !== 'object' || Array.isArray(raw)) {
    return null;
  }
  const record: Record<string, Object> = raw as Record<string, Object>;
  const workDate: string = validString(record['workDate']).trim();
  if (!isIsoDate(workDate)) {
    return null;
  }
  return {
    id: validString(record['id']),
    jobApplicationId: validString(record['jobApplicationId']),
    workDate: workDate,
    timeSequence: sanitizeTimeSequence(record['timeSequence']),
    evaluation: validString(record['evaluation']),
    workingHours: validNumber(record['workingHours'])
  };
}

function sanitizeBrief(raw: Object): WorkStudyBrief {
  if (raw === null || raw === undefined || typeof raw !== 'object' || Array.isArray(raw)) {
    return { workDays: 0, hourlyWage: 0, workingHours: 0, wage: 0 };
  }
  const record: Record<string, Object> = raw as Record<string, Object>;
  return {
    workDays: normalizeBriefValue(validNumber(record['workDays'])),
    hourlyWage: normalizeBriefValue(validNumber(record['hourlyWage'])),
    workingHours: normalizeBriefValue(validNumber(record['workingHours'])),
    wage: normalizeBriefValue(validNumber(record['wage']))
  };
}

/** Validates an object restored from preferences into a month cache entry. */
export function sanitizeMonthCache(raw: Object): WorkStudyMonthCache | null {
  if (raw === null || raw === undefined || typeof raw !== 'object' || Array.isArray(raw)) {
    return null;
  }
  const record: Record<string, Object> = raw as Record<string, Object>;
  const month: string = validString(record['month']).trim();
  if (!isValidMonth(month)) {
    return null;
  }
  const accountId: string = validString(record['accountId']).trim().toLowerCase();
  const jobApplicationId: string = validString(record['jobApplicationId']).trim();
  if (accountId.length === 0 || jobApplicationId.length === 0) {
    return null;
  }
  const items: WorkStudyTimesheetItem[] = [];
  const rawItems: Object = record['items'];
  if (Array.isArray(rawItems)) {
    for (const entry of rawItems as Object[]) {
      const item: WorkStudyTimesheetItem | null = sanitizeItem(entry);
      if (item !== null) {
        items.push(item);
      }
    }
  }
  return {
    month: month,
    jobApplicationId: jobApplicationId,
    jobName: validString(record['jobName']),
    brief: sanitizeBrief(record['brief']),
    items: items,
    accountId: accountId,
    lastSyncAt: validNumber(record['lastSyncAt'])
  };
}

function parseMonths(raw: Object): Record<string, WorkStudyMonthCache> {
  const result: Record<string, WorkStudyMonthCache> = {};
  if (typeof raw !== 'string' || raw.trim().length === 0) {
    return result;
  }
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (error) {
    return result;
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' ||
    Array.isArray(parsed)) {
    return result;
  }
  const records: Record<string, Object> = parsed as Record<string, Object>;
  for (const key of Object.keys(records)) {
    const cache: WorkStudyMonthCache | null = sanitizeMonthCache(records[key]);
    if (cache !== null) {
      result[cacheKey(cache)] = cache;
    }
  }
  return result;
}

function cacheKey(cache: WorkStudyMonthCache): string {
  return `${cache.accountId}|${cache.jobApplicationId}|${cache.month}`;
}

function pruneMonths(months: Record<string, WorkStudyMonthCache>): Record<string, WorkStudyMonthCache> {
  const byAccount: Map<string, WorkStudyMonthCache[]> = new Map<string, WorkStudyMonthCache[]>();
  for (const key of Object.keys(months)) {
    const cache: WorkStudyMonthCache = months[key];
    const group: WorkStudyMonthCache[] | undefined = byAccount.get(cache.accountId);
    if (group === undefined) {
      byAccount.set(cache.accountId, [cache]);
    } else {
      group.push(cache);
    }
  }
  const result: Record<string, WorkStudyMonthCache> = {};
  byAccount.forEach((entries: WorkStudyMonthCache[]) => {
    entries.sort((a: WorkStudyMonthCache, b: WorkStudyMonthCache): number =>
      b.lastSyncAt - a.lastSyncAt);
    const limit: number = Math.min(entries.length, WORK_STUDY_MAX_CACHED_MONTHS);
    for (let i = 0; i < limit; i++) {
      result[cacheKey(entries[i])] = entries[i];
    }
  });
  return result;
}

async function readMonths(context: common.Context): Promise<Record<string, WorkStudyMonthCache>> {
  try {
    const store = await preferences.getPreferences(context, CACHE_STORE_NAME);
    const raw: Object = await store.get(CACHE_KEY, '') as Object;
    return parseMonths(raw);
  } catch (error) {
    return {};
  }
}

async function writeMonths(
  context: common.Context,
  months: Record<string, WorkStudyMonthCache>
): Promise<void> {
  const store = await preferences.getPreferences(context, CACHE_STORE_NAME);
  await store.put(CACHE_KEY, JSON.stringify(pruneMonths(months)));
  await store.flush();
}

/**
 * Work-study settings and cloud month cache. Only local preferences are used:
 * credentials are never stored here, and personal timesheets stay on device.
 */
export class WorkStudySettingsStore {
  /** Current saved CAS account key; empty when unknown (cache must not be reused). */
  static async currentAccount(context: common.Context): Promise<string> {
    try {
      const saved: SavedCredentials | null = await CredentialsStore.load();
      if (saved === null || typeof saved.username !== 'string') {
        return '';
      }
      return saved.username.trim().toLowerCase();
    } catch (error) {
      return '';
    }
  }

  static async load(context: common.Context): Promise<WorkStudySettings> {
    const fallback: WorkStudySettings = defaultWorkStudySettings();
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const wage: Object = await store.get(KEY_HOURLY_WAGE, fallback.hourlyWage) as Object;
      const jobId: Object = await store.get(KEY_JOB_ID, fallback.jobId) as Object;
      const onePeriod: Object = await store.get(
        KEY_ONE_PERIOD_ONE_HOUR, fallback.onePeriodOneHour) as Object;
      return {
        hourlyWage: normalizeWage(wage),
        jobId: typeof jobId === 'string' ? jobId.trim() : '',
        onePeriodOneHour: onePeriod === true
      };
    } catch (error) {
      return fallback;
    }
  }

  static async save(context: common.Context, settings: WorkStudySettings): Promise<void> {
    const normalized: WorkStudySettings = {
      hourlyWage: normalizeWage(settings.hourlyWage),
      jobId: typeof settings.jobId === 'string' ? settings.jobId.trim() : '',
      onePeriodOneHour: settings.onePeriodOneHour === true
    };
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_HOURLY_WAGE, normalized.hourlyWage);
    await store.put(KEY_JOB_ID, normalized.jobId);
    await store.put(KEY_ONE_PERIOD_ONE_HOUR, normalized.onePeriodOneHour);
    await store.flush();
  }

  static async loadMonths(context: common.Context): Promise<Record<string, WorkStudyMonthCache>> {
    const account: string = await WorkStudySettingsStore.currentAccount(context);
    const result: Record<string, WorkStudyMonthCache> = {};
    if (account.length === 0) {
      return result;
    }
    const months: Record<string, WorkStudyMonthCache> = await readMonths(context);
    for (const key of Object.keys(months)) {
      const cache: WorkStudyMonthCache = months[key];
      if (cache.accountId !== account) {
        continue;
      }
      const existing: WorkStudyMonthCache | undefined = result[cache.month];
      if (existing === undefined || cache.lastSyncAt > existing.lastSyncAt) {
        result[cache.month] = cache;
      }
    }
    return result;
  }

  static async loadMonth(
    context: common.Context,
    month: string,
    jobApplicationId: string = ''
  ): Promise<WorkStudyMonthCache | null> {
    if (!isValidMonth(month)) {
      return null;
    }
    const account: string = await WorkStudySettingsStore.currentAccount(context);
    if (account.length === 0) {
      return null;
    }
    const wantedJob: string = typeof jobApplicationId === 'string'
      ? jobApplicationId.trim() : '';
    const months: Record<string, WorkStudyMonthCache> = await readMonths(context);
    let selected: WorkStudyMonthCache | null = null;
    for (const key of Object.keys(months)) {
      const cache: WorkStudyMonthCache = months[key];
      if (cache.accountId !== account || cache.month !== month) {
        continue;
      }
      if (wantedJob.length > 0 && cache.jobApplicationId !== wantedJob) {
        continue;
      }
      if (selected === null || cache.lastSyncAt > selected.lastSyncAt) {
        selected = cache;
      }
    }
    return selected;
  }

  /** Returns false when the cache could not be persisted; callers keep remote data in memory. */
  static async saveMonth(context: common.Context, cache: WorkStudyMonthCache): Promise<boolean> {
    const account: string = await WorkStudySettingsStore.currentAccount(context);
    if (account.length === 0) {
      return false;
    }
    const sanitized: WorkStudyMonthCache | null = sanitizeMonthCache(cache as Object);
    if (sanitized === null || sanitized.accountId !== account) {
      return false;
    }
    const next: WorkStudyMonthCache = {
      month: sanitized.month,
      jobApplicationId: sanitized.jobApplicationId,
      jobName: sanitized.jobName,
      brief: sanitized.brief,
      items: sanitized.items,
      accountId: sanitized.accountId,
      lastSyncAt: sanitized.lastSyncAt > 0 ? sanitized.lastSyncAt : Date.now()
    };
    try {
      const months: Record<string, WorkStudyMonthCache> = await readMonths(context);
      months[cacheKey(next)] = next;
      await writeMonths(context, months);
      return true;
    } catch (error) {
      return false;
    }
  }

  static async clearMonth(
    context: common.Context,
    month: string,
    jobApplicationId: string = ''
  ): Promise<boolean> {
    const account: string = await WorkStudySettingsStore.currentAccount(context);
    if (account.length === 0) {
      return false;
    }
    const wantedJob: string = typeof jobApplicationId === 'string'
      ? jobApplicationId.trim() : '';
    try {
      const months: Record<string, WorkStudyMonthCache> = await readMonths(context);
      const next: Record<string, WorkStudyMonthCache> = {};
      for (const key of Object.keys(months)) {
        const cache: WorkStudyMonthCache = months[key];
        const shouldRemove: boolean = cache.accountId === account &&
          cache.month === month &&
          (wantedJob.length === 0 || cache.jobApplicationId === wantedJob);
        if (!shouldRemove) {
          next[key] = cache;
        }
      }
      await writeMonths(context, next);
      return true;
    } catch (error) {
      return false;
    }
  }

  static async clearAll(context: common.Context): Promise<boolean> {
    try {
      const store = await preferences.getPreferences(context, CACHE_STORE_NAME);
      await store.put(CACHE_KEY, '{}');
      await store.flush();
      return true;
    } catch (error) {
      return false;
    }
  }
}
