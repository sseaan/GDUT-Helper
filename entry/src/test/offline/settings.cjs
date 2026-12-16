'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { createLoader, createPreferences, MAIN_ETS } = require('./harness.cjs');

const context = {};

function businessError(code, message) {
  const error = new Error(message);
  error.code = code;
  return error;
}

function createAppStorage(initial) {
  const previous = global.AppStorage;
  const values = new Map(initial ? Object.entries(initial) : []);
  global.AppStorage = {
    get(key) {
      return values.get(key);
    },
    setOrCreate(key, value) {
      values.set(key, value);
    }
  };
  return {
    values,
    restore() {
      global.AppStorage = previous;
    }
  };
}

function createAutoSyncEnv() {
  const storage = createAppStorage({ autoSyncEnabled: false });
  const prefs = createPreferences();
  const basePreferences = prefs.preferences;
  const calls = { start: [], stop: [], put: [], flush: 0, get: 0 };
  const hooks = {
    onStart: null,
    onStop: null,
    onPut: null,
    onFlush: null,
    onGetPreferences: null,
    onGet: null
  };
  const workScheduler = {
    NetworkType: { NETWORK_TYPE_ANY: 4 },
    startWork(work) {
      calls.start.push(work);
      if (hooks.onStart) return hooks.onStart(work, calls.start.length);
    },
    stopWork(work, needCancel) {
      calls.stop.push({ work, needCancel });
      if (hooks.onStop) return hooks.onStop(work, needCancel, calls.stop.length);
    }
  };
  const preferences = {
    async getPreferences(ctx, name) {
      if (hooks.onGetPreferences) await hooks.onGetPreferences(name);
      const store = await basePreferences.getPreferences(ctx, name);
      return {
        async get(key, fallback) {
          calls.get++;
          if (hooks.onGet) await hooks.onGet(key, fallback);
          return store.get(key, fallback);
        },
        async put(key, value) {
          calls.put.push({ key, value });
          if (hooks.onPut) await hooks.onPut(key, value, calls.put.length);
          return store.put(key, value);
        },
        async flush() {
          calls.flush++;
          if (hooks.onFlush) await hooks.onFlush(calls.flush);
          return store.flush();
        },
        async delete(key) {
          return store.delete(key);
        }
      };
    },
    async deletePreferences(ctx, name) {
      return basePreferences.deletePreferences(ctx, name);
    }
  };
  const loader = createLoader();
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkData', { preferences });
  loader.provide('@kit.BackgroundTasksKit', { workScheduler });
  loader.provide('@kit.PerformanceAnalysisKit', {
    hilog: { info() {}, warn() {}, error() {} }
  });
  const { AutoSyncService, AUTO_SYNC_KEY } = loader.load('services/sync/AutoSyncService');
  const storeName = 'auto_sync';
  async function getPref(key, fallback) {
    const store = await basePreferences.getPreferences({}, storeName);
    return store.get(key, fallback === undefined ? '' : fallback);
  }
  async function setPref(key, value) {
    const store = await basePreferences.getPreferences({}, storeName);
    await store.put(key, value);
    await store.flush();
  }
  return {
    storage,
    calls,
    hooks,
    service: AutoSyncService,
    key: AUTO_SYNC_KEY,
    getPref,
    setPref,
    dispose() {
      storage.restore();
    }
  };
}

