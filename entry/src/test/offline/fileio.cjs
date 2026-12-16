'use strict';

const assert = require('node:assert/strict');
const {
  createLoader,
  createUtilKit,
  createCryptoKit,
  createPreferences,
  createDatabaseMock
} = require('./harness.cjs');

const MAX_BACKUP_BYTES = 20 * 1024 * 1024;

function createAsyncFs(options = {}) {
  const files = new Map();
  const handles = new Map();
  let nextFd = 1;
  const OpenMode = { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 };
  const stats = { opens: [], reads: 0, writes: 0, closes: [] };
  const state = {
    maxRead: options.maxRead || 0,
    maxWrite: options.maxWrite || 0,
    failReadOnce: false,
    failWriteOnce: false,
    readError: '模拟读取失败',
    writeError: '模拟写入失败'
  };
  const fileIo = {
    OpenMode,
    stats,
    state,
    async open(uri, mode = 0) {
      stats.opens.push({ uri, mode });
      if ((mode & OpenMode.TRUNC) !== 0) {
        files.set(uri, Buffer.alloc(0));
      }
      if (!files.has(uri)) {
        if ((mode & OpenMode.CREATE) !== 0) {
          files.set(uri, Buffer.alloc(0));
        } else if ((mode & OpenMode.READ_ONLY) !== 0) {
          throw new Error(`文件不存在: ${uri}`);
        }
      }
      const fd = nextFd++;
      handles.set(fd, { uri, position: 0 });
      return { fd, path: uri };
    },
    async stat(uri) {
      if (!files.has(uri)) {
        throw new Error(`文件不存在: ${uri}`);
      }
      return { size: files.get(uri).length };
    },
    async read(fd, buffer, readOptions) {
      const handle = handles.get(fd);
      if (!handle) {
        throw new Error('无效文件描述符');
      }
      stats.reads++;
      if (state.failReadOnce) {
        state.failReadOnce = false;
        throw new Error(state.readError);
      }
      const data = files.get(handle.uri) || Buffer.alloc(0);
      const start = readOptions && typeof readOptions.offset === 'number'
        ? readOptions.offset : handle.position;
      let want = readOptions && typeof readOptions.length === 'number'
        ? readOptions.length : buffer.byteLength;
      want = Math.min(want, buffer.byteLength);
      if (state.maxRead > 0) {
        want = Math.min(want, state.maxRead);
      }
      const count = Math.max(0, Math.min(want, data.length - start));
      if (count <= 0) {
        return 0;
      }
      new Uint8Array(buffer, 0, count).set(data.subarray(start, start + count));
      handle.position = start + count;
      return count;
    },
    async write(fd, value, writeOptions) {
      const handle = handles.get(fd);
      if (!handle) {
        throw new Error('无效文件描述符');
      }
      stats.writes++;
      if (state.failWriteOnce) {
        state.failWriteOnce = false;
        throw new Error(state.writeError);
      }
      const bytes = typeof value === 'string'
        ? Buffer.from(value, 'utf8') : Buffer.from(new Uint8Array(value));
      const start = writeOptions && typeof writeOptions.offset === 'number'
        ? writeOptions.offset : handle.position;
      let want = writeOptions && typeof writeOptions.length === 'number'
        ? Math.min(writeOptions.length, bytes.length) : bytes.length;
      if (state.maxWrite > 0) {
        want = Math.min(want, state.maxWrite);
      }
      if (want <= 0) {
        return 0;
      }
      const current = files.get(handle.uri) || Buffer.alloc(0);
      const needed = start + want;
      const next = current.length >= needed
        ? Buffer.from(current)
        : Buffer.concat([current, Buffer.alloc(needed - current.length)]);
      bytes.copy(next, start, 0, want);
      files.set(handle.uri, next);
      handle.position = start + want;
      return want;
    },
    async close(target) {
      const fd = typeof target === 'number' ? target : target.fd;
      stats.closes.push(fd);
      if (!handles.has(fd)) {
        throw new Error('无效文件描述符');
      }
      handles.delete(fd);
    }
  };
  return { fileIo, files, handles, stats, state };
}

