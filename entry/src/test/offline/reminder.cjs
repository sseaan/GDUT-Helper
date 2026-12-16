'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const { createLoader, createPreferences } = require('./harness.cjs');

const RealDate = Date;
const BASE_NOW = new RealDate(2026, 4, 4, 8, 0, 0).getTime();

function createClock(initialMs) {
  let now = initialMs;
  let appValues = new Map();
  const previousDate = global.Date;
  const previousStorage = global.AppStorage;
  class FakeDate extends RealDate {
    constructor(...args) {
      if (args.length === 0) {
        super(now);
      } else {
        super(...args);
      }
    }
    static now() {
      return now;
    }
  }
  global.Date = FakeDate;
  global.AppStorage = {
    get(key) {
      return appValues.get(key);
    },
    setOrCreate(key, value) {
      appValues.set(key, value);
    }
  };
  return {
    set(value) {
      now = value;
    },
    advance(ms) {
      now += ms;
    },
    appValues,
    restore() {
      global.Date = previousDate;
      global.AppStorage = previousStorage;
    }
  };
}

function reminderError(code, message) {
  const error = new Error(message);
  error.code = code;
  return error;
}

function createReminderPlatform() {
  let nextId = 500;
  const reminders = new Map();
  const calls = { publish: [], cancel: [], update: [], getAll: 0, cancelAll: 0 };
  const hooks = { onPublish: null, onCancel: null, onUpdate: null, onGetAll: null };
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
      calls.publish.push(request);
      if (hooks.onPublish) {
        await hooks.onPublish(request, calls.publish.length);
      }
      const id = nextId++;
      reminders.set(id, request);
      return id;
    },
    async cancelReminder(id) {
      calls.cancel.push(id);
      if (hooks.onCancel) {
        await hooks.onCancel(id, calls.cancel.length);
      }
      if (!reminders.has(id)) {
        throw reminderError(1700003, 'reminder does not exist');
      }
      reminders.delete(id);
    },
    async updateReminder(id, request) {
      calls.update.push({ id, request });
      if (hooks.onUpdate) {
        await hooks.onUpdate(id, request, calls.update.length);
      }
      if (!reminders.has(id)) {
        throw reminderError(1700003, 'reminder does not exist');
      }
      reminders.set(id, request);
    },
    async getAllValidReminders() {
      calls.getAll++;
      if (hooks.onGetAll) {
        await hooks.onGetAll(calls.getAll);
      }
      return Array.from(reminders.entries()).map(([reminderId, reminderReq]) => ({
        reminderId,
        reminderReq
      }));
    },
    async getValidReminders() {
      throw new Error('不应假设 getValidReminders 提供 reminderId');
    },
    async cancelAllReminders() {
      calls.cancelAll++;
      throw new Error('不应调用 cancelAllReminders');
    }
  };
  return { reminderAgentManager, reminders, calls, hooks };
}

