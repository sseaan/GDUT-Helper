'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  MAIN_ETS,
  createLoader,
  compileSnippet,
  fixture,
  createUtilKit,
  createCryptoKit,
  createPreferences,
  createVirtualFs
} = require('./harness.cjs');

const WRITE_KINDS = new Set(['insert', 'batchInsert', 'update', 'delete', 'execute', 'executeSql']);

function stubLoader(loader) {
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', createUtilKit());
}

/* ------------------------------------------------------------------ 内存 RDB 替身（node:sqlite） */

const { DatabaseSync } = require('node:sqlite');

class FakePredicates {
  constructor(table) {
    this.table = table;
    this.conditions = [];
    this.orders = [];
  }
  equalTo(field, value) {
    this.conditions.push({ op: '=', field, value });
    return this;
  }
  notIn(field, values) {
    this.conditions.push({ op: 'NOT IN', field, values: values || [] });
    return this;
  }
  beginsWith(field, value) {
    this.conditions.push({ op: 'BEGINS', field, value });
    return this;
  }
  orderByAsc(field) {
    this.orders.push({ field, direction: 'ASC' });
    return this;
  }
  orderByDesc(field) {
    this.orders.push({ field, direction: 'DESC' });
    return this;
  }
}

const ConflictResolution = {
  ON_CONFLICT_NONE: 0,
  ON_CONFLICT_ROLLBACK: 1,
  ON_CONFLICT_ABORT: 2,
  ON_CONFLICT_FAIL: 3,
  ON_CONFLICT_IGNORE: 4,
  ON_CONFLICT_REPLACE: 5
};

function quoteId(name) {
  return `"${String(name).replace(/"/g, '""')}"`;
}

function predicateSql(predicates) {
  const params = [];
  const clauses = [];
  for (const condition of predicates.conditions) {
    const field = quoteId(condition.field);
    if (condition.op === '=') {
      clauses.push(`${field} = ?`);
      params.push(condition.value);
    } else if (condition.op === 'NOT IN') {
      if (condition.values.length === 0) {
        clauses.push('1 = 1');
      } else {
        clauses.push(`${field} NOT IN (${condition.values.map(() => '?').join(', ')})`);
        params.push(...condition.values);
      }
    } else if (condition.op === 'BEGINS') {
      clauses.push(`substr(${field}, 1, ?) = ?`);
      params.push(String(condition.value).length, String(condition.value));
    }
  }
  const where = clauses.length > 0 ? clauses.join(' AND ') : '1 = 1';
  const order = predicates.orders.length > 0
    ? ` ORDER BY ${predicates.orders.map((item) => `${quoteId(item.field)} ${item.direction}`).join(', ')}`
    : '';
  return { where, order, params };
}

function normalizeValues(values) {
  return values.map((value) => value === undefined ? null : value);
}

function createResultSet(rows, explicitColumns) {
  const columns = explicitColumns || (rows.length > 0 ? Object.keys(rows[0]) : []);
  let index = -1;
  return {
    goToFirstRow() {
      index = 0;
      return rows.length > 0;
    },
    goToNextRow() {
      index++;
      return index < rows.length;
    },
    getColumnIndex(name) {
      return columns.indexOf(name);
    },
    getString(column) {
      const value = rows[index] ? rows[index][columns[column]] : '';
      return value === undefined || value === null ? '' : String(value);
    },
    getLong(column) {
      const value = rows[index] ? rows[index][columns[column]] : 0;
      return typeof value === 'number' ? value : (Number(value) || 0);
    },
    close() {}
  };
}

