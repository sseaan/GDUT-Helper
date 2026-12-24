'use strict';

const assert = require('node:assert/strict');
const { createLoader } = require('./harness.cjs');

const OPAC_BASE = 'https://opac.gdut.edu.cn';
const EHALL_BASE = 'https://ehall.gdut.edu.cn';
const OLD_LIBRARY_COOKIE = 'jwt=old-token; jwtHeader=jwtOpacAuth';
const NEW_LIBRARY_COOKIE = 'jwt=renewed-token; jwtHeader=jwtOpacAuth';
const OLD_PORTAL_COOKIE = 'WISCPSID=portal-old; route=ehall-old';
const NEW_PORTAL_COOKIE = 'WISCPSID=portal-renewed; route=ehall-new';

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function nextTick() {
  return new Promise((resolve) => setImmediate(resolve));
}

function createHttpMock(calls, handler) {
  return {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      let headersListener = null;
      return {
        on(name, callback) {
          if (name === 'headersReceive') {
            headersListener = callback;
          }
        },
        destroy() {},
        async request(url, options) {
          const call = {
            url,
            method: options.method,
            header: options.header || {},
            body: options.extraData || '',
            maxRedirects: options.maxRedirects,
            usingCache: options.usingCache
          };
          calls.push(call);
          const raw = await handler(call);
          if (raw && raw.throwHeaders) {
            if (typeof headersListener === 'function') {
              headersListener(raw.throwHeaders);
            }
            throw new Error('simulated headersReceive transport exception');
          }
          if (raw === null || raw === undefined) {
            return { responseCode: 500, header: {}, cookies: '', result: '' };
          }
          const response = {
            responseCode: raw.responseCode === undefined ? 200 : raw.responseCode,
            header: raw.header || {},
            cookies: raw.cookies || '',
            result: raw.result === undefined ? '' : raw.result
          };
          if (typeof headersListener === 'function') {
            headersListener(response.header);
          }
          return response;
        }
      };
    }
  };
}

function libraryOk(data) {
  return {
    responseCode: 200,
    header: {},
    result: JSON.stringify({ success: true, data })
  };
}

function portalOk(data) {
  return {
    responseCode: 200,
    header: {},
    result: JSON.stringify({ errcode: '0', errmsg: '请求成功', data })
  };
}

function createLibraryEnv(handler, options) {
  const settings = options || {};
  const loader = createLoader();
  const calls = [];
  const auth = {
    loginCalls: 0,
    loginArgs: [],
    loginCookie: settings.loginCookie || NEW_LIBRARY_COOKIE,
    onLogin: typeof settings.onLogin === 'function' ? settings.onLogin : null,
    failLogin: settings.failLogin || null
  };
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        if (settings.credentials !== undefined) {
          return settings.credentials;
        }
        return { username: '3124000000', password: 'test-password' };
      },
      async save() {},
      async clear() {}
    }
  });
  loader.mock('services/jxfw/CasLoginService', {
    CasLoginService: {
      async loginForService(username, password, serviceUrl, requiredCookie, bootstrapUrl) {
        auth.loginCalls++;
        auth.loginArgs.push({
          username,
          password,
          serviceUrl,
          requiredCookie,
          bootstrapUrl
        });
        if (typeof auth.onLogin === 'function') {
          return await auth.onLogin(auth);
        }
        if (auth.failLogin) {
          throw auth.failLogin;
        }
        return auth.loginCookie;
      }
    }
  });
  loader.provide('@kit.NetworkKit', { http: createHttpMock(calls, handler) });

  const previousStorage = global.AppStorage;
  const storage = new Map();
  global.AppStorage = {
    get(key) { return storage.get(key); },
    setOrCreate(key, value) { storage.set(key, value); }
  };
  const { JxfwSession } = loader.load('services/jxfw/JxfwSession');
  const { LibrarySession } = loader.load('services/library/LibrarySession');
  const initialCookie = settings.initialCookie === undefined
    ? OLD_LIBRARY_COOKIE : settings.initialCookie;
  if (initialCookie.length > 0) {
    LibrarySession.setCookie(initialCookie);
  }
  const { LibraryClient } = loader.load('services/library/LibraryClient');
  const { LibraryError, LibraryErrorKind } = loader.load('services/library/LibraryModels');
  return {
    loader,
    calls,
    auth,
    LibraryClient,
    LibrarySession,
    JxfwSession,
    LibraryError,
    LibraryErrorKind,
    restore() {
      if (previousStorage === undefined) {
        delete global.AppStorage;
      } else {
        global.AppStorage = previousStorage;
      }
    }
  };
}

function createPortalEnv(handler, options) {
  const settings = options || {};
  const loader = createLoader();
  const calls = [];
  const auth = {
    loginCalls: 0,
    loginArgs: [],
    loginCookie: settings.loginCookie || NEW_PORTAL_COOKIE,
    onLogin: typeof settings.onLogin === 'function' ? settings.onLogin : null,
    failLogin: settings.failLogin || null
  };
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        if (settings.credentials !== undefined) {
          return settings.credentials;
        }
        return { username: '3124000000', password: 'test-password' };
      },
      async save() {},
      async clear() {}
    }
  });
  loader.mock('services/jxfw/CasLoginService', {
    CasLoginService: {
      async loginForService(username, password, serviceUrl, requiredCookie, bootstrapUrl) {
        auth.loginCalls++;
        auth.loginArgs.push({
          username,
          password,
          serviceUrl,
          requiredCookie,
          bootstrapUrl
        });
        if (typeof auth.onLogin === 'function') {
          return await auth.onLogin(auth);
        }
        if (auth.failLogin) {
          throw auth.failLogin;
        }
        return auth.loginCookie;
      }
    }
  });
  const wrappedHandler = async (call) => {
    if (!call.url.startsWith(`${EHALL_BASE}/execCardMethod/`)) {
      if (typeof settings.onWarmRequest === 'function') {
        return await settings.onWarmRequest(call);
      }
      return { responseCode: 200, header: {}, result: '' };
    }
    return await handler(call);
  };
  loader.provide('@kit.NetworkKit', { http: createHttpMock(calls, wrappedHandler) });

  const previousStorage = global.AppStorage;
  const storage = new Map();
  global.AppStorage = {
    get(key) { return storage.get(key); },
    setOrCreate(key, value) { storage.set(key, value); }
  };
  const { JxfwSession } = loader.load('services/jxfw/JxfwSession');
  const { PortalSession } = loader.load('services/portal/PortalSession');
  const initialCookie = settings.initialCookie === undefined
    ? OLD_PORTAL_COOKIE : settings.initialCookie;
  if (initialCookie.length > 0) {
    PortalSession.setCookie(initialCookie);
  }
  const { PortalClient } = loader.load('services/portal/PortalClient');
  const { PortalError, PortalErrorKind } = loader.load('services/portal/PortalModels');
  return {
    loader,
    calls,
    auth,
    PortalClient,
    PortalSession,
    JxfwSession,
    PortalError,
    PortalErrorKind,
    restore() {
      if (previousStorage === undefined) {
        delete global.AppStorage;
      } else {
        global.AppStorage = previousStorage;
      }
    }
  };
}