function createReminderEnv(options) {
  const opts = options || {};
  const storage = createAppStorage({ remindersEnabled: false });
  const prefs = createPreferences();
  const basePreferences = prefs.preferences;
  const order = [];
  const putCalls = [];
  const hooks = {
    onPut: null,
    onFlush: null,
    onGet: null,
    onPublish: null,
    onCancel: null
  };
  const preferences = {
    async getPreferences(ctx, name) {
      const store = await basePreferences.getPreferences(ctx, name);
      return {
        async get(key, fallback) {
          if (hooks.onGet) await hooks.onGet(key, fallback);
          return store.get(key, fallback);
        },
        async put(key, value) {
          putCalls.push({ key, value });
          order.push(`put:${key}:${value}`);
          if (hooks.onPut) await hooks.onPut(key, value);
          return store.put(key, value);
        },
        async flush() {
          order.push('flush');
          if (hooks.onFlush) await hooks.onFlush();
          return store.flush();
        },
        async delete(key) {
          return store.delete(key);
        }
      };
    },
    async deletePreferences(ctx, name) {
      return basePreferences.deletePreferences(ctx, name);
    }
  };
  const notification = {
    enabled: opts.notificationEnabled !== false,
    allowRequest: opts.allowRequest === true,
    requestCalls: 0,
    checkCalls: 0
  };
  const notificationManager = {
    SlotType: { SERVICE_INFORMATION: 1 },
    async isNotificationEnabled() {
      notification.checkCalls++;
      return notification.enabled;
    },
    async requestEnableNotification() {
      notification.requestCalls++;
      if (notification.allowRequest) {
        notification.enabled = true;
      } else {
        throw businessError(1600004, 'Notification disabled.');
      }
    }
  };
  const reminders = new Map();
  let nextId = 500;
  const platformCalls = { publish: [], cancel: [], update: [] };
  const reminderAgentManager = {
    ReminderType: {
      REMINDER_TYPE_TIMER: 0,
      REMINDER_TYPE_CALENDAR: 1,
      REMINDER_TYPE_ALARM: 2
    },
    ActionButtonType: {
      ACTION_BUTTON_TYPE_CLOSE: 0,
      ACTION_BUTTON_TYPE_SNOOZE: 1
    },
    async publishReminder(request) {
      platformCalls.publish.push(request);
      if (hooks.onPublish) await hooks.onPublish(request);
      const id = nextId++;
      reminders.set(id, request);
      return id;
    },
    async cancelReminder(id) {
      platformCalls.cancel.push(id);
      order.push(`cancel:${id}`);
      if (hooks.onCancel) await hooks.onCancel(id);
      if (!reminders.has(id)) {
        throw businessError(1700003, 'reminder does not exist');
      }
      reminders.delete(id);
    },
    async updateReminder(id, request) {
      platformCalls.update.push({ id, request });
      if (!reminders.has(id)) {
        throw businessError(1700003, 'reminder does not exist');
      }
      reminders.set(id, request);
    },
    async getAllValidReminders() {
      return Array.from(reminders.entries()).map(([reminderId, reminderReq]) => ({
        reminderId,
        reminderReq
      }));
    }
  };
  const loader = createLoader();
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkData', { preferences });
  loader.provide('@kit.NotificationKit', { notificationManager });
  loader.provide('@kit.BackgroundTasksKit', { reminderAgentManager });
  loader.provide('@kit.PerformanceAnalysisKit', {
    hilog: { info() {}, warn() {}, error() {} }
  });
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      async getCurrentSemester() {
        return opts.semester === undefined ? null : opts.semester;
      },
      async listCourses() {
        return opts.courses || [];
      },
      async listExceptions() {
        return opts.exceptions || [];
      },
      async listEvents() {
        return opts.events || [];
      }
    }
  });
  const { ReminderService, REMINDERS_ENABLED_KEY } = loader.load('services/reminder/ReminderService');
  const storeName = 'reminder_settings';
  async function getPref(key, fallback) {
    const store = await basePreferences.getPreferences({}, storeName);
    return store.get(key, fallback === undefined ? '' : fallback);
  }
  async function setPref(key, value) {
    const store = await basePreferences.getPreferences({}, storeName);
    await store.put(key, value);
    await store.flush();
  }
  async function seedTrackedReminder(id) {
    await setPref(REMINDERS_ENABLED_KEY, true);
    await setPref('reminder_map', JSON.stringify({
      v: 2,
      e: [{ k: 'course:course-1::1', i: id, f: 'fp', a: Date.now() + 3600000 }]
    }));
    reminders.set(id, {
      reminderType: 1,
      dateTime: { year: 2026, month: 5, day: 5, hour: 9, minute: 0, second: 0 },
      title: '提醒',
      content: '内容',
      expiredContent: '提醒',
      notificationId: 12345,
      slotType: 1
    });
    await ReminderService.loadSetting(context);
  }
  return {
    storage,
    order,
    putCalls,
    hooks,
    platformCalls,
    reminders,
    notification,
    service: ReminderService,
    key: REMINDERS_ENABLED_KEY,
    getPref,
    setPref,
    seedTrackedReminder,
    dispose() {
      storage.restore();
    }
  };
}