function extractSqlTable(sql, kind) {
  const patterns = {
    delete: /^\s*DELETE\s+FROM\s+("?[\w]+"?)/i,
    update: /^\s*UPDATE\s+("?[\w]+"?)/i,
    insert: /^\s*INSERT(?:\s+OR\s+REPLACE)?\s+INTO\s+("?[\w]+"?)/i,
    alter: /^\s*ALTER\s+TABLE\s+("?[\w]+"?)/i,
    create: /^\s*CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?("?[\w]+"?)/i
  };
  const match = patterns[kind].exec(sql);
  return match ? match[1].replace(/"/g, '') : null;
}

function createMemoryRdb(options = {}) {
  const db = new DatabaseSync(':memory:');
  let version = options.version || 0;
  const log = [];
  const transactions = [];
  const faults = [];
  let nextTxId = 1;

  function maybeFault(kind, table, sql) {
    for (const fault of faults) {
      if (fault.done || fault.op !== kind) continue;
      if (fault.table && fault.table !== table) continue;
      if (fault.pattern && !String(sql || '').includes(fault.pattern)) continue;
      fault.count = (fault.count || 0) + 1;
      if (fault.count === fault.at) {
        fault.done = true;
        return fault.mode;
      }
    }
    return null;
  }

  function record(txId, txMeta, entry) {
    log.push(entry);
    if (txMeta) txMeta.ops.push(entry);
    return entry;
  }

  function createExecutor(txId, txMeta) {
    const executeSql = async (sql, args = []) => {
      const kindMatch = /^\s*(DELETE|UPDATE|INSERT|ALTER|CREATE)/i.exec(String(sql));
      const keyword = kindMatch ? kindMatch[1].toLowerCase() : 'execute';
      const table = extractSqlTable(sql, keyword);
      record(txId, txMeta, { txId, kind: 'execute', table, sql: String(sql).trim() });
      const fault = maybeFault('execute', table, sql);
      if (fault === 'throw') {
        throw new Error(`模拟 SQL 失败: ${table || 'DDL'}`);
      }
      const values = normalizeValues(args || []);
      if (values.length === 0) {
        db.exec(sql);
        return 0;
      }
      const result = db.prepare(sql).run(...values);
      return Number(result.changes || 0);
    };

    return {
      async insert(table, values, conflict) {
        const entry = { txId, kind: 'insert', table };
        const fault = maybeFault('insert', table);
        if (fault === 'minus1' || fault === 'throw') {
          entry.failed = true;
          record(txId, txMeta, entry);
          if (fault === 'minus1') return -1;
          throw new Error(`模拟写入失败: ${table}`);
        }
        const columns = Object.keys(values);
        const placeholders = columns.map(() => '?').join(', ');
        const verb = conflict === ConflictResolution.ON_CONFLICT_REPLACE
          ? 'INSERT OR REPLACE' : 'INSERT';
        const sql = `${verb} INTO ${quoteId(table)} (${columns.map(quoteId).join(', ')}) ` +
          `VALUES (${placeholders})`;
        const result = db.prepare(sql).run(...normalizeValues(columns.map((column) => values[column])));
        record(txId, txMeta, entry);
        return Number(result.lastInsertRowid);
      },
      async batchInsert(table, values) {
        let inserted = 0;
        for (const value of values) {
          const id = await this.insert(table, value);
          if (id < 0) return -1;
          inserted++;
        }
        return inserted;
      },
      async batchInsertWithConflictResolution(table, values, conflict) {
        let inserted = 0;
        for (const value of values) {
          const id = await this.insert(table, value, conflict);
          if (id < 0) return -1;
          inserted++;
        }
        return inserted;
      },
      async update(values, predicates) {
        const table = predicates.table;
        const fault = maybeFault('update', table);
        if (fault === 'minus1') return -1;
        if (fault === 'throw') throw new Error(`模拟更新失败: ${table}`);
        const columns = Object.keys(values);
        const where = predicateSql(predicates);
        const sql = `UPDATE ${quoteId(table)} SET ${columns.map((column) => `${quoteId(column)} = ?`).join(', ')} ` +
          `WHERE ${where.where}`;
        const result = db.prepare(sql).run(
          ...normalizeValues(columns.map((column) => values[column])),
          ...normalizeValues(where.params)
        );
        record(txId, txMeta, { txId, kind: 'update', table });
        return Number(result.changes || 0);
      },
      async delete(predicates) {
        const table = predicates.table;
        const fault = maybeFault('delete', table);
        if (fault === 'minus1') return -1;
        if (fault === 'throw') throw new Error(`模拟删除失败: ${table}`);
        const where = predicateSql(predicates);
        const result = db.prepare(`DELETE FROM ${quoteId(table)} WHERE ${where.where}`)
          .run(...normalizeValues(where.params));
        record(txId, txMeta, { txId, kind: 'delete', table });
        return Number(result.changes || 0);
      },
      async query(predicates, columns) {
        const where = predicateSql(predicates);
        const selected = columns && columns.length > 0
          ? columns.map(quoteId).join(', ') : '*';
        const sql = `SELECT ${selected} FROM ${quoteId(predicates.table)} ` +
          `WHERE ${where.where}${where.order}`;
        const statement = db.prepare(sql);
        const rows = statement.all(...normalizeValues(where.params));
        record(txId, txMeta, { txId, kind: 'query', table: predicates.table });
        return createResultSet(rows);
      },
      async querySql(sql, args) {
        record(txId, txMeta, { txId, kind: 'querySql', sql: String(sql).trim() });
        const statement = db.prepare(sql);
        const values = normalizeValues(args || []);
        const rows = values.length > 0 ? statement.all(...values) : statement.all();
        return createResultSet(rows);
      },
      async execute(sql, args) {
        return executeSql(sql, args);
      },
      async executeSql(sql, args) {
        return executeSql(sql, args);
      }
    };
  }

  const store = createExecutor(null, null);
  Object.defineProperty(store, 'version', {
    get() { return version; },
    set(value) { version = value; }
  });
  store.createTransaction = async () => {
    const id = `tx-${nextTxId++}`;
    const savepoint = `sp_${nextTxId - 1}`;
    const meta = { id, status: 'active', ops: [] };
    transactions.push(meta);
    db.exec(`SAVEPOINT ${savepoint}`);
    const executor = createExecutor(id, meta);
    const tx = {
      ...executor,
      async commit() {
        if (meta.status !== 'active') throw new Error(`事务状态无效：${meta.status}`);
        db.exec(`RELEASE SAVEPOINT ${savepoint}`);
        record(id, meta, { txId: id, kind: 'commit' });
        meta.status = 'committed';
      },
      async rollback() {
        if (meta.status !== 'active') throw new Error(`事务状态无效：${meta.status}`);
        db.exec(`ROLLBACK TO SAVEPOINT ${savepoint}`);
        db.exec(`RELEASE SAVEPOINT ${savepoint}`);
        record(id, meta, { txId: id, kind: 'rollback' });
        meta.status = 'rolled_back';
      }
    };
    meta.tx = tx;
    return tx;
  };

  return {
    store,
    db,
    log,
    transactions,
    rows(table) {
      try {
        return db.prepare(`SELECT * FROM ${quoteId(table)}`).all().map((row) => ({ ...row }));
      } catch (error) {
        return [];
      }
    },
    hasColumn(table, column) {
      return db.prepare(`PRAGMA table_info(${quoteId(table)})`).all()
        .some((row) => row.name === column);
    },
    resetLog() {
      log.length = 0;
      transactions.length = 0;
    },
    baseWrites() {
      return log.filter((entry) => entry.txId === null && WRITE_KINDS.has(entry.kind));
    },
    lastTransaction() {
      return transactions[transactions.length - 1] || null;
    },
    failInsert(options) {
      faults.push({ op: 'insert', table: options.table, at: options.at, mode: options.mode || 'minus1', count: 0, done: false });
    },
    failExecute(options) {
      faults.push({
        op: 'execute',
        table: options.table || null,
        pattern: options.pattern || null,
        at: options.at || 1,
        mode: options.mode || 'throw',
        count: 0,
        done: false
      });
    },
    clearFaults() {
      faults.length = 0;
    }
  };
}

function createDbHarness(options = {}) {
  const rdb = createMemoryRdb(options.store || {});
  const loader = createLoader();
  const prefs = createPreferences();
  const vfs = createVirtualFs();
  stubLoader(loader);
  let openCalls = 0;
  const openFailures = options.openFailures || 0;
  const relationalStore = {
    RdbPredicates: FakePredicates,
    ConflictResolution,
    SecurityLevel: { S1: 1 },
    async getRdbStore() {
      openCalls++;
      if (openCalls <= openFailures) {
        throw new Error('打开数据库失败');
      }
      return rdb.store;
    }
  };
  loader.provide('@kit.ArkData', {
    preferences: prefs.preferences,
    relationalStore
  });
  return {
    loader,
    rdb,
    prefs,
    vfs,
    relationalStore,
    openCalls() {
      return openCalls;
    }
  };
}

function applyDbModule(env) {
  const { Database } = env.loader.load('data/Database');
  env.Database = Database;
  return Database;
}

/* ------------------------------------------------------------------ 服务环境 */

function createServiceEnv() {
  const base = createDbHarness();
  const { loader, rdb } = base;
  const state = {
    lessonHtml: fixture('jxfw-all-kb.sample.html'),
    weekData: null,
    xlsxRows: [],
    xlsxWarnings: []
  };
  const { JxfwParser } = loader.load('services/jxfw/JxfwParser');
  class FakeJxfwClient {
    async fetchAllLessons() {
      return JxfwParser.parseLessons(state.lessonHtml);
    }
    async fetchWeekData() {
      if (state.weekData !== null) {
        return state.weekData;
      }
      return JxfwParser.parseWeek(fixture('jxfw-week.sample.json'));
    }
    async fetchExamList() {
      return JxfwParser.parseExams(fixture('jxfw-exams.sample.json'));
    }
  }
  loader.mock('services/jxfw/JxfwClient', { JxfwClient: FakeJxfwClient });
  loader.mock('services/importexport/XlsxParser', {
    XlsxParser: {
      async parse() {
        return { rows: state.xlsxRows.map((row) => ({ ...row, weeks: row.weeks.slice() })), warnings: state.xlsxWarnings.slice() };
      }
    }
  });

  const { Database } = loader.load('data/Database');
  const { TimetableRepository } = loader.load('data/TimetableRepository');
  const { TimetableSyncService } = loader.load('services/sync/TimetableSyncService');
  const { IcsImportService } = loader.load('services/importexport/IcsImportService');
  const { XlsxImportService } = loader.load('services/importexport/XlsxImportService');
  const jxfwModels = loader.load('services/jxfw/JxfwModels');

  return {
    ...base,
    state,
    Database,
    TimetableRepository,
    TimetableSyncService,
    IcsImportService,
    XlsxImportService,
    jxfwModels
  };
}

function createBackupEnv() {
  const base = createDbHarness();
  const { loader, rdb, prefs, vfs } = base;
  const device = {
    calendarFail: 0,
    reminderFail: 0,
    calendarCalls: 0,
    reminderCalls: 0
  };
  loader.provide('@kit.CoreFileKit', { fileIo: vfs.fs, picker: vfs.picker });
  loader.provide('@kit.CryptoArchitectureKit', createCryptoKit());
  loader.mock('state/AppearanceSettings', {
    AppearanceSettings: {
      apply() {},
      async setThemeColor() {},
      async setMaterialLevel() {}
    },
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
  loader.mock('services/widget/WidgetSnapshotService', {
    WidgetSnapshotService: {
      path(context) {
        return `${context.filesDir}/widget_today.json`;
      }
    }
  });
  loader.mock('common/ThemeColor', {
    THEME_COLOR_KEY: 'themeColorId',
    ThemeColor: { normalize: (value) => value || 'harmony' }
  });
  loader.mock('services/calendar/SystemCalendarSyncService', {
    SystemCalendarSyncService: {
      async removeSynced() {
        device.calendarCalls++;
        if (device.calendarFail > 0) {
          device.calendarFail--;
          throw new Error('系统日历清理失败');
        }
      },
      async refreshIfEnabled() {
        device.calendarCalls++;
      }
    }
  });
  loader.mock('services/reminder/ReminderService', {
    ReminderService: {
      async clearScheduled() {
        device.reminderCalls++;
        if (device.reminderFail > 0) {
          device.reminderFail--;
          throw new Error('本地提醒清理失败');
        }
      },
      async refreshIfEnabled() {
        device.reminderCalls++;
      }
    }
  });
  const appStorage = new Map();
  global.AppStorage = {
    setOrCreate(key, value) {
      appStorage.set(key, value);
    },
    get(key) {
      return appStorage.get(key);
    }
  };
  const { Database } = loader.load('data/Database');
  const { TimetableRepository } = loader.load('data/TimetableRepository');
  const { SelectionRepository } = loader.load('services/selection/SelectionRepository');
  const { BackupService } = loader.load('services/backup/BackupService');
  return {
    ...base,
    device,
    context: { filesDir: '/virtual', cacheDir: '/virtual' },
    Database,
    TimetableRepository,
    SelectionRepository,
    BackupService
  };
}

function semester(id, termCode, isCurrent, startDate = '2026-08-31') {
  return {
    id, name: termCode, startDate, totalWeeks: 20, termCode,
    isCurrent, createdAt: 1, updatedAt: 1
  };
}

function course(overrides) {
  return {
    id: 'course-1', semesterId: 'sem-1', name: '模拟课程', teacher: '测试老师',
    room: '教1-101', weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [1, 2, 3, 4],
    colorKey: 0, content: '', note: '', source: 'MANUAL', createdAt: 1, updatedAt: 1,
    ...overrides
  };
}

function event(overrides) {
  return {
    id: 'event-1', semesterId: 'sem-1', title: '模拟事件', startTime: 1000, endTime: 2000,
    allDay: false, location: '', note: '', category: 'GENERAL', source: 'ICS',
    externalId: 'ics:event-1', createdAt: 1, updatedAt: 1,
    ...overrides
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

function icsCalendar(uids) {
  const lines = ['BEGIN:VCALENDAR'];
  for (const uid of uids) {
    lines.push('BEGIN:VEVENT');
    lines.push(`UID:${uid}`);
    lines.push(`SUMMARY:事件 ${uid}`);
    lines.push('DTSTART:20260907T083000');
    lines.push('DURATION:PT1H');
    lines.push('END:VEVENT');
  }
  lines.push('END:VCALENDAR');
  return lines.join('\r\n');
}

function loadSyncProbe(env) {
  const source = fs.readFileSync(path.join(MAIN_ETS, 'pages/sync/SyncPage.ets'), 'utf8');
  function slice(startMarker, endMarker) {
    const start = source.indexOf(startMarker);
    const end = source.indexOf(endMarker, start);
    assert.ok(start >= 0 && end > start, `未找到 ${startMarker}`);
    return source.slice(start, end);
  }
  const methods = [
    slice('  private refreshSelectedExisting(): void {', '  private selectTerm('),
    slice('  private formatNow(): string {', '  private async restoreDeletedImports()'),
    slice('  private async applyPlan(): Promise<void> {', '  private async runWeekSync()'),
    slice('  private handleError(error: Object): void {', '  private async logout()')
  ].join('\n');
  let bumps = 0;
  let caldavPushes = 0;
  const syncPrefs = {};
  const Probe = compileSnippet(`class Probe {\n${methods}\n}`, {
    Database: env.Database,
    relationalStore: env.relationalStore,
    TimetableRepository: env.TimetableRepository,
    TimetableSyncService: env.TimetableSyncService,
    SyncSettings: {
      async set(context, key, value) {
        syncPrefs[key] = value;
      }
    },
    CalDavSyncService: {
      async pushIfEnabled() {
        caldavPushes++;
      }
    },
    TimetableState: {
      bump() {
        bumps++;
      }
    },
    JxfwError: env.jxfwModels.JxfwError,
    JxfwErrorKind: env.jxfwModels.JxfwErrorKind,
    JxfwSession: { clear() {} },
    todayIso: () => '2026-08-31',
    termLabel: (term) => `学期 ${term}`
  }, 'Probe');
  return {
    async create(plan, target, oldSemester) {
      const probe = new Probe();
      Object.assign(probe, {
        plan,
        previewSemester: target,
        applying: false,
        error: '',
        result: '',
        lastFull: '',
        semester: oldSemester || null,
        semesters: oldSemester ? [oldSemester] : [],
        selectedTerm: target.termCode,
        selectedExisting: null,
        deletedImports: 0,
        showPreview: true,
        context: () => ({}),
        toast() {}
      });
      return probe;
    },
    counts() {
      return { bumps, caldavPushes, syncPrefs: { ...syncPrefs } };
    }
  };
}

/* ------------------------------------------------------------------ 事务：真实 Database */

const databaseTests = [
  ['事务：Database.transaction 使用 createTransaction 提交与回滚', async () => {
    const env = createDbHarness();
    const Database = applyDbModule(env);
    const store = await Database.get({});
    assert.equal(store, env.rdb.store);
    assert.equal(env.rdb.store.version, 5);
    env.rdb.resetLog();

    let seen = null;
    const result = await Database.transaction({}, async (tx) => {
      seen = tx;
      const id = await tx.insert('course_tombstones', { semester_id: 's1', course_key: 'commit', created_at: 1 });
      assert.ok(id > 0);
      return 'ok';
    });
    assert.equal(result, 'ok');
    assert.equal(seen, env.rdb.lastTransaction().tx);
    assert.equal(env.rdb.lastTransaction().status, 'committed');
    assert.deepEqual(env.rdb.rows('course_tombstones').map((row) => row.course_key), ['commit']);
    assert.equal(env.rdb.baseWrites().length, 0);

    env.rdb.resetLog();
    let rollbackSeen = null;
    const failure = new Error('模拟事务失败');
    await assert.rejects(
      () => Database.transaction({}, async (tx) => {
        rollbackSeen = tx;
        await tx.insert('course_tombstones', { semester_id: 's1', course_key: 'rollback', created_at: 1 });
        throw failure;
      }),
      (error) => error === failure
    );
    assert.equal(rollbackSeen, env.rdb.lastTransaction().tx);
    assert.equal(env.rdb.lastTransaction().status, 'rolled_back');
    assert.notEqual(rollbackSeen, seen);
    assert.deepEqual(env.rdb.rows('course_tombstones').map((row) => row.course_key), ['commit']);
    assert.equal(env.rdb.baseWrites().length, 0);
  }],

  ['事务：Database.get 开库失败可重试，迁移中断列已加可重复', async () => {
    const retryEnv = createDbHarness({ openFailures: 1 });
    const RetryDatabase = applyDbModule(retryEnv);
    await assert.rejects(() => RetryDatabase.get({}), /打开数据库失败/);
    const store = await RetryDatabase.get({});
    assert.equal(store, retryEnv.rdb.store);
    assert.equal(retryEnv.openCalls(), 2);
    assert.equal(store.version, 5);

    const migrationEnv = createDbHarness();
    const MigrationDatabase = applyDbModule(migrationEnv);
    migrationEnv.rdb.failExecute({
      pattern: 'CREATE TABLE IF NOT EXISTS events',
      at: 1,
      mode: 'throw'
    });
    await assert.rejects(() => MigrationDatabase.get({}), /模拟 SQL 失败/);
    assert.equal(migrationEnv.rdb.store.version, 1);
    assert.equal(migrationEnv.rdb.hasColumn('semesters', 'term_code'), true);
    assert.equal(
      migrationEnv.rdb.log.filter((entry) => entry.kind === 'execute' && /ALTER TABLE semesters ADD COLUMN term_code/i.test(entry.sql)).length,
      1
    );

    migrationEnv.rdb.clearFaults();
    const reopened = await MigrationDatabase.get({});
    assert.equal(reopened, migrationEnv.rdb.store);
    assert.equal(reopened.version, 5);
    assert.equal(migrationEnv.rdb.hasColumn('semesters', 'term_code'), true);
    assert.equal(migrationEnv.rdb.hasColumn('courses', 'content'), true);
    assert.equal(migrationEnv.rdb.hasColumn('course_exceptions', 'source'), true);
    assert.equal(
      migrationEnv.rdb.log.filter((entry) => entry.kind === 'execute' && /ALTER TABLE semesters ADD COLUMN term_code/i.test(entry.sql)).length,
      1
    );
  }]
];

/* ------------------------------------------------------------------ 事务：同步、导入、备份 */

const workflowTests = [
  ['事务：手动切换学期并全量同步失败保留原数据，重试成功', async () => {
    const env = createServiceEnv();
    const { Database, TimetableRepository, TimetableSyncService, rdb } = env;
    await Database.get({});
    const oldSemester = semester('sem-old', '202502', true, '2025-08-25');
    await TimetableRepository.saveSemester({}, oldSemester);
    await TimetableRepository.saveCourse({}, course({
      id: 'manual-old', semesterId: oldSemester.id, source: 'MANUAL', name: '旧手动课程'
    }));
    await TimetableRepository.saveException({}, {
      id: 'exc-manual', courseId: 'manual-old', week: 2, type: 'CANCEL',
      newWeekday: 0, newStartPeriod: 0, newEndPeriod: 0, newRoom: '',
      note: '手动停课', source: 'MANUAL', createdAt: 1, updatedAt: 1
    });
    const target = semester('jxfw-term-202601', '202601', false, '');
    target.totalWeeks = 0;
    target.createdAt = 0;
    target.updatedAt = 0;
    const plan = await TimetableSyncService.previewFullSync({}, target);
    assert.equal(plan.add.length, 4);
    assert.equal(plan.examsLoaded, true);
    const probeKit = loadSyncProbe(env);
    const probe = await probeKit.create(plan, target, oldSemester);

    rdb.failInsert({ table: 'courses', at: 3, mode: 'minus1' });
    rdb.resetLog();
    await probe.applyPlan();
    assert.ok(probe.error.length > 0);
    assert.equal(probe.applying, false);
    assert.equal((await TimetableRepository.getCurrentSemester({})).id, oldSemester.id);
    assert.equal(await TimetableRepository.getSemester({}, target.id), null);
    assert.equal((await TimetableRepository.listCourses({}, oldSemester.id)).length, 1);
    assert.equal((await TimetableRepository.listExceptions({}, oldSemester.id)).length, 1);
    const failedTx = rdb.lastTransaction();
    assert.equal(failedTx.status, 'rolled_back');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);
    assert.ok(failedTx.ops.some((entry) => entry.kind === 'insert' && entry.table === 'semesters'));
    assert.ok(failedTx.ops.some((entry) => entry.kind === 'insert' && entry.table === 'courses'));

    rdb.clearFaults();
    rdb.resetLog();
    await probe.applyPlan();
    assert.equal(probe.error, '');
    assert.equal(probe.showPreview, false);
    const current = await TimetableRepository.getCurrentSemester({});
    assert.equal(current.id, target.id);
    assert.equal(current.termCode, '202601');
    const semesters = await TimetableRepository.listSemesters({});
    assert.equal(semesters.length, 2);
    assert.equal(semesters.find((item) => item.id === oldSemester.id).isCurrent, false);
    const newCourses = await TimetableRepository.listCourses({}, target.id);
    assert.equal(newCourses.length, 4);
    assert.equal((await TimetableRepository.listEvents({}, target.id)).length, 2);
    assert.equal((await TimetableRepository.listCourses({}, oldSemester.id)).length, 1);
    assert.equal((await TimetableRepository.listExceptions({}, oldSemester.id)).length, 1);
    const committedTx = rdb.lastTransaction();
    assert.equal(committedTx.status, 'committed');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);
    for (const table of ['semesters', 'periods', 'courses', 'events']) {
      assert.ok(committedTx.ops.some((entry) => entry.txId === committedTx.id && entry.kind === 'insert' && entry.table === table), table);
    }
  }],

  ['事务：按周重建失败保留手动与旧调整，重试成功', async () => {
    const env = createServiceEnv();
    const { Database, TimetableRepository, TimetableSyncService, rdb, state } = env;
    await Database.get({});
    const current = semester('sem-1', '202601', true);
    await TimetableRepository.saveSemester({}, current);
    await TimetableRepository.saveCourse({}, course({ id: 'imp-a', semesterId: 'sem-1', name: '高等数学A', weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [1, 2, 3, 4, 5, 6, 7, 8], source: 'IMPORT' }));
    await TimetableRepository.saveCourse({}, course({ id: 'imp-b', semesterId: 'sem-1', name: '大学英语', weekday: 3, startPeriod: 3, endPeriod: 4, weeks: [1, 2, 3, 4, 5, 6, 7, 8], source: 'IMPORT' }));
    await TimetableRepository.saveCourse({}, course({ id: 'imp-c', semesterId: 'sem-1', name: '数据结构', weekday: 2, startPeriod: 5, endPeriod: 6, weeks: [1, 2, 3, 4, 5, 6, 7, 8], source: 'IMPORT' }));
    await TimetableRepository.saveException({}, {
      id: 'exc-manual', courseId: 'imp-a', week: 8, type: 'CANCEL',
      newWeekday: 0, newStartPeriod: 0, newEndPeriod: 0, newRoom: '',
      note: '手动停课', source: 'MANUAL', createdAt: 1, updatedAt: 1
    });
    await TimetableRepository.saveException({}, {
      id: 'exc-old-sync', courseId: 'imp-b', week: 8, type: 'RESCHEDULE',
      newWeekday: 5, newStartPeriod: 1, newEndPeriod: 2, newRoom: '旧教室',
      note: '旧教务调整', source: 'SYNC', createdAt: 1, updatedAt: 1
    });
    state.weekData = {
      lessons: [{
        kcmc: '未匹配课程', kcbh: '', jxbmc: '', jcdm2: '01,02', xq: '1',
        jxcdmc: '', teaxms: '', zc: '8', sknrjj: ''
      }],
      days: []
    };

    rdb.failInsert({ table: 'course_exceptions', at: 2, mode: 'minus1' });
    rdb.resetLog();
    await assert.rejects(() => TimetableSyncService.syncWeek({}, current, 8), /写入失败: course_exceptions/);
    const exceptions = await TimetableRepository.listExceptions({}, 'sem-1');
    assert.equal(exceptions.length, 2);
    assert.equal(exceptions.find((item) => item.courseId === 'imp-a').source, 'MANUAL');
    const oldSync = exceptions.find((item) => item.courseId === 'imp-b');
    assert.equal(oldSync.note, '旧教务调整');
    assert.equal(exceptions.some((item) => item.courseId === 'imp-c'), false);
    const failedTx = rdb.lastTransaction();
    assert.equal(failedTx.status, 'rolled_back');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);

    rdb.clearFaults();
    rdb.resetLog();
    const summary = await TimetableSyncService.syncWeek({}, current, 8);
    assert.equal(summary.added, 2);
    const rebuilt = await TimetableRepository.listExceptions({}, 'sem-1');
    assert.equal(rebuilt.length, 3);
    assert.ok(rebuilt.some((item) => item.courseId === 'imp-a' && item.source === 'MANUAL'));
    assert.ok(rebuilt.some((item) => item.courseId === 'imp-b' && item.source === 'SYNC' && item.note === '教务按周同步'));
    assert.ok(rebuilt.some((item) => item.courseId === 'imp-c' && item.source === 'SYNC'));
    assert.equal(rebuilt.some((item) => item.note === '旧教务调整'), false);
    const committedTx = rdb.lastTransaction();
    assert.equal(committedTx.status, 'committed');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);
    assert.ok(committedTx.ops.some((entry) => entry.kind === 'execute' && /DELETE FROM course_exceptions/i.test(entry.sql || '')));
    assert.ok(committedTx.ops.some((entry) => entry.kind === 'insert' && entry.table === 'course_exceptions'));
  }],

  ['事务：按周同步只更新目标周内容，保留其它周且 zc 不一致不串用', async () => {
    const env = createServiceEnv();
    const { Database, TimetableRepository, TimetableSyncService, rdb, state, loader } = env;
    const content = loader.load('domain/timetable/CourseContent');
    await Database.get({});
    const current = semester('sem-1', '202601', true);
    await TimetableRepository.saveSemester({}, current);
    await TimetableRepository.saveCourse({}, course({
      id: 'imp-a', semesterId: 'sem-1', name: '高等数学A', weekday: 1,
      startPeriod: 1, endPeriod: 2, weeks: [16, 17, 18], source: 'IMPORT',
      content: ''
    }));

    state.weekData = {
      lessons: [{
        kcmc: '高等数学A', kcbh: '', jxbmc: '', jcdm2: '01,02', xq: '1',
        jxcdmc: '教1-101', teaxms: '张老师', zc: 16, sknrjj: '第16周内容'
      }],
      days: []
    };
    await TimetableSyncService.syncWeek({}, current, 16);
    let saved = await TimetableRepository.getCourse({}, 'imp-a');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 16), '第16周内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 17), '');

    state.weekData = {
      lessons: [{
        kcmc: '高等数学A', kcbh: '', jxbmc: '', jcdm2: '01,02', xq: '1',
        jxcdmc: '教1-101', teaxms: '张老师', zc: 17, sknrjj: '第17周内容'
      }],
      days: []
    };
    await TimetableSyncService.syncWeek({}, current, 17);
    saved = await TimetableRepository.getCourse({}, 'imp-a');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 16), '第16周内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 17), '第17周内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 18), '');

    state.weekData = {
      lessons: [{
        kcmc: '高等数学A', kcbh: '', jxbmc: '', jcdm2: '01,02', xq: '1',
        jxcdmc: '教1-101', teaxms: '张老师', zc: 18, sknrjj: ''
      }],
      days: []
    };
    await TimetableSyncService.syncWeek({}, current, 18);
    saved = await TimetableRepository.getCourse({}, 'imp-a');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 16), '第16周内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 17), '第17周内容');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 18), '');

    state.weekData = {
      lessons: [{
        kcmc: '高等数学A', kcbh: '', jxbmc: '', jcdm2: '01,02', xq: '1',
        jxcdmc: '教1-101', teaxms: '张老师', zc: 17, sknrjj: '不应写入第18周'
      }],
      days: []
    };
    await assert.rejects(() => TimetableSyncService.syncWeek({}, current, 18), /周次与请求不一致/);
    saved = await TimetableRepository.getCourse({}, 'imp-a');
    assert.equal(content.resolveCourseContent(saved.content, 'IMPORT', 18), '');
    assert.equal(saved.content.includes('不应写入第18周'), false);
    assert.equal((await TimetableRepository.listExceptions({}, 'sem-1')).length, 0);
    assert.equal(rdb.lastTransaction().status, 'committed');
  }],

  ['事务：ICS 批内/库内去重，第 50 条 insert 返回 -1 整批回滚', async () => {
    const env = createServiceEnv();
    const { Database, TimetableRepository, IcsImportService, rdb } = env;
    await Database.get({});
    await TimetableRepository.saveSemester({}, semester('sem-1', '202601', true));
    await TimetableRepository.upsertEvent({}, event({
      id: 'existing', semesterId: 'sem-1', externalId: 'ics:existing', title: '已有事件'
    }));

    const text = icsCalendar(['existing', 'dup', 'dup', 'new']);
    const preview = await IcsImportService.preview({}, text);
    assert.equal(preview.duplicates, 2);
    assert.deepEqual(preview.events.map((item) => item.externalId), ['ics:dup', 'ics:new']);

    rdb.resetLog();
    const added = await IcsImportService.apply({}, preview);
    assert.equal(added, 2);
    assert.deepEqual(
      (await TimetableRepository.listEvents({}, 'sem-1')).map((item) => item.externalId).sort(),
      ['ics:dup', 'ics:existing', 'ics:new']
    );
    assert.equal(rdb.lastTransaction().status, 'committed');
    assert.equal(rdb.baseWrites().length, 0);

    const repeat = await IcsImportService.preview({}, text);
    assert.equal(repeat.events.length, 0);
    assert.equal(repeat.duplicates, 4);
    assert.equal(await IcsImportService.apply({}, repeat), 0);
    assert.equal((await TimetableRepository.listEvents({}, 'sem-1')).length, 3);

    const generated = [];
    for (let i = 0; i < 60; i++) {
      generated.push(`gen-${i}`);
    }
    const bulkPreview = await IcsImportService.preview({}, icsCalendar(generated));
    assert.equal(bulkPreview.events.length, 60);
    assert.equal(bulkPreview.duplicates, 0);
    rdb.resetLog();
    rdb.failInsert({ table: 'events', at: 50, mode: 'minus1' });
    await assert.rejects(() => IcsImportService.apply({}, bulkPreview), /写入失败: events/);
    assert.deepEqual(
      (await TimetableRepository.listEvents({}, 'sem-1')).map((item) => item.externalId).sort(),
      ['ics:dup', 'ics:existing', 'ics:new']
    );
    const failedTx = rdb.lastTransaction();
    assert.equal(failedTx.status, 'rolled_back');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);
    assert.equal(failedTx.ops.filter((entry) => entry.kind === 'insert' && entry.table === 'events' && !entry.failed).length, 49);

    rdb.clearFaults();
    rdb.resetLog();
    assert.equal(await IcsImportService.apply({}, bulkPreview), 60);
    assert.equal((await TimetableRepository.listEvents({}, 'sem-1')).length, 63);
    assert.equal(rdb.lastTransaction().status, 'committed');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);
  }],

  ['事务：XLSX 批内/库内去重，中途失败整批回滚', async () => {
    const env = createServiceEnv();
    const { Database, TimetableRepository, XlsxImportService, rdb, state } = env;
    await Database.get({});
    await TimetableRepository.saveSemester({}, semester('sem-1', '202601', true));
    await TimetableRepository.saveCourse({}, course({
      id: 'xlsx-existing', semesterId: 'sem-1', name: '已有课程', room: 'A1', weekday: 1,
      startPeriod: 1, endPeriod: 2, weeks: [1, 2, 3], source: 'XLSX'
    }));
    const rows = [
      { name: '已有课程', teacher: '', room: 'A1', weekday: 1, startPeriod: 1, endPeriod: 2, weeks: [1, 2, 3] },
      { name: '批内重复', teacher: '老师', room: 'B2', weekday: 2, startPeriod: 3, endPeriod: 4, weeks: [1, 2, 3] },
      { name: '批内重复', teacher: '老师', room: 'B2', weekday: 2, startPeriod: 3, endPeriod: 4, weeks: [1, 2, 3] }
    ];
    for (let i = 0; i < 60; i++) {
      rows.push({
        name: `生成课程${i}`, teacher: '老师', room: `R${i}`, weekday: 3,
        startPeriod: 5, endPeriod: 6, weeks: [1, 2, 3]
      });
    }
    state.xlsxRows = rows;
    const preview = await XlsxImportService.preview({}, 'virtual:///courses.xlsx');
    assert.equal(preview.duplicates, 2);
    assert.equal(preview.courses.length, 61);

    rdb.resetLog();
    rdb.failInsert({ table: 'courses', at: 50, mode: 'throw' });
    await assert.rejects(() => XlsxImportService.apply({}, preview), /模拟写入失败: courses/);
    assert.equal((await TimetableRepository.listCourses({}, 'sem-1')).length, 1);
    const failedTx = rdb.lastTransaction();
    assert.equal(failedTx.status, 'rolled_back');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);

    rdb.clearFaults();
    rdb.resetLog();
    assert.equal(await XlsxImportService.apply({}, preview), 61);
    assert.equal((await TimetableRepository.listCourses({}, 'sem-1')).length, 62);
    assert.equal(rdb.lastTransaction().status, 'committed');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);

    const repeat = await XlsxImportService.preview({}, 'virtual:///courses.xlsx');
    assert.equal(repeat.courses.length, 0);
    assert.equal(repeat.duplicates, 63);
    assert.equal(await XlsxImportService.apply({}, repeat), 0);
    assert.equal((await TimetableRepository.listCourses({}, 'sem-1')).length, 62);
  }]
];

