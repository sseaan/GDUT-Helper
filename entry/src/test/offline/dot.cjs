'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const {
  createLoader,
  createPreferences,
  createUtilKit
} = require('./harness.cjs');

const TOKEN = 'dot-token-0123456789abcdef';
const OTHER_TOKEN = 'dot-token-fedcba9876543210';

function businessError(code, message) {
  const error = new Error(message);
  error.code = code;
  return error;
}

function semester(overrides) {
  return {
    id: 'sem-1',
    name: '2026-2027 第一学期',
    startDate: '2026-09-02',
    totalWeeks: 4,
    termCode: '202601',
    isCurrent: true,
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function course(id, overrides) {
  return {
    id,
    semesterId: 'sem-1',
    name: id,
    teacher: '张老师',
    room: 'A101',
    weekday: 1,
    startPeriod: 1,
    endPeriod: 2,
    weeks: [1, 2, 3, 4],
    colorKey: 0,
    content: '内部授课内容',
    note: '私有备注',
    source: 'MANUAL',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function exception(id, courseId, week, type, overrides) {
  return {
    id,
    courseId,
    week,
    type,
    newWeekday: 0,
    newStartPeriod: 0,
    newEndPeriod: 0,
    newRoom: '',
    note: '隐私例外备注',
    source: 'MANUAL',
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function event(id, startTime, overrides) {
  return {
    id,
    semesterId: 'sem-1',
    title: `高等数学 ${'考试'}`,
    startTime,
    endTime: startTime + 2 * 3600 * 1000,
    allDay: false,
    location: '教5-103',
    note: '隐私考试备注',
    category: 'EXAM',
    source: 'IMPORT',
    externalId: `ext-${id}`,
    createdAt: 1,
    updatedAt: 1,
    ...(overrides || {})
  };
}

function createAssetMock() {
  const secrets = new Map();
  const calls = { add: [], remove: [] };
  const state = { failRemoveCode: 0, failRemoveMessage: '' };
  function aliasOf(map) {
    const value = map.get('ALIAS');
    return Buffer.from(value).toString('utf8');
  }
  const asset = {
    Tag: {
      ALIAS: 'ALIAS',
      SECRET: 'SECRET',
      ACCESSIBILITY: 'ACCESSIBILITY',
      RETURN_TYPE: 'RETURN_TYPE',
      CONFLICT_RESOLUTION: 'CONFLICT_RESOLUTION'
    },
    Accessibility: { DEVICE_FIRST_UNLOCKED: 'DEVICE_FIRST_UNLOCKED' },
    ReturnType: { ALL: 'ALL' },
    ConflictResolution: { OVERWRITE: 0, THROW_ERROR: 1 },
    ErrorCode: { NOT_FOUND: 24000002, SERVICE_UNAVAILABLE: 24000001 },
    async add(attributes) {
      const alias = aliasOf(attributes);
      const resolution = attributes.get('CONFLICT_RESOLUTION');
      calls.add.push({
        alias,
        resolution,
        secret: Buffer.from(attributes.get('SECRET')).toString('utf8')
      });
      if (secrets.has(alias)) {
        if (resolution !== asset.ConflictResolution.OVERWRITE) {
          throw businessError(24000003, 'asset already exists');
        }
      }
      secrets.set(alias, Buffer.from(attributes.get('SECRET')).toString('utf8'));
      return {};
    },
    async query(query) {
      const alias = aliasOf(query);
      if (!secrets.has(alias)) {
        return [];
      }
      const result = new Map();
      result.set('SECRET', new Uint8Array(Buffer.from(secrets.get(alias), 'utf8')));
      return [result];
    },
    async remove(query) {
      const alias = aliasOf(query);
      calls.remove.push(alias);
      if (state.failRemoveCode !== 0) {
        throw businessError(state.failRemoveCode, state.failRemoveMessage || 'remove failed');
      }
      if (!secrets.has(alias)) {
        throw businessError(24000002, 'asset not found');
      }
      secrets.delete(alias);
      return {};
    }
  };
  return { asset, secrets, calls, state };
}

function createDotEnv(data) {
  const loader = createLoader();
  const basePrefs = createPreferences();
  const assetMock = createAssetMock();
  const hooks = { onFlush: null, onPut: null };
  const preferences = {
    async getPreferences(ctx, name) {
      const store = await basePrefs.preferences.getPreferences(ctx, name);
      return {
        async get(key, fallback) {
          return store.get(key, fallback);
        },
        async put(key, value) {
          if (hooks.onPut) {
            await hooks.onPut(key, value);
          }
          return store.put(key, value);
        },
        async delete(key) {
          return store.delete(key);
        },
        async flush() {
          if (hooks.onFlush) {
            await hooks.onFlush();
          }
          return store.flush();
        }
      };
    },
    async deletePreferences(ctx, name) {
      return basePrefs.preferences.deletePreferences(ctx, name);
    }
  };
  const calls = {
    tx: 0,
    snapshot: [],
    requests: [],
    destroy: 0,
    createHttp: 0
  };
  let responseHandler = null;
  const http = {
    RequestMethod: { PUT: 'PUT', GET: 'GET' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      calls.createHttp++;
      return {
        async request(url, options) {
          calls.requests.push({ url, options });
          if (responseHandler) {
            return await responseHandler(calls.requests[calls.requests.length - 1],
              calls.requests.length);
          }
          return { responseCode: 200, result: '{"changed":true}' };
        },
        destroy() {
          calls.destroy++;
        }
      };
    }
  };
  const repoState = {
    semester: data && data.semester !== undefined ? data.semester : semester(),
    courses: data && data.courses ? data.courses : [],
    exceptions: data && data.exceptions ? data.exceptions : [],
    events: data && data.events ? data.events : [],
    readFailure: null,
    getCurrentSemesterError: null
  };
  let txCounter = 1;
  const repository = {
    async getCurrentSemester(ctx, tx) {
      calls.snapshot.push(['semester', tx]);
      if (repoState.getCurrentSemesterError) {
        throw repoState.getCurrentSemesterError;
      }
      return repoState.semester;
    },
    async listCourses(ctx, semesterId, tx) {
      calls.snapshot.push(['courses', semesterId, tx]);
      return repoState.courses.map((item) => ({ ...item, weeks: item.weeks.slice() }));
    },
    async listExceptions(ctx, semesterId, tx) {
      calls.snapshot.push(['exceptions', semesterId, tx]);
      return repoState.exceptions.map((item) => ({ ...item }));
    },
    async listEvents(ctx, semesterId, tx) {
      calls.snapshot.push(['events', semesterId, tx]);
      if (repoState.readFailure) {
        throw repoState.readFailure;
      }
      return repoState.events.map((item) => ({ ...item }));
    }
  };
  const database = {
    async transaction(context, work) {
      calls.tx++;
      const tx = { id: txCounter++ };
      return await work(tx);
    }
  };
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', createUtilKit());
  loader.provide('@kit.ArkData', {
    preferences,
    relationalStore: { RdbPredicates: class RdbPredicates {} }
  });
  loader.provide('@kit.AssetStoreKit', { asset: assetMock.asset });
  loader.provide('@kit.NetworkKit', { http });
  loader.mock('data/Database', { Database: database });
  loader.mock('data/TimetableRepository', { TimetableRepository: repository });
  const { DotSyncService } = loader.load('services/dot/DotSyncService');
  return {
    loader,
    service: DotSyncService,
    prefs: basePrefs,
    secrets: assetMock.secrets,
    assetCalls: assetMock.calls,
    assetState: assetMock.state,
    hooks,
    calls,
    repoState,
    http,
    setResponseHandler(handler) {
      responseHandler = handler;
    }
  };
}

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function storedPreferenceText(env) {
  let text = '';
  for (const values of env.prefs.stores.values()) {
    for (const value of values.values()) {
      text += `${value}\n`;
    }
  }
  return text;
}

function storedCredential(env) {
  const values = Array.from(env.secrets.values());
  assert.equal(values.length, 1);
  return JSON.parse(values[0]);
}

async function expectRejectedUpload(data, label) {
  const env = createDotEnv(data);
  const ctx = {};
  await env.service.save(ctx, true, 'https://dot.example.com', TOKEN);
  await env.service.refreshIfEnabled(ctx);
  const settings = await env.service.load(ctx);
  assert.ok(settings.lastError.length > 0, `${label}: 应记录失败`);
  await assert.rejects(() => env.service.push(ctx), /[\u4e00-\u9fff]/, `${label}: 应拒绝上传`);
  assert.equal(env.calls.requests.length, 0, `${label}: 不应发送请求`);
}

const tests = [
  ['Dot：设置校验、令牌与地址同存 Asset Store、禁用与清除', async () => {
    const env = createDotEnv({});
    const ctx = {};
    assert.deepEqual(await env.service.load(ctx), {
      enabled: false,
      baseUrl: '',
      hasToken: false,
      lastSuccess: 0,
      lastError: ''
    });

    const badUrls = [
      'http://dot.example.com',
      'https://user:pass@dot.example.com',
      'https://dot.example.com/api?x=1',
      'https://dot.example.com/api#frag',
      'ftp://dot.example.com',
      'https://'
    ];
    for (const url of badUrls) {
      await assert.rejects(() => env.service.save(ctx, true, url, TOKEN), /[\u4e00-\u9fff]/);
    }
    const badTokens = [
      'short',
      'dot-token-012345 6789',
      '令牌令牌令牌令牌令牌令牌令牌令牌',
      'dot-token-0123456789abc\n'
    ];
    for (const token of badTokens) {
      await assert.rejects(
        () => env.service.save(ctx, true, 'https://dot.example.com', token),
        /[\u4e00-\u9fff]/);
    }

    await env.service.save(ctx, true, ' https://dot.example.com/prefix/ ', TOKEN);
    const loaded = await env.service.load(ctx);
    assert.equal(loaded.enabled, true);
    assert.equal(loaded.baseUrl, 'https://dot.example.com/prefix');
    assert.equal(loaded.hasToken, true);
    assert.equal(loaded.lastSuccess, 0);
    assert.equal(loaded.lastError, '');
    assert.deepEqual(storedCredential(env), {
      baseUrl: 'https://dot.example.com/prefix',
      token: TOKEN
    });
    assert.equal(storedPreferenceText(env).includes(TOKEN), false);
    assert.equal(storedPreferenceText(env).includes('tokenUrl'), false);

    await env.service.save(ctx, true, 'https://dot.example.com/prefix/', OTHER_TOKEN);
    assert.deepEqual(storedCredential(env), {
      baseUrl: 'https://dot.example.com/prefix',
      token: OTHER_TOKEN
    });
    assert.equal(env.assetCalls.add[env.assetCalls.add.length - 1].resolution, 0);

    await env.service.save(ctx, false, 'https://dot.example.com/prefix', '');
    const disabled = await env.service.load(ctx);
    assert.equal(disabled.enabled, false);
    assert.equal(disabled.baseUrl, 'https://dot.example.com/prefix');
    assert.equal(disabled.hasToken, true);
    assert.deepEqual(storedCredential(env), {
      baseUrl: 'https://dot.example.com/prefix',
      token: OTHER_TOKEN
    });
    await assert.rejects(() => env.service.push(ctx), /请先开启外部推送/);
    assert.equal(env.calls.requests.length, 0);

    await env.service.save(ctx, true, 'https://dot.example.com/prefix', '');
    assert.equal((await env.service.load(ctx)).hasToken, true);

    await assert.rejects(
      () => env.service.save(ctx, true, 'https://other.example.com/prefix', ''),
      /[\u4e00-\u9fff]/);
    assert.equal((await env.service.load(ctx)).baseUrl, 'https://dot.example.com/prefix');
    assert.equal(storedCredential(env).token, OTHER_TOKEN);

    await env.service.save(ctx, false, 'https://other.example.com/prefix', '');
    const changed = await env.service.load(ctx);
    assert.equal(changed.enabled, false);
    assert.equal(changed.baseUrl, 'https://other.example.com/prefix');
    assert.equal(changed.hasToken, false);
    assert.equal(env.secrets.size, 0);

    await assert.doesNotReject(() => env.service.save(ctx, false, 'not-a-url', 'short'));
    await assert.doesNotReject(() => env.service.clear(ctx));
    assert.deepEqual(await env.service.load(ctx), {
      enabled: false,
      baseUrl: '',
      hasToken: false,
      lastSuccess: 0,
      lastError: ''
    });
    assert.equal(env.secrets.size, 0);
    assert.equal(env.hooks.onFlush, null);
  }],

  ['Dot：本地 HTTP 白名单允许并走保存、自动与手动真实上传', async () => {
    const allowed = [
      ['http://localhost', 'http://localhost'],
      ['http://localhost:8787/', 'http://localhost:8787'],
      ['http://127.0.0.1:8787/api/', 'http://127.0.0.1:8787/api'],
      ['HTTP://127.4.5.6:8787', 'http://127.4.5.6:8787'],
      ['http://[::1]:8787/prefix', 'http://[::1]:8787/prefix'],
      ['http://10.144.144.25:8787', 'http://10.144.144.25:8787'],
      ['http://10.0.0.2', 'http://10.0.0.2'],
      ['http://172.16.0.1:8787', 'http://172.16.0.1:8787'],
      ['http://172.31.255.254', 'http://172.31.255.254'],
      ['http://192.168.1.20:8787/dot/', 'http://192.168.1.20:8787/dot'],
      ['https://dot.example.com/', 'https://dot.example.com']
    ];
    for (const [input, normalized] of allowed) {
      const env = createDotEnv({
        courses: [course('c1')],
        events: []
      });
      const ctx = {};
      await env.service.save(ctx, true, input, TOKEN);
      const loaded = await env.service.load(ctx);
      assert.equal(loaded.enabled, true, `${input}: 应启用`);
      assert.equal(loaded.baseUrl, normalized, `${input}: 规范化地址`);
      assert.equal(loaded.hasToken, true, `${input}: 应绑定令牌`);
      assert.deepEqual(storedCredential(env), {
        baseUrl: normalized,
        token: TOKEN
      }, `${input}: 凭据地址`);

      await env.service.refreshIfEnabled(ctx);
      assert.equal(env.calls.requests.length, 1, `${input}: 自动上传`);
      const autoRequest = env.calls.requests[0];
      assert.equal(autoRequest.url, `${normalized}/v1/timetable`, input);
      assert.equal(autoRequest.options.method, 'PUT', input);
      assert.equal(autoRequest.options.header.Authorization, `Bearer ${TOKEN}`, input);
      assert.equal(autoRequest.options.header['Content-Type'], 'application/json', input);
      assert.equal(autoRequest.options.maxRedirects, 0, input);
      const settings = await env.service.load(ctx);
      assert.ok(settings.lastSuccess > 0, `${input}: 应记录成功`);
      assert.equal(settings.lastError, '', `${input}: 不应记录失败`);

      await env.service.refreshIfEnabled(ctx);
      assert.equal(env.calls.requests.length, 1, `${input}: 自动上传去重`);

      await env.service.push(ctx);
      assert.equal(env.calls.requests.length, 2, `${input}: 手动强制上传`);
      assert.equal(env.calls.requests[1].url, `${normalized}/v1/timetable`, input);
    }
  }],

  ['Dot：公网 HTTP、主机名/凭据/端口/拼接绕过均拒绝且不上传', async () => {
    const rejected = [
      'http://dot.example.com',
      'http://localhost.evil.com',
      'http://localhost.evil.com:8787/path',
      'http://localhost@evil.com',
      'http://localhost:8787@evil.com',
      'http://user:pass@localhost',
      'http://127.0.0.1.evil.com',
      'http://127.0.0.1@evil.com',
      'http://127.0.0.1%2eevil.com',
      'http://[::1]@evil.com',
      'http://[::1].evil.com',
      'http://localhost./',
      'http://127.1',
      'http://0177.0.0.1',
      'http://0x7f000001',
      'http://2130706433',
      'http://0.0.0.0',
      'http://8.8.8.8',
      'http://11.0.0.1',
      'http://172.15.255.255',
      'http://172.32.0.1',
      'http://192.169.1.1',
      'http://169.254.1.1',
      'http://100.64.0.1',
      'http://198.18.0.1',
      'http://[2001:4860:4860::8888]',
      'http://[::ffff:127.0.0.1]',
      'http://[::2]',
      'http://localhost:0',
      'http://localhost:65536',
      'http://localhost:abc',
      'http://localhost:',
      'http://localhost:80:80',
      'http://localhost/api?x=1',
      'http://localhost/api#frag',
      'http://localhost\\@evil.com',
      'http://localhost/\tpath',
      'http://',
      'http:///api',
      'ftp://localhost',
      'https://user:pass@localhost',
      'https://dot.example.com:0',
      'https://dot.example.com?x=1',
      'https://dot.example.com#frag',
      'https://dot.example.com:443:80'
    ];
    for (const url of rejected) {
      const env = createDotEnv({
        courses: [course('c1')],
        events: []
      });
      const ctx = {};
      await assert.rejects(
        () => env.service.save(ctx, true, url, TOKEN),
        /[\u4e00-\u9fff]/,
        `应拒绝保存：${url}`);
      const settings = await env.service.load(ctx);
      assert.equal(settings.enabled, false, `${url}: 不应启用`);
      assert.equal(settings.hasToken, false, `${url}: 不应保存令牌`);
      assert.equal(env.secrets.size, 0, `${url}: 不应写入 Asset Store`);
      await env.service.refreshIfEnabled(ctx);
      await assert.rejects(() => env.service.push(ctx), /[\u4e00-\u9fff]/, url);
      assert.equal(env.calls.requests.length, 0, `${url}: 不应发送请求`);
    }

    const tampered = createDotEnv({
      courses: [course('c1')],
      events: []
    });
    const ctx = {};
    tampered.prefs.stores.set('dot_sync_settings', new Map([
      ['enabled', true],
      ['baseUrl', 'http://dot.example.com'],
      ['lastSuccess', 0],
      ['lastError', ''],
      ['lastHash', '']
    ]));
    tampered.secrets.set('gdut_helper_dot_token', JSON.stringify({
      baseUrl: 'http://dot.example.com',
      token: TOKEN
    }));
    await tampered.service.refreshIfEnabled(ctx);
    assert.equal(tampered.calls.requests.length, 0, '篡改的公网 HTTP 配置不应自动上传');
    assert.ok((await tampered.service.load(ctx)).lastError.length > 0);
    await assert.rejects(() => tampered.service.push(ctx), /[\u4e00-\u9fff]/);
    assert.equal(tampered.calls.requests.length, 0, '篡改的公网 HTTP 配置不应手动上传');
  }],

  ['Dot：写偏好失败时恢复旧凭据，地址与令牌不串用', async () => {
    const env = createDotEnv({
      courses: [course('c1')],
      events: []
    });
    const ctx = {};
    await env.service.save(ctx, true, 'https://a.example.com', TOKEN);
    let failFlush = true;
    env.hooks.onFlush = async () => {
      if (failFlush) {
        failFlush = false;
        throw businessError(15500003, 'flush failed');
      }
    };
    await assert.rejects(
      () => env.service.save(ctx, true, 'https://b.example.com', OTHER_TOKEN),
      /[\u4e00-\u9fff]/);
    assert.equal((await env.service.load(ctx)).baseUrl, 'https://a.example.com');
    assert.equal((await env.service.load(ctx)).hasToken, true);
    assert.deepEqual(storedCredential(env), {
      baseUrl: 'https://a.example.com',
      token: TOKEN
    });
    env.hooks.onFlush = null;
    await env.service.refreshIfEnabled(ctx);
    assert.equal(env.calls.requests.length, 1);
    assert.equal(env.calls.requests[0].url, 'https://a.example.com/v1/timetable');
    assert.equal(env.calls.requests[0].options.header.Authorization, `Bearer ${TOKEN}`);
  }],

  ['Dot：清除令牌遇到非 NOT_FOUND 错误需要上抛，缺失令牌可正常清除', async () => {
    const env = createDotEnv({});
    const ctx = {};
    await env.service.save(ctx, true, 'https://dot.example.com', TOKEN);
    env.assetState.failRemoveCode = 24000001;
    env.assetState.failRemoveMessage = 'service unavailable';
    await assert.rejects(() => env.service.clear(ctx), /[\u4e00-\u9fff]/);
    assert.equal((await env.service.load(ctx)).hasToken, true);
    env.assetState.failRemoveCode = 0;
    await env.service.clear(ctx);
    assert.equal(env.secrets.size, 0);
    await assert.doesNotReject(() => env.service.clear(ctx));
  }],

  ['Dot：事务快照、周例外、仅 EXAM、去备注与确定性 PUT 协议', async () => {
    const examStart = Date.UTC(2026, 10, 27, 14, 0);
    const courses = [
      course('c1', { name: '高等数学（1）', source: 'IMPORT', weeks: [1, 2, 3, 4] }),
      course('c2', {
        name: '大学物理', weekday: 2, startPeriod: 3, endPeriod: 4,
        room: 'B202', weeks: [1, 3], source: 'MANUAL'
      })
    ];
    const exceptions = [
      exception('e-cancel', 'c1', 2, 'CANCEL'),
      exception('e-reschedule', 'c1', 3, 'RESCHEDULE', {
        newWeekday: 4, newStartPeriod: 5, newEndPeriod: 6, newRoom: 'C303'
      }),
      exception('e-makeup', 'c2', 4, 'RESCHEDULE', {
        newWeekday: 6, newStartPeriod: 7, newEndPeriod: 8, newRoom: 'D404'
      })
    ];
    const events = [
      event('exam-1', examStart),
      event('general-1', examStart + 1000, { category: 'GENERAL', title: '普通日程' }),
      event('exam-2', examStart + 86400000, {
        title: '数据结构 考试', location: '工1-413', note: '私密备注'
      })
    ];
    const env = createDotEnv({ courses, exceptions, events });
    const ctx = {};
    await env.service.save(ctx, true, 'https://dot.example.com/api/', TOKEN);
    await env.service.refreshIfEnabled(ctx);

    assert.equal(env.calls.tx, 1);
    const txIds = new Set(env.calls.snapshot.map((entry) => entry[entry.length - 1].id));
    assert.equal(txIds.size, 1);
    assert.ok(env.calls.snapshot.some((entry) => entry[0] === 'semester'));
    assert.ok(env.calls.snapshot.some((entry) => entry[0] === 'courses'));
    assert.ok(env.calls.snapshot.some((entry) => entry[0] === 'exceptions'));
    assert.ok(env.calls.snapshot.some((entry) => entry[0] === 'events'));

    assert.equal(env.calls.requests.length, 1);
    const request = env.calls.requests[0];
    assert.equal(request.url, 'https://dot.example.com/api/v1/timetable');
    assert.equal(request.options.method, 'PUT');
    assert.equal(request.options.header.Authorization, `Bearer ${TOKEN}`);
    assert.equal(request.options.header['Content-Type'], 'application/json');
    assert.equal(request.options.maxRedirects, 0);
    assert.equal(env.calls.destroy, 1);

    const bodyText = request.options.extraData;
    assert.equal(bodyText.includes('私有备注'), false);
    assert.equal(bodyText.includes('内部授课内容'), false);
    assert.equal(bodyText.includes('隐私例外备注'), false);
    assert.equal(bodyText.includes('隐私考试备注'), false);
    assert.equal(bodyText.includes('普通日程'), false);
    const payload = JSON.parse(bodyText);
    assert.deepEqual(Object.keys(payload), [
      'term', 'term_label', 'start_date', 'total_weeks', 'lessons', 'exams'
    ]);
    assert.equal(payload.term, '202601');
    assert.equal(payload.term_label, '2026-2027 第一学期');
    assert.equal(payload.start_date, '2026-09-02');
    assert.equal(payload.total_weeks, 4);
    assert.ok(Array.isArray(payload.lessons));
    assert.ok(Array.isArray(payload.exams));

    const lessonIds = payload.lessons.map((item) => item.id);
    assert.equal(lessonIds.every((id) => typeof id === 'string' && id.length > 0), true);
    assert.equal(new Set(lessonIds).size, lessonIds.length);
    const normal = payload.lessons.find((item) => item.name === '高等数学' && item.weekday === 1);
    assert.ok(normal);
    assert.deepEqual(normal.weeks, [1, 4]);
    assert.equal(normal.start_period, 1);
    assert.equal(normal.end_period, 2);
    const rescheduled = payload.lessons.find((item) => item.weekday === 4 && item.weeks.includes(3));
    assert.ok(rescheduled);
    assert.notEqual(rescheduled.id, normal.id);
    assert.equal(rescheduled.room, 'C303');
    assert.equal(rescheduled.start_period, 5);
    assert.equal(rescheduled.end_period, 6);
    const physics = payload.lessons.find((item) => item.name === '大学物理' && item.weekday === 2);
    assert.ok(physics);
    assert.deepEqual(physics.weeks, [1, 3]);
    const makeup = payload.lessons.find((item) => item.name === '大学物理' && item.weekday === 6);
    assert.ok(makeup);
    assert.notEqual(makeup.id, physics.id);
    assert.deepEqual(makeup.weeks, [4]);
    assert.equal(makeup.room, 'D404');

    assert.equal(payload.exams.length, 2);
    const examIds = payload.exams.map((item) => item.id);
    assert.equal(examIds.every((id) => typeof id === 'string' && id.length > 0), true);
    assert.equal(new Set(examIds).size, examIds.length);
    const mathExam = payload.exams.find((item) => item.course === '高等数学');
    assert.ok(mathExam);
    assert.equal(mathExam.start, new Date(examStart).toISOString());
    assert.equal(mathExam.end, new Date(examStart + 7200000).toISOString());
    const dataExam = payload.exams.find((item) => item.course === '数据结构');
    assert.ok(dataExam);
    assert.equal(dataExam.room, '工1-413');

    const settings = await env.service.load(ctx);
    assert.ok(settings.lastSuccess > 0);
    assert.equal(settings.lastError, '');

    await env.service.refreshIfEnabled(ctx);
    assert.equal(env.calls.requests.length, 1);
    assert.equal(env.calls.tx, 2);

    await env.service.push(ctx);
    assert.equal(env.calls.requests.length, 2);

    const shuffled = createDotEnv({
      courses: courses.slice().reverse(),
      exceptions: exceptions.slice().reverse(),
      events: events.slice().reverse()
    });
    await shuffled.service.save(ctx, true, 'https://dot.example.com/api', TOKEN);
    await shuffled.service.refreshIfEnabled(ctx);
    assert.equal(shuffled.calls.requests[0].options.extraData, bodyText);
  }],

  ['Dot：无termCode推断学期、非周一开学日、空课表与考试显式上传', async () => {
    const env = createDotEnv({
      semester: semester({ termCode: '', startDate: '2027-02-23', totalWeeks: 53 }),
      courses: [],
      exceptions: [],
      events: []
    });
    const ctx = {};
    await env.service.save(ctx, true, 'https://dot.example.com', TOKEN);
    await env.service.refreshIfEnabled(ctx);
    assert.equal(env.calls.requests.length, 1);
    const payload = JSON.parse(env.calls.requests[0].options.extraData);
    assert.equal(payload.term, '202602');
    assert.equal(payload.start_date, '2027-02-23');
    assert.equal(payload.total_weeks, 53);
    assert.deepEqual(payload.lessons, []);
    assert.deepEqual(payload.exams, []);

    const fallback = createDotEnv({
      semester: semester({ termCode: '', startDate: '2027-01-04' }),
      courses: [],
      events: []
    });
    await fallback.service.save(ctx, true, 'https://dot.example.com', TOKEN);
    await fallback.service.refreshIfEnabled(ctx);
    assert.equal(JSON.parse(fallback.calls.requests[0].options.extraData).term, '202601');
  }],

  ['Dot：非法学期/周数/时间/节次/考试时间拒绝上传而非静默清空', async () => {
    const examStart = Date.UTC(2026, 10, 27, 14, 0);
    const cases = [
      ['totalWeeks=0', { semester: semester({ totalWeeks: 0 }), courses: [], events: [] }],
      ['totalWeeks=54', { semester: semester({ totalWeeks: 54 }), courses: [], events: [] }],
      ['startDate 非法', { semester: semester({ startDate: '2026-02-30' }), courses: [], events: [] }],
      ['课程周数含 0', {
        courses: [course('c1', { weeks: [0, 1] })],
        events: []
      }],
      ['课程周数含 54', {
        courses: [course('c1', { weeks: [1, 54] })],
        events: []
      }],
      ['课程周数非整数', {
        courses: [course('c1', { weeks: [1.5] })],
        events: []
      }],
      ['星期越界', {
        courses: [course('c1', { weekday: 8 })],
        events: []
      }],
      ['节次越界', {
        courses: [course('c1', { startPeriod: 0 })],
        events: []
      }],
      ['节次倒置', {
        courses: [course('c1', { startPeriod: 5, endPeriod: 3 })],
        events: []
      }],
      ['调课星期越界', {
        courses: [course('c1')],
        exceptions: [exception('e1', 'c1', 1, 'RESCHEDULE', { newWeekday: 8 })],
        events: []
      }],
      ['调课节次倒置', {
        courses: [course('c1')],
        exceptions: [exception('e1', 'c1', 1, 'RESCHEDULE', {
          newStartPeriod: 6, newEndPeriod: 4
        })],
        events: []
      }],
      ['考试结束不晚于开始', {
        courses: [],
        events: [event('exam-1', examStart, { endTime: examStart })]
      }],
      ['考试时间非有限值', {
        courses: [],
        events: [event('exam-1', examStart, { endTime: Number.NaN })]
      }]
    ];
    for (const [label, data] of cases) {
      await expectRejectedUpload(data, label);
    }
  }],

  ['Dot：无当前学期或读失败不发送，手动抛中文错误且自动不抛', async () => {
    const ctx = {};
    const empty = createDotEnv({ semester: null, courses: [], events: [] });
    await empty.service.save(ctx, true, 'https://dot.example.com', TOKEN);
    await empty.service.refreshIfEnabled(ctx);
    assert.equal(empty.calls.requests.length, 0);
    assert.ok((await empty.service.load(ctx)).lastError.length > 0);
    await assert.rejects(() => empty.service.push(ctx), /[\u4e00-\u9fff]/);
    assert.equal(empty.calls.requests.length, 0);

    const broken = createDotEnv({
      courses: [course('c1')],
      events: [event('exam-1', Date.UTC(2026, 10, 27, 14, 0))]
    });
    broken.repoState.readFailure = new Error('database failed');
    await broken.service.save(ctx, true, 'https://dot.example.com', TOKEN);
    await assert.doesNotReject(() => broken.service.refreshIfEnabled(ctx));
    await assert.rejects(() => broken.service.push(ctx), /[\u4e00-\u9fff]/);
    assert.equal(broken.calls.requests.length, 0);
    assert.ok((await broken.service.load(ctx)).lastError.length > 0);
  }],

  ['Dot：重定向/HTTP错误/响应异常不跟随，失败可重试且手动强制上传', async () => {
    const env = createDotEnv({
      courses: [course('c1')],
      events: []
    });
    const ctx = {};
    await env.service.save(ctx, true, 'https://dot.example.com', TOKEN);

    let mode = 'redirect';
    env.setResponseHandler(async () => {
      if (mode === 'redirect') {
        return { responseCode: 302, result: '', header: { Location: 'https://evil.example/x' } };
      }
      if (mode === 'unauthorized') {
        return { responseCode: 401, result: '{"changed":true}' };
      }
      if (mode === 'badjson') {
        return { responseCode: 200, result: 'not-json' };
      }
      if (mode === 'missing') {
        return { responseCode: 200, result: '{"ok":true}' };
      }
      if (mode === 'network') {
        throw new Error('socket closed');
      }
      return { responseCode: 200, result: '{"changed":false}' };
    });

    for (const nextMode of ['redirect', 'unauthorized', 'badjson', 'missing', 'network']) {
      mode = nextMode;
      await assert.doesNotReject(() => env.service.refreshIfEnabled(ctx));
      const settings = await env.service.load(ctx);
      assert.ok(settings.lastError.length > 0);
      await assert.rejects(() => env.service.push(ctx), /[\u4e00-\u9fff]/);
    }
    assert.equal(env.calls.requests.every((item) => item.url === 'https://dot.example.com/v1/timetable'), true);
    assert.equal(env.calls.requests.some((item) => item.url.includes('evil')), false);

    const before = env.calls.requests.length;
    mode = 'ok';
    await env.service.refreshIfEnabled(ctx);
    assert.equal(env.calls.requests.length, before + 1);
    let settings = await env.service.load(ctx);
    assert.equal(settings.lastError, '');
    assert.ok(settings.lastSuccess > 0);
    const successAt = settings.lastSuccess;

    await env.service.refreshIfEnabled(ctx);
    assert.equal(env.calls.requests.length, before + 1);
    assert.equal((await env.service.load(ctx)).lastSuccess, successAt);

    await env.service.push(ctx);
    assert.equal(env.calls.requests.length, before + 2);

    const sizeEnv = createDotEnv({
      courses: [course('huge', { room: 'x'.repeat(2 * 1024 * 1024) })],
      events: []
    });
    await sizeEnv.service.save(ctx, true, 'https://dot.example.com', TOKEN);
    await assert.doesNotReject(() => sizeEnv.service.refreshIfEnabled(ctx));
    await assert.rejects(() => sizeEnv.service.push(ctx), /2 MiB/);
    assert.equal(sizeEnv.calls.requests.length, 0);
  }],

  ['Dot：并发自动上传合并、失败不放大为多次请求', async () => {
    const env = createDotEnv({
      courses: [course('c1')],
      events: []
    });
    const ctx = {};
    await env.service.save(ctx, true, 'https://dot.example.com', TOKEN);

    const gate = deferred();
    env.setResponseHandler(async () => {
      await gate.promise;
      return { responseCode: 200, result: '{"changed":true}' };
    });
    const p1 = env.service.refreshIfEnabled(ctx);
    const p2 = env.service.refreshIfEnabled(ctx);
    const p3 = env.service.refreshIfEnabled(ctx);
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(env.calls.requests.length, 1);
    gate.resolve();
    await Promise.all([p1, p2, p3]);
    assert.equal(env.calls.requests.length, 1);

    const failEnv = createDotEnv({
      courses: [course('c1')],
      events: []
    });
    await failEnv.service.save(ctx, true, 'https://dot.example.com', TOKEN);
    failEnv.setResponseHandler(async () => ({ responseCode: 500, result: '' }));
    await Promise.all([
      failEnv.service.refreshIfEnabled(ctx),
      failEnv.service.refreshIfEnabled(ctx)
    ]);
    assert.equal(failEnv.calls.requests.length, 1);
    await failEnv.service.refreshIfEnabled(ctx);
    assert.equal(failEnv.calls.requests.length, 2);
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
