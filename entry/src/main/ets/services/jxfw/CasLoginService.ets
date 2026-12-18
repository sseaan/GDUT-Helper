import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { JxfwError, JxfwErrorKind } from './JxfwModels';
import { JxfwSession } from './JxfwSession';
import { CredentialsStore, SavedCredentials } from './CredentialsStore';
import { ERKE_CAS_HOST, ERKE_CAS_SERVICE, ErkeCasProtocol } from './ErkeCasProtocol';

const AUTH_BASE: string = 'https://authserver.gdut.edu.cn';
const JXFW_BASE: string = 'https://jxfw.gdut.edu.cn';
const SERVICE: string = `${JXFW_BASE}/new/ssoLogin`;
const LOGIN_URL: string = `${AUTH_BASE}/authserver/login?service=${encodeURIComponent(SERVICE)}`;
const USER_AGENT: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';
const RANDOM_CHARS: string = 'ABCDEFGHJKMNPQRSTWXYZabcdefhijkmnprstwxyz2345678';

interface CasLoginPage {
  salt: string;
  execution: string;
}

interface CookieValue {
  name: string;
  value: string;
  domain: string;
}

interface InfoplusCallbackTarget {
  url: string;
}

class CookieJar {
  private cookies: CookieValue[] = [];
  private allowedHost: string = '';

  constructor(allowedHost: string = '') {
    this.allowedHost = CookieJar.normalizeDomain(allowedHost);
  }

  addRaw(raw: string, host: string = ''): void {
    if (raw.length === 0) {
      return;
    }
    // @ohos.net.http returns cookies in Netscape cookie-file format:
    // domain<TAB>flag<TAB>path<TAB>secure<TAB>expiry<TAB>name<TAB>value
    if (raw.includes('\t')) {
      for (const line of raw.split(/\r?\n/)) {
        const trimmed: string = line.trim();
        if (trimmed.length === 0) {
          continue;
        }
        const columns: string[] = trimmed.split('\t');
        if (columns.length < 7) {
          continue;
        }
        const name: string = columns[5].trim();
        const value: string = columns.slice(6).join('\t').trim();
        const domain: string = columns[0].trim();
        if (name.length > 0) {
          this.put(name, value, domain);
        }
      }
      return;
    }
    const parts: string[] = raw.split(/\r?\n|,(?=\s*[^;=\s]+=)/);
    for (const part of parts) {
      const first: string = part.split(';')[0].trim();
      const equals: number = first.indexOf('=');
      if (equals <= 0) {
        continue;
      }
      if (this.allowedHost.length > 0) {
        const domainMatch: RegExpExecArray | null =
          /;\s*domain\s*=\s*([^;]+)/i.exec(part);
        if (domainMatch !== null &&
          CookieJar.normalizeDomain(domainMatch[1].trim()) !== this.allowedHost) {
          continue;
        }
      }
      const name: string = first.substring(0, equals).trim();
      const value: string = first.substring(equals + 1).trim();
      this.put(name, value, host);
    }
  }

  addHeader(raw: string, host: string = ''): void {
    for (const part of raw.split(';')) {
      const pair: string = part.trim();
      const equals: number = pair.indexOf('=');
      if (equals <= 0) {
        continue;
      }
      const name: string = pair.substring(0, equals).trim();
      const value: string = pair.substring(equals + 1).trim();
      if (name.length > 0) {
        this.put(name, value, host);
      }
    }
  }

  private put(name: string, value: string, domain: string): void {
    const normalized: string = CookieJar.normalizeDomain(domain);
    if (this.allowedHost.length > 0 && normalized !== this.allowedHost) {
      return;
    }
    const existing: CookieValue | undefined = this.cookies.find((item: CookieValue) =>
      item.name === name && item.domain === normalized);
    if (existing === undefined) {
      this.cookies.push({ name: name, value: value, domain: normalized });
    } else {
      existing.value = value;
    }
  }

  header(host: string = ''): string {
    const target: string = CookieJar.normalizeDomain(host);
    const selected: CookieValue[] = [];
    for (const item of this.cookies) {
      if (target.length > 0 && !CookieJar.matches(item.domain, target)) {
        continue;
      }
      const existing: number = selected.findIndex((cookie: CookieValue) => cookie.name === item.name);
      if (existing < 0) {
        selected.push(item);
      } else if (item.domain.length > selected[existing].domain.length) {
        selected[existing] = item;
      }
    }
    return selected.map((item: CookieValue) => `${item.name}=${item.value}`).join('; ');
  }

  has(name: string, host: string = ''): boolean {
    const target: string = CookieJar.normalizeDomain(host);
    return this.cookies.some((item: CookieValue) => item.name === name &&
      item.value.length > 0 && (target.length === 0 || CookieJar.matches(item.domain, target)));
  }