function serviceCardLike(title, mainInfo, needRetrieve) {
  return {
    wid: `wid-${title}`,
    title,
    iconUrl: '',
    mainInfo,
    subInfo: '',
    linkUrl: '',
    needRetrieve: needRetrieve === true,
    accessTime: ''
  };
}

function createPortalServiceEnv(options) {
  const settings = options || {};
  const loader = createLoader();
  const previousStorage = global.AppStorage;
  const storage = new Map();
  global.AppStorage = {
    get(key) {
      return storage.has(key) ? storage.get(key) : undefined;
    },
    setOrCreate(key, value) {
      storage.set(key, value);
    }
  };
  const state = {
    cardsCalls: 0,
    detailCalls: 0,
    cards: settings.cards || [],
    cardError: settings.cardError || null,
    detailHandler: settings.detailHandler || (() => null),
    fetchCardsHook: settings.fetchCardsHook || null
  };
  loader.mock('services/portal/PortalClient', {
    PortalClient: {
      async fetchPersonalCards() {
        state.cardsCalls++;
        if (typeof state.fetchCardsHook === 'function') {
          await state.fetchCardsHook(state);
        }
        if (state.cardError) {
          throw state.cardError;
        }
        return state.cards;
      },
      async fetchPersonalCardDetail(wid) {
        state.detailCalls++;
        return await state.detailHandler(wid, state);
      },
      async fetchNews() {
        return { items: [], total: 0, page: 1, pageSize: 6, fetchedAt: Date.now() };
      },
      async fetchArticleImage() {
        return '';
      }
    }
  });
  const { JxfwSession } = loader.load('services/jxfw/JxfwSession');
  const { PortalSession } = loader.load('services/portal/PortalSession');
  const { PortalService } = loader.load('services/portal/PortalService');
  const { PortalError, PortalErrorKind } = loader.load('services/portal/PortalModels');
  return {
    state,
    JxfwSession,
    PortalSession,
    PortalService,
    PortalError,
    PortalErrorKind,
    restore() {
      if (previousStorage === undefined) {
        delete global.AppStorage;
      } else {
        global.AppStorage = previousStorage;
      }
    }
  };
}

function cardCalls(calls) {
  return calls.filter((call) => call.url.startsWith(`${EHALL_BASE}/execCardMethod/`));
}

async function expectError(promise, kind, messagePart) {
  let caught = null;
  try {
    await promise;
  } catch (error) {
    caught = error;
  }
  assert.ok(caught, '应当抛出错误');
  assert.equal(caught.kind, kind);
  if (messagePart) {
    assert.ok(caught.message.includes(messagePart), caught.message);
  }
  return caught;
}

