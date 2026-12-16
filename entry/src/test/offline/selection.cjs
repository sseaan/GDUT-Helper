'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const { createLoader } = require('./harness.cjs');

const RealDate = Date;
const RealSetTimeout = setTimeout;
const RealClearTimeout = clearTimeout;
const realSetImmediate = setImmediate;

function flush() {
  return new Promise((resolve) => realSetImmediate(resolve));
}

async function waitFor(predicate, message) {
  for (let i = 0; i < 100; i++) {
    await flush();
    if (predicate()) {
      return;
    }
  }
  throw new Error(message || '等待条件超时');
}

function createFakeClock(initialNow) {
  let now = initialNow;
  let nextId = 1;
  const timers = new Map();
  const scheduled = [];
  const previousDate = global.Date;
  const previousSetTimeout = global.setTimeout;
  const previousClearTimeout = global.clearTimeout;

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

  function fakeSetTimeout(callback, delay, ...args) {
    const wait = Math.max(0, Number(delay) || 0);
    const id = nextId++;
    const timer = { id, due: now + wait, wait, callback, args };
    timers.set(id, timer);
    scheduled.push({ id, wait });
    return id;
  }

  function fakeClearTimeout(id) {
    if (id && typeof id === 'object' && id.id !== undefined) {
      id = id.id;
    }
    timers.delete(id);
  }

  global.Date = FakeDate;
  global.setTimeout = fakeSetTimeout;
  global.clearTimeout = fakeClearTimeout;

  function earliest(limit) {
    let best = null;
    for (const timer of timers.values()) {
      if (limit !== undefined && timer.due > limit) {
        continue;
      }
      if (best === null || timer.due < best.due ||
        (timer.due === best.due && timer.id < best.id)) {
        best = timer;
      }
    }
    return best;
  }

  async function fire(timer, fireAt) {
    if (!timers.has(timer.id)) {
      return false;
    }
    timers.delete(timer.id);
    if (fireAt > now) {
      now = fireAt;
    }
    timer.callback(...timer.args);
    await flush();
    return true;
  }

  async function advanceTo(target) {
    await flush();
    if (target < now) {
      now = target;
      await flush();
      return;
    }
    let guard = 0;
    for (;;) {
      const next = earliest(target);
      if (next === null) {
        break;
      }
      guard++;
      if (guard > 10000) {
        throw new Error('模拟定时器推进次数过多');
      }
      await fire(next, Math.max(now, next.due));
    }
    if (target > now) {
      now = target;
    }
    await flush();
  }

  return {
    now() {
      return now;
    },
    set(value) {
      now = value;
    },
    advanceTo,
    advance(ms) {
      return advanceTo(now + ms);
    },
    /** 在当前时刻提前触发最早定时器，模拟定时器提前唤醒。 */
    async fireNextEarly() {
      await flush();
      const next = earliest();
      if (next === null) {
        return null;
      }
      await fire(next, now);
      return next;
    },
    pending() {
      return timers.size;
    },
    scheduled,
    dispose() {
      timers.clear();
      global.Date = previousDate;
      global.setTimeout = previousSetTimeout;
      global.clearTimeout = previousClearTimeout;
    }
  };
}

class FakeJxfwError extends Error {
  constructor(message, kind) {
    super(message);
    this.name = 'JxfwError';
    this.kind = kind;
  }
}

