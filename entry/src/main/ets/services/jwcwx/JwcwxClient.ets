import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CasLoginService } from '../jxfw/CasLoginService';
import { JxfwSession } from '../jxfw/JxfwSession';
import { isCasRedirect } from '../jxfw/AuthResponse';
import { CredentialsStore, SavedCredentials } from '../jxfw/CredentialsStore';
import {
  ClassroomBuilding,
  ClassroomOccupancy,
  ClassroomRoom,
  JwcwxError,
  JwcwxErrorKind
} from './JwcwxModels';
import { JwcwxParser } from './JwcwxParser';

const HOST: string = 'https://jwcwx.gdut.edu.cn';
const HOST_NAME: string = 'jwcwx.gdut.edu.cn';
const SERVICE: string = 'http://jwcwx.gdut.edu.cn/login/cas';
const USER_AGENT: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';

interface CookieValue {
  name: string;
  value: string;
  domain: string;
}

class CookieJar {
  private cookies: CookieValue[] = [];
  private allowedHost: string = '';

  constructor(allowedHost: string = '') {
    this.allowedHost = CookieJar.normalizeDomain(allowedHost);
  }

  clear(): void {
    this.cookies = [];
  }

  setHeader(raw: string, host: string = ''): void {
    const domain: string = this.allowedHost.length > 0
      ? this.allowedHost : CookieJar.normalizeDomain(host);
    if (domain.length === 0) {
      return;
    }
    for (const part of raw.split(';')) {
      const token: string = part.trim();
      const equals: number = token.indexOf('=');
      if (equals > 0) {
        this.put(token.substring(0, equals).trim(),
          token.substring(equals + 1).trim(), domain, domain);
      }
    }
  }

  addRaw(raw: string, host: string = ''): void {
    if (raw.length === 0) {
      return;
    }
    const sourceHost: string = CookieJar.normalizeDomain(host);
    if (raw.includes('\t')) {
      for (const line of raw.split(/\r?\n/)) {
        const trimmed: string = line.trim();
        if (trimmed.length === 0) {
          continue;
        }
        const columns: string[] = trimmed.split('\t');
        if (columns.length >= 7 && columns[5].trim().length > 0) {
          const rawDomain: string = columns[0].trim();
          const domain: string = rawDomain.length > 0
            ? CookieJar.normalizeDomain(rawDomain) : sourceHost;
          this.put(columns[5].trim(), columns.slice(6).join('\t').trim(), domain, sourceHost);
        }
      }
      return;
    }
    for (const part of raw.split(/\r?\n|,(?=\s*[^;=\s]+=)/)) {
      const first: string = part.split(';')[0].trim();
      const equals: number = first.indexOf('=');
      if (equals <= 0) {
        continue;
      }
      const domainMatch: RegExpExecArray | null = /;\s*domain\s*=\s*([^;]+)/i.exec(part);
      const domain: string = domainMatch !== null
        ? CookieJar.normalizeDomain(domainMatch[1].trim()) : sourceHost;
      this.put(first.substring(0, equals).trim(),
        first.substring(equals + 1).trim(), domain, sourceHost);
    }
  }

  private put(name: string, value: string, domain: string, sourceHost: string): void {
    const normalized: string = CookieJar.normalizeDomain(domain);
    if (name.length === 0 || normalized.length === 0) {
      return;
    }
    if (this.allowedHost.length > 0) {
      if (sourceHost !== this.allowedHost) {
        return;
      }
      if (normalized !== this.allowedHost &&
        !this.allowedHost.endsWith('.' + normalized)) {
        return;
      }
    }
    const existing: CookieValue | undefined = this.cookies.find((item: CookieValue) =>
      item.name === name && item.domain === normalized);
    if (existing === undefined) {
      this.cookies.push({ name: name, value: value, domain: normalized });
    } else {
      existing.value = value;
    }
  }

