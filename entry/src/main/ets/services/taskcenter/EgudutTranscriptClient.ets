import { http } from '@kit.NetworkKit';
import { JxfwGrade } from '../../domain/model/GradeModels';
import { CasLoginService } from '../jxfw/CasLoginService';
import { CredentialsStore, SavedCredentials } from '../jxfw/CredentialsStore';
import { JxfwError, JxfwErrorKind } from '../jxfw/JxfwModels';
import { EgudutSession } from './EgudutSession';
import { JxfwSession } from '../jxfw/JxfwSession';
import {
  EgudutTranscriptParser,
  TranscriptFormInfo,
  TranscriptRenderResult,
  TranscriptStartInfo,
  TranscriptStartResult
} from './EgudutTranscriptParser';

const EGUDUT_BASE: string = 'https://e.gdut.edu.cn';
const START_URL: string = `${EGUDUT_BASE}/infoplus/form/BKSZWCJD/start`;
const START_POST_URL: string = `${EGUDUT_BASE}/infoplus/interface/start`;
const RENDER_URL: string = `${EGUDUT_BASE}/infoplus/interface/render`;
const USER_AGENT: string =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36';
export const START_REPLAY_STOPPED_MESSAGE: string =
  '成绩单申请流程会话已失效，已停止本次申请，避免重复创建草稿';

interface EgudutResponse {
  code: number;
  body: string;
  location: string;
}

interface TranscriptStartPage {
  renderUrl: string;
  startInfo: TranscriptStartInfo | null;
}



function headerObject(response: http.HttpResponse): Record<string, Object> {
  const raw: Object = response.header;
  if (typeof raw === 'string') {
    try {
      return JSON.parse(raw) as Record<string, Object>;
    } catch (error) {
      return {};
    }
  }
  return raw as Record<string, Object>;
}

function headerValueFromObject(source: Object, name: string): string {
  const headers: Record<string, Object> = source as Record<string, Object>;
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() === name.toLowerCase()) {
      const value: Object = headers[key];
      if (Array.isArray(value)) {
        return (value as Object[]).map((item: Object) => String(item)).join(', ');
      }
      return String(value);
    }
  }
  return '';
}

function headerValue(response: http.HttpResponse, name: string): string {
  return headerValueFromObject(headerObject(response), name);
}

function resolveUrl(base: string, location: string): string {
  if (location.startsWith('http://') || location.startsWith('https://') ||
    location.startsWith('//')) {
    return location;
  }
  const schemeEnd: number = base.indexOf('://');
  if (schemeEnd < 0) {
    return location;
  }
  const hostStart: number = schemeEnd + 3;
  const pathStart: number = base.indexOf('/', hostStart);
  const origin: string = pathStart < 0 ? base : base.substring(0, pathStart);
  return `${origin}${location.startsWith('/') ? '' : '/'}${location}`;
}

/**
 * Native client for the e.gdut.edu.cn task-center app `BKSZWCJD`
 * (全日制本科生中文成绩单申请).
 *
 * Opens the official workflow entry only during an explicit user query, parses
 * its loading page without executing scripts, performs one official start
 * request to obtain the current user's form render URL, then reads that form
 * through the read-only render POST. Never submits, fills or edits the form.
 */
export class EgudutTranscriptClient {
  private static mergeCookies(base: string, raw: string): string {
    const names: string[] = [];
    const values: string[] = [];
    const set = (name: string, value: string): void => {
      if (name.length === 0) {
        return;
      }
      const index: number = names.indexOf(name);
      if (index >= 0) {
        values[index] = value;
      } else {
        names.push(name);
        values.push(value);
      }
    };
    for (const part of base.split(';')) {
      const trimmed: string = part.trim();
      const equals: number = trimmed.indexOf('=');
      if (equals > 0) {
        set(trimmed.substring(0, equals).trim(), trimmed.substring(equals + 1).trim());
      }
    }
    if (raw.length > 0) {
      if (raw.includes('\t')) {
        for (const line of raw.split(/\r?\n/)) {
          const columns: string[] = line.trim().split('\t');
          if (columns.length >= 7) {
            set(columns[5].trim(), columns.slice(6).join('\t').trim());
          }
        }
      } else {
        for (const part of raw.split(/\r?\n|,(?=\s*[^;=\s]+=)/)) {
          const first: string = part.split(';')[0].trim();
          const equals: number = first.indexOf('=');
          if (equals > 0) {
            set(first.substring(0, equals).trim(), first.substring(equals + 1).trim());
          }
        }
      }
    }
    const result: string[] = [];
    for (let i = 0; i < names.length; i++) {
      if ((names[i] === 'SESSION' || names[i] === 'INGRESSCOOKIE') && values[i].length > 0) {
        result.push(`${names[i]}=${values[i]}`);
      }
    }
    return result.join('; ');
  }

