import { common } from '@kit.AbilityKit';
import { TimetableRepository } from '../../data/TimetableRepository';
import { Semester } from '../../domain/model/TimetableModels';
import { IcsEventItem, IcsExportService } from '../importexport/IcsExportService';
import { CalDavClient } from './CalDavClient';
import {
  CalDavConfig,
  CalDavError,
  CalDavErrorKind,
  CalDavPushResult,
  CalDavWipeResult
} from './CalDavModels';
import { CalDavIndex, CalDavIndexEntry } from './CalDavIndex';
import { CalDavSettings } from './CalDavSettings';

const CONCURRENCY: number = 3;

export type CalDavProgress = (done: number, total: number) => void;

/**
 * 课表 → CalDAV 单向镜像。
 *
 * 每个事件一个资源（Radicale 不接受多组件文档），本地按目标隔离的索引记录上次推过的
 * UID/内容指纹：只推新增和变化的，删掉已经不存在的事件，没变化的一次网络请求都不发。
 */
export class CalDavSyncService {
  private static queueTail: Promise<void> = Promise.resolve();

  private static async acquire(): Promise<() => void> {
    const previous: Promise<void> = CalDavSyncService.queueTail;
    let release: () => void = () => {};
    CalDavSyncService.queueTail = new Promise<void>((resolve: () => void) => {
      release = resolve;
    });
    await previous;
    return release;
  }

  /** 手动推送：配置类错误会抛给页面。 */
  static async push(context: common.Context, onProgress?: CalDavProgress): Promise<CalDavPushResult> {
    const requested: CalDavConfig = await CalDavSettings.load(context);
    const requestedKey: string = CalDavIndex.targetKey(requested.url, requested.username);
    const release: () => void = await CalDavSyncService.acquire();
    try {
      return await CalDavSyncService.pushLocked(context, onProgress, requestedKey);
    } finally {
      release();
    }
  }

  private static async pushLocked(
    context: common.Context,
    onProgress?: CalDavProgress,
    expectedKey?: string,
    requireEnabled: boolean = false
  ): Promise<CalDavPushResult> {
    const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
    if (semester === null) {
      throw new CalDavError('还没有当前学期，先同步或设置学期', CalDavErrorKind.NOT_CONFIGURED);
    }
    const config: CalDavConfig = await CalDavSettings.load(context);
    const normalizedUrl: string = CalDavClient.normalize(config.url);
    if (normalizedUrl.length === 0) {
      throw new CalDavError('请先填写日历集合地址', CalDavErrorKind.NOT_CONFIGURED);
    }
    if (expectedKey !== undefined && CalDavIndex.targetKey(normalizedUrl, config.username) !== expectedKey) {
      throw new CalDavError('日历设置已变更，已取消本次推送', CalDavErrorKind.NOT_CONFIGURED);
    }
    if (requireEnabled && !config.enabled) {
      throw new CalDavError('自动推送已关闭，已取消本次推送', CalDavErrorKind.NOT_CONFIGURED);
    }
    const password: string = await CalDavSettings.password();
    const events: IcsEventItem[] = await IcsExportService.buildEvents(context);
    const previous: CalDavIndexEntry[] = await CalDavIndex.load(context, normalizedUrl, config.username);

    const working: Map<string, CalDavIndexEntry> = new Map<string, CalDavIndexEntry>();
    for (const entry of previous) {
      working.set(entry.uid, entry);
    }

    const currentUids: Set<string> = new Set<string>();
    const pending: IcsEventItem[] = [];
    let unchanged: number = 0;
    for (const event of events) {
      const name: string = CalDavClient.resourceName(event.uid);
      currentUids.add(event.uid);
      const known: CalDavIndexEntry | undefined = working.get(event.uid);
      if (known !== undefined && known.hash === event.hash && known.name === name) {
        working.set(event.uid, { uid: event.uid, name: name, hash: event.hash });
        unchanged++;
        continue;
      }
      pending.push(event);
    }

    const removals: CalDavIndexEntry[] = [];
    for (const entry of previous) {
      if (!currentUids.has(entry.uid)) {
        removals.push(entry);
      }
    }

    let uploaded: number = 0;
    let failedUploads: number = 0;
    let firstError: CalDavError | null = null;

    const total: number = pending.length;
    let done: number = 0;
    for (let start = 0; start < pending.length; start += CONCURRENCY) {
      const slice: IcsEventItem[] = pending.slice(start, start + CONCURRENCY);
      const tasks: Promise<void>[] = [];
      for (const event of slice) {
        const resourceName: string = CalDavClient.resourceName(event.uid);
        tasks.push(CalDavClient.putResource(config, password, resourceName, event.body)
          .then(() => {
            uploaded++;
            working.set(event.uid, { uid: event.uid, name: resourceName, hash: event.hash });
          })
          .catch((error: Object) => {
            failedUploads++;
            if (firstError === null && error instanceof CalDavError) {
              firstError = error as CalDavError;
            }
            // 失败项保留旧映射（若有），下次推送会因指纹/文件名不同继续重试。
          }));
      }
      await Promise.all(tasks);
      done += slice.length;
      if (onProgress !== undefined && total > 0) {
        onProgress(done, total);
      }
    }

    let deleted: number = 0;
    let failedDeletes: number = 0;
    // 只要有任何待上传项失败，就暂停全部过期删除；索引中的旧映射原样保留。
    if (failedUploads === 0) {
      for (const entry of removals) {
        try {
          await CalDavClient.deleteResource(config, password, entry.name);
          deleted++;
          working.delete(entry.uid);
        } catch (error) {
          failedDeletes++;
          if (firstError === null && error instanceof CalDavError) {
            firstError = error as CalDavError;
          }
          // 删除失败同样保留旧映射，下次推送继续清理。
        }
      }
    }

    const entries: CalDavIndexEntry[] = Array.from(working.values());
    await CalDavIndex.save(context, normalizedUrl, config.username, entries);

    if (failedUploads > 0 && uploaded === 0 && firstError !== null) {
      throw firstError;
    }

    await CalDavSettings.savePushStatus(
      context, normalizedUrl, config.username, Date.now(), events.length);

    return {
      events: events.length,
      uploaded: uploaded,
      deleted: deleted,
      unchanged: unchanged,
      failed: failedUploads + failedDeletes
    };
  }

