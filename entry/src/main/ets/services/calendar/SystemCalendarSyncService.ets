import { common, abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { calendarManager } from '@kit.CalendarKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Course, CourseException, Event, Semester } from '../../domain/model/TimetableModels';
import { TimetableRepository } from '../../data/TimetableRepository';
import {
  buildDesired,
  DesiredCalendarEvent,
  fingerprintOfEvent,
  isOwnedEvent,
  toSystemEvent
} from './CalendarSyncPlan';
import { CalendarSyncEntry, CalendarSyncStore } from './CalendarSyncStore';

export const CALENDAR_SYNC_KEY: string = 'calendarSyncEnabled';
const STORE_NAME: string = 'calendar_sync';
const LEGACY_KEY_PREFIX: string = 'legacy:';
const CLEANUP_PENDING_TEXT: string = '部分系统日历事件清理失败，将在下次打开应用时重试';
const PARTIAL_SYNC_TEXT: string = '部分系统日历事件同步失败，将在下次刷新时重试';
const PERMISSION_DENIED_TEXT: string = '未获得系统日历权限，请在系统设置中允许访问日历';
const SYNC_FAILED_TEXT: string = '系统日历同步失败，将在下次刷新时重试';

export enum CalendarSyncErrorCode {
  REMOVE_FAILED = 'CALENDAR_REMOVE_FAILED',
  PARTIAL_FAILED = 'CALENDAR_PARTIAL_FAILED'
}

/** 可辨识的日历清理/同步错误，调用方（如备份）可据此提示待重试。 */
export class CalendarSyncError extends Error {
  readonly code: CalendarSyncErrorCode;
  readonly remaining: number;

  constructor(code: CalendarSyncErrorCode, message: string, remaining: number = 0) {
    super(message);
    this.name = 'CalendarSyncError';
    this.code = code;
    this.remaining = remaining;
  }
}

interface ReconcileResult {
  count: number;
  failures: number;
  remaining: number;
}

export class SystemCalendarSyncService {
  private static queueTail: Promise<void> = Promise.resolve();
  private static syncing: Promise<number> | null = null;
  private static lastCount: number = 0;
  private static lastError: string = '';
  private static lastRefreshFailed: boolean = false;

  static lastSyncedCount(): number {
    return SystemCalendarSyncService.lastCount;
  }

  static lastErrorText(): string {
    return SystemCalendarSyncService.lastError;
  }

  private static enqueue<T>(task: () => Promise<T>): Promise<T> {
    const previous: Promise<void> = SystemCalendarSyncService.queueTail;
    let release: () => void = () => {};
    SystemCalendarSyncService.queueTail = new Promise<void>((resolve: () => void) => {
      release = resolve;
    });
    return previous.then(async (): Promise<T> => {
      try {
        return await task();
      } finally {
        release();
      }
    });
  }

  private static logWarn(message: string, error: Object): void {
    const detail: string = error instanceof Error ? error.message : 'unknown error';
    hilog.warn(0x0000, 'CalendarSync', '%{public}s: %{public}s', message, detail);
  }

  private static toError(error: Object, fallback: string): Error {
    return error instanceof Error ? error : new Error(fallback);
  }

  private static async writeEnabled(context: common.Context, enabled: boolean): Promise<void> {
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(CALENDAR_SYNC_KEY, enabled);
    await store.flush();
    AppStorage.setOrCreate(CALENDAR_SYNC_KEY, enabled);
  }

  /** 在队列内部读取持久开关；读取失败直接抛出，不能当作 false 触发清理。 */
  private static async readEnabled(context: common.Context): Promise<boolean> {
    const store = await preferences.getPreferences(context, STORE_NAME);
    const value = await store.get(CALENDAR_SYNC_KEY, false);
    const enabled: boolean = value === true;
    AppStorage.setOrCreate(CALENDAR_SYNC_KEY, enabled);
    return enabled;
  }

  static async loadSetting(context: common.Context): Promise<void> {
    try {
      AppStorage.setOrCreate(CALENDAR_SYNC_KEY, await SystemCalendarSyncService.readEnabled(context));
    } catch (error) {
      AppStorage.setOrCreate(CALENDAR_SYNC_KEY, false);
    }
  }

  static async setEnabled(context: common.UIAbilityContext, enabled: boolean): Promise<boolean> {
    if (!enabled) {
      return SystemCalendarSyncService.enqueue(async (): Promise<boolean> => {
        await SystemCalendarSyncService.writeEnabled(context, false);
        try {
          const result: ReconcileResult = await SystemCalendarSyncService.reconcile(context, []);
          if (result.failures > 0) {
            SystemCalendarSyncService.lastCount = 0;
            SystemCalendarSyncService.lastError = CLEANUP_PENDING_TEXT;
            return false;
          }
          SystemCalendarSyncService.lastCount = 0;
          SystemCalendarSyncService.lastError = '';
          return true;
        } catch (error) {
          SystemCalendarSyncService.lastCount = 0;
          SystemCalendarSyncService.lastError = CLEANUP_PENDING_TEXT;
          SystemCalendarSyncService.logWarn('disable cleanup failed', error);
          return false;
        }
      });
    }
    return SystemCalendarSyncService.enqueue(async (): Promise<boolean> => {
      const granted: boolean = await SystemCalendarSyncService.requestPermissions(context);
      if (!granted) {
        await SystemCalendarSyncService.writeEnabled(context, false);
        SystemCalendarSyncService.lastError = PERMISSION_DENIED_TEXT;
        return false;
      }
      await SystemCalendarSyncService.writeEnabled(context, true);
      SystemCalendarSyncService.lastError = '';
      try {
        await SystemCalendarSyncService.refreshInternal(context);
      } catch (error) {
        SystemCalendarSyncService.lastError = SYNC_FAILED_TEXT;
        SystemCalendarSyncService.logWarn('sync after enable failed', error);
      }
      return true;
    });
  }

  static async refreshIfEnabled(context: common.Context): Promise<void> {
    await SystemCalendarSyncService.refresh(context);
    if (SystemCalendarSyncService.lastRefreshFailed) {
      throw new CalendarSyncError(CalendarSyncErrorCode.PARTIAL_FAILED,
        SystemCalendarSyncService.lastError.length > 0 ?
          SystemCalendarSyncService.lastError : PARTIAL_SYNC_TEXT, 0);
    }
  }

  static async refresh(context: common.Context): Promise<number> {
    if (SystemCalendarSyncService.syncing !== null) {
      return SystemCalendarSyncService.syncing;
    }
    const task: Promise<number> = SystemCalendarSyncService.enqueue(
      () => SystemCalendarSyncService.refreshInternal(context));
    SystemCalendarSyncService.syncing = task;
    try {
      return await task;
    } finally {
      if (SystemCalendarSyncService.syncing === task) {
        SystemCalendarSyncService.syncing = null;
      }
    }
  }

  static async removeSynced(context: common.Context): Promise<void> {
    return SystemCalendarSyncService.enqueue(async (): Promise<void> => {
      try {
        const result: ReconcileResult = await SystemCalendarSyncService.reconcile(context, []);
        if (result.failures > 0) {
          SystemCalendarSyncService.lastCount = 0;
          SystemCalendarSyncService.lastError = CLEANUP_PENDING_TEXT;
          throw new CalendarSyncError(CalendarSyncErrorCode.REMOVE_FAILED,
            `系统日历清理失败，仍有 ${result.remaining} 个事件待重试`, result.remaining);
        }
        SystemCalendarSyncService.lastCount = 0;
        SystemCalendarSyncService.lastError = '';
      } catch (error) {
        if (error instanceof CalendarSyncError) {
          throw error;
        }
        SystemCalendarSyncService.lastCount = 0;
        SystemCalendarSyncService.lastError = CLEANUP_PENDING_TEXT;
        SystemCalendarSyncService.logWarn('remove failed', error);
        throw new CalendarSyncError(CalendarSyncErrorCode.REMOVE_FAILED,
          '系统日历清理失败，请稍后重试', 0);
      }
    });
  }

  private static async calendarFor(context: common.Context): Promise<calendarManager.Calendar> {
    const manager = calendarManager.getCalendarManager(context);
    return await manager.getCalendar();
  }

  private static async queryExistingEvents(
    calendar: calendarManager.Calendar,
    ids: number[]
  ): Promise<Map<number, calendarManager.Event> | null> {
    if (ids.length === 0) {
      return new Map<number, calendarManager.Event>();
    }
    try {
      const events: calendarManager.Event[] =
        await calendar.getEvents(calendarManager.EventFilter.filterById(ids));
      if (!Array.isArray(events)) {
        return null;
      }
      const existing: Map<number, calendarManager.Event> = new Map<number, calendarManager.Event>();
      for (const event of events) {
        if (event !== null && event !== undefined && typeof event.id === 'number') {
          existing.set(event.id, event);
        }
      }
      return existing;
    } catch (error) {
      return null;
    }
  }

  private static async isEventMissing(calendar: calendarManager.Calendar, id: number): Promise<boolean> {
    try {
      const events: calendarManager.Event[] =
        await calendar.getEvents(calendarManager.EventFilter.filterById([id]));
      if (!Array.isArray(events)) {
        return false;
      }
      for (const event of events) {
        if (event !== null && event !== undefined && event.id === id) {
          return false;
        }
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  private static async deleteEntry(
    calendar: calendarManager.Calendar,
    entry: CalendarSyncEntry
  ): Promise<boolean> {
    try {
      await calendar.deleteEvent(entry.eventId);
      return true;
    } catch (error) {
      SystemCalendarSyncService.logWarn('delete event failed', error);
      return await SystemCalendarSyncService.isEventMissing(calendar, entry.eventId);
    }
  }

  private static async refreshInternal(context: common.Context): Promise<number> {
    SystemCalendarSyncService.lastRefreshFailed = false;
    let enabled: boolean;
    try {
      enabled = await SystemCalendarSyncService.readEnabled(context);
    } catch (error) {
      SystemCalendarSyncService.lastRefreshFailed = true;
      SystemCalendarSyncService.lastError = SYNC_FAILED_TEXT;
      SystemCalendarSyncService.logWarn('read setting failed', error);
      throw SystemCalendarSyncService.toError(error, SYNC_FAILED_TEXT);
    }
    if (!enabled) {
      try {
        const result: ReconcileResult = await SystemCalendarSyncService.reconcile(context, []);
        if (result.failures > 0) {
          throw new CalendarSyncError(CalendarSyncErrorCode.REMOVE_FAILED,
            `系统日历清理失败，仍有 ${result.remaining} 个事件待重试`, result.remaining);
        }
        SystemCalendarSyncService.lastCount = 0;
        SystemCalendarSyncService.lastError = '';
        return 0;
      } catch (error) {
        SystemCalendarSyncService.lastCount = 0;
        SystemCalendarSyncService.lastRefreshFailed = true;
        SystemCalendarSyncService.lastError = CLEANUP_PENDING_TEXT;
        SystemCalendarSyncService.logWarn('cleanup retry failed', error);
        if (error instanceof CalendarSyncError) {
          throw error;
        }
        throw new CalendarSyncError(CalendarSyncErrorCode.REMOVE_FAILED, CLEANUP_PENDING_TEXT, 0);
      }
    }

    SystemCalendarSyncService.lastError = '';
    try {
      let desired: DesiredCalendarEvent[] = [];
      const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
      if (semester !== null) {
        const courses: Course[] = await TimetableRepository.listCourses(context, semester.id);
        const exceptions: CourseException[] =
          await TimetableRepository.listExceptions(context, semester.id);
        const events: Event[] = await TimetableRepository.listEvents(context, semester.id);
        desired = buildDesired(courses, exceptions, events, semester);
      }
      const result: ReconcileResult = await SystemCalendarSyncService.reconcile(context, desired);
      SystemCalendarSyncService.lastCount = result.count;
      SystemCalendarSyncService.lastError = result.failures > 0 ? PARTIAL_SYNC_TEXT : '';
      SystemCalendarSyncService.lastRefreshFailed = result.failures > 0;
      return result.count;
    } catch (error) {
      SystemCalendarSyncService.lastRefreshFailed = true;
      SystemCalendarSyncService.lastError = SYNC_FAILED_TEXT;
      SystemCalendarSyncService.logWarn('sync failed', error);
      throw SystemCalendarSyncService.toError(error, SYNC_FAILED_TEXT);
    }
  }

  private static async reconcile(
    context: common.Context,
    desired: DesiredCalendarEvent[]
  ): Promise<ReconcileResult> {
    const desiredByKey: Map<string, DesiredCalendarEvent> = new Map<string, DesiredCalendarEvent>();
    for (const item of desired) {
      if (!desiredByKey.has(item.key)) {
        desiredByKey.set(item.key, item);
      }
    }
    const loaded = await CalendarSyncStore.load(context);
    if (loaded.entries.length === 0 && desiredByKey.size === 0) {
      if (loaded.legacyPresent) {
        await CalendarSyncStore.save(context, [], true);
      }
      return { count: 0, failures: 0, remaining: 0 };
    }

    const calendar: calendarManager.Calendar = await SystemCalendarSyncService.calendarFor(context);
    const trackedIds: number[] = [];
    const idSet: Set<number> = new Set<number>();
    for (const entry of loaded.entries) {
      if (!idSet.has(entry.eventId)) {
        idSet.add(entry.eventId);
        trackedIds.push(entry.eventId);
      }
    }
    const existing: Map<number, calendarManager.Event> | null =
      await SystemCalendarSyncService.queryExistingEvents(calendar, trackedIds);
    if (existing === null) {
      // 查询失败时不做任何增删改，等待下次重试。
      return { count: 0, failures: 1, remaining: loaded.entries.length };
    }

    let dirty: boolean = loaded.legacyPresent;
    const finalEntries: CalendarSyncEntry[] = [];
    const claimedKeys: Set<string> = new Set<string>();
    const processedIds: Set<number> = new Set<number>();
    const deferredDeletes: CalendarSyncEntry[] = [];
    const deferredLegacy: CalendarSyncEntry[] = [];
    let failures: number = 0;
    let addFailures: number = 0;

    // 已升级映射：处理期望项（更新/保留），其余延后到新增之后删除。
    for (const entry of loaded.entries) {
      if (entry.key.startsWith(LEGACY_KEY_PREFIX)) {
        continue;
      }
      if (processedIds.has(entry.eventId)) {
        dirty = true;
        continue;
      }
      processedIds.add(entry.eventId);
      const current: calendarManager.Event | undefined = existing.get(entry.eventId);
      const owned: boolean = current !== undefined && isOwnedEvent(current);
      const want: DesiredCalendarEvent | undefined = desiredByKey.get(entry.key);
      if (want !== undefined && !claimedKeys.has(entry.key)) {
        if (current === undefined || !owned) {
          dirty = true;
          continue;
        }
        if (entry.fingerprint === want.fingerprint) {
          claimedKeys.add(entry.key);
          finalEntries.push(entry);
          continue;
        }
        try {
          await calendar.updateEvent(toSystemEvent(want.draft, entry.eventId));
          entry.fingerprint = want.fingerprint;
          dirty = true;
          claimedKeys.add(entry.key);
          finalEntries.push(entry);
        } catch (error) {
          SystemCalendarSyncService.logWarn('update event failed', error);
          if (await SystemCalendarSyncService.isEventMissing(calendar, entry.eventId)) {
            dirty = true;
            continue;
          }
          failures++;
          claimedKeys.add(entry.key);
          finalEntries.push(entry);
        }
        continue;
      }
      if (current === undefined || !owned) {
        dirty = true;
        continue;
      }
      deferredDeletes.push(entry);
    }

    // 旧版仅 ID 映射：先按应用标记 + 内容指纹接管，未接管项等新增成功后再删。
    for (const entry of loaded.entries) {
      if (!entry.key.startsWith(LEGACY_KEY_PREFIX)) {
        continue;
      }
      if (processedIds.has(entry.eventId)) {
        dirty = true;
        continue;
      }
      processedIds.add(entry.eventId);
      const current: calendarManager.Event | undefined = existing.get(entry.eventId);
      if (current === undefined || !isOwnedEvent(current)) {
        dirty = true;
        continue;
      }
      const actualFp: string = fingerprintOfEvent(current);
      let adopted: DesiredCalendarEvent | undefined = undefined;
      for (const want of desiredByKey.values()) {
        if (!claimedKeys.has(want.key) && want.fingerprint === actualFp) {
          adopted = want;
          break;
        }
      }
      if (adopted !== undefined) {
        entry.key = adopted.key;
        entry.fingerprint = adopted.fingerprint;
        dirty = true;
        claimedKeys.add(adopted.key);
        finalEntries.push(entry);
      } else {
        deferredLegacy.push(entry);
      }
    }

    // 先新增缺失项；新增失败时暂不删除旧版映射，避免重复/丢事件。
    for (const want of desiredByKey.values()) {
      if (claimedKeys.has(want.key)) {
        continue;
      }
      try {
        const id: number = await calendar.addEvent(toSystemEvent(want.draft, 0));
        if (typeof id !== 'number' || !Number.isFinite(id) || id <= 0) {
          throw new Error('invalid event id');
        }
        claimedKeys.add(want.key);
        finalEntries.push({ key: want.key, fingerprint: want.fingerprint, eventId: id });
        dirty = true;
      } catch (error) {
        SystemCalendarSyncService.logWarn('add event failed', error);
        failures++;
        addFailures++;
      }
    }

    for (const entry of deferredDeletes) {
      if (await SystemCalendarSyncService.deleteEntry(calendar, entry)) {
        dirty = true;
      } else {
        failures++;
        finalEntries.push(entry);
      }
    }
    for (const entry of deferredLegacy) {
      if (addFailures > 0) {
        finalEntries.push(entry);
      } else if (await SystemCalendarSyncService.deleteEntry(calendar, entry)) {
        dirty = true;
      } else {
        failures++;
        finalEntries.push(entry);
      }
    }

    if (dirty) {
      await CalendarSyncStore.save(context, finalEntries, loaded.legacyPresent);
    }
    const syncedKeys: Set<string> = new Set<string>();
    for (const entry of finalEntries) {
      const want: DesiredCalendarEvent | undefined = desiredByKey.get(entry.key);
      if (want !== undefined && entry.fingerprint === want.fingerprint) {
        syncedKeys.add(entry.key);
      }
    }
    return { count: syncedKeys.size, failures, remaining: finalEntries.length };
  }

  private static async requestPermissions(context: common.UIAbilityContext): Promise<boolean> {
    const permissions: Array<Permissions> = [
      'ohos.permission.READ_CALENDAR',
      'ohos.permission.WRITE_CALENDAR'
    ];
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(context, permissions);
      for (let i = 0; i < result.authResults.length; i++) {
        if (result.authResults[i] !== 0) {
          return false;
        }
      }
      return true;
    } catch (error) {
      return false;
    }
  }
}