function createHandednessEnv() {
  const calls = {
    on: [],
    off: [],
    recent: 0
  };
  const order = [];
  const listeners = new Map([
    ['operatingHandChanged', []],
    ['holdingHandChanged', []]
  ]);
  const hooks = {
    onSubscribe: null,
    onUnsubscribe: null,
    onRecent: null,
    recentStatus: 0
  };
  const motion = {
    OperatingHandStatus: {
      UNKNOWN_STATUS: 0,
      LEFT_HAND_OPERATED: 1,
      RIGHT_HAND_OPERATED: 2
    },
    HoldingHandStatus: {
      NOT_HELD: 0,
      LEFT_HAND_HELD: 1,
      RIGHT_HAND_HELD: 2,
      BOTH_HANDS_HELD: 3,
      UNKNOWN_STATUS: 16
    },
    on(type, callback) {
      calls.on.push({ type, callback });
      order.push(`on:${type}`);
      if (hooks.onSubscribe) hooks.onSubscribe(type, callback);
      listeners.get(type).push(callback);
    },
    off(type, callback) {
      calls.off.push({ type, callback });
      order.push(`off:${type}`);
      if (hooks.onUnsubscribe) hooks.onUnsubscribe(type, callback);
      const list = listeners.get(type);
      if (!callback) {
        list.length = 0;
        return;
      }
      const index = list.indexOf(callback);
      if (index >= 0) {
        list.splice(index, 1);
      }
    },
    getRecentOperatingHandStatus() {
      calls.recent++;
      order.push('recent');
      if (hooks.onRecent) return hooks.onRecent(calls.recent);
      return hooks.recentStatus;
    }
  };
  const loader = createLoader();
  loader.provide('@kit.MultimodalAwarenessKit', { motion });
  const { HandednessState } = loader.load('state/HandednessState');
  return {
    motion,
    calls,
    order,
    hooks,
    HandednessState,
    listeners(type) {
      return listeners.get(type) || [];
    },
    emit(type, status) {
      for (const callback of [...listeners.get(type)]) {
        callback(status);
      }
    }
  };
}