  private static normalizeDomain(domain: string): string {
    let value: string = domain.trim().toLowerCase();
    value = value.replace(/^#httponly_/, '');
    value = value.replace(/^\./, '');
    const colon: number = value.indexOf(':');
    if (colon >= 0) {
      value = value.substring(0, colon);
    }
    return value;
  }

  private static matches(cookieDomain: string, host: string): boolean {
    return cookieDomain.length === 0 || host === cookieDomain ||
      host.endsWith('.' + cookieDomain);
  }

  header(host: string = ''): string {
    const target: string = CookieJar.normalizeDomain(host);
    if (this.allowedHost.length > 0 && target !== this.allowedHost) {
      return '';
    }
    return this.cookies
      .filter((item: CookieValue) => target.length === 0 ||
        CookieJar.matches(item.domain, target))
      .map((item: CookieValue) => `${item.name}=${item.value}`).join('; ');
  }

  has(name: string, host: string = ''): boolean {
    const target: string = CookieJar.normalizeDomain(host);
    if (this.allowedHost.length > 0 && target.length > 0 && target !== this.allowedHost) {
      return false;
    }
    return this.cookies.some((item: CookieValue) => item.name === name &&
      item.value.length > 0 && (target.length === 0 || CookieJar.matches(item.domain, target)));
  }
}

interface JwcwxResponse {
  code: number;
  body: string;
  location: string;
}

function hostOf(url: string): string {
  const match: RegExpExecArray | null = /^https?:\/\/([^\/?#]+)/i.exec(url.trim());
  if (match === null) {
    return '';
  }
  let authority: string = match[1].toLowerCase();
  const at: number = authority.lastIndexOf('@');
  if (at >= 0) {
    authority = authority.substring(at + 1);
  }
  const colon: number = authority.indexOf(':');
  if (colon >= 0) {
    authority = authority.substring(0, colon);
  }
  return authority;
}

function headerObject(response: http.HttpResponse): Record<string, Object> {
  const raw: Object = response.header;
  if (raw === null || raw === undefined) {
    return {};
  }
  if (typeof raw === 'string') {
    try {
      return JSON.parse(raw) as Record<string, Object>;
    } catch (error) {
      return {};
    }
  }
  if (typeof raw !== 'object') {
    return {};
  }
  return raw as Record<string, Object>;
}

function headerValue(response: http.HttpResponse, name: string): string {
  const headers: Record<string, Object> = headerObject(response);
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

function headerValueFromObject(source: Object, name: string): string {
  if (source === null || source === undefined || typeof source !== 'object') {
    return '';
  }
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

function resolveUrl(base: string, location: string): string {
  if (location.startsWith('//')) {
    return `https:${location}`;
  }
  if (location.startsWith('http://') || location.startsWith('https://')) {
    return location;
  }
  const match: RegExpExecArray | null = /^https?:\/\/[^\/]+/.exec(base);
  const origin: string = match === null ? HOST : match[0];
  return `${origin}${location.startsWith('/') ? '' : '/'}${location}`;
}

function isSessionRedirect(location: string): boolean {
  return isCasRedirect(location) || /^https:\/\/jwcwx\.gdut\.edu\.cn\/login(?:[/?#]|$)/.test(location);
}

function htmlLooksLikeLogin(body: string): boolean {
  return body.includes('/login/openid') || body.includes('统一认证中心登录') ||
    body.includes('id="pwdEncryptSalt"');
}

export class JwcwxClient {
  private jar: CookieJar = new CookieJar(HOST_NAME);
  private loggedIn: boolean = false;
  private sessionEpoch: number = 0;
  private loginPromise: Promise<void> | null = null;
  private loginGeneration: number = 0;
  private accountEpoch: number = JxfwSession.epoch();

  async fetchBuildings(): Promise<ClassroomBuilding[]> {
    return await this.withSession<ClassroomBuilding[]>(async () => {
      return JwcwxParser.parseBuildings(
        await this.get(`${HOST}/free-class-room/buildingData?jwCode=`, true));
    });
  }

  async fetchRooms(buildingCode: string): Promise<ClassroomRoom[]> {
    return await this.withSession<ClassroomRoom[]>(async () => {
      const encoded: string = encodeURIComponent(buildingCode);
      return JwcwxParser.parseRooms(
        await this.get(`${HOST}/free-class-room/classroom/${encoded}?jwCode=`, false));
    });
  }

  async fetchOccupancy(buildingCode: string, date: string): Promise<ClassroomOccupancy[]> {
    return await this.withSession<ClassroomOccupancy[]>(async () => {
      const building: string = encodeURIComponent(buildingCode);
      const day: string = encodeURIComponent(date);
      return JwcwxParser.parseOccupancy(
        await this.get(`${HOST}/free-class-room/classroomUsedData?jwCode=&jzwdm=${building}&rq=${day}`,
          true));
    });
  }

  private async withSession<T>(operation: () => Promise<T>): Promise<T> {
    if (this.accountEpoch !== JxfwSession.epoch()) {
      this.accountEpoch = JxfwSession.epoch();
      this.loggedIn = false;
      this.sessionEpoch++;
      this.loginGeneration++;
      this.loginPromise = null;
      this.jar = new CookieJar(HOST_NAME);
    }
    const account: number = this.accountEpoch;
    await this.ensureLogin();
    const epoch: number = this.sessionEpoch;
    try {
      return await operation();
    } catch (error) {
      if (!(error instanceof JwcwxError) || error.kind !== JwcwxErrorKind.SESSION) {
        const failure: JwcwxError = error as JwcwxError;
        throw failure;
      }
      if (account !== JxfwSession.epoch()) {
        throw new JwcwxError('登录账号已变化，请重新操作', JwcwxErrorKind.CREDENTIALS);
      }
      await this.recoverSession(epoch);
    }
    const retryEpoch: number = this.sessionEpoch;
    try {
      return await operation();
    } catch (error) {
      if (error instanceof JwcwxError && error.kind === JwcwxErrorKind.SESSION &&
        this.sessionEpoch === retryEpoch) {
        this.loggedIn = false;
        this.sessionEpoch++;
        this.jar.clear();
      }
      const failure: JwcwxError = error as JwcwxError;
      throw failure;
    }
  }

  private async recoverSession(failedEpoch: number): Promise<void> {
    if (this.sessionEpoch === failedEpoch) {
      this.loggedIn = false;
      this.sessionEpoch++;
      this.jar.clear();
    }
    await this.ensureLogin();
  }

  private async ensureLogin(): Promise<void> {
    if (this.loggedIn && this.jar.has('JSESSIONID')) {
      return;
    }
    if (this.loginPromise !== null) {
      await this.loginPromise;
      return;
    }
    const generation: number = ++this.loginGeneration;
    const task: Promise<void> = this.performLogin(generation);
    this.loginPromise = task;
    try {
      await task;
    } finally {
      if (this.loginPromise === task) {
        this.loginPromise = null;
      }
    }
  }

  private async performLogin(generation: number): Promise<void> {
    this.loggedIn = false;
    this.jar.clear();
    const saved: SavedCredentials | null = await CredentialsStore.load();
    if (saved === null) {
      throw new JwcwxError('请先在教务同步中登录，再查询空教室', JwcwxErrorKind.CREDENTIALS);
    }
    let lastError: JwcwxError | null = null;
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        await this.loginOnce(saved, generation);
        return;
      } catch (error) {
        const failure: JwcwxError = error as JwcwxError;
        lastError = failure;
        if (this.loginGeneration === generation) {
          this.loggedIn = false;
        }
        if (!(error instanceof JwcwxError) || error.kind !== JwcwxErrorKind.NETWORK) {
          throw failure;
        }
        if (generation !== this.loginGeneration) {
          throw new JwcwxError('教室查询登录状态已变化，请重试', JwcwxErrorKind.SESSION);
        }
        if (attempt < 2) {
          await new Promise<void>((resolve: () => void) => {
            setTimeout(() => resolve(), 800);
          });
        }
      }
    }
    if (lastError !== null) {
      throw lastError;
    }
    throw new JwcwxError('无法登录教室查询系统，请检查校园网/VPN', JwcwxErrorKind.NETWORK);
  }

  private async loginOnce(saved: SavedCredentials, generation: number): Promise<void> {
    try {
      const cookie: string = await CasLoginService.loginForService(saved.username, saved.password, SERVICE);
      if (generation !== this.loginGeneration) {
        throw new JwcwxError('教室查询登录状态已变化，请重试', JwcwxErrorKind.SESSION);
      }
      const candidate: CookieJar = new CookieJar(HOST_NAME);
      candidate.setHeader(cookie, HOST_NAME);
      if (!candidate.has('JSESSIONID')) {
        throw new JwcwxError('教室查询系统会话建立失败', JwcwxErrorKind.PROTOCOL);
      }
      // A 200 response can still contain a -403 login-required envelope.
      JwcwxParser.parseBuildings(await this.get(
        `${HOST}/free-class-room/buildingData?jwCode=`, true, candidate));
      if (generation !== this.loginGeneration) {
        throw new JwcwxError('教室查询登录状态已变化，请重试', JwcwxErrorKind.SESSION);
      }
      if (!candidate.has('JSESSIONID')) {
        throw new JwcwxError('教室查询系统会话建立失败', JwcwxErrorKind.PROTOCOL);
      }
      this.jar = candidate;
      this.loggedIn = true;
      this.sessionEpoch++;
    } catch (error) {
      if (this.loginGeneration === generation) {
        this.loggedIn = false;
      }
      if (error instanceof JwcwxError) {
        throw error;
      }
      throw new JwcwxError('无法登录教室查询系统，请检查校园网/VPN', JwcwxErrorKind.NETWORK);
    }
  }

  private async get(url: string, xhr: boolean, jar: CookieJar = this.jar): Promise<string> {
    let current: string = url;
    const account: number = this.accountEpoch;
    for (let i = 0; i < 6; i++) {
      if (account !== JxfwSession.epoch()) {
        throw new JwcwxError('登录账号已变化，请重新操作', JwcwxErrorKind.CREDENTIALS);
      }
      const response: JwcwxResponse = await this.request(current, xhr, jar);
      if (account !== JxfwSession.epoch()) {
        throw new JwcwxError('登录账号已变化，请重新操作', JwcwxErrorKind.CREDENTIALS);
      }
      if (response.code >= 300 && response.code < 400 && response.location.length > 0) {
        const next: string = resolveUrl(current, response.location);
        if (isSessionRedirect(next)) {
          throw new JwcwxError('教室查询会话已失效，请重新登录教务', JwcwxErrorKind.SESSION);
        }
        if (!next.startsWith(`${HOST}/`) || /[\s\\]/.test(next)) {
          throw new JwcwxError('教室查询返回非官方跳转地址', JwcwxErrorKind.PROTOCOL);
        }
        current = next;
        continue;
      }
      if (response.code === 401) {
        throw new JwcwxError('教室查询会话已失效，请重新登录教务', JwcwxErrorKind.SESSION);
      }
      if (response.code < 200 || response.code >= 300) {
        throw new JwcwxError(`教室查询系统返回 HTTP ${response.code}`, JwcwxErrorKind.NETWORK);
      }
      if (htmlLooksLikeLogin(response.body)) {
        throw new JwcwxError('教室查询会话已失效，请重新登录教务', JwcwxErrorKind.SESSION);
      }
      if (xhr && !response.body.trimStart().startsWith('{') && !response.body.trimStart().startsWith('[')) {
        throw new JwcwxError('教室查询接口返回异常，请稍后重试', JwcwxErrorKind.PROTOCOL);
      }
      return response.body;
    }
    throw new JwcwxError('教室查询跳转次数过多', JwcwxErrorKind.NETWORK);
  }

  private storeCookies(jar: CookieJar, shared: boolean, epoch: number,
    raw: string, host: string): void {
    if (raw.length === 0 || host.length === 0) {
      return;
    }
    if (shared && this.sessionEpoch !== epoch) {
      return;
    }
    jar.addRaw(raw, host);
  }

  private async request(url: string, xhr: boolean, jar: CookieJar = this.jar): Promise<JwcwxResponse> {
    const client: http.HttpRequest = http.createHttp();
    const host: string = hostOf(url);
    const shared: boolean = jar === this.jar;
    const epoch: number = this.sessionEpoch;
    let redirectHeaders: Object | null = null;
    if (typeof client.on === 'function') {
      client.on('headersReceive', (headers: Object) => {
        redirectHeaders = headers;
      });
    }
    try {
      const headers: Record<string, string> = {
        'User-Agent': USER_AGENT,
        'Accept': xhr ? 'application/json, text/javascript, */*; q=0.01' :
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9'
      };
      if (host === HOST_NAME) {
        headers['Referer'] = `${HOST}/free-class-room`;
      }
      if (xhr) {
        headers['X-Requested-With'] = 'XMLHttpRequest';
      }
      const cookieHeader: string = jar.header(host);
      if (cookieHeader.length > 0) {
        headers['Cookie'] = cookieHeader;
      }
      const response = await client.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 15000,
        readTimeout: 25000,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        maxRedirects: 0
      });
      const rawCookies: string = typeof response.cookies === 'string' ? response.cookies : '';
      const cookies: string = rawCookies.length > 0 ? rawCookies : headerValue(response, 'set-cookie');
      this.storeCookies(jar, shared, epoch, cookies, host);
      return {
        code: response.responseCode,
        body: typeof response.result === 'string' ? response.result : '',
        location: headerValue(response, 'location')
      };
    } catch (error) {
      if (redirectHeaders !== null) {
        const location: string = headerValueFromObject(redirectHeaders, 'location');
        if (location.length > 0) {
          this.storeCookies(jar, shared, epoch,
            headerValueFromObject(redirectHeaders, 'set-cookie'), host);
          return { code: 302, body: '', location: location };
        }
      }
      const be: BusinessError = error as BusinessError;
      if (be.code !== undefined) {
        throw new JwcwxError('无法连接教室查询系统，请检查校园网/VPN', JwcwxErrorKind.NETWORK);
      }
      throw new JwcwxError('教室查询网络异常', JwcwxErrorKind.NETWORK);
    } finally {
      client.destroy();
    }
  }
}