function createPicker(initialUri) {
  let saveUri = initialUri;
  let selectUri = initialUri;
  const stats = { saves: 0, selects: 0 };
  class DocumentSaveOptions {}
  class DocumentSelectOptions {}
  class DocumentViewPicker {
    constructor(context) {
      this.context = context;
    }
    async save() {
      stats.saves++;
      return [saveUri];
    }
    async select() {
      stats.selects++;
      return [selectUri];
    }
  }
  return {
    picker: { DocumentViewPicker, DocumentSaveOptions, DocumentSelectOptions },
    stats,
    setSaveUri(value) {
      saveUri = value;
    },
    setSelectUri(value) {
      selectUri = value;
    }
  };
}

function makeBundle(overrides = {}) {
  return {
    format: 'gdut-helper-backup',
    version: 2,
    schemaVersion: 5,
    checksum: '',
    exportedAt: 123456,
    semesters: [],
    periods: [],
    courses: [],
    exceptions: [],
    events: [],
    tombstones: [],
    grades: '',
    tzcs: '',
    settings: {
      themeMode: 'system',
      immersiveEnabled: true,
      handednessEnabled: true,
      showCourseContent: false,
      campusNewsEnabled: true,
      campusDataEnabled: true,
      localNotificationsEnabled: false,
      selectionEnabled: true,
      electricityEnabled: false,
      themeColorId: 'harmony',
      materialLevel: 10
    },
    selectionTask: null,
    selectionQueue: [],
    ...overrides
  };
}

function createFileEnv(options = {}) {
  const loader = createLoader();
  const prefs = createPreferences();
  const asyncFs = createAsyncFs(options.fs);
  const pickerKit = createPicker(options.uri || 'virtual:///backup.json');
  const taskpoolCalls = [];
  const taskpool = {
    async execute(fn, ...args) {
      taskpoolCalls.push({ fn, args });
      return await Promise.resolve().then(() => fn(...args));
    }
  };
  const kit = createUtilKit();
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', { util: kit.util, taskpool });
  loader.provide('@kit.CoreFileKit', { fileIo: asyncFs.fileIo, picker: pickerKit.picker });
  loader.provide('@kit.ArkData', { preferences: prefs.preferences, relationalStore: {} });
  loader.provide('@kit.CryptoArchitectureKit', createCryptoKit());
  loader.mock('data/Database', createDatabaseMock({}));
  const semester = {
    id: 'sem-1', name: '2026秋', startDate: '2026-08-31', totalWeeks: 20,
    termCode: '202601', isCurrent: true, createdAt: 1, updatedAt: 1
  };
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      listSemesters: async () => [],
      listPeriods: async () => [],
      listAllCourses: async () => [],
      listAllExceptions: async () => [],
      listAllEvents: async () => [],
      listTombstones: async () => [],
      getCurrentSemester: async () => semester,
      getSemester: async (context, id) => id === semester.id ? semester : null,
      listEvents: async () => [],
      upsertEvent: async () => {}
    }
  });
  loader.mock('state/AppearanceSettings', {
    AppearanceSettings: { apply() {}, async setThemeColor() {}, async setMaterialLevel() {} },
    IMMERSIVE_KEY: 'immersiveEnabled',
    HANDEDNESS_KEY: 'handednessEnabled',
    MATERIAL_LEVEL_KEY: 'materialLevel',
    ThemeMode: { SYSTEM: 'system', LIGHT: 'light', DARK: 'dark' }
  });
  loader.mock('state/DisplaySettings', {
    DisplaySettings: {},
    SHOW_COURSE_CONTENT_KEY: 'showCourseContent',
    CAMPUS_NEWS_ENABLED_KEY: 'campusNewsEnabled',
    CAMPUS_DATA_ENABLED_KEY: 'campusDataEnabled',
    LOCAL_NOTIFICATIONS_ENABLED_KEY: 'localNotificationsEnabled',
    SELECTION_ENABLED_KEY: 'selectionEnabled',
    ELECTRICITY_ENABLED_KEY: 'electricityEnabled'
  });
  loader.mock('common/ThemeColor', {
    THEME_COLOR_KEY: 'themeColorId',
    ThemeColor: { normalize: (value) => value || 'harmony' }
  });
  loader.mock('services/widget/WidgetSnapshotService', {
    WidgetSnapshotService: { path: (context) => `${context.filesDir}/widget_today.json` }
  });
  loader.mock('services/calendar/SystemCalendarSyncService', {
    SystemCalendarSyncService: { async removeSynced() {}, async refreshIfEnabled() {} }
  });
  loader.mock('services/reminder/ReminderService', {
    ReminderService: { async clearScheduled() {}, async refreshIfEnabled() {} }
  });
  loader.mock('services/selection/SelectionRepository', {
    SelectionRepository: { findTask: async () => null, listQueue: async () => [] }
  });
  const { BackupService } = loader.load('services/backup/BackupService');
  const { IcsImportService } = loader.load('services/importexport/IcsImportService');
  return {
    BackupService,
    IcsImportService,
    context: { filesDir: '/virtual', cacheDir: '/virtual' },
    fs: asyncFs.fileIo,
    files: asyncFs.files,
    handles: asyncFs.handles,
    stats: asyncFs.stats,
    state: asyncFs.state,
    picker: pickerKit.picker,
    pickerStats: pickerKit.stats,
    setSaveUri: pickerKit.setSaveUri,
    setSelectUri: pickerKit.setSelectUri,
    taskpoolCalls
  };
}

