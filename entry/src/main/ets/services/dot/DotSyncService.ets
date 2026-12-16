import { common } from '@kit.AbilityKit';
import { preferences, relationalStore } from '@kit.ArkData';
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { Database } from '../../data/Database';
import { TimetableRepository } from '../../data/TimetableRepository';
import {
  Course,
  CourseException,
  Event,
  Semester
} from '../../domain/model/TimetableModels';
import { stableHash } from '../../common/StableHash';
import { buildDotPayload } from './DotPayload';
import {
  isBlankDotToken,
  isValidDotToken,
  normalizeDotBaseUrl,
  putDotTimetable
} from './DotHttpClient';

export interface DotSyncSettings {
  enabled: boolean;
  baseUrl: string;
  hasToken: boolean;
  lastSuccess: number;
  lastError: string;
}

interface DotStoredConfig {
  enabled: boolean;
  baseUrl: string;
  lastSuccess: number;
  lastError: string;
  lastHash: string;
}

interface DotStoredCredential {
  baseUrl: string;
  token: string;
}

interface AssetFailure {
  code?: number;
  message?: string;
}

interface DotSnapshot {
  semester: Semester | null;
  courses: Course[];
  exceptions: CourseException[];
  events: Event[];
}

const STORE_NAME: string = 'dot_sync_settings';
const ASSET_ALIAS: string = 'gdut_helper_dot_token';
const KEY_ENABLED: string = 'enabled';
const KEY_BASE_URL: string = 'baseUrl';
const KEY_LAST_SUCCESS: string = 'lastSuccess';
const KEY_LAST_ERROR: string = 'lastError';
const KEY_LAST_HASH: string = 'lastHash';

function encode(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

function assetQuery(): asset.AssetMap {
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, encode(ASSET_ALIAS));
  return query;
}

function defaultConfig(): DotStoredConfig {
  return {
    enabled: false,
    baseUrl: '',
    lastSuccess: 0,
    lastError: '',
    lastHash: ''
  };
}

function hasChinese(value: string): boolean {
  return /[\u4e00-\u9fff]/.test(value);
}

function messageOf(error: Object, fallback: string): string {
  if (error instanceof Error && error.message.length > 0) {
    return hasChinese(error.message) ? error.message : `${fallback}：${error.message}`;
  }
  return fallback;
}

function isAssetNotFound(error: Object): boolean {
  const failure: AssetFailure = error as AssetFailure;
  return failure.code === asset.ErrorCode.NOT_FOUND;
}

async function readCredential(): Promise<DotStoredCredential | null> {
  try {
    const query: asset.AssetMap = assetQuery();
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const results = await asset.query(query);
    if (results.length === 0) {
      return null;
    }
    const stored = results[0].get(asset.Tag.SECRET);
    if (!(stored instanceof Uint8Array)) {
      return null;
    }
    const text: string = new util.TextDecoder('utf-8').decodeToString(stored);
    const parsed: DotStoredCredential = JSON.parse(text) as DotStoredCredential;
    if (parsed === null || parsed === undefined ||
      typeof parsed.baseUrl !== 'string' || typeof parsed.token !== 'string') {
      return null;
    }
    const normalized: string = normalizeDotBaseUrl(parsed.baseUrl);
    if (normalized.length === 0 || !isValidDotToken(parsed.token)) {
      return null;
    }
    return { baseUrl: normalized, token: parsed.token };
  } catch (error) {
    return null;
  }
}

async function writeCredential(credential: DotStoredCredential): Promise<void> {
  try {
    const attributes: asset.AssetMap = new Map();
    attributes.set(asset.Tag.ALIAS, encode(ASSET_ALIAS));
    attributes.set(asset.Tag.SECRET,
      encode(JSON.stringify({ baseUrl: credential.baseUrl, token: credential.token })));
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(attributes);
  } catch (error) {
    throw new Error('保存上传令牌失败');
  }
}

async function removeCredential(): Promise<void> {
  try {
    await asset.remove(assetQuery());
  } catch (error) {
    if (isAssetNotFound(error as Object)) {
      return;
    }
    throw new Error(messageOf(error as Object, '清除上传令牌失败'));
  }
}

