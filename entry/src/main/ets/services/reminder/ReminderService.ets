import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { notificationManager } from '@kit.NotificationKit';
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AgendaIndex, AgendaItem, AgendaKind } from '../../domain/agenda/AgendaEngine';
import { Course, CourseException, Event, Semester } from '../../domain/model/TimetableModels';
import { TimetableRepository } from '../../data/TimetableRepository';
import { stableHash } from '../../common/StableHash';

export const REMINDERS_ENABLED_KEY: string = 'remindersEnabled';
const STORE_NAME: string = 'reminder_settings';
const LEGACY_IDS_KEY: string = 'reminder_ids';
const MAP_KEY: string = 'reminder_map';
const MAP_VERSION: number = 2;
const DAYS_AHEAD: number = 7;
const MAX_REMINDERS: number = 24;
const NEAR_TRIGGER_MS: number = 30 * 1000;

/** 紧凑映射项：业务键哈希（旧数组为空）、reminderId、指纹、触发时间。 */
interface ReminderEntry { k: string; i: number; f: string; a: number; }
interface Target {
  key: string; fingerprint: string; remindAt: number;
  request: reminderAgentManager.ReminderRequestCalendar;
}
interface ReconcileResult { active: number; error: string; }

function parseEntries(raw: string): ReminderEntry[] {
  try {
    const root = JSON.parse(raw) as Record<string, Object>;
    if (root === null || root === undefined || root['v'] !== MAP_VERSION || !Array.isArray(root['e']))
      throw new Error('invalid map');
    const entries: ReminderEntry[] = [];
    for (const item of root['e'] as Object[]) {
      const r = (item === null || item === undefined ? {} : item) as Record<string, Object>;
      if (typeof r['k'] !== 'string' || typeof r['i'] !== 'number' ||
        typeof r['f'] !== 'string' || typeof r['a'] !== 'number') throw new Error('invalid item');
      entries.push({ k: r['k'] as string, i: r['i'] as number, f: r['f'] as string, a: r['a'] as number });
    }
    return entries;
  } catch (error) { throw new Error('提醒映射损坏'); }
}

function parseLegacyIds(value: Object): number[] {
  const result: number[] = [];
  if (value === undefined || value === null || (typeof value === 'string' && value.length === 0))
    return result;
  try {
    const parsed: Object = typeof value === 'string' ? JSON.parse(value) as Object : value;
    if (!Array.isArray(parsed)) throw new Error('invalid legacy');
    for (const item of parsed as Object[]) {
      if (typeof item !== 'number') throw new Error('invalid id');
      if (result.indexOf(item) < 0) result.push(item);
    }
    return result;
  } catch (error) { throw new Error('提醒映射损坏'); }
}

function asCalendar(
  request: reminderAgentManager.ReminderRequest | undefined
): reminderAgentManager.ReminderRequestCalendar | null {
  if (request === undefined || request === null ||
    request.reminderType !== reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR) return null;
  const calendar = request as reminderAgentManager.ReminderRequestCalendar;
  return calendar.dateTime === undefined || calendar.dateTime === null ? null : calendar;
}

function requestSignature(
  request: reminderAgentManager.ReminderRequestCalendar, withNotificationId: boolean
): string {
  const dt: reminderAgentManager.LocalDateTime = request.dateTime;
  let buttons: string = '';
  if (request.actionButton !== undefined) {
    for (const button of request.actionButton) {
      if (button !== undefined) buttons += `${button.title}:${button.type};`;
    }
  }
  const want = request.wantAgent;
  return [
    `${request.reminderType}`,
    `${dt.year}-${dt.month}-${dt.day} ${dt.hour}:${dt.minute}:${dt.second !== undefined ? dt.second : 0}`,
    withNotificationId ? `${request.notificationId !== undefined ? request.notificationId : 0}` : '',
    `${request.slotType !== undefined ? request.slotType : -1}`,
    request.title !== undefined ? request.title : '',
    request.content !== undefined ? request.content : '',
    request.expiredContent !== undefined ? request.expiredContent : '',
    want !== undefined ? want.pkgName : '', want !== undefined ? want.abilityName : '', buttons
  ].join('\u001f');
}

function describeError(error: Object): string {
  if (error instanceof Error && error.message.length > 0) return error.message;
  try {
    const record = error as Record<string, Object>;
    const message: Object = record['message'];
    const code: Object = record['code'];
    if (typeof message === 'string' && message.length > 0)
      return typeof code === 'number' || typeof code === 'string' ? `${code} ${message}` : message;
    if (typeof code === 'number' || typeof code === 'string') return `${code}`;
  } catch (parseError) { /* fall through */ }
  return `${error}`;
}