  /** 自动推送：教务同步后调用，失败只留状态，不打断主流程。 */
  static async pushIfEnabled(context: common.Context): Promise<void> {
    try {
      const requested: CalDavConfig = await CalDavSettings.load(context);
      if (!requested.enabled || CalDavClient.normalize(requested.url).length === 0) {
        return;
      }
      const requestedKey: string = CalDavIndex.targetKey(requested.url, requested.username);
      const release: () => void = await CalDavSyncService.acquire();
      try {
        const current: CalDavConfig = await CalDavSettings.load(context);
        if (!current.enabled || CalDavClient.normalize(current.url).length === 0 ||
          CalDavIndex.targetKey(current.url, current.username) !== requestedKey) {
          return;
        }
        await CalDavSyncService.pushLocked(context, undefined, requestedKey, true);
      } finally {
        release();
      }
    } catch (error) {
      // 日历只是镜像，失败不能影响本地课表与教务同步。
    }
  }

  /**
   * 清空远端：删除索引里记录过的所有资源，用于换服务器或关功能。
   * 传入 expectedUrl/expectedUsername 时会核对当前保存的目标，避免误删刚被切换的旧集合。
   */
  static async wipeRemote(
    context: common.Context,
    expectedUrl?: string,
    expectedUsername?: string
  ): Promise<CalDavWipeResult> {
    const release: () => void = await CalDavSyncService.acquire();
    try {
      const config: CalDavConfig = await CalDavSettings.load(context);
      const normalizedUrl: string = CalDavClient.normalize(config.url);
      if (normalizedUrl.length === 0) {
        throw new CalDavError('请先填写日历集合地址', CalDavErrorKind.NOT_CONFIGURED);
      }
      if (expectedUrl !== undefined) {
        const confirmedUrl: string = CalDavClient.normalize(expectedUrl);
        const confirmedUser: string = expectedUsername === undefined ? '' : expectedUsername.trim();
        if (confirmedUrl !== normalizedUrl || confirmedUser !== config.username.trim()) {
          throw new CalDavError('日历设置已变更，请重新确认清空操作', CalDavErrorKind.NOT_CONFIGURED);
        }
      }
      const password: string = await CalDavSettings.password();
      const entries: CalDavIndexEntry[] = await CalDavIndex.load(context, normalizedUrl, config.username);
      let deleted: number = 0;
      let failed: number = 0;
      const remaining: CalDavIndexEntry[] = [];
      for (const entry of entries) {
        try {
          await CalDavClient.deleteResource(config, password, entry.name);
          deleted++;
        } catch (error) {
          failed++;
          remaining.push(entry);
        }
      }
      if (remaining.length === 0) {
        await CalDavIndex.clear(context, normalizedUrl, config.username);
        await CalDavSettings.savePushStatus(context, normalizedUrl, config.username, 0, 0);
      } else {
        await CalDavIndex.save(context, normalizedUrl, config.username, remaining);
      }
      return { deleted: deleted, failed: failed };
    } finally {
      release();
    }
  }
}