  private static cookieValue(header: string, name: string): string {
    for (const part of header.split(';')) {
      const trimmed: string = part.trim();
      const equals: number = trimmed.indexOf('=');
      if (equals > 0 && trimmed.substring(0, equals).trim() === name) {
        const value: string = trimmed.substring(equals + 1).trim();
        if (value.length > 0) {
          return `${name}=${value}`;
        }
      }
    }
    return '';
  }

  private static isFormRenderUrl(url: string): boolean {
    return /^https:\/\/e\.gdut\.edu\.cn\/infoplus\/form\/[1-9][0-9]*\/render(?:\?[^\s#\\]*)?$/.test(url);
  }

  private static isAllowedRequest(method: http.RequestMethod, url: string): boolean {
    if (!EgudutTranscriptClient.isOfficialUrl(url)) {
      return false;
    }
    if (method === http.RequestMethod.GET) {
      return url === START_URL || EgudutTranscriptClient.isFormRenderUrl(url);
    }
    return method === http.RequestMethod.POST &&
      (url === START_POST_URL || url === RENDER_URL);
  }

  private static isOfficialUrl(url: string): boolean {
    if (!(url === EGUDUT_BASE || url.startsWith(`${EGUDUT_BASE}/`) ||
      url.startsWith(`${EGUDUT_BASE}?`))) {
      return false;
    }
    return !/[\s\r\n\t\\]/.test(url);
  }

  private static pathOf(url: string): string {
    const schemeEnd: number = url.indexOf('://');
    if (schemeEnd < 0) {
      return '';
    }
    const hostStart: number = schemeEnd + 3;
    const pathStart: number = url.indexOf('/', hostStart);
    if (pathStart < 0) {
      return '/';
    }
    let end: number = url.length;
    const query: number = url.indexOf('?', pathStart);
    if (query >= 0 && query < end) {
      end = query;
    }
    const hash: number = url.indexOf('#', pathStart);
    if (hash >= 0 && hash < end) {
      end = hash;
    }
    return url.substring(pathStart, end);
  }

  private static isOfficialAuthLoginUrl(url: string): boolean {
    if (!url.startsWith('https://authserver.gdut.edu.cn/') ||
      /[\s\r\n\t\\]/.test(url)) {
      return false;
    }
    const path: string = EgudutTranscriptClient.pathOf(url).toLowerCase();
    return path === '/authserver/login' || path.startsWith('/authserver/login/');
  }

  private static isLoginRedirect(url: string): boolean {
    if (EgudutTranscriptClient.isOfficialUrl(url)) {
      const path: string = EgudutTranscriptClient.pathOf(url).toLowerCase();
      return path === '/infoplus/login' || path.startsWith('/infoplus/login/') ||
        path.startsWith('/sso/');
    }
    return EgudutTranscriptClient.isOfficialAuthLoginUrl(url);
  }

  /**
   * Replace the task-center session with a fresh task-center OAuth/CAS login.
   * Login ends at the task-center endpoint. Application form creation happens
   * only later in submitStart() from an explicit user query.
   */
  private static async ensureLoggedIn(): Promise<void> {
    const epoch: number = JxfwSession.epoch();
    const saved: SavedCredentials | null = await CredentialsStore.load();
    EgudutTranscriptClient.checkAccount(epoch);
    if (saved === null) {
      EgudutSession.clear();
      throw new JxfwError('请先登录教务后再查询成绩单', JxfwErrorKind.CREDENTIALS);
    }
    try {
      const cookie: string = await CasLoginService.loginForTaskCenterTranscript(
        saved.username, saved.password);
      EgudutTranscriptClient.checkAccount(epoch);
      const sessionCookie: string = EgudutTranscriptClient.cookieValue(cookie, 'SESSION');
      if (sessionCookie.length === 0) {
        throw new JxfwError('统一认证成功，但未取得成绩单服务会话', JxfwErrorKind.PROTOCOL);
      }
      EgudutSession.setCookie(cookie);
    } catch (error) {
      EgudutTranscriptClient.checkAccount(epoch);
      EgudutSession.clear();
      if (error instanceof JxfwError) {
        throw error;
      }
      throw new JxfwError('登录学校办事大厅失败，请稍后重试', JxfwErrorKind.NETWORK);
    }
  }

  private static checkAccount(epoch: number): void {
    if (epoch !== JxfwSession.epoch()) {
      throw new JxfwError('登录账号已变化，请重新操作', JxfwErrorKind.CREDENTIALS);
    }
  }

  private static async request(
    method: http.RequestMethod,
    url: string,
    body: string = '',
    contentType: string = '',
    referer: string = '',
    includeCookie: boolean = true
  ): Promise<EgudutResponse> {
    if (!EgudutTranscriptClient.isAllowedRequest(method, url)) {
      throw new JxfwError('成绩单请求路径不在允许范围内', JxfwErrorKind.PROTOCOL);
    }
    if (referer.length > 0 && !EgudutTranscriptClient.isOfficialUrl(referer)) {
      throw new JxfwError('成绩单请求来源地址不安全', JxfwErrorKind.PROTOCOL);
    }
    const epoch: number = JxfwSession.epoch();
    const client = http.createHttp();
    let redirectHeaders: Object | null = null;
    client.on('headersReceive', (headers: Object) => {
      redirectHeaders = headers;
    });
    try {
      const headers: Record<string, string> = {
        'User-Agent': USER_AGENT,
        'Accept': method === http.RequestMethod.GET
          ? 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8'
          : 'application/json, text/javascript, */*; q=0.01',
        'Accept-Language': 'zh-CN,zh;q=0.9'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (contentType.length > 0) {
        headers['Content-Type'] = contentType;
      }
      if (method !== http.RequestMethod.GET) {
        headers['X-Requested-With'] = 'XMLHttpRequest';
      }
      if (url === START_POST_URL) {
        headers['Origin'] = EGUDUT_BASE;
      }
      if (includeCookie && EgudutSession.getCookie().length > 0) {
        headers['Cookie'] = EgudutSession.getCookie();
      }
      const response = await client.request(url, {
        method: method,
        header: headers,
        connectTimeout: 15000,
        readTimeout: 25000,
        expectDataType: http.HttpDataType.STRING,
        maxRedirects: 0,
        usingCache: false,
        extraData: body.length > 0 ? body : undefined
      });
      EgudutTranscriptClient.checkAccount(epoch);
      const rawResponseCookies: string =
        typeof response.cookies === 'string' ? response.cookies : '';
      const cookies: string = rawResponseCookies.length > 0
        ? rawResponseCookies : headerValue(response, 'set-cookie');
      if (includeCookie && cookies.length > 0) {
        EgudutSession.setCookie(
          EgudutTranscriptClient.mergeCookies(EgudutSession.getCookie(), cookies));
      }
      const code: number = response.responseCode;
      if (code === 401) {
        EgudutSession.clear();
        throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
      }
      if (code === 403) {
        throw new JxfwError('无权访问成绩单服务（HTTP 403）', JxfwErrorKind.PROTOCOL);
      }
      if (code >= 400) {
        throw new JxfwError(`成绩单服务 HTTP ${code}`, JxfwErrorKind.NETWORK);
      }
      const text: string = typeof response.result === 'string' ? response.result : '';
      return {
        code: code,
        body: text,
        location: headerValue(response, 'location')
      };
    } catch (error) {
      if (error instanceof JxfwError) {
        throw error;
      }
      EgudutTranscriptClient.checkAccount(epoch);
      if (redirectHeaders !== null) {
        const location: string = headerValueFromObject(redirectHeaders, 'location');
        if (location.length > 0) {
          const rawCookies: string = headerValueFromObject(redirectHeaders, 'set-cookie');
          if (includeCookie && rawCookies.length > 0) {
            EgudutSession.setCookie(
              EgudutTranscriptClient.mergeCookies(EgudutSession.getCookie(), rawCookies));
          }
          return { code: 302, body: '', location: location };
        }
      }
      throw new JxfwError('无法连接学校办事大厅，请检查网络', JxfwErrorKind.NETWORK);
    } finally {
      client.destroy();
    }
  }

  private static async loadStartPage(): Promise<TranscriptStartPage> {
    let response: EgudutResponse;
    try {
      response = await EgudutTranscriptClient.request(
        http.RequestMethod.GET, START_URL, '', '', `${EGUDUT_BASE}/taskcenter/nologin/appall`);
    } catch (error) {
      if (error instanceof JxfwError) {
        throw error;
      }
      throw new JxfwError('成绩单查询失败，请稍后重试', JxfwErrorKind.PROTOCOL);
    }
    if (response.code >= 300 && response.code < 400 && response.location.length > 0) {
      const next: string = resolveUrl(START_URL, response.location);
      if (EgudutTranscriptClient.isLoginRedirect(next)) {
        EgudutSession.clear();
        throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
      }
      if (EgudutTranscriptClient.isFormRenderUrl(next)) {
        return { renderUrl: next, startInfo: null };
      }
      throw new JxfwError('成绩单页面返回了非预期的官方地址', JxfwErrorKind.PROTOCOL);
    }
    if (response.code !== 200) {
      throw new JxfwError(`成绩单页面返回异常（HTTP ${response.code}）`, JxfwErrorKind.PROTOCOL);
    }
    if (EgudutTranscriptParser.isLoginPage(response.body)) {
      EgudutSession.clear();
      throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
    }
    const startInfo: TranscriptStartInfo | null =
      EgudutTranscriptParser.parseStartForm(response.body);
    if (startInfo === null) {
      throw new JxfwError('成绩单启动页信息无效，请稍后重试', JxfwErrorKind.PROTOCOL);
    }
    return { renderUrl: '', startInfo: startInfo };
  }

  private static async submitStart(info: TranscriptStartInfo): Promise<string> {
    const context: Record<string, string> = {
      '_VAR_URL': START_URL,
      '_VAR_URL_Attr': '{}'
    };
    const body: string = [
      `idc=${encodeURIComponent(info.idc)}`,
      `release=${encodeURIComponent(info.release)}`,
      `csrfToken=${encodeURIComponent(info.csrfToken)}`,
      `formData=${encodeURIComponent(JSON.stringify(context))}`
    ].join('&');
    let response: EgudutResponse;
    try {
      response = await EgudutTranscriptClient.request(
        http.RequestMethod.POST, START_POST_URL, body,
        'application/x-www-form-urlencoded; charset=UTF-8', START_URL);
    } catch (error) {
      if (error instanceof JxfwError && error.kind === JxfwErrorKind.SESSION) {
        throw new JxfwError(START_REPLAY_STOPPED_MESSAGE, JxfwErrorKind.SESSION);
      }
      if (error instanceof JxfwError) {
        throw error;
      }
      throw new JxfwError('成绩单启动申请失败，请稍后重试', JxfwErrorKind.PROTOCOL);
    }
    if (response.code >= 300 && response.code < 400 && response.location.length > 0) {
      const next: string = resolveUrl(START_POST_URL, response.location);
      if (EgudutTranscriptClient.isLoginRedirect(next)) {
        EgudutSession.clear();
        throw new JxfwError(START_REPLAY_STOPPED_MESSAGE, JxfwErrorKind.SESSION);
      }
      throw new JxfwError('成绩单启动申请失败，请稍后重试', JxfwErrorKind.PROTOCOL);
    }
    if (response.code !== 200) {
      throw new JxfwError(`成绩单页面返回异常（HTTP ${response.code}）`, JxfwErrorKind.PROTOCOL);
    }
    if (EgudutTranscriptParser.isLoginPage(response.body)) {
      EgudutSession.clear();
      throw new JxfwError(START_REPLAY_STOPPED_MESSAGE, JxfwErrorKind.SESSION);
    }
    const result: TranscriptStartResult = EgudutTranscriptParser.parseStartResult(response.body);
    if (result.ecode === 'USER_LOGIN_REQUIRED') {
      EgudutSession.clear();
      throw new JxfwError(START_REPLAY_STOPPED_MESSAGE, JxfwErrorKind.SESSION);
    }
    if (result.renderUrl.length > 0 &&
      (result.errno === 0 || result.ecode === 'INSTANCE_START_EXCEEDED')) {
      return result.renderUrl;
    }
    throw new JxfwError('成绩单启动申请失败，请稍后重试', JxfwErrorKind.PROTOCOL);
  }

  private static async loadForm(renderUrl: string): Promise<TranscriptFormInfo> {
    if (!EgudutTranscriptClient.isFormRenderUrl(renderUrl)) {
      throw new JxfwError('成绩单页面返回了非预期的官方地址', JxfwErrorKind.PROTOCOL);
    }
    let response: EgudutResponse;
    try {
      response = await EgudutTranscriptClient.request(
        http.RequestMethod.GET, renderUrl, '', '', START_URL);
    } catch (error) {
      if (error instanceof JxfwError) {
        throw error;
      }
      throw new JxfwError('成绩单查询失败，请稍后重试', JxfwErrorKind.PROTOCOL);
    }
    if (response.code >= 300 && response.code < 400 && response.location.length > 0) {
      const next: string = resolveUrl(renderUrl, response.location);
      if (EgudutTranscriptClient.isLoginRedirect(next)) {
        EgudutSession.clear();
        throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
      }
      throw new JxfwError('成绩单页面返回了非预期的官方地址', JxfwErrorKind.PROTOCOL);
    }
    if (response.code !== 200) {
      throw new JxfwError(`成绩单页面返回异常（HTTP ${response.code}）`, JxfwErrorKind.PROTOCOL);
    }
    if (EgudutTranscriptParser.isLoginPage(response.body)) {
      EgudutSession.clear();
      throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
    }
    const info: TranscriptFormInfo | null =
      EgudutTranscriptParser.parseFormInfo(response.body, renderUrl);
    if (info === null || info.csrfToken.length === 0) {
      const problem: string = EgudutTranscriptParser.shellProblem(response.body);
      if (problem.length > 0) {
        throw new JxfwError(problem, JxfwErrorKind.PROTOCOL);
      }
      throw new JxfwError('成绩单页面结构已变化，请稍后重试', JxfwErrorKind.PROTOCOL);
    }
    return info;
  }

  private static async renderForm(info: TranscriptFormInfo): Promise<JxfwGrade[]> {
    let csrf: string = info.csrfToken;
    for (let attempt = 0; attempt < 2; attempt++) {
      const body: string = [
        `stepId=${encodeURIComponent(info.stepId)}`,
        'instanceId=',
        'admin=false',
        `rand=${Math.random()}`,
        'width=900',
        'lang=zh_CN',
        `csrfToken=${encodeURIComponent(csrf)}`
      ].join('&');
      const response: EgudutResponse = await EgudutTranscriptClient.request(
        http.RequestMethod.POST, RENDER_URL, body,
        'application/x-www-form-urlencoded; charset=UTF-8', info.renderUrl);
      if (response.code >= 300 && response.code < 400 && response.location.length > 0) {
        const next: string = resolveUrl(RENDER_URL, response.location);
        if (EgudutTranscriptClient.isLoginRedirect(next)) {
          EgudutSession.clear();
          throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
        }
        throw new JxfwError('成绩单接口返回了异常跳转', JxfwErrorKind.PROTOCOL);
      }
      if (response.code === 200 && EgudutTranscriptParser.isLoginPage(response.body)) {
        EgudutSession.clear();
        throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
      }
      const result: TranscriptRenderResult = EgudutTranscriptParser.parseRender(response.body);
      if (result.ecode === 'SAFETY_PROTECTION_CSRF' && result.csrfToken.length > 0 && attempt === 0) {
        csrf = result.csrfToken;
        continue;
      }
      if (result.ecode === 'USER_LOGIN_REQUIRED') {
        EgudutSession.clear();
        throw new JxfwError('成绩单会话已失效，请重新登录', JxfwErrorKind.SESSION);
      }
      if (result.ecode === 'ACCESS_DENIED') {
        throw new JxfwError('学校办事大厅暂不允许读取成绩单表单', JxfwErrorKind.PROTOCOL);
      }
      if (result.errno !== 0) {
        throw new JxfwError('成绩单接口返回错误', JxfwErrorKind.PROTOCOL);
      }
      return result.grades;
    }
    throw new JxfwError('成绩单接口校验失败，请稍后重试', JxfwErrorKind.PROTOCOL);
  }

  private static pending: Promise<JxfwGrade[]> | null = null;
  private static pendingEpoch: number = -1;

  /** Concurrent views share one explicit query per account epoch. */
  static async fetchGrades(): Promise<JxfwGrade[]> {
    const epoch: number = JxfwSession.epoch();
    if (EgudutTranscriptClient.pending !== null && EgudutTranscriptClient.pendingEpoch === epoch) {
      return EgudutTranscriptClient.pending;
    }
    const task: Promise<JxfwGrade[]> = EgudutTranscriptClient.queryGrades(epoch);
    EgudutTranscriptClient.pending = task;
    EgudutTranscriptClient.pendingEpoch = epoch;
    try {
      return await task;
    } finally {
      if (EgudutTranscriptClient.pending === task) {
        EgudutTranscriptClient.pending = null;
      }
    }
  }

  private static async queryGrades(epoch: number): Promise<JxfwGrade[]> {
    await EgudutTranscriptClient.ensureLoggedIn();
    EgudutTranscriptClient.checkAccount(epoch);
    let reloginUsed: boolean = false;
    let startPage: TranscriptStartPage;
    try {
      startPage = await EgudutTranscriptClient.loadStartPage();
    } catch (error) {
      if (error instanceof JxfwError && error.kind === JxfwErrorKind.SESSION && !reloginUsed) {
        reloginUsed = true;
        EgudutTranscriptClient.checkAccount(epoch);
        await EgudutTranscriptClient.ensureLoggedIn();
        EgudutTranscriptClient.checkAccount(epoch);
        try {
          startPage = await EgudutTranscriptClient.loadStartPage();
        } catch (retryError) {
          if (retryError instanceof JxfwError) {
            throw retryError;
          }
          throw new JxfwError('成绩单查询失败，请稍后重试', JxfwErrorKind.PROTOCOL);
        }
      } else if (error instanceof JxfwError) {
        throw error;
      } else {
        throw new JxfwError('成绩单查询失败，请稍后重试', JxfwErrorKind.PROTOCOL);
      }
    }
    let renderUrl: string = startPage.renderUrl;
    if (renderUrl.length === 0) {
      if (startPage.startInfo === null) {
        throw new JxfwError('成绩单启动页信息无效，请稍后重试', JxfwErrorKind.PROTOCOL);
      }
      renderUrl = await EgudutTranscriptClient.submitStart(startPage.startInfo);
    }
    EgudutTranscriptClient.checkAccount(epoch);
    const readOnce: () => Promise<JxfwGrade[]> = async (): Promise<JxfwGrade[]> => {
      const info: TranscriptFormInfo = await EgudutTranscriptClient.loadForm(renderUrl);
      return await EgudutTranscriptClient.renderForm(info);
    };
    try {
      return await readOnce();
    } catch (error) {
      if (!(error instanceof JxfwError) || error.kind !== JxfwErrorKind.SESSION ||
        error.message === START_REPLAY_STOPPED_MESSAGE || reloginUsed) {
        if (error instanceof JxfwError) {
          throw error;
        }
        throw new JxfwError('成绩单查询失败，请稍后重试', JxfwErrorKind.PROTOCOL);
      }
      EgudutTranscriptClient.checkAccount(epoch);
      await EgudutTranscriptClient.ensureLoggedIn();
      EgudutTranscriptClient.checkAccount(epoch);
      try {
        return await readOnce();
      } catch (retryError) {
        if (retryError instanceof JxfwError) {
          throw retryError;
        }
        throw new JxfwError('重新登录后仍无法读取成绩单，请稍后重试', JxfwErrorKind.PROTOCOL);
      }
    }
  }
}