function isMissingReminder(error: Object): boolean {
  try {
    const code: Object = (error as Record<string, Object>)['code'];
    if (code === 1700003 || code === '1700003') return true;
  } catch (parseError) { /* fall back to message */ }
  const message: string = describeError(error).toLowerCase();
  return message.indexOf('1700003') >= 0 || message.indexOf('reminder does not exist') >= 0 ||
    message.indexOf('reminder not exist') >= 0 || message.indexOf('reminder not found') >= 0 ||
    message.indexOf('提醒不存在') >= 0;
}

export class ReminderService {
  private static queueTail: Promise<void> = Promise.resolve();
  private static refreshing: Promise<number> | null = null;
  private static lastError: string = '';
  private static pendingEntries: ReminderEntry[] | null = null;

  static lastErrorText(): string {
    return ReminderService.lastError;
  }

  private static async acquire(): Promise<() => void> {
    const previous: Promise<void> = ReminderService.queueTail;
    let release: () => void = () => {};
    ReminderService.queueTail = new Promise<void>((resolve: () => void) => {
      release = resolve;
    });
    await previous;
    return release;
  }

  static async loadSetting(context: common.Context): Promise<void> {
    const store = await preferences.getPreferences(context, STORE_NAME);
    const enabled = await store.get(REMINDERS_ENABLED_KEY, false);
    AppStorage.setOrCreate(REMINDERS_ENABLED_KEY, enabled === true);
  }

  private static async persistEnabled(context: common.Context, enabled: boolean): Promise<void> {
    const store = await preferences.getPreferences(context, STORE_NAME);
    let previous: boolean = AppStorage.get<boolean>(REMINDERS_ENABLED_KEY) === true;
    try {
      const stored: Object = await store.get(REMINDERS_ENABLED_KEY, previous);
      previous = stored === true;
    } catch (error) {
      // 读取旧值失败时仍以内存值作为回滚目标，不阻断本次写入。
    }
    try {
      await store.put(REMINDERS_ENABLED_KEY, enabled);
      await store.flush();
      AppStorage.setOrCreate(REMINDERS_ENABLED_KEY, enabled);
    } catch (error) {
      try {
        await store.put(REMINDERS_ENABLED_KEY, previous);
        await store.flush();
      } catch (rollbackError) {
        // 回滚落盘失败时按可读值对齐 AppStorage，避免误报。
      }
      let actual: boolean = previous;
      try {
        actual = (await store.get(REMINDERS_ENABLED_KEY, previous)) === true;
      } catch (readError) {
        actual = previous;
      }
      AppStorage.setOrCreate(REMINDERS_ENABLED_KEY, actual);
      throw error instanceof Error ? error : new Error(describeError(error as Object));
    }
  }

  private static async rollbackDisabled(context: common.Context): Promise<void> {
    try {
      await ReminderService.persistEnabled(context, false);
    } catch (error) {
      try {
        const store = await preferences.getPreferences(context, STORE_NAME);
        const current: Object = await store.get(REMINDERS_ENABLED_KEY, false);
        AppStorage.setOrCreate(REMINDERS_ENABLED_KEY, current === true);
      } catch (readError) {
        // 无法确认持久值时保持现有内存状态，避免误报为已关闭。
      }
    }
  }

  static async setEnabled(context: common.UIAbilityContext, enabled: boolean): Promise<boolean> {
    const release = await ReminderService.acquire();
    try {
      ReminderService.lastError = '';
      if (!enabled) {
        let result: ReconcileResult;
        try {
          result = await ReminderService.clearAll(context);
          await ReminderService.persistEnabled(context, false);
        } catch (error) {
          ReminderService.lastError = describeError(error as Object);
          return false;
        }
        if (result.error.length > 0) ReminderService.lastError = result.error;
        return result.error.length === 0;
      }
      let notificationEnabled = false;
      try { notificationEnabled = await notificationManager.isNotificationEnabled(); }
      catch (error) { notificationEnabled = false; }
      if (!notificationEnabled) {
        try { await notificationManager.requestEnableNotification(context); }
        catch (error) { /* caller shows the system settings hint */ }
        try { notificationEnabled = await notificationManager.isNotificationEnabled(); }
        catch (error) { notificationEnabled = false; }
      }
      if (!notificationEnabled) {
        try { await ReminderService.persistEnabled(context, false); }
        catch (error) { await ReminderService.rollbackDisabled(context); }
        ReminderService.lastError = '请先在系统设置中允许通知';
        return false;
      }
      try {
        await ReminderService.persistEnabled(context, true);
        const count = await ReminderService.refreshInternal(context);
        if (count === 0 && ReminderService.lastError.length > 0) {
          await ReminderService.rollbackDisabled(context);
          return false;
        }
        return true;
      } catch (error) {
        ReminderService.lastError = describeError(error as Object);
        await ReminderService.rollbackDisabled(context);
        return false;
      }
    } finally { release(); }
  }

