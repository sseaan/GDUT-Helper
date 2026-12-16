import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { stableHash } from '../../common/StableHash';
import { CalDavClient } from './CalDavClient';

const INDEX_PREFIX: string = 'caldav_index_';
const INDEX_SUFFIX: string = '.json';

/** 已推送到远端的一个资源。 */
export interface CalDavIndexEntry {
  uid: string;
  /** 资源文件名，例如 `gdut-1a2b3c4d5e6f7a8b.ics`。 */
  name: string;
  /** 内容指纹，用于跳过没变化的事件。 */
  hash: string;
}

/**
 * 推送索引。
 *
 * 旧版只有一个未绑定目标的 `caldav_index.json`，换集合或账号时无法判断归属，
 * 因此这里按「规范化集合地址 + 用户名」分文件保存，旧文件保留不动、不自动接管。
 * 写入先落到临时文件再 rename，避免中途失败把原索引截断。
 */
export class CalDavIndex {
  /** 规范化后的目标标识，用于分桶，不直接写入文件名。 */
  static targetKey(url: string, username: string): string {
    return `${CalDavClient.normalize(url)}\n${username.trim()}`;
  }

  /** 目标对应的索引文件名。 */
  static fileName(url: string, username: string): string {
    return `${INDEX_PREFIX}${stableHash(CalDavIndex.targetKey(url, username))}${INDEX_SUFFIX}`;
  }

  static async load(context: common.Context, url: string, username: string): Promise<CalDavIndexEntry[]> {
    const path: string = `${context.filesDir}/${CalDavIndex.fileName(url, username)}`;
    try {
      if (!fs.accessSync(path)) {
        return [];
      }
      const text: string = fs.readTextSync(path);
      const parsed: CalDavIndexEntry[] = JSON.parse(text) as CalDavIndexEntry[];
      if (!Array.isArray(parsed)) {
        return [];
      }
      const entries: CalDavIndexEntry[] = [];
      for (const item of parsed) {
        if (item !== null && item !== undefined &&
          typeof item.uid === 'string' && typeof item.name === 'string' && typeof item.hash === 'string') {
          entries.push({ uid: item.uid, name: item.name, hash: item.hash });
        }
      }
      return entries;
    } catch (error) {
      return [];
    }
  }

  static async save(
    context: common.Context,
    url: string,
    username: string,
    entries: CalDavIndexEntry[]
  ): Promise<void> {
    const path: string = `${context.filesDir}/${CalDavIndex.fileName(url, username)}`;
    const temp: string = `${path}.tmp`;
    try {
      if (fs.accessSync(temp)) {
        fs.unlinkSync(temp);
      }
    } catch (error) {
      // 没有遗留临时文件属于正常情况。
    }
    try {
      const file = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, JSON.stringify(entries));
      } finally {
        fs.closeSync(file);
      }
      fs.renameSync(temp, path);
    } catch (error) {
      try {
        if (fs.accessSync(temp)) {
          fs.unlinkSync(temp);
        }
      } catch (cleanupError) {
        // 清理临时文件失败不覆盖原始错误。
      }
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('保存日历索引失败');
    }
  }

  static async clear(context: common.Context, url: string, username: string): Promise<void> {
    const path: string = `${context.filesDir}/${CalDavIndex.fileName(url, username)}`;
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (error) {
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('删除日历索引失败');
    }
  }
}