const tests = [
  ['设置：自动同步启用后按 7 天周期注册并持久化，冷启动可读回', async () => {
    const env = createAutoSyncEnv();
    try {
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), false);
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, true);
      assert.equal(env.calls.start.length, 1);
      const work = env.calls.start[0];
      assert.equal(work.workId, 1001);
      assert.equal(work.bundleName, 'com.gduthelper.app');
      assert.equal(work.abilityName, 'AutoSyncAbility');
      assert.equal(work.isRepeat, true);
      assert.equal(work.repeatCycleTime, 7 * 24 * 60 * 60 * 1000);
      assert.equal(work.isPersisted, true);
      assert.equal(env.calls.stop.length, 0);
      assert.equal(await env.getPref(env.key, false), true);
      assert.equal(global.AppStorage.get(env.key), true);

      env.storage.values.delete(env.key);
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), true);

      const off = await env.service.setEnabled(context, false);
      assert.equal(off, true);
      assert.equal(env.calls.stop.length, 1);
      assert.equal(env.calls.stop[0].needCancel, true);
      assert.equal(env.calls.stop[0].work.workId, 1001);
      assert.equal(await env.getPref(env.key, true), false);
      assert.equal(global.AppStorage.get(env.key), false);

      env.storage.values.delete(env.key);
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), false);
    } finally {
      env.dispose();
    }
  }],

  ['设置：自动同步注册失败不保存已启用，回滚异常不影响失败结果', async () => {
    const env = createAutoSyncEnv();
    try {
      await env.service.loadSetting(context);
      let rollbackThrows = false;
      env.hooks.onStart = () => {
        throw businessError(9700005, 'Calling startWork failed.');
      };
      env.hooks.onStop = () => {
        if (rollbackThrows) throw businessError(9700003, 'rollback stop failed');
      };
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.equal(env.calls.put.some((item) => item.value === true), false);
      assert.equal(await env.getPref(env.key, false), false);
      assert.equal(global.AppStorage.get(env.key), false);
      assert.equal(env.calls.start.length, 1);
      assert.equal(env.calls.stop.length, 1);

      rollbackThrows = true;
      const again = await env.service.setEnabled(context, true);
      assert.equal(again, false);
      assert.equal(env.calls.put.some((item) => item.value === true), false);
      assert.equal(await env.getPref(env.key, false), false);
      assert.equal(global.AppStorage.get(env.key), false);

      env.storage.values.delete(env.key);
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), false);
    } finally {
      env.dispose();
    }
  }],

  ['设置：自动同步启用后持久化失败回滚设置与已注册任务', async () => {
    const env = createAutoSyncEnv();
    try {
      await env.service.loadSetting(context);
      let failFlush = true;
      env.hooks.onFlush = async () => {
        if (failFlush) {
          failFlush = false;
          throw businessError(9700003, 'flush failed');
        }
      };
      env.hooks.onStop = async () => {
        throw businessError(9700003, 'rollback stop failed');
      };
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.equal(env.calls.start.length, 1);
      assert.equal(env.calls.stop.length, 1);
      assert.equal(env.calls.put[env.calls.put.length - 1].value, false);
      assert.equal(await env.getPref(env.key, false), false);
      assert.equal(global.AppStorage.get(env.key), false);

      env.storage.values.delete(env.key);
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), false);
    } finally {
      env.dispose();
    }
  }],

  ['设置：自动同步关闭任务失败保持启用并尝试回滚启动', async () => {
    const env = createAutoSyncEnv();
    try {
      await env.setPref(env.key, true);
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), true);
      env.hooks.onStop = () => {
        throw businessError(9700003, 'stop failed');
      };
      env.hooks.onStart = () => {
        throw businessError(9700005, 'rollback start failed');
      };
      const ok = await env.service.setEnabled(context, false);
      assert.equal(ok, false);
      assert.equal(env.calls.put.length, 0);
      assert.equal(env.calls.stop.length, 1);
      assert.equal(env.calls.start.length, 1);
      assert.equal(await env.getPref(env.key, true), true);
      assert.equal(global.AppStorage.get(env.key), true);

      env.storage.values.delete(env.key);
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), true);
    } finally {
      env.dispose();
    }
  }],

  ['设置：自动同步关闭后持久化失败恢复启用并回滚已停止任务', async () => {
    const env = createAutoSyncEnv();
    try {
      await env.setPref(env.key, true);
      await env.service.loadSetting(context);
      env.hooks.onPut = async (key, value) => {
        if (key === env.key && value === false) {
          throw businessError(9700003, 'save off failed');
        }
      };
      env.hooks.onStart = async () => {
        throw businessError(9700005, 'rollback start failed');
      };
      const ok = await env.service.setEnabled(context, false);
      assert.equal(ok, false);
      assert.equal(env.calls.stop.length, 1);
      assert.equal(env.calls.start.length, 1);
      assert.equal(await env.getPref(env.key, true), true);
      assert.equal(global.AppStorage.get(env.key), true);

      env.storage.values.delete(env.key);
      await env.service.loadSetting(context);
      assert.equal(global.AppStorage.get(env.key), true);
    } finally {
      env.dispose();
    }
  }],

  ['设置：自动同步读取偏好失败不改动任务或开关', async () => {
    const env = createAutoSyncEnv();
    try {
      await env.service.loadSetting(context);
      env.hooks.onGetPreferences = async () => {
        throw businessError(9700001, 'preferences unavailable');
      };
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.equal(env.calls.start.length, 0);
      assert.equal(env.calls.stop.length, 0);
      assert.equal(env.calls.put.length, 0);
      assert.equal(global.AppStorage.get(env.key), false);
    } finally {
      env.dispose();
    }
  }],

  ['设置：提醒通知授权被拒时不写入 true，开关保持关闭', async () => {
    const env = createReminderEnv({ notificationEnabled: false, allowRequest: false });
    try {
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.equal(env.notification.requestCalls, 1);
      assert.equal(env.putCalls.some((item) => item.key === env.key && item.value === true), false);
      assert.equal(await env.getPref(env.key, false), false);
      assert.equal(global.AppStorage.get(env.key), false);
      assert.equal(env.platformCalls.publish.length, 0);
      assert.ok(env.service.lastErrorText().length > 0);
    } finally {
      env.dispose();
    }
  }],

  ['设置：关闭提醒先撤销已追踪提醒再持久化关闭', async () => {
    const env = createReminderEnv();
    try {
      await env.seedTrackedReminder(42);
      assert.equal(global.AppStorage.get(env.key), true);
      env.order.length = 0;
      env.putCalls.length = 0;
      const ok = await env.service.setEnabled(context, false);
      assert.equal(ok, true);
      assert.deepEqual(env.platformCalls.cancel, [42]);
      assert.equal(env.reminders.has(42), false);
      const cancelIndex = env.order.indexOf('cancel:42');
      const offIndex = env.order.indexOf(`put:${env.key}:false`);
      assert.ok(cancelIndex >= 0 && offIndex > cancelIndex,
        `关闭顺序错误: ${env.order.join(' -> ')}`);
      assert.equal(await env.getPref(env.key, true), false);
      assert.equal(global.AppStorage.get(env.key), false);
      const saved = JSON.parse(await env.getPref('reminder_map', '{"v":2,"e":[]}'));
      assert.equal(saved.e.length, 0);
      assert.equal(env.platformCalls.publish.length, 0);
      assert.equal(env.service.lastErrorText(), '');
    } finally {
      env.dispose();
    }
  }],

  ['设置：关闭提醒持久化失败回滚开关并保持 AppStorage/Preferences 一致', async () => {
    const env = createReminderEnv();
    try {
      await env.seedTrackedReminder(42);
      env.hooks.onPut = async (key, value) => {
        if (key === env.key && value === false) {
          throw businessError(1, 'setting save failed');
        }
      };
      const ok = await env.service.setEnabled(context, false);
      assert.equal(ok, false);
      assert.ok(env.service.lastErrorText().includes('setting save failed'));
      assert.equal(env.reminders.has(42), false);
      assert.equal(await env.getPref(env.key, true), true);
      assert.equal(global.AppStorage.get(env.key), true);
    } finally {
      env.dispose();
    }
  }],

  ['设置：关闭提醒取消失败仍持久化关闭并保留映射重试', async () => {
    const env = createReminderEnv();
    try {
      await env.seedTrackedReminder(42);
      env.hooks.onCancel = async () => {
        throw businessError(1700004, 'cancel busy');
      };
      const ok = await env.service.setEnabled(context, false);
      assert.equal(ok, false);
      assert.ok(env.service.lastErrorText().includes('cancel busy'));
      assert.equal(env.reminders.has(42), true);
      assert.equal(await env.getPref(env.key, true), false);
      assert.equal(global.AppStorage.get(env.key), false);
      const saved = JSON.parse(await env.getPref('reminder_map', '{"v":2,"e":[]}'));
      assert.equal(saved.e.some((item) => item.i === 42), true);

      env.hooks.onCancel = null;
      await env.service.refreshIfEnabled(context);
      assert.equal(env.reminders.size, 0);
      assert.equal(env.service.lastErrorText(), '');
    } finally {
      env.dispose();
    }
  }],

  ['设置：开启提醒清理失败回滚开关并保持已追踪映射', async () => {
    const env = createReminderEnv({ notificationEnabled: true });
    try {
      await env.seedTrackedReminder(42);
      await env.setPref(env.key, false);
      global.AppStorage.setOrCreate(env.key, false);
      env.hooks.onCancel = async () => {
        throw businessError(1700004, 'cancel busy');
      };
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.ok(env.service.lastErrorText().includes('cancel busy'));
      assert.equal(await env.getPref(env.key, false), false);
      assert.equal(global.AppStorage.get(env.key), false);
      assert.equal(env.reminders.has(42), true);
      const saved = JSON.parse(await env.getPref('reminder_map', '{"v":2,"e":[]}'));
      assert.equal(saved.e.some((item) => item.i === 42), true);
    } finally {
      env.dispose();
    }
  }],

  ['握姿：有效单手握持优先，操作手兜底，未知与双握回到默认右侧', () => {
    const env = createHandednessEnv();
    const states = [];
    const state = new env.HandednessState((left) => states.push(left));
    state.setActive(true);
    assert.deepEqual(states, []);
    assert.deepEqual(env.calls.on.map((item) => item.type), ['operatingHandChanged', 'holdingHandChanged']);

    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.LEFT_HAND_HELD);
    assert.deepEqual(states, [true]);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.RIGHT_HAND_OPERATED);
    assert.deepEqual(states, [true]);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.NOT_HELD);
    assert.deepEqual(states, [true, false]);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.LEFT_HAND_OPERATED);
    assert.deepEqual(states, [true, false, true]);

    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.RIGHT_HAND_HELD);
    assert.deepEqual(states, [true, false, true, false]);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.UNKNOWN_STATUS);
    assert.deepEqual(states, [true, false, true, false]);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.LEFT_HAND_HELD);
    assert.deepEqual(states, [true, false, true, false, true]);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.UNKNOWN_STATUS);
    assert.deepEqual(states, [true, false, true, false, true]);

    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.BOTH_HANDS_HELD);
    assert.deepEqual(states, [true, false, true, false, true, false]);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.LEFT_HAND_OPERATED);
    assert.deepEqual(states, [true, false, true, false, true, false, true]);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.UNKNOWN_STATUS);
    assert.deepEqual(states, [true, false, true, false, true, false, true]);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.UNKNOWN_STATUS);
    assert.deepEqual(states, [true, false, true, false, true, false, true, false]);

    state.dispose();
    assert.equal(env.listeners('operatingHandChanged').length, 0);
    assert.equal(env.listeners('holdingHandChanged').length, 0);
  }],

  ['握姿：最近操作手仅初始化且不覆盖新事件，关闭重开重新订阅', () => {
    const env = createHandednessEnv();
    const states = [];
    const state = new env.HandednessState((left) => states.push(left));
    env.hooks.recentStatus = env.motion.OperatingHandStatus.RIGHT_HAND_OPERATED;
    env.hooks.onSubscribe = (type, callback) => {
      if (type === 'holdingHandChanged') {
        callback(env.motion.HoldingHandStatus.LEFT_HAND_HELD);
      }
    };
    state.setActive(true);
    assert.deepEqual(env.order, ['recent', 'on:operatingHandChanged', 'on:holdingHandChanged']);
    assert.deepEqual(states, [true]);
    env.hooks.onSubscribe = null;

    const oldOperating = env.calls.on.find((item) => item.type === 'operatingHandChanged').callback;
    const oldHolding = env.calls.on.find((item) => item.type === 'holdingHandChanged').callback;
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.RIGHT_HAND_OPERATED);
    assert.deepEqual(states, [true]);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.RIGHT_HAND_HELD);
    assert.deepEqual(states, [true, false]);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.LEFT_HAND_HELD);
    assert.deepEqual(states, [true, false, true]);

    state.setActive(false);
    assert.deepEqual(states, [true, false, true, false]);
    assert.equal(env.listeners('operatingHandChanged').length, 0);
    assert.equal(env.listeners('holdingHandChanged').length, 0);
    assert.equal(env.calls.off.length, 2);

    oldOperating(env.motion.OperatingHandStatus.LEFT_HAND_OPERATED);
    oldHolding(env.motion.HoldingHandStatus.LEFT_HAND_HELD);
    assert.deepEqual(states, [true, false, true, false]);

    const onCount = env.calls.on.length;
    env.hooks.recentStatus = env.motion.OperatingHandStatus.LEFT_HAND_OPERATED;
    state.setActive(true);
    assert.equal(env.calls.recent, 2);
    assert.equal(env.calls.on.length, onCount + 2);
    assert.deepEqual(states, [true, false, true, false, true]);
    oldOperating(env.motion.OperatingHandStatus.RIGHT_HAND_OPERATED);
    oldHolding(env.motion.HoldingHandStatus.RIGHT_HAND_HELD);
    assert.deepEqual(states, [true, false, true, false, true]);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.RIGHT_HAND_OPERATED);
    assert.deepEqual(states, [true, false, true, false, true, false]);

    const offCount = env.calls.off.length;
    state.setActive(false);
    state.setActive(false);
    assert.equal(env.calls.off.length, offCount + 2);
    state.dispose();
  }],

  ['握姿：订阅与读取异常按能力回退，全部不支持时保持右侧', () => {
    const env = createHandednessEnv();
    env.hooks.onSubscribe = (type) => {
      if (type === 'operatingHandChanged') {
        throw businessError(801, 'not supported');
      }
    };
    env.hooks.onRecent = () => {
      throw businessError(801, 'not supported');
    };
    const states = [];
    const state = new env.HandednessState((left) => states.push(left));
    state.setActive(true);
    assert.equal(env.listeners('operatingHandChanged').length, 0);
    assert.equal(env.listeners('holdingHandChanged').length, 1);
    assert.deepEqual(states, []);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.LEFT_HAND_HELD);
    assert.deepEqual(states, [true]);
    state.setActive(false);
    assert.deepEqual(states, [true, false]);

    env.hooks.onSubscribe = () => {
      throw businessError(801, 'not supported');
    };
    state.setActive(true);
    assert.deepEqual(states, [true, false]);
    assert.equal(env.listeners('operatingHandChanged').length, 0);
    assert.equal(env.listeners('holdingHandChanged').length, 0);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.LEFT_HAND_OPERATED);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.LEFT_HAND_HELD);
    assert.deepEqual(states, [true, false]);
    state.dispose();
  }],

  ['握姿：注销异常仍完成清理，销毁后迟到回调与重开均被拒绝', () => {
    const env = createHandednessEnv();
    const states = [];
    const state = new env.HandednessState((left) => states.push(left));
    state.setActive(true);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.LEFT_HAND_OPERATED);
    const firstCallbacks = env.calls.on.map((item) => item.callback);
    env.hooks.onUnsubscribe = () => {
      throw businessError(31500003, 'unsubscribe failed');
    };
    const beforeDispose = states.length;
    state.dispose();
    assert.equal(env.calls.off.length, 2);
    for (const callback of firstCallbacks) callback(1);
    env.emit('operatingHandChanged', env.motion.OperatingHandStatus.LEFT_HAND_OPERATED);
    env.emit('holdingHandChanged', env.motion.HoldingHandStatus.LEFT_HAND_HELD);
    assert.equal(states.length, beforeDispose);
    const onCount = env.calls.on.length;
    state.setActive(true);
    assert.equal(env.calls.on.length, onCount);
    state.dispose();
    assert.equal(env.calls.off.length, 2);
  }],

  ['设置：同步页自动同步文案反映 7 天间隔，失败恢复原开关状态', async () => {
    const source = fs.readFileSync(path.join(MAIN_ETS, 'pages/sync/SyncPage.ets'), 'utf8');
    assert.equal(source.includes('每周日晚'), false);
    assert.equal(source.includes('周日晚'), false);
    const label = source.match(/Text\('([^']*自动同步[^']*)'\)/);
    assert.ok(label !== null, '未找到自动同步文案');
    assert.ok(label[1].includes('7 天'), `未说明 7 天间隔: ${label[1]}`);
    assert.ok(label[1].includes('系统调度'), `未说明系统调度: ${label[1]}`);
    assert.equal(/每\s*周[日天]/.test(label[1]), false);
    assert.ok(source.includes('const previous: boolean = this.autoSync'));
    assert.ok(source.includes('this.autoSync = ok ? isOn : previous'));
    assert.equal(source.includes('this.autoSync = ok ? isOn : false'), false);
  }]
];

if (require.main === module) {
  const timeoutMs = Number(process.env.OFFLINE_TEST_TIMEOUT_MS || 5000);
  (async () => {
    let failed = 0;
    for (const [name, run] of tests) {
      let timer;
      try {
        await Promise.race([
          run(),
          new Promise((resolve, reject) => {
            timer = setTimeout(() => reject(new Error(`测试超时（${timeoutMs}ms）`)), timeoutMs);
          })
        ]);
        console.log(`PASS  ${name}`);
      } catch (error) {
        failed++;
        console.log(`FAIL  ${name}`);
        console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 4).join('\n      ') : error}`);
      } finally {
        clearTimeout(timer);
      }
    }
    console.log(`\n${tests.length - failed} passed, ${failed} failed`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  })();
}

module.exports = { tests };