  static async refreshIfEnabled(context: common.Context): Promise<void> {
    const release = await ReminderService.acquire();
    try {
      ReminderService.lastError = '';
      try {
        await ReminderService.loadSetting(context);
        if (AppStorage.get<boolean>(REMINDERS_ENABLED_KEY) === true) {
          await ReminderService.refreshInternal(context);
        } else {
          const entries = await ReminderService.loadEntries(context);
          if (entries.size > 0) {
            const valid = await ReminderService.loadValidReminders();
            const result = await ReminderService.reconcile(context, [], entries, valid);
            if (result.error.length > 0) ReminderService.lastError = result.error;
          }
        }
      } catch (error) {
        const message = describeError(error as Object);
        ReminderService.lastError = message;
        throw new Error(message);
      }
      if (ReminderService.lastError.length > 0) throw new Error(ReminderService.lastError);
    } finally { release(); }
  }

  static async refresh(context: common.Context): Promise<number> {
    if (ReminderService.refreshing !== null) return ReminderService.refreshing;
    const task: Promise<number> = (async (): Promise<number> => {
      const release = await ReminderService.acquire();
      try {
        try { return await ReminderService.refreshInternal(context); }
        catch (error) {
          ReminderService.lastError = describeError(error as Object);
          throw error instanceof Error ? error : new Error(ReminderService.lastError);
        }
      } finally { release(); }
    })();
    ReminderService.refreshing = task;
    try { return await task; }
    finally { if (ReminderService.refreshing === task) ReminderService.refreshing = null; }
  }

  private static async clearAll(context: common.Context): Promise<ReconcileResult> {
    const entries = await ReminderService.loadEntries(context);
    if (entries.size === 0) return { active: 0, error: '' };
    const valid = await ReminderService.loadValidReminders();
    return ReminderService.reconcile(context, [], entries, valid);
  }

  private static async refreshInternal(context: common.Context): Promise<number> {
    ReminderService.lastError = '';
    if (AppStorage.get<boolean>(REMINDERS_ENABLED_KEY) !== true) {
      ReminderService.lastError = (await ReminderService.clearAll(context)).error;
      return 0;
    }
    const semester = await TimetableRepository.getCurrentSemester(context);
    if (semester === null) {
      ReminderService.lastError = (await ReminderService.clearAll(context)).error;
      return 0;
    }
    const courses = await TimetableRepository.listCourses(context, semester.id);
    const exceptions = await TimetableRepository.listExceptions(context, semester.id);
    const events = await TimetableRepository.listEvents(context, semester.id);
    const entries = await ReminderService.loadEntries(context);
    const valid = await ReminderService.loadValidReminders();
    const targets = ReminderService.buildTargets(
      courses, exceptions, events, semester, entries, valid, Date.now());
    const result = await ReminderService.reconcile(context, targets, entries, valid);
    ReminderService.lastError = result.error;
    hilog.info(0x0000, 'Reminder', 'scheduled %{public}d reminders', result.active);
    return result.active;
  }

  private static buildTargets(
    courses: Course[], exceptions: CourseException[], events: Event[], semester: Semester,
    entries: Map<string, ReminderEntry>, valid: Map<number, reminderAgentManager.ReminderRequest>,
    now: number
  ): Target[] {
    const targets: Target[] = [];
    const seen = new Set<string>();
    const today = new Date();
    const index: AgendaIndex = new AgendaIndex(courses, exceptions, events, semester);
    for (let offset = 0; offset < DAYS_AHEAD && targets.length < MAX_REMINDERS; offset++) {
      const date = new Date(Date.UTC(today.getFullYear(), today.getMonth(), today.getDate() + offset));
      const items: AgendaItem[] = index.forDate(date);
      for (const item of items) {
        if (targets.length >= MAX_REMINDERS) break;
        if (item.allDay) continue;
        const leadMinutes = item.kind === AgendaKind.EXAM ? 30 : 10;
        const remindAt = item.startTime - leadMinutes * 60 * 1000;
        if (remindAt <= now) continue;
        const businessKey = ReminderService.stableKey(item);
        const key = stableHash(businessKey);
        if (seen.has(key)) continue;
        const existing = entries.get(key);
        if (remindAt <= now + NEAR_TRIGGER_MS && (existing === undefined || !valid.has(existing.i))) continue;
        seen.add(key);
        const request = ReminderService.buildRequest(item, remindAt, leadMinutes, businessKey);
        targets.push({ key: key, fingerprint: stableHash(requestSignature(request, true)), remindAt: remindAt, request: request });
      }
    }
    return targets;
  }

