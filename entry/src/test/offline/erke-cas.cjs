'use strict';

const assert = require('node:assert/strict');
const {
  createLoader,
  createUtilKit
} = require('./harness.cjs');

const AUTH_BASE = 'https://authserver.gdut.edu.cn';
const ERKE_ORIGIN = 'https://erke.gdut.edu.cn';
const ERKE_SERVICE = `${ERKE_ORIGIN}/cgi/cas-login`;
const LOGIN_PAGE = '<input id="pwdEncryptSalt" value="salt-1"><input name="execution" value="exec-1">';

function createCasEnv(handler, options) {
  const settings = options || {};
  const loader = createLoader();
  const logs = [];
  const calls = [];
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.ArkTS', createUtilKit());
  loader.provide('@kit.PerformanceAnalysisKit', {
    hilog: {
      info(...args) { logs.push(args.map(String).join(' ')); },
      error(...args) { logs.push(args.map(String).join(' ')); },
      warn(...args) { logs.push(args.map(String).join(' ')); }
    }
  });
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() { return settings.credentials || null; },
      async save() {},
      async clear() {}
    }
  });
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
  const http = {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      return {
        on() {},
        async request(url, options) {
          calls.push({
            url,
            method: options.method,
            header: options.header || {},
            body: options.extraData || '',
            usingCache: options.usingCache
          });
          const response = await handler(url, options, calls);
          if (response === null || response === undefined) {
            return {
              responseCode: 500,
              header: {},
              cookies: '',
              result: ''
            };
          }
          return {
            responseCode: response.responseCode || 200,
            header: response.header || {},
            cookies: response.cookies || '',
            result: response.result || ''
          };
        },
        destroy() {}
      };
    }
  };
  loader.provide('@kit.NetworkKit', { http });
  const { CasLoginService } = loader.load('services/jxfw/CasLoginService');
  const { JxfwError, JxfwErrorKind } = loader.load('services/jxfw/JxfwModels');
  return { loader, CasLoginService, JxfwError, JxfwErrorKind, calls, logs };
}

function casAuth(ticketLocation, overrides = {}) {
  return (url, options) => {
    if (url.startsWith(`${AUTH_BASE}/authserver/login?service=`) &&
      options.method === 'GET') {
      return {
        responseCode: 200,
        header: {},
        result: overrides.loginPage || LOGIN_PAGE
      };
    }
    if (url.startsWith(`${AUTH_BASE}/authserver/checkNeedCaptcha.htl`)) {
      return { responseCode: 200, result: overrides.captcha || '{"isNeed":false}' };
    }
    if (url.startsWith(`${AUTH_BASE}/authserver/login`) &&
      options.method === 'POST') {
      return {
        responseCode: 302,
        header: { location: ticketLocation },
        cookies: overrides.authCookies || 'CASTGC=cas-secret; Path=/authserver'
      };
    }
    return null;
  };
}

function withAuth(ticketLocation, erkeHandler, overrides) {
  const auth = casAuth(ticketLocation, overrides);
  return async (url, options, calls) => {
    const authResponse = auth(url, options);
    if (authResponse !== null) {
      return authResponse;
    }
    return await erkeHandler(url, options, calls);
  };
}

async function expectJxfwError(promise, kind, messagePart) {
  let caught = null;
  try {
    await promise;
  } catch (error) {
    caught = error;
  }
  assert.ok(caught, '应当抛出 JxfwError');
  assert.equal(caught.kind, kind);
  if (messagePart) {
    assert.ok(caught.message.includes(messagePart), caught.message);
  }
}

