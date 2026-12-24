'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {
  createLoader,
  createPreferences,
  createUtilKit,
  fixture
} = require('./harness.cjs');

const BASE = 'https://e.gdut.edu.cn';
const AUTH_BASE = 'https://authserver.gdut.edu.cn';
const LANDING_URL = `${BASE}/taskcenter/workflow/index`;
const START_URL = `${BASE}/infoplus/form/BKSZWCJD/start`;
const START_REFERER = `${BASE}/taskcenter/nologin/appall`;
const START_POST_URL = `${BASE}/infoplus/interface/start`;
const RENDER_URL = `${BASE}/infoplus/interface/render`;
const ENDPOINT_URL = `${BASE}/taskcenter/wall/endpoint`;
const ENDPOINT_REDIRECT = `${BASE}/taskcenter/wall/endpoint-next`;
const APPS_URL = `${BASE}/taskcenter/api/me/apps`;
const AUTH_LOGIN_URL = `${AUTH_BASE}/authserver/login?service=`
  + encodeURIComponent(`${BASE}/sso/login?redirect_uri=authorize&x_client=cas`);
const LOGIN_PAGE_WITH_SMS = '<html><head><title>统一身份认证平台</title></head><body>'
  + '<form><input id="pwdEncryptSalt" value="salt"><input name="execution" value="exec">'
  + '<label>短信验证码</label><input name="smsCode" placeholder="请输入短信验证码"></form></body></html>';
const START_REPLAY_STOPPED_TEXT =
  '成绩单申请流程会话已失效，已停止本次申请，避免重复创建草稿';

function stubBase(loader) {
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', createUtilKit());
}

function provideCrypto(loader) {
  loader.provide('@kit.CryptoArchitectureKit', {
    cryptoFramework: {
      CryptoMode: { ENCRYPT_MODE: 0 },
      createSymKeyGenerator() {
        return { async convertKey(input) { return input; } };
      },
      createCipher() {
        return {
          async init() {},
          async doFinal(input) {
            return { data: new Uint8Array(Buffer.from(input.data).reverse()) };
          }
        };
      }
    }
  });
}

function installAppStorage() {
  const previous = global.AppStorage;
  const store = new Map();
  global.AppStorage = {
    setOrCreate(key, value) {
      store.set(key, value);
    },
    get(key) {
      return store.has(key) ? store.get(key) : 0;
    }
  };
  return () => {
    if (previous === undefined) {
      delete global.AppStorage;
    } else {
      global.AppStorage = previous;
    }
  };
}

function renderUrlFor(id, query = '') {
  return `${BASE}/infoplus/form/${id}/render${query}`;
}

function isFormRenderUrl(url) {
  return /^https:\/\/e\.gdut\.edu\.cn\/infoplus\/form\/[1-9][0-9]*\/render(?:\?[^\s#\\]*)?$/.test(url);
}

function idFromRenderUrl(url) {
  const match = /^https:\/\/e\.gdut\.edu\.cn\/infoplus\/form\/([1-9][0-9]*)\/render(?:\?|$)/.exec(url);
  return match === null ? '' : match[1];
}

function isStartGet(url) {
  return url === START_URL;
}

function isStartPost(url) {
  return url === START_POST_URL;
}

function assertNoStartCalls(env) {
  assert.equal(env.calls.some((call) => isStartGet(call.url) || isStartPost(call.url)), false,
    '不得访问成绩单启动入口');
}

function cookieNames(cookie) {
  return cookie.split(';')
    .map((part) => part.trim())
    .filter((part) => part.length > 0)
    .map((part) => part.split('=')[0].trim());
}

function transcriptShellHtml(csrf, stepId, extra = '') {
  let html = fixture('egudut-transcript-shell.sample.html');
  html = html.replace('var formStepId = 1234567;', `var formStepId = ${stepId};`);
  html = html.replace('content="sample-csrf-token"', `content="${csrf}"`);
  if (extra.length > 0) {
    html = html.replace('</body>', `${extra}</body>`);
  }
  return html;
}

function startShellHtml(csrf, release = '', extra = '') {
  return `<!DOCTYPE html>
<html>
<head>
  <meta itemprop="csrfToken" itemscope="csrfToken" content="${csrf}">
  <title>正在启动</title>
  <script>
    var errorDict = { ACCESS_DENIED: 'denied', START_DENIED: 'denied', error: 'error' };
  </script>
</head>
<body>
  <p>正在启动…</p>
  <form id="startForm" action="/infoplus/interface/start" method="post">
    <input type="hidden" id="idc" value="BKSZWCJD">
    <input type="hidden" id="release" value="${release}">
  </form>
  ${extra}
</body>
</html>`;
}

function createGradeEnv(options = {}) {
  const loader = createLoader();
  const prefs = createPreferences();
  stubBase(loader);
  loader.provide('@kit.ArkData', { preferences: prefs.preferences });
  const credentialsState = {
    value: options.credentials !== undefined ? options.credentials : null,
    loads: 0
  };
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        credentialsState.loads++;
        return credentialsState.value;
      },
      async save() {},
      async clear() {}
    }
  });

  const transcriptState = {
    calls: 0,
    rows: [],
    error: null
  };
  loader.mock('services/taskcenter/EgudutTranscriptClient', {
    EgudutTranscriptClient: {
      async fetchGrades() {
        transcriptState.calls++;
        if (transcriptState.error !== null) {
          throw transcriptState.error;
        }
        return transcriptState.rows;
      }
    }
  });

  const jxfwState = { rows: [], beforeReturn: null };
  loader.mock('services/jxfw/JxfwClient', {
    JxfwClient: class {
      async fetchGradePage() {
        if (typeof jxfwState.beforeReturn === 'function') {
          await jxfwState.beforeReturn();
        }
        return JSON.stringify({ total: jxfwState.rows.length, rows: jxfwState.rows });
      }
    }
  });

  const { GradeService } = loader.load('services/grades/GradeService');
  const { GradeMerge } = loader.load('services/grades/GradeMerge');
  const { EgudutTranscriptParser } = loader.load('services/taskcenter/EgudutTranscriptParser');
  const { JxfwGradeParser } = loader.load('services/jxfw/JxfwGradeParser');
  const { JxfwSession } = loader.load('services/jxfw/JxfwSession');
  return {
    loader,
    prefs,
    GradeService,
    GradeMerge,
    EgudutTranscriptParser,
    JxfwGradeParser,
    JxfwSession,
    credentialsState,
    transcriptState,
    jxfwState
  };
}

function createTranscriptEnv(onRequest, options = {}) {
  const loader = createLoader();
  const prefs = createPreferences();
  stubBase(loader);
  loader.provide('@kit.ArkData', { preferences: prefs.preferences });
  loader.provide('@kit.PerformanceAnalysisKit', { hilog: { info() {}, error() {} } });
  provideCrypto(loader);

  const credentialsState = {
    value: options.credentials !== undefined
      ? options.credentials
      : { username: '3124000000', password: 'test-password' },
    loads: 0
  };
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        credentialsState.loads++;
        return credentialsState.value;
      },
      async save() {},
      async clear() {}
    }
  });

  const calls = [];
  const http = {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      const client = {
        listener: null,
        on(name, callback) {
          if (name === 'headersReceive') {
            client.listener = callback;
          }
        },
        async request(url, requestOptions) {
          calls.push({
            url,
            method: requestOptions.method,
            header: requestOptions.header || {},
            body: requestOptions.extraData || '',
            options: requestOptions
          });
          const raw = await onRequest(url, requestOptions, calls);
          const response = {
            responseCode: raw.responseCode === undefined ? 200 : raw.responseCode,
            header: raw.header || {},
            cookies: raw.cookies || '',
            result: raw.result || ''
          };
          if (typeof client.listener === 'function') {
            client.listener(response.header);
          }
          if (raw.networkError) {
            throw new Error('offline network error');
          }
          return response;
        },
        destroy() {}
      };
      return client;
    }
  };
  loader.provide('@kit.NetworkKit', { http });

  const clientModule = loader.load('services/taskcenter/EgudutTranscriptClient');
  const { EgudutTranscriptClient, START_REPLAY_STOPPED_MESSAGE } = clientModule;
  const { EgudutSession } = loader.load('services/taskcenter/EgudutSession');
  const { CasLoginService } = loader.load('services/jxfw/CasLoginService');
  const { JxfwError, JxfwErrorKind } = loader.load('services/jxfw/JxfwModels');
  const { JxfwSession } = loader.load('services/jxfw/JxfwSession');
  const { EgudutTranscriptParser } = loader.load('services/taskcenter/EgudutTranscriptParser');
  return {
    loader,
    calls,
    credentialsState,
    EgudutTranscriptClient,
    START_REPLAY_STOPPED_MESSAGE,
    EgudutTranscriptParser,
    EgudutSession,
    CasLoginService,
    JxfwError,
    JxfwErrorKind,
    JxfwSession
  };
}

/**
 * Stateful mock for the verified task-center CAS OAuth chain. The task-center
 * landing task jar and the info/authorize callback jar are independent in the
 * production cookie handling; assertions verify which cookies went where.
 */
async function taskCenterLoginResponse(state, url, options) {
  if (typeof state.loginHook === 'function') {
    const hooked = await state.loginHook(url, options, state);
    if (hooked !== undefined && hooked !== null) {
      return hooked;
    }
  }
  const method = options.method;
  if (url === LANDING_URL && method === 'GET') {
    state.generation++;
    const generation = state.generation;
    return {
      responseCode: 302,
      header: {
        location: `${BASE}/infoplus/oauth2/authorize?response_type=code&client_id=BKSZWCJD&state=s${generation}`
      },
      cookies: `INGRESSCOOKIE=landing-ingress-${generation}; Path=/`,
      result: ''
    };
  }
  if (url.startsWith(`${BASE}/infoplus/oauth2/authorize?`) && method === 'GET') {
    const generation = state.generation;
    if (url.includes('response_type=code')) {
      return {
        responseCode: 302,
        header: {
          location: `${BASE}/infoplus/login?retUrl=${encodeURIComponent(ENDPOINT_URL)}&state=s${generation}`
        },
        cookies: `SESSION=authorize-temp-${generation}; Path=/infoplus\n`
          + `INGRESSCOOKIE=authorize-ingress-${generation}; Path=/`,
        result: ''
      };
    }
    // Real taskcenter callback returns to /infoplus/oauth2/authorize without
    // a second code query parameter; only the official path is required.
    return {
      responseCode: 302,
      header: { location: ENDPOINT_URL },
      cookies: `INGRESSCOOKIE=ingress-${generation}; Path=/`,
      result: ''
    };
  }
  if (url.startsWith(`${BASE}/infoplus/login?`) && method === 'GET') {
    const generation = state.generation;
    if (url.includes('code=info-code-')) {
      return {
        responseCode: 302,
        header: {
          location: `${BASE}/infoplus/oauth2/authorize?scope=openid&state=s${generation}`
        },
        cookies: `SESSION=real-${generation}; Path=/infoplus; HttpOnly`,
        result: ''
      };
    }
    return {
      responseCode: 302,
      header: {
        location: `${BASE}/sso/oauth2/authorize?scope=openid&redirect_uri=infoplus&state=s${generation}`
      },
      cookies: `SESSION=boot-temp-${generation}; Path=/infoplus\n`
        + `X_REQUEST_ID_TOKEN=req-${generation}; Path=/`,
      result: ''
    };
  }
  if (url.startsWith(`${BASE}/sso/oauth2/authorize?`) && method === 'GET') {
    const generation = state.generation;
    if (url.includes('code=oauth-code-')) {
      return {
        responseCode: 302,
        header: {
          location: `${BASE}/infoplus/login?retUrl=authorize&code=info-code-${generation}`
        },
        cookies: `UID=1001; Path=/; Domain=.gdut.edu.cn\n`
          + `LOGIN_TOKEN=login-token-${generation}; Path=/sso`,
        result: ''
      };
    }
    return {
      responseCode: 303,
      header: {
        location: `${BASE}/sso/login?x_started=true&redirect_uri=authorize&g=${generation}`
      },
      cookies: '',
      result: ''
    };
  }
  if (url.startsWith(`${BASE}/sso/login?`) && method === 'GET') {
    const generation = state.generation;
    if (url.includes('ticket=ST-')) {
      return {
        responseCode: 302,
        header: {
          location: `${BASE}/sso/oauth2/authorize?scope=openid&code=oauth-code-${generation}`
        },
        cookies: `LOGIN_TOKEN=login-token-${generation}; Path=/sso`,
        result: ''
      };
    }
    if (url.includes('x_started=true')) {
      return {
        responseCode: 303,
        header: { location: AUTH_LOGIN_URL },
        cookies: 'JSESSIONID=sso-1; Path=/sso',
        result: ''
      };
    }
  }
  if (url.startsWith(`${AUTH_BASE}/authserver/checkNeedCaptcha.htl`) && method === 'GET') {
    return { responseCode: 200, header: {}, cookies: '', result: '{"isNeed":false}' };
  }
  if (url.startsWith(`${AUTH_BASE}/authserver/login`) && method === 'GET') {
    return {
      responseCode: 200,
      header: {},
      cookies: '',
      result: '<input id="pwdEncryptSalt" value="1234567890abcdef">'
        + '<input name="execution" value="exec-1">'
    };
  }
  if (url.startsWith(`${AUTH_BASE}/authserver/login`) && method === 'POST') {
    const generation = state.generation;
    return {
      responseCode: 302,
      header: {
        location: `${BASE}/sso/login?redirect_uri=authorize&x_client=cas&ticket=ST-${generation}`
      },
      cookies: '',
      result: ''
    };
  }
  if (url === ENDPOINT_URL && method === 'GET') {
    return {
      responseCode: 302,
      header: { location: ENDPOINT_REDIRECT },
      cookies: '',
      result: ''
    };
  }
  if (url === APPS_URL && method === 'GET') {
    return {
      responseCode: 200,
      header: {},
      cookies: 'EXTRA=should-not-return; Path=/',
      result: JSON.stringify({
        errno: 0,
        ecode: 'SUCCEED',
        entities: [
          { code: 'BKSZWCJD', name: '全日制本科生中文成绩单申请' },
          { code: 'OTHER', name: '其它应用' }
        ]
      })
    };
  }
  return null;
}

function createTranscriptResponder(state, config = {}) {
  return async (url, options, calls) => {
    const method = options.method;
    if (url === START_URL && method === 'GET') {
      state.startShellCalls++;
      if (typeof config.startShell === 'function') {
        const custom = await config.startShell({
          state,
          url,
          options,
          calls,
          callIndex: state.startShellCalls
        });
        if (custom !== undefined && custom !== null) {
          return custom;
        }
      }
      return {
        responseCode: 200,
        header: {},
        cookies: '',
        result: startShellHtml(`start-csrf-${state.startShellCalls}`)
      };
    }
    if (url === START_POST_URL && method === 'POST') {
      state.startPostCalls++;
      if (typeof config.startPost === 'function') {
        const custom = await config.startPost({
          state,
          url,
          options,
          calls,
          callIndex: state.startPostCalls
        });
        if (custom !== undefined && custom !== null) {
          return custom;
        }
      }
      const renderId = String(710000 + state.generation * 100 + state.startPostCalls);
      const renderUrl = renderUrlFor(renderId);
      state.lastRenderId = renderId;
      state.lastRenderUrl = renderUrl;
      state.renderUrls.push(renderUrl);
      return {
        responseCode: 200,
        header: {},
        cookies: '',
        result: JSON.stringify({
          errno: 0,
          ecode: 'SUCCEED',
          error: 'Succeed.',
          entities: [`/infoplus/form/${renderId}/render`]
        })
      };
    }
    if (isFormRenderUrl(url) && method === 'GET') {
      state.renderGetCalls++;
      const stepId = idFromRenderUrl(url);
      if (typeof config.shell === 'function') {
        const custom = await config.shell({
          state,
          url,
          options,
          calls,
          callIndex: state.renderGetCalls,
          stepId
        });
        if (custom !== undefined && custom !== null) {
          return custom;
        }
      }
      return {
        responseCode: 200,
        header: {},
        cookies: '',
        result: transcriptShellHtml(`render-csrf-${state.renderGetCalls}`, stepId)
      };
    }
    if (url === RENDER_URL && method === 'POST') {
      state.renderPostCalls++;
      if (typeof config.post === 'function') {
        const custom = await config.post({
          state,
          url,
          options,
          calls,
          callIndex: state.renderPostCalls
        });
        if (custom !== undefined && custom !== null) {
          return custom;
        }
      }
      return {
        responseCode: 200,
        header: {},
        cookies: '',
        result: fixture('egudut-transcript.sample.json')
      };
    }
    const login = await taskCenterLoginResponse(state, url, options);
    if (login !== null) {
      return login;
    }
    throw new Error(`未预期的请求：${method} ${url}`);
  };
}

function createClientTest(config = {}) {
  const state = {
    generation: 0,
    startShellCalls: 0,
    startPostCalls: 0,
    renderGetCalls: 0,
    renderPostCalls: 0,
    lastRenderId: '',
    lastRenderUrl: '',
    renderUrls: []
  };
  if (typeof config.initState === 'function') {
    config.initState(state);
  }
  if (typeof config.loginHook === 'function') {
    state.loginHook = config.loginHook;
  }
  const responder = createTranscriptResponder(state, config);
  const env = createTranscriptEnv(responder, config);
  return { state, env };
}

async function rejection(promise) {
  let failure = null;
  try {
    await promise;
  } catch (error) {
    failure = error;
  }
  assert.ok(failure !== null, '预期请求失败');
  return failure;
}

function assertAllowedFormCookie(cookie, generation) {
  assert.ok(cookie.includes(`SESSION=real-${generation}`), cookie);
  assert.ok(cookieNames(cookie).every((name) =>
    name === 'SESSION' || name === 'INGRESSCOOKIE'), cookie);
  assert.ok(!cookie.includes('boot-temp-'), cookie);
  assert.ok(!cookie.includes('authorize-temp-'), cookie);
  assert.ok(!cookie.includes('jxfw-only-cookie'), cookie);
}