async function readStoredConfig(context: common.Context): Promise<DotStoredConfig> {
  const config: DotStoredConfig = defaultConfig();
  try {
    const store = await preferences.getPreferences(context, STORE_NAME);
    const enabled = await store.get(KEY_ENABLED, false);
    const baseUrl = await store.get(KEY_BASE_URL, '');
    const lastSuccess = await store.get(KEY_LAST_SUCCESS, 0);
    const lastError = await store.get(KEY_LAST_ERROR, '');
    const lastHash = await store.get(KEY_LAST_HASH, '');
    config.enabled = enabled === true;
    config.baseUrl = typeof baseUrl === 'string' ? baseUrl : '';
    config.lastSuccess = typeof lastSuccess === 'number' && !Number.isNaN(lastSuccess) &&
      lastSuccess > 0 ? lastSuccess : 0;
    config.lastError = typeof lastError === 'string' ? lastError : '';
    config.lastHash = typeof lastHash === 'string' ? lastHash : '';
  } catch (error) {
    return defaultConfig();
  }
  return config;
}

async function boundToken(normalizedUrl: string): Promise<string> {
  if (normalizedUrl.length === 0) {
    return '';
  }
  const credential: DotStoredCredential | null = await readCredential();
  if (credential === null || credential.baseUrl !== normalizedUrl ||
    !isValidDotToken(credential.token)) {
    return '';
  }
  return credential.token;
}

async function writePrefs(
  context: common.Context,
  config: DotStoredConfig
): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_ENABLED, config.enabled);
    await store.put(KEY_BASE_URL, config.baseUrl);
    await store.put(KEY_LAST_SUCCESS, config.lastSuccess);
    await store.put(KEY_LAST_ERROR, config.lastError);
    await store.put(KEY_LAST_HASH, config.lastHash);
    await store.flush();
  } catch (error) {
    throw new Error('保存推送设置失败');
  }
}

async function restorePrefs(
  context: common.Context,
  config: DotStoredConfig
): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_ENABLED, config.enabled);
    await store.put(KEY_BASE_URL, config.baseUrl);
    await store.put(KEY_LAST_SUCCESS, config.lastSuccess);
    await store.put(KEY_LAST_ERROR, config.lastError);
    await store.put(KEY_LAST_HASH, config.lastHash);
    await store.flush();
  } catch (error) {
    // Best effort; the credential remains bound to its own address.
  }
}

async function clearPrefs(context: common.Context): Promise<void> {
  try {
    if (typeof preferences.deletePreferences === 'function') {
      await preferences.deletePreferences(context, STORE_NAME);
      return;
    }
  } catch (error) {
    // Fall back to deleting each key below.
  }
  try {
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.delete(KEY_ENABLED);
    await store.delete(KEY_BASE_URL);
    await store.delete(KEY_LAST_SUCCESS);
    await store.delete(KEY_LAST_ERROR);
    await store.delete(KEY_LAST_HASH);
    await store.flush();
  } catch (error) {
    throw new Error('清除推送设置失败');
  }
}

