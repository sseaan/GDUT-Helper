import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { preferences } from '@kit.ArkData';

const STORE_NAME: string = 'calendar_sync';
const LEGACY_IDS_KEY: string = 'calendar_event_ids';
const STATE_FILE: string = 'calendar_sync_state.json';
const LEGACY_KEY_PREFIX: string = 'legacy:';
const STATE_VERSION: number = 1;

/** 一条已写入系统日历的映射：业务键 + 内容指纹 + 系统事件 ID。 */
export interface CalendarSyncEntry {
  key: string;
  fingerprint: string;
  eventId: number;
}

interface CalendarSyncStateFile {
  version: number;
  entries: CalendarSyncEntry[];
}

export interface CalendarSyncLoaded {
  entries: CalendarSyncEntry[];
  /** 旧版 Preferences 单值里仍存在数据，保存新状态后需要顺手清空。 */
  legacyPresent: boolean;
}

interface PendingSave {
  entries: CalendarSyncEntry[];
  clearLegacy: boolean;
}

function cloneEntries(entries: CalendarSyncEntry[]): CalendarSyncEntry[] {
  const result: CalendarSyncEntry[] = [];
  for (const entry of entries) {
    result.push({ key: entry.key, fingerprint: entry.fingerprint, eventId: entry.eventId });
  }
  return result;
}

function validEntry(value: CalendarSyncEntry): boolean {
  return value !== null && value !== undefined &&
    typeof value.key === 'string' && value.key.length > 0 &&
    typeof value.fingerprint === 'string' &&
    typeof value.eventId === 'number' && Number.isFinite(value.eventId) && value.eventId > 0;
}

/**
 * 系统日历增量映射持久化。
 *
 * 映射最多 80 条，但可能超过 Preferences 单值长度限制，因此写入 filesDir 下的小型
 * JSON 文件：先写临时文件再 rename，原子替换旧状态。旧版 Preferences 的纯 ID 数组
 * 合并为 legacy 记录（key 前缀 legacy:），新状态保存成功后清空旧键。
 *
 * 已有状态/旧偏好读取失败或损坏时抛出错误（fail closed），不当作空映射，避免重复
 * 添加或丢失旧事件 ID；外部写入成功但本地保存失败时暂存最终状态，供同进程下次补写。
 */
export class CalendarSyncStore {
  private static pending: PendingSave | null = null;

  static path(context: common.Context): string {
    return `${context.filesDir}/${STATE_FILE}`;
  }

  static async load(context: common.Context): Promise<CalendarSyncLoaded> {
    if (CalendarSyncStore.pending !== null) {
      const pending: PendingSave = CalendarSyncStore.pending;
      await CalendarSyncStore.write(context, pending.entries, pending.clearLegacy);
      CalendarSyncStore.pending = null;
      return { entries: cloneEntries(pending.entries), legacyPresent: false };
    }

    const entries: CalendarSyncEntry[] = [];
    const path: string = CalendarSyncStore.path(context);
    let exists: boolean = false;
    try {
      exists = fs.accessSync(path);
    } catch (error) {
      throw new Error('读取系统日历同步记录失败');
    }
    if (exists) {
      let parsed: CalendarSyncStateFile;
      try {
        parsed = JSON.parse(fs.readTextSync(path)) as CalendarSyncStateFile;
      } catch (error) {
        throw new Error('系统日历同步记录损坏');
      }
      if (parsed === null || parsed === undefined || Array.isArray(parsed) ||
        parsed.version !== STATE_VERSION || !Array.isArray(parsed.entries)) {
        throw new Error('系统日历同步记录版本或格式不受支持');
      }
      const seenIds: Set<number> = new Set<number>();
      const seenKeys: Set<string> = new Set<string>();
      for (const item of parsed.entries) {
        if (!validEntry(item) || seenIds.has(item.eventId) || seenKeys.has(item.key)) {
          throw new Error('系统日历同步记录不完整或存在重复映射');
        }
        seenIds.add(item.eventId);
        seenKeys.add(item.key);
        entries.push({ key: item.key, fingerprint: item.fingerprint, eventId: item.eventId });
      }
    }

    let raw: string = '';
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const value = await store.get(LEGACY_IDS_KEY, '');
      if (value !== null && value !== undefined) {
        if (typeof value !== 'string') {
          throw new Error('legacy type');
        }
        raw = value;
      }
    } catch (error) {
      throw new Error('读取旧版系统日历映射失败');
    }
    let legacyPresent: boolean = false;
    if (raw.length > 0) {
      legacyPresent = true;
      let parsedLegacy: Object;
      try {
        parsedLegacy = JSON.parse(raw) as Object;
      } catch (error) {
        throw new Error('旧版系统日历映射损坏');
      }
      if (!Array.isArray(parsedLegacy)) {
        throw new Error('旧版系统日历映射格式错误');
      }
      const seenIds: Set<number> = new Set<number>();
      for (const entry of entries) {
        seenIds.add(entry.eventId);
      }
      for (const item of parsedLegacy as Object[]) {
        if (typeof item !== 'number' || !Number.isFinite(item) || item <= 0) {
          throw new Error('旧版系统日历映射包含无效 ID');
        }
        const id: number = item as number;
        if (!seenIds.has(id)) {
          seenIds.add(id);
          entries.push({ key: `${LEGACY_KEY_PREFIX}${id}`, fingerprint: '', eventId: id });
        }
      }
    }
    return { entries, legacyPresent };
  }

  static async save(
    context: common.Context,
    entries: CalendarSyncEntry[],
    clearLegacy: boolean
  ): Promise<void> {
    try {
      await CalendarSyncStore.write(context, entries, clearLegacy);
      CalendarSyncStore.pending = null;
    } catch (error) {
      CalendarSyncStore.pending = { entries: cloneEntries(entries), clearLegacy };
      throw error instanceof Error ? error : new Error('保存系统日历同步记录失败');
    }
  }

  private static async write(
    context: common.Context,
    entries: CalendarSyncEntry[],
    clearLegacy: boolean
  ): Promise<void> {
    const path: string = CalendarSyncStore.path(context);
    const temp: string = `${path}.tmp`;
    try {
      if (fs.accessSync(temp)) {
        fs.unlinkSync(temp);
      }
    } catch (error) {
      // 没有遗留临时文件属于正常情况。
    }
    try {
      const state: CalendarSyncStateFile = { version: STATE_VERSION, entries };
      const text: string = JSON.stringify(state);
      const file = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file);
      }
      if (typeof fs.renameSync === 'function') {
        fs.renameSync(temp, path);
      } else {
        const target = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(target.fd, text);
        } finally {
          fs.closeSync(target);
        }
        fs.unlinkSync(temp);
      }
    } catch (error) {
      try {
        if (fs.accessSync(temp)) {
          fs.unlinkSync(temp);
        }
      } catch (cleanupError) {
        // 清理临时文件失败不覆盖原始错误。
      }
      throw error instanceof Error ? error : new Error('保存系统日历同步记录失败');
    }
    if (clearLegacy) {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(LEGACY_IDS_KEY, '');
      await store.flush();
    }
  }
}