  private static async reconcile(
    context: common.Context, targets: Target[], entries: Map<string, ReminderEntry>,
    valid: Map<number, reminderAgentManager.ReminderRequest>
  ): Promise<ReconcileResult> {
    let dirty = false;
    let failure = '';
    const targetByKey = new Map<string, Target>();
    for (const target of targets) targetByKey.set(target.key, target);
    // 系统已移除或已触发的条目直接丢弃，不再取消。
    for (const mapKey of Array.from(entries.keys())) {
      const entry = entries.get(mapKey);
      if (entry !== undefined && !valid.has(entry.i)) { entries.delete(mapKey); dirty = true; }
    }
    // 旧 ID 数组占位项：能按请求匹配目标则原地接管，否则作为待取消项。
    for (const mapKey of Array.from(entries.keys())) {
      const entry = entries.get(mapKey);
      if (entry === undefined || entry.k.length > 0) continue;
      const systemRequest = asCalendar(valid.get(entry.i));
      if (systemRequest === null) continue;
      for (const target of targetByKey.values()) {
        if (entries.has(target.key)) continue;
        if (requestSignature(systemRequest, false) !== requestSignature(target.request, false)) continue;
        entries.delete(mapKey);
        entries.set(target.key, { k: target.key, i: entry.i, f: target.fingerprint, a: target.remindAt });
        dirty = true;
        break;
      }
    }
    const toPublish: Target[] = [];
    for (const target of targetByKey.values()) {
      const existing = entries.get(target.key);
      if (existing !== undefined && valid.has(existing.i)) {
        if (existing.f === target.fingerprint) continue;
        try {
          await reminderAgentManager.updateReminder(existing.i, target.request);
          existing.f = target.fingerprint;
          existing.a = target.remindAt;
          dirty = true;
        } catch (error) {
          if (isMissingReminder(error as Object)) {
            entries.delete(target.key); valid.delete(existing.i); dirty = true; toPublish.push(target);
          } else if (failure.length === 0) failure = `调度提醒失败：${describeError(error as Object)}`;
        }
      } else {
        if (existing !== undefined) { entries.delete(target.key); dirty = true; }
        toPublish.push(target);
      }
    }
    // 先取消不再需要的旧提醒（含未匹配的旧数组占位项），再发布新增项。
    for (const mapKey of Array.from(entries.keys())) {
      const entry = entries.get(mapKey);
      if (entry === undefined) continue;
      if (entry.k.length > 0 && targetByKey.has(entry.k)) continue;
      if (!valid.has(entry.i)) { entries.delete(mapKey); dirty = true; continue; }
      try {
        await reminderAgentManager.cancelReminder(entry.i);
        entries.delete(mapKey); valid.delete(entry.i); dirty = true;
      } catch (error) {
        if (isMissingReminder(error as Object)) {
          entries.delete(mapKey); valid.delete(entry.i); dirty = true;
        } else if (failure.length === 0) {
          failure = `提醒清理失败，待重试：${describeError(error as Object)}`;
        }
      }
    }
    for (const target of toPublish) {
      try {
        const id = await reminderAgentManager.publishReminder(target.request);
        entries.set(target.key, { k: target.key, i: id, f: target.fingerprint, a: target.remindAt });
        valid.set(id, target.request);
        dirty = true;
      } catch (error) {
        if (failure.length === 0) failure = `调度提醒失败：${describeError(error as Object)}`;
      }
    }
    if (dirty) await ReminderService.saveEntries(context, Array.from(entries.values()));
    let active = 0;
    for (const target of targetByKey.values()) {
      const entry = entries.get(target.key);
      if (entry !== undefined && valid.has(entry.i)) active++;
    }
    return { active: active, error: failure };
  }