const tests = [
  ['二课 CAS：协议 origin 校验与严格 URL 解析', async () => {
    const loader = createLoader();
    const { ErkeCasProtocol } = loader.load('services/jxfw/ErkeCasProtocol');

    assert.equal(ErkeCasProtocol.normalizeTrustedUrl(
      `${ERKE_SERVICE}?ticket=ST-1`), `${ERKE_SERVICE}?ticket=ST-1`);
    assert.equal(ErkeCasProtocol.normalizeTrustedUrl(`${ERKE_ORIGIN}/student`),
      `${ERKE_ORIGIN}/student`);
    const rejected = [
      'http://erke.gdut.edu.cn/cgi/cas-login',
      'https://erke.gdut.edu.cn.evil.com/cgi/cas-login',
      'https://sub.erke.gdut.edu.cn/cgi/cas-login',
      'https://erke.gdut.edu.cn@evil.com/cgi/cas-login',
      'https://user@erke.gdut.edu.cn/cgi/cas-login',
      'https://erke.gdut.edu.cn:444/cgi/cas-login',
      'https://erke.gdut.edu.cn\\@evil.com/',
      'javascript:alert(1)',
      '//erke.gdut.edu.cn/cgi/cas-login',
      'https://evil.com/?next=https://erke.gdut.edu.cn/'
    ];
    for (const url of rejected) {
      assert.equal(ErkeCasProtocol.normalizeTrustedUrl(url), '', url);
    }
    assert.equal(ErkeCasProtocol.resolveTrusted(
      `${ERKE_ORIGIN}/cgi/cas-login?ticket=ST-1`, '/student?token=abc'),
      `${ERKE_ORIGIN}/student?token=abc`);
    assert.equal(ErkeCasProtocol.resolveTrusted(
      `${ERKE_ORIGIN}/cgi/cas-login`, '?token=abc'),
      `${ERKE_ORIGIN}/cgi/cas-login?token=abc`);
    assert.equal(ErkeCasProtocol.resolveTrusted(
      `${ERKE_ORIGIN}/cgi/cas-login`, 'https://evil.com/student?token=abc'), '');
    assert.equal(ErkeCasProtocol.resolveTrusted(
      `${ERKE_ORIGIN}/cgi/cas-login`, '//evil.com/student?token=abc'), '');
    assert.equal(ErkeCasProtocol.isValidToken('bearer-token-123'), true);
    assert.equal(ErkeCasProtocol.isValidToken('123456|abcDEF123'), true);
    assert.equal(ErkeCasProtocol.isValidToken('1|A0'), true);
    assert.equal(ErkeCasProtocol.isValidToken('Bearer token'), false);
    assert.equal(ErkeCasProtocol.isValidToken(''), false);
    assert.equal(ErkeCasProtocol.isValidToken('null'), false);
    for (const token of [
      '|abc123',
      '123456|',
      '123|abc-def',
      '123|abc_def',
      'abc|123',
      '123|abc|456',
      '123 |abc',
      '123|abc def',
      '123｜abc',
      '１２３|abc'
    ]) {
      assert.equal(ErkeCasProtocol.isValidToken(token), false, token);
    }
  }],

  ['二课 CAS：可信回调 URL / JSON / setItem / 静态重定向令牌提取', async () => {
    const loader = createLoader();
    const { ErkeCasProtocol } = loader.load('services/jxfw/ErkeCasProtocol');

    assert.equal(ErkeCasProtocol.tokenFromUrl(
      `${ERKE_ORIGIN}/student?token=url-token-1`), 'url-token-1');
    assert.equal(ErkeCasProtocol.tokenFromUrl(
      `${ERKE_ORIGIN}/student#student-token=url-token-2`), 'url-token-2');
    assert.equal(ErkeCasProtocol.tokenFromUrl(
      'https://evil.com/student?token=url-token-3'), '');

    assert.equal(ErkeCasProtocol.tokenFromResponse('{"result":"json-token-1"}'),
      'json-token-1');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '{"code":0,"data":{"student-token":"json-token-2"}}'), 'json-token-2');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '{"res":{"result":{"token":"json-token-3"}}}'), 'json-token-3');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<script>localStorage.setItem(\'student-token\', \'html-token-1\');</script>'),
      'html-token-1');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<script>window.localStorage.setItem("student-token", JSON.stringify("html-token-2"));</script>'),
      'html-token-2');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<script>var res = {"result":"html-token-3"}; localStorage.setItem("student-token", res.result);</script>'),
      'html-token-3');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<script>localStorage.setItem("student-token", window.name);</script>'), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<script>localStorage.setItem("other-token", "html-token-x");</script>'), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      "<script>var token = '123456|abcDEF123'; var type = 'student'; " +
      "if(type === 'student'){localStorage.setItem('student-token', token);}" +
      "else{localStorage.setItem('teacher-token', token);}</script>"),
      '123456|abcDEF123');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      "<script>var token = '123456|abcDEF123'; var type = 'teacher'; " +
      "if(type === 'student'){localStorage.setItem('student-token', token);}" +
      "else{localStorage.setItem('teacher-token', token);}</script>"), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      "<script>var token = '123456|abcDEF123'; var type = \"student\"; " +
      "if (type == \"student\") localStorage.setItem('student-token', token);" +
      "</script>"), '123456|abcDEF123');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      "<script type=\"text/javascript\">var token = '123456|abcDEF123'; " +
      "var type = 'student'; if(type === 'student'){" +
      "localStorage.setItem('student-token', token);}</script>"),
      '123456|abcDEF123');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      "<script type=\"text/javascript\">var token = '123456|abcDEF123'; " +
      "let type = \"teacher\"; localStorage.setItem('student-token', token);" +
      "</script>"), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      "<script>const type = 'teacher'; var token = '123456|abcDEF123'; " +
      "localStorage.setItem('student-token', token);</script>"), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      "<script>var token = '123456|abc-def'; var type = 'student'; " +
      "if(type === 'student'){localStorage.setItem('student-token', token);}" +
      "</script>"), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<script>location.href="/student?token=html-token-4";</script>',
      `${ERKE_ORIGIN}/cgi/cas-login`), 'html-token-4');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<script>location.href="https://evil.com/?token=leak";</script>',
      `${ERKE_ORIGIN}/cgi/cas-login`), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '<meta http-equiv="refresh" content="0;url=/student#token=html-token-5">',
      `${ERKE_ORIGIN}/cgi/cas-login`), 'html-token-5');
    assert.equal(ErkeCasProtocol.tokenFromResponse(
      '{"code":401,"message":"no token"}'), '');
    assert.equal(ErkeCasProtocol.tokenFromResponse('{"result":"error"}'), '');
  }],

  ['二课 CAS：JSON 回调返回纯 token 且隔离跨域会话与日志', async () => {
    const token = 'student-bearer-token-123';
    const callbackUrl = `${ERKE_SERVICE}?ticket=ST-erke-1`;
    const env = createCasEnv(withAuth(callbackUrl, async (url) => {
      assert.equal(url, callbackUrl);
      return {
        responseCode: 200,
        cookies: '.gdut.edu.cn\tTRUE\t/\tTRUE\t0\tSHARED\tleak; ERKE_SESSION=erke-secret; Path=/',
        result: JSON.stringify({ code: 0, data: { result: token } })
      };
    }));

    const result = await env.CasLoginService.loginForErke('3124000000', 'test-password');
    assert.equal(result, token);
    assert.ok(!result.includes('Bearer'));
    const loginCall = env.calls.find((call) =>
      call.url.startsWith(`${AUTH_BASE}/authserver/login?service=`));
    assert.ok(loginCall);
    assert.ok(decodeURIComponent(loginCall.url.split('service=')[1]) === ERKE_SERVICE);
    const callbackCall = env.calls.find((call) => call.url === callbackUrl);
    assert.ok(callbackCall);
    const callbackCookie = callbackCall.header.Cookie || '';
    assert.ok(!callbackCookie.includes('CASTGC'), callbackCookie);
    assert.ok(!callbackCookie.includes('SHARED'), callbackCookie);
    assert.equal(env.calls.length, 4);
    const logged = env.logs.join('\n');
    assert.ok(!logged.includes(token));
    assert.ok(!logged.includes('test-password'));
    assert.ok(!logged.includes('ST-erke-1'));
  }],

  ['二课 CAS：HTML setItem 回调提取令牌', async () => {
    const callbackUrl = `${ERKE_SERVICE}?ticket=ST-erke-2`;
    const env = createCasEnv(withAuth(callbackUrl, async () => ({
      responseCode: 200,
      result: '<script>localStorage.setItem("student-token", "html-callback-token");' +
        'location.href="/student";</script>'
    })));
    assert.equal(
      await env.CasLoginService.loginForErke('3124000000', 'test-password'),
      'html-callback-token');
  }],

  ['二课 CAS：最终页面学生分支接受 digits|alphanumeric 令牌且拒绝非学生类型', async () => {
    const callbackUrl = `${ERKE_SERVICE}?ticket=ST-erke-student`;
    const finalPage = "<script type=\"text/javascript\">var token = '123456|abcDEF123'; var type = 'student'; " +
      "if(type === 'student'){localStorage.setItem('student-token', token);}" +
      "else{localStorage.setItem('teacher-token', token);}</script>";
    const env = createCasEnv(withAuth(callbackUrl, async (url) => {
      assert.equal(url, callbackUrl);
      return { responseCode: 200, result: finalPage };
    }));
    assert.equal(
      await env.CasLoginService.loginForErke('3124000000', 'test-password'),
      '123456|abcDEF123');
    assert.ok(env.calls.every((call) => call.usingCache === false));

    const nonStudentPage = "<script>var token = '123456|abcDEF123'; var type = 'teacher'; " +
      "if(type === 'student'){localStorage.setItem('student-token', token);}" +
      "else{localStorage.setItem('teacher-token', token);}</script>";
    const envNonStudent = createCasEnv(withAuth(callbackUrl, async () => ({
      responseCode: 200,
      result: nonStudentPage
    })));
    await expectJxfwError(
      envNonStudent.CasLoginService.loginForErke('3124000000', 'test-password'),
      envNonStudent.JxfwErrorKind.PROTOCOL);
  }],

  ['二课 CAS：网络错误日志脱敏 URL 查询参数', async () => {
    const secretUrl = `${AUTH_BASE}/authserver/checkNeedCaptcha.htl?username=3124000000&ticket=ST-secret`;
    const env = createCasEnv(async () => {
      throw new Error(`request failed for ${secretUrl}`);
    });
    let caught = null;
    try {
      await env.CasLoginService.loginForErke('3124000000', 'test-password');
    } catch (error) {
      caught = error;
    }
    assert.ok(caught);
    const logged = env.logs.join('\n');
    assert.ok(logged.includes('request failed'), logged);
    assert.ok(!logged.includes('3124000000'), logged);
    assert.ok(!logged.includes('ST-secret'), logged);
    assert.ok(!logged.includes('username='), logged);
  }],

  ['二课 CAS：同源重定向携带令牌且不请求 /student 副作用页', async () => {
    const callbackUrl = `${ERKE_SERVICE}?ticket=ST-erke-3`;
    const env = createCasEnv(withAuth(callbackUrl, async (url) => {
      if (url === callbackUrl) {
        return {
          responseCode: 302,
          header: { location: `${ERKE_ORIGIN}/student?token=redirect-token-789` }
        };
      }
      throw new Error(`不应请求 ${url}`);
    }));
    assert.equal(
      await env.CasLoginService.loginForErke('3124000000', 'test-password'),
      'redirect-token-789');
    assert.equal(env.calls.length, 4);
  }],

  ['二课 CAS：同源多跳回调保持 Erke 会话隔离并兼容包装 JSON', async () => {
    const callbackUrl = `${ERKE_SERVICE}?ticket=ST-erke-4`;
    const finishUrl = `${ERKE_ORIGIN}/cgi/cas-finish`;
    const env = createCasEnv(withAuth(callbackUrl, async (url) => {
      if (url === callbackUrl) {
        return {
          responseCode: 302,
          header: { location: finishUrl },
          cookies: 'ERKE_SESSION=erke-only; Path=/cgi\nEVIL=leak; Domain=evil.com; Path=/'
        };
      }
      assert.equal(url, finishUrl);
      return {
        responseCode: 200,
        result: '{"success":true,"response":{"result":"wrapped-token-999"}}'
      };
    }));
    assert.equal(
      await env.CasLoginService.loginForErke('3124000000', 'test-password'),
      'wrapped-token-999');
    const finishCall = env.calls.find((call) => call.url === finishUrl);
    assert.ok(finishCall);
    assert.ok((finishCall.header.Cookie || '').includes('ERKE_SESSION=erke-only'));
    assert.ok(!(finishCall.header.Cookie || '').includes('CASTGC'));
    assert.ok(!(finishCall.header.Cookie || '').includes('EVIL'));
  }],

  ['二课 CAS：拒绝非官方回调 origin / 非 HTTPS 且不访问外部地址', async () => {
    for (const callbackUrl of [
      'http://erke.gdut.edu.cn/cgi/cas-login?ticket=ST-bad-1',
      'https://erke.gdut.edu.cn.evil.com/cgi/cas-login?ticket=ST-bad-2',
      'https://erke.gdut.edu.cn@evil.com/cgi/cas-login?ticket=ST-bad-3',
      'https://erke.gdut.edu.cn:444/cgi/cas-login?ticket=ST-bad-4'
    ]) {
      const env = createCasEnv(casAuth(callbackUrl));
      await expectJxfwError(
        env.CasLoginService.loginForErke('3124000000', 'test-password'),
        env.JxfwErrorKind.PROTOCOL);
      assert.equal(env.calls.length, 3, callbackUrl);
      assert.ok(env.calls.every((call) => call.url.startsWith(AUTH_BASE)),
        callbackUrl);
    }
  }],

  ['二课 CAS：可信回调跳转外部域或缺失/动态令牌时安全报错', async () => {
    const callbackUrl = `${ERKE_SERVICE}?ticket=ST-erke-5`;
    const envRedirect = createCasEnv(withAuth(callbackUrl, async () => ({
      responseCode: 302,
      header: { location: 'https://evil.com/student?token=leak-token' }
    })));
    await expectJxfwError(
      envRedirect.CasLoginService.loginForErke('3124000000', 'test-password'),
      envRedirect.JxfwErrorKind.PROTOCOL);
    assert.ok(envRedirect.calls.every((call) => !call.url.includes('evil.com')));

    const envDynamic = createCasEnv(withAuth(callbackUrl, async () => ({
      responseCode: 200,
      result: '<script>localStorage.setItem("student-token", res.result);</script>'
    })));
    await expectJxfwError(
      envDynamic.CasLoginService.loginForErke('3124000000', 'test-password'),
      envDynamic.JxfwErrorKind.PROTOCOL);

    const envCookieOnly = createCasEnv(withAuth(callbackUrl, async () => ({
      responseCode: 200,
      cookies: 'student-token=cookie-should-not-be-token; Path=/',
      result: '<script>localStorage.setItem("student-token", null);</script>'
    })));
    await expectJxfwError(
      envCookieOnly.CasLoginService.loginForErke('3124000000', 'test-password'),
      envCookieOnly.JxfwErrorKind.PROTOCOL);

    const envUntrustedRedirectBody = createCasEnv(withAuth(callbackUrl, async () => ({
      responseCode: 302,
      header: { location: 'https://evil.com/student?token=leak-token' },
      result: '{"result":"body-token-must-not-win"}'
    })));
    await expectJxfwError(
      envUntrustedRedirectBody.CasLoginService.loginForErke(
        '3124000000', 'test-password'),
      envUntrustedRedirectBody.JxfwErrorKind.PROTOCOL);

    const envServerError = createCasEnv(withAuth(callbackUrl, async () => ({
      responseCode: 500,
      result: '{"result":"error-body-token-must-not-win"}'
    })));
    await expectJxfwError(
      envServerError.CasLoginService.loginForErke('3124000000', 'test-password'),
      envServerError.JxfwErrorKind.PROTOCOL);
  }],

  ['二课 CAS：空凭据拒绝且保留原 CAS Cookie 登录流程', async () => {
    const envEmpty = createCasEnv(async () => null);
    await expectJxfwError(
      envEmpty.CasLoginService.loginForErke('', 'test-password'),
      envEmpty.JxfwErrorKind.CREDENTIALS);
    assert.equal(envEmpty.calls.length, 0);

    const jxfwUrl = 'https://jxfw.gdut.edu.cn/new/ssoLogin?ticket=ST-jxfw';
    const env = createCasEnv(withAuth(jxfwUrl, async (url) => {
      if (url === jxfwUrl) {
        return {
          responseCode: 200,
          cookies: 'JSESSIONID=jxfw-cookie-ok; Path=/'
        };
      }
      return null;
    }));
    const cookie = await env.CasLoginService.loginForService(
      '3124000000', 'test-password', 'https://jxfw.gdut.edu.cn/new/ssoLogin',
      'JSESSIONID');
    assert.ok(cookie.includes('JSESSIONID=jxfw-cookie-ok'), cookie);
  }],

  ['教务 CAS：近期自动登录节流下 stale cookie 强制重登一次且默认行为不变', async () => {
    const jxfwTicketUrl = 'https://jxfw.gdut.edu.cn/new/ssoLogin?ticket=ST-force-1';
    let loginSerial = 0;
    const env = createCasEnv(withAuth(jxfwTicketUrl, async (url) => {
      assert.equal(url, jxfwTicketUrl);
      loginSerial++;
      return {
        responseCode: 200,
        cookies: `JSESSIONID=renewed-${loginSerial}; Path=/`
      };
    }), { credentials: { username: '3124000000', password: 'test-password' } });
    const previousAppStorage = global.AppStorage;
    const store = new Map();
    global.AppStorage = {
      get(key) { return store.get(key); },
      setOrCreate(key, value) { store.set(key, value); }
    };
    try {
      const { JxfwSession } = env.loader.load('services/jxfw/JxfwSession');
      const loginPosts = () => env.calls.filter((call) =>
        call.method === 'POST' && call.url.startsWith(`${AUTH_BASE}/authserver/login`)).length;

      assert.equal(await env.CasLoginService.autoLogin(), true);
      assert.equal(loginPosts(), 1);
      assert.equal(JxfwSession.getCookie(), 'JSESSIONID=renewed-1');
      assert.equal(await env.CasLoginService.autoLogin(), true);
      assert.equal(loginPosts(), 1);

      // 正常调用仍受 8 秒节流与已有会话快捷返回约束。
      JxfwSession.clear();
      assert.equal(await env.CasLoginService.autoLogin(), false);
      assert.equal(loginPosts(), 1);
      JxfwSession.setCookie('JSESSIONID=stale-cookie', '3124000000');
      assert.equal(await env.CasLoginService.autoLogin(), true);
      assert.equal(loginPosts(), 1);
      assert.equal(JxfwSession.getCookie(), 'JSESSIONID=stale-cookie');

      // force 同时绕过 stale cookie 快捷返回与节流，仅再重登一次。
      assert.equal(await env.CasLoginService.autoLogin(true), true);
      assert.equal(loginPosts(), 2);
      assert.equal(JxfwSession.getCookie(), 'JSESSIONID=renewed-2');
    } finally {
      if (previousAppStorage === undefined) {
        delete global.AppStorage;
      } else {
        global.AppStorage = previousAppStorage;
      }
    }
  }],

  ['教务 CAS：force autoLogin 并发时仍共享同一 autoLoginRunning', async () => {
    const env = createCasEnv(async () => null,
      { credentials: { username: '3124000000', password: 'test-password' } });
    let loginCalls = 0;
    let releaseLogin = null;
    env.CasLoginService.login = async () => {
      loginCalls++;
      await new Promise((resolve) => { releaseLogin = resolve; });
    };
    const first = env.CasLoginService.autoLogin(true);
    const second = env.CasLoginService.autoLogin(true);
    const third = env.CasLoginService.autoLogin();
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(loginCalls, 1);
    assert.equal(typeof releaseLogin, 'function');
    releaseLogin();
    assert.deepEqual(await Promise.all([first, second, third]), [true, true, true]);
    assert.equal(loginCalls, 1);
  }],

  ['教务客户端：POST 只读遇 401/登录页会清 stale 会话、强制 CAS 登录并重试一次', async () => {
    const ticketUrl = 'https://jxfw.gdut.edu.cn/new/ssoLogin?ticket=ST-client-1';
    const baseHandler = withAuth(ticketUrl, async (url, options) => {
      if (url === ticketUrl) {
        return { responseCode: 200, cookies: 'JSESSIONID=renewed-session; Path=/' };
      }
      if (url.startsWith('https://jxfw.gdut.edu.cn/xskccjxx!getDataList.action')) {
        const targetCalls = baseHandler.targetCalls++;
        if (targetCalls === 0) {
          return baseHandler.firstResponse;
        }
        assert.equal(options.header.Cookie, 'JSESSIONID=renewed-session');
        return { responseCode: 200, result: '{"total":0,"rows":[]}' };
      }
      throw new Error(`未预期的教务请求：${options.method}`);
    });
    baseHandler.targetCalls = 0;
    const scenarios = [
      { label: '401', response: { responseCode: 401, result: '' } },
      { label: 'login page', response: { responseCode: 200, result: '<html>使用统一认证中心登录</html>' } },
      { label: 'login page with SMS tab', response: { responseCode: 200,
        result: '<html>请输入学号或工号<input placeholder="请输入短信验证码"></html>' } },
      {
        label: 'authserver redirect',
        response: {
          responseCode: 302,
          header: { location: 'https://authserver.gdut.edu.cn/authserver/login?service=x' },
          result: ''
        }
      }
    ];
    for (const scenario of scenarios) {
      baseHandler.targetCalls = 0;
      baseHandler.firstResponse = scenario.response;
      const env = createCasEnv(baseHandler,
        { credentials: { username: '3124000000', password: 'test-password' } });
      const previousAppStorage = global.AppStorage;
      const storage = new Map();
      global.AppStorage = {
        get(key) { return storage.get(key); },
        setOrCreate(key, value) { storage.set(key, value); }
      };
      try {
        const { JxfwSession } = env.loader.load('services/jxfw/JxfwSession');
        const { JxfwClient } = env.loader.load('services/jxfw/JxfwClient');
        JxfwSession.setCookie('JSESSIONID=stale-session', '3124000000');
        const raw = await new JxfwClient().fetchGradePage('202601', 1, 100);
        assert.equal(raw, '{"total":0,"rows":[]}', scenario.label);
        assert.equal(baseHandler.targetCalls, 2, scenario.label);
        assert.equal(JxfwSession.getCookie(), 'JSESSIONID=renewed-session', scenario.label);
        assert.equal(env.calls.filter((call) => call.method === 'POST' &&
          call.url.includes('/xskccjxx!getDataList.action')).length, 2, scenario.label);
      } finally {
        if (previousAppStorage === undefined) delete global.AppStorage;
        else global.AppStorage = previousAppStorage;
      }
    }
  }],

  ['教务和教评：旧 401 晚到时复用同账号新会话，续期不触发页面退出', async () => {
    const previous = global.AppStorage;
    let revisions = 0;
    global.AppStorage = { get: () => revisions, setOrCreate: () => { revisions++; } };
    try {
      let release;
      const delayed = new Promise(resolve => { release = resolve; });
      const ticket = 'https://jxfw.gdut.edu.cn/new/ssoLogin?ticket=ST-shared';
      const env = createCasEnv(withAuth(ticket, async (url, options) => {
        if (url === ticket) return { cookies: 'JSESSIONID=fresh; Path=/' };
        if (options.header.Cookie === 'JSESSIONID=expired') {
          if (url.includes('xswjxx!')) await delayed;
          return { responseCode: 401 };
        }
        assert.equal(options.header.Cookie, 'JSESSIONID=fresh');
        assert.equal(options.maxRedirects, 0);
        return { result: '{"rows":[]}' };
      }), { credentials: { username: 'account', password: 'test-password' } });
      const { JxfwSession } = env.loader.load('services/jxfw/JxfwSession');
      const { JxfwClient } = env.loader.load('services/jxfw/JxfwClient');
      const { EvaluationHttpClient } = env.loader.load('services/evaluation/EvaluationClient');
      JxfwSession.setCookie('JSESSIONID=expired', 'account');
      const pending = new EvaluationHttpClient().fetchItemPage('202601', 1, 10);
      assert.equal(await new JxfwClient().fetchExams('202601'), '{"rows":[]}');
      release();
      assert.equal(await pending, '{"rows":[]}');
      assert.equal(env.calls.filter(call => call.url === ticket).length, 1);
      assert.equal(revisions, 1);
    } finally {
      global.AppStorage = previous;
    }
  }],

  ['教务客户端：登出、换号及凭据缺失时丢弃旧请求和认证结果', async () => {
    const previous = global.AppStorage;
    global.AppStorage = { get: () => 0, setOrCreate() {} };
    try {
      for (const mode of ['switch', 'logout', 'missing', 'rejected', 'sms', 'profile']) {
        let session;
        const ticket = 'https://jxfw.gdut.edu.cn/new/ssoLogin?ticket=ST-discard';
        const env = createCasEnv(withAuth(ticket, async url => {
          if (url === ticket) {
            if (mode === 'logout') session.clear();
            return { cookies: 'JSESSIONID=renewed; Path=/' };
          }
          if (mode === 'switch') session.setCookie('JSESSIONID=other', 'other');
          if (mode === 'sms') return { result: '<html>请输入短信验证码</html>' };
          if (mode === 'profile') return { result: '<html><input name="xm" value="测试用户"></html>' };
          return { responseCode: 401 };
        }), { credentials: mode === 'missing' ? null : { username: 'account', password: 'test-password' } });
        session = env.loader.load('services/jxfw/JxfwSession').JxfwSession;
        session.setCookie('JSESSIONID=old', 'account');
        const { JxfwClient } = env.loader.load('services/jxfw/JxfwClient');
        const client = new JxfwClient();
        if (mode === 'profile') {
          assert.equal(await client.fetchStudentName(), '测试用户');
        } else {
          await expectJxfwError(client.fetchAllKb('202601'), mode === 'sms' ? 'SMS' : 'SESSION');
        }
        assert.equal(env.calls.filter(call => call.url === ticket).length,
          ['logout', 'rejected'].includes(mode) ? 1 : 0, mode);
        assert.equal(session.getCookie(), mode === 'switch' ? 'JSESSIONID=other' :
          ['sms', 'profile'].includes(mode) ? 'JSESSIONID=old' : '', mode);
      }
    } finally {
      global.AppStorage = previous;
    }
  }],

  ['教务客户端：选课写入遇会话失效只重登、不自动重放 POST', async () => {
    const ticketUrl = 'https://jxfw.gdut.edu.cn/new/ssoLogin?ticket=ST-write-1';
    const env = createCasEnv(withAuth(ticketUrl, async (url) => {
      if (url === ticketUrl) {
        return { responseCode: 200, cookies: 'JSESSIONID=renewed-session; Path=/' };
      }
      if (url.includes('/xsxklist!getAdd.action')) {
        return { responseCode: 401, result: '' };
      }
      throw new Error(`未预期的教务请求：${url}`);
    }), { credentials: { username: '3124000000', password: 'test-password' } });
    const previousAppStorage = global.AppStorage;
    const storage = new Map();
    global.AppStorage = {
      get(key) { return storage.get(key); },
      setOrCreate(key, value) { storage.set(key, value); }
    };
    try {
      const { JxfwSession } = env.loader.load('services/jxfw/JxfwSession');
      const { JxfwClient } = env.loader.load('services/jxfw/JxfwClient');
      const { JxfwErrorKind } = env.loader.load('services/jxfw/JxfwModels');
      JxfwSession.setCookie('JSESSIONID=stale-session', '3124000000');
      await assert.rejects(new JxfwClient().submitSelection('course-1', '只读测试课程'),
        (error) => error.kind === JxfwErrorKind.SESSION);
      assert.equal(env.calls.filter((call) => call.url.includes('/xsxklist!getAdd.action') &&
        call.method === 'POST').length, 1);
      assert.equal(JxfwSession.getCookie(), 'JSESSIONID=renewed-session');
    } finally {
      if (previousAppStorage === undefined) delete global.AppStorage;
      else global.AppStorage = previousAppStorage;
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
