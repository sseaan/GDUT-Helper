import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export const AUTO_SYNC_KEY: string = 'autoSyncEnabled';
const STORE_NAME: string = 'auto_sync';
const WORK_ID: number = 1001;
const BUNDLE_NAME: string = 'com.gduthelper.app';
const ABILITY_NAME: string = 'AutoSyncAbility';
const REPEAT_CYCLE_MS: number = 7 * 24 * 60 * 60 * 1000;

function errorText(error: Object): string {
  if (error instanceof Error && error.message.length > 0) return error.message;
  try {
    const record = error as Record<string, Object>;
    const message: Object = record['message'];
    const code: Object = record['code'];
    if (typeof message === 'string' && message.length > 0) {
      return typeof code === 'number' || typeof code === 'string' ? `${code} ${message}` : message;
    }
    if (typeof code === 'number' || typeof code === 'string') return `${code}`;
  } catch (parseError) { /* fall through */ }
  return `${error}`;
}

export class AutoSyncService {
  static async loadSetting(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const enabled = await store.get(AUTO_SYNC_KEY, false);
      AppStorage.setOrCreate(AUTO_SYNC_KEY, enabled === true);
    } catch (error) {
      AppStorage.setOrCreate(AUTO_SYNC_KEY, false);
    }
  }

  private static workInfo(repeat: boolean): workScheduler.WorkInfo {
    return {
      workId: WORK_ID,
      bundleName: BUNDLE_NAME,
      abilityName: ABILITY_NAME,
      networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
      isRepeat: repeat,
      repeatCycleTime: REPEAT_CYCLE_MS,
      isPersisted: true,
      parameters: { source: 'weekly' }
    };
  }

  private static async applyPlatform(enabled: boolean): Promise<void> {
    if (enabled) {
      await workScheduler.startWork(AutoSyncService.workInfo(true));
    } else {
      await workScheduler.stopWork(AutoSyncService.workInfo(false), true);
    }
  }

  private static async rollbackPlatform(previous: boolean): Promise<void> {
    try {
      if (previous) {
        await workScheduler.startWork(AutoSyncService.workInfo(true));
      } else {
        await workScheduler.stopWork(AutoSyncService.workInfo(false), true);
      }
    } catch (error) {
      hilog.warn(0x0000, 'AutoSync', 'rollback failed: %{public}s', errorText(error as Object));
    }
  }

  private static async restoreSetting(store: preferences.Preferences, previous: boolean): Promise<void> {
    try {
      await store.put(AUTO_SYNC_KEY, previous);
      await store.flush();
    } catch (error) {
      hilog.warn(0x0000, 'AutoSync', 'setting rollback failed: %{public}s', errorText(error as Object));
    }
    let actual: boolean = previous;
    try {
      actual = (await store.get(AUTO_SYNC_KEY, previous)) === true;
    } catch (error) {
      actual = previous;
    }
    AppStorage.setOrCreate(AUTO_SYNC_KEY, actual);
  }

  static async setEnabled(context: common.Context, enabled: boolean): Promise<boolean> {
    let store: preferences.Preferences;
    let previous: boolean = false;
    try {
      store = await preferences.getPreferences(context, STORE_NAME);
      previous = (await store.get(AUTO_SYNC_KEY, false)) === true;
    } catch (error) {
      hilog.warn(0x0000, 'AutoSync', 'read setting failed: %{public}s', errorText(error as Object));
      return false;
    }
    try {
      await AutoSyncService.applyPlatform(enabled);
    } catch (error) {
      hilog.warn(0x0000, 'AutoSync', 'toggle failed: %{public}s', errorText(error as Object));
      AppStorage.setOrCreate(AUTO_SYNC_KEY, previous);
      await AutoSyncService.rollbackPlatform(previous);
      return false;
    }
    try {
      await store.put(AUTO_SYNC_KEY, enabled);
      await store.flush();
      AppStorage.setOrCreate(AUTO_SYNC_KEY, enabled);
    } catch (error) {
      hilog.warn(0x0000, 'AutoSync', 'toggle failed: %{public}s', errorText(error as Object));
      await AutoSyncService.restoreSetting(store, previous);
      await AutoSyncService.rollbackPlatform(previous);
      return false;
    }
    hilog.info(0x0000, 'AutoSync', enabled ? 'started weekly work' : 'stopped weekly work');
    return true;
  }
}