  take(name: string, host: string): string {
    const target: string = CookieJar.normalizeDomain(host);
    const pair: string | undefined = this.header(host).split('; ').find((item: string) =>
      item.startsWith(`${name}=`));
    this.cookies = this.cookies.filter((item: CookieValue) =>
      !(item.name === name && CookieJar.matches(item.domain, target)));
    return pair ?? '';
  }

  private static normalizeDomain(domain: string): string {
    return domain.trim().toLowerCase()
      .replace(/^#httponly_/, '')
      .replace(/^\./, '')
      .replace(/:\d+$/, '');
  }

  private static matches(cookieDomain: string, host: string): boolean {
    if (cookieDomain.length === 0) {
      return true;
    }
    return host === cookieDomain || host.endsWith('.' + cookieDomain);
  }


}

function encode(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

function randomString(length: number): string {
  let result: string = '';
  for (let i = 0; i < length; i++) {
    result += RANDOM_CHARS.charAt(Math.floor(Math.random() * RANDOM_CHARS.length));
  }
  return result;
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

function parseLoginPage(html: string): CasLoginPage {
  const saltMatch: RegExpExecArray | null = /id="pwdEncryptSalt"\s+value="([^"]*)"/.exec(html);
  const executionMatch: RegExpExecArray | null = /name="execution"\s+value="([^"]*)"/.exec(html);
  if (saltMatch === null || executionMatch === null) {
    throw new JxfwError('统一认证页面结构已变化，请稍后重试', JxfwErrorKind.PROTOCOL);
  }
  return { salt: saltMatch[1], execution: executionMatch[1] };
}

function loginErrorMessage(html: string): JxfwError {
  const errorMatch: RegExpExecArray | null =
    /id="showErrorTip"[^>]*>([\s\S]*?)<\/span>/.exec(html);
  const message: string = errorMatch === null ? '' : errorMatch[1].replace(/<[^>]+>/g, '').trim();
  if (message.includes('验证码') || message.includes('captcha')) {
    return new JxfwError('教务登录需要验证码，请稍后重试', JxfwErrorKind.CAPTCHA);
  }
  if (message.includes('短信')) {
    return new JxfwError('教务登录需要短信验证，请稍后重试', JxfwErrorKind.SMS);
  }
  if (message.includes('密码') || message.includes('账号') || message.includes('用户名')) {
    return new JxfwError(message.length > 0 ? message : '学号或密码错误', JxfwErrorKind.CREDENTIALS);
  }
  if (message.length > 0) {
    return new JxfwError(message, JxfwErrorKind.PROTOCOL);
  }
  return new JxfwError('统一认证登录失败，请检查账号或稍后重试', JxfwErrorKind.PROTOCOL);
}

/** Native CAS login (encrypted password form), no WebView and no password logging. */
export class CasLoginService {
  private static lastAutoLoginAt: number = 0;
  private static autoLoginRunning: Promise<boolean> | null = null;
  private static autoLoginEpoch: number = -1;

  static async login(username: string, password: string, remember: boolean = false): Promise<void> {
    const epoch: number = JxfwSession.epoch();
    const cookie: string = await CasLoginService.loginForService(username, password, SERVICE);
    if (epoch !== JxfwSession.epoch()) {
      throw new JxfwError('登录账号已变化，请重新操作', JxfwErrorKind.SESSION);
    }
    // Only an explicit sign-in can save credentials. Publish the new identity
    // afterwards so session watchers cannot reload with the previous account.
    if (remember) {
      await CredentialsStore.save(username.trim(), password);
    }
    if (epoch !== JxfwSession.epoch() || (!remember && JxfwSession.getUsername().length > 0 &&
      JxfwSession.getUsername() !== username.trim())) {
      throw new JxfwError('登录账号已变化，请重新操作', JxfwErrorKind.SESSION);
    }
    JxfwSession.setCookie(cookie, username.trim());
  }

  /**
   * Native CAS login for the Erke second-classroom service. Returns only the
   * bare student bearer token; callback cookies stay isolated from the CAS
   * authserver session and no token is persisted or logged.
   */
  static async loginForErke(username: string, password: string): Promise<string> {
    if (username.trim().length === 0 || password.length === 0) {
      throw new JxfwError('请输入学号和密码', JxfwErrorKind.CREDENTIALS);
    }
    const loginUrl: string =
      `${AUTH_BASE}/authserver/login?service=${encodeURIComponent(ERKE_CAS_SERVICE)}`;
    const authJar: CookieJar = new CookieJar();
    return await CasLoginService.completeLogin(
      username, password, loginUrl, ERKE_CAS_HOST, authJar, '', false, true);
  }