function defaultEvent(id, dayOffset, hour, minute, overrides) {
  const start = Date.UTC(2026, 4, 4 + dayOffset, hour, minute, 0);
  return {
    id,
    semesterId: 'sem-1',
    title: id,
    startTime: start,
    endTime: start + 60 * 60 * 1000,
    allDay: false,
    location: '教1-101',
    note: '',
    category: 'EVENT',
    source: 'MANUAL',
    externalId: '',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function defaultCourse(overrides) {
  return {
    id: 'course-1',
    semesterId: 'sem-1',
    name: '高等数学',
    teacher: '张老师',
    room: '教1-101',
    weekday: 1,
    startPeriod: 1,
    endPeriod: 2,
    weeks: [1],
    colorKey: 1,
    content: '',
    note: '',
    source: 'MANUAL',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function defaultException(id, overrides) {
  return {
    id,
    courseId: 'course-1',
    week: 1,
    type: 'RESCHEDULE',
    newWeekday: 1,
    newStartPeriod: 1,
    newEndPeriod: 2,
    newRoom: '教1-202',
    note: '',
    source: 'MANUAL',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function createEnv(options) {
  const opts = options || {};
  const clock = createClock(opts.now === undefined ? BASE_NOW : opts.now);
  const prefs = createPreferences();
  const platform = createReminderPlatform();
  const notification = {
    enabled: opts.notificationEnabled !== false,
    allowRequest: opts.allowRequest === true,
    requestCalls: 0
  };
  const repo = {
    semester: {
      id: 'sem-1',
      name: '2026春',
      startDate: '2026-05-04',
      totalWeeks: 20,
      termCode: '202601',
      isCurrent: true,
      createdAt: 1,
      updatedAt: 1
    },
    courses: (opts.courses || []).map((item) => ({ ...item })),
    exceptions: (opts.exceptions || []).map((item) => ({ ...item })),
    events: (opts.events || []).map((item) => ({ ...item }))
  };
  const loader = createLoader();
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkData', { preferences: prefs.preferences });
  loader.provide('@kit.NotificationKit', {
    notificationManager: {
      SlotType: { SERVICE_INFORMATION: 1 },
      async isNotificationEnabled() {
        return notification.enabled;
      },
      async requestEnableNotification() {
        notification.requestCalls++;
        if (notification.allowRequest) {
          notification.enabled = true;
        } else {
          throw reminderError(1700001, 'notification not allowed');
        }
      }
    }
  });
  loader.provide('@kit.BackgroundTasksKit', {
    reminderAgentManager: platform.reminderAgentManager
  });
  loader.provide('@kit.PerformanceAnalysisKit', {
    hilog: { info() {}, warn() {}, error() {} }
  });
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      async getCurrentSemester() {
        return repo.semester;
      },
      async listCourses() {
        return repo.courses;
      },
      async listExceptions() {
        return repo.exceptions;
      },
      async listEvents() {
        return repo.events;
      }
    }
  });
  const { ReminderService, REMINDERS_ENABLED_KEY } = loader.load('services/reminder/ReminderService');
  const storeName = 'reminder_settings';
  async function store() {
    return prefs.preferences.getPreferences({}, storeName);
  }
  async function getPref(key, fallback) {
    const target = await store();
    return target.get(key, fallback === undefined ? '' : fallback);
  }
  async function putPref(key, value) {
    const target = await store();
    await target.put(key, value);
    await target.flush();
  }
  function idForEvent(eventId) {
    for (const [id, request] of platform.reminders.entries()) {
      if (request.expiredContent === eventId || request.title === `考试提醒：${eventId}`) {
        return id;
      }
    }
    return -1;
  }
  return {
    clock,
    prefs,
    platform,
    notification,
    repo,
    service: ReminderService,
    enabledKey: REMINDERS_ENABLED_KEY,
    getPref,
    putPref,
    idForEvent,
    dispose() {
      clock.restore();
    }
  };
}

const context = {};

const tests = [
  ['提醒：无变化刷新保留系统提醒，例外ID变化不重发，内容变化原地更新', async () => {
    const env = createEnv({ courses: [defaultCourse()], exceptions: [defaultException('exc-1')] });
    try {
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, true);
      assert.equal(await env.getPref('remindersEnabled', false), true);
      assert.equal(env.platform.reminders.size, 1);
      assert.equal(env.platform.calls.publish.length, 1);
      const originalId = Array.from(env.platform.reminders.keys())[0];
      const mapRaw = await env.getPref('reminder_map', '');
      assert.ok(mapRaw.length > 0 && mapRaw.length < 8192);

      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.calls.update.length, 0);
      assert.equal(env.platform.calls.cancelAll, 0);
      assert.deepEqual(Array.from(env.platform.reminders.keys()), [originalId]);
      assert.equal(env.service.lastErrorText(), '');

      env.repo.exceptions = [defaultException('exc-2')];
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.calls.update.length, 0);
      assert.deepEqual(Array.from(env.platform.reminders.keys()), [originalId]);

      env.repo.exceptions = [defaultException('exc-2', { newRoom: '教1-303' })];
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.calls.update.length, 1);
      assert.equal(env.platform.calls.update[0].id, originalId);
      assert.equal(env.platform.reminders.get(originalId).content.includes('教1-303'), true);
      assert.deepEqual(Array.from(env.platform.reminders.keys()), [originalId]);
      assert.equal(env.platform.calls.cancelAll, 0);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：跨日增量取消过期提醒并补发进入7天窗口的提醒', async () => {
    const env = createEnv({
      events: [
        defaultEvent('e0', 0, 10, 0),
        defaultEvent('e1', 1, 10, 0),
        defaultEvent('e7', 7, 10, 0)
      ]
    });
    try {
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, true);
      assert.equal(env.platform.reminders.size, 2);
      const id0 = env.idForEvent('e0');
      const id1 = env.idForEvent('e1');
      assert.ok(id0 > 0 && id1 > 0);
      assert.equal(env.idForEvent('e7'), -1);
      const publishes = env.platform.calls.publish.length;

      env.clock.advance(24 * 60 * 60 * 1000);
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.cancelAll, 0);
      assert.deepEqual(env.platform.calls.cancel, [id0]);
      assert.equal(env.platform.calls.publish.length, publishes + 1);
      assert.equal(env.platform.reminders.has(id0), false);
      assert.equal(env.platform.reminders.has(id1), true);
      const id7 = env.idForEvent('e7');
      assert.ok(id7 > 0);
      assert.equal(env.platform.reminders.size, 2);
      assert.equal(env.service.lastErrorText(), '');

      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, publishes + 1);
      assert.equal(env.platform.calls.cancel.length, 1);
      assert.equal(env.platform.calls.update.length, 0);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：系统已移除的未来提醒重发，已触发提醒不再重发', async () => {
    const env = createEnv({
      events: [defaultEvent('future', 1, 10, 0), defaultEvent('triggered', 0, 10, 0)]
    });
    try {
      await env.service.setEnabled(context, true);
      assert.equal(env.platform.reminders.size, 2);
      const futureId = env.idForEvent('future');
      const triggeredId = env.idForEvent('triggered');
      assert.ok(futureId > 0 && triggeredId > 0);

      env.platform.reminders.delete(futureId);
      await env.service.refreshIfEnabled(context);
      const newFutureId = env.idForEvent('future');
      assert.ok(newFutureId > 0 && newFutureId !== futureId);
      assert.equal(env.platform.calls.publish.length, 3);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.reminders.has(triggeredId), true);

      env.clock.set(BASE_NOW + 2 * 60 * 60 * 1000 + 60 * 1000);
      env.platform.reminders.delete(triggeredId);
      const publishCount = env.platform.calls.publish.length;
      const cancelCount = env.platform.calls.cancel.length;
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, publishCount);
      assert.equal(env.platform.calls.cancel.length, cancelCount);
      assert.equal(env.platform.reminders.size, 1);
      assert.equal(env.platform.reminders.has(newFutureId), true);
      const records = JSON.parse(await env.getPref('reminder_map', '{}')).e;
      assert.equal(records.length, 1);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：临近触发保留已排提醒且不为新提醒临时发布', async () => {
    const env = createEnv({ events: [defaultEvent('near', 0, 8, 11)] });
    try {
      await env.service.setEnabled(context, true);
      assert.equal(env.platform.reminders.size, 1);
      const id = env.idForEvent('near');
      assert.ok(id > 0);

      env.clock.set(BASE_NOW + 45 * 1000);
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.calls.update.length, 0);
      assert.deepEqual(Array.from(env.platform.reminders.keys()), [id]);

      env.clock.set(BASE_NOW + 65 * 1000);
      env.platform.reminders.delete(id);
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.reminders.size, 0);
      assert.equal(JSON.parse(await env.getPref('reminder_map', '{"v":2,"e":[]}')).e.length, 0);
    } finally {
      env.dispose();
    }

    const nearNew = createEnv({
      now: BASE_NOW + 45 * 1000,
      events: [defaultEvent('near-new', 0, 8, 11)]
    });
    try {
      await nearNew.service.setEnabled(context, true);
      assert.equal(nearNew.platform.calls.publish.length, 0);
      assert.equal(nearNew.platform.reminders.size, 0);
    } finally {
      nearNew.dispose();
    }
  }],

  ['提醒：权限拒绝与调度失败时开关持久化一致', async () => {
    const denied = createEnv({ notificationEnabled: false, allowRequest: false });
    try {
      const ok = await denied.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.equal(await denied.getPref('remindersEnabled', false), false);
      assert.equal(global.AppStorage.get(denied.enabledKey), false);
      assert.ok(denied.service.lastErrorText().length > 0);
      assert.equal(denied.platform.calls.publish.length, 0);
    } finally {
      denied.dispose();
    }

    const failed = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      let fail = true;
      failed.platform.hooks.onPublish = async () => {
        if (fail) {
          throw reminderError(1700002, 'publish failed');
        }
      };
      const ok = await failed.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.equal(await failed.getPref('remindersEnabled', false), false);
      assert.equal(global.AppStorage.get(failed.enabledKey), false);
      assert.ok(failed.service.lastErrorText().includes('publish failed'));
      assert.equal(failed.platform.reminders.size, 0);

      fail = false;
      const retryOk = await failed.service.setEnabled(context, true);
      assert.equal(retryOk, true);
      assert.equal(await failed.getPref('remindersEnabled', false), true);
      assert.equal(global.AppStorage.get(failed.enabledKey), true);
      assert.equal(failed.platform.reminders.size, 1);
      assert.equal(failed.service.lastErrorText(), '');
    } finally {
      failed.dispose();
    }
  }],

  ['提醒：部分发布失败保留成功项并只重试缺失项', async () => {
    const env = createEnv({
      events: [defaultEvent('a', 0, 10, 0), defaultEvent('b', 0, 11, 0)]
    });
    try {
      let failedOnce = false;
      env.platform.hooks.onPublish = async () => {
        if (!failedOnce) {
          failedOnce = true;
          throw reminderError(1700002, 'temporary failure');
        }
      };
      const ok = await env.service.setEnabled(context, true);
      assert.equal(ok, true);
      assert.equal(await env.getPref('remindersEnabled', false), true);
      assert.equal(env.platform.calls.publish.length, 2);
      assert.equal(env.platform.reminders.size, 1);
      assert.ok(env.service.lastErrorText().includes('temporary failure'));
      const keptId = env.idForEvent('b');

      env.platform.hooks.onPublish = null;
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 3);
      assert.equal(env.platform.reminders.size, 2);
      assert.equal(env.idForEvent('b'), keptId);
      assert.equal(env.idForEvent('a') > 0, true);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.service.lastErrorText(), '');
    } finally {
      env.dispose();
    }
  }],

  ['提醒：取消失败保留映射，下次刷新重试指定取消', async () => {
    const env = createEnv({
      events: [defaultEvent('e0', 0, 10, 0), defaultEvent('e1', 1, 10, 0)]
    });
    try {
      await env.service.setEnabled(context, true);
      const id0 = env.idForEvent('e0');
      const id1 = env.idForEvent('e1');
      assert.ok(id0 > 0 && id1 > 0);

      let failOnce = true;
      env.platform.hooks.onCancel = async (id) => {
        if (id === id0 && failOnce) {
          failOnce = false;
          throw reminderError(1700003 + 1, 'cancel busy');
        }
      };
      env.clock.advance(24 * 60 * 60 * 1000);
      await assert.rejects(() => env.service.refreshIfEnabled(context), /cancel busy/);
      assert.ok(env.service.lastErrorText().includes('cancel busy'));
      assert.equal(env.platform.reminders.has(id0), true);
      assert.equal(env.platform.reminders.has(id1), true);
      const recordsAfterFailure = JSON.parse(await env.getPref('reminder_map', '{}')).e;
      assert.equal(recordsAfterFailure.some((item) => item.i === id0), true);

      await env.service.refreshIfEnabled(context);
      assert.equal(env.service.lastErrorText(), '');
      assert.equal(env.platform.reminders.has(id0), false);
      assert.equal(env.platform.reminders.has(id1), true);
      assert.equal(env.platform.calls.cancel.filter((id) => id === id0).length, 2);
      assert.equal(env.platform.calls.publish.length, 2);
      assert.equal(env.platform.calls.cancelAll, 0);
      const recordsAfterRetry = JSON.parse(await env.getPref('reminder_map', '{}')).e;
      assert.equal(recordsAfterRetry.some((item) => item.i === id0), false);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：关闭使用指定取消，清理失败时前台继续重试', async () => {
    const env = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      await env.service.setEnabled(context, true);
      const id = env.idForEvent('e');
      assert.ok(id > 0);

      let failOnce = true;
      env.platform.hooks.onCancel = async () => {
        if (failOnce) {
          failOnce = false;
          throw reminderError(1700003 + 1, 'cancel failed');
        }
      };
      const ok = await env.service.setEnabled(context, false);
      assert.equal(ok, false);
      assert.equal(await env.getPref('remindersEnabled', false), false);
      assert.equal(global.AppStorage.get(env.enabledKey), false);
      assert.ok(env.service.lastErrorText().includes('cancel failed'));
      assert.equal(env.platform.reminders.has(id), true);
      assert.notEqual(await env.getPref('reminder_map', ''), '');

      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.reminders.size, 0);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancelAll, 0);
      assert.equal(env.service.lastErrorText(), '');
      assert.equal(JSON.parse(await env.getPref('reminder_map', '{"e":[]}')).e.length, 0);

      await env.service.setEnabled(context, true);
      assert.equal(env.platform.reminders.size, 1);
      const secondId = Array.from(env.platform.reminders.keys())[0];
      const offOk = await env.service.setEnabled(context, false);
      assert.equal(offOk, true);
      assert.equal(env.platform.reminders.size, 0);
      assert.deepEqual(env.platform.calls.cancel.slice(-1), [secondId]);
      assert.equal(env.platform.calls.cancelAll, 0);
      assert.equal(await env.getPref('remindersEnabled', false), false);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：clearScheduled 清理失败抛错保留映射并可重试', async () => {
    const env = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      await env.service.setEnabled(context, true);
      const id = env.idForEvent('e');
      assert.ok(id > 0);

      let failOnce = true;
      env.platform.hooks.onCancel = async () => {
        if (failOnce) {
          failOnce = false;
          throw reminderError(1700003 + 1, 'clear failed');
        }
      };
      await assert.rejects(() => env.service.clearScheduled(context), /clear failed/);
      assert.ok(env.service.lastErrorText().includes('clear failed'));
      assert.equal(env.platform.reminders.has(id), true);
      assert.notEqual(await env.getPref('reminder_map', ''), '');

      await env.service.clearScheduled(context);
      assert.equal(env.platform.reminders.size, 0);
      assert.equal(JSON.parse(await env.getPref('reminder_map', '{"e":[]}')).e.length, 0);
      assert.equal(await env.getPref('reminder_ids', ''), '');
      assert.equal(env.service.lastErrorText(), '');
      assert.equal(env.platform.calls.cancelAll, 0);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：兼容旧 reminder_ids 数组，接管匹配项并取消未匹配项', async () => {
    let oldId;
    let oldRequest;
    const first = createEnv({ events: [defaultEvent('legacy', 1, 10, 0)] });
    try {
      await first.service.setEnabled(context, true);
      oldId = first.idForEvent('legacy');
      oldRequest = first.platform.reminders.get(oldId);
      assert.ok(oldId > 0 && oldRequest);
    } finally {
      first.dispose();
    }

    const staleId = 77;
    const env = createEnv({ events: [defaultEvent('legacy', 1, 10, 0)] });
    try {
      await env.putPref('remindersEnabled', true);
      await env.putPref('reminder_ids', JSON.stringify([oldId, staleId]));
      env.platform.reminders.set(oldId, oldRequest);
      env.platform.reminders.set(staleId, {
        reminderType: 1,
        dateTime: { year: 2026, month: 5, day: 5, hour: 9, minute: 0, second: 0 },
        title: '旧提醒',
        content: '旧内容',
        expiredContent: '旧提醒',
        notificationId: 12345,
        slotType: 1
      });

      await env.service.loadSetting(context);
      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 0);
      assert.equal(env.platform.calls.update.length, 0);
      assert.deepEqual(env.platform.calls.cancel, [staleId]);
      assert.equal(env.platform.reminders.has(oldId), true);
      assert.equal(env.platform.reminders.has(staleId), false);
      assert.equal(env.platform.calls.cancelAll, 0);
      const rawMap = await env.getPref('reminder_map', '');
      assert.ok(rawMap.length > 0 && rawMap.length < 8192);

      await env.service.refreshIfEnabled(context);
      assert.equal(env.platform.calls.publish.length, 0);
      assert.equal(env.platform.calls.cancel.length, 1);
      assert.equal(env.platform.calls.cancelAll, 0);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：清理只取消模块映射和旧数组记录的ID', async () => {
    const env = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      await env.service.setEnabled(context, true);
      const mappedId = env.idForEvent('e');
      assert.ok(mappedId > 0);
      env.platform.reminders.set(999, {
        reminderType: 1,
        dateTime: { year: 2026, month: 5, day: 4, hour: 12, minute: 0, second: 0 },
        title: '别的提醒',
        content: '不应被取消',
        expiredContent: '别的提醒',
        notificationId: 88888,
        slotType: 1
      });
      await env.service.clearScheduled(context);
      assert.deepEqual(env.platform.calls.cancel, [mappedId]);
      assert.equal(env.platform.reminders.has(mappedId), false);
      assert.equal(env.platform.reminders.has(999), true);
      assert.equal(env.platform.calls.cancelAll, 0);
    } finally {
      env.dispose();
    }
  }],

  ['提醒：设置或映射读取失败中止，开启异常回滚开关', async () => {
    const env = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      await env.service.setEnabled(context, true);
      const id = env.idForEvent('e');
      const original = env.prefs.preferences.getPreferences;
      let failMap = false;
      env.prefs.preferences.getPreferences = async (ctx, name) => {
        const store = await original(ctx, name);
        const originalGet = store.get.bind(store);
        store.get = async (key, fallback) => {
          if (failMap && key === 'reminder_map') {
            throw reminderError(1, 'map read failed');
          }
          return originalGet(key, fallback);
        };
        return store;
      };
      failMap = true;
      const offOk = await env.service.setEnabled(context, false);
      assert.equal(offOk, false);
      assert.equal(await env.getPref('remindersEnabled', false), true);
      assert.equal(global.AppStorage.get(env.enabledKey), true);
      assert.ok(env.service.lastErrorText().includes('map read failed'));
      assert.equal(env.platform.reminders.has(id), true);
    } finally {
      env.dispose();
    }

    const enableFail = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      const original = enableFail.prefs.preferences.getPreferences;
      enableFail.prefs.preferences.getPreferences = async (ctx, name) => {
        const store = await original(ctx, name);
        const originalGet = store.get.bind(store);
        store.get = async (key, fallback) => {
          if (key === 'reminder_map') {
            throw reminderError(1, 'map read failed');
          }
          return originalGet(key, fallback);
        };
        return store;
      };
      const ok = await enableFail.service.setEnabled(context, true);
      assert.equal(ok, false);
      assert.equal(await enableFail.getPref('remindersEnabled', true), false);
      assert.equal(global.AppStorage.get(enableFail.enabledKey), false);
      assert.ok(enableFail.service.lastErrorText().includes('map read failed'));
      assert.equal(enableFail.platform.calls.publish.length, 0);
    } finally {
      enableFail.dispose();
    }

    const settingFail = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      global.AppStorage.setOrCreate(settingFail.enabledKey, true);
      const original = settingFail.prefs.preferences.getPreferences;
      settingFail.prefs.preferences.getPreferences = async (ctx, name) => {
        const store = await original(ctx, name);
        const originalGet = store.get.bind(store);
        store.get = async (key, fallback) => {
          if (key === 'remindersEnabled') {
            throw reminderError(1, 'setting read failed');
          }
          return originalGet(key, fallback);
        };
        return store;
      };
      await assert.rejects(() => settingFail.service.refreshIfEnabled(context), /setting read failed/);
      assert.equal(global.AppStorage.get(settingFail.enabledKey), true);
      assert.ok(settingFail.service.lastErrorText().includes('setting read failed'));
    } finally {
      settingFail.dispose();
    }
  }],

  ['提醒：保存映射失败后同进程下次刷新优先落盘且不重复发布', async () => {
    const env = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      await env.putPref('remindersEnabled', true);
      await env.service.loadSetting(context);
      const original = env.prefs.preferences.getPreferences;
      let failSave = true;
      env.prefs.preferences.getPreferences = async (ctx, name) => {
        const store = await original(ctx, name);
        const originalPut = store.put.bind(store);
        store.put = async (key, value) => {
          if (failSave && key === 'reminder_map') {
            throw reminderError(1, 'map save failed');
          }
          return originalPut(key, value);
        };
        return store;
      };
      await assert.rejects(() => env.service.refresh(context), /map save failed/);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.reminders.size, 1);
      assert.ok(env.service.lastErrorText().includes('map save failed'));

      failSave = false;
      const count = await env.service.refresh(context);
      assert.equal(count, 1);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.reminders.size, 1);
      const saved = JSON.parse(await env.getPref('reminder_map', '{"e":[]}'));
      assert.equal(saved.e.length, 1);
      assert.equal(env.service.lastErrorText(), '');
    } finally {
      env.dispose();
    }
  }],

  ['提醒：无映射清理不查询系统，系统提醒列表非法时中止', async () => {
    const cleanEnv = createEnv();
    try {
      let queried = 0;
      cleanEnv.platform.reminderAgentManager.getAllValidReminders = async () => {
        queried++;
        return null;
      };
      await cleanEnv.service.clearScheduled(context);
      assert.equal(queried, 0);
    } finally {
      cleanEnv.dispose();
    }

    const env = createEnv({ events: [defaultEvent('e', 0, 10, 0)] });
    try {
      await env.service.setEnabled(context, true);
      assert.equal(env.platform.calls.publish.length, 1);
      env.platform.reminderAgentManager.getAllValidReminders = async () => 'invalid';
      await assert.rejects(() => env.service.refresh(context), /无法读取系统提醒列表/);
      assert.equal(env.platform.calls.publish.length, 1);
      assert.equal(env.platform.calls.cancel.length, 0);
      assert.equal(env.platform.reminders.size, 1);
      assert.ok(env.service.lastErrorText().includes('无法读取系统提醒列表'));
    } finally {
      env.dispose();
    }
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
