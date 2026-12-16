import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { preferences } from '@kit.ArkData';
import { util, taskpool } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { Database } from '../../data/Database';
import { TimetableRepository } from '../../data/TimetableRepository';
import { Course, CourseException, Event, Period, Semester } from '../../domain/model/TimetableModels';
import {
  AppearanceSettings,
  IMMERSIVE_KEY,
  HANDEDNESS_KEY,
  MATERIAL_LEVEL_KEY,
  ThemeMode
} from '../../state/AppearanceSettings';
import {
  CAMPUS_DATA_ENABLED_KEY,
  CAMPUS_NEWS_ENABLED_KEY,
  ELECTRICITY_ENABLED_KEY,
  LOCAL_NOTIFICATIONS_ENABLED_KEY,
  SELECTION_ENABLED_KEY,
  SHOW_COURSE_CONTENT_KEY
} from '../../state/DisplaySettings';
import { THEME_COLOR_KEY, ThemeColor } from '../../common/ThemeColor';
import { SystemCalendarSyncService } from '../calendar/SystemCalendarSyncService';
import { ReminderService } from '../reminder/ReminderService';
import { WidgetSnapshotService } from '../widget/WidgetSnapshotService';
import { BackupBundle, BackupSettings, BackupTombstone } from './BackupModels';
import { parseBackupJsonTask } from './BackupTasks';
import { SelectionQueueItem, SelectionTask } from '../selection/SelectionModels';
import { SelectionRepository } from '../selection/SelectionRepository';
import { relationalStore } from '@kit.ArkData';

const FORMAT: string = 'gdut-helper-backup';
const VERSION: number = 2;
const SCHEMA_VERSION: number = 5;
const MAX_BACKUP_BYTES: number = 20 * 1024 * 1024;
const IO_CHUNK_BYTES: number = 64 * 1024;
const LIMIT_ERROR: string = '文件超过 20MB 限制';

function utf8WidthAt(value: string, index: number): number {
  const code: number = value.charCodeAt(index);
  if (code <= 0x7f) {
    return 1;
  }
  if (code <= 0x7ff) {
    return 2;
  }
  if (code >= 0xd800 && code <= 0xdbff && index + 1 < value.length) {
    const next: number = value.charCodeAt(index + 1);
    if (next >= 0xdc00 && next <= 0xdfff) {
      return 4;
    }
  }
  return 3;
}

function utf8ByteLength(value: string): number {
  let total: number = 0;
  let index: number = 0;
  while (index < value.length) {
    const width: number = utf8WidthAt(value, index);
    total += width;
    index += width === 4 ? 2 : 1;
  }
  return total;
}

function hasAsyncRead(): boolean {
  return typeof fs.open === 'function' && typeof fs.read === 'function' &&
    typeof fs.close === 'function';
}

function hasAsyncWrite(): boolean {
  return typeof fs.open === 'function' && typeof fs.write === 'function' &&
    typeof fs.close === 'function';
}

function joinChunks(chunks: Uint8Array[], total: number): Uint8Array {
  const bytes: Uint8Array = new Uint8Array(total);
  let position: number = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, position);
    position += chunk.length;
  }
  return bytes;
}

async function statSize(uri: string): Promise<number> {
  if (typeof fs.stat === 'function') {
    const stat = await fs.stat(uri);
    return stat.size;
  }
  return fs.statSync(uri).size;
}