function defaultTask(overrides) {
  return {
    id: 1,
    termCode: '202601',
    startAt: 0,
    intervalMs: 300,
    priorityMode: true,
    autoRetry: true,
    syncAfter: false,
    status: 'ARMED',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function defaultQueueItem(overrides) {
  return {
    id: 1,
    taskId: 1,
    kcrwdm: 'course-1',
    name: '测试课程',
    teacher: '测试老师',
    category: '公选',
    capacity: 10,
    chosen: 1,
    position: 0,
    state: 'PENDING',
    lastMessage: '',
    attempts: 0,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function createEnv(options) {
  const opts = options || {};
  const baseNow = opts.now === undefined
    ? new RealDate(2026, 4, 4, 8, 0, 0).getTime()
    : opts.now;
  const clock = createFakeClock(baseNow);
  const previousStorage = global.AppStorage;
  const appValues = new Map();
  global.AppStorage = {
    get(key) {
      return appValues.get(key);
    },
    setOrCreate(key, value) {
      appValues.set(key, value);
    }
  };

  const calls = {
    probe: 0,
    warmCourses: 0,
    warmLessons: 0,
    submissions: [],
    statuses: [],
    queueUpdates: [],
    notifications: [],
    fullSync: [],
    getSemester: 0,
    timetableBump: 0,
    queueBump: 0,
    logs: [],
    listQueue: 0,
    getLastWindow: 0,
    screen: [],
    suspendRequests: [],
    cancelSuspend: []
  };
  const hooks = {
    onWarmCourses: null,
    onWarmLessons: null,
    onSubmit: null,
    onSetTaskStatus: null,
    onListQueue: null,
    onGetSemester: null,
    onFullSync: null,
    onGetLastWindow: null,
    onScreenChange: null,
    onRequestSuspend: null,
    onCancelSuspend: null
  };
  const queueStore = (opts.queue || [defaultQueueItem()]).map((item) => ({ ...item }));
  const semester = opts.semester === undefined
    ? { id: 'sem-1', name: '2026春' }
    : opts.semester;

  const loader = createLoader();
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkUI', {
    window: {
      async getLastWindow(context) {
        calls.getLastWindow++;
        if (hooks.onGetLastWindow) {
          await hooks.onGetLastWindow();
        }
        return {
          async setWindowKeepScreenOn(enabled) {
            calls.screen.push(enabled);
            if (hooks.onScreenChange) {
              await hooks.onScreenChange(enabled);
            }
          }
        };
      }
    }
  });
  loader.provide('@kit.BackgroundTasksKit', {
    backgroundTaskManager: {
      requestSuspendDelay(title, callback) {
        const requestId = 700 + calls.suspendRequests.length;
        const entry = { requestId, title, callback };
        calls.suspendRequests.push(entry);
        if (hooks.onRequestSuspend) {
          hooks.onRequestSuspend(entry);
        }
        return { requestId, delayTime: 180000 };
      },
      cancelSuspendDelay(requestId) {
        calls.cancelSuspend.push(requestId);
        if (hooks.onCancelSuspend) {
          hooks.onCancelSuspend(requestId);
        }
      }
    }
  });
  loader.provide('@kit.PerformanceAnalysisKit', {
    hilog: { info() {}, warn() {}, error() {} }
  });
  loader.provide('@kit.NetworkKit', {
    http: {
      RequestMethod: { GET: 'GET' },
      HttpDataType: { STRING: 'STRING' },
      createHttp() {
        return {
          async request() {
            calls.probe++;
            const serverMs = clock.now();
            return { header: { Date: new RealDate(serverMs).toUTCString() } };
          },
          destroy() {}
        };
      }
    }
  });
  loader.mock('services/jxfw/JxfwSession', {
    JxfwSession: { getCookie: () => '' }
  });
  loader.mock('domain/model/TimetableModels', {
    Semester: class Semester {}
  });
  loader.mock('data/TimetableRepository', {
    TimetableRepository: {
      async getCurrentSemester() {
        calls.getSemester++;
        if (hooks.onGetSemester) {
          await hooks.onGetSemester();
        }
        return semester;
      }
    }
  });
  loader.mock('services/jxfw/JxfwModels', {
    JxfwError: FakeJxfwError,
    JxfwErrorKind: { SESSION: 'SESSION', NETWORK: 'NETWORK' }
  });
  loader.mock('services/jxfw/JxfwClient', {
    JxfwClient: class JxfwClient {
      async fetchSelectionCourses() {
        calls.warmCourses++;
        if (hooks.onWarmCourses) {
          await hooks.onWarmCourses();
        }
        return '';
      }
      async fetchSelectionLessons(kcrwdm) {
        calls.warmLessons++;
        if (hooks.onWarmLessons) {
          await hooks.onWarmLessons(kcrwdm);
        }
        return '';
      }
      async submitSelection(kcrwdm, name) {
        const submission = { kcrwdm, name, at: Date.now() };
        calls.submissions.push(submission);
        if (hooks.onSubmit) {
          return await hooks.onSubmit(submission, calls.submissions.length);
        }
        return '1';
      }
    }
  });
  loader.mock('services/notification/LocalNotificationService', {
    LocalNotificationService: {
      async notify(context, title, message, tag) {
        calls.notifications.push({ title, message, tag });
      }
    }
  });
  loader.mock('services/sync/TimetableSyncService', {
    TimetableSyncService: {
      async fullSync(context, targetSemester) {
        calls.fullSync.push({ semester: targetSemester });
        if (hooks.onFullSync) {
          await hooks.onFullSync();
        }
      }
    }
  });
  loader.mock('state/TimetableState', {
    TimetableState: {
      bump() {
        calls.timetableBump++;
      }
    }
  });
  loader.mock('state/SelectionState', {
    SelectionState: {
      bumpQueue() {
        calls.queueBump++;
      }
    }
  });
  loader.mock('services/selection/SelectionParser', {
    SelectionParser: {
      parseSubmit(raw) {
        if (raw === '1') {
          return { outcome: 'SUCCESS', message: '选课成功', raw };
        }
        if (raw === 'FULL') {
          return { outcome: 'FULL', message: '选课人数超出', raw };
        }
        return { outcome: 'UNKNOWN', message: raw || '未知结果', raw };
      }
    }
  });
  loader.mock('services/selection/SelectionRepository', {
    SelectionRepository: {
      async setTaskStatus(context, status) {
        calls.statuses.push(status);
        if (hooks.onSetTaskStatus) {
          await hooks.onSetTaskStatus(status);
        }
      },
      async updateQueueItem(context, id, state, message, attempts) {
        calls.queueUpdates.push({ id, state, message, attempts });
        const row = queueStore.find((item) => item.id === id);
        if (row) {
          row.state = state;
          row.lastMessage = message;
          row.attempts = attempts;
        }
      },
      async listQueue() {
        calls.listQueue++;
        if (hooks.onListQueue) {
          await hooks.onListQueue(calls.listQueue);
        }
        return queueStore.map((item) => ({ ...item }));
      },
      async appendLog(context, entry) {
        calls.logs.push({ ...entry });
      }
    }
  });

  const clockModule = loader.load('services/selection/SelectionClock');
  const engineModule = loader.load('services/selection/SelectionEngine');
  const models = loader.load('services/selection/SelectionModels');

  return {
    clock,
    appValues,
    calls,
    hooks,
    queueStore,
    context: {},
    SelectionClock: clockModule.SelectionClock,
    SelectionWait: clockModule.SelectionWait,
    SelectionEngine: engineModule.SelectionEngine,
    models,
    dispose() {
      clock.dispose();
      global.AppStorage = previousStorage;
    }
  };
}

const tests = [
  ['选课时钟：末段异步等待不早发，提前唤醒复查边界且可取消清理定时器', async () => {
    await Promise.resolve();
    const env = createEnv({ now: 1000000 });
    try {
      const { SelectionClock, SelectionWait, clock } = env;
      const start = clock.now();
      const target = start + 120;
      let resolved = false;
      let resolvedAt = 0;
      const waiting = SelectionClock.sleepUntil(target).then(() => {
        resolved = true;
        resolvedAt = Date.now();
      });
      await flush();
      assert.equal(resolved, false);
      assert.ok(clock.pending() > 0);
      const early = await clock.fireNextEarly();
      assert.ok(early);
      assert.equal(resolved, false);
      await clock.advanceTo(target - 1);
      assert.equal(resolved, false);
      assert.equal(clock.now(), target - 1);
      await clock.advanceTo(target);
      await waiting;
      assert.equal(resolved, true);
      assert.equal(resolvedAt, target);
      assert.equal(clock.pending(), 0);

      const past = clock.now() - 1;
      await SelectionClock.sleepUntil(past);
      assert.equal(clock.pending(), 0);

      const wait = new SelectionWait();
      let canceledDone = false;
      const sleeping = SelectionClock.sleep(5000, wait).then(() => {
        canceledDone = true;
      });
      await flush();
      assert.equal(canceledDone, false);
      assert.equal(clock.pending(), 1);
      wait.cancel();
      wait.cancel();
      await sleeping;
      assert.equal(canceledDone, true);
      assert.equal(clock.pending(), 0);

      let canceledImmediate = false;
      await SelectionClock.sleep(10, wait).then(() => {
        canceledImmediate = true;
      });
      assert.equal(canceledImmediate, true);
      assert.equal(clock.pending(), 0);

      const wait2 = new SelectionWait();
      const cancelable = SelectionClock.sleepUntilCancelable(clock.now() + 5000, wait2);
      await flush();
      assert.equal(clock.pending(), 1);
      wait2.cancel();
      assert.equal(await cancelable, false);
      assert.equal(clock.pending(), 0);
    } finally {
      env.dispose();
    }
  }],

  ['选课时钟：长等待分段调度不轮询，超时边界准确且偏移与过期边界正确', async () => {
    await Promise.resolve();
    const env = createEnv({ now: 1500000 });
    try {
      const { SelectionClock, clock } = env;
      SelectionClock.setOffset(250);
      assert.equal(SelectionClock.serverNow(), clock.now() + 250);
      assert.equal(SelectionClock.toLocal(clock.now() + 250), clock.now());
      assert.equal(SelectionClock.isCalibrated(), true);
      assert.equal(SelectionClock.isStale(), false);

      const start = clock.now();
      let done = false;
      let doneAt = 0;
      const waiting = SelectionClock.sleepUntil(start + 5000).then(() => {
        done = true;
        doneAt = Date.now();
      });
      await clock.advanceTo(start + 4999);
      assert.equal(done, false);
      assert.ok(clock.scheduled.length <= 30,
        `分段等待调度次数过多: ${clock.scheduled.length}`);
      assert.ok(clock.scheduled.every((item) => item.wait >= 50),
        '末段等待不应退化为逐毫秒轮询');
      await clock.advanceTo(start + 5000);
      await waiting;
      assert.equal(done, true);
      assert.equal(doneAt, start + 5000);
      assert.equal(clock.pending(), 0);

      clock.set(start + 10 * 60 * 1000);
      assert.equal(SelectionClock.isStale(), false);
      clock.set(start + 10 * 60 * 1000 + 1);
      assert.equal(SelectionClock.isStale(), true);
    } finally {
      env.dispose();
    }
  }],

  ['选课引擎：按服务器时间与LEAD_MS边界发射，不提前提交', async () => {
    await Promise.resolve();
    const now = 2000000;
    const env = createEnv({ now, queue: [defaultQueueItem()] });
    try {
      const { SelectionClock, SelectionEngine, calls, clock } = env;
      const offset = 3000;
      SelectionClock.setOffset(offset);
      const targetLocal = now + 250;
      const startAt = targetLocal + offset + 120;
      const plan = {
        task: defaultTask({ startAt, intervalMs: 1, syncAfter: false }),
        queue: env.queueStore.map((item) => ({ ...item }))
      };
      SelectionEngine.start(env.context, plan);
      await waitFor(() => SelectionEngine.current().message === '即将提交…' &&
        clock.pending() > 0);
      assert.equal(SelectionEngine.isActive(), true);

      await clock.advanceTo(targetLocal - 1);
      assert.equal(calls.submissions.length, 0);
      assert.equal(SelectionEngine.current().phase, 'ARMED');
      assert.equal(SelectionEngine.isActive(), true);
      assert.equal(SelectionEngine.current().total, 1);

      await clock.advanceTo(targetLocal);
      assert.equal(calls.submissions.length, 1);
      assert.equal(calls.submissions[0].at, targetLocal);
      assert.equal(calls.submissions[0].at, startAt - offset - 120);
      await clock.advanceTo(targetLocal + 1);
      await waitFor(() => !SelectionEngine.isActive());
      assert.equal(SelectionEngine.current().phase, 'DONE');
      assert.equal(SelectionEngine.current().message, '全部课程已选上');
      assert.deepEqual(calls.screen, [true, false]);
      assert.equal(clock.pending(), 0);
    } finally {
      env.dispose();
    }
  }],

  ['选课引擎：末段异步等待期间事件循环可 stop，取消不等待定时器', async () => {
    await Promise.resolve();
    const now = 3000000;
    const env = createEnv({ now, queue: [defaultQueueItem()] });
    try {
      const { SelectionClock, SelectionEngine, calls, clock } = env;
      SelectionClock.setOffset(0);
      const targetLocal = now + 880;
      const plan = {
        task: defaultTask({ startAt: targetLocal + 120, intervalMs: 1, syncAfter: false }),
        queue: env.queueStore.map((item) => ({ ...item }))
      };
      SelectionEngine.start(env.context, plan);
      await waitFor(() => SelectionEngine.current().message === '即将提交…' &&
        clock.pending() > 0);
      await clock.advanceTo(targetLocal - 5);
      assert.equal(SelectionEngine.isActive(), true);
      assert.equal(calls.submissions.length, 0);
      assert.equal(clock.pending(), 1);
      const frozenNow = clock.now();
      assert.equal(frozenNow, targetLocal - 5);

      SelectionEngine.stop();
      await waitFor(() => !SelectionEngine.isActive());
      assert.equal(clock.now(), frozenNow);
      assert.equal(calls.submissions.length, 0);
      assert.equal(SelectionEngine.current().phase, 'STOPPED');
      assert.equal(SelectionEngine.current().message, '已手动停止');
      assert.deepEqual(calls.screen, [true, false]);
      assert.equal(clock.pending(), 0);
    } finally {
      env.dispose();
    }
  }],

  ['选课引擎：2秒收尾等待期间 stop 立即取消并跳过课表同步', async () => {
    await Promise.resolve();
    const now = 4000000;
    const env = createEnv({ now, queue: [defaultQueueItem()] });
    try {
      const { SelectionClock, SelectionEngine, calls, clock } = env;
      SelectionClock.setOffset(0);
      const plan = {
        task: defaultTask({ startAt: now + 120, intervalMs: 1, syncAfter: true }),
        queue: env.queueStore.map((item) => ({ ...item }))
      };
      SelectionEngine.start(env.context, plan);
      await clock.advanceTo(now + 500);
      await waitFor(() => SelectionEngine.current().message === '正在同步课表…' &&
        clock.pending() === 1);
      assert.equal(calls.getSemester, 0);
      assert.equal(calls.fullSync.length, 0);
      assert.equal(clock.pending(), 1);
      const stoppedAt = clock.now();
      SelectionEngine.stop();
      await waitFor(() => !SelectionEngine.isActive());
      assert.equal(clock.now(), stoppedAt);
      assert.equal(clock.pending(), 0);
      assert.equal(calls.getSemester, 0);
      assert.equal(calls.fullSync.length, 0);
      assert.equal(SelectionEngine.current().phase, 'STOPPED');
      assert.equal(SelectionEngine.current().message, '已手动停止');
      assert.deepEqual(calls.screen, [true, false]);
    } finally {
      env.dispose();
    }
  }],

  ['选课引擎：正常完成取消后台延时并释放亮屏，迟到回调不覆盖终态', async () => {
    await Promise.resolve();
    const now = 5000000;
    const env = createEnv({ now, queue: [defaultQueueItem()] });
    try {
      const { SelectionClock, SelectionEngine, calls, clock } = env;
      SelectionClock.setOffset(0);
      const plan = {
        task: defaultTask({ startAt: now + 120, intervalMs: 1, syncAfter: true }),
        queue: env.queueStore.map((item) => ({ ...item }))
      };
      SelectionEngine.start(env.context, plan);
      await clock.advanceTo(now + 1);
      await waitFor(() => SelectionEngine.current().message === '正在同步课表…' &&
        clock.pending() === 1);

      SelectionEngine.onAppBackground(env.context);
      SelectionEngine.onAppBackground(env.context);
      assert.equal(calls.suspendRequests.length, 1);
      const request = calls.suspendRequests[0];
      assert.equal(calls.cancelSuspend.length, 0);
      request.callback();
      assert.equal(SelectionEngine.current().message, '后台时限将到，回到应用可继续查看结果');

      await clock.advance(2000);
      await waitFor(() => !SelectionEngine.isActive() &&
        SelectionEngine.current().phase === 'DONE');
      assert.equal(calls.fullSync.length, 1);
      assert.equal(calls.timetableBump, 1);
      assert.equal(SelectionEngine.current().message, '全部课程已选上');
      assert.equal(SelectionEngine.current().success, 1);
      assert.deepEqual(calls.screen, [true, false]);
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);
      assert.equal(clock.pending(), 0);

      SelectionEngine.onAppForeground();
      SelectionEngine.onAppForeground();
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);

      const terminalSnapshot = JSON.stringify(SelectionEngine.current());
      const storedSnapshot = global.AppStorage.get('selectionRunSnapshot');
      request.callback();
      assert.equal(JSON.stringify(SelectionEngine.current()), terminalSnapshot);
      assert.equal(global.AppStorage.get('selectionRunSnapshot'), storedSnapshot);
      assert.equal(SelectionEngine.current().phase, 'DONE');
      assert.equal(SelectionEngine.current().message, '全部课程已选上');
    } finally {
      env.dispose();
    }
  }],

  ['选课引擎：异常 finally 释放亮屏与后台延时，迟到回调不覆盖失败终态', async () => {
    await Promise.resolve();
    const now = 6000000;
    const env = createEnv({ now, queue: [defaultQueueItem()] });
    try {
      const { SelectionClock, SelectionEngine, calls, hooks, clock } = env;
      SelectionClock.setOffset(0);
      hooks.onListQueue = async () => {
        throw new Error('仓库故障');
      };
      const plan = {
        task: defaultTask({ startAt: now + 120, intervalMs: 1, syncAfter: true }),
        queue: env.queueStore.map((item) => ({ ...item }))
      };
      SelectionEngine.start(env.context, plan);
      SelectionEngine.onAppBackground(env.context);
      assert.equal(calls.suspendRequests.length, 1);
      const request = calls.suspendRequests[0];
      await clock.advance(1);
      await waitFor(() => !SelectionEngine.isActive() &&
        SelectionEngine.current().phase === 'FAILED');
      assert.equal(SelectionEngine.current().message, '仓库故障');
      assert.equal(calls.fullSync.length, 0);
      assert.deepEqual(calls.screen, [true, false]);
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);
      assert.equal(clock.pending(), 0);
      assert.ok(calls.statuses.indexOf('STOPPED') >= 0);
      assert.ok(calls.statuses.indexOf('FAILED') >= 0);

      SelectionEngine.onAppForeground();
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);
      const terminalSnapshot = JSON.stringify(SelectionEngine.current());
      request.callback();
      assert.equal(JSON.stringify(SelectionEngine.current()), terminalSnapshot);
      assert.equal(SelectionEngine.current().phase, 'FAILED');
      assert.equal(SelectionEngine.current().message, '仓库故障');
    } finally {
      env.dispose();
    }
  }],

  ['选课引擎：后台延时申请与前台/结束统一幂等取消', async () => {
    await Promise.resolve();
    const now = 7000000;
    const env = createEnv({ now, queue: [defaultQueueItem()] });
    try {
      const { SelectionClock, SelectionEngine, calls, clock } = env;
      SelectionClock.setOffset(0);
      const plan = {
        task: defaultTask({ startAt: now + 2000, syncAfter: false }),
        queue: env.queueStore.map((item) => ({ ...item }))
      };
      SelectionEngine.start(env.context, plan);
      await waitFor(() => clock.pending() > 0 && SelectionEngine.isActive());

      SelectionEngine.onAppBackground(env.context);
      SelectionEngine.onAppBackground(env.context);
      assert.equal(calls.suspendRequests.length, 1);
      const request = calls.suspendRequests[0];
      request.callback();
      assert.equal(SelectionEngine.current().message, '后台时限将到，回到应用可继续查看结果');

      SelectionEngine.onAppForeground();
      SelectionEngine.onAppForeground();
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);

      SelectionEngine.stop();
      await waitFor(() => !SelectionEngine.isActive());
      assert.equal(SelectionEngine.current().phase, 'STOPPED');
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);
      assert.equal(clock.pending(), 0);
    } finally {
      env.dispose();
    }
  }],

  ['选课引擎：后台取消失败仍完成收敛且不重复取消', async () => {
    await Promise.resolve();
    const now = 8000000;
    const env = createEnv({ now, queue: [defaultQueueItem()] });
    try {
      const { SelectionClock, SelectionEngine, calls, hooks, clock } = env;
      SelectionClock.setOffset(0);
      hooks.onCancelSuspend = () => {
        throw new Error('后台任务已结束');
      };
      const plan = {
        task: defaultTask({ startAt: now + 120, intervalMs: 1, syncAfter: false }),
        queue: env.queueStore.map((item) => ({ ...item }))
      };
      SelectionEngine.start(env.context, plan);
      SelectionEngine.onAppBackground(env.context);
      assert.equal(calls.suspendRequests.length, 1);
      const request = calls.suspendRequests[0];
      await clock.advance(1);
      await waitFor(() => !SelectionEngine.isActive() &&
        SelectionEngine.current().phase === 'DONE');
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);
      assert.deepEqual(calls.screen, [true, false]);
      assert.equal(clock.pending(), 0);

      SelectionEngine.onAppForeground();
      assert.deepEqual(calls.cancelSuspend, [request.requestId]);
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
            timer = RealSetTimeout(() => reject(new Error(`测试超时（${timeoutMs}ms）`)), timeoutMs);
          })
        ]);
        console.log(`PASS  ${name}`);
      } catch (error) {
        failed++;
        console.log(`FAIL  ${name}`);
        console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 4).join('\n      ') : error}`);
      } finally {
        RealClearTimeout(timer);
      }
    }
    console.log(`\n${tests.length - failed} passed, ${failed} failed`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  })();
}

module.exports = { tests };