const tests = [
  ['图书馆：401 强制重登一次并保留 POST 请求体，关闭自动跳转和缓存', async () => {
    let loanAttempts = 0;
    let firstBody = '';
    const env = createLibraryEnv(async (call) => {
      if (call.url.endsWith('/oga/userinfo')) {
        return libraryOk({ name: '张三', unit: '计算机学院', userId: '3124' });
      }
      if (call.url.endsWith('/find/loanInfo/loanList')) {
        loanAttempts++;
        if (loanAttempts === 1) {
          firstBody = call.body;
          return { responseCode: 401, result: '' };
        }
        assert.equal(call.body, firstBody);
        return libraryOk({ searchResult: [], loanNum: 3, numFound: 0 });
      }
      throw new Error(`未预期的图书馆请求：${call.url}`);
    });
    try {
      const overview = await env.LibraryClient.fetchOverview();
      assert.equal(overview.user.name, '张三');
      assert.equal(overview.loanQuota, 3);
      assert.equal(env.calls.length, 3);
      assert.equal(env.auth.loginCalls, 1);
      assert.equal(env.auth.loginArgs[0].serviceUrl,
        'https://opac.gdut.edu.cn/sso-cas/cas/index/gdut');
      assert.equal(env.auth.loginArgs[0].requiredCookie, 'jwt');
      assert.ok(env.calls.every((call) =>
        call.maxRedirects === 0 && call.usingCache === false));
      const loans = env.calls.filter((call) =>
        call.url.endsWith('/find/loanInfo/loanList'));
      assert.equal(loans.length, 2);
      assert.ok(loans[0].header.Cookie.includes('jwt=old-token'));
      assert.equal(loans[0].header.jwtOpacAuth, 'old-token');
      assert.ok(loans[1].header.Cookie.includes('jwt=renewed-token'));
      assert.equal(loans[1].header.jwtOpacAuth, 'renewed-token');
      assert.ok(firstBody.includes('"page":1'));
    } finally {
      env.restore();
    }
  }],

  ['图书馆：重登后再次 401 只重试一次且清空二次失败会话', async () => {
    const env = createLibraryEnv(async () => ({ responseCode: 401, result: '' }));
    try {
      await expectError(env.LibraryClient.fetchUser(), env.LibraryErrorKind.SESSION);
      assert.equal(env.calls.length, 2);
      assert.equal(env.auth.loginCalls, 1);
      assert.ok(env.calls[0].header.Cookie.includes('jwt=old-token'));
      assert.ok(env.calls[1].header.Cookie.includes('jwt=renewed-token'));
      assert.equal(env.LibrarySession.isLoggedIn(), false);
      assert.equal(env.LibrarySession.getCookie(), '');
      assert.ok(env.calls.every((call) =>
        call.maxRedirects === 0 && call.usingCache === false));
    } finally {
      env.restore();
    }
  }],

  ['图书馆：可信认证跳转与 headersReceive 抛错均只重登重试一次', async () => {
    const scenarios = [
      {
        label: 'direct authserver 302',
        first: {
          responseCode: 302,
          header: { Location: 'https://authserver.gdut.edu.cn/authserver/login?service=x' },
          result: ''
        }
      },
      {
        label: 'headersReceive throw protocol-relative',
        first: {
          throwHeaders: {
            location: '//authserver.gdut.edu.cn/authserver/login?service=x'
          }
        }
      },
      {
        label: 'OPAC sso relative redirect',
        first: {
          responseCode: 302,
          header: { location: '/sso-cas/cas/index/gdut?ticket=x' },
          result: ''
        }
      },
      {
        label: 'OPAC init relative redirect',
        first: {
          responseCode: 302,
          header: { location: '/sso-cas/cas/gdut/init?refer=x' },
          result: ''
        }
      }
    ];
    for (const scenario of scenarios) {
      let attempts = 0;
      const env = createLibraryEnv(async (call) => {
        assert.ok(call.url.startsWith(`${OPAC_BASE}/`), scenario.label);
        attempts++;
        if (attempts === 1) {
          return scenario.first;
        }
        return libraryOk({ name: '李四', unit: '', userId: '1' });
      });
      try {
        const user = await env.LibraryClient.fetchUser();
        assert.equal(user.name, '李四', scenario.label);
        assert.equal(env.calls.length, 2, scenario.label);
        assert.equal(env.auth.loginCalls, 1, scenario.label);
        assert.ok(env.calls[1].header.Cookie.includes('jwt=renewed-token'), scenario.label);
        assert.ok(env.calls.every((call) =>
          call.maxRedirects === 0 && call.usingCache === false), scenario.label);
      } finally {
        env.restore();
      }
    }
  }],

  ['图书馆：明确登录页触发重登，普通错误页与业务错误不重登', async () => {
    let pageAttempts = 0;
    const loginPageEnv = createLibraryEnv(async () => {
      pageAttempts++;
      if (pageAttempts === 1) {
        return {
          responseCode: 200,
          result: '<html><body><form action="https://authserver.gdut.edu.cn/authserver/login">' +
            '<input id="pwdEncryptSalt" value="salt"><input name="execution" value="exec"></form>' +
            '</body></html>'
        };
      }
      return libraryOk({ name: '登录页重试', unit: '', userId: '2' });
    });
    try {
      const user = await loginPageEnv.LibraryClient.fetchUser();
      assert.equal(user.name, '登录页重试');
      assert.equal(loginPageEnv.calls.length, 2);
      assert.equal(loginPageEnv.auth.loginCalls, 1);
    } finally {
      loginPageEnv.restore();
    }

    const ordinaryErrors = [
      {
        label: 'generic 502 html',
        response: { responseCode: 200, result: '<html><body><h1>502 Bad Gateway</h1></body></html>' }
      },
      {
        label: 'maintenance html',
        response: { responseCode: 200, result: '<html><body>系统维护中，请稍后重试</body></html>' }
      },
      {
        label: 'malformed json',
        response: { responseCode: 200, result: '{broken' }
      },
      {
        label: 'business failure envelope',
        response: {
          responseCode: 200,
          result: JSON.stringify({ success: false, message: '系统繁忙' })
        }
      }
    ];
    for (const scenario of ordinaryErrors) {
      const env = createLibraryEnv(async () => scenario.response);
      try {
        await expectError(env.LibraryClient.fetchUser(),
          env.LibraryErrorKind.PROTOCOL, null);
        assert.equal(env.calls.length, 1, scenario.label);
        assert.equal(env.auth.loginCalls, 0, scenario.label);
        assert.equal(env.LibrarySession.getCookie(), OLD_LIBRARY_COOKIE, scenario.label);
      } finally {
        env.restore();
      }
    }
  }],

  ['图书馆：拒绝不可信跳转，不自动跟随、不清会话、不重登', async () => {
    const locations = [
      'https://evil.example/authserver/login?service=x',
      'https://authserver.gdut.edu.cn.evil.example/authserver/login?service=x',
      'http://authserver.gdut.edu.cn/authserver/login?service=x',
      'https://authserver.gdut.edu.cn:444/authserver/login?service=x',
      'https://authserver.gdut.edu.cn@evil.example/authserver/login?service=x',
      'https://authserver.gdut.edu.cn/authserver/login-extra?service=x',
      'https://opac.gdut.edu.cn/sso-cas/cas/index/gdut-evil',
      'https://opac.gdut.edu.cn/find/sso/login/other',
      'https://evil.example/steal'
    ];
    for (const location of locations) {
      const env = createLibraryEnv(async () => ({
        responseCode: 302,
        header: { location },
        result: ''
      }));
      try {
        await expectError(env.LibraryClient.fetchUser(),
          env.LibraryErrorKind.PROTOCOL, '非可信');
        assert.equal(env.calls.length, 1, location);
        assert.ok(env.calls[0].url.startsWith(`${OPAC_BASE}/`), location);
        assert.equal(env.auth.loginCalls, 0, location);
        assert.equal(env.LibrarySession.getCookie(), OLD_LIBRARY_COOKIE, location);
        assert.ok(env.calls.every((call) =>
          call.maxRedirects === 0 && call.usingCache === false), location);
      } finally {
        env.restore();
      }
    }
  }],

  ['图书馆：旧请求不清新会话，直接用新会话重试且不重登', async () => {
    const firstGate = deferred();
    let attempts = 0;
    const env = createLibraryEnv(async () => {
      attempts++;
      if (attempts === 1) {
        await firstGate.promise;
        return { responseCode: 401, result: '' };
      }
      return libraryOk({ name: '王五', unit: '', userId: '3' });
    });
    try {
      const pending = env.LibraryClient.fetchUser();
      await nextTick();
      assert.equal(env.calls.length, 1);
      env.LibrarySession.setCookie('jwt=fresh-session; jwtHeader=jwtOpacAuth');
      firstGate.resolve();
      const user = await pending;
      assert.equal(user.name, '王五');
      assert.equal(env.auth.loginCalls, 0);
      assert.equal(env.calls.length, 2);
      assert.ok(env.calls[1].header.Cookie.includes('jwt=fresh-session'));
      assert.equal(env.LibrarySession.getCookie(),
        'jwt=fresh-session; jwtHeader=jwtOpacAuth');
    } finally {
      env.restore();
    }
  }],

  ['图书馆：并发 401 共享一次强制重登并各自用新会话重试', async () => {
    const loginGate = deferred();
    const env = createLibraryEnv(async (call) => {
      if (call.header.Cookie.includes('jwt=old-token')) {
        return { responseCode: 401, result: '' };
      }
      return libraryOk({ name: '赵六', unit: '', userId: '4' });
    }, {
      onLogin: async () => {
        await loginGate.promise;
        return NEW_LIBRARY_COOKIE;
      }
    });
    try {
      const first = env.LibraryClient.fetchUser();
      const second = env.LibraryClient.fetchUser();
      while (env.calls.length < 2 || env.auth.loginCalls === 0) {
        await nextTick();
      }
      await nextTick();
      assert.equal(env.auth.loginCalls, 1);
      assert.equal(env.calls.filter((call) =>
        call.header.Cookie.includes('jwt=old-token')).length, 2);
      loginGate.resolve();
      const [a, b] = await Promise.all([first, second]);
      assert.equal(a.name, '赵六');
      assert.equal(b.name, '赵六');
      assert.equal(env.auth.loginCalls, 1);
      assert.equal(env.calls.length, 4);
      assert.equal(env.calls.filter((call) =>
        call.header.Cookie.includes('jwt=renewed-token')).length, 2);
      assert.ok(env.calls.every((call) =>
        call.maxRedirects === 0 && call.usingCache === false));
    } finally {
      env.restore();
    }
  }],

  ['图书馆：重登失败后晚到旧 401 不会再次重登，二次失败不清理更新会话', async () => {
    const loginGate = deferred();
    const lateGate = deferred();
    let requestCount = 0;
    const env = createLibraryEnv(async () => {
      requestCount++;
      if (requestCount === 1) {
        await lateGate.promise;
        return { responseCode: 401, result: '' };
      }
      return { responseCode: 401, result: '' };
    }, {
      onLogin: async () => {
        await loginGate.promise;
        throw new Error('simulated relogin failure');
      }
    });
    try {
      const late = env.LibraryClient.fetchUser();
      const lateResult = late.then(() => null, (error) => error);
      await nextTick();
      const first = env.LibraryClient.fetchUser();
      const firstResult = first.then(() => null, (error) => error);
      while (env.auth.loginCalls === 0) {
        await nextTick();
      }
      loginGate.resolve();
      const firstError = await firstResult;
      assert.ok(firstError instanceof env.LibraryError);
      assert.equal(firstError.kind, env.LibraryErrorKind.NETWORK);
      assert.equal(env.LibrarySession.getCookie(), '');
      lateGate.resolve();
      const lateError = await lateResult;
      assert.ok(lateError instanceof env.LibraryError);
      assert.equal(lateError.kind, env.LibraryErrorKind.SESSION);
      assert.equal(env.auth.loginCalls, 1);
      assert.equal(env.calls.length, 2);
      assert.equal(env.LibrarySession.getCookie(), '');
    } finally {
      env.restore();
    }

    const retryGate = deferred();
    let attempts = 0;
    const retryEnv = createLibraryEnv(async () => {
      attempts++;
      if (attempts === 1) {
        return { responseCode: 401, result: '' };
      }
      if (attempts === 2) {
        await retryGate.promise;
        return { responseCode: 401, result: '' };
      }
      throw new Error('不应出现第三次图书馆请求');
    });
    try {
      const pending = retryEnv.LibraryClient.fetchUser();
      const outcome = pending.then(() => null, (error) => error);
      while (retryEnv.calls.length < 2) {
        await nextTick();
      }
      assert.equal(retryEnv.LibrarySession.getCookie(), NEW_LIBRARY_COOKIE);
      retryEnv.LibrarySession.setCookie('jwt=newest-session; jwtHeader=jwtOpacAuth');
      retryGate.resolve();
      const error = await outcome;
      assert.ok(error instanceof retryEnv.LibraryError);
      assert.equal(error.kind, retryEnv.LibraryErrorKind.SESSION);
      assert.equal(retryEnv.calls.length, 2);
      assert.equal(retryEnv.auth.loginCalls, 1);
      assert.equal(retryEnv.LibrarySession.getCookie(),
        'jwt=newest-session; jwtHeader=jwtOpacAuth');
    } finally {
      retryEnv.restore();
    }
  }],

  ['门户：403 明确拒绝且不重登、不清会话、不重试', async () => {
    const env = createPortalEnv(async () => ({
      responseCode: 403,
      header: {},
      result: 'Forbidden'
    }));
    try {
      await expectError(env.PortalClient.fetchNews('channel-1', 1),
        env.PortalErrorKind.PROTOCOL, '403');
      assert.equal(cardCalls(env.calls).length, 1);
      assert.equal(env.auth.loginCalls, 0);
      assert.equal(env.PortalSession.getCookie(), OLD_PORTAL_COOKIE);
      const call = cardCalls(env.calls)[0];
      assert.equal(call.maxRedirects, 0);
      assert.equal(call.usingCache, false);
    } finally {
      env.restore();
    }
  }],

  ['门户：401 强制重登一次并保留 extra 字段，关闭自动跳转和缓存', async () => {
    let attempts = 0;
    const env = createPortalEnv(async (call) => {
      attempts++;
      if (attempts === 1) {
        return { responseCode: 401, result: '' };
      }
      return portalOk({ ok: true });
    });
    try {
      const data = await env.PortalClient.postCard(
        '7276243894285743', 'CUS_CARD_MYDATA', 'renderData',
        { lang: 'zh_CN', platformType: 0 }, true,
        { cardName: '个人事务', showTitle: false, configurableFlag: 0 });
      assert.deepEqual(data, { ok: true });
      const calls = cardCalls(env.calls);
      assert.equal(calls.length, 2);
      assert.equal(env.auth.loginCalls, 1);
      assert.equal(env.auth.loginArgs[0].serviceUrl,
        'https://ehall.gdut.edu.cn/login?portalService=https%3A%2F%2Fehall.gdut.edu.cn%2Findex.html%23%2F%23%2F');
      assert.equal(env.auth.loginArgs[0].requiredCookie, 'WISCPSID');
      assert.ok(calls[0].header.Cookie.includes('WISCPSID=portal-old'));
      assert.ok(calls[1].header.Cookie.includes('WISCPSID=portal-renewed'));
      assert.ok(calls.every((call) =>
        call.maxRedirects === 0 && call.usingCache === false));
      const body = JSON.parse(calls[1].body);
      assert.equal(body.cardId, 'CUS_CARD_MYDATA');
      assert.equal(body.cardWid, '7276243894285743');
      assert.equal(body.method, 'renderData');
      assert.deepEqual(body.param, { lang: 'zh_CN', platformType: 0 });
      assert.equal(body.cardName, '个人事务');
      assert.equal(body.showTitle, false);
      assert.equal(body.configurableFlag, 0);
      assert.equal(typeof body.n, 'string');
    } finally {
      env.restore();
    }
  }],

  ['门户：重登后再次 401 只重试一次且清空二次失败会话', async () => {
    const env = createPortalEnv(async () => ({ responseCode: 401, result: '' }));
    try {
      await expectError(env.PortalClient.fetchNews('channel-1', 1),
        env.PortalErrorKind.SESSION);
      const calls = cardCalls(env.calls);
      assert.equal(calls.length, 2);
      assert.equal(env.auth.loginCalls, 1);
      assert.ok(calls[0].header.Cookie.includes('WISCPSID=portal-old'));
      assert.ok(calls[1].header.Cookie.includes('WISCPSID=portal-renewed'));
      assert.equal(env.PortalSession.isLoggedIn(), false);
      assert.equal(env.PortalSession.getCookie(), '');
      assert.ok(calls.every((call) =>
        call.maxRedirects === 0 && call.usingCache === false));
    } finally {
      env.restore();
    }
  }],

  ['门户：可信认证跳转与 headersReceive 抛错均只重登重试一次', async () => {
    const scenarios = [
      {
        label: 'direct authserver 302',
        first: {
          responseCode: 302,
          header: { Location: 'https://authserver.gdut.edu.cn/authserver/login?service=x' },
          result: ''
        }
      },
      {
        label: 'headersReceive throw ehall login',
        first: {
          throwHeaders: {
            location: 'https://ehall.gdut.edu.cn/login?portalService=https%3A%2F%2Fehall.gdut.edu.cn%2Findex.html'
          }
        }
      },
      {
        label: 'protocol-relative authserver',
        first: {
          responseCode: 302,
          header: { location: '//authserver.gdut.edu.cn/authserver/login?service=x' },
          result: ''
        }
      }
    ];
    for (const scenario of scenarios) {
      let attempts = 0;
      const env = createPortalEnv(async () => {
        attempts++;
        if (attempts === 1) {
          return scenario.first;
        }
        return portalOk({ datas: { data: [], pageNumber: 1, pageSize: 6, totalSize: 0 } });
      });
      try {
        await env.PortalClient.fetchNews('channel-1', 1);
        const calls = cardCalls(env.calls);
        assert.equal(calls.length, 2, scenario.label);
        assert.equal(env.auth.loginCalls, 1, scenario.label);
        assert.ok(calls[1].header.Cookie.includes('WISCPSID=portal-renewed'),
          scenario.label);
        assert.ok(env.calls.every((call) =>
          call.url.startsWith(`${EHALL_BASE}/`)), scenario.label);
      } finally {
        env.restore();
      }
    }
  }],

  ['门户：明确登录页触发重登，普通错误页与业务错误不重登', async () => {
    let attempts = 0;
    const loginPageEnv = createPortalEnv(async () => {
      attempts++;
      if (attempts === 1) {
        return {
          responseCode: 200,
          result: '<html><body><title>统一身份认证平台</title>' +
            '<form><input id="pwdEncryptSalt" value="salt">' +
            '<input name="execution" value="exec"></form></body></html>'
        };
      }
      return portalOk({ datas: { data: [], pageNumber: 1, pageSize: 6, totalSize: 0 } });
    });
    try {
      await loginPageEnv.PortalClient.fetchNews('channel-1', 1);
      assert.equal(cardCalls(loginPageEnv.calls).length, 2);
      assert.equal(loginPageEnv.auth.loginCalls, 1);
      assert.ok(cardCalls(loginPageEnv.calls)[1].header.Cookie
        .includes('WISCPSID=portal-renewed'));
    } finally {
      loginPageEnv.restore();
    }

    const ordinaryErrors = [
      {
        label: 'generic 500 html',
        response: { responseCode: 200, result: '<html><body><h1>500 Internal Server Error</h1></body></html>' }
      },
      {
        label: 'maintenance html',
        response: { responseCode: 200, result: '<!DOCTYPE html><html><body>系统维护中</body></html>' }
      },
      {
        label: 'malformed json',
        response: { responseCode: 200, result: '{oops' }
      },
      {
        label: 'business error envelope',
        response: { responseCode: 200, result: JSON.stringify({ errcode: '500', errmsg: '系统繁忙' }) }
      }
    ];
    for (const scenario of ordinaryErrors) {
      const env = createPortalEnv(async () => scenario.response);
      try {
        await expectError(env.PortalClient.fetchNews('channel-1', 1),
          env.PortalErrorKind.PROTOCOL, null);
        assert.equal(cardCalls(env.calls).length, 1, scenario.label);
        assert.equal(env.auth.loginCalls, 0, scenario.label);
        assert.equal(env.PortalSession.getCookie(), OLD_PORTAL_COOKIE, scenario.label);
      } finally {
        env.restore();
      }
    }
  }],

  ['门户：拒绝不可信跳转，不自动跟随、不清会话、不重登', async () => {
    const locations = [
      'https://evil.example/login?portalService=x',
      'https://ehall.gdut.edu.cn.evil.example/login?portalService=x',
      'http://ehall.gdut.edu.cn/login?portalService=x',
      'https://ehall.gdut.edu.cn:444/login?portalService=x',
      'https://ehall.gdut.edu.cn@evil.example/login?portalService=x',
      'https://authserver.gdut.edu.cn.evil.example/authserver/login?service=x',
      'https://authserver.gdut.edu.cn/authserver/login-extra?service=x',
      'https://ehall.gdut.edu.cn/login-extra?portalService=x',
      'https://ehall.gdut.edu.cn/login/extra?portalService=x',
      'https://evil.example/authserver/login?service=x'
    ];
    for (const location of locations) {
      const env = createPortalEnv(async () => ({
        responseCode: 302,
        header: { location },
        result: ''
      }));
      try {
        await expectError(env.PortalClient.fetchNews('channel-1', 1),
          env.PortalErrorKind.PROTOCOL, '非可信');
        const calls = cardCalls(env.calls);
        assert.equal(calls.length, 1, location);
        assert.equal(env.auth.loginCalls, 0, location);
        assert.equal(env.PortalSession.getCookie(), OLD_PORTAL_COOKIE, location);
        assert.ok(env.calls.every((call) =>
          call.url.startsWith(`${EHALL_BASE}/`)), location);
        assert.ok(calls.every((call) =>
          call.maxRedirects === 0 && call.usingCache === false), location);
      } finally {
        env.restore();
      }
    }
  }],

  ['门户：旧请求不清新会话，并发 401 共享一次重登，二次失败不清理更新会话', async () => {
    const firstGate = deferred();
    let attempts = 0;
    const staleEnv = createPortalEnv(async () => {
      attempts++;
      if (attempts === 1) {
        await firstGate.promise;
        return { responseCode: 401, result: '' };
      }
      return portalOk({ datas: { data: [], pageNumber: 1, pageSize: 6, totalSize: 0 } });
    });
    try {
      const pending = staleEnv.PortalClient.fetchNews('channel-1', 1);
      await nextTick();
      assert.equal(cardCalls(staleEnv.calls).length, 1);
      staleEnv.PortalSession.setCookie('WISCPSID=portal-fresh; route=ehall-fresh');
      firstGate.resolve();
      await pending;
      assert.equal(staleEnv.auth.loginCalls, 0);
      const calls = cardCalls(staleEnv.calls);
      assert.equal(calls.length, 2);
      assert.ok(calls[1].header.Cookie.includes('WISCPSID=portal-fresh'));
      assert.equal(staleEnv.PortalSession.getCookie(),
        'WISCPSID=portal-fresh; route=ehall-fresh');
    } finally {
      staleEnv.restore();
    }

    const loginGate = deferred();
    const concurrentEnv = createPortalEnv(async (call) => {
      if (call.header.Cookie.includes('WISCPSID=portal-old')) {
        return { responseCode: 401, result: '' };
      }
      return portalOk({ datas: { data: [], pageNumber: 1, pageSize: 6, totalSize: 0 } });
    }, {
      onLogin: async () => {
        await loginGate.promise;
        return NEW_PORTAL_COOKIE;
      }
    });
    try {
      const first = concurrentEnv.PortalClient.fetchNews('channel-1', 1);
      const second = concurrentEnv.PortalClient.fetchNews('channel-2', 1);
      while (cardCalls(concurrentEnv.calls).length < 2 ||
        concurrentEnv.auth.loginCalls === 0) {
        await nextTick();
      }
      await nextTick();
      assert.equal(concurrentEnv.auth.loginCalls, 1);
      loginGate.resolve();
      await Promise.all([first, second]);
      assert.equal(concurrentEnv.auth.loginCalls, 1);
      const calls = cardCalls(concurrentEnv.calls);
      assert.equal(calls.length, 4);
      assert.equal(calls.filter((call) =>
        call.header.Cookie.includes('WISCPSID=portal-renewed')).length, 2);
    } finally {
      concurrentEnv.restore();
    }

    const retryGate = deferred();
    let retryAttempts = 0;
    const retryEnv = createPortalEnv(async () => {
      retryAttempts++;
      if (retryAttempts === 1) {
        return { responseCode: 401, result: '' };
      }
      if (retryAttempts === 2) {
        await retryGate.promise;
        return { responseCode: 401, result: '' };
      }
      throw new Error('不应出现第三次门户卡片请求');
    });
    try {
      const pending = retryEnv.PortalClient.fetchNews('channel-1', 1);
      const outcome = pending.then(() => null, (error) => error);
      while (cardCalls(retryEnv.calls).length < 2) {
        await nextTick();
      }
      assert.equal(retryEnv.PortalSession.getCookie(), NEW_PORTAL_COOKIE);
      retryEnv.PortalSession.setCookie('WISCPSID=portal-newest; route=ehall-newest');
      retryGate.resolve();
      const error = await outcome;
      assert.ok(error instanceof retryEnv.PortalError);
      assert.equal(error.kind, retryEnv.PortalErrorKind.SESSION);
      assert.equal(cardCalls(retryEnv.calls).length, 2);
      assert.equal(retryEnv.auth.loginCalls, 1);
      assert.equal(retryEnv.PortalSession.getCookie(),
        'WISCPSID=portal-newest; route=ehall-newest');
    } finally {
      retryEnv.restore();
    }
  }],

  ['会话世代：登录期间登出换号不写入旧会话，旧请求返回后不重试新号', async () => {
    const loginGate = deferred();
    const loginEnv = createLibraryEnv(async () => {
      throw new Error('登录测试不应发起图书馆业务请求');
    }, {
      onLogin: async () => {
        await loginGate.promise;
        return NEW_LIBRARY_COOKIE;
      }
    });
    try {
      const pending = loginEnv.LibraryClient.ensureLoggedIn(true);
      const outcome = pending.then(() => null, (error) => error);
      while (loginEnv.auth.loginCalls === 0) {
        await nextTick();
      }
      loginEnv.JxfwSession.clear();
      loginEnv.LibrarySession.setCookie('jwt=new-account; jwtHeader=jwtOpacAuth');
      loginGate.resolve();
      const error = await outcome;
      assert.ok(error instanceof loginEnv.LibraryError);
      assert.equal(error.kind, loginEnv.LibraryErrorKind.SESSION);
      assert.ok(error.message.includes('登录账号已变化'));
      assert.equal(loginEnv.LibrarySession.getCookie(),
        'jwt=new-account; jwtHeader=jwtOpacAuth');
    } finally {
      loginEnv.restore();
    }

    const responseGate = deferred();
    const responseEnv = createLibraryEnv(async () => {
      await responseGate.promise;
      return { responseCode: 401, result: '' };
    });
    try {
      const pending = responseEnv.LibraryClient.fetchUser();
      const outcome = pending.then(() => null, (error) => error);
      await nextTick();
      assert.equal(responseEnv.calls.length, 1);
      responseEnv.JxfwSession.clear();
      responseEnv.LibrarySession.setCookie('jwt=new-account; jwtHeader=jwtOpacAuth');
      responseGate.resolve();
      const error = await outcome;
      assert.ok(error instanceof responseEnv.LibraryError);
      assert.equal(error.kind, responseEnv.LibraryErrorKind.SESSION);
      assert.ok(error.message.includes('登录账号已变化'));
      assert.equal(responseEnv.calls.length, 1);
      assert.equal(responseEnv.auth.loginCalls, 0);
      assert.equal(responseEnv.LibrarySession.getCookie(),
        'jwt=new-account; jwtHeader=jwtOpacAuth');
    } finally {
      responseEnv.restore();
    }

    const retryLoginGate = deferred();
    let requestCount = 0;
    const retryEnv = createLibraryEnv(async () => {
      requestCount++;
      return { responseCode: 401, result: '' };
    }, {
      onLogin: async () => {
        await retryLoginGate.promise;
        return NEW_LIBRARY_COOKIE;
      }
    });
    try {
      const pending = retryEnv.LibraryClient.fetchUser();
      const outcome = pending.then(() => null, (error) => error);
      while (retryEnv.auth.loginCalls === 0) {
        await nextTick();
      }
      retryEnv.JxfwSession.clear();
      retryEnv.LibrarySession.setCookie('jwt=new-account; jwtHeader=jwtOpacAuth');
      retryLoginGate.resolve();
      const error = await outcome;
      assert.ok(error instanceof retryEnv.LibraryError);
      assert.equal(error.kind, retryEnv.LibraryErrorKind.SESSION);
      assert.ok(error.message.includes('登录账号已变化'));
      assert.equal(requestCount, 1);
      assert.equal(retryEnv.auth.loginCalls, 1);
      assert.equal(retryEnv.LibrarySession.getCookie(),
        'jwt=new-account; jwtHeader=jwtOpacAuth');
    } finally {
      retryEnv.restore();
    }
  }],

  ['会话世代：门户登录期间换号不写旧会话，旧请求不清理或重试新号', async () => {
    const loginGate = deferred();
    const loginEnv = createPortalEnv(async () => {
      throw new Error('登录测试不应发出门户卡片请求');
    }, {
      onLogin: async () => {
        await loginGate.promise;
        return NEW_PORTAL_COOKIE;
      }
    });
    try {
      const pending = loginEnv.PortalClient.ensureLoggedIn(true);
      const outcome = pending.then(() => null, (error) => error);
      while (loginEnv.auth.loginCalls === 0) {
        await nextTick();
      }
      loginEnv.JxfwSession.clear();
      loginEnv.PortalSession.setCookie('WISCPSID=new-account; route=ehall-new');
      loginGate.resolve();
      const error = await outcome;
      assert.ok(error instanceof loginEnv.PortalError);
      assert.equal(error.kind, loginEnv.PortalErrorKind.SESSION);
      assert.ok(error.message.includes('登录账号已变化'));
      assert.equal(loginEnv.PortalSession.getCookie(),
        'WISCPSID=new-account; route=ehall-new');
    } finally {
      loginEnv.restore();
    }

    const responseGate = deferred();
    const responseEnv = createPortalEnv(async () => {
      await responseGate.promise;
      return { responseCode: 401, result: '' };
    });
    try {
      const pending = responseEnv.PortalClient.fetchNews('channel-1', 1);
      const outcome = pending.then(() => null, (error) => error);
      await nextTick();
      assert.equal(cardCalls(responseEnv.calls).length, 1);
      responseEnv.JxfwSession.clear();
      responseEnv.PortalSession.setCookie('WISCPSID=new-account; route=ehall-new');
      responseGate.resolve();
      const error = await outcome;
      assert.ok(error instanceof responseEnv.PortalError);
      assert.equal(error.kind, responseEnv.PortalErrorKind.SESSION);
      assert.ok(error.message.includes('登录账号已变化'));
      assert.equal(cardCalls(responseEnv.calls).length, 1);
      assert.equal(responseEnv.auth.loginCalls, 0);
      assert.equal(responseEnv.PortalSession.getCookie(),
        'WISCPSID=new-account; route=ehall-new');
    } finally {
      responseEnv.restore();
    }
  }],

  ['校园数据：72 小时缓存、手动刷新绕过与失败保留不续期', async () => {
    const env = createPortalServiceEnv({
      cards: [serviceCardLike('校园卡', '余额: 10元', false)]
    });
    const realNow = Date.now;
    let now = 1800000000000;
    Date.now = () => now;
    try {
      const ttl = 72 * 60 * 60 * 1000;
      env.JxfwSession.setCookie('portal-cookie-a', 'account-a');
      const first = await env.PortalService.loadDashboard(false);
      assert.equal(env.state.cardsCalls, 1);
      assert.equal(first.fetchedAt, now);
      assert.equal(env.PortalService.cachedDashboard().fetchedAt, now);

      now = first.fetchedAt + ttl - 1;
      const cached = await env.PortalService.loadDashboard(false);
      assert.equal(env.state.cardsCalls, 1, '72 小时内再次访问不得自动刷新');
      assert.equal(cached.fetchedAt, first.fetchedAt);

      now = first.fetchedAt + ttl;
      const refreshed = await env.PortalService.loadDashboard(false);
      assert.equal(env.state.cardsCalls, 2, '满 72 小时再次访问自动刷新');
      assert.equal(refreshed.fetchedAt, now);

      now += 1000;
      const manual = await env.PortalService.loadDashboard(true);
      assert.equal(env.state.cardsCalls, 3, '手动刷新绕过缓存');
      assert.equal(manual.fetchedAt, now);

      const beforeFailure = env.PortalService.cachedDashboard();
      now = beforeFailure.fetchedAt + ttl;
      env.state.cardError = new Error('offline portal failure');
      await assert.rejects(() => env.PortalService.loadDashboard(false), /offline portal failure/);
      const afterFailure = env.PortalService.cachedDashboard();
      assert.ok(afterFailure !== null);
      assert.equal(afterFailure.fetchedAt, beforeFailure.fetchedAt,
        '失败保留旧数据且不续期');
      env.state.cardError = null;
      const retried = await env.PortalService.loadDashboard(false);
      assert.equal(env.state.cardsCalls, 5, '未续期的旧缓存仍会触发重试');
      assert.equal(retried.fetchedAt, now);

      const callsBeforeSwitch = env.state.cardsCalls;
      env.state.cards = [serviceCardLike('校园卡', '余额: 20元', false)];
      env.JxfwSession.setCookie('portal-cookie-b', 'account-b');
      assert.equal(env.PortalService.cachedDashboard(), null, '换号后缓存不可见');
      const switched = await env.PortalService.loadDashboard(false);
      assert.equal(env.state.cardsCalls, callsBeforeSwitch + 1);
      assert.equal(switched.campusCard.mainInfo, '余额: 20元');
    } finally {
      Date.now = realNow;
      env.restore();
    }
  }],

  ['校园数据：详情失败不锁三天、空列表不缓存且已有缓存保留旧值', async () => {
    let detailFails = true;
    const env = createPortalServiceEnv({
      cards: [serviceCardLike('校园卡', '列表旧值', true)],
      detailHandler: async () => {
        if (detailFails) {
          throw new Error('detail unavailable');
        }
        return serviceCardLike('校园卡', '详情新值', false);
      }
    });
    const realNow = Date.now;
    let now = 1800000000000;
    Date.now = () => now;
    try {
      env.JxfwSession.setCookie('portal-cookie-a', 'account-a');
      const first = await env.PortalService.loadDashboard(false);
      assert.equal(first.fetchedAt, 0, '详情失败不得标记为成功刷新');
      assert.equal(env.state.cardsCalls, 1);
      assert.equal(env.state.detailCalls, 1);
      assert.equal(env.PortalService.cachedDashboard(), null, '详情失败不得写入三天缓存');

      detailFails = false;
      now += 1000;
      const second = await env.PortalService.loadDashboard(false);
      assert.equal(env.state.cardsCalls, 2, '详情失败后下次访问应再次抓取');
      assert.equal(env.state.detailCalls, 2);
      assert.equal(second.fetchedAt, now);
      assert.equal(second.campusCard.mainInfo, '详情新值');
      assert.equal(env.PortalService.cachedDashboard().fetchedAt, now);

      now += 1000;
      detailFails = true;
      const oldFetchedAt = now - 1000;
      const third = await env.PortalService.loadDashboard(true);
      assert.equal(third.fetchedAt, oldFetchedAt, '详情失败保留旧缓存时间戳');
      assert.equal(env.PortalService.cachedDashboard().fetchedAt, oldFetchedAt);
      assert.equal(env.PortalService.cachedDashboard().campusCard.mainInfo, '详情新值');

      env.PortalService.clearSession();
      detailFails = false;
      env.state.cards = [];
      const empty = await env.PortalService.loadDashboard(false);
      assert.equal(empty.fetchedAt, 0);
      assert.equal(env.PortalService.cachedDashboard(), null, '空列表不得写入三天缓存');
      const callsBeforeRetry = env.state.cardsCalls;
      const emptyAgain = await env.PortalService.loadDashboard(false);
      assert.equal(emptyAgain.fetchedAt, 0);
      assert.equal(env.state.cardsCalls, callsBeforeRetry + 1, '空列表下次访问仍会抓取');
    } finally {
      Date.now = realNow;
      env.restore();
    }
  }],

  ['校园数据：请求中换号返回会话错误且不写入旧缓存', async () => {
    let releaseCards;
    const cardsGate = new Promise((resolve) => {
      releaseCards = resolve;
    });
    let enteredCards;
    const enteredPromise = new Promise((resolve) => {
      enteredCards = resolve;
    });
    const env = createPortalServiceEnv({
      cards: [serviceCardLike('校园卡', '账号A', false)],
      fetchCardsHook: async () => {
        enteredCards();
        await cardsGate;
      }
    });
    const realNow = Date.now;
    Date.now = () => 1800000000000;
    try {
      env.JxfwSession.setCookie('portal-cookie-a', 'account-a');
      const pending = env.PortalService.loadDashboard(false);
      await enteredPromise;
      env.JxfwSession.setCookie('portal-cookie-b', 'account-b');
      releaseCards();
      const error = await pending.then(() => null, (caught) => caught);
      assert.ok(error instanceof env.PortalError);
      assert.equal(error.kind, env.PortalErrorKind.SESSION);
      assert.equal(env.PortalService.cachedDashboard(), null);
    } finally {
      Date.now = realNow;
      env.restore();
    }
  }]
];

async function runStandalone() {
  const filters = process.argv.slice(2);
  const selected = filters.length === 0
    ? tests
    : tests.filter(([name]) => filters.some((filter) => name.includes(filter)));
  if (selected.length === 0) {
    console.error('没有匹配的测试');
    process.exitCode = 1;
    return;
  }
  let failed = 0;
  const timeoutMs = Number(process.env.OFFLINE_TEST_TIMEOUT_MS || 5000);
  for (const [name, run] of selected) {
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
  console.log(`\n${selected.length - failed} passed, ${failed} failed`);
  if (failed > 0) {
    process.exitCode = 1;
  }
}

module.exports = { tests };

if (require.main === module) {
  runStandalone().catch((error) => {
    console.error(error);
    process.exitCode = 1;
  });
}