async function readTextAsync(uri: string): Promise<string> {
  const size: number = await statSize(uri);
  if (size > MAX_BACKUP_BYTES) {
    throw new Error(LIMIT_ERROR);
  }
  const file = await fs.open(uri, fs.OpenMode.READ_ONLY);
  let failed: boolean = false;
  try {
    const chunks: Uint8Array[] = [];
    let total: number = 0;
    while (total < size) {
      const want: number = Math.min(IO_CHUNK_BYTES, size - total);
      const buffer: ArrayBuffer = new ArrayBuffer(want);
      const count: number = await fs.read(file.fd, buffer, { offset: total, length: want });
      if (count <= 0) {
        break;
      }
      const take: number = Math.min(count, want);
      chunks.push(new Uint8Array(buffer, 0, take));
      total += take;
    }
    const text: string = new util.TextDecoder('utf-8').decodeToString(joinChunks(chunks, total));
    if (utf8ByteLength(text) > MAX_BACKUP_BYTES) {
      throw new Error(LIMIT_ERROR);
    }
    return text;
  } catch (error) {
    failed = true;
    if (error instanceof Error) {
      throw error;
    }
    throw new Error('读取备份文件失败');
  } finally {
    try {
      await fs.close(file.fd);
    } catch (closeError) {
      if (!failed) {
        throw closeError instanceof Error ? closeError : new Error('关闭文件失败');
      }
    }
  }
}

function readTextSync(uri: string): string {
  const stat = fs.statSync(uri);
  if (stat.size > MAX_BACKUP_BYTES) {
    throw new Error(LIMIT_ERROR);
  }
  const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const chunks: Uint8Array[] = [];
    let total: number = 0;
    while (total < stat.size) {
      const want: number = Math.min(IO_CHUNK_BYTES, stat.size - total);
      const buffer: ArrayBuffer = new ArrayBuffer(want);
      const count: number = fs.readSync(file.fd, buffer, { offset: total, length: want });
      if (count <= 0) {
        break;
      }
      const take: number = Math.min(count, want);
      chunks.push(new Uint8Array(buffer, 0, take));
      total += take;
    }
    const text: string = new util.TextDecoder('utf-8').decodeToString(joinChunks(chunks, total));
    if (utf8ByteLength(text) > MAX_BACKUP_BYTES) {
      throw new Error(LIMIT_ERROR);
    }
    return text;
  } finally {
    fs.closeSync(file.fd);
  }
}

async function readText(uri: string): Promise<string> {
  if (hasAsyncRead()) {
    return readTextAsync(uri);
  }
  return readTextSync(uri);
}