/* ------------------------------------------------------------------ 事务：备份恢复与清空 */

async function seedExistingData(env) {
  const { Database, TimetableRepository, SelectionRepository } = env;
  await Database.get({});
  const oldSemester = semester('sem-old', '202502', true, '2025-08-25');
  await TimetableRepository.saveSemester({}, oldSemester);
  await TimetableRepository.saveCourse({}, course({
    id: 'old-course', semesterId: oldSemester.id, source: 'MANUAL', name: '旧课程'
  }));
  await TimetableRepository.saveException({}, {
    id: 'old-exc', courseId: 'old-course', week: 2, type: 'CANCEL',
    newWeekday: 0, newStartPeriod: 0, newEndPeriod: 0, newRoom: '',
    note: '旧调整', source: 'MANUAL', createdAt: 1, updatedAt: 1
  });
  await TimetableRepository.upsertEvent({}, event({
    id: 'old-event', semesterId: oldSemester.id, externalId: 'ics:old', title: '旧事件'
  }));
  await TimetableRepository.addTombstone({}, oldSemester.id, 'old-tombstone');
  await SelectionRepository.saveTask({}, {
    id: 1, termCode: '202502', startAt: 100, intervalMs: 500, priorityMode: true,
    autoRetry: true, syncAfter: true, status: 'IDLE', createdAt: 1, updatedAt: 1
  });
  await SelectionRepository.importQueueItem({}, {
    id: 1, taskId: 1, kcrwdm: 'old-course-code', name: '旧选课', teacher: '老师',
    category: '', capacity: 10, chosen: 1, position: 1, state: 'PENDING',
    lastMessage: '', attempts: 0, updatedAt: 1
  });
  const gradeStore = await env.prefs.preferences.getPreferences({}, 'grade_cache');
  await gradeStore.put('grades', '旧成绩');
  const tzcsStore = await env.prefs.preferences.getPreferences({}, 'tzcs_cache');
  await tzcsStore.put('reports', '旧体测');
  return oldSemester;
}