const tests = [
  ['成绩单：解析 Infoplus render JSON、壳页与学期归一化', async () => {
    const loader = createLoader();
    const { EgudutTranscriptParser } = loader.load('services/taskcenter/EgudutTranscriptParser');

    assert.equal(EgudutTranscriptParser.normalizeTerm('2026秋季'), '202601');
    assert.equal(EgudutTranscriptParser.normalizeTerm('2026春季'), '202502');
    assert.equal(EgudutTranscriptParser.normalizeTerm('2026年秋季'), '202601');
    assert.equal(EgudutTranscriptParser.normalizeTerm('2026年春季'), '202502');
    assert.equal(EgudutTranscriptParser.normalizeTerm('2025-2026学年第一学期'), '202501');
    assert.equal(EgudutTranscriptParser.normalizeTerm('2025-2026学年第二学期'), '202502');
    assert.equal(EgudutTranscriptParser.normalizeTerm('2026-2027秋季'), '202601');
    assert.equal(EgudutTranscriptParser.normalizeTerm('2026-2027春季'), '202602');
    assert.equal(EgudutTranscriptParser.normalizeTerm('202601'), '202601');
    assert.equal(EgudutTranscriptParser.normalizeTerm('自定义学期'), '自定义学期');

    const result = EgudutTranscriptParser.parseRender(fixture('egudut-transcript.sample.json'));
    assert.equal(result.errno, 0);
    assert.equal(result.ecode, 'SUCCEED');
    assert.equal(result.grades.length, 4);

    const first = result.grades[0];
    assert.equal(first.term, '202601');
    assert.equal(first.code, 'TMP0001');
    assert.equal(first.name, '专业导论');
    assert.equal(first.credit, 1);
    assert.equal(first.score, '76');
    assert.equal(first.gpa, 2.6);
    assert.equal(first.category, '专业基础课');
    assert.equal(first.examType, '正常考试');

    const spring = result.grades[1];
    assert.equal(spring.term, '202502');
    assert.equal(spring.score, '82');
    assert.equal(spring.gpa, 3.2);

    const passFail = result.grades[2];
    assert.equal(passFail.term, '202501');
    assert.equal(passFail.score, '合格');
    assert.equal(passFail.gpa, 0);
    assert.equal(passFail.examType, '正常考试');

    const csrf = EgudutTranscriptParser.parseRender(JSON.stringify({
      errno: 10091,
      ecode: 'SAFETY_PROTECTION_CSRF',
      error: 'SAFETY_PROTECTION_CSRF',
      entities: ['new-csrf-token']
    }));
    assert.equal(csrf.errno, 10091);
    assert.equal(csrf.ecode, 'SAFETY_PROTECTION_CSRF');
    assert.equal(csrf.csrfToken, 'new-csrf-token');
    assert.deepEqual(csrf.grades, []);

    const invalid = EgudutTranscriptParser.parseRender('not json');
    assert.equal(invalid.errno, -1);
    assert.equal(invalid.ecode, 'INVALID');
    assert.equal(invalid.error, '成绩单返回无法解析');
    assert.deepEqual(invalid.grades, []);

    const nullJson = EgudutTranscriptParser.parseRender('null');
    assert.equal(nullJson.errno, -1);
    assert.equal(nullJson.ecode, 'INVALID');
    assert.equal(nullJson.error, '成绩单返回无法解析');

    const parserStepId = '481516';
    const parserRenderUrl = renderUrlFor(parserStepId);
    const sampleHtml = fixture('egudut-transcript-shell.sample.html');
    const sampleUrl = renderUrlFor('1234567');
    const sample = EgudutTranscriptParser.parseFormInfo(sampleHtml, sampleUrl);
    assert.equal(sample.stepId, '1234567');
    assert.equal(sample.csrfToken, 'sample-csrf-token');
    assert.equal(sample.renderUrl, sampleUrl);
    assert.equal(EgudutTranscriptParser.parseFormInfo(sampleHtml, parserRenderUrl), null,
      'fixture 步骤与动态 URL 不一致时必须拒绝');

    const dynamicHtml = transcriptShellHtml('csrf-dynamic', parserStepId);
    const dynamic = EgudutTranscriptParser.parseFormInfo(dynamicHtml, parserRenderUrl);
    assert.equal(dynamic.stepId, parserStepId);
    assert.equal(dynamic.csrfToken, 'csrf-dynamic');
    assert.equal(dynamic.renderUrl, parserRenderUrl);

    const longId = '1234567890123456789012345678901234567890';
    const longQuoted = EgudutTranscriptParser.parseFormInfo(
      `<script>var formStepId = '${longId}';</script>` +
      '<meta content="csrf-long" itemprop="csrfToken">');
    assert.equal(longQuoted.stepId, longId);
    assert.equal(longQuoted.csrfToken, 'csrf-long');

    const longNumeric = EgudutTranscriptParser.parseFormInfo(
      '<script>window.formStepId = 246813579246813579;</script>' +
      '<meta name="csrfToken" content="csrf-name">');
    assert.equal(longNumeric.stepId, '246813579246813579');
    assert.equal(longNumeric.csrfToken, 'csrf-name');

    const hiddenInput = EgudutTranscriptParser.parseFormInfo(
      '<script>var stepId = 13579;</script>' +
      '<input type="hidden" name="csrfToken" value="csrf-hidden">');
    assert.equal(hiddenInput.stepId, '13579');
    assert.equal(hiddenInput.csrfToken, 'csrf-hidden');

    const visibleInput = EgudutTranscriptParser.parseFormInfo(
      '<script>var formStepId = 13579;</script>' +
      '<input type="text" name="csrfToken" value="visible">');
    assert.equal(visibleInput, null, '非隐藏 input 不作为校验依据');

    const zeroFallback = EgudutTranscriptParser.parseFormInfo(
      '<meta content="csrf-x" itemprop="csrfToken">' +
      '<script>var formStepId = 0;</script>',
      parserRenderUrl);
    assert.equal(zeroFallback.stepId, parserStepId);
    assert.equal(zeroFallback.csrfToken, 'csrf-x');
    assert.equal(EgudutTranscriptParser.parseFormInfo(
      '<meta content="csrf-x" itemprop="csrfToken">' +
      '<script>var formStepId = 0;</script>'), null);
    assert.equal(EgudutTranscriptParser.parseFormInfo(
      '<meta content="csrf-x" itemprop="csrfToken">' +
      '<script>var formStepId = 0;</script>',
      renderUrlFor('0')), null);

    assert.equal(EgudutTranscriptParser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<script>var formStepId = 111;</script>',
      parserRenderUrl), null, 'HTML 步骤与 URL 冲突时拒绝');
    assert.equal(EgudutTranscriptParser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      `<script>var formStepId = 111;</script>` +
      `<script>var formStepId = ${parserStepId};</script>`), null, '多个步骤声明冲突时拒绝');
    assert.equal(EgudutTranscriptParser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<meta name="csrfToken" content="csrf-y">' +
      `<script>var formStepId = ${parserStepId};</script>`), null, '多个校验值冲突时拒绝');
    assert.equal(EgudutTranscriptParser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<input type="hidden" name="csrfToken" value="csrf-y">' +
      `<script>var formStepId = ${parserStepId};</script>`), null,
    'meta 与隐藏 input 校验值冲突时拒绝');

    assert.equal(EgudutTranscriptParser.staticRenderPath(
      `<script>const ecode="ACCESS_DENIED";location.href="/infoplus/form/${parserStepId}/render";</script>`), '');
    assert.equal(EgudutTranscriptParser.staticRenderPath(
      `<meta http-equiv="refresh" content="0;url=https://evil.example.com/infoplus/form/${parserStepId}/render">`), '');
    assert.equal(EgudutTranscriptParser.staticRenderPath(
      `<script>location.href = "/infoplus/form/${parserStepId}/render";</script>`),
    `/infoplus/form/${parserStepId}/render`);

    const rejectedMessage = EgudutTranscriptParser.shellProblem(
      '<p>当前暂不能发起申请：PRIVATE-RAW-MESSAGE-901</p>');
    assert.equal(rejectedMessage, '成绩单明确业务拒绝或暂不能发起');
    assert.ok(!rejectedMessage.includes('PRIVATE-RAW-MESSAGE-901'));
    assert.equal(EgudutTranscriptParser.shellProblem('<p>您已有未完成申请，请先处理草稿</p>'),
      '成绩单已有未完成或草稿申请');
    assert.equal(EgudutTranscriptParser.shellProblem(
      `<script>var formStepId = ${parserStepId};</script>`),
    '成绩单页面缺少校验信息');
    assert.equal(EgudutTranscriptParser.shellProblem('<meta name="csrfToken" content="csrf-only">'),
      '成绩单页面缺少步骤信息');
  }],

  ['成绩单解析：parseStartForm 隐藏字段、CSRF、标记与严格拒绝', async () => {
    const loader = createLoader();
    const { EgudutTranscriptParser } = loader.load('services/taskcenter/EgudutTranscriptParser');
    const Parser = EgudutTranscriptParser;
    const base = '<html><head>'
      + '<meta itemprop="csrfToken" itemscope="csrfToken" content="start-csrf-1">'
      + '</head><body>'
      + '<input type="hidden" id="idc" value="BKSZWCJD">'
      + '<input type="hidden" id="release" value="">'
      + '<script>var start = "/infoplus/interface/start";</script>'
      + '</body></html>';
    assert.deepEqual(Parser.parseStartForm(base), {
      idc: 'BKSZWCJD',
      release: '',
      csrfToken: 'start-csrf-1'
    });

    const legalRelease = 'release_1';
    const withRelease = base.replace(
      '<input type="hidden" id="release" value="">',
      `<input type="hidden" id="release" value="${legalRelease}">`);
    assert.equal(Parser.parseStartForm(withRelease).release, legalRelease);

    const inlineAndReordered = '<html><head>'
      + '<meta content="csrf-order" itemprop="csrfToken">'
      + '</head><body>'
      + "<input id='idc' type='HIDDEN' value='BKSZWCJD'>"
      + "<input value='r2' name='release' type='hidden'>"
      + '<input value="csrf-order" type="hidden" name="csrfToken">'
      + '<p>/infoplus/interface/start</p>'
      + '</body></html>';
    assert.deepEqual(Parser.parseStartForm(inlineAndReordered), {
      idc: 'BKSZWCJD',
      release: 'r2',
      csrfToken: 'csrf-order'
    });

    const singleQuotesAndUpper = '<html><head>'
      + "<META CONTENT='csrf-upper' ITEMPROP='csrfToken'>"
      + '</head><body>'
      + '<INPUT TYPE="hidden" NAME="idc" VALUE="BKSZWCJD">'
      + '<INPUT TYPE="HIDDEN" VALUE="r3" ID="release">'
      + '<p>/infoplus/interface/start</p>'
      + '</body></html>';
    assert.deepEqual(Parser.parseStartForm(singleQuotesAndUpper), {
      idc: 'BKSZWCJD',
      release: 'r3',
      csrfToken: 'csrf-upper'
    });

    const hiddenCsrf = '<html><head></head><body>'
      + '<input type="hidden" name="idc" value="BKSZWCJD">'
      + '<input type="hidden" name="release" value="r4">'
      + '<input type="hidden" name="csrfToken" value="csrf-hidden-start">'
      + '<p>/infoplus/interface/start</p></body></html>';
    assert.equal(Parser.parseStartForm(hiddenCsrf).csrfToken, 'csrf-hidden-start');

    const sameCsrf = base.replace(
      '</head>',
      '<meta name="csrfToken" content="start-csrf-1"></head>')
      .replace(
        '</body>',
        '<input type="hidden" name="csrfToken" value="start-csrf-1"></body>');
    assert.equal(Parser.parseStartForm(sameCsrf).csrfToken, 'start-csrf-1');

    const entityEscaped = '<html><head>'
      + '<meta itemprop="csrfToken" content="csrf-entity">'
      + '</head><body>'
      + '<input type="hidden" id="idc" value="&nbsp;BKSZWCJD&nbsp;">'
      + '<input type="hidden" id="release" value="&nbsp;release_1&nbsp;">'
      + '<p>/infoplus/interface/start</p></body></html>';
    assert.deepEqual(Parser.parseStartForm(entityEscaped), {
      idc: 'BKSZWCJD',
      release: 'release_1',
      csrfToken: 'csrf-entity'
    });
    assert.equal(Parser.parseStartForm(base.replace(
      'id="release" value=""',
      'id="release" value="r&amp;1"')), null,
    '实体解码后非法的 release 必须拒绝');

    const maxRelease = 'a'.repeat(64);
    assert.equal(Parser.parseStartForm(base.replace(
      'id="release" value=""',
      `id="release" value="${maxRelease}"`)).release, maxRelease);

    const missingMarker = base.replace('/infoplus/interface/start', '/infoplus/other');
    assert.equal(Parser.parseStartForm(missingMarker), null, '缺少接口标记拒绝');
    assert.equal(Parser.parseStartForm(''), null);
    assert.equal(Parser.parseStartForm('   '), null);
    assert.equal(Parser.parseStartForm('/infoplus/interface/start'), null);

    assert.equal(Parser.parseStartForm(base.replace('value="BKSZWCJD"', 'value="OTHER"')), null,
      'idc 非 BKSZWCJD 拒绝');
    assert.equal(Parser.parseStartForm(base.replace(
      '<input type="hidden" id="idc" value="BKSZWCJD">',
      '<input type="text" id="idc" value="BKSZWCJD">')), null,
    '非 hidden idc 不参与并拒绝');
    assert.equal(Parser.parseStartForm(base.replace(
      '<input type="hidden" id="idc" value="BKSZWCJD">', '')), null,
    '缺少 idc 拒绝');

    for (const badRelease of [
      'bad release',
      'bad/release',
      'bad&release',
      'bad#release',
      'a'.repeat(65),
      '../release',
      'release!'
    ]) {
      assert.equal(Parser.parseStartForm(base.replace(
        'id="release" value=""',
        `id="release" value="${badRelease}"`)), null, badRelease);
    }

    assert.equal(Parser.parseStartForm(base.replace(
      '<meta itemprop="csrfToken" itemscope="csrfToken" content="start-csrf-1">', '')), null,
    '缺少 CSRF 拒绝');
    assert.equal(Parser.parseStartForm(base.replace(
      '<meta itemprop="csrfToken" itemscope="csrfToken" content="start-csrf-1">',
      '<meta itemprop="csrfToken" content="csrf-a">'
      + '<meta itemprop="csrfToken" content="csrf-b">')), null,
    'meta CSRF 冲突拒绝');
    assert.equal(Parser.parseStartForm(base.replace(
      '</head>',
      '<meta itemprop="csrfToken" content="csrf-other"></head>')), null,
    'meta 与隐藏 input CSRF 冲突拒绝');
    assert.equal(Parser.parseStartForm(base.replace(
      '</body>',
      '<input type="text" name="csrfToken" value="visible"></body>')).csrfToken,
    'start-csrf-1', '非隐藏 input 不作为 CSRF 依据');
  }],

  ['成绩单解析：parseStartResult 动态官方 render URL 与非法输入拒绝', async () => {
    const loader = createLoader();
    const { EgudutTranscriptParser } = loader.load('services/taskcenter/EgudutTranscriptParser');
    const Parser = EgudutTranscriptParser;

    const relative = Parser.parseStartResult(JSON.stringify({
      errno: 0,
      ecode: 'SUCCEED',
      error: 'Succeed.',
      entities: ['/infoplus/form/812345/render']
    }));
    assert.equal(relative.errno, 0);
    assert.equal(relative.ecode, 'SUCCEED');
    assert.equal(relative.error, 'Succeed.');
    assert.equal(relative.renderUrl, `${BASE}/infoplus/form/812345/render`);

    const absolute = Parser.parseStartResult(JSON.stringify({
      errno: 0,
      ecode: 'SUCCEED',
      entities: ['https://e.gdut.edu.cn/infoplus/form/823456/render']
    }));
    assert.equal(absolute.renderUrl, `${BASE}/infoplus/form/823456/render`);

    const withQuery = Parser.parseStartResult(JSON.stringify({
      errno: 0,
      ecode: 'SUCCEED',
      entities: ['/infoplus/form/834567/render?from=start&x=1']
    }));
    assert.equal(withQuery.renderUrl, `${BASE}/infoplus/form/834567/render?from=start&x=1`);

    const absoluteQuery = Parser.parseStartResult(JSON.stringify({
      errno: 0,
      ecode: 'SUCCEED',
      entities: ['https://e.gdut.edu.cn/infoplus/form/845678/render?next=1']
    }));
    assert.equal(absoluteQuery.renderUrl, `${BASE}/infoplus/form/845678/render?next=1`);

    const exceeded = Parser.parseStartResult(JSON.stringify({
      errno: 10095,
      ecode: 'INSTANCE_START_EXCEEDED',
      error: 'already started',
      entities: ['/infoplus/form/856789/render?x=1']
    }));
    assert.equal(exceeded.errno, 10095);
    assert.equal(exceeded.ecode, 'INSTANCE_START_EXCEEDED');
    assert.equal(exceeded.renderUrl, `${BASE}/infoplus/form/856789/render?x=1`);

    const nonZero = Parser.parseStartResult(JSON.stringify({
      errno: 10091,
      ecode: 'START_DENIED',
      error: 'PRIVATE-RAW-ERROR',
      entities: ['/infoplus/form/867890/render']
    }));
    assert.equal(nonZero.errno, 10091);
    assert.equal(nonZero.ecode, 'START_DENIED');
    assert.equal(nonZero.error, 'PRIVATE-RAW-ERROR');
    assert.equal(nonZero.renderUrl, `${BASE}/infoplus/form/867890/render`);

    const invalidInputs = [
      '',
      'not json PRIVATE-RAW-ERROR',
      'null',
      '[]',
      '{}',
      JSON.stringify({ errno: 0, ecode: 'SUCCEED', entities: '/infoplus/form/812345/render' }),
      JSON.stringify({ errno: 0, ecode: 'SUCCEED', entities: null }),
      JSON.stringify({ errno: 0, ecode: 'SUCCEED', entities: [] }),
      JSON.stringify({ errno: 0, ecode: 'SUCCEED', entities: [12345] }),
      JSON.stringify({ errno: 0, ecode: 'SUCCEED', entities: [{ url: '/infoplus/form/812345/render' }] }),
      JSON.stringify({ errno: 0, ecode: 'SUCCEED', entities: [['/infoplus/form/812345/render']] })
    ];
    for (const raw of invalidInputs) {
      const parsed = Parser.parseStartResult(raw);
      assert.equal(parsed.renderUrl, '', raw);
    }

    const badUrls = [
      'https://evil.example.com/infoplus/form/812345/render',
      'http://e.gdut.edu.cn/infoplus/form/812345/render',
      '//e.gdut.edu.cn/infoplus/form/812345/render',
      'https://e.gdut.edu.cn:444/infoplus/form/812345/render',
      'https://user@e.gdut.edu.cn/infoplus/form/812345/render',
      'https://e.gdut.edu.cn.evil.example.com/infoplus/form/812345/render',
      '/infoplus/form/812345/render/extra',
      '/infoplus/form/812345/render#frag',
      '/infoplus/form/812345/render?x=1#frag',
      '/infoplus/form/812345\\render',
      '/infoplus/form/812345/render?x=1\\y',
      '/infoplus/form/812345 /render',
      '/infoplus/form/812345/rend\ner',
      '/infoplus/form/0/render',
      '/infoplus/form/012/render',
      '/infoplus/form/abc/render',
      'infoplus/form/812345/render',
      '   ',
      'https://e.gdut.edu.cn/infoplus/form/812345/render?x=1#frag'
    ];
    for (const rawUrl of badUrls) {
      const parsed = Parser.parseStartResult(JSON.stringify({
        errno: 0,
        ecode: 'SUCCEED',
        error: 'PRIVATE-RAW-ERROR',
        entities: [rawUrl]
      }));
      assert.equal(parsed.renderUrl, '', rawUrl);
    }

    const whitespaceTrimmed = Parser.parseStartResult(JSON.stringify({
      errno: 0,
      ecode: 'SUCCEED',
      entities: ['  /infoplus/form/878901/render  ']
    }));
    assert.equal(whitespaceTrimmed.renderUrl, `${BASE}/infoplus/form/878901/render`);
  }],

  ['成绩单：parseFormInfo 优先拒绝明确业务拒绝页', async () => {
    const loader = createLoader();
    const { EgudutTranscriptParser } = loader.load('services/taskcenter/EgudutTranscriptParser');
    const stepId = '492617';

    const accessDenied = '<html><head><meta itemprop="csrfToken" content="csrf-x"></head><body>'
      + `<script>var formStepId = ${stepId}; var ecode="ACCESS_DENIED";</script></body></html>`;
    assert.equal(EgudutTranscriptParser.parseFormInfo(accessDenied, renderUrlFor(stepId)), null,
      'ACCESS_DENIED 页面即使含完整表单字段也不得解析');

    const stopped = '<html><body><meta name="csrfToken" content="csrf-y">'
      + `<script>var formStepId = ${stepId};</script><p>当前暂不能发起申请</p></body></html>`;
    assert.equal(EgudutTranscriptParser.parseFormInfo(stopped, renderUrlFor(stepId)), null,
      '暂不能发起申请页面即使含完整表单字段也不得解析');
  }],

  ['成绩单：合并、补全与刷新保留语义', async () => {
    const loader = createLoader();
    const { GradeMerge } = loader.load('services/grades/GradeMerge');

    const make = (over) => ({
      term: '202502', code: 'TMP0002', name: '程序设计', credit: 3,
      score: '', gpa: 0, category: '必修', studyMode: '初修', examType: '', status: '',
      ...over
    });

    const existing = [
      make({ term: '202501', code: 'TMP0915', name: '生涯规划', credit: 1, score: '85', gpa: 3.5, category: '限选', studyMode: '初修', status: '正常' }),
      make({})
    ];
    const transcript = [
      make({
        term: '202502', code: 'TMP0002', name: '程序设计', credit: 3.5, score: '82', gpa: 3.2,
        category: '专业基础课', studyMode: '', examType: '正常考试'
      }),
      make({ term: '202601', code: 'TMP9999', name: '新课程', credit: 2, score: '90', gpa: 4, category: '选修', examType: '正常考试' })
    ];
    const merged = GradeMerge.mergeTranscript(transcript, existing);
    assert.equal(merged.length, 3);
    assert.equal(merged[0].name, '生涯规划');
    assert.equal(merged[1].score, '82');
    assert.equal(merged[1].gpa, 3.2);
    assert.equal(merged[1].credit, 3.5);
    assert.equal(merged[1].category, '必修');
    assert.equal(merged[1].studyMode, '初修');
    assert.equal(merged[1].examType, '正常考试');
    assert.equal(merged[2].name, '新课程');
    assert.equal(GradeMerge.mergeTranscript([], existing), existing);

    const nameMatched = GradeMerge.mergeTranscript(
      [make({ term: '202501', code: 'NEW-CODE', name: '形势与政策', credit: 0, score: '', gpa: 0, category: '公共选修课', examType: '正常考试' })],
      [make({ code: '', name: '形势与政策', term: '202501', credit: 0.5, score: '合格', gpa: 0, category: '必修', studyMode: '初修', examType: '', status: '正常' })]);
    assert.equal(nameMatched.length, 1);
    assert.equal(nameMatched[0].score, '合格');
    assert.equal(nameMatched[0].credit, 0.5);
    assert.equal(nameMatched[0].category, '必修');
    assert.equal(nameMatched[0].studyMode, '初修');
    assert.equal(nameMatched[0].examType, '正常考试');

    const pendingExisting = make({
      term: '202601', code: 'TMP9011', name: '待补成绩课程', credit: 1,
      score: '', gpa: 0, status: '未评教', unevaluated: true
    });
    const pendingTranscript = make({
      term: '202601', code: 'TMP9011', name: '待补成绩课程', credit: 1,
      score: '76', gpa: 2.6, status: ''
    });
    const pendingMerged = GradeMerge.mergeTranscript([pendingTranscript], [pendingExisting]);
    assert.equal(pendingMerged.length, 1);
    assert.equal(pendingMerged[0].score, '76');
    assert.equal(pendingMerged[0].gpa, 2.6);
    assert.equal(pendingMerged[0].status, '');
    assert.equal(pendingMerged[0].unevaluated, false,
      '成绩单补齐单科成绩后必须清除旧未评教标记');

    const carriedPending = GradeMerge.carryOverHidden([
      make({ term: '202601', code: 'TMP9011', name: '待补成绩课程', credit: 1,
        score: '', gpa: 0, status: '未评教', unevaluated: true })
    ], [pendingMerged[0]]);
    assert.equal(carriedPending[0].score, '76');
    assert.equal(carriedPending[0].unevaluated, false);
    assert.equal(carriedPending[0].status, '');

    const fresh = [
      make({ term: '202601', code: 'TMP5799', name: '西方哲学导论', credit: 1.5, category: '公共选修课', studyMode: '选修', examType: '正常考试', status: '未出分' }),
      make({ term: '202502', code: 'TMP0801', name: '已有成绩', score: '88', gpa: 3.8, status: '正常' }),
      make({ term: '202601', code: 'TMP0000', name: '无缓存记录', score: '', gpa: 0, status: '未评教' })
    ];
    const cache = [
      make({ term: '202601', code: 'TMP5799', name: '西方哲学导论', credit: 1.5, score: '91', gpa: 4.1, category: '公共选修课', studyMode: '选修', examType: '正常考试', status: '' }),
      make({ term: '202502', code: 'TMP0801', name: '已有成绩', score: '70', gpa: 2.0, status: '正常' }),
      make({ term: '202601', code: 'TMP0009', name: '仅成绩单有', credit: 1, score: '86', gpa: 3.6 })
    ];
    const carried = GradeMerge.carryOverHidden(fresh, cache);
    assert.equal(carried.length, 3);
    assert.equal(carried[0].score, '91');
    assert.equal(carried[0].gpa, 4.1);
    assert.equal(carried[0].status, '');
    assert.equal(carried[1].score, '88');
    assert.equal(carried[1].gpa, 3.8);
    assert.equal(carried[2].status, '未评教');
    assert.equal(GradeMerge.carryOverHidden(fresh, []), fresh);
  }],

  ['成绩单：缺失签名、空/完整/缓考边界与 shouldQueryTranscript 自动手动策略', async () => {
    const env = createGradeEnv();
    const GradeMerge = env.GradeMerge;
    const GradeService = env.GradeService;
    const make = (over) => ({
      term: '202502', code: 'TMP0002', name: '程序设计', credit: 3,
      score: '', gpa: 0, category: '必修', studyMode: '初修', examType: '正常考试', status: '',
      ...over
    });

    assert.equal(GradeMerge.missingSignature([]), 'EMPTY');
    assert.equal(GradeMerge.missingSignature([
      make({ score: '88', gpa: 3.8 }),
      make({ score: '合格', gpa: 0 })
    ]), '');
    assert.equal(GradeMerge.hasMissingGrades([]), false);
    assert.equal(GradeMerge.hasMissingGrades([make({ score: '88', gpa: 3.8 })]), false);

    assert.equal(GradeMerge.isMissingGrade(make({ score: '', gpa: 0, status: '未出分' })), true);
    assert.equal(GradeMerge.isMissingGrade(make({ score: '   ', gpa: 0, status: '' })), true);
    assert.equal(GradeMerge.isMissingGrade(make({ score: '', gpa: 0, status: '缓考' })), false);
    assert.equal(GradeMerge.isMissingGrade(make({ score: '', gpa: 0, examType: '缓考' })), false);
    assert.equal(GradeMerge.isMissingGrade(make({ score: '缓考', gpa: 0 })), false);
    const deferredOnly = [make({ term: '202601', code: 'D', name: '缓考课程', score: '', status: '缓考' })];
    assert.equal(GradeMerge.missingSignature(deferredOnly), '');
    assert.equal(GradeMerge.hasMissingGrades(deferredOnly), false);

    const missingRows = [
      make({ term: '202601', code: 'B', name: '课程B', score: '', gpa: 0, status: '未出分' }),
      make({ term: '202502', code: 'A', name: '课程A', score: '', gpa: 0, status: '未评教' }),
      make({ term: '202502', code: 'C', name: '完整课程', score: '90', gpa: 4 })
    ];
    const signature = GradeMerge.missingSignature(missingRows);
    assert.equal(signature, '202502|A|课程A;202601|B|课程B', '缺失行按 term|code|name 稳定排序拼接');
    assert.equal(GradeMerge.missingSignature([missingRows[1], missingRows[2], missingRows[0]]),
      signature, '输入顺序不影响缺失签名');

    assert.equal(GradeService.hasMissingGrades([]), true, '空成绩数组按 EMPTY 视为需要补齐');
    assert.equal(GradeService.hasMissingGrades({ updatedAt: 1, grades: [] }), true);
    assert.equal(GradeService.hasMissingGrades([make({ score: '90', gpa: 4 })]), false);
    assert.equal(GradeService.hasMissingGrades(missingRows), true);
    assert.equal(GradeService.hasMissingGrades({ updatedAt: 1, grades: missingRows }), true);

    const completeCache = { updatedAt: 1, grades: [make({ score: '90', gpa: 4 })] };
    assert.equal(GradeService.shouldQueryTranscript(completeCache, false), false);
    assert.equal(GradeService.shouldQueryTranscript(completeCache, true), false,
      '教务成绩完整时无论自动或手动都绝不查询成绩单');

    const missingCache = { updatedAt: 1, grades: missingRows.slice(0, 2) };
    assert.equal(GradeService.shouldQueryTranscript(missingCache, false), true,
      '首次发现缺失应自动查询成绩单');
    assert.equal(GradeService.shouldQueryTranscript(
      { ...missingCache, transcriptCheckedKey: 'OLD' }, false), true);
    assert.equal(GradeService.shouldQueryTranscript(
      { ...missingCache, transcriptCheckedKey: signature }, false), false,
      '同一缺失状态已有检查记录时自动加载不重复创建申请');
    assert.equal(GradeService.shouldQueryTranscript(
      { ...missingCache, transcriptCheckedKey: signature }, true), true,
      '手动刷新允许重新尝试成绩单');

    const emptyCache = { updatedAt: 1, grades: [] };
    assert.equal(GradeService.shouldQueryTranscript(emptyCache, false), true);
    assert.equal(GradeService.shouldQueryTranscript(
      { ...emptyCache, transcriptCheckedKey: 'EMPTY' }, false), false);
    assert.equal(GradeService.shouldQueryTranscript(
      { ...emptyCache, transcriptCheckedKey: 'EMPTY' }, true), true);
    assert.equal(GradeService.shouldQueryTranscript(null, false), true);
    assert.equal(GradeService.shouldQueryTranscript(null, true), true);
  }],

  ['成绩单：缓存检查键保留、成功率写入与失败不覆盖旧缓存', async () => {
    const env = createGradeEnv();
    env.jxfwState.rows = [{
      xnxqdm: '202601', kcbh: 'TMP7001', kcmc: '缺失课程', xf: '2', zcj: '',
      cjjd: null, kcdlmc: '必修', xdfsmc: '初修', ksxzmc: '正常考试', cjztmc: '未出分'
    }];
    const synced = await env.GradeService.sync({});
    assert.equal(synced.transcriptCheckedKey, undefined, '旧缓存无检查键时保持兼容');
    const missingKey = env.GradeMerge.missingSignature(synced.grades);
    assert.notEqual(missingKey, '');
    assert.notEqual(missingKey, 'EMPTY');
    assert.equal(env.GradeService.hasMissingGrades(synced.grades), true);

    env.transcriptState.rows = [];
    const checked = await env.GradeService.syncTranscript({});
    assert.equal(env.transcriptState.calls, 1);
    assert.equal(checked.transcriptCheckedKey, missingKey,
      'syncTranscript 成功后按合并结果写入缺失签名');
    assert.equal(checked.transcriptCheckedKey, env.GradeMerge.missingSignature(checked.grades));

    const resynced = await env.GradeService.sync({});
    assert.equal(resynced.transcriptCheckedKey, missingKey,
      'sync 必须保留旧 transcriptCheckedKey');
    assert.equal(resynced.transcriptCheckedKey, env.GradeMerge.missingSignature(resynced.grades));

    env.transcriptState.rows = [{
      term: '202601', code: 'TMP7001', name: '缺失课程', credit: 2,
      score: '86', gpa: 3.6, category: '必修', studyMode: '',
      examType: '正常考试', status: ''
    }];
    const completed = await env.GradeService.syncTranscript({});
    assert.equal(env.transcriptState.calls, 2);
    assert.equal(completed.grades[0].score, '86');
    assert.equal(completed.transcriptCheckedKey, '', '补齐后缺失签名为空');

    const beforeFailure = await env.GradeService.loadCache({});
    assert.equal(beforeFailure.transcriptCheckedKey, '');
    env.transcriptState.error = new Error('offline transcript failure');
    await assert.rejects(env.GradeService.syncTranscript({}), /offline transcript failure/);
    assert.equal(env.transcriptState.calls, 3);
    const afterFailure = await env.GradeService.loadCache({});
    assert.deepEqual(afterFailure, beforeFailure, '失败保留旧缓存与旧检查键');
    assert.equal(afterFailure.transcriptCheckedKey, '');
    env.transcriptState.error = null;
  }],

  ['成绩单：GradeService 合并缓存、显式同步且失败保留旧缓存', async () => {
    const env = createGradeEnv();
    const parsed = env.EgudutTranscriptParser.parseRender(fixture('egudut-transcript.sample.json'));
    env.transcriptState.rows = parsed.grades;

    const first = await env.GradeService.syncTranscript({});
    assert.equal(env.transcriptState.calls, 1);
    assert.equal(first.grades.length, 4);
    assert.equal(first.transcriptGrades.length, 4);
    assert.ok(first.transcriptUpdatedAt > 0);
    assert.equal(first.transcriptCheckedKey, env.GradeMerge.missingSignature(first.grades));

    env.jxfwState.rows = [
      {
        xnxqdm: '202601', kcbh: 'TMP0004', kcmc: '隐藏课程', xf: '1.5', zcj: '',
        cjjd: null, kcdlmc: '公共选修课', kcxzmc: '必修', xdfsmc: '选修', ksxzmc: '正常考试', cjztmc: '未出分'
      },
      {
        xnxqdm: '202601', kcbh: 'TMP0005', kcmc: '教务新成绩', xf: '2', zcj: '88',
        cjjd: '3.8', kcdlmc: '专业核心课', kcxzmc: '必修', xdfsmc: '初修', ksxzmc: '正常考试', cjztmc: '正常'
      }
    ];
    const second = await env.GradeService.sync({});
    assert.equal(env.transcriptState.calls, 1, '普通 sync 不得触发成绩单查询');
    assert.equal(second.grades.length, 5);
    assert.equal(second.transcriptCheckedKey, first.transcriptCheckedKey,
      'sync 保留旧 transcriptCheckedKey');
    const hidden = second.grades.find((g) => g.code === 'TMP0004');
    assert.equal(hidden.score, '91');
    assert.equal(hidden.gpa, 4.1);
    assert.equal(hidden.status, '');
    const freshRow = second.grades.find((g) => g.code === 'TMP0005');
    assert.equal(freshRow.score, '88');
    const transcriptOnly = second.grades.find((g) => g.code === 'TMP0001');
    assert.equal(transcriptOnly.score, '76');
    assert.equal(second.transcriptGrades.length, 4);

    const keys = second.grades.map((g) => `${g.term}-${g.code}-${g.name}`);
    assert.equal(new Set(keys).size, keys.length);

    const loaded = await env.GradeService.loadCache({});
    assert.equal(env.transcriptState.calls, 1, '读取缓存不得触发成绩单查询');
    assert.equal(loaded.grades.length, 5);
    assert.equal(loaded.transcriptGrades.length, 4);

    const again = await env.GradeService.syncTranscript({});
    assert.equal(env.transcriptState.calls, 2, '每次显式同步才触发成绩单查询');
    assert.equal(again.grades.length, 5);

    const beforeFailure = await env.GradeService.loadCache({});
    env.transcriptState.error = new Error('offline transcript failure');
    await assert.rejects(env.GradeService.syncTranscript({}), /offline transcript failure/);
    assert.equal(env.transcriptState.calls, 3);
    const afterFailure = await env.GradeService.loadCache({});
    assert.deepEqual(afterFailure, beforeFailure, '成绩单查询失败不得覆盖旧缓存');
    assert.equal(afterFailure.transcriptCheckedKey, beforeFailure.transcriptCheckedKey);
    env.transcriptState.error = null;
  }],

  ['成绩单：补齐单科成绩清除未评教标记且列表键包含可变成绩', async () => {
    const env = createGradeEnv();
    env.jxfwState.rows = [{
      xnxqdm: '202601', kcbh: 'TMP9011', kcmc: '待补成绩课程', xf: '1', zcj: '',
      cjjd: null, kcdlmc: '专业基础课', kcxzmc: '必修', xdfsmc: '初修',
      ksxzmc: '正常考试', cjztmc: '未评教', wpj: '1'
    }];
    env.transcriptState.rows = [];
    const before = await env.GradeService.sync({});
    assert.equal(before.grades[0].score, '');
    assert.equal(before.grades[0].unevaluated, true);

    env.transcriptState.rows = [{
      term: '202601', code: 'TMP9011', name: '待补成绩课程', credit: 1,
      score: '76', gpa: 2.6, category: '专业基础课', studyMode: '',
      examType: '正常考试', status: ''
    }];
    const updated = await env.GradeService.syncTranscript({});
    assert.equal(updated.grades.length, 1);
    assert.equal(updated.grades[0].score, '76');
    assert.equal(updated.grades[0].gpa, 2.6);
    assert.equal(updated.grades[0].unevaluated, false);
    assert.equal(updated.grades[0].status, '');
    assert.equal(env.JxfwGradeParser.isUnevaluated(updated.grades[0]), false);

    const refreshed = await env.GradeService.sync({});
    assert.equal(refreshed.grades.length, 1);
    assert.equal(refreshed.grades[0].score, '76');
    assert.equal(refreshed.grades[0].unevaluated, false);
    assert.equal(env.JxfwGradeParser.isUnevaluated(refreshed.grades[0]), false);

    const pageSource = fs.readFileSync(
      path.resolve(__dirname, '../../main/ets/pages/grades/GradesPage.ets'), 'utf8');
    assert.ok(pageSource.includes('private gradeKey(grade: JxfwGrade): string'));
    assert.ok(pageSource.includes('(grade: JxfwGrade) => this.gradeKey(grade)'),
      '成绩列表 ForEach 键必须包含可变成绩字段以触发单科重绘');
  }],

  ['成绩单：成绩页原生标题栏刷新与自动无感成绩单兜底静态约束', async () => {
    const pageSource = fs.readFileSync(
      path.resolve(__dirname, '../../main/ets/pages/grades/GradesPage.ets'), 'utf8');
    for (const forbidden of [
      '成绩单直查',
      'confirmTranscript',
      '成绩单查询中',
      "Text('刷新')",
      "Text(this.refreshing ? '更新中…' : '刷新')",
      "Text('重试')",
      'errorCanRetryTranscript',
      'refreshTranscript'
    ]) {
      assert.equal(pageSource.includes(forbidden), false, `页面不得保留：${forbidden}`);
    }
    for (const required of [
      "titleBarAction('刷新'",
      'immersiveTitleBar',
      '.titleBar(this.titleBarOptions())',
      'GradeService.syncTranscript(this.context())',
      '暂时无法查询成绩',
      '部分课程成绩暂时无法查询'
    ]) {
      assert.ok(pageSource.includes(required), `页面必须包含：${required}`);
    }
    assert.ok(pageSource.includes('refresh(false)'), '自动加载走非手动刷新');
    assert.ok(pageSource.includes('refresh(true)'), '原生标题栏刷新走手动刷新');
    assert.ok(pageSource.includes('去教务登录'), '凭据不可用保留去教务登录入口');
  }],

  ['成绩单：loginForTaskCenterTranscript 真实 OAuth 形态、独立 task/info jar 且不泄漏临时会话', async () => {
    const state = { generation: 0 };
    const env = createTranscriptEnv(createTranscriptResponder(state, {}));

    const cookie = await env.CasLoginService.loginForTaskCenterTranscript(
      '3124000000', 'test-password');
    assert.equal(state.generation, 1);
    assert.ok(cookie.includes('SESSION=real-1'), cookie);
    assert.ok(cookie.includes('INGRESSCOOKIE=ingress-1'), cookie);
    assert.ok(cookieNames(cookie).every((name) =>
      name === 'SESSION' || name === 'INGRESSCOOKIE'), cookie);
    assert.ok(!cookie.includes('EXTRA='), cookie);
    assert.ok(!cookie.includes('landing-ingress-1'), cookie);
    assert.ok(!cookie.includes('authorize-temp-1'), cookie);
    assert.ok(!cookie.includes('authorize-ingress-1'), cookie);
    assert.ok(!cookie.includes('boot-temp-1'), cookie);
    assertNoStartCalls(env);

    assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1);
    const initialAuthorize = `${BASE}/infoplus/oauth2/authorize?response_type=code&client_id=BKSZWCJD&state=s1`;
    const callbackAuthorize = `${BASE}/infoplus/oauth2/authorize?scope=openid&state=s1`;
    assert.equal(env.calls.filter((call) => call.url === initialAuthorize).length, 1);
    assert.equal(env.calls.filter((call) =>
      call.url.startsWith(`${BASE}/infoplus/login?`) &&
      !call.url.includes('code=')).length, 1);

    const callbackLogin = env.calls.find((call) =>
      call.url.startsWith(`${BASE}/infoplus/login?`) &&
      call.url.includes('code=info-code-1'));
    assert.ok(callbackLogin, '应请求 InfoPlus 登录回调');
    assert.ok((callbackLogin.header.Cookie || '').includes('SESSION=boot-temp-1'),
      '临时 OAuth SESSION 只应发送给同域登录回调');
    assert.ok(!(callbackLogin.header.Cookie || '').includes('SESSION=authorize-temp-1'));
    assert.ok(!(callbackLogin.header.Cookie || '').includes('INGRESSCOOKIE=authorize-ingress-1'));
    const tempCalls = env.calls.filter((call) =>
      (call.header.Cookie || '').includes('boot-temp-1'));
    assert.equal(tempCalls.length, 1);
    assert.equal(tempCalls[0].url, callbackLogin.url);

    const callbackAuthorizeCall = env.calls.find((call) => call.url === callbackAuthorize);
    assert.ok(callbackAuthorizeCall, '应使用不带 second-code 的真实 authorize 回调路径');
    assert.ok(!callbackAuthorizeCall.url.includes('code='),
      '真实 taskcenter 回调 authorize URL 不带 code，仍应成功');
    assert.ok((callbackAuthorizeCall.header.Cookie || '').includes('SESSION=real-1'));
    assert.ok(!(callbackAuthorizeCall.header.Cookie || '').includes('boot-temp-1'));
    assert.ok(!(callbackAuthorizeCall.header.Cookie || '').includes('authorize-temp-1'));

    const endpointCall = env.calls.find((call) => call.url === ENDPOINT_URL);
    assert.ok(endpointCall);
    assert.equal(endpointCall.method, 'GET');
    assert.ok((endpointCall.header.Cookie || '').includes('INGRESSCOOKIE=landing-ingress-1'),
      'endpoint 使用 landing task jar 会话');
    assert.ok(!(endpointCall.header.Cookie || '').includes('SESSION=real-1'),
      'task jar 不得混入 info/authorize SESSION');
    assert.ok(!env.calls.some((call) => call.url === ENDPOINT_REDIRECT),
      'endpoint 302 不跟随');
    assert.ok(!env.calls.some((call) => call.url === `${BASE}/taskcenter/wall/apps`));

    const appsCall = env.calls.find((call) => call.url === APPS_URL);
    assert.ok(appsCall);
    assert.equal(appsCall.method, 'GET');
    assert.ok((appsCall.header.Cookie || '').includes('INGRESSCOOKIE=landing-ingress-1'));
    assert.ok(!(appsCall.header.Cookie || '').includes('SESSION=real-1'));
    assert.ok(env.calls.every((call) => call.options.maxRedirects === 0));
    assert.ok(env.calls.every((call) =>
      call.url.startsWith(BASE) || call.url.startsWith(AUTH_BASE)));
  }],

  ['成绩单：loginForTaskCenterTranscript 合并认证后的 SESSION 与 callback INGRESSCOOKIE', async () => {
    const state = { generation: 0 };
    const env = createTranscriptEnv(createTranscriptResponder(state, {}));
    const cookie = await env.CasLoginService.loginForTaskCenterTranscript(
      '3124000000', 'test-password');
    assert.ok(cookie.includes('SESSION=real-1'), cookie);
    assert.ok(cookie.includes('INGRESSCOOKIE=ingress-1'),
      `应合并 callback authorize 返回的 INGRESSCOOKIE，实际：${cookie}`);
    assert.ok(!cookie.includes('INGRESSCOOKIE=landing-ingress-1'),
      '不得混入 task jar 的 landing INGRESSCOOKIE');
    assert.ok(!cookie.includes('INGRESSCOOKIE=authorize-ingress-1'),
      'info jar 中的旧/临时 INGRESSCOOKIE 必须被替换');
    assert.ok(cookieNames(cookie).every((name) =>
      name === 'SESSION' || name === 'INGRESSCOOKIE'), cookie);
    assert.ok(!cookie.includes('EXTRA='), cookie);
    assert.ok(!cookie.includes('boot-temp-'), cookie);
  }],

  ['成绩单：loginForTaskCenterTranscript 无 callback INGRESSCOOKIE 时不回退混入 task cookie', async () => {
    const state = { generation: 0 };
    state.loginHook = (url, options) => {
      if (url === `${BASE}/infoplus/oauth2/authorize?scope=openid&state=s1`) {
        return {
          responseCode: 302,
          header: { location: ENDPOINT_URL },
          cookies: '',
          result: ''
        };
      }
      return undefined;
    };
    const env = createTranscriptEnv(createTranscriptResponder(state, {}));
    const cookie = await env.CasLoginService.loginForTaskCenterTranscript(
      '3124000000', 'test-password');
    assert.equal(cookie, 'SESSION=real-1',
      `info jar 无 INGRESS 时只返回 SESSION，不回退 landing/authorize 临时 cookie，实际：${cookie}`);
    assert.ok(cookieNames(cookie).every((name) =>
      name === 'SESSION' || name === 'INGRESSCOOKIE'), cookie);
    assert.ok(!cookie.includes('EXTRA='), cookie);
    assert.ok(!cookie.includes('boot-temp-'), cookie);
    assert.ok(!cookie.includes('landing-ingress-1'), cookie);
    assert.ok(!cookie.includes('authorize-ingress-1'), cookie);

    const endpointCall = env.calls.find((call) => call.url === ENDPOINT_URL);
    assert.ok((endpointCall.header.Cookie || '').includes('INGRESSCOOKIE=landing-ingress-1'));
    assert.ok(!(endpointCall.header.Cookie || '').includes('SESSION=real-1'));
  }],

  ['成绩单：loginForTaskCenterTranscript 入口/授权/回调/端点/应用目录失败均失败关闭', async () => {
    const scenarios = [];
    const unexpectedTargets = [
      ['external', 'https://evil.example.com/infoplus/oauth2/authorize'],
      ['http', 'http://e.gdut.edu.cn/infoplus/oauth2/authorize'],
      ['other-official', `${BASE}/infoplus/form/492731/render`],
      ['taskcenter-endpoint', ENDPOINT_URL],
      ['userinfo', 'https://user@e.gdut.edu.cn/infoplus/oauth2/authorize'],
      ['port', 'https://e.gdut.edu.cn:444/infoplus/oauth2/authorize']
    ];
    scenarios.push({
      name: 'landing non-3xx',
      expected: '办事大厅入口不可用',
      hook: (url) => url === LANDING_URL
        ? { responseCode: 200, header: {}, cookies: '', result: 'ok' }
        : undefined,
      forbidden: []
    });
    for (const [name, target] of unexpectedTargets) {
      scenarios.push({
        name: `landing bad location ${name}`,
        expected: '办事大厅授权入口不可用',
        hook: (url) => url === LANDING_URL
          ? { responseCode: 302, header: { location: target }, cookies: '', result: '' }
          : undefined,
        forbidden: [target]
      });
      scenarios.push({
        name: `authorize bad location ${name}`,
        expected: '办事大厅登录入口不可用',
        hook: (url) => url.startsWith(`${BASE}/infoplus/oauth2/authorize?`) &&
          url.includes('response_type=code')
          ? { responseCode: 302, header: { location: target }, cookies: '', result: '' }
          : undefined,
        forbidden: [target]
      });
    }
    scenarios.push({
      name: 'authorize non-3xx',
      expected: '办事大厅授权不可用',
      hook: (url) => url.startsWith(`${BASE}/infoplus/oauth2/authorize?`) &&
        url.includes('response_type=code')
        ? { responseCode: 200, header: {}, cookies: '', result: 'ok' }
        : undefined,
      forbidden: []
    });
    scenarios.push({
      name: 'callback login redirects wrong official path',
      expected: '统一认证已通过，但目标系统会话建立失败',
      hook: (url) => url.startsWith(`${BASE}/infoplus/login?`) &&
        url.includes('code=info-code-')
        ? {
          responseCode: 302,
          header: { location: `${BASE}/infoplus/form/492731/render` },
          cookies: 'SESSION=issued; Path=/infoplus',
          result: ''
        }
        : undefined,
      forbidden: [`${BASE}/infoplus/form/492731/render`]
    });
    scenarios.push({
      name: 'callback authorize non-3xx',
      expected: '办事大厅回调不可用',
      hook: (url) => url === `${BASE}/infoplus/oauth2/authorize?scope=openid&state=s1`
        ? { responseCode: 200, header: {}, cookies: '', result: 'ok' }
        : undefined,
      forbidden: [ENDPOINT_URL]
    });
    scenarios.push({
      name: 'callback authorize unexpected endpoint',
      expected: '办事大厅会话建立失败',
      hook: (url) => url === `${BASE}/infoplus/oauth2/authorize?scope=openid&state=s1`
        ? { responseCode: 302, header: { location: `${BASE}/taskcenter/other` }, cookies: '', result: '' }
        : undefined,
      forbidden: [`${BASE}/taskcenter/other`]
    });
    scenarios.push({
      name: 'callback authorize follows another authorize but non-3xx',
      expected: '办事大厅授权不可用',
      hook: (url) => {
        if (url === `${BASE}/infoplus/oauth2/authorize?scope=openid&state=s1`) {
          return {
            responseCode: 302,
            header: {
              location: `${BASE}/infoplus/oauth2/authorize?scope=openid&retry=1`
            },
            cookies: '',
            result: ''
          };
        }
        if (url === `${BASE}/infoplus/oauth2/authorize?scope=openid&retry=1`) {
          return { responseCode: 200, header: {}, cookies: '', result: 'ok' };
        }
        return undefined;
      },
      forbidden: [ENDPOINT_URL]
    });
    scenarios.push({
      name: 'endpoint 500',
      expected: '办事大厅会话建立失败',
      hook: (url) => url === ENDPOINT_URL
        ? { responseCode: 500, header: {}, cookies: '', result: 'bad' }
        : undefined,
      forbidden: []
    });
    scenarios.push({
      name: 'endpoint 404',
      expected: '办事大厅会话建立失败',
      hook: (url) => url === ENDPOINT_URL
        ? { responseCode: 404, header: {}, cookies: '', result: 'bad' }
        : undefined,
      forbidden: []
    });
    scenarios.push({
      name: 'endpoint redirect target not followed',
      expected: '',
      hook: (url) => url === ENDPOINT_URL
        ? {
          responseCode: 302,
          header: { location: 'https://evil.example.com/endpoint' },
          cookies: '',
          result: ''
        }
        : undefined,
      forbidden: ['https://evil.example.com/endpoint'],
      succeeds: true
    });
    scenarios.push({
      name: 'apps non-200',
      expected: '办事大厅应用目录读取失败',
      hook: (url) => url === APPS_URL
        ? { responseCode: 503, header: {}, cookies: '', result: '{}' }
        : undefined,
      forbidden: []
    });
    scenarios.push({
      name: 'apps non-json',
      expected: '办事大厅应用目录无法解析',
      hook: (url) => url === APPS_URL
        ? { responseCode: 200, header: {}, cookies: '', result: '<html>bad</html>' }
        : undefined,
      forbidden: []
    });
    scenarios.push({
      name: 'apps errno non-zero',
      expected: '成绩单服务当前不可用',
      hook: (url) => url === APPS_URL
        ? {
          responseCode: 200,
          header: {},
          cookies: '',
          result: JSON.stringify({ errno: 1, entities: [{ code: 'BKSZWCJD' }] })
        }
        : undefined,
      forbidden: []
    });
    scenarios.push({
      name: 'apps missing BKSZWCJD',
      expected: '成绩单服务当前不可用',
      hook: (url) => url === APPS_URL
        ? {
          responseCode: 200,
          header: {},
          cookies: '',
          result: JSON.stringify({ errno: 0, entities: [{ code: 'OTHER' }] })
        }
        : undefined,
      forbidden: []
    });
    scenarios.push({
      name: 'apps entities not array',
      expected: '成绩单服务当前不可用',
      hook: (url) => url === APPS_URL
        ? {
          responseCode: 200,
          header: {},
          cookies: '',
          result: JSON.stringify({ errno: 0, entities: null })
        }
        : undefined,
      forbidden: []
    });

    for (const scenario of scenarios) {
      const state = { generation: 0 };
      state.loginHook = scenario.hook;
      const env = createTranscriptEnv(createTranscriptResponder(state, {}));
      let failure = null;
      let result = null;
      try {
        result = await env.CasLoginService.loginForTaskCenterTranscript(
          '3124000000', 'test-password');
      } catch (error) {
        failure = error;
      }
      if (scenario.succeeds) {
        assert.equal(failure, null, scenario.name);
        assert.ok(result.includes('SESSION=real-1'), scenario.name);
        assert.ok(result.includes('INGRESSCOOKIE=ingress-1'), scenario.name);
      } else {
        assert.ok(failure instanceof env.JxfwError, scenario.name);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, scenario.name);
        assert.equal(failure.message, scenario.expected, scenario.name);
      }
      assertNoStartCalls(env);
      for (const forbidden of scenario.forbidden) {
        assert.ok(!env.calls.some((call) => call.url === forbidden), scenario.name);
        assert.ok(!env.calls.some((call) => call.url.startsWith(forbidden)), scenario.name);
      }
      if (scenario.name.includes('bad location')) {
        assert.ok(env.calls.every((call) => call.url.startsWith(BASE) ||
          call.url.startsWith(AUTH_BASE)), scenario.name);
      }
    }
  }],

  ['成绩单：CAS 引导登录在取得目标会话后停止，不提前访问申请流程', async () => {
    const state = { generation: 1 };
    state.loginHook = (url) => {
      if (url.startsWith(`${BASE}/infoplus/login?`) && url.includes('code=info-code-')) {
        return {
          responseCode: 302,
          header: { location: START_URL },
          cookies: `SESSION=real-session-${state.generation}; Path=/infoplus; HttpOnly`,
          result: ''
        };
      }
      return undefined;
    };
    const env = createTranscriptEnv(createTranscriptResponder(state, {}));
    const browserBootstrap = `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}`;
    const cookie = await env.CasLoginService.loginForServiceWithBootstrap(
      '3124000000', 'test-password', browserBootstrap, 'SESSION');
    assert.equal(cookie, 'SESSION=real-session-1');
    assertNoStartCalls(env);
    assert.equal(env.calls.filter((call) => call.url === browserBootstrap).length, 1);

    const ticketCall = env.calls.find((call) => call.url.includes('ticket=ST-1'));
    assert.ok(ticketCall);
    assert.ok((ticketCall.header.Cookie || '').includes('X_REQUEST_ID_TOKEN=req-1'));
    assert.ok((ticketCall.header.Cookie || '').includes('JSESSIONID=sso-1'));
    assert.ok(!(ticketCall.header.Cookie || '').includes('boot-temp-1'));

    const tempCalls = env.calls.filter((call) =>
      (call.header.Cookie || '').includes('boot-temp-1'));
    assert.equal(tempCalls.length, 1);
    assert.ok(tempCalls[0].url.startsWith(`${BASE}/infoplus/login?`));
    assert.ok(tempCalls[0].url.includes('code=info-code-1'));
  }],

  ['成绩单：CAS 引导登录仅允许官方 HTTPS bootstrap 与预期路由', async () => {
    const badBootstrap = [
      `http://e.gdut.edu.cn/infoplus/login?retUrl=${encodeURIComponent(START_URL)}`,
      'https://evil.example.com/infoplus/login',
      'https://e.gdut.edu.cn.evil.example.com/infoplus/login',
      'https://e.gdut.edu.cn:444/infoplus/login',
      'https://user@e.gdut.edu.cn/infoplus/login',
      renderUrlFor('492831'),
      START_URL,
      LANDING_URL,
      `${BASE}/sso/other`,
      `${BASE}/infoplus/login/extra`
    ];
    for (const url of badBootstrap) {
      const env = createTranscriptEnv(async () => {
        throw new Error(`不应请求非法 bootstrap：${url}`);
      });
      let failure = null;
      try {
        await env.CasLoginService.loginForServiceWithBootstrap(
          '3124000000', 'test-password', url, 'SESSION');
      } catch (error) {
        failure = error;
      }
      assert.ok(failure instanceof env.JxfwError, url);
      assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, url);
      assert.equal(env.calls.length, 0, `${url} 不得外发请求`);
    }

    const bootstrap = `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}`;
    const badRedirects = [
      ['external', 'https://evil.example.com/authserver/login?service=x',
        '统一认证跳转失败，请稍后重试'],
      ['http', 'http://e.gdut.edu.cn/infoplus/login?retUrl=x',
        '统一认证跳转失败，请稍后重试'],
      ['form-render', renderUrlFor('492831'),
        '统一认证跳转地址不安全'],
      ['start', START_URL, '统一认证跳转地址不安全'],
      ['taskcenter', LANDING_URL, '统一认证跳转地址不安全'],
      ['sso-other', `${BASE}/sso/other`, '统一认证跳转地址不安全'],
      ['auth-other', `${AUTH_BASE}/authserver/other`, '统一认证跳转地址不安全']
    ];
    for (const [name, target, message] of badRedirects) {
      const env = createTranscriptEnv(async (url) => {
        if (url === bootstrap) {
          return {
            responseCode: 303,
            header: { location: target },
            cookies: '',
            result: ''
          };
        }
        throw new Error(`不应请求非预期地址（${name}）：${url}`);
      });
      let failure = null;
      try {
        await env.CasLoginService.loginForServiceWithBootstrap(
          '3124000000', 'test-password', bootstrap, 'SESSION');
      } catch (error) {
        failure = error;
      }
      assert.ok(failure instanceof env.JxfwError, name);
      assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, name);
      assert.equal(failure.message, message, name);
      assert.equal(env.calls.length, 1, name);
      assert.ok(env.calls.every((call) => call.url === bootstrap), name);
      assert.equal(env.calls.some((call) => call.method === 'POST'), false, name);
    }

    for (const invalidPath of [
      renderUrlFor('492831'),
      '/infoplus/login',
      '/taskcenter/wall/endpoint',
      'https://e.gdut.edu.cn/infoplus/oauth2/authorize'
    ]) {
      const invalidEnv = createTranscriptEnv(async () => {
        throw new Error(`非法 callbackPath 不得外发请求：${invalidPath}`);
      });
      let invalidFailure = null;
      try {
        await invalidEnv.CasLoginService.loginForServiceWithBootstrap(
          '3124000000', 'test-password', bootstrap, 'SESSION', invalidPath);
      } catch (error) {
        invalidFailure = error;
      }
      assert.ok(invalidFailure instanceof invalidEnv.JxfwError, invalidPath);
      assert.equal(invalidFailure.kind, invalidEnv.JxfwErrorKind.PROTOCOL, invalidPath);
      assert.equal(invalidFailure.message, '办事大厅认证回调不可用', invalidPath);
      assert.equal(invalidEnv.calls.length, 0, invalidPath);
    }

    const spoofBootstrap = `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}`;
    const spoofEnv = createTranscriptEnv(async (url) => {
      if (url === spoofBootstrap) {
        return {
          responseCode: 200,
          header: {},
          cookies: '',
          result: '<input id="pwdEncryptSalt" value="1234567890abcdef"><input name="execution" value="exec-1">'
        };
      }
      throw new Error(`不应继续提交流程：${url}`);
    });
    let spoofFailure = null;
    try {
      await spoofEnv.CasLoginService.loginForServiceWithBootstrap(
        '3124000000', 'test-password', spoofBootstrap, 'SESSION');
    } catch (error) {
      spoofFailure = error;
    }
    assert.ok(spoofFailure instanceof spoofEnv.JxfwError);
    assert.equal(spoofFailure.kind, spoofEnv.JxfwErrorKind.PROTOCOL);
    assert.equal(spoofEnv.calls.length, 1);
    assert.equal(spoofEnv.calls.some((call) => call.method === 'POST'), false);
  }],

  ['成绩单：临时 SESSION 仅发给同域 InfoPlus 回调，403 或 200 新 Cookie 不算成功', async () => {
    for (const code of [302, 403, 200]) {
      const state = { generation: 1 };
      state.loginHook = (url) => {
        if (url.startsWith(`${BASE}/infoplus/login?`) &&
          url.includes('code=info-code-')) {
          if (code === 302) {
            return {
              responseCode: 302,
              header: { location: START_URL },
              cookies: '',
              result: ''
            };
          }
          return {
            responseCode: code,
            header: {},
            cookies: 'SESSION=unauthenticated; Path=/infoplus',
            result: ''
          };
        }
        return undefined;
      };
      const env = createTranscriptEnv(createTranscriptResponder(state, {}));
      const bootstrap = `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}`;
      const result = env.CasLoginService.loginForServiceWithBootstrap(
        '3124000000', 'test-password', bootstrap, 'SESSION');
      if (code === 302) {
        assert.equal(await result, 'SESSION=boot-temp-1');
      } else {
        await assert.rejects(result, (error) =>
          error instanceof env.JxfwError && error.kind === env.JxfwErrorKind.PROTOCOL);
      }
      const sent = env.calls.filter((call) =>
        (call.header.Cookie || '').includes('SESSION=boot-temp-1'));
      assert.equal(sent.length, 1, `code=${code}`);
      assert.ok(sent[0].url.startsWith(`${BASE}/infoplus/login?`));
      assert.ok(sent[0].url.includes('code=info-code-1'));
      assertNoStartCalls(env);
      assert.ok(env.calls.every((call) => !(call.header.Cookie || '').includes('unauthenticated') ||
        call.url.includes('code=info-code-1')));
    }
  }],

  ['成绩单：CAS 引导登录校验回调路径、code 与有效会话并接受真实无 second-code 回调', async () => {
    const bootstrap = `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}`;
    const badNextTargets = [
      'https://evil.example.com/infoplus/oauth2/authorize?code=oauth2-x',
      'http://e.gdut.edu.cn/infoplus/oauth2/authorize?code=oauth2-x',
      renderUrlFor('492931'),
      `${AUTH_BASE}/authserver/login?service=x`,
      `${BASE}/taskcenter/other`
    ];
    for (const target of badNextTargets) {
      const state = { generation: 0 };
      state.loginHook = (url) => {
        if (url.startsWith(`${BASE}/sso/oauth2/authorize?`) &&
          url.includes('code=oauth-code-')) {
          return {
            responseCode: 302,
            header: { location: `${BASE}/infoplus/login?retUrl=start&code=info-code-1` },
            cookies: '',
            result: ''
          };
        }
        if (url.startsWith(`${BASE}/infoplus/login?`) &&
          url.includes('code=info-code-')) {
          return { responseCode: 302, header: { location: target }, cookies: '', result: '' };
        }
        return undefined;
      };
      const env = createTranscriptEnv(createTranscriptResponder(state, {}));
      let failure = null;
      try {
        await env.CasLoginService.loginForServiceWithBootstrap(
          '3124000000', 'test-password', bootstrap, 'SESSION',
          '/infoplus/oauth2/authorize');
      } catch (error) {
        failure = error;
      }
      assert.ok(failure instanceof env.JxfwError, target);
      assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, target);
      assert.equal(failure.message, '统一认证已通过，但目标系统会话建立失败', target);
      assert.ok(!env.calls.some((call) => call.url === target), target);
    }

    const noCodeState = { generation: 0 };
    noCodeState.loginHook = (url) => {
      if (url.startsWith(`${BASE}/sso/oauth2/authorize?`) &&
        url.includes('code=oauth-code-')) {
        return {
          responseCode: 302,
          header: { location: `${BASE}/infoplus/login?retUrl=start` },
          cookies: '',
          result: ''
        };
      }
      if (url === `${BASE}/infoplus/login?retUrl=start`) {
        return {
          responseCode: 302,
          header: {
            location: `${BASE}/infoplus/oauth2/authorize?code=oauth2-x`
          },
          cookies: 'SESSION=real-1; Path=/infoplus',
          result: ''
        };
      }
      return undefined;
    };
    const noCodeEnv = createTranscriptEnv(createTranscriptResponder(noCodeState, {}));
    await assert.rejects(
      noCodeEnv.CasLoginService.loginForServiceWithBootstrap(
        '3124000000', 'test-password', bootstrap, 'SESSION',
        '/infoplus/oauth2/authorize'),
      (error) => error instanceof noCodeEnv.JxfwError &&
        error.kind === noCodeEnv.JxfwErrorKind.PROTOCOL &&
        error.message === '统一认证已通过，但目标系统会话建立失败');
    assert.equal(noCodeEnv.calls.some((call) =>
      call.url.startsWith(`${BASE}/infoplus/oauth2/authorize?`)), false);

    const missingSessionState = { generation: 0 };
    missingSessionState.loginHook = (url) => {
      if (url.startsWith(`${BASE}/infoplus/login?`) && !url.includes('code=')) {
        return {
          responseCode: 302,
          header: {
            location: `${BASE}/sso/oauth2/authorize?scope=openid&redirect_uri=infoplus&state=s1`
          },
          cookies: 'X_REQUEST_ID_TOKEN=req-1; Path=/',
          result: ''
        };
      }
      if (url.startsWith(`${BASE}/infoplus/login?`) && url.includes('code=info-code-')) {
        return {
          responseCode: 302,
          header: {
            location: `${BASE}/infoplus/oauth2/authorize?scope=openid`
          },
          cookies: '',
          result: ''
        };
      }
      return undefined;
    };
    const missingSessionEnv = createTranscriptEnv(
      createTranscriptResponder(missingSessionState, {}));
    await assert.rejects(
      missingSessionEnv.CasLoginService.loginForServiceWithBootstrap(
        '3124000000', 'test-password', bootstrap, 'SESSION',
        '/infoplus/oauth2/authorize'),
      (error) => error instanceof missingSessionEnv.JxfwError &&
        error.kind === missingSessionEnv.JxfwErrorKind.PROTOCOL &&
        error.message === '统一认证已通过，但目标系统会话建立失败');
    assert.equal(missingSessionEnv.calls.some((call) =>
      call.url.startsWith(`${BASE}/infoplus/oauth2/authorize?`)), false);

    const emptySessionState = { generation: 0 };
    emptySessionState.loginHook = (url) => {
      if (url.startsWith(`${BASE}/infoplus/login?`) && url.includes('code=info-code-')) {
        return {
          responseCode: 302,
          header: {
            location: `${BASE}/infoplus/oauth2/authorize?scope=openid`
          },
          cookies: 'SESSION=; Path=/infoplus',
          result: ''
        };
      }
      return undefined;
    };
    const emptySessionEnv = createTranscriptEnv(
      createTranscriptResponder(emptySessionState, {}));
    await assert.rejects(
      emptySessionEnv.CasLoginService.loginForServiceWithBootstrap(
        '3124000000', 'test-password', bootstrap, 'SESSION',
        '/infoplus/oauth2/authorize'),
      (error) => error instanceof emptySessionEnv.JxfwError &&
        error.kind === emptySessionEnv.JxfwErrorKind.PROTOCOL);
    assert.equal(emptySessionEnv.calls.some((call) =>
      call.url.startsWith(`${BASE}/infoplus/oauth2/authorize?`)), false);

    // Real callback redirects to /infoplus/oauth2/authorize without a second
    // code query parameter and must succeed with a newly issued SESSION.
    const realState = { generation: 1 };
    const realEnv = createTranscriptEnv(createTranscriptResponder(realState, {}));
    const realCookie = await realEnv.CasLoginService.loginForServiceWithBootstrap(
      '3124000000', 'test-password', bootstrap, 'SESSION',
      '/infoplus/oauth2/authorize');
    assert.equal(realCookie, 'SESSION=real-1');
    assert.ok(realEnv.calls.some((call) =>
      call.url.startsWith(`${BASE}/infoplus/login?`) &&
      call.url.includes('code=info-code-1')));
    assert.equal(realEnv.calls.some((call) =>
      call.url.startsWith(`${BASE}/infoplus/oauth2/authorize?`)), false,
    '引导登录取得会话后停止，不跟随 authorize 回调，也不提前访问申请流程');
    assertNoStartCalls(realEnv);
  }],

  ['成绩单：客户端按 /start 壳页 + POST interface/start 获取动态 render URL 并只读渲染', async () => {
    const restoreStorage = installAppStorage();
    try {
      const releaseValue = '2026_release-1.0';
      const { state, env } = createClientTest({
        startShell({ state: current }) {
          return {
            responseCode: 200,
            header: {},
            cookies: '',
            result: startShellHtml(`custom-start-csrf-${current.startShellCalls}`, releaseValue)
          };
        }
      });
      env.EgudutSession.setCookie('SESSION=stale-old; INGRESSCOOKIE=old-ingress');
      env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');

      const grades = await env.EgudutTranscriptClient.fetchGrades();
      assert.equal(grades.length, 4);
      assert.equal(grades[0].code, 'TMP0001');
      assert.equal(state.generation, 1);
      assert.equal(state.startShellCalls, 1);
      assert.equal(state.startPostCalls, 1);
      assert.equal(state.renderGetCalls, 1);
      assert.equal(state.renderPostCalls, 1);
      assert.match(state.lastRenderId, /^[1-9][0-9]*$/);
      const dynamicRenderUrl = state.lastRenderUrl;
      assert.ok(isFormRenderUrl(dynamicRenderUrl), dynamicRenderUrl);
      assert.ok(dynamicRenderUrl.includes(`/infoplus/form/${state.lastRenderId}/render`));

      assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1);
      assert.equal(env.calls.filter((call) => call.url === START_URL &&
        call.method === 'GET').length, 1);
      assert.equal(env.calls.filter((call) => call.url === START_POST_URL &&
        call.method === 'POST').length, 1);
      assert.equal(env.calls.filter((call) => call.url === dynamicRenderUrl &&
        call.method === 'GET').length, 1);
      assert.equal(env.calls.filter((call) => call.url === RENDER_URL &&
        call.method === 'POST').length, 1);
      assert.ok(env.calls.every((call) => call.options.maxRedirects === 0));
      assert.ok(env.calls.every((call) =>
        !(call.header.Cookie || '').includes('jxfw-only-cookie')));
      assert.ok(env.calls.every((call) => !call.url.startsWith('https://jxfw.gdut.edu.cn')));
      assert.ok(env.calls.every((call) =>
        !(call.header.Cookie || '').includes('stale-old')));
      assert.ok(!env.calls.some((call) => call.url === ENDPOINT_REDIRECT));

      const startShellCall = env.calls.find((call) =>
        call.url === START_URL && call.method === 'GET');
      assert.equal(startShellCall.header.Referer, START_REFERER);
      assert.ok((startShellCall.header.Accept || '').includes('text/html'));
      assert.ok((startShellCall.header.Cookie || '').includes('SESSION=real-1'));
      assert.ok((startShellCall.header.Cookie || '').includes('INGRESSCOOKIE=ingress-1'));
      assertAllowedFormCookie(startShellCall.header.Cookie || '', 1);

      const startPostCall = env.calls.find((call) =>
        call.url === START_POST_URL && call.method === 'POST');
      assert.equal(startPostCall.header.Referer, START_URL);
      assert.equal(startPostCall.header.Origin, BASE);
      assert.equal(startPostCall.header['X-Requested-With'], 'XMLHttpRequest');
      assert.equal(startPostCall.header['Content-Type'],
        'application/x-www-form-urlencoded; charset=UTF-8');
      assertAllowedFormCookie(startPostCall.header.Cookie || '', 1);
      const startBody = new URLSearchParams(startPostCall.body);
      assert.equal(startBody.get('idc'), 'BKSZWCJD');
      assert.equal(startBody.get('release'), releaseValue);
      assert.equal(startBody.get('csrfToken'), 'custom-start-csrf-1');
      const formData = JSON.parse(startBody.get('formData'));
      assert.deepEqual(formData, {
        _VAR_URL: START_URL,
        _VAR_URL_Attr: '{}'
      });

      const renderGetCall = env.calls.find((call) =>
        call.url === dynamicRenderUrl && call.method === 'GET');
      assert.equal(renderGetCall.header.Referer, START_URL);
      assertAllowedFormCookie(renderGetCall.header.Cookie || '', 1);

      const renderPostCall = env.calls.find((call) =>
        call.url === RENDER_URL && call.method === 'POST');
      assert.equal(renderPostCall.header.Referer, dynamicRenderUrl);
      assert.equal(renderPostCall.header['Content-Type'],
        'application/x-www-form-urlencoded; charset=UTF-8');
      assert.equal(renderPostCall.header['X-Requested-With'], 'XMLHttpRequest');
      assertAllowedFormCookie(renderPostCall.header.Cookie || '', 1);
      const renderBody = new URLSearchParams(renderPostCall.body);
      assert.equal(renderBody.get('stepId'), state.lastRenderId);
      assert.equal(renderBody.get('instanceId'), '');
      assert.equal(renderBody.get('admin'), 'false');
      assert.equal(renderBody.get('width'), '900');
      assert.equal(renderBody.get('lang'), 'zh_CN');
      assert.equal(renderBody.get('csrfToken'), 'render-csrf-1');
      assert.ok((renderBody.get('rand') || '').length > 0);

      const session = env.EgudutSession.getCookie();
      assert.ok(session.includes('SESSION=real-1'), session);
      assert.ok(session.includes('INGRESSCOOKIE=ingress-1'), session);
      assert.ok(cookieNames(session).every((name) =>
        name === 'SESSION' || name === 'INGRESSCOOKIE'), session);
      assert.equal(env.EgudutSession.isLoggedIn(), true);
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：GET /start 302 到合法动态 render URL 接受，其它异常跳转拒绝', async () => {
    const restoreStorage = installAppStorage();
    try {
      for (const [id, location] of [
        ['851001', renderUrlFor('851001')],
        ['852002', `/infoplus/form/852002/render`],
        ['853003', `/infoplus/form/853003/render?from=start&x=1`]
      ]) {
        const { state, env } = createClientTest({
          startShell() {
            return {
              responseCode: 302,
              header: { location },
              cookies: '',
              result: ''
            };
          }
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const grades = await env.EgudutTranscriptClient.fetchGrades();
        assert.equal(grades.length, 4, id);
        assert.equal(state.generation, 1, id);
        assert.equal(state.startShellCalls, 1, id);
        assert.equal(state.startPostCalls, 0, id);
        assert.equal(state.renderGetCalls, 1, id);
        assert.equal(state.renderPostCalls, 1, id);
        const expectedUrl = location.startsWith('https://')
          ? location
          : `${BASE}${location}`;
        assert.equal(env.calls.filter((call) => call.url === expectedUrl &&
          call.method === 'GET').length, 1, id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 0, id);
        const post = env.calls.find((call) => call.url === RENDER_URL &&
          call.method === 'POST');
        assert.equal(new URLSearchParams(post.body).get('stepId'), id);
        assert.equal(post.header.Referer, expectedUrl);
      }

      const badLocations = [
        'https://evil.example.com/infoplus/form/854004/render',
        'http://e.gdut.edu.cn/infoplus/form/854004/render',
        '//evil.example.com/infoplus/form/854004/render',
        'https://user@e.gdut.edu.cn/infoplus/form/854004/render',
        'https://e.gdut.edu.cn:444/infoplus/form/854004/render',
        `${BASE}/infoplus/form/0/render`,
        `${BASE}/infoplus/form/854004/render/extra`,
        `${BASE}/infoplus/form/854004/render?x=1#frag`,
        `${BASE}/infoplus/form/854004/start`,
        `${BASE}/taskcenter/wall/endpoint`,
        `${AUTH_BASE}/authserver/other`
      ];
      for (const badLocation of badLocations) {
        const { state, env } = createClientTest({
          startShell() {
            return {
              responseCode: 303,
              header: { location: badLocation },
              cookies: '',
              result: ''
            };
          }
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, badLocation);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, badLocation);
        assert.equal(failure.message, '成绩单页面返回了非预期的官方地址', badLocation);
        assert.equal(state.generation, 1, badLocation);
        assert.equal(state.startShellCalls, 1, badLocation);
        assert.equal(state.startPostCalls, 0, badLocation);
        assert.equal(state.renderGetCalls, 0, badLocation);
        assert.equal(state.renderPostCalls, 0, badLocation);
        const startShellIndex = env.calls.findIndex((call) =>
          call.url === START_URL && call.method === 'GET');
        assert.ok(startShellIndex >= 0, badLocation);
        assert.ok(!env.calls.slice(startShellIndex + 1)
          .some((call) => call.url === badLocation), badLocation);
        assert.ok(env.calls.every((call) =>
          call.url.startsWith(BASE) || call.url.startsWith(AUTH_BASE)), badLocation);
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-1'), badLocation);
      }

      const noLocation = createClientTest({
        startShell() {
          return { responseCode: 302, header: {}, cookies: '', result: '' };
        }
      });
      noLocation.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const noLocationFailure = await rejection(
        noLocation.env.EgudutTranscriptClient.fetchGrades());
      assert.ok(noLocationFailure instanceof noLocation.env.JxfwError);
      assert.equal(noLocationFailure.kind, noLocation.env.JxfwErrorKind.PROTOCOL);
      assert.equal(noLocationFailure.message, '成绩单页面返回异常（HTTP 302）');
      assert.equal(noLocation.state.startPostCalls, 0);
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：POST interface/start 支持相对/绝对/query/已有实例 render URL', async () => {
    const restoreStorage = installAppStorage();
    try {
      const variants = [
        {
          id: '861001',
          body: {
            errno: 0,
            ecode: 'SUCCEED',
            error: 'Succeed.',
            entities: ['/infoplus/form/861001/render']
          },
          expectedUrl: renderUrlFor('861001')
        },
        {
          id: '862002',
          body: {
            errno: 0,
            ecode: 'SUCCEED',
            error: 'Succeed.',
            entities: ['https://e.gdut.edu.cn/infoplus/form/862002/render']
          },
          expectedUrl: renderUrlFor('862002')
        },
        {
          id: '863003',
          body: {
            errno: 0,
            ecode: 'SUCCEED',
            error: 'Succeed.',
            entities: ['/infoplus/form/863003/render?from=start&x=1']
          },
          expectedUrl: renderUrlFor('863003', '?from=start&x=1')
        },
        {
          id: '864004',
          body: {
            errno: 10095,
            ecode: 'INSTANCE_START_EXCEEDED',
            error: 'already started',
            entities: ['https://e.gdut.edu.cn/infoplus/form/864004/render?reuse=1']
          },
          expectedUrl: renderUrlFor('864004', '?reuse=1')
        }
      ];
      for (const variant of variants) {
        const { state, env } = createClientTest({
          startPost() {
            return {
              responseCode: 200,
              header: {},
              cookies: '',
              result: JSON.stringify(variant.body)
            };
          }
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const grades = await env.EgudutTranscriptClient.fetchGrades();
        assert.equal(grades.length, 4, variant.id);
        assert.equal(state.generation, 1, variant.id);
        assert.equal(state.startShellCalls, 1, variant.id);
        assert.equal(state.startPostCalls, 1, variant.id);
        assert.equal(state.renderGetCalls, 1, variant.id);
        assert.equal(state.renderPostCalls, 1, variant.id);
        const renderGet = env.calls.find((call) =>
          call.url === variant.expectedUrl && call.method === 'GET');
        assert.ok(renderGet, variant.id);
        assert.equal(renderGet.header.Referer, START_URL, variant.id);
        const renderPost = env.calls.find((call) =>
          call.url === RENDER_URL && call.method === 'POST');
        assert.equal(renderPost.header.Referer, variant.expectedUrl, variant.id);
        const body = new URLSearchParams(renderPost.body);
        assert.equal(body.get('stepId'), variant.id, variant.id);
        assert.equal(body.get('csrfToken'), 'render-csrf-1', variant.id);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length, 1, variant.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          variant.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：POST interface/start 非法响应/地址失败关闭、不请求目标且不泄露原文', async () => {
    const restoreStorage = installAppStorage();
    try {
      const validRelative = '/infoplus/form/871001/render';
      const badBodies = [
        JSON.stringify({
          errno: 1,
          ecode: 'START_ERROR',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: [validRelative]
        }),
        JSON.stringify({
          errno: 10092,
          ecode: 'ACCESS_DENIED',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: [validRelative]
        }),
        JSON.stringify({
          errno: 10095,
          ecode: 'INSTANCE_START_EXCEEDED',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: ['https://evil.example.com/infoplus/form/871001/render']
        }),
        'not-json PRIVATE-RAW-START-ERROR',
        JSON.stringify({
          errno: 0,
          ecode: 'SUCCEED',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: validRelative
        }),
        JSON.stringify({
          errno: 0,
          ecode: 'SUCCEED',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: [12345]
        }),
        JSON.stringify({
          errno: 0,
          ecode: 'SUCCEED',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: [{ url: validRelative }]
        }),
        JSON.stringify({
          errno: 0,
          ecode: 'SUCCEED',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: []
        }),
        ...['https://evil.example.com/infoplus/form/871001/render',
          'http://e.gdut.edu.cn/infoplus/form/871001/render',
          '//e.gdut.edu.cn/infoplus/form/871001/render',
          'https://e.gdut.edu.cn:444/infoplus/form/871001/render',
          'https://user@e.gdut.edu.cn/infoplus/form/871001/render',
          '/infoplus/form/871001/render/extra',
          '/infoplus/form/871001/render#frag',
          '/infoplus/form/871001\\render',
          '/infoplus/form/871001/render?x=1#frag',
          '/infoplus/form/871001 /render',
          'infoplus/form/871001/render',
          '/infoplus/form/0/render',
          '/infoplus/form/012/render',
          '/infoplus/form/abc/render'
        ].map((badUrl) => JSON.stringify({
          errno: 0,
          ecode: 'SUCCEED',
          error: 'PRIVATE-RAW-START-ERROR',
          entities: [badUrl]
        }))
      ];
      for (const rawBody of badBodies) {
        const { state, env } = createClientTest({
          startPost() {
            return {
              responseCode: 200,
              header: {},
              cookies: '',
              result: rawBody
            };
          }
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, rawBody);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, rawBody);
        assert.equal(failure.message, '成绩单启动申请失败，请稍后重试', rawBody);
        assert.ok(!failure.message.includes('PRIVATE-RAW-START-ERROR'), rawBody);
        assert.ok(!failure.message.includes('evil.example.com'), rawBody);
        assert.equal(state.generation, 1, rawBody);
        assert.equal(state.startShellCalls, 1, rawBody);
        assert.equal(state.startPostCalls, 1, rawBody);
        assert.equal(state.renderGetCalls, 0, rawBody);
        assert.equal(state.renderPostCalls, 0, rawBody);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1, rawBody);
        assert.ok(!env.calls.some((call) =>
          call.url === 'https://evil.example.com/infoplus/form/871001/render'), rawBody);
        assert.ok(env.calls.every((call) =>
          call.url.startsWith(BASE) || call.url.startsWith(AUTH_BASE)), rawBody);
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-1'), rawBody);
      }

      const redirectTargets = [
        renderUrlFor('872002'),
        `${BASE}/infoplus/form/872002/render?x=1`,
        'https://evil.example.com/infoplus/form/872002/render',
        `${BASE}/taskcenter/other`
      ];
      for (const location of redirectTargets) {
        const { state, env } = createClientTest({
          startPost() {
            return {
              responseCode: 303,
              header: { location },
              cookies: '',
              result: ''
            };
          }
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, location);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, location);
        assert.equal(failure.message, '成绩单启动申请失败，请稍后重试', location);
        assert.equal(state.generation, 1, location);
        assert.equal(state.startPostCalls, 1, location);
        assert.equal(state.renderGetCalls, 0, location);
        assert.equal(state.renderPostCalls, 0, location);
        assert.ok(!env.calls.some((call) => call.url === location), location);
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-1'), location);
      }

      const emptyRedirect = createClientTest({
        startPost() {
          return { responseCode: 302, header: {}, cookies: '', result: '' };
        }
      });
      emptyRedirect.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const emptyRedirectFailure = await rejection(
        emptyRedirect.env.EgudutTranscriptClient.fetchGrades());
      assert.ok(emptyRedirectFailure instanceof emptyRedirect.env.JxfwError);
      assert.equal(emptyRedirectFailure.kind, emptyRedirect.env.JxfwErrorKind.PROTOCOL);
      assert.equal(emptyRedirectFailure.message, '成绩单页面返回异常（HTTP 302）');
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：POST interface/start 会话失效直接 START_REPLAY_STOPPED，不重登也不重放', async () => {
    const restoreStorage = installAppStorage();
    try {
      const scenarios = [
        {
          id: 'start-post-401',
          respond: () => ({
            responseCode: 401, header: {}, cookies: '', result: 'expired'
          })
        },
        {
          id: 'start-post-login-redirect',
          respond: () => ({
            responseCode: 302,
            header: {
              location: `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}&source=start-expired`
            },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'source=start-expired'
        },
        {
          id: 'start-post-authserver-redirect',
          respond: () => ({
            responseCode: 303,
            header: { location: `${AUTH_BASE}/authserver/login?service=start-expired` },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'service=start-expired'
        },
        {
          id: 'start-post-login-page-sms',
          respond: () => ({
            responseCode: 200, header: {}, cookies: '', result: LOGIN_PAGE_WITH_SMS
          })
        },
        {
          id: 'start-post-user-login-required',
          respond: () => ({
            responseCode: 200,
            header: {},
            cookies: '',
            result: JSON.stringify({
              errno: 10090,
              ecode: 'USER_LOGIN_REQUIRED',
              error: 'PRIVATE-RAW-VALUE'
            })
          })
        }
      ];
      for (const scenario of scenarios) {
        const { state, env } = createClientTest({
          startPost({ state: current }) {
            if (current.startPostCalls === 1) {
              return scenario.respond();
            }
            return undefined;
          }
        });
        env.EgudutSession.setCookie('SESSION=existing-session');
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        assert.equal(env.START_REPLAY_STOPPED_MESSAGE, START_REPLAY_STOPPED_TEXT,
          scenario.id);
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, scenario.id);
        assert.equal(failure.kind, env.JxfwErrorKind.SESSION, scenario.id);
        assert.equal(failure.message, env.START_REPLAY_STOPPED_MESSAGE, scenario.id);
        assert.ok(!failure.message.includes('PRIVATE-RAW-VALUE'), scenario.id);
        assert.equal(state.generation, 1, scenario.id);
        assert.equal(state.startShellCalls, 1, scenario.id);
        assert.equal(state.startPostCalls, 1, scenario.id);
        assert.equal(state.renderGetCalls, 0, scenario.id);
        assert.equal(state.renderPostCalls, 0, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length, 1,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          scenario.id);
        const startPostIndex = env.calls.findIndex((call) =>
          call.url === START_POST_URL && call.method === 'POST');
        assert.ok(startPostIndex >= 0, scenario.id);
        assert.equal(env.calls.length, startPostIndex + 1, scenario.id);
        if (scenario.forbiddenFragment) {
          assert.ok(!env.calls.some((call) =>
            call.url.includes(scenario.forbiddenFragment)), scenario.id);
        }
        assert.equal(env.EgudutSession.getCookie(), '', scenario.id);
        assert.equal(env.EgudutSession.isLoggedIn(), false, scenario.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：并发 fetchGrades 合并为一次完整流程，显式再次查询是新流程', async () => {
    const restoreStorage = installAppStorage();
    try {
      const { state, env } = createClientTest({});
      env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const [first, second] = await Promise.all([
        env.EgudutTranscriptClient.fetchGrades(),
        env.EgudutTranscriptClient.fetchGrades()
      ]);
      assert.equal(first.length, 4);
      assert.deepEqual(second, first);
      assert.equal(state.generation, 1);
      assert.equal(state.startShellCalls, 1);
      assert.equal(state.startPostCalls, 1);
      assert.equal(state.renderGetCalls, 1);
      assert.equal(state.renderPostCalls, 1);
      assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1);
      assert.equal(env.calls.filter((call) => call.url === START_URL).length, 1);
      assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1);
      assert.equal(env.calls.filter((call) =>
        call.method === 'GET' && isFormRenderUrl(call.url)).length, 1);
      assert.equal(env.calls.filter((call) => call.url === RENDER_URL).length, 1);
      const firstRenderUrl = state.lastRenderUrl;

      const third = await env.EgudutTranscriptClient.fetchGrades();
      assert.equal(third.length, 4);
      assert.equal(state.generation, 2);
      assert.equal(state.startShellCalls, 2);
      assert.equal(state.startPostCalls, 2);
      assert.equal(state.renderGetCalls, 2);
      assert.equal(state.renderPostCalls, 2);
      assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 2);
      assert.equal(env.calls.filter((call) => call.url === START_URL).length, 2);
      assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 2);
      assert.notEqual(state.lastRenderUrl, firstRenderUrl);
      const renderGets = env.calls.filter((call) =>
        call.method === 'GET' && isFormRenderUrl(call.url));
      assert.equal(renderGets.length, 2);
      assert.ok(renderGets[0].header.Cookie.includes('SESSION=real-1'));
      assert.ok(renderGets[1].header.Cookie.includes('SESSION=real-2'));
      assert.ok(!renderGets[1].header.Cookie.includes('SESSION=real-1'));
      const startPosts = env.calls.filter((call) => call.url === START_POST_URL);
      assert.ok(startPosts[0].header.Cookie.includes('SESSION=real-1'));
      assert.ok(startPosts[1].header.Cookie.includes('SESSION=real-2'));
      const posts = env.calls.filter((call) => call.url === RENDER_URL);
      assert.equal(posts.length, 2);
      assert.ok(posts[0].body.includes('csrfToken=render-csrf-1'));
      assert.ok(posts[1].body.includes('csrfToken=render-csrf-2'));
      assert.equal(
        new URLSearchParams(posts[1].body).get('stepId'), state.lastRenderId);
      assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-2'));
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：POST render 的 CSRF 刷新仅同页重试 POST 一次', async () => {
    const restoreStorage = installAppStorage();
    try {
      const { state, env } = createClientTest({
        post({ state: current }) {
          if (current.renderPostCalls === 1) {
            return {
              responseCode: 200,
              header: {},
              cookies: '',
              result: JSON.stringify({
                errno: 10091,
                ecode: 'SAFETY_PROTECTION_CSRF',
                error: 'SAFETY_PROTECTION_CSRF',
                entities: ['refreshed-csrf']
              })
            };
          }
          return undefined;
        }
      });
      env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const grades = await env.EgudutTranscriptClient.fetchGrades();
      assert.equal(grades.length, 4);
      assert.equal(state.generation, 1);
      assert.equal(state.startShellCalls, 1);
      assert.equal(state.startPostCalls, 1);
      assert.equal(state.renderGetCalls, 1);
      assert.equal(state.renderPostCalls, 2);
      assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1);
      assert.equal(env.calls.filter((call) => call.url === START_URL).length, 1);
      assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1);
      const posts = env.calls.filter((call) => call.url === RENDER_URL);
      assert.equal(posts.length, 2);
      assert.ok(posts[0].body.includes('csrfToken=render-csrf-1'));
      assert.ok(posts[1].body.includes('csrfToken=refreshed-csrf'));
      for (const post of posts) {
        assert.equal(new URLSearchParams(post.body).get('stepId'), state.lastRenderId);
        assert.equal(post.header.Referer, state.lastRenderUrl);
        assert.ok(post.header.Cookie.includes('SESSION=real-1'));
      }

      const alwaysCsrf = createClientTest({
        post() {
          return {
            responseCode: 200,
            header: {},
            cookies: '',
            result: JSON.stringify({
              errno: 10091,
              ecode: 'SAFETY_PROTECTION_CSRF',
              error: 'SAFETY_PROTECTION_CSRF',
              entities: ['new-token']
            })
          };
        }
      });
      alwaysCsrf.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const alwaysFailure = await rejection(
        alwaysCsrf.env.EgudutTranscriptClient.fetchGrades());
      assert.ok(alwaysFailure instanceof alwaysCsrf.env.JxfwError);
      assert.equal(alwaysFailure.kind, alwaysCsrf.env.JxfwErrorKind.PROTOCOL);
      assert.equal(alwaysFailure.message, '成绩单接口返回错误');
      assert.equal(alwaysCsrf.state.generation, 1);
      assert.equal(alwaysCsrf.state.startShellCalls, 1);
      assert.equal(alwaysCsrf.state.startPostCalls, 1);
      assert.equal(alwaysCsrf.state.renderGetCalls, 1);
      assert.equal(alwaysCsrf.state.renderPostCalls, 2);
      assert.ok(alwaysCsrf.env.calls.filter((call) => call.url === RENDER_URL)[1]
        .body.includes('csrfToken=new-token'));
      assert.ok(alwaysCsrf.env.EgudutSession.getCookie().includes('SESSION=real-1'));

      const noNewToken = createClientTest({
        post() {
          return {
            responseCode: 200,
            header: {},
            cookies: '',
            result: JSON.stringify({
              errno: 10091,
              ecode: 'SAFETY_PROTECTION_CSRF',
              error: 'SAFETY_PROTECTION_CSRF',
              entities: []
            })
          };
        }
      });
      noNewToken.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const noTokenFailure = await rejection(
        noNewToken.env.EgudutTranscriptClient.fetchGrades());
      assert.ok(noTokenFailure instanceof noNewToken.env.JxfwError);
      assert.equal(noTokenFailure.kind, noNewToken.env.JxfwErrorKind.PROTOCOL);
      assert.equal(noNewToken.state.renderPostCalls, 1);
      assert.equal(noNewToken.state.generation, 1);
      assert.equal(noNewToken.state.startShellCalls, 1);
      assert.equal(noNewToken.state.startPostCalls, 1);
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：GET /start 首轮会话失效仅自动重登一次并重取 /start 后 POST 一次', async () => {
    const restoreStorage = installAppStorage();
    try {
      const scenarios = [
        {
          id: 'start-shell-401',
          respond: () => ({
            responseCode: 401, header: {}, cookies: '', result: 'expired'
          })
        },
        {
          id: 'start-shell-login-redirect',
          respond: () => ({
            responseCode: 302,
            header: {
              location: `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}&source=expired-start`
            },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'source=expired-start'
        },
        {
          id: 'start-shell-authserver-redirect',
          respond: () => ({
            responseCode: 303,
            header: { location: `${AUTH_BASE}/authserver/login?service=expired-start` },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'service=expired-start'
        },
        {
          id: 'start-shell-login-page-sms',
          respond: () => ({
            responseCode: 200, header: {}, cookies: '', result: LOGIN_PAGE_WITH_SMS
          })
        }
      ];
      for (const scenario of scenarios) {
        const { state, env } = createClientTest({
          startShell({ state: current }) {
            if (current.startShellCalls === 1) {
              return scenario.respond();
            }
            return undefined;
          }
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const grades = await env.EgudutTranscriptClient.fetchGrades();
        assert.equal(grades.length, 4, scenario.id);
        assert.equal(state.generation, 2, scenario.id);
        assert.equal(state.startShellCalls, 2, scenario.id);
        assert.equal(state.startPostCalls, 1, scenario.id);
        assert.equal(state.renderGetCalls, 1, scenario.id);
        assert.equal(state.renderPostCalls, 1, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 2,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length, 2,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          scenario.id);
        const startShells = env.calls.filter((call) => call.url === START_URL);
        assert.ok(startShells[0].header.Cookie.includes('SESSION=real-1'), scenario.id);
        assert.ok(startShells[1].header.Cookie.includes('SESSION=real-2'), scenario.id);
        assert.ok(!startShells[1].header.Cookie.includes('SESSION=real-1'), scenario.id);
        const renderGet = env.calls.find((call) =>
          call.method === 'GET' && isFormRenderUrl(call.url));
        assert.ok(renderGet, scenario.id);
        assert.equal(renderGet.url, state.lastRenderUrl, scenario.id);
        assert.ok(renderGet.header.Cookie.includes('SESSION=real-2'), scenario.id);
        const renderPost = env.calls.find((call) => call.url === RENDER_URL);
        assert.ok(renderPost.header.Cookie.includes('SESSION=real-2'), scenario.id);
        assert.equal(new URLSearchParams(renderPost.body).get('stepId'),
          state.lastRenderId, scenario.id);
        assert.equal(new URLSearchParams(renderPost.body).get('csrfToken'),
          'render-csrf-1', scenario.id);
        if (scenario.forbiddenFragment) {
          assert.ok(!env.calls.some((call) =>
            call.url.includes(scenario.forbiddenFragment)), scenario.id);
        }
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-2'), scenario.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：拿到动态 render URL 后 GET/POST render 会话失效仅重登一次且不重放 start', async () => {
    const restoreStorage = installAppStorage();
    try {
      const scenarios = [
        {
          id: 'render-get-401',
          stage: 'renderGet',
          respond: () => ({
            responseCode: 401, header: {}, cookies: '', result: 'expired'
          })
        },
        {
          id: 'render-get-login-redirect',
          stage: 'renderGet',
          respond: () => ({
            responseCode: 302,
            header: {
              location: `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}&source=expired-render-get`
            },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'source=expired-render-get'
        },
        {
          id: 'render-get-authserver-redirect',
          stage: 'renderGet',
          respond: () => ({
            responseCode: 303,
            header: { location: `${AUTH_BASE}/authserver/login?service=expired-render-get` },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'service=expired-render-get'
        },
        {
          id: 'render-get-login-page-sms',
          stage: 'renderGet',
          respond: () => ({
            responseCode: 200, header: {}, cookies: '', result: LOGIN_PAGE_WITH_SMS
          })
        },
        {
          id: 'render-post-401',
          stage: 'renderPost',
          respond: () => ({
            responseCode: 401, header: {}, cookies: '', result: 'expired'
          })
        },
        {
          id: 'render-post-login-redirect',
          stage: 'renderPost',
          respond: () => ({
            responseCode: 303,
            header: {
              location: `${BASE}/infoplus/login?retUrl=${encodeURIComponent(START_URL)}&source=expired-render-post`
            },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'source=expired-render-post'
        },
        {
          id: 'render-post-authserver-redirect',
          stage: 'renderPost',
          respond: () => ({
            responseCode: 303,
            header: { location: `${AUTH_BASE}/authserver/login?service=expired-render-post` },
            cookies: '',
            result: ''
          }),
          forbiddenFragment: 'service=expired-render-post'
        },
        {
          id: 'render-post-login-page-sms',
          stage: 'renderPost',
          respond: () => ({
            responseCode: 200, header: {}, cookies: '', result: LOGIN_PAGE_WITH_SMS
          })
        },
        {
          id: 'render-post-user-login-required',
          stage: 'renderPost',
          respond: () => ({
            responseCode: 200,
            header: {},
            cookies: '',
            result: JSON.stringify({
              errno: 10090,
              ecode: 'USER_LOGIN_REQUIRED',
              error: 'PRIVATE-RAW-VALUE'
            })
          })
        }
      ];
      for (const scenario of scenarios) {
        const config = scenario.stage === 'renderGet'
          ? {
            shell({ state: current }) {
              if (current.renderGetCalls === 1) {
                return scenario.respond();
              }
              return undefined;
            }
          }
          : {
            post({ state: current }) {
              if (current.renderPostCalls === 1) {
                return scenario.respond();
              }
              return undefined;
            }
          };
        const { state, env } = createClientTest(config);
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const grades = await env.EgudutTranscriptClient.fetchGrades();
        assert.equal(grades.length, 4, scenario.id);
        assert.equal(state.generation, 2, scenario.id);
        assert.equal(state.startShellCalls, 1, scenario.id);
        assert.equal(state.startPostCalls, 1, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 2,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length, 1,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          scenario.id);
        const renderUrl = state.lastRenderUrl;
        const renderId = state.lastRenderId;
        const renderGets = env.calls.filter((call) =>
          call.method === 'GET' && isFormRenderUrl(call.url));
        assert.equal(renderGets.length, 2, scenario.id);
        assert.equal(renderGets[0].url, renderUrl, scenario.id);
        assert.equal(renderGets[1].url, renderUrl, scenario.id);
        assert.ok(renderGets[0].header.Cookie.includes('SESSION=real-1'), scenario.id);
        assert.ok(renderGets[1].header.Cookie.includes('SESSION=real-2'), scenario.id);
        assert.ok(!renderGets[1].header.Cookie.includes('SESSION=real-1'), scenario.id);
        const renderPosts = env.calls.filter((call) => call.url === RENDER_URL);
        if (scenario.stage === 'renderGet') {
          assert.equal(state.renderPostCalls, 1, scenario.id);
          assert.equal(renderPosts.length, 1, scenario.id);
          assert.ok(renderPosts[0].header.Cookie.includes('SESSION=real-2'), scenario.id);
          assert.equal(new URLSearchParams(renderPosts[0].body).get('csrfToken'),
            'render-csrf-2', scenario.id);
        } else {
          assert.equal(state.renderPostCalls, 2, scenario.id);
          assert.equal(renderPosts.length, 2, scenario.id);
          assert.ok(renderPosts[0].header.Cookie.includes('SESSION=real-1'), scenario.id);
          assert.ok(renderPosts[1].header.Cookie.includes('SESSION=real-2'), scenario.id);
          assert.equal(new URLSearchParams(renderPosts[0].body).get('csrfToken'),
            'render-csrf-1', scenario.id);
          assert.equal(new URLSearchParams(renderPosts[1].body).get('csrfToken'),
            'render-csrf-2', scenario.id);
        }
        for (const post of renderPosts) {
          assert.equal(post.header.Referer, renderUrl, scenario.id);
          assert.equal(new URLSearchParams(post.body).get('stepId'), renderId,
            scenario.id);
        }
        if (scenario.forbiddenFragment) {
          assert.ok(!env.calls.some((call) =>
            call.url.includes(scenario.forbiddenFragment)), scenario.id);
        }
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-2'), scenario.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：GET /start 已用掉重登额度后 render 会话失效失败关闭不再登录', async () => {
    const restoreStorage = installAppStorage();
    try {
      for (const stage of ['renderGet', 'renderPost']) {
        const config = {
          startShell({ state: current }) {
            if (current.startShellCalls === 1) {
              return { responseCode: 401, header: {}, cookies: '', result: 'expired' };
            }
            return undefined;
          }
        };
        if (stage === 'renderGet') {
          config.shell = () => ({
            responseCode: 401, header: {}, cookies: '', result: 'expired'
          });
        } else {
          config.post = () => ({
            responseCode: 401, header: {}, cookies: '', result: 'expired'
          });
        }
        const { state, env } = createClientTest(config);
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, stage);
        assert.equal(failure.kind, env.JxfwErrorKind.SESSION, stage);
        assert.equal(failure.message, '成绩单会话已失效，请重新登录', stage);
        assert.equal(state.generation, 2, stage);
        assert.equal(state.startShellCalls, 2, stage);
        assert.equal(state.startPostCalls, 1, stage);
        assert.equal(state.renderGetCalls, 1, stage);
        assert.equal(state.renderPostCalls, stage === 'renderPost' ? 1 : 0, stage);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 2, stage);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length, 2, stage);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          stage);
        assert.equal(env.EgudutSession.getCookie(), '', stage);
        assert.equal(env.EgudutSession.isLoggedIn(), false, stage);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：重登后仍登录失效保持失败关闭且不无限重试', async () => {
    const restoreStorage = installAppStorage();
    try {
      const startScenarios = [
        {
          id: 'start-still-401',
          response: () => ({ responseCode: 401, header: {}, cookies: '', result: 'expired' })
        },
        {
          id: 'start-still-login-page',
          response: () => ({
            responseCode: 200, header: {}, cookies: '', result: LOGIN_PAGE_WITH_SMS
          })
        }
      ];
      for (const scenario of startScenarios) {
        const { state, env } = createClientTest({
          startShell: () => scenario.response()
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, scenario.id);
        assert.equal(failure.kind, env.JxfwErrorKind.SESSION, scenario.id);
        assert.notEqual(failure.kind, env.JxfwErrorKind.SMS, scenario.id);
        assert.equal(state.generation, 2, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 2,
          scenario.id);
        assert.equal(state.startShellCalls, 2, scenario.id);
        assert.equal(state.startPostCalls, 0, scenario.id);
        assert.equal(state.renderGetCalls, 0, scenario.id);
        assert.equal(state.renderPostCalls, 0, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 0,
          scenario.id);
        assert.equal(env.EgudutSession.getCookie(), '', scenario.id);
        assert.equal(env.EgudutSession.isLoggedIn(), false, scenario.id);
      }

      const renderGetScenarios = [
        {
          id: 'render-get-still-401',
          response: () => ({ responseCode: 401, header: {}, cookies: '', result: 'expired' })
        },
        {
          id: 'render-get-still-login-page',
          response: () => ({
            responseCode: 200, header: {}, cookies: '', result: LOGIN_PAGE_WITH_SMS
          })
        }
      ];
      for (const scenario of renderGetScenarios) {
        const { state, env } = createClientTest({
          shell: () => scenario.response()
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, scenario.id);
        assert.equal(failure.kind, env.JxfwErrorKind.SESSION, scenario.id);
        assert.notEqual(failure.kind, env.JxfwErrorKind.SMS, scenario.id);
        assert.equal(state.generation, 2, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 2,
          scenario.id);
        assert.equal(state.startShellCalls, 1, scenario.id);
        assert.equal(state.startPostCalls, 1, scenario.id);
        assert.equal(state.renderGetCalls, 2, scenario.id);
        assert.equal(state.renderPostCalls, 0, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length, 1,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          scenario.id);
        assert.equal(env.EgudutSession.getCookie(), '', scenario.id);
        assert.equal(env.EgudutSession.isLoggedIn(), false, scenario.id);
      }

      const renderPostScenarios = [
        {
          id: 'render-post-still-401',
          response: () => ({ responseCode: 401, header: {}, cookies: '', result: 'expired' })
        },
        {
          id: 'render-post-still-login-page',
          response: () => ({
            responseCode: 200, header: {}, cookies: '', result: LOGIN_PAGE_WITH_SMS
          })
        },
        {
          id: 'render-post-still-user-login-required',
          response: () => ({
            responseCode: 200,
            header: {},
            cookies: '',
            result: JSON.stringify({
              errno: 10090,
              ecode: 'USER_LOGIN_REQUIRED',
              error: 'USER_LOGIN_REQUIRED'
            })
          })
        }
      ];
      for (const scenario of renderPostScenarios) {
        const { state, env } = createClientTest({
          post: () => scenario.response()
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, scenario.id);
        assert.equal(failure.kind, env.JxfwErrorKind.SESSION, scenario.id);
        assert.notEqual(failure.kind, env.JxfwErrorKind.SMS, scenario.id);
        assert.equal(state.generation, 2, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 2,
          scenario.id);
        assert.equal(state.startShellCalls, 1, scenario.id);
        assert.equal(state.startPostCalls, 1, scenario.id);
        assert.equal(state.renderGetCalls, 2, scenario.id);
        assert.equal(state.renderPostCalls, 2, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length, 1,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          scenario.id);
        assert.equal(env.EgudutSession.getCookie(), '', scenario.id);
        assert.equal(env.EgudutSession.isLoggedIn(), false, scenario.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：登录页含短信输入框按登录页处理而非 SMS 错误', async () => {
    const restoreStorage = installAppStorage();
    try {
      const { state, env } = createClientTest({
        startShell({ state: current }) {
          if (current.startShellCalls === 1) {
            return {
              responseCode: 200,
              header: {},
              cookies: '',
              result: LOGIN_PAGE_WITH_SMS
            };
          }
          return undefined;
        }
      });
      env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const grades = await env.EgudutTranscriptClient.fetchGrades();
      assert.equal(grades.length, 4);
      assert.equal(state.generation, 2);
      assert.equal(state.startShellCalls, 2);
      assert.equal(state.startPostCalls, 1);
      assert.equal(state.renderGetCalls, 1);
      assert.equal(state.renderPostCalls, 1);

      const failing = createClientTest({
        startShell() {
          return {
            responseCode: 200,
            header: {},
            cookies: '',
            result: LOGIN_PAGE_WITH_SMS
          };
        }
      });
      failing.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const failure = await rejection(failing.env.EgudutTranscriptClient.fetchGrades());
      assert.ok(failure instanceof failing.env.JxfwError);
      assert.equal(failure.kind, failing.env.JxfwErrorKind.SESSION);
      assert.notEqual(failure.kind, failing.env.JxfwErrorKind.SMS);
      assert.equal(failing.state.generation, 2);
      assert.equal(failing.state.startShellCalls, 2);
      assert.equal(failing.state.startPostCalls, 0);
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：403 与业务 ACCESS_DENIED/拒绝页不视为会话失效且不重登', async () => {
    const restoreStorage = installAppStorage();
    try {
      const scenarios = [
        {
          id: 'start-shell-403',
          config: {
            startShell: () => ({ responseCode: 403, header: {}, cookies: '', result: 'denied' })
          },
          message: '无权访问成绩单服务（HTTP 403）',
          startShellCalls: 1,
          startPostCalls: 0,
          renderGetCalls: 0,
          renderPostCalls: 0
        },
        {
          id: 'start-post-403',
          config: {
            startPost: () => ({ responseCode: 403, header: {}, cookies: '', result: 'denied' })
          },
          message: '无权访问成绩单服务（HTTP 403）',
          startShellCalls: 1,
          startPostCalls: 1,
          renderGetCalls: 0,
          renderPostCalls: 0
        },
        {
          id: 'render-get-403',
          config: {
            shell: () => ({ responseCode: 403, header: {}, cookies: '', result: 'denied' })
          },
          message: '无权访问成绩单服务（HTTP 403）',
          startShellCalls: 1,
          startPostCalls: 1,
          renderGetCalls: 1,
          renderPostCalls: 0
        },
        {
          id: 'render-post-403',
          config: {
            post: () => ({ responseCode: 403, header: {}, cookies: '', result: 'denied' })
          },
          message: '无权访问成绩单服务（HTTP 403）',
          startShellCalls: 1,
          startPostCalls: 1,
          renderGetCalls: 1,
          renderPostCalls: 1
        },
        {
          id: 'render-post-access-denied',
          config: {
            post: () => ({
              responseCode: 200,
              header: {},
              cookies: '',
              result: JSON.stringify({
                errno: 10092,
                ecode: 'ACCESS_DENIED',
                error: 'ACCESS_DENIED'
              })
            })
          },
          message: '学校办事大厅暂不允许读取成绩单表单',
          startShellCalls: 1,
          startPostCalls: 1,
          renderGetCalls: 1,
          renderPostCalls: 1
        },
        {
          id: 'render-post-business-error',
          config: {
            post: () => ({
              responseCode: 200,
              header: {},
              cookies: '',
              result: JSON.stringify({
                errno: 10093,
                ecode: 'START_DENIED',
                error: 'PRIVATE-RAW-VALUE'
              })
            })
          },
          message: '成绩单接口返回错误',
          startShellCalls: 1,
          startPostCalls: 1,
          renderGetCalls: 1,
          renderPostCalls: 1,
          rawMarker: 'PRIVATE-RAW-VALUE'
        },
        {
          id: 'start-shell-invalid-with-rejection-text',
          config: {
            startShell: () => ({
              responseCode: 200,
              header: {},
              cookies: '',
              result: '<html><body><script>var ecode="ACCESS_DENIED";</script>'
                + '<p>当前暂不能发起申请：PRIVATE-RAW-VALUE</p></body></html>'
            })
          },
          message: '成绩单启动页信息无效，请稍后重试',
          startShellCalls: 1,
          startPostCalls: 0,
          renderGetCalls: 0,
          renderPostCalls: 0,
          rawMarker: 'PRIVATE-RAW-VALUE'
        }
      ];
      for (const scenario of scenarios) {
        const { state, env } = createClientTest(scenario.config);
        env.EgudutSession.setCookie('SESSION=existing-session');
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, scenario.id);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, scenario.id);
        assert.equal(failure.message, scenario.message, scenario.id);
        if (scenario.rawMarker) {
          assert.ok(!failure.message.includes(scenario.rawMarker), scenario.id);
        }
        assert.equal(state.generation, 1, scenario.id);
        assert.equal(state.startShellCalls, scenario.startShellCalls, scenario.id);
        assert.equal(state.startPostCalls, scenario.startPostCalls, scenario.id);
        assert.equal(state.renderGetCalls, scenario.renderGetCalls, scenario.id);
        assert.equal(state.renderPostCalls, scenario.renderPostCalls, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1,
          `${scenario.id} 不得重登`);
        assert.equal(env.calls.filter((call) => call.url === START_URL).length,
          scenario.startShellCalls, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length,
          scenario.startPostCalls, scenario.id);
        const keptSession = env.EgudutSession.getCookie();
        assert.ok(keptSession.includes('SESSION=real-1'), scenario.id);
        assert.ok(cookieNames(keptSession).every((name) =>
          name === 'SESSION' || name === 'INGRESSCOOKIE'), scenario.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：GET render 业务拒绝页即使含完整 CSRF/动态步骤也不得 POST', async () => {
    const restoreStorage = installAppStorage();
    try {
      const pages = [
        {
          id: 'access-denied',
          message: '成绩单明确业务拒绝或暂不能发起',
          make: (stepId) => '<html><head><meta itemprop="csrfToken" itemscope="csrfToken" content="csrf-x"></head>'
            + `<body><script>var formStepId = ${stepId}; var ecode="ACCESS_DENIED";</script></body></html>`
        },
        {
          id: 'cannot-start',
          message: '成绩单明确业务拒绝或暂不能发起',
          make: (stepId) => '<html><head><meta itemprop="csrfToken" itemscope="csrfToken" content="csrf-x"></head>'
            + `<body><script>var formStepId = ${stepId};</script><p>当前暂不能发起申请 PRIVATE-RAW-VALUE</p></body></html>`
        },
        {
          id: 'draft',
          message: '成绩单已有未完成或草稿申请',
          make: (stepId) => '<html><head><meta itemprop="csrfToken" itemscope="csrfToken" content="csrf-x"></head>'
            + `<body><script>var formStepId = ${stepId};</script><p>您已有未完成申请 PRIVATE-RAW-VALUE</p></body></html>`
        }
      ];
      for (const page of pages) {
        const { state, env } = createClientTest({
          shell({ state: current }) {
            return {
              responseCode: 200,
              header: {},
              cookies: '',
              result: page.make(current.lastRenderId)
            };
          }
        });
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError,
          '包含可解析表单字段的业务拒绝页仍必须失败关闭，不得 POST');
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, page.id);
        assert.equal(failure.message, page.message, page.id);
        assert.ok(!failure.message.includes('PRIVATE-RAW-VALUE'), page.id);
        assert.equal(state.generation, 1, page.id);
        assert.equal(state.startShellCalls, 1, page.id);
        assert.equal(state.startPostCalls, 1, page.id);
        assert.equal(state.renderGetCalls, 1, page.id);
        assert.equal(state.renderPostCalls, 0, page.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1, page.id);
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-1'), page.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：错误表单结构、伪造步骤、冲突与 URL 不匹配均失败关闭', async () => {
    const restoreStorage = installAppStorage();
    try {
      const scenarios = [
        {
          id: 'missing-csrf',
          message: '成绩单页面缺少校验信息',
          make: (stepId) => `<script>var formStepId = ${stepId};</script>`
        },
        {
          id: 'empty-body',
          message: '成绩单页面内容为空白',
          make: () => ''
        },
        {
          id: 'forged-step',
          message: '成绩单页面结构已变化，请稍后重试',
          make: () => '<meta name="csrfToken" content="csrf-x">'
            + '<script>var formStepId = 999999;</script>'
        },
        {
          id: 'step-conflict',
          message: '成绩单页面缺少步骤信息',
          make: () => '<meta name="csrfToken" content="csrf-x">'
            + '<script>var formStepId = 111;</script>'
            + '<script>var formStepId = 222;</script>'
        },
        {
          id: 'csrf-conflict',
          message: '成绩单页面缺少校验信息',
          make: (stepId) => '<meta name="csrfToken" content="csrf-x">'
            + '<input type="hidden" name="csrfToken" value="csrf-y">'
            + `<script>var formStepId = ${stepId};</script>`
        },
        {
          id: 'fixture-step-url-mismatch',
          message: '成绩单页面结构已变化，请稍后重试',
          make: () => fixture('egudut-transcript-shell.sample.html')
        }
      ];
      for (const scenario of scenarios) {
        const { state, env } = createClientTest({
          shell({ state: current }) {
            return {
              responseCode: 200,
              header: {},
              cookies: '',
              result: scenario.make(current.lastRenderId)
            };
          }
        });
        env.EgudutSession.setCookie('SESSION=existing-session');
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, scenario.id);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, scenario.id);
        assert.equal(failure.message, scenario.message, scenario.id);
        assert.equal(state.generation, 1, scenario.id);
        assert.equal(state.startShellCalls, 1, scenario.id);
        assert.equal(state.startPostCalls, 1, scenario.id);
        assert.equal(state.renderGetCalls, 1, scenario.id);
        assert.equal(state.renderPostCalls, 0, scenario.id);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1,
          scenario.id);
        assert.equal(env.calls.filter((call) => call.url === START_POST_URL).length, 1,
          scenario.id);
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-1'), scenario.id);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：render GET/POST 非官方、非 HTTPS 与异常官方跳转均不携带 Cookie 访问目标', async () => {
    const restoreStorage = installAppStorage();
    try {
      const getTargets = [
        'https://evil.example.com/infoplus/form/881001/render',
        'http://e.gdut.edu.cn/infoplus/form/881001/render',
        '//evil.example.com/infoplus/form/881001/render',
        'https://e.gdut.edu.cn.evil.example.com/steal',
        'https://user@e.gdut.edu.cn/steal',
        'https://e.gdut.edu.cn:444/steal',
        `${BASE}/infoplus/form/881001/render/extra`,
        `${BASE}/infoplus/form/0/render`,
        `${BASE}/infoplus/form/abc/render`,
        `${BASE}/infoplus/form/881001/render?x=1#frag`,
        `${BASE}/infoplus/form/881001/start`,
        `${BASE}/taskcenter/wall/endpoint`,
        `${AUTH_BASE}/authserver/other`
      ];
      for (const target of getTargets) {
        const { state, env } = createClientTest({
          shell({ state: current }) {
            if (current.renderGetCalls === 1) {
              return {
                responseCode: 303,
                header: { location: target },
                cookies: '',
                result: ''
              };
            }
            return undefined;
          }
        });
        env.EgudutSession.setCookie('SESSION=existing-session');
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, `GET ${target}`);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, `GET ${target}`);
        assert.equal(failure.message, '成绩单页面返回了非预期的官方地址', `GET ${target}`);
        assert.equal(state.generation, 1, `GET ${target}`);
        assert.equal(state.startShellCalls, 1, `GET ${target}`);
        assert.equal(state.startPostCalls, 1, `GET ${target}`);
        assert.equal(state.renderGetCalls, 1, `GET ${target}`);
        assert.equal(state.renderPostCalls, 0, `GET ${target}`);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1,
          `GET ${target} 不得重登`);
        const renderGetIndex = env.calls.findIndex((call) =>
          call.method === 'GET' && isFormRenderUrl(call.url));
        assert.ok(renderGetIndex >= 0, `GET ${target}`);
        assert.ok(!env.calls.slice(renderGetIndex + 1)
          .some((call) => call.url === target), `GET ${target}`);
        assert.ok(env.calls.every((call) => call.url.startsWith(BASE) ||
          call.url.startsWith(AUTH_BASE)), `GET ${target}`);
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-1'), `GET ${target}`);
      }

      const postTargets = [
        'https://evil.example.com/infoplus/interface/render',
        'http://e.gdut.edu.cn/taskcenter/wall/endpoint',
        `${BASE}/infoplus/form/882002/render`,
        `${BASE}/taskcenter/other`,
        `${AUTH_BASE}/authserver/other`
      ];
      for (const badTarget of postTargets) {
        const { state, env } = createClientTest({
          post() {
            return {
              responseCode: 303,
              header: { location: badTarget },
              cookies: '',
              result: ''
            };
          }
        });
        env.EgudutSession.setCookie('SESSION=existing-session');
        env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
        const failure = await rejection(env.EgudutTranscriptClient.fetchGrades());
        assert.ok(failure instanceof env.JxfwError, `POST ${badTarget}`);
        assert.equal(failure.kind, env.JxfwErrorKind.PROTOCOL, `POST ${badTarget}`);
        assert.equal(failure.message, '成绩单接口返回了异常跳转', `POST ${badTarget}`);
        assert.equal(state.generation, 1, `POST ${badTarget}`);
        assert.equal(state.startShellCalls, 1, `POST ${badTarget}`);
        assert.equal(state.startPostCalls, 1, `POST ${badTarget}`);
        assert.equal(state.renderGetCalls, 1, `POST ${badTarget}`);
        assert.equal(state.renderPostCalls, 1, `POST ${badTarget}`);
        assert.equal(env.calls.filter((call) => call.url === LANDING_URL).length, 1,
          `POST ${badTarget}`);
        assert.ok(!env.calls.some((call) => call.url === badTarget),
          `POST ${badTarget} 不得请求跳转目标`);
        assert.ok(env.calls.every((call) => call.url.startsWith(BASE) ||
          call.url.startsWith(AUTH_BASE)), `POST ${badTarget}`);
        assert.ok(env.EgudutSession.getCookie().includes('SESSION=real-1'),
          `POST ${badTarget}`);
      }
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：客户端路由白名单拒绝非法路径且不携带 Cookie 请求', async () => {
    const env = createTranscriptEnv(async () => {
      throw new Error('白名单拒绝时不得发出网络请求');
    });
    env.EgudutSession.setCookie('SESSION=secret-session; INGRESSCOOKIE=secret-ingress');
    const Client = env.EgudutTranscriptClient;
    assert.equal(Client.isAllowedRequest('GET', START_URL), true);
    assert.equal(Client.isAllowedRequest('GET', renderUrlFor('812345')), true);
    assert.equal(Client.isAllowedRequest('GET',
      renderUrlFor('812345', '?from=start&next=/infoplus/form/222/render')), true);
    assert.equal(Client.isAllowedRequest('POST', START_POST_URL), true);
    assert.equal(Client.isAllowedRequest('POST', RENDER_URL), true);

    const rejected = [
      ['GET', `${START_URL}?x=1`],
      ['GET', `${START_URL}#frag`],
      ['GET', `${START_URL}/`],
      ['GET', `${START_URL}/extra`],
      ['GET', `${BASE}/infoplus/form/BKSZWCJD/start/`],
      ['GET', `${BASE}/infoplus/form/BKSZWCJD/start?x=1`],
      ['GET', renderUrlFor('0')],
      ['GET', `${BASE}/infoplus/form/0123/render`],
      ['GET', `${BASE}/infoplus/form/abc/render`],
      ['GET', `${BASE}/infoplus/form//render`],
      ['GET', renderUrlFor('812345', '/extra')],
      ['GET', `${renderUrlFor('812345')}/`],
      ['GET', `${renderUrlFor('812345')}#frag`],
      ['GET', `${renderUrlFor('812345')}?x=1#frag`],
      ['GET', `${renderUrlFor('812345')}?x=1 2`],
      ['GET', `${renderUrlFor('812345')}?x=1\\2`],
      ['GET', `${BASE}/infoplus/form/812345/render\\extra`],
      ['GET', `${BASE}/infoplus/form/812345/start`],
      ['GET', `${BASE}/infoplus/form/BKSZWCJD/render`],
      ['GET', START_POST_URL],
      ['GET', RENDER_URL],
      ['GET', `${BASE}/infoplus/oauth2/authorize?response_type=code`],
      ['GET', LANDING_URL],
      ['GET', ENDPOINT_URL],
      ['GET', APPS_URL],
      ['GET', START_REFERER],
      ['GET', `${AUTH_BASE}/authserver/login`],
      ['GET', 'https://evil.example.com/infoplus/form/812345/render'],
      ['GET', 'http://e.gdut.edu.cn/infoplus/form/812345/render'],
      ['GET', '//e.gdut.edu.cn/infoplus/form/812345/render'],
      ['GET', 'https://user@e.gdut.edu.cn/infoplus/form/812345/render'],
      ['GET', 'https://e.gdut.edu.cn:444/infoplus/form/812345/render'],
      ['GET', 'https://e.gdut.edu.cn.evil.example.com/infoplus/form/812345/render'],
      ['GET', 'https://e.gdut.edu.cn@evil.example.com/infoplus/form/812345/render'],
      ['POST', `${START_POST_URL}?x=1`],
      ['POST', `${START_POST_URL}#frag`],
      ['POST', `${START_POST_URL}/`],
      ['POST', `${START_POST_URL}/extra`],
      ['POST', `${RENDER_URL}?x=1`],
      ['POST', `${RENDER_URL}#frag`],
      ['POST', `${RENDER_URL}/`],
      ['POST', renderUrlFor('812345')],
      ['POST', START_URL],
      ['POST', ENDPOINT_URL],
      ['POST', APPS_URL],
      ['POST', `${AUTH_BASE}/authserver/login`],
      ['POST', 'https://evil.example.com/infoplus/interface/start'],
      ['POST', 'https://evil.example.com/infoplus/interface/render'],
      ['POST', 'http://e.gdut.edu.cn/infoplus/interface/start'],
      ['POST', 'http://e.gdut.edu.cn/infoplus/interface/render'],
      ['POST', 'https://user@e.gdut.edu.cn/infoplus/interface/start'],
      ['POST', 'https://e.gdut.edu.cn:444/infoplus/interface/render'],
      ['POST', `${START_POST_URL}\\extra`],
      ['POST', `${RENDER_URL}?x=1#y`]
    ];
    for (const [method, url] of rejected) {
      assert.equal(Client.isAllowedRequest(method, url), false, `${method} ${url}`);
      await assert.rejects(Client.request(method, url),
        (error) => error instanceof env.JxfwError &&
          error.kind === env.JxfwErrorKind.PROTOCOL,
        `${method} ${url}`);
      assert.equal(env.calls.length, 0, `${method} ${url}`);
    }
    for (const referer of [
      'https://evil.example.com/',
      'http://e.gdut.edu.cn/',
      '//evil.example.com/',
      'https://e.gdut.edu.cn.evil.example.com/'
    ]) {
      await assert.rejects(Client.request('GET', START_URL, '', '', referer),
        (error) => error instanceof env.JxfwError &&
          error.kind === env.JxfwErrorKind.PROTOCOL,
        referer);
      await assert.rejects(Client.request('POST', RENDER_URL, '', '', referer),
        (error) => error instanceof env.JxfwError &&
          error.kind === env.JxfwErrorKind.PROTOCOL,
        referer);
      assert.equal(env.calls.length, 0, referer);
    }
  }],

  ['成绩单：客户端路由白名单允许动态 render 安全 query 且拒绝 hash/额外路径', async () => {
    const env = createTranscriptEnv(async () => {
      throw new Error('白名单拒绝时不得发出网络请求');
    });
    env.EgudutSession.setCookie('SESSION=secret-session; INGRESSCOOKIE=secret-ingress');
    const Client = env.EgudutTranscriptClient;
    const baseRender = renderUrlFor('812345');
    for (const allowed of [
      `${baseRender}?x=1`,
      `${baseRender}?`,
      `${baseRender}?from=start&next=/infoplus/form/222/render`
    ]) {
      assert.equal(Client.isAllowedRequest('GET', allowed), true, allowed);
    }
    const rejected = [
      `${baseRender}#frag`,
      `${baseRender}?x=1#frag`,
      `${baseRender}?x=1#`,
      `${baseRender}?x=1\\2`,
      `${baseRender}/extra`,
      `${baseRender}/extra?x=1`,
      renderUrlFor('0', '?x=1'),
      `${BASE}/infoplus/form/012/render?x=1`,
      `${BASE}/infoplus/form/abc/render?x=1`,
      `${START_URL}?x=1`,
      `${START_URL}#frag`
    ];
    for (const url of rejected) {
      assert.equal(Client.isAllowedRequest('GET', url), false, url);
      await assert.rejects(Client.request('GET', url),
        (error) => error instanceof env.JxfwError &&
          error.kind === env.JxfwErrorKind.PROTOCOL,
        url);
      assert.equal(env.calls.length, 0, url);
    }
  }],

  ['成绩单：认证缺失/失败清理旧会话，重登失败后保持失败关闭', async () => {
    const restoreStorage = installAppStorage();
    try {
      const missing = createClientTest({ credentials: null });
      missing.env.EgudutSession.setCookie('SESSION=stale-old');
      missing.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      await assert.rejects(missing.env.EgudutTranscriptClient.fetchGrades(),
        (error) => error instanceof missing.env.JxfwError &&
          error.kind === missing.env.JxfwErrorKind.CREDENTIALS &&
          error.message === '请先登录教务后再查询成绩单');
      assert.equal(missing.env.calls.length, 0);
      assert.equal(missing.env.EgudutSession.getCookie(), '');

      const loginFailure = createClientTest({
        loginHook(url) {
          if (url === APPS_URL) {
            return {
              responseCode: 200,
              header: {},
              cookies: '',
              result: JSON.stringify({ errno: 1, entities: [{ code: 'BKSZWCJD' }] })
            };
          }
          return undefined;
        }
      });
      loginFailure.env.EgudutSession.setCookie('SESSION=stale-old');
      loginFailure.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const loginFailureError = await rejection(
        loginFailure.env.EgudutTranscriptClient.fetchGrades());
      assert.ok(loginFailureError instanceof loginFailure.env.JxfwError);
      assert.equal(loginFailureError.kind, loginFailure.env.JxfwErrorKind.PROTOCOL);
      assert.equal(loginFailureError.message, '成绩单服务当前不可用');
      assert.equal(loginFailure.env.EgudutSession.getCookie(), '');
      assert.equal(loginFailure.state.startShellCalls, 0);
      assert.equal(loginFailure.state.startPostCalls, 0);
      assertNoStartCalls(loginFailure.env);

      const reloginFailure = createClientTest({
        startShell({ state: current }) {
          if (current.startShellCalls === 1) {
            return { responseCode: 401, header: {}, cookies: '', result: 'expired' };
          }
          return undefined;
        },
        initState(state) {
          state.loginHook = (url, options, current) => {
            if (url === LANDING_URL && current.generation === 1) {
              return { responseCode: 200, header: {}, cookies: '', result: 'bad' };
            }
            return undefined;
          };
        }
      });
      reloginFailure.env.EgudutSession.setCookie('SESSION=stale-old');
      reloginFailure.env.JxfwSession.setCookie('JSESSIONID=jxfw-only-cookie', '3124000000');
      const reloginError = await rejection(
        reloginFailure.env.EgudutTranscriptClient.fetchGrades());
      assert.ok(reloginError instanceof reloginFailure.env.JxfwError);
      assert.equal(reloginError.kind, reloginFailure.env.JxfwErrorKind.PROTOCOL);
      assert.equal(reloginError.message, '办事大厅入口不可用');
      assert.equal(reloginFailure.env.EgudutSession.getCookie(), '');
      assert.equal(reloginFailure.state.startShellCalls, 1);
      assert.equal(reloginFailure.state.startPostCalls, 0);
      assert.equal(reloginFailure.env.calls.filter((call) =>
        call.url === LANDING_URL).length, 2);
      assert.equal(reloginFailure.env.calls.filter((call) =>
        call.url === START_POST_URL).length, 0);
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：并发与账号世代切换不污染新账号会话与请求', async () => {
    const restoreStorage = installAppStorage();
    try {
      let oldAppsStarted;
      const oldAppsStartedPromise = new Promise((resolve) => {
        oldAppsStarted = resolve;
      });
      let releaseOldApps;
      const oldAppsGate = new Promise((resolve) => {
        releaseOldApps = resolve;
      });
      const state = {
        generation: 0,
        startShellCalls: 0,
        startPostCalls: 0,
        renderGetCalls: 0,
        renderPostCalls: 0,
        lastRenderId: '',
        lastRenderUrl: '',
        renderUrls: []
      };
      state.loginHook = async (url, options, current) => {
        if (url === APPS_URL && current.generation === 1) {
          oldAppsStarted();
          await oldAppsGate;
        }
        return undefined;
      };
      const env = createTranscriptEnv(createTranscriptResponder(state, {}), {
        credentials: { username: 'old-account', password: 'old-password' }
      });
      env.JxfwSession.setCookie('JSESSIONID=old-jxfw-cookie', 'old-account');
      const oldEpoch = env.JxfwSession.epoch();

      const oldPromise = env.EgudutTranscriptClient.fetchGrades();
      await oldAppsStartedPromise;

      env.JxfwSession.setCookie('JSESSIONID=new-jxfw-cookie', 'new-account');
      assert.equal(env.JxfwSession.epoch(), oldEpoch + 1);
      env.credentialsState.value = { username: 'new-account', password: 'new-password' };
      const callsAtSwitch = env.calls.length;

      const newGrades = await env.EgudutTranscriptClient.fetchGrades();
      assert.equal(newGrades.length, 4);
      assert.equal(state.generation, 2);
      assert.equal(state.startShellCalls, 1);
      assert.equal(state.startPostCalls, 1);
      assert.equal(state.renderGetCalls, 1);
      assert.equal(state.renderPostCalls, 1);
      const newSession = env.EgudutSession.getCookie();
      assert.ok(newSession.includes('SESSION=real-2'), newSession);
      assert.ok(!newSession.includes('SESSION=real-1'), newSession);

      releaseOldApps();
      const oldFailure = await rejection(oldPromise);
      assert.ok(oldFailure instanceof env.JxfwError);
      assert.equal(oldFailure.kind, env.JxfwErrorKind.CREDENTIALS);
      assert.equal(oldFailure.message, '登录账号已变化，请重新操作');
      assert.equal(env.EgudutSession.getCookie(), newSession,
        '旧世代任务失败不得清除或覆盖新账号会话');

      const authPosts = env.calls.filter((call) =>
        call.url.startsWith(`${AUTH_BASE}/authserver/login`) && call.method === 'POST');
      assert.equal(authPosts.length, 2);
      assert.ok(authPosts[0].body.includes('username=old-account'));
      assert.ok(authPosts[1].body.includes('username=new-account'));
      const startShells = env.calls.filter((call) =>
        call.url === START_URL && call.method === 'GET');
      assert.equal(startShells.length, 1);
      assert.ok(startShells[0].header.Cookie.includes('SESSION=real-2'));
      const startPosts = env.calls.filter((call) =>
        call.url === START_POST_URL && call.method === 'POST');
      assert.equal(startPosts.length, 1);
      assert.ok(startPosts[0].header.Cookie.includes('SESSION=real-2'));
      assert.ok(!startPosts[0].header.Cookie.includes('SESSION=real-1'));
      const renderGets = env.calls.filter((call) =>
        call.method === 'GET' && isFormRenderUrl(call.url));
      assert.equal(renderGets.length, 1);
      assert.ok(renderGets[0].header.Cookie.includes('SESSION=real-2'));
      const renderPosts = env.calls.filter((call) => call.url === RENDER_URL);
      assert.equal(renderPosts.length, 1);
      assert.ok(renderPosts[0].header.Cookie.includes('SESSION=real-2'));
      assert.ok(env.calls.slice(callsAtSwitch).every((call) =>
        call.url.startsWith(BASE) || call.url.startsWith(AUTH_BASE)));
    } finally {
      restoreStorage();
    }
  }],

  ['个人数据缓存：72 小时边界、非法与未来时间戳', async () => {
    const loader = createLoader();
    const cache = loader.load('common/PersonalDataCache');
    const ttl = cache.PERSONAL_DATA_CACHE_TTL_MS;
    assert.equal(ttl, 72 * 60 * 60 * 1000);
    const now = 1800000000000;
    assert.equal(cache.isRecentPersonalData(now, now), true);
    assert.equal(cache.isRecentPersonalData(now - ttl + 1, now), true);
    assert.equal(cache.isRecentPersonalData(now - ttl, now), false);
    assert.equal(cache.isRecentPersonalData(now - ttl - 1, now), false);
    assert.equal(cache.isRecentPersonalData(now + 1, now), false, '未来时间戳过期');
    for (const bad of [0, -1, Number.NaN, Number.POSITIVE_INFINITY, Number.NEGATIVE_INFINITY]) {
      assert.equal(cache.isRecentPersonalData(bad, now), false, `非法时间戳 ${bad}`);
    }
    assert.equal(cache.isRecentPersonalData(now, Number.NaN), false);
    assert.equal(cache.isRecentPersonalData(now, Number.POSITIVE_INFINITY), false);
    const actualNow = Date.now();
    assert.equal(cache.isRecentPersonalData(actualNow), true);
    assert.equal(cache.isRecentPersonalData(actualNow - ttl), false);
  }],

  ['成绩缓存：账号哈希隔离、冷启动已存账号可读与换号后拒绝串读', async () => {
    const env = createGradeEnv();
    const restoreStorage = installAppStorage();
    const row = (code, name, score) => ({
      xnxqdm: '202601', kcbh: code, kcmc: name, xf: '2', zcj: score,
      cjjd: '3.0', kcdlmc: '必修', xcxzmc: '初修', xdfsmc: '初修',
      ksxzmc: '正常考试', cjztmc: '正常'
    });
    try {
      const { GradeService, JxfwSession, credentialsState, jxfwState } = env;
      JxfwSession.setCookie('cookie-a', 'account-a');
      jxfwState.rows = [row('A1', '课程A', '88')];
      const syncedA = await GradeService.sync({});
      assert.ok(syncedA.accountKey, '带账号的缓存写入哈希归属');
      assert.equal(syncedA.accountKey.includes('account-a'), false, '缓存不得保存明文账号');
      assert.equal(JSON.stringify(syncedA).includes('account-a'), false);
      assert.equal((await GradeService.loadCache({})).grades[0].code, 'A1');

      JxfwSession.setCookie('cookie-b', 'account-b');
      assert.equal(await GradeService.loadCache({}), null, '换号后不可读取旧账号缓存');
      jxfwState.rows = [row('B1', '课程B', '90')];
      const syncedB = await GradeService.sync({});
      assert.deepEqual(syncedB.grades.map((item) => item.code), ['B1']);
      assert.equal(JSON.stringify(syncedB).includes('account-b'), false);

      JxfwSession.setCookie('cookie-a2', 'account-a');
      assert.equal(await GradeService.loadCache({}), null, '切回也不串读另一账号缓存');
      jxfwState.rows = [row('A2', '课程A2', '77')];
      await GradeService.sync({});

      JxfwSession.clear();
      credentialsState.value = { username: 'account-a', password: 'p' };
      const cold = await GradeService.loadCache({});
      assert.ok(cold !== null, '冷启动 JxfwSession 为空时按已存账号读取');
      assert.equal(cold.grades[0].code, 'A2');
      credentialsState.value = { username: 'account-b', password: 'p' };
      assert.equal(await GradeService.loadCache({}), null, '已存账号不同则拒绝');
      credentialsState.value = null;
      assert.equal(await GradeService.loadCache({}), null, '无已知归属账号时不读取带归属缓存');
    } finally {
      restoreStorage();
    }
  }],

  ['成绩缓存：冷启动首次自动登录从空变同账号不误杀，换号中失败不覆盖', async () => {
    const env = createGradeEnv({
      credentials: { username: 'account-c', password: 'p' }
    });
    const restoreStorage = installAppStorage();
    const row = (code, name, score) => ({
      xnxqdm: '202601', kcbh: code, kcmc: name, xf: '2', zcj: score,
      cjjd: '3.0', kcdlmc: '必修', xcxzmc: '初修', xdfsmc: '初修',
      ksxzmc: '正常考试', cjztmc: '正常'
    });
    try {
      const { GradeService, JxfwSession, jxfwState } = env;
      assert.equal(JxfwSession.isLoggedIn(), false);
      assert.equal(JxfwSession.getUsername(), '');
      jxfwState.rows = [row('C1', '课程C', '86')];
      jxfwState.beforeReturn = () => {
        JxfwSession.setCookie('cookie-c', 'account-c');
      };
      const synced = await GradeService.sync({});
      assert.equal(JxfwSession.getUsername(), 'account-c');
      assert.equal(synced.grades[0].code, 'C1');
      assert.ok(synced.accountKey);
      assert.equal((await GradeService.loadCache({})).grades[0].code, 'C1');

      jxfwState.beforeReturn = () => {
        JxfwSession.setCookie('cookie-d', 'account-d');
      };
      jxfwState.rows = [row('D1', '课程D', '91')];
      await assert.rejects(
        () => GradeService.sync({}),
        (error) => error instanceof env.loader.load('services/jxfw/JxfwModels').JxfwError &&
          error.kind === 'SESSION'
      );
      JxfwSession.setCookie('cookie-c', 'account-c');
      const retained = await GradeService.loadCache({});
      assert.ok(retained !== null);
      assert.equal(retained.grades[0].code, 'C1', '失败的换号同步不得覆盖旧账号缓存');
    } finally {
      restoreStorage();
    }
  }],

  ['成绩单：成绩页 72 小时内零网络与缺失提示静态约束', async () => {
    const pageSource = fs.readFileSync(
      path.resolve(__dirname, '../../main/ets/pages/grades/GradesPage.ets'), 'utf8');
    assert.ok(pageSource.includes(
      "import { isRecentPersonalData } from '../../common/PersonalDataCache';"));
    const marker = 'if (cache !== null && isRecentPersonalData(cache.updatedAt)) {';
    const start = pageSource.indexOf(marker);
    assert.ok(start >= 0);
    const branch = pageSource.slice(start, pageSource.indexOf('await this.refresh(false);', start));
    assert.ok(branch.includes('return;'));
    assert.equal(branch.includes('this.refresh('), false, '72 小时内成功缓存不得再触发网络刷新');
    assert.ok(branch.includes('this.missingMessage()'), '缓存缺失时仍提示暂时无法查询');
    assert.ok(pageSource.includes('refresh(true)'), '手动刷新仍绕过缓存');
  }],

  ['校园卡片：均绩只读缓存、与详情一致、过期仍展示且无请求', async () => {
    const env = createGradeEnv({
      credentials: { username: 'card-account', password: 'p' }
    });
    const restoreStorage = installAppStorage();
    try {
      const { GradeService, JxfwSession, prefs, transcriptState, jxfwState } = env;
      let jxfwCalls = 0;
      jxfwState.beforeReturn = () => {
        jxfwCalls++;
        throw new Error('卡片不得请求教务');
      };
      assert.equal(await GradeService.cardGpa({}), '--', '无缓存返回 --');
      assert.equal(env.credentialsState.loads, 0);

      JxfwSession.setCookie('card-cookie', 'card-account');
      const store = await prefs.preferences.getPreferences({}, 'grade_cache');
      const raw = JSON.stringify({
        updatedAt: 1,
        grades: [
          {
            term: '202401', code: 'C1', name: '课程一', credit: 3, score: '90', gpa: 4,
            category: '必修', studyMode: '初修', examType: '正常考试', status: '正常'
          },
          {
            term: '202501', code: 'C2', name: '课程二', credit: 2, score: '79', gpa: 2.9,
            category: '必修', studyMode: '初修', examType: '正常考试', status: '正常'
          }
        ]
      });
      await store.put('grades', raw);
      assert.equal(await GradeService.cardGpa({}), '3.56',
        '按全部课程复用 summary 加权均绩并保留两位小数');
      assert.equal(jxfwCalls, 0, '不得请求教务');
      assert.equal(transcriptState.calls, 0, '不得触发成绩单申请或查询');
      assert.equal(await store.get('grades', ''), raw, '不得写回缓存');

      await store.put('grades', JSON.stringify({ updatedAt: 1, grades: [] }));
      assert.equal(await GradeService.cardGpa({}), '--', '空成绩无数据返回 --');
    } finally {
      restoreStorage();
    }
  }],

  ['校园卡片：体测只读最新年度本地缓存、去重单位、保留零且无请求', async () => {
    const loader = createLoader();
    const prefs = createPreferences();
    stubBase(loader);
    loader.provide('@kit.ArkData', { preferences: prefs.preferences });
    const { TzcsCacheService } = loader.load('services/tzcs/TzcsCache');
    const store = await prefs.preferences.getPreferences({}, 'tzcs_cache');

    assert.equal(await TzcsCacheService.cardScore({}), '--', '无缓存返回 --');
    const raw = JSON.stringify({
      updatedAt: 1,
      reports: [
        { year: 2024, totalScore: '80 分' },
        { year: 2025, totalScore: '85.5分' }
      ]
    });
    await store.put('reports', raw);
    assert.equal(await TzcsCacheService.cardScore({}), '85.5 分',
      '取最新年度总分、去重单位，过期缓存仍展示');
    assert.equal(await store.get('reports', ''), raw, '不得写回缓存');

    await store.put('reports', JSON.stringify({
      updatedAt: 1,
      reports: [{ year: 2025, totalScore: '0 分' }]
    }));
    assert.equal(await TzcsCacheService.cardScore({}), '0 分', '保留合法零分');

    await store.put('reports', JSON.stringify({
      updatedAt: 1,
      reports: [
        { year: 2024, totalScore: '90' },
        { year: 2025, totalScore: ' ' }
      ]
    }));
    assert.equal(await TzcsCacheService.cardScore({}), '--', '最新年度无总分返回 --');
  }]
];

module.exports = { tests };