function utf8StringOfBytes(bytes) {
  const chinese = Math.floor(bytes / 3);
  const rest = bytes - chinese * 3;
  return '中'.repeat(chinese) + 'a'.repeat(rest);
}

const tests = [
  ['文件IO：JSON 备份导出按最终 UTF-8 字节数限制，超限不截断旧文件', async () => {
    const env = createFileEnv({ uri: 'virtual:///backup.json' });
    env.BackupService.create = async () => makeBundle();
    const baseUri = await env.BackupService.exportToFile(env.context);
    const baseBytes = Buffer.byteLength(env.files.get(baseUri).toString('utf8'), 'utf8');
    const paddingBytes = MAX_BACKUP_BYTES - baseBytes;
    const exactPadding = utf8StringOfBytes(paddingBytes);
    assert.equal(Buffer.byteLength(exactPadding, 'utf8'), paddingBytes);
    assert.ok(exactPadding.length < MAX_BACKUP_BYTES, '中文 UTF-8 字节数应大于字符串长度');

    env.setSaveUri('virtual:///exact.json');
    env.BackupService.create = async () => makeBundle({ grades: exactPadding });
    const exactUri = await env.BackupService.exportToFile(env.context);
    const exactText = env.files.get(exactUri).toString('utf8');
    assert.equal(Buffer.byteLength(exactText, 'utf8'), MAX_BACKUP_BYTES);

    const oldUri = 'virtual:///old.json';
    const oldContent = '旧备份内容';
    env.files.set(oldUri, Buffer.from(oldContent, 'utf8'));
    env.setSaveUri(oldUri);
    const opensBefore = env.stats.opens.length;
    const savesBefore = env.pickerStats.saves;
    env.BackupService.create = async () => makeBundle({ grades: `${exactPadding}b` });
    await assert.rejects(() => env.BackupService.exportToFile(env.context), /20MB/);
    assert.equal(env.files.get(oldUri).toString('utf8'), oldContent);
    assert.equal(env.stats.opens.length, opensBefore);
    assert.equal(env.pickerStats.saves, savesBefore);
  }],

  ['文件IO：JSON 读取统一按 UTF-8 字节数限制，超限不打开文件', async () => {
    const env = createFileEnv({ uri: 'virtual:///read.json' });
    const uri = 'virtual:///read.json';
    const exact = utf8StringOfBytes(MAX_BACKUP_BYTES);
    assert.ok(exact.length < MAX_BACKUP_BYTES);
    env.files.set(uri, Buffer.from(exact, 'utf8'));
    const text = await env.BackupService.readTextUri(uri);
    assert.equal(Buffer.byteLength(text, 'utf8'), MAX_BACKUP_BYTES);

    const tooLarge = `${exact}b`;
    env.files.set(uri, Buffer.from(tooLarge, 'utf8'));
    const opensBefore = env.stats.opens.length;
    await assert.rejects(() => env.BackupService.readTextUri(uri), /20MB/);
    assert.equal(env.stats.opens.length, opensBefore);
    await assert.rejects(() => env.BackupService.parseBundle(tooLarge), /20MB/);
  }],

  ['文件IO：短读写循环完整落盘，读取异常和写入异常都会关闭文件', async () => {
    const env = createFileEnv({ fs: { maxRead: 5, maxWrite: 7 } });
    env.BackupService.create = async () => makeBundle({ grades: '中文成绩测试'.repeat(20) });
    const uri = await env.BackupService.exportToFile(env.context);
    const text = env.files.get(uri).toString('utf8');
    assert.ok(env.stats.writes > 1);
    assert.equal(env.handles.size, 0);

    const readBack = await env.BackupService.readTextUri(uri);
    assert.equal(readBack, text);
    assert.ok(env.stats.reads > 1);
    assert.equal(env.handles.size, 0);

    const parsed = await env.BackupService.parseBundle(text);
    assert.equal(parsed.version, 2);
    assert.equal(parsed.grades, '中文成绩测试'.repeat(20));
    assert.ok(env.taskpoolCalls.length > 0);
    const jsonCall = env.taskpoolCalls[env.taskpoolCalls.length - 1];
    assert.equal(jsonCall.args.length, 1);
    assert.equal(typeof jsonCall.args[0], 'string');

    const errorUri = 'virtual:///read-error.json';
    env.files.set(errorUri, Buffer.from('读取异常', 'utf8'));
    env.state.failReadOnce = true;
    const closesBeforeRead = env.stats.closes.length;
    await assert.rejects(() => env.BackupService.readTextUri(errorUri), /模拟读取失败/);
    assert.ok(env.stats.closes.length > closesBeforeRead);
    assert.equal(env.handles.size, 0);

    env.state.failWriteOnce = true;
    const closesBeforeWrite = env.stats.closes.length;
    await assert.rejects(() => env.BackupService.exportToFile(env.context), /模拟写入失败/);
    assert.ok(env.stats.closes.length > closesBeforeWrite);
    assert.equal(env.handles.size, 0);
  }],

  ['文件IO：ICS 解析任务只传字符串，兼容原导入结果', async () => {
    const env = createFileEnv({ uri: 'virtual:///calendar.ics' });
    const source = [
      'BEGIN:VCALENDAR',
      'BEGIN:VEVENT',
      'UID:one',
      'SUMMARY:模拟考试',
      'DTSTART:20260907T083000',
      'DURATION:PT2H',
      'END:VEVENT',
      'END:VCALENDAR'
    ].join('\r\n');
    const preview = await env.IcsImportService.preview(env.context, source);
    assert.equal(preview.events.length, 1);
    assert.equal(preview.events[0].externalId, 'ics:one');
    assert.ok(env.taskpoolCalls.length > 0);
    const call = env.taskpoolCalls[env.taskpoolCalls.length - 1];
    assert.equal(call.args.length, 1);
    assert.equal(typeof call.args[0], 'string');
  }]
];

module.exports = { tests };