async function writeBytesAsync(uri: string, bytes: Uint8Array): Promise<void> {
  const file = await fs.open(uri, fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  let failed: boolean = false;
  try {
    let written: number = 0;
    while (written < bytes.length) {
      const end: number = Math.min(bytes.length, written + IO_CHUNK_BYTES);
      const chunk: Uint8Array = bytes.slice(written, end);
      const count: number = await fs.write(file.fd, chunk.buffer, {
        offset: written,
        length: chunk.length
      });
      if (count <= 0) {
        throw new Error('写入备份文件失败');
      }
      written += Math.min(count, chunk.length);
    }
  } catch (error) {
    failed = true;
    if (error instanceof Error) {
      throw error;
    }
    throw new Error('写入备份文件失败');
  } finally {
    try {
      await fs.close(file.fd);
    } catch (closeError) {
      if (!failed) {
        throw closeError instanceof Error ? closeError : new Error('关闭文件失败');
      }
    }
  }
}

function writeTextSync(uri: string, text: string): void {
  const file = fs.openSync(uri, fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    let charOffset: number = 0;
    let byteOffset: number = 0;
    while (charOffset < text.length) {
      const rest: string = text.substring(charOffset);
      const restBytes: number = utf8ByteLength(rest);
      const count: number = fs.writeSync(file.fd, rest, { offset: byteOffset, length: restBytes });
      if (count <= 0) {
        throw new Error('写入备份文件失败');
      }
      if (count >= restBytes) {
        byteOffset += restBytes;
        break;
      }
      let consumedChars: number = 0;
      let consumedBytes: number = 0;
      while (consumedChars < rest.length) {
        const width: number = utf8WidthAt(rest, consumedChars);
        if (consumedBytes + width > count) {
          break;
        }
        consumedBytes += width;
        consumedChars += width === 4 ? 2 : 1;
      }
      if (consumedChars === 0) {
        throw new Error('写入备份文件失败');
      }
      charOffset += consumedChars;
      byteOffset += consumedBytes;
    }
  } finally {
    fs.closeSync(file.fd);
  }
}

async function writeText(uri: string, text: string, bytes: Uint8Array): Promise<void> {
  if (bytes.length > MAX_BACKUP_BYTES) {
    throw new Error(LIMIT_ERROR);
  }
  if (hasAsyncWrite()) {
    await writeBytesAsync(uri, bytes);
    return;
  }
  writeTextSync(uri, text);
}

async function parseJsonOffThread(text: string): Promise<BackupBundle> {
  try {
    const result: Object = await taskpool.execute(parseBackupJsonTask, text);
    if (result !== null && result !== undefined) {
      return result as BackupBundle;
    }
  } catch (error) {
    // Taskpool may be unavailable in offline harnesses or rejected input; parse directly.
  }
  try {
    return JSON.parse(text) as BackupBundle;
  } catch (error) {
    throw new Error('备份文件不是有效的 JSON');
  }
}

async function prefString(context: common.Context, storeName: string, key: string): Promise<string> {
  try {
    const store = await preferences.getPreferences(context, storeName);
    const value = await store.get(key, '');
    return typeof value === 'string' ? value : '';
  } catch (error) {
    return '';
  }
}

interface PrefEntry {
  key: string;
  value: string | number | boolean;
}

async function writePrefGroup(context: common.Context, storeName: string,
  entries: PrefEntry[]): Promise<void> {
  const store = await preferences.getPreferences(context, storeName);
  for (const entry of entries) {
    await store.put(entry.key, entry.value);
  }
  await store.flush();
}

function errorMessage(error: Object | null | undefined, fallback: string): string {
  if (error instanceof Error && error.message.length > 0) {
    return error.message;
  }
  return fallback;
}

export interface BackupAncillaryFailure {
  step: string;
  label: string;
  message: string;
}

export interface BackupOperationResult {
  committed: boolean;
  complete: boolean;
  failures: BackupAncillaryFailure[];
}

interface BackupAncillaryStep {
  id: string;
  label: string;
  run: () => Promise<void>;
}

function prefValueStep(context: common.UIAbilityContext, id: string, label: string,
  storeName: string, key: string, value: string): BackupAncillaryStep {
  return {
    id: id,
    label: label,
    run: async (): Promise<void> => {
      await writePrefGroup(context, storeName, [{ key: key, value: value }]);
    }
  };
}

function selectAncillarySteps(steps: BackupAncillaryStep[], requested?: string[]): BackupAncillaryStep[] {
  if (requested === undefined) {
    return steps;
  }
  return steps.filter((step: BackupAncillaryStep) => requested.indexOf(step.id) >= 0);
}

async function runAncillarySteps(steps: BackupAncillaryStep[]): Promise<BackupOperationResult> {
  const failures: BackupAncillaryFailure[] = [];
  for (const step of steps) {
    try {
      await step.run();
    } catch (error) {
      failures.push({
        step: step.id,
        label: step.label,
        message: errorMessage(error, '未知错误')
      });
    }
  }
  return {
    committed: true,
    complete: failures.length === 0,
    failures: failures
  };
}

interface BackupCanonical {
  format: string;
  version: number;
  schemaVersion: number;
  exportedAt: number;
  semesters: Semester[];
  periods: Period[];
  courses: Course[];
  exceptions: CourseException[];
  events: Event[];
  tombstones: BackupTombstone[];
  grades: string;
  tzcs: string;
  settings: BackupSettings;
  selectionTask?: SelectionTask | null;
  selectionQueue?: SelectionQueueItem[];
}

function canonicalJson(bundle: BackupBundle, includeSelection: boolean = true): string {
  const payload: BackupCanonical = {
    format: bundle.format,
    version: bundle.version,
    schemaVersion: bundle.schemaVersion,
    exportedAt: bundle.exportedAt,
    semesters: bundle.semesters,
    periods: bundle.periods,
    courses: bundle.courses,
    exceptions: bundle.exceptions,
    events: bundle.events,
    tombstones: bundle.tombstones,
    grades: bundle.grades,
    tzcs: bundle.tzcs,
    settings: bundle.settings
  };
  if (includeSelection) {
    payload.selectionTask = bundle.selectionTask ?? null;
    payload.selectionQueue = bundle.selectionQueue ?? [];
  }
  return JSON.stringify(payload);
}

async function checksumOf(bundle: BackupBundle, includeSelection: boolean = true): Promise<string> {
  const md = cryptoFramework.createMd('SHA256');
  await md.update({ data: new util.TextEncoder().encodeInto(canonicalJson(bundle, includeSelection)) });
  const digest = await md.digest();
  return new util.Base64Helper().encodeToStringSync(digest.data);
}

function migrateBundle(raw: BackupBundle): BackupBundle {
  const bundle: BackupBundle = raw;
  if (!Array.isArray(bundle.periods)) {
    bundle.periods = [];
  }
  if (!Array.isArray(bundle.tombstones)) {
    bundle.tombstones = [];
  }
  if (typeof bundle.grades !== 'string') {
    bundle.grades = '';
  }
  if (typeof bundle.tzcs !== 'string') {
    bundle.tzcs = '';
  }
  if (bundle.selectionTask === undefined) {
    bundle.selectionTask = null;
  }
  if (!Array.isArray(bundle.selectionQueue)) {
    bundle.selectionQueue = [];
  }
  if (bundle.settings === undefined || bundle.settings === null) {
    bundle.settings = {
      themeMode: 'system',
      immersiveEnabled: true,
      handednessEnabled: true,
      showCourseContent: false,
      localNotificationsEnabled: false,
      themeColorId: 'harmony',
      materialLevel: 10
    };
  }
  if (typeof bundle.settings.themeMode !== 'string') {
    bundle.settings.themeMode = 'system';
  }
  if (typeof bundle.settings.immersiveEnabled !== 'boolean') {
    bundle.settings.immersiveEnabled = true;
  }
  if (typeof bundle.settings.handednessEnabled !== 'boolean') {
    bundle.settings.handednessEnabled = true;
  }
  if (typeof bundle.settings.showCourseContent !== 'boolean') {
    bundle.settings.showCourseContent = false;
  }
  if (bundle.settings.campusNewsEnabled !== undefined &&
    typeof bundle.settings.campusNewsEnabled !== 'boolean') {
    bundle.settings.campusNewsEnabled = false;
  }
  if (bundle.settings.campusDataEnabled !== undefined &&
    typeof bundle.settings.campusDataEnabled !== 'boolean') {
    bundle.settings.campusDataEnabled = false;
  }
  if (bundle.settings.localNotificationsEnabled !== undefined &&
    typeof bundle.settings.localNotificationsEnabled !== 'boolean') {
    bundle.settings.localNotificationsEnabled = false;
  }
  if (bundle.settings.selectionEnabled !== undefined &&
    typeof bundle.settings.selectionEnabled !== 'boolean') {
    bundle.settings.selectionEnabled = true;
  }
  if (bundle.settings.electricityEnabled !== undefined &&
    typeof bundle.settings.electricityEnabled !== 'boolean') {
    bundle.settings.electricityEnabled = false;
  }
  if (typeof bundle.settings.themeColorId !== 'string') {
    bundle.settings.themeColorId = 'harmony';
  }
  if (bundle.settings.materialLevel !== 0 && bundle.settings.materialLevel !== 1 &&
    bundle.settings.materialLevel !== 2) {
    bundle.settings.materialLevel = 10;
  }
  if (typeof bundle.checksum !== 'string') {
    bundle.checksum = '';
  }
  if (bundle.version < VERSION) {
    bundle.version = VERSION;
  }
  if (bundle.schemaVersion === undefined || bundle.schemaVersion < 1) {
    bundle.schemaVersion = SCHEMA_VERSION;
  }
  return bundle;
}

function schemaIncludesSelection(bundle: BackupBundle): boolean {
  if (bundle.version === 1) {
    return false;
  }
  if (bundle.schemaVersion !== 4 && bundle.schemaVersion !== SCHEMA_VERSION) {
    throw new Error(`不支持的备份 schema 版本：${bundle.schemaVersion}`);
  }
  return bundle.schemaVersion === SCHEMA_VERSION;
}

function hasSelectionFields(bundle: BackupBundle): boolean {
  return bundle.selectionTask !== undefined || bundle.selectionQueue !== undefined;
}

export class BackupService {
  static async create(context: common.UIAbilityContext): Promise<BackupBundle> {
    const semesters: Semester[] = await TimetableRepository.listSemesters(context);
    const periods: Period[] = [];
    for (const semester of semesters) {
      const semesterPeriods: Period[] = await TimetableRepository.listPeriods(context, semester.id);
      for (const period of semesterPeriods) {
        periods.push(period);
      }
    }
    const courses: Course[] = await TimetableRepository.listAllCourses(context);
    const exceptions: CourseException[] = await TimetableRepository.listAllExceptions(context);
    const events: Event[] = await TimetableRepository.listAllEvents(context);
    const tombstones: BackupTombstone[] = [];
    for (const semester of semesters) {
      const keys: string[] = await TimetableRepository.listTombstones(context, semester.id);
      for (const key of keys) {
        tombstones.push({ semesterId: semester.id, courseKey: key });
      }
    }
    const settingsStore = await preferences.getPreferences(context, 'appearance_settings');
    const modeValue = await settingsStore.get('themeMode', ThemeMode.SYSTEM);
    const immersive = await settingsStore.get(IMMERSIVE_KEY, true);
    const handedness = await settingsStore.get(HANDEDNESS_KEY, true);
    const themeColorId = await settingsStore.get(THEME_COLOR_KEY, 'harmony');
    const materialLevel = await settingsStore.get(MATERIAL_LEVEL_KEY, 10);
    const displayStore = await preferences.getPreferences(context, 'display_settings');
    const showContent = await displayStore.get(SHOW_COURSE_CONTENT_KEY, false);
    const campusNews = await displayStore.get(CAMPUS_NEWS_ENABLED_KEY, true);
    const campusData = await displayStore.get(CAMPUS_DATA_ENABLED_KEY, true);
    const localNotifications = await displayStore.get(LOCAL_NOTIFICATIONS_ENABLED_KEY, false);
    const selectionEnabled = await displayStore.get(SELECTION_ENABLED_KEY, true);
    const electricityEnabled = await displayStore.get(ELECTRICITY_ENABLED_KEY, false);
    const settings: BackupSettings = {
      themeMode: typeof modeValue === 'string' ? modeValue : ThemeMode.SYSTEM,
      immersiveEnabled: immersive === true,
      handednessEnabled: handedness === true,
      showCourseContent: showContent === true,
      campusNewsEnabled: campusNews !== false,
      campusDataEnabled: campusData !== false,
      localNotificationsEnabled: localNotifications === true,
      selectionEnabled: selectionEnabled !== false,
      electricityEnabled: electricityEnabled === true,
      themeColorId: typeof themeColorId === 'string' ? themeColorId : 'harmony',
      materialLevel: materialLevel === 0 || materialLevel === 1 || materialLevel === 2 ? materialLevel : 10
    };
    return {
      format: FORMAT,
      version: VERSION,
      schemaVersion: SCHEMA_VERSION,
      exportedAt: Date.now(),
      checksum: '',
      semesters: semesters,
      periods: periods,
      courses: courses,
      exceptions: exceptions,
      events: events,
      tombstones: tombstones,
      grades: await prefString(context, 'grade_cache', 'grades'),
      tzcs: await prefString(context, 'tzcs_cache', 'reports'),
      settings: settings,
      selectionTask: await SelectionRepository.findTask(context),
      selectionQueue: await SelectionRepository.listQueue(context)
    };
  }

  static async exportToFile(context: common.UIAbilityContext): Promise<string> {
    const bundle: BackupBundle = await BackupService.create(context);
    bundle.checksum = await checksumOf(bundle);
    const text: string = JSON.stringify(bundle);
    const bytes: Uint8Array = new util.TextEncoder().encodeInto(text);
    if (bytes.length > MAX_BACKUP_BYTES) {
      throw new Error(LIMIT_ERROR);
    }
    const pickerInstance = new picker.DocumentViewPicker(context);
    const options = new picker.DocumentSaveOptions();
    const date: Date = new Date();
    const stamp: string = `${date.getFullYear()}${`${date.getMonth() + 1}`.padStart(2, '0')}${`${date.getDate()}`.padStart(2, '0')}-${`${date.getHours()}`.padStart(2, '0')}${`${date.getMinutes()}`.padStart(2, '0')}${`${date.getSeconds()}`.padStart(2, '0')}`;
    options.newFileNames = [`gdut-helper-backup-${stamp}.json`];
    options.fileSuffixChoices = ['工大助手备份|.json'];
    const uris: string[] = await pickerInstance.save(options);
    if (uris.length === 0) {
      throw new Error('未选择保存位置');
    }
    await writeText(uris[0], text, bytes);
    return uris[0];
  }

  static async pickFile(context: common.UIAbilityContext, kind: string): Promise<string> {
    const pickerInstance = new picker.DocumentViewPicker(context);
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    if (kind === 'json') {
      options.fileSuffixFilters = ['工大助手备份|.json'];
    } else if (kind === 'ics') {
      options.fileSuffixFilters = ['日历文件|.ics'];
    } else {
      options.fileSuffixFilters = ['Excel 表格|.xlsx'];
    }
    const uris: string[] = await pickerInstance.select(options);
    if (uris.length === 0) {
      throw new Error('未选择文件');
    }
    return uris[0];
  }

  static async readTextUri(uri: string): Promise<string> {
    return readText(uri);
  }

  static async parseBundle(text: string): Promise<BackupBundle> {
    if (utf8ByteLength(text) > MAX_BACKUP_BYTES) {
      throw new Error(LIMIT_ERROR);
    }
    let bundle: BackupBundle = await parseJsonOffThread(text);
    if (bundle.format !== FORMAT) {
      throw new Error('不是 工大助手备份文件');
    }
    if (bundle.version !== 1 && bundle.version !== VERSION) {
      throw new Error(`不支持的备份版本：${bundle.version}`);
    }
    if (!Array.isArray(bundle.semesters) || !Array.isArray(bundle.courses) ||
      !Array.isArray(bundle.exceptions) || !Array.isArray(bundle.events)) {
      throw new Error('备份文件缺少必要数据');
    }
    const includeSelection: boolean = schemaIncludesSelection(bundle);
    if (!includeSelection && hasSelectionFields(bundle)) {
      throw new Error('备份文件校验失败，可能已损坏');
    }
    const checksum: string = bundle.checksum;
    if (bundle.version === VERSION && (typeof checksum !== 'string' || checksum.length === 0)) {
      throw new Error('备份文件缺少校验和');
    }
    if (typeof checksum === 'string' && checksum.length > 0) {
      const actual: string = await checksumOf(bundle, includeSelection);
      if (actual !== checksum) {
        throw new Error('备份文件校验失败，可能已损坏');
      }
    }
    bundle = migrateBundle(bundle);
    return bundle;
  }

  static async readBundle(context: common.UIAbilityContext): Promise<BackupBundle> {
    const uri: string = await BackupService.pickFile(context, 'json');
    const text: string = await readText(uri);
    return BackupService.parseBundle(text);
  }

  static async clearLocalData(context: common.UIAbilityContext): Promise<BackupOperationResult> {
    try {
      await Database.transaction(context, async (tx: relationalStore.Transaction): Promise<void> => {
        await TimetableRepository.clearAllData(context, tx);
        await SelectionRepository.clearAll(context, tx);
      });
    } catch (error) {
      const detail: string = errorMessage(error, '数据库事务失败');
      throw new Error(`清空失败，已回滚，本地数据未更改：${detail}`);
    }
    return runAncillarySteps(BackupService.clearAncillarySteps(context, false));
  }

  static async restore(context: common.UIAbilityContext, bundle: BackupBundle): Promise<BackupOperationResult> {
    try {
      await Database.transaction(context, async (tx: relationalStore.Transaction): Promise<void> => {
        await TimetableRepository.clearAllData(context, tx);
        for (const semester of bundle.semesters) {
          await TimetableRepository.saveSemester(context, semester, tx);
        }
        for (const period of bundle.periods) {
          await TimetableRepository.savePeriod(context, period, tx);
        }
        for (const course of bundle.courses) {
          await TimetableRepository.saveCourse(context, course, tx);
        }
        for (const exception of bundle.exceptions) {
          await TimetableRepository.saveException(context, exception, tx);
        }
        for (const event of bundle.events) {
          await TimetableRepository.upsertEvent(context, event, tx);
        }
        for (const tombstone of bundle.tombstones) {
          await TimetableRepository.addTombstone(context, tombstone.semesterId, tombstone.courseKey, tx);
        }
        await SelectionRepository.clearAll(context, tx);
        const selectionTask: SelectionTask | null = bundle.selectionTask ?? null;
        if (selectionTask !== null) {
          await SelectionRepository.saveTask(context, selectionTask, tx);
        }
        for (const item of bundle.selectionQueue ?? []) {
          await SelectionRepository.importQueueItem(context, item, tx);
        }
      });
    } catch (error) {
      const detail: string = errorMessage(error, '数据库事务失败');
      throw new Error(`恢复失败，已回滚，本地数据未更改：${detail}`);
    }
    return runAncillarySteps(BackupService.restoreAncillarySteps(context, bundle, false));
  }

  /** 仅重试已提交恢复中失败或未执行的附属步骤，不触碰 RDB。 */
  static async retryRestoreAncillary(context: common.UIAbilityContext, bundle: BackupBundle,
    steps?: string[]): Promise<BackupOperationResult> {
    const allSteps: BackupAncillaryStep[] = BackupService.restoreAncillarySteps(context, bundle, true);
    return runAncillarySteps(selectAncillarySteps(allSteps, steps));
  }

  /** 仅重试已提交清空中失败或未执行的附属清理，不触碰 RDB。 */
  static async retryClearAncillary(context: common.UIAbilityContext,
    steps?: string[]): Promise<BackupOperationResult> {
    const allSteps: BackupAncillaryStep[] = BackupService.clearAncillarySteps(context, true);
    return runAncillarySteps(selectAncillarySteps(allSteps, steps));
  }

  private static calendarStep(context: common.UIAbilityContext,
    reconcile: boolean): BackupAncillaryStep {
    return {
      id: 'calendar',
      label: '系统日历',
      run: async (): Promise<void> => {
        if (reconcile) {
          await SystemCalendarSyncService.refreshIfEnabled(context);
        } else {
          await SystemCalendarSyncService.removeSynced(context);
        }
      }
    };
  }

  private static reminderStep(context: common.UIAbilityContext,
    reconcile: boolean): BackupAncillaryStep {
    return {
      id: 'reminders',
      label: '本地提醒',
      run: async (): Promise<void> => {
        if (reconcile) {
          await ReminderService.refreshIfEnabled(context);
        } else {
          await ReminderService.clearScheduled(context);
        }
      }
    };
  }

  private static restoreAncillarySteps(context: common.UIAbilityContext, bundle: BackupBundle,
    reconcile: boolean): BackupAncillaryStep[] {
    const grades: string = typeof bundle.grades === 'string' ? bundle.grades : '';
    const tzcs: string = typeof bundle.tzcs === 'string' ? bundle.tzcs : '';
    const rawMode: string = typeof bundle.settings.themeMode === 'string'
      ? bundle.settings.themeMode : ThemeMode.SYSTEM;
    const mode: ThemeMode = rawMode === ThemeMode.LIGHT ? ThemeMode.LIGHT :
      (rawMode === ThemeMode.DARK ? ThemeMode.DARK : ThemeMode.SYSTEM);
    const immersive: boolean = bundle.settings.immersiveEnabled === true;
    const handedness: boolean = bundle.settings.handednessEnabled === true;
    const showContent: boolean = bundle.settings.showCourseContent === true;
    const campusNews: boolean = bundle.settings.campusNewsEnabled !== false;
    const campusData: boolean = bundle.settings.campusDataEnabled !== false;
    const localNotifications: boolean = bundle.settings.localNotificationsEnabled === true;
    const selection: boolean = bundle.settings.selectionEnabled !== false;
    const electricity: boolean = bundle.settings.electricityEnabled === true;
    const themeColor: string = ThemeColor.normalize(bundle.settings.themeColorId ?? 'harmony');
    const rawLevel: number = bundle.settings.materialLevel ?? 10;
    const materialLevel: number = rawLevel === 0 || rawLevel === 1 || rawLevel === 2 ? rawLevel : 10;
    return [
      prefValueStep(context, 'grade_cache', '成绩缓存', 'grade_cache', 'grades', grades),
      prefValueStep(context, 'tzcs_cache', '体测缓存', 'tzcs_cache', 'reports', tzcs),
      {
        id: 'appearance',
        label: '外观偏好',
        run: async (): Promise<void> => {
          await writePrefGroup(context, 'appearance_settings', [
            { key: 'themeMode', value: rawMode },
            { key: IMMERSIVE_KEY, value: immersive },
            { key: HANDEDNESS_KEY, value: handedness },
            { key: THEME_COLOR_KEY, value: themeColor },
            { key: MATERIAL_LEVEL_KEY, value: materialLevel }
          ]);
          AppStorage.setOrCreate(IMMERSIVE_KEY, immersive);
          AppStorage.setOrCreate(HANDEDNESS_KEY, handedness);
          AppStorage.setOrCreate(THEME_COLOR_KEY, themeColor);
          AppStorage.setOrCreate(MATERIAL_LEVEL_KEY, materialLevel);
          AppearanceSettings.apply(context, mode);
        }
      },
      {
        id: 'display_preferences',
        label: '显示偏好',
        run: async (): Promise<void> => {
          await writePrefGroup(context, 'display_settings', [
            { key: SHOW_COURSE_CONTENT_KEY, value: showContent },
            { key: CAMPUS_NEWS_ENABLED_KEY, value: campusNews },
            { key: CAMPUS_DATA_ENABLED_KEY, value: campusData },
            { key: LOCAL_NOTIFICATIONS_ENABLED_KEY, value: localNotifications },
            { key: SELECTION_ENABLED_KEY, value: selection },
            { key: ELECTRICITY_ENABLED_KEY, value: electricity }
          ]);
          AppStorage.setOrCreate(SHOW_COURSE_CONTENT_KEY, showContent);
          AppStorage.setOrCreate(CAMPUS_NEWS_ENABLED_KEY, campusNews);
          AppStorage.setOrCreate(CAMPUS_DATA_ENABLED_KEY, campusData);
          AppStorage.setOrCreate(LOCAL_NOTIFICATIONS_ENABLED_KEY, localNotifications);
          AppStorage.setOrCreate(SELECTION_ENABLED_KEY, selection);
          AppStorage.setOrCreate(ELECTRICITY_ENABLED_KEY, electricity);
        }
      },
      BackupService.calendarStep(context, reconcile),
      BackupService.reminderStep(context, reconcile)
    ];
  }

  private static clearAncillarySteps(context: common.UIAbilityContext,
    reconcile: boolean): BackupAncillaryStep[] {
    return [
      prefValueStep(context, 'grade_cache', '成绩缓存', 'grade_cache', 'grades', ''),
      prefValueStep(context, 'tzcs_cache', '体测缓存', 'tzcs_cache', 'reports', ''),
      {
        id: 'jwcwx_cache',
        label: '空教室缓存',
        run: async (): Promise<void> => {
          await preferences.deletePreferences(context, 'jwcwx_cache');
        }
      },
      {
        id: 'widget_snapshot',
        label: '桌面卡片快照',
        run: async (): Promise<void> => {
          const path: string = WidgetSnapshotService.path(context);
          if (fs.accessSync(path)) {
            fs.unlinkSync(path);
          }
        }
      },
      BackupService.calendarStep(context, reconcile),
      BackupService.reminderStep(context, reconcile)
    ];
  }
}