async function saveSettingsLocked(
  context: common.Context,
  enabled: boolean,
  baseUrl: string,
  token: string
): Promise<void> {
  const rawBase: string = typeof baseUrl === 'string' ? baseUrl.trim() : '';
  const normalized: string = normalizeDotBaseUrl(rawBase);
  const current: DotStoredConfig = await readStoredConfig(context);
  const currentNorm: string = normalizeDotBaseUrl(current.baseUrl);
  const existing: DotStoredCredential | null = await readCredential();
  const sameAddress: boolean = normalized.length > 0 && existing !== null &&
    existing.baseUrl === normalized;

  let nextToken: string = '';
  let replaceCredential: DotStoredCredential | null = null;
  let removeOldCredential: boolean = false;
  let tokenChanged: boolean = false;

  if (!isBlankDotToken(token)) {
    if (isValidDotToken(token)) {
      if (normalized.length > 0) {
        nextToken = token;
        const unchanged: boolean = existing !== null && existing.baseUrl === normalized &&
          existing.token === token;
        tokenChanged = !unchanged;
        if (!unchanged) {
          replaceCredential = { baseUrl: normalized, token: token };
        }
      } else if (enabled) {
        throw new Error('服务地址必须是 HTTPS 地址，或仅限本机/局域网私有地址的 HTTP 地址，且不能包含账号、查询参数或片段');
      } else {
        removeOldCredential = existing !== null;
      }
    } else if (enabled) {
      throw new Error('上传令牌至少需要 16 位可见 ASCII 字符，且不能包含空白');
    } else if (sameAddress && existing !== null) {
      nextToken = existing.token;
    } else {
      removeOldCredential = existing !== null;
    }
  } else if (sameAddress && existing !== null) {
    nextToken = existing.token;
  } else {
    removeOldCredential = existing !== null;
  }

  if (enabled) {
    if (normalized.length === 0) {
      throw new Error('服务地址必须是 HTTPS 地址，或仅限本机/局域网私有地址的 HTTP 地址，且不能包含账号、查询参数或片段');
    }
    if (nextToken.length === 0 && replaceCredential === null) {
      if (existing !== null && existing.baseUrl !== normalized) {
        throw new Error('服务地址已变更，请重新填写上传令牌');
      }
      throw new Error('请填写上传令牌（至少 16 位可见 ASCII，无空白）');
    }
  }

  const addressChanged: boolean = currentNorm.length > 0
    ? normalized !== currentNorm
    : normalized.length > 0;
  const next: DotStoredConfig = {
    enabled: enabled === true,
    baseUrl: normalized.length > 0 ? normalized : rawBase,
    lastSuccess: current.lastSuccess,
    lastError: current.lastError,
    lastHash: current.lastHash
  };
  if (addressChanged) {
    next.lastSuccess = 0;
    next.lastError = '';
    next.lastHash = '';
  } else if (tokenChanged) {
    next.lastError = '';
    next.lastHash = '';
  }

  let wroteCredential: boolean = false;
  let removedCredential: boolean = false;
  try {
    if (replaceCredential !== null) {
      await writeCredential(replaceCredential);
      wroteCredential = true;
    } else if (removeOldCredential) {
      await removeCredential();
      removedCredential = true;
    }
  } catch (error) {
    throw new Error(messageOf(error as Object, '保存上传令牌失败'));
  }

  try {
    await writePrefs(context, next);
  } catch (error) {
    try {
      if (existing !== null) {
        await writeCredential(existing);
      } else if (wroteCredential || removedCredential) {
        await removeCredential();
      }
    } catch (rollbackError) {
      // Best effort rollback; the stored credential is still bound to its address.
    }
    await restorePrefs(context, current);
    throw new Error('保存推送设置失败');
  }
}

async function readSnapshot(context: common.Context): Promise<DotSnapshot> {
  return Database.transaction(context,
    async (tx: relationalStore.Transaction): Promise<DotSnapshot> => {
      const semester: Semester | null =
        await TimetableRepository.getCurrentSemester(context, tx);
      if (semester === null) {
        return { semester: null, courses: [], exceptions: [], events: [] };
      }
      const courses: Course[] = await TimetableRepository.listCourses(context, semester.id, tx);
      const exceptions: CourseException[] =
        await TimetableRepository.listExceptions(context, semester.id, tx);
      const events: Event[] = await TimetableRepository.listEvents(context, semester.id, tx);
      return {
        semester: semester,
        courses: courses,
        exceptions: exceptions,
        events: events
      };
    });
}

async function markSuccess(context: common.Context, hash: string): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_LAST_SUCCESS, Date.now());
    await store.put(KEY_LAST_ERROR, '');
    await store.put(KEY_LAST_HASH, hash);
    await store.flush();
  } catch (error) {
    throw new Error('保存上传状态失败');
  }
}

async function markFailure(context: common.Context, message: string): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_LAST_ERROR, message);
    await store.put(KEY_LAST_HASH, '');
    await store.flush();
  } catch (error) {
    // Status reporting must never mask the upload outcome or break callers.
  }
}

async function uploadWithConfigLocked(
  context: common.Context,
  config: DotStoredConfig,
  force: boolean
): Promise<void> {
  try {
    const normalized: string = normalizeDotBaseUrl(config.baseUrl);
    if (normalized.length === 0) {
      throw new Error('服务地址必须是 HTTPS 地址，或仅限本机/局域网私有地址的 HTTP 地址，且不能包含账号、查询参数或片段');
    }
    const token: string = await boundToken(normalized);
    if (token.length === 0) {
      throw new Error('上传令牌缺失或与服务地址不匹配，请重新填写令牌');
    }
    let snapshot: DotSnapshot;
    try {
      snapshot = await readSnapshot(context);
    } catch (error) {
      throw new Error(messageOf(error as Object, '读取当前学期课表失败'));
    }
    if (snapshot.semester === null) {
      throw new Error('当前没有学期，无法上传课表');
    }
    const body: string = buildDotPayload(
      snapshot.semester, snapshot.courses, snapshot.exceptions, snapshot.events);
    const fingerprint: string = stableHash(`dot\n${normalized}\n${body}`);
    if (!force && config.lastSuccess > 0 && config.lastHash === fingerprint) {
      return;
    }
    try {
      await putDotTimetable(normalized, token, body);
    } catch (error) {
      throw new Error(messageOf(error as Object, '上传课表失败，请稍后重试'));
    }
    try {
      await markSuccess(context, fingerprint);
    } catch (error) {
      throw new Error('上传成功，但保存上传状态失败');
    }
  } catch (error) {
    const message: string = messageOf(error as Object, '上传课表失败，请稍后重试');
    await markFailure(context, message);
    throw new Error(message);
  }
}