function restoredBundle() {
  return makeBundle({
    semesters: [semester('sem-new', '202601', true)],
    courses: [
      course({ id: 'new-c1', semesterId: 'sem-new', name: '新课程一', source: 'MANUAL' }),
      course({ id: 'new-c2', semesterId: 'sem-new', name: '新课程二', source: 'XLSX' })
    ],
    exceptions: [{
      id: 'new-exc', courseId: 'new-c1', week: 3, type: 'RESCHEDULE',
      newWeekday: 2, newStartPeriod: 3, newEndPeriod: 4, newRoom: '新教室',
      note: '新调整', source: 'MANUAL', createdAt: 1, updatedAt: 1
    }],
    events: [event({
      id: 'new-event', semesterId: 'sem-new', externalId: 'ics:new', title: '新事件'
    })],
    tombstones: [{ semesterId: 'sem-new', courseKey: 'new-tombstone' }],
    grades: '',
    tzcs: '',
    selectionTask: {
      id: 1, termCode: '202601', startAt: 200, intervalMs: 500, priorityMode: true,
      autoRetry: true, syncAfter: true, status: 'IDLE', createdAt: 1, updatedAt: 1
    },
    selectionQueue: [{
      id: 2, taskId: 1, kcrwdm: 'new-course-code', name: '新选课', teacher: '老师',
      category: '', capacity: 10, chosen: 1, position: 1, state: 'PENDING',
      lastMessage: '', attempts: 0, updatedAt: 1
    }]
  });
}