  private static stableKey(item: AgendaItem): string {
    if (item.course !== null) {
      // 例外记录会重新生成 exceptionId，业务键只保留课程与周次。
      return `course:${item.course.courseId}::${item.course.week}`;
    }
    return item.event !== null ? `event:${item.event.id}` : item.id;
  }

  private static buildRequest(
    item: AgendaItem, remindAt: number, leadMinutes: number, businessKey: string
  ): reminderAgentManager.ReminderRequestCalendar {
    const date = new Date(remindAt);
    return {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: {
        year: date.getFullYear(), month: date.getMonth() + 1, day: date.getDate(),
        hour: date.getHours(), minute: date.getMinutes(), second: 0
      },
      title: item.kind === AgendaKind.EXAM ? `考试提醒：${item.title}` : item.title,
      content: `${leadMinutes} 分钟后${item.kind === AgendaKind.EXAM ? '开考' : '开始'}${item.location.length > 0 ? ' · ' + item.location : ''}`,
      expiredContent: item.title,
      notificationId: ReminderService.notificationId(businessKey),
      slotType: notificationManager.SlotType.SERVICE_INFORMATION,
      wantAgent: { pkgName: 'com.gduthelper.app', abilityName: 'EntryAbility' },
      actionButton: [{ title: '知道了', type: reminderAgentManager.ActionButtonType.ACTION_BUTTON_TYPE_CLOSE }]
    };
  }

  private static async loadValidReminders(): Promise<Map<number, reminderAgentManager.ReminderRequest>> {
    const result = new Map<number, reminderAgentManager.ReminderRequest>();
    const list = await reminderAgentManager.getAllValidReminders();
    if (!Array.isArray(list)) throw new Error('无法读取系统提醒列表');
    for (const info of list) {
      if (info !== null && info !== undefined && typeof info.reminderId === 'number' &&
        info.reminderReq !== undefined && info.reminderReq !== null) {
        result.set(info.reminderId, info.reminderReq);
      }
    }
    return result;
  }

  private static toEntryMap(entries: ReminderEntry[]): Map<string, ReminderEntry> {
    const result = new Map<string, ReminderEntry>();
    for (const entry of entries) {
      result.set(entry.k.length > 0 ? entry.k : `#${entry.i}`, entry);
    }
    return result;
  }

  private static async loadEntries(context: common.Context): Promise<Map<string, ReminderEntry>> {
    const cached = ReminderService.pendingEntries;
    if (cached !== null) {
      await ReminderService.saveEntries(context, cached);
      return ReminderService.toEntryMap(cached);
    }
    const store = await preferences.getPreferences(context, STORE_NAME);
    const raw: Object = await store.get(MAP_KEY, '');
    if (typeof raw === 'string' && raw.length > 0) {
      return ReminderService.toEntryMap(parseEntries(raw));
    }
    if (raw !== '' && raw !== undefined && raw !== null) throw new Error('提醒映射损坏');
    const legacy: ReminderEntry[] = [];
    for (const id of parseLegacyIds(await store.get(LEGACY_IDS_KEY, '') as Object)) {
      legacy.push({ k: '', i: id, f: '', a: 0 });
    }
    return ReminderService.toEntryMap(legacy);
  }

  private static async saveEntries(context: common.Context, entries: ReminderEntry[]): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(MAP_KEY, JSON.stringify({ v: MAP_VERSION, e: entries }));
      await store.flush();
      ReminderService.pendingEntries = null;
    } catch (error) {
      const cached: ReminderEntry[] = [];
      for (const entry of entries) {
        cached.push({ k: entry.k, i: entry.i, f: entry.f, a: entry.a });
      }
      ReminderService.pendingEntries = cached;
      throw error instanceof Error ? error : new Error(describeError(error as Object));
    }
  }

  static async clearScheduled(context: common.Context): Promise<void> {
    const release = await ReminderService.acquire();
    try {
      ReminderService.lastError = '';
      let result: ReconcileResult;
      try { result = await ReminderService.clearAll(context); }
      catch (error) {
        ReminderService.lastError = describeError(error as Object);
        throw error instanceof Error ? error : new Error(ReminderService.lastError);
      }
      if (result.error.length > 0) {
        ReminderService.lastError = result.error;
        throw new Error(result.error);
      }
    } finally { release(); }
  }

  private static notificationId(key: string): number {
    let hash: number = 17;
    for (let i = 0; i < key.length; i++) hash = (hash * 31 + key.charCodeAt(i)) & 0x7fffffff;
    return 10000 + hash % 1000000;
  }
}