  /** Native CAS login for an arbitrary CAS service; returns the resulting Cookie header. */
  static async loginForService(username: string, password: string, serviceUrl: string,
    requiredCookie: string = 'JSESSIONID', bootstrapUrl: string = ''): Promise<string> {
    if (username.trim().length === 0 || password.length === 0) {
      throw new JxfwError('请输入学号和密码', JxfwErrorKind.CREDENTIALS);
    }
    const loginUrl: string = `${AUTH_BASE}/authserver/login?service=${encodeURIComponent(serviceUrl)}`;
    const targetHost: string = CasLoginService.hostOf(serviceUrl);
    const jar: CookieJar = new CookieJar();
    if (bootstrapUrl.length > 0) {
      try {
        const bootstrap = await CasLoginService.request(
          http.RequestMethod.GET, bootstrapUrl, '', '', jar, '', false);
        jar.addRaw(bootstrap.cookies, CasLoginService.hostOf(bootstrapUrl));
      } catch (error) {
        // Bootstrap cookies are optional; CAS login can still continue.
      }
    }
    return await CasLoginService.completeLogin(
      username, password, loginUrl, targetHost, jar, requiredCookie, false);
  }

  private static isInfoplusFormStart(url: string): boolean {
    return /\/infoplus\/form\/[^/?#]+\/start(?:[?#]|$)/i.test(url);
  }

  private static strictHttpsHost(url: string): string {
    if (!url.startsWith('https://') || /[\s\r\n\t\\]/.test(url)) {
      return '';
    }
    const rest: string = url.substring('https://'.length);
    let end: number = rest.length;
    for (let i = 0; i < rest.length; i++) {
      const ch: string = rest.charAt(i);
      if (ch === '/' || ch === '?' || ch === '#') {
        end = i;
        break;
      }
    }
    const authority: string = rest.substring(0, end);
    if (authority.length === 0 || authority.includes('@') || authority.includes(':')) {
      return '';
    }
    return authority.toLowerCase();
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
    return CasLoginService.strictHttpsHost(url) === CasLoginService.hostOf(AUTH_BASE) &&
      CasLoginService.pathOf(url).startsWith('/authserver/login');
  }

  /**
   * Native CAS login for a service that needs its OAuth/CAS redirect chain
   * discovered first (e.g. e.gdut.edu.cn Infoplus). Follows bootstrapUrl
   * redirects without credentials, reuses those cookies, then logs in through
   * the discovered authserver URL. Verify the InfoPlus callback and stop
   * before following the redirect that would create an application draft.
   */
  static async loginForServiceWithBootstrap(username: string, password: string,
    bootstrapUrl: string, requiredCookie: string = 'SESSION',
    callbackPath: string = '/infoplus/form/BKSZWCJD/start',
    callbackTarget?: InfoplusCallbackTarget): Promise<string> {
    if (username.trim().length === 0 || password.length === 0) {
      throw new JxfwError('请输入学号和密码', JxfwErrorKind.CREDENTIALS);
    }
    if (callbackPath !== '/infoplus/form/BKSZWCJD/start' &&
      callbackPath !== '/infoplus/oauth2/authorize') {
      throw new JxfwError('办事大厅认证回调不可用', JxfwErrorKind.PROTOCOL);
    }
    const targetHost: string = 'e.gdut.edu.cn';
    if (CasLoginService.strictHttpsHost(bootstrapUrl) !== targetHost) {
      throw new JxfwError('办事大厅登录地址不安全，仅支持官方 HTTPS 地址', JxfwErrorKind.PROTOCOL);
    }
    const authHost: string = CasLoginService.hostOf(AUTH_BASE);
    const jar: CookieJar = new CookieJar();
    let current: string = bootstrapUrl;
    let loginUrl: string = '';
    let callbackCookie: string = '';
    for (let i = 0; i < 15; i++) {
      const currentHost: string = CasLoginService.strictHttpsHost(current);
      if (currentHost !== targetHost && currentHost !== authHost) {
        throw new JxfwError('统一认证跳转失败，请稍后重试', JxfwErrorKind.PROTOCOL);
      }
      if (currentHost === authHost && !CasLoginService.isOfficialAuthLoginUrl(current)) {
        throw new JxfwError('统一认证跳转地址不安全', JxfwErrorKind.PROTOCOL);
      }
      if (currentHost === targetHost && (CasLoginService.isInfoplusFormStart(current) ||
        !['/infoplus/login', '/sso/login', '/sso/oauth2/authorize'].includes(
          CasLoginService.pathOf(current)))) {
        throw new JxfwError('统一认证跳转地址不安全', JxfwErrorKind.PROTOCOL);
      }
      const response = await CasLoginService.request(
        http.RequestMethod.GET, current, '', '', jar, '', true);
      // InfoPlus binds OAuth state to a temporary /infoplus cookie. Keep it
      // out of SSO/CAS requests and out of the authenticated cookie jar.
      if (currentHost === targetHost && CasLoginService.pathOf(current) === '/infoplus/login') {
        callbackCookie = jar.take(requiredCookie, targetHost);
      }
      if (response.code >= 300 && response.code < 400 && response.location.length > 0) {
        const next: string = CasLoginService.normalizeTargetUrl(
          CasLoginService.resolveUrl(current, response.location));
        const nextHost: string = CasLoginService.strictHttpsHost(next);
        if (nextHost !== targetHost && nextHost !== authHost) {
          throw new JxfwError('统一认证跳转失败，请稍后重试', JxfwErrorKind.PROTOCOL);
        }
        if (nextHost === authHost && !CasLoginService.isOfficialAuthLoginUrl(next)) {
          throw new JxfwError('统一认证跳转地址不安全', JxfwErrorKind.PROTOCOL);
        }
        if (nextHost === targetHost && !['/infoplus/login', '/sso/login',
          '/sso/oauth2/authorize'].includes(CasLoginService.pathOf(next))) {
          throw new JxfwError('统一认证跳转地址不安全', JxfwErrorKind.PROTOCOL);
        }
        if (nextHost === authHost && CasLoginService.isOfficialAuthLoginUrl(next)) {
          loginUrl = next;
          break;
        }
        if (nextHost === targetHost && CasLoginService.isInfoplusFormStart(next)) {
          throw new JxfwError('统一认证跳转失败，请稍后重试', JxfwErrorKind.PROTOCOL);
        }
        current = next;
        continue;
      }
      if (response.code === 200 && response.body.includes('pwdEncryptSalt')) {
        if (!CasLoginService.isOfficialAuthLoginUrl(current)) {
          throw new JxfwError('统一认证登录页来源不安全', JxfwErrorKind.PROTOCOL);
        }
        loginUrl = current;
        break;
      }
      throw new JxfwError('统一认证跳转失败，请稍后重试', JxfwErrorKind.PROTOCOL);
    }
    if (loginUrl.length === 0) {
      throw new JxfwError('统一认证跳转次数过多', JxfwErrorKind.PROTOCOL);
    }
    if (!CasLoginService.isOfficialAuthLoginUrl(loginUrl)) {
      throw new JxfwError('统一认证登录页来源不安全', JxfwErrorKind.PROTOCOL);
    }
    return await CasLoginService.completeLogin(
      username, password, loginUrl, targetHost, jar, requiredCookie, true, false,
      callbackCookie, callbackPath, callbackTarget);
  }

  private static async completeLogin(username: string, password: string, loginUrl: string,
    targetHost: string, jar: CookieJar, requiredCookie: string,
    stopOnCookie: boolean, erkeToken: boolean = false, callbackCookie: string = '',
    callbackPath: string = '/infoplus/form/BKSZWCJD/start',
    callbackTarget?: InfoplusCallbackTarget): Promise<string> {
    if (!CasLoginService.isOfficialAuthLoginUrl(loginUrl)) {
      throw new JxfwError('统一认证登录页来源不安全', JxfwErrorKind.PROTOCOL);
    }
    hilog.info(0x0000, 'CAS', 'login page requested for %{public}s', targetHost);
    const loginPage = await CasLoginService.request(
      http.RequestMethod.GET, loginUrl, '', '', jar, '', false);
    hilog.info(0x0000, 'CAS', 'login page loaded code=%{public}d', loginPage.code);
    const page: CasLoginPage = parseLoginPage(loginPage.body);
    try {
      const captchaCheck = await CasLoginService.request(
        http.RequestMethod.GET,
        `${AUTH_BASE}/authserver/checkNeedCaptcha.htl?username=${encodeURIComponent(username.trim())}`,
        '', loginUrl, jar, '', true);
      if (captchaCheck.body.replace(/\s/g, '').includes('"isNeed":true')) {
        throw new JxfwError('当前账号需要滑块验证码，请先在浏览器完成一次教务登录后重试',
          JxfwErrorKind.CAPTCHA);
      }
    } catch (error) {
      if (error instanceof JxfwError) {
        throw error;
      }
    }
    const encrypted: string = await CasLoginService.encryptPassword(password, page.salt);
    const form: string = CasLoginService.formBody(username.trim(), encrypted, page.execution);
    hilog.info(0x0000, 'CAS', 'posting credentials for %{public}s', targetHost);
    const post = await CasLoginService.request(
      http.RequestMethod.POST, loginUrl, form, loginUrl, jar, 'application/x-www-form-urlencoded', true);
    hilog.info(0x0000, 'CAS', 'post result code=%{public}d location=%{public}s', post.code, post.location.length > 0 ? 'yes' : 'no');
    if (erkeToken) {
      if (post.location.length === 0) {
        throw loginErrorMessage(post.body);
      }
      return await CasLoginService.followErkeTicket(post.location);
    }
    const reachedTarget: boolean = post.body.includes('教学管理系统') ||
      post.body.includes('kbxx') || post.body.includes('login!welcome');
    if (post.code === 200 && post.location.length === 0 && reachedTarget) {
      return jar.header(targetHost);
    }
    if (post.code === 200 && post.location.length === 0) {
      throw loginErrorMessage(post.body);
    }
    const ticketLocation: string = post.location;
    if (ticketLocation.length === 0) {
      throw loginErrorMessage(post.body);
    }
    if (stopOnCookie) {
      return CasLoginService.followInfoplusTicket(
        ticketLocation, jar, targetHost, requiredCookie, callbackCookie, callbackPath, callbackTarget);
    }
    return await CasLoginService.followTicket(ticketLocation, jar, targetHost, requiredCookie);
  }

  static async autoLogin(force: boolean = false): Promise<boolean> {
    if (!force && JxfwSession.isLoggedIn()) {
      return true;
    }
    const epoch: number = JxfwSession.epoch();
    if (CasLoginService.autoLoginRunning !== null && CasLoginService.autoLoginEpoch === epoch) {
      return CasLoginService.autoLoginRunning;
    }
    const now: number = Date.now();
    if (!force && now - CasLoginService.lastAutoLoginAt < 8000) {
      return false;
    }
    CasLoginService.lastAutoLoginAt = now;
    const task: Promise<boolean> = CasLoginService.performAutoLogin(epoch);
    CasLoginService.autoLoginRunning = task;
    CasLoginService.autoLoginEpoch = epoch;
    try {
      return await task;
    } finally {
      if (CasLoginService.autoLoginRunning === task) {
        CasLoginService.autoLoginRunning = null;
      }
    }
  }

  private static async performAutoLogin(epoch: number): Promise<boolean> {
    try {
      const saved: SavedCredentials | null = await CredentialsStore.load();
      const account: string = JxfwSession.getUsername();
      if (epoch !== JxfwSession.epoch() || saved === null ||
        (account.length > 0 && saved.username.trim() !== account)) {
        return false;
      }
      await CasLoginService.login(saved.username, saved.password);
      return epoch === JxfwSession.epoch();
    } catch (error) {
      return false;
    }
  }

  private static urlParam(url: string, name: string): string {
    const marker: string = `${name}=`;
    let index: number = url.indexOf(marker);
    if (index < 0) {
      return '';
    }
    index += marker.length;
    let end: number = url.indexOf('&', index);
    if (end < 0) {
      end = url.indexOf('#', index);
    }
    if (end < 0) {
      end = url.length;
    }
    try {
      return decodeURIComponent(url.substring(index, end));
    } catch (error) {
      return url.substring(index, end);
    }
  }

  private static jwtCookieFromText(text: string): string {
    if (text.length === 0) {
      return '';
    }
    const jwt: string = CasLoginService.urlParam(text, 'jwt');
    if (jwt.length === 0) {
      return '';
    }
    const header: string = CasLoginService.urlParam(text, 'jwtHeader');
    return `jwt=${jwt}; jwtHeader=${header.length > 0 ? header : 'jwtOpacAuth'}`;
  }

  private static async followErkeTicket(location: string): Promise<string> {
    let url: string = ErkeCasProtocol.normalizeTrustedUrl(location);
    if (url.length === 0) {
      throw new JxfwError('二课登录回调地址不可信', JxfwErrorKind.PROTOCOL);
    }
    const erkeJar: CookieJar = new CookieJar(ERKE_CAS_HOST);
    for (let i = 0; i < 12; i++) {
      const urlToken: string = ErkeCasProtocol.tokenFromUrl(url);
      if (urlToken.length > 0) {
        return urlToken;
      }
      const response = await CasLoginService.request(
        http.RequestMethod.GET, url, '', '', erkeJar, '', true);
      if (response.code >= 300 && response.code < 400) {
        if (response.location.length === 0) {
          throw new JxfwError('二课登录回调缺少跳转地址', JxfwErrorKind.PROTOCOL);
        }
        const next: string =
          ErkeCasProtocol.resolveTrusted(url, response.location);
        if (next.length === 0) {
          throw new JxfwError('二课登录回调地址不可信', JxfwErrorKind.PROTOCOL);
        }
        const nextToken: string = ErkeCasProtocol.tokenFromUrl(next);
        if (nextToken.length > 0) {
          return nextToken;
        }
        const bodyToken: string =
          ErkeCasProtocol.tokenFromResponse(response.body, url);
        if (bodyToken.length > 0) {
          return bodyToken;
        }
        url = next;
        continue;
      }
      if (response.code === 200) {
        const bodyToken: string =
          ErkeCasProtocol.tokenFromResponse(response.body, url);
        if (bodyToken.length > 0) {
          return bodyToken;
        }
        const redirect: string =
          ErkeCasProtocol.staticRedirectUrl(response.body, url);
        if (redirect.length > 0) {
          const redirectToken: string = ErkeCasProtocol.tokenFromUrl(redirect);
          if (redirectToken.length > 0) {
            return redirectToken;
          }
          if (redirect !== url) {
            url = redirect;
            continue;
          }
        }
        throw new JxfwError('二课登录未返回学生令牌', JxfwErrorKind.PROTOCOL);
      }
      throw new JxfwError('二课登录回调失败', JxfwErrorKind.PROTOCOL);
    }
    throw new JxfwError('二课登录跳转次数过多', JxfwErrorKind.PROTOCOL);
  }

  private static async followInfoplusTicket(location: string, jar: CookieJar, host: string,
    requiredCookie: string, callbackCookie: string,
    callbackPath: string = '/infoplus/form/BKSZWCJD/start',
    callbackTarget?: InfoplusCallbackTarget): Promise<string> {
    if (callbackPath !== '/infoplus/form/BKSZWCJD/start' &&
      callbackPath !== '/infoplus/oauth2/authorize') {
      throw new JxfwError('办事大厅认证回调不可用', JxfwErrorKind.PROTOCOL);
    }
    let url: string = location;
    for (let i = 0; i < 12; i++) {
      const path: string = CasLoginService.pathOf(url);
      const callback: boolean = path === '/infoplus/login';
      if (CasLoginService.strictHttpsHost(url) !== host ||
        (!callback && path !== '/sso/login' && path !== '/sso/oauth2/authorize')) {
        throw new JxfwError('统一认证回调地址不安全', JxfwErrorKind.PROTOCOL);
      }
      jar.take(requiredCookie, host);
      const response = await CasLoginService.request(http.RequestMethod.GET, url, '', LOGIN_URL,
        jar, '', true, callback ? callbackCookie : '');
      if (response.code < 300 || response.code >= 400 || response.location.length === 0) {
        throw new JxfwError('办事大厅未确认登录，请稍后重试', JxfwErrorKind.PROTOCOL);
      }
      const next: string = CasLoginService.resolveUrl(url, response.location);
      if (callback) {
        // A successful code exchange can authenticate the original SESSION in
        // place. Only the expected redirect proves that the exchange succeeded.
        const issued: string = jar.take(requiredCookie, host);
        const session: string = issued.length > 0 ? issued : callbackCookie;
        if (!/[?&]code=[^&#]+/.test(url) || CasLoginService.strictHttpsHost(next) !== host ||
          CasLoginService.pathOf(next) !== callbackPath ||
          session.length <= requiredCookie.length + 1) {
          throw new JxfwError('统一认证已通过，但目标系统会话建立失败', JxfwErrorKind.PROTOCOL);
        }
        if (callbackTarget !== undefined) {
          callbackTarget.url = next;
        }
        return session;
      }
      url = next;
    }
    throw new JxfwError('统一认证跳转次数过多', JxfwErrorKind.PROTOCOL);
  }

  static async loginForTaskCenterTranscript(username: string, password: string): Promise<string> {
    if (username.trim().length === 0 || password.length === 0) {
      throw new JxfwError('请输入学号和密码', JxfwErrorKind.CREDENTIALS);
    }
    const host: string = 'e.gdut.edu.cn';
    const base: string = `https://${host}`;
    const taskJar: CookieJar = new CookieJar();
    const infoJar: CookieJar = new CookieJar();
    const landing: string = `${base}/taskcenter/workflow/index`;
    const first = await CasLoginService.request(http.RequestMethod.GET, landing, '', '', taskJar, '', true);
    if (first.code < 300 || first.code >= 400 || first.location.length === 0) {
      throw new JxfwError('办事大厅入口不可用', JxfwErrorKind.PROTOCOL);
    }
    const authorize: string = CasLoginService.resolveUrl(landing, first.location);
    if (CasLoginService.strictHttpsHost(authorize) !== host ||
      CasLoginService.pathOf(authorize) !== '/infoplus/oauth2/authorize') {
      throw new JxfwError('办事大厅授权入口不可用', JxfwErrorKind.PROTOCOL);
    }
    const authResponse = await CasLoginService.request(
      http.RequestMethod.GET, authorize, '', landing, infoJar, '', true);
    if (authResponse.code < 300 || authResponse.code >= 400 || authResponse.location.length === 0) {
      throw new JxfwError('办事大厅授权不可用', JxfwErrorKind.PROTOCOL);
    }
    const bootstrap: string = CasLoginService.resolveUrl(authorize, authResponse.location);
    if (CasLoginService.strictHttpsHost(bootstrap) !== host ||
      CasLoginService.pathOf(bootstrap) !== '/infoplus/login') {
      throw new JxfwError('办事大厅登录入口不可用', JxfwErrorKind.PROTOCOL);
    }
    const callback: InfoplusCallbackTarget = { url: '' };
    const session: string = await CasLoginService.loginForServiceWithBootstrap(
      username, password, bootstrap, 'SESSION', '/infoplus/oauth2/authorize', callback);
    if (callback.url.length === 0 || CasLoginService.strictHttpsHost(callback.url) !== host ||
      CasLoginService.pathOf(callback.url) !== '/infoplus/oauth2/authorize') {
      throw new JxfwError('办事大厅认证回调不可用', JxfwErrorKind.PROTOCOL);
    }
    infoJar.take('SESSION', host);
    infoJar.take('INGRESSCOOKIE', host);
    infoJar.addHeader(session, host);
    let response = await CasLoginService.request(
      http.RequestMethod.GET, callback.url, '', authorize, infoJar, '', true);
    if (response.code < 300 || response.code >= 400 || response.location.length === 0) {
      throw new JxfwError('办事大厅回调不可用', JxfwErrorKind.PROTOCOL);
    }
    let endpoint: string = CasLoginService.resolveUrl(callback.url, response.location);
    if (CasLoginService.strictHttpsHost(endpoint) === host &&
      CasLoginService.pathOf(endpoint) === '/infoplus/oauth2/authorize' && endpoint !== callback.url) {
      response = await CasLoginService.request(
        http.RequestMethod.GET, endpoint, '', callback.url, infoJar, '', true);
      if (response.code < 300 || response.code >= 400 || response.location.length === 0) {
        throw new JxfwError('办事大厅授权不可用', JxfwErrorKind.PROTOCOL);
      }
      endpoint = CasLoginService.resolveUrl(endpoint, response.location);
    }
    if (CasLoginService.strictHttpsHost(endpoint) !== host ||
      CasLoginService.pathOf(endpoint) !== '/taskcenter/wall/endpoint') {
      throw new JxfwError('办事大厅会话建立失败', JxfwErrorKind.PROTOCOL);
    }
    const completed = await CasLoginService.request(
      http.RequestMethod.GET, endpoint, '', callback.url, taskJar, '', true);
    if (completed.code >= 400) {
      throw new JxfwError('办事大厅会话建立失败', JxfwErrorKind.PROTOCOL);
    }
    const apps = await CasLoginService.request(
      http.RequestMethod.GET, `${base}/taskcenter/api/me/apps`, '', landing, taskJar, '', true);
    if (apps.code !== 200) {
      throw new JxfwError('办事大厅应用目录读取失败', JxfwErrorKind.PROTOCOL);
    }
    let appPayload: Record<string, Object>;
    try {
      appPayload = JSON.parse(apps.body) as Record<string, Object>;
    } catch (error) {
      throw new JxfwError('办事大厅应用目录无法解析', JxfwErrorKind.PROTOCOL);
    }
    const appRows: Object[] = Array.isArray(appPayload['entities'])
      ? appPayload['entities'] as Object[] : [];
    let foundTranscriptApp: boolean = false;
    for (const row of appRows) {
      if (row !== null && typeof row === 'object' &&
        (row as Record<string, Object>)['code'] === 'BKSZWCJD') {
        foundTranscriptApp = true;
      }
    }
    if (appPayload['errno'] !== 0 || !foundTranscriptApp) {
      throw new JxfwError('成绩单服务当前不可用', JxfwErrorKind.PROTOCOL);
    }
    const allowed: string[] = [];
    for (const part of infoJar.header(host).split(';')) {
      const cookie: string = part.trim();
      const equals: number = cookie.indexOf('=');
      if (equals <= 0) {
        continue;
      }
      const name: string = cookie.substring(0, equals).trim();
      if (name === 'SESSION' || name === 'INGRESSCOOKIE') {
        allowed.push(cookie);
      }
    }
    if (!allowed.some((cookie: string) => cookie.startsWith('SESSION='))) {
      throw new JxfwError('办事大厅未取得登录会话', JxfwErrorKind.PROTOCOL);
    }
    return allowed.join('; ');
  }

  private static async followTicket(location: string, jar: CookieJar, targetHost: string,
    requiredCookie: string): Promise<string> {
    let url: string = CasLoginService.normalizeTargetUrl(location);
    for (let i = 0; i < 12; i++) {
      const urlJwt: string = CasLoginService.jwtCookieFromText(url);
      if (urlJwt.length > 0) {
        jar.addRaw(urlJwt, targetHost);
        return jar.header(targetHost);
      }
      const response = await CasLoginService.request(
        http.RequestMethod.GET, url, '', LOGIN_URL, jar, '', true);
      const locationJwt: string = CasLoginService.jwtCookieFromText(response.location);
      if (locationJwt.length > 0) {
        jar.addRaw(locationJwt, targetHost);
        return jar.header(targetHost);
      }
      if (targetHost.includes('opac') && response.code === 200 && response.body.length > 0) {
        const passport: RegExpExecArray | null =
          /https:\/\/passport2\.chaoxing\.com\/api\/v2\/casreceive\?[^"']+/.exec(response.body);
        if (passport !== null) {
          url = CasLoginService.normalizeTargetUrl(passport[0].replace(/&amp;/g, '&'));
          continue;
        }
        const findMatch: RegExpExecArray | null =
          /https?:\/\/opac\.gdut\.edu\.cn\/find\/sso\/login[^"\s<]+/.exec(response.body);
        if (findMatch !== null) {
          url = CasLoginService.normalizeTargetUrl(findMatch[0]);
          continue;
        }
        const bodyJwt: string = CasLoginService.jwtCookieFromText(response.body);
        if (bodyJwt.length > 0) {
          jar.addRaw(bodyJwt, targetHost);
          return jar.header(targetHost);
        }
      }
      if (response.code >= 300 && response.code < 400 && response.location.length > 0) {
        const next: string =
          CasLoginService.normalizeTargetUrl(CasLoginService.resolveUrl(url, response.location));
        url = next;
        continue;
      }
      if (CasLoginService.hostOf(url) === targetHost && jar.has(requiredCookie, targetHost)) {
        return jar.header(targetHost);
      }
      if (response.code === 200) {
        throw new JxfwError('统一认证已通过，但目标系统会话建立失败', JxfwErrorKind.PROTOCOL);
      }
    }
    throw new JxfwError('统一认证跳转次数过多', JxfwErrorKind.PROTOCOL);
  }

  private static normalizeTargetUrl(url: string): string {
    if (url.startsWith('http://jwcwx.gdut.edu.cn')) {
      return 'https://' + url.substring('http://'.length);
    }
    return url;
  }

  private static hostOf(url: string): string {
    const match: RegExpExecArray | null = /^https?:\/\/([^\/]+)/.exec(url);
    return match === null ? '' : match[1].toLowerCase();
  }

  private static resolveUrl(base: string, location: string): string {
    if (location.startsWith('http://') || location.startsWith('https://')) {
      return location;
    }
    if (location.startsWith('//')) {
      return 'https:' + location;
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

  private static formBody(username: string, password: string, execution: string): string {
    return [
      `username=${encodeURIComponent(username)}`,
      `password=${encodeURIComponent(password)}`,
      'captcha=',
      '_eventId=submit',
      'lt=',
      'cllt=userNameLogin',
      'dllt=generalLogin',
      `execution=${encodeURIComponent(execution)}`
    ].join('&');
  }

  private static async encryptPassword(password: string, salt: string): Promise<string> {
    if (salt.length === 0) {
      throw new JxfwError('统一认证缺少加密参数', JxfwErrorKind.PROTOCOL);
    }
    return CasLoginService.encryptWith(password, salt, randomString(64), randomString(16));
  }

  private static async encryptWith(
    password: string, salt: string, prefix: string, ivText: string
  ): Promise<string> {
    const keyGenerator = cryptoFramework.createSymKeyGenerator('AES128');
    const key = await keyGenerator.convertKey({ data: encode(salt) });
    const cipher = cryptoFramework.createCipher('AES128|CBC|PKCS7');
    const iv: cryptoFramework.IvParamsSpec = {
      algName: 'IvParamsSpec',
      iv: { data: encode(ivText) }
    };
    await cipher.init(cryptoFramework.CryptoMode.ENCRYPT_MODE, key, iv);
    const plain: Uint8Array = encode(prefix + password);
    const output: cryptoFramework.DataBlob = await cipher.doFinal({ data: plain });
    return new util.Base64Helper().encodeToStringSync(output.data);
  }


  private static async request(
    method: http.RequestMethod,
    url: string,
    body: string,
    referer: string,
    jar: CookieJar,
    contentType: string,
    includeCookies: boolean,
    callbackCookie: string = ''
  ): Promise<CasHttpResponse> {
    const client: http.HttpRequest = http.createHttp();
    let redirectHeaders: Object | null = null;
    client.on('headersReceive', (headers: Object) => {
      redirectHeaders = headers;
    });
    try {
      const headers: Record<string, string> = {
        'User-Agent': USER_AGENT,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (contentType.length > 0) {
        headers['Content-Type'] = contentType;
      }
      if (includeCookies) {
        const cookies: string = jar.header(CasLoginService.hostOf(url));
        headers['Cookie'] = callbackCookie.length === 0 ? cookies :
          (cookies.length === 0 ? callbackCookie : `${cookies}; ${callbackCookie}`);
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
      const rawResponseCookies: string =
        typeof response.cookies === 'string' ? response.cookies : '';
      const cookies: string = rawResponseCookies.length > 0
        ? rawResponseCookies : headerValue(response, 'set-cookie');
      const host: string = CasLoginService.hostOf(url);
      jar.addRaw(cookies, host);
      const text: string = typeof response.result === 'string' ? response.result : '';
      return {
        code: response.responseCode,
        body: text,
        location: headerValue(response, 'location'),
        cookies: cookies
      };
    } catch (error) {
      if (redirectHeaders !== null) {
        const location: string = headerValueFromObject(redirectHeaders, 'location');
        if (location.length > 0) {
          jar.addRaw(headerValueFromObject(redirectHeaders, 'set-cookie'), CasLoginService.hostOf(url));
          return { code: 302, body: '', location: location, cookies: '' };
        }
      }
      const be: BusinessError = error as BusinessError;
      hilog.error(0x0000, 'CAS', 'request failed: code=%{public}d',
        be.code === undefined ? -1 : be.code);
      if (error instanceof Error) {
        throw error;
      }
      throw new JxfwError('无法连接学校统一认证，请检查网络', JxfwErrorKind.NETWORK);
    } finally {
      client.destroy();
    }
  }
}

interface CasHttpResponse {
  code: number;
  body: string;
  location: string;
  cookies: string;
}