async function preferenceValue(env, storeName, key) {
  const store = await env.prefs.preferences.getPreferences({}, storeName);
  return store.get(key, 'MISSING');
}

const backupTests = [
  ['事务：恢复在事务内替换数据并覆盖空缓存', async () => {
    const env = createBackupEnv();
    const oldSemester = await seedExistingData(env);
    const bundle = restoredBundle();
    env.rdb.resetLog();
    const result = await env.BackupService.restore(env.context, bundle);
    assert.equal(result.committed, true);
    assert.equal(result.complete, true);
    assert.deepEqual(result.failures, []);
    const { TimetableRepository, SelectionRepository, rdb } = env;
    assert.equal(await TimetableRepository.getSemester({}, oldSemester.id), null);
    const current = await TimetableRepository.getCurrentSemester({});
    assert.equal(current.id, 'sem-new');
    assert.equal((await TimetableRepository.listCourses({}, 'sem-new')).length, 2);
    assert.equal((await TimetableRepository.listExceptions({}, 'sem-new')).length, 1);
    assert.equal((await TimetableRepository.listEvents({}, 'sem-new')).length, 1);
    assert.deepEqual(await TimetableRepository.listTombstones({}, 'sem-new'), ['new-tombstone']);
    assert.equal((await SelectionRepository.findTask({})).termCode, '202601');
    assert.deepEqual((await SelectionRepository.listQueue({})).map((item) => item.kcrwdm), ['new-course-code']);
    assert.equal(await preferenceValue(env, 'grade_cache', 'grades'), '');
    assert.equal(await preferenceValue(env, 'tzcs_cache', 'reports'), '');
    const tx = rdb.lastTransaction();
    assert.equal(tx.status, 'committed');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);
    for (const table of ['semesters', 'courses', 'events', 'selection_task', 'selection_queue']) {
      assert.ok(tx.ops.some((entry) => entry.txId === tx.id && entry.kind === 'insert' && entry.table === table), table);
    }
    assert.ok(tx.ops.some((entry) => entry.txId === tx.id && entry.kind === 'execute' && /INSERT OR REPLACE INTO course_tombstones/i.test(entry.sql || '')));
  }],

  ['事务：恢复中途失败整批回滚保留原数据', async () => {
    const env = createBackupEnv();
    const oldSemester = await seedExistingData(env);
    const bundle = restoredBundle();
    env.rdb.resetLog();
    env.rdb.failInsert({ table: 'courses', at: 2, mode: 'minus1' });
    await assert.rejects(
      () => env.BackupService.restore(env.context, bundle),
      /恢复失败，已回滚/
    );
    const { TimetableRepository, SelectionRepository, rdb } = env;
    assert.equal((await TimetableRepository.getCurrentSemester({})).id, oldSemester.id);
    assert.deepEqual((await TimetableRepository.listCourses({}, oldSemester.id)).map((item) => item.id), ['old-course']);
    assert.deepEqual(
      (await TimetableRepository.listExceptions({}, oldSemester.id)).map((item) => [item.courseId, item.source, item.note]),
      [['old-course', 'MANUAL', '旧调整']]
    );
    assert.deepEqual((await TimetableRepository.listEvents({}, oldSemester.id)).map((item) => item.id), ['old-event']);
    assert.deepEqual(await TimetableRepository.listTombstones({}, oldSemester.id), ['old-tombstone']);
    assert.equal((await TimetableRepository.getSemester({}, 'sem-new')), null);
    assert.equal((await SelectionRepository.findTask({})).termCode, '202502');
    assert.deepEqual((await SelectionRepository.listQueue({})).map((item) => item.kcrwdm), ['old-course-code']);
    const tx = rdb.lastTransaction();
    assert.equal(tx.status, 'rolled_back');
    assert.equal(rdb.transactions.length, 1);
    assert.equal(rdb.baseWrites().length, 0);
  }],

  ['事务：清空在事务内清理数据，失败回滚保留原数据', async () => {
    const env = createBackupEnv();
    const oldSemester = await seedExistingData(env);
    env.vfs.files.set('/virtual/widget_today.json', '{}');
    const jwcwx = await env.prefs.preferences.getPreferences({}, 'jwcwx_cache');
    await jwcwx.put('rooms', '旧教室缓存');
    env.rdb.resetLog();
    const result = await env.BackupService.clearLocalData(env.context);
    assert.equal(result.committed, true);
    assert.equal(result.complete, true);
    assert.deepEqual(result.failures, []);
    for (const table of ['semesters', 'periods', 'courses', 'course_exceptions', 'events',
      'course_tombstones', 'selection_task', 'selection_queue', 'selection_logs']) {
      assert.equal(env.rdb.rows(table).length, 0, table);
    }
    assert.equal(await preferenceValue(env, 'grade_cache', 'grades'), '');
    assert.equal(await preferenceValue(env, 'tzcs_cache', 'reports'), '');
    assert.equal(env.prefs.stores.has('jwcwx_cache'), false);
    assert.equal(env.vfs.files.has('/virtual/widget_today.json'), false);
    assert.equal(env.device.calendarCalls, 1);
    assert.equal(env.device.reminderCalls, 1);
    const tx = env.rdb.lastTransaction();
    assert.equal(tx.status, 'committed');
    assert.equal(env.rdb.transactions.length, 1);
    assert.equal(env.rdb.baseWrites().length, 0);
    assert.ok(tx.ops.some((entry) => entry.kind === 'execute' && /DELETE FROM semesters/i.test(entry.sql || '')));
    assert.ok(tx.ops.some((entry) => entry.kind === 'execute' && /DELETE FROM selection_queue/i.test(entry.sql || '')));

    const failEnv = createBackupEnv();
    await seedExistingData(failEnv);
    failEnv.rdb.resetLog();
    failEnv.rdb.failExecute({ table: 'events', at: 1, mode: 'throw' });
    await assert.rejects(
      () => failEnv.BackupService.clearLocalData(failEnv.context),
      /清空失败，已回滚/
    );
    assert.equal((await failEnv.TimetableRepository.getCurrentSemester({})).id, oldSemester.id);
    assert.equal(failEnv.rdb.rows('courses').length, 1);
    assert.equal(failEnv.rdb.rows('events').length, 1);
    assert.equal(failEnv.rdb.rows('course_tombstones').length, 1);
    assert.equal((await failEnv.SelectionRepository.findTask({})).termCode, '202502');
    assert.equal(failEnv.rdb.lastTransaction().status, 'rolled_back');
    assert.equal(failEnv.rdb.transactions.length, 1);
    assert.equal(failEnv.rdb.baseWrites().length, 0);
    assert.equal(failEnv.device.calendarCalls, 0);
    assert.equal(await preferenceValue(failEnv, 'grade_cache', 'grades'), '旧成绩');
  }],

  ['事务：附属步骤失败不影响已提交数据，可仅重试失败步骤', async () => {
    const env = createBackupEnv();
    await seedExistingData(env);
    const bundle = restoredBundle();
    env.device.calendarFail = 1;
    env.rdb.resetLog();
    const result = await env.BackupService.restore(env.context, bundle);
    assert.equal(result.committed, true);
    assert.equal(result.complete, false);
    assert.ok(result.failures.length > 0);
    for (const failure of result.failures) {
      assert.equal(typeof failure.step, 'string');
      assert.ok(failure.label.length > 0);
      assert.ok(failure.message.length > 0);
    }
    assert.equal((await env.TimetableRepository.getCurrentSemester({})).id, 'sem-new');
    assert.equal((await env.TimetableRepository.listCourses({}, 'sem-new')).length, 2);
    assert.equal(env.rdb.lastTransaction().status, 'committed');

    const steps = result.failures.map((failure) => failure.step);
    env.rdb.resetLog();
    const retried = await env.BackupService.retryRestoreAncillary(env.context, bundle, steps);
    assert.equal(retried.committed, true);
    assert.equal(retried.complete, true);
    assert.deepEqual(retried.failures, []);
    assert.equal(env.rdb.log.length, 0);
    assert.equal((await env.TimetableRepository.getCurrentSemester({})).id, 'sem-new');

    const clearEnv = createBackupEnv();
    await seedExistingData(clearEnv);
    clearEnv.device.reminderFail = 1;
    clearEnv.rdb.resetLog();
    const cleared = await clearEnv.BackupService.clearLocalData(clearEnv.context);
    assert.equal(cleared.committed, true);
    assert.equal(cleared.complete, false);
    assert.ok(cleared.failures.length > 0);
    assert.equal(clearEnv.rdb.rows('semesters').length, 0);
    const clearSteps = cleared.failures.map((failure) => failure.step);
    clearEnv.rdb.resetLog();
    const clearRetried = await clearEnv.BackupService.retryClearAncillary(clearEnv.context, clearSteps);
    assert.equal(clearRetried.committed, true);
    assert.equal(clearRetried.complete, true);
    assert.deepEqual(clearRetried.failures, []);
    assert.equal(clearEnv.rdb.log.length, 0);
    assert.equal(clearEnv.rdb.rows('semesters').length, 0);
  }]
];

const tests = [
  ...databaseTests,
  ...workflowTests,
  ...backupTests
];

module.exports = { tests };