/**
 * Uploads the current semester's local timetable and exam events to a
 * user-configured HTTPS endpoint (or local/private HTTP endpoint). The token
 * and its bound base URL live in one Asset Store secret, so changing the
 * address never reuses an old token.
 */
export class DotSyncService {
  private static queueTail: Promise<void> = Promise.resolve();
  private static autoInFlight: Promise<void> | null = null;
  private static autoPending: boolean = false;

  private static async acquire(): Promise<() => void> {
    const previous: Promise<void> = DotSyncService.queueTail;
    let release: () => void = () => {};
    DotSyncService.queueTail = new Promise<void>((resolve: () => void) => {
      release = resolve;
    });
    await previous;
    return release;
  }

  static async load(context: common.Context): Promise<DotSyncSettings> {
    const config: DotStoredConfig = await readStoredConfig(context);
    let hasToken: boolean = false;
    const normalized: string = normalizeDotBaseUrl(config.baseUrl);
    if (normalized.length > 0) {
      const token: string = await boundToken(normalized);
      hasToken = token.length > 0;
    }
    return {
      enabled: config.enabled,
      baseUrl: config.baseUrl,
      hasToken: hasToken,
      lastSuccess: config.lastSuccess,
      lastError: config.lastError
    };
  }

  static async save(
    context: common.Context,
    enabled: boolean,
    baseUrl: string,
    token: string
  ): Promise<void> {
    const release: () => void = await DotSyncService.acquire();
    try {
      await saveSettingsLocked(context, enabled, baseUrl, token);
    } finally {
      release();
    }
  }

  /** Manual upload: always sends when enabled and throws displayable errors. */
  static async push(context: common.Context): Promise<void> {
    const release: () => void = await DotSyncService.acquire();
    try {
      const config: DotStoredConfig = await readStoredConfig(context);
      if (!config.enabled) {
        throw new Error('请先开启外部推送');
      }
      await uploadWithConfigLocked(context, config, true);
    } finally {
      release();
    }
  }

  private static async refreshOnce(context: common.Context): Promise<boolean> {
    const release: () => void = await DotSyncService.acquire();
    try {
      const config: DotStoredConfig = await readStoredConfig(context);
      if (!config.enabled) {
        return true;
      }
      try {
        await uploadWithConfigLocked(context, config, false);
        return true;
      } catch (error) {
        return false;
      }
    } catch (error) {
      return false;
    } finally {
      release();
    }
  }

  private static async runAuto(context: common.Context): Promise<void> {
    try {
      while (true) {
        DotSyncService.autoPending = false;
        let success: boolean = false;
        try {
          success = await DotSyncService.refreshOnce(context);
        } catch (error) {
          success = false;
        }
        if (!success || !DotSyncService.autoPending) {
          break;
        }
      }
    } catch (error) {
      // Automatic uploads never throw into sync or UI flows.
    } finally {
      DotSyncService.autoInFlight = null;
      DotSyncService.autoPending = false;
    }
  }

  /** Automatic upload: coalesces concurrent calls and never throws. */
  static refreshIfEnabled(context: common.Context): Promise<void> {
    if (DotSyncService.autoInFlight !== null) {
      DotSyncService.autoPending = true;
      return DotSyncService.autoInFlight;
    }
    const task: Promise<void> = DotSyncService.runAuto(context);
    DotSyncService.autoInFlight = task;
    return task;
  }

  /** Clears saved settings and the upload token. */
  static async clear(context: common.Context): Promise<void> {
    const release: () => void = await DotSyncService.acquire();
    try {
      await removeCredential();
      await clearPrefs(context);
    } finally {
      release();
    }
  }
}
