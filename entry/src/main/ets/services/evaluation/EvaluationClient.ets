import { http } from '@kit.NetworkKit';
import { recoverJxfwSession } from '../jxfw/JxfwRecovery';
import { headerText, isCasRedirect } from '../jxfw/AuthResponse';
import { JxfwError, JxfwErrorKind } from '../jxfw/JxfwModels';
import { JxfwSession } from '../jxfw/JxfwSession';
import { EvaluationLogic } from './EvaluationLogic';
import {
  EVALUATION_ENTRY_PATH,
  EVALUATION_LIST_PATH,
  EVALUATION_SAVE_PATH,
  EvalForm,
  EvalItem,
  EvalSaveOutcome,
  EvalSaveResult,
  EvalSubmission,
  EvaluationPageHints,
  EvaluationTransport
} from './EvaluationModels';
import { EvaluationParser } from './EvaluationParser';

const JXFW_BASE: string = 'https://jxfw.gdut.edu.cn';
const OFFICIAL_HOST: string = 'jxfw.gdut.edu.cn';
const USER_AGENT: string = 'Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36';

/**
 * Real jxfw transport. Only official HTTPS URLs are requested, credentials are
 * never forwarded across origins, and cross-origin redirects are never followed.
 * Read endpoints may clear a stale session, auto re-login and retry once;
 * savePj is a write and is never retried automatically nor treated as
 * successful unless the response is positively recognised.
 */
export class EvaluationHttpClient implements EvaluationTransport {
  private hints: EvaluationPageHints | null = null;

  private officialUrl(raw: string): string {
    let value: string = raw.trim();
    if (value.length === 0) {
      throw new JxfwError('评教请求地址为空', JxfwErrorKind.PROTOCOL);
    }
    if (value.startsWith('/')) {
      if (value.startsWith('//')) {
        throw new JxfwError('评教请求地址不是官方 HTTPS 地址', JxfwErrorKind.PROTOCOL);
      }
      value = `${JXFW_BASE}${value}`;
    } else if (!value.startsWith('https://')) {
      throw new JxfwError('评教请求仅允许官方 HTTPS 地址', JxfwErrorKind.PROTOCOL);
    }
    if (value.includes('@') || value.includes('\\') || /[\s\r\n\t]/.test(value)) {
      throw new JxfwError('评教请求地址不安全', JxfwErrorKind.PROTOCOL);
    }
    const prefix: string = `https://${OFFICIAL_HOST}`;
    if (!value.startsWith(prefix)) {
      throw new JxfwError('评教请求仅允许访问官方教务域名', JxfwErrorKind.PROTOCOL);
    }
    const after: string = value.substring(prefix.length);
    if (after.length > 0 && !after.startsWith('/') && !after.startsWith('?')) {
      throw new JxfwError('评教请求仅允许访问官方教务域名', JxfwErrorKind.PROTOCOL);
    }
    return value;
  }

  private isOfficialUrl(raw: string): boolean {
    try {
      this.officialUrl(raw);
      return true;
    } catch (error) {
      return false;
    }
  }

  private resolveSameOrigin(current: string, location: string): string {
    const value: string = location.trim();
    if (value.length === 0) {
      throw new JxfwError('教务返回了空重定向地址', JxfwErrorKind.NETWORK);
    }
    if (/[\u0000-\u001f\u007f\s\\]/.test(value)) {
      throw new JxfwError('教务返回了不安全的跳转地址', JxfwErrorKind.PROTOCOL);
    }
    if (value.startsWith('https://')) {
      return this.officialUrl(value);
    }
    if (value.startsWith('http://') || value.startsWith('//')) {
      return this.officialUrl(`https:${value.startsWith('//') ? value : value.substring(5)}`);
    }
    if (value.startsWith('/')) {
      return this.officialUrl(`${JXFW_BASE}${value}`);
    }
    const currentClean: string = current.split('#')[0];
    const queryIndex: number = currentClean.indexOf('?');
    const beforeQuery: string = queryIndex >= 0
      ? currentClean.substring(0, queryIndex) : currentClean;
    const schemeEnd: number = beforeQuery.indexOf('://');
    if (schemeEnd < 0) {
      throw new JxfwError('教务返回了无法解析的重定向地址', JxfwErrorKind.PROTOCOL);
    }
    const hostStart: number = schemeEnd + 3;
    const pathStart: number = beforeQuery.indexOf('/', hostStart);
    if (pathStart < 0) {
      if (value.startsWith('?')) {
        return this.officialUrl(`${beforeQuery}/${value}`);
      }
      return this.officialUrl(`${beforeQuery}/${value}`);
    }
    const origin: string = beforeQuery.substring(0, pathStart);
    const path: string = beforeQuery.substring(pathStart);
    if (value.startsWith('?')) {
      return this.officialUrl(`${origin}${path}${value}`);
    }
    if (value.startsWith('#')) {
      return this.officialUrl(`${origin}${path}${value}`);
    }
    const slash: number = path.lastIndexOf('/');
    const directory: string = slash < 0 ? '/' : path.substring(0, slash + 1);
    let combined: string = `${directory}${value}`;
    const hashIndex: number = combined.indexOf('#');
    const suffix: string = hashIndex >= 0 ? combined.substring(hashIndex) : '';
    combined = hashIndex >= 0 ? combined.substring(0, hashIndex) : combined;
    const combinedQuery: number = combined.indexOf('?');
    const combinedQueryText: string = combinedQuery >= 0 ? combined.substring(combinedQuery) : '';
    const combinedPath: string = combinedQuery >= 0 ? combined.substring(0, combinedQuery) : combined;
    const stack: string[] = [];
    for (const segment of combinedPath.split('/')) {
      if (segment.length === 0 || segment === '.') {
        continue;
      }
      if (segment === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }
      stack.push(segment);
    }
    const normalized: string = `/${stack.join('/')}`;
    return this.officialUrl(`${origin}${normalized}${combinedQueryText}${suffix}`);
  }

  private async retryAfterLogin(method: http.RequestMethod, url: string, body: string,
    referer: string, epoch: number, cookie: string, allowLogin: boolean): Promise<string> {
    if (await recoverJxfwSession(epoch, cookie, allowLogin)) {
      return this.request(method, url, body, referer, false, true);
    }
    throw new JxfwError('教务会话已失效，请先到教务同步重新登录', JxfwErrorKind.SESSION);
  }

  private async request(method: http.RequestMethod, url: string, body: string = '',
    referer: string = '', allowAutoRetry: boolean = true,
    detectSession: boolean = true, redirectDepth: number = 0,
    allowRedirects: boolean = true): Promise<string> {
    const targetUrl: string = this.officialUrl(url);
    const refererUrl: string = referer.length > 0 ? this.officialUrl(referer) : '';
    const epoch: number = JxfwSession.epoch();
    const cookie: string = JxfwSession.getCookie();
    if (cookie.length === 0) {
      if (detectSession && allowAutoRetry) {
        return this.retryAfterLogin(method, targetUrl, body, refererUrl, epoch, cookie, true);
      }
      throw new JxfwError('教务会话已失效，请核对评价结果', JxfwErrorKind.SESSION);
    }
    const client = http.createHttp();
    let receivedHeaders: Object | null = null;
    try {
      if (typeof client.on === 'function') {
        client.on('headersReceive', (headers: Object) => {
          receivedHeaders = headers;
        });
      }
      const headers: Record<string, string> = {
        'User-Agent': USER_AGENT,
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'Accept': 'application/json, text/javascript, */*; q=0.01'
      };
      if (refererUrl.length > 0) {
        headers['Referer'] = refererUrl;
      }
      if (body.length > 0) {
        headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
        headers['X-Requested-With'] = 'XMLHttpRequest';
      }
      headers['Cookie'] = cookie;
      let responseCode: number = 0;
      let responseText: string = '';
      let responseHeaders: Object | null = null;
      try {
        const response = await client.request(targetUrl, {
          method: method,
          header: headers,
          connectTimeout: 15000,
          readTimeout: 25000,
          expectDataType: http.HttpDataType.STRING,
          maxRedirects: 0,
          usingCache: false,
          extraData: body.length > 0 ? body : undefined
        });
        responseCode = response.responseCode;
        responseText = typeof response.result === 'string' ? response.result : '';
        responseHeaders = response.header;
      } catch (requestError) {
        const redirectLocation: string = headerText(receivedHeaders, 'location');
        if (redirectLocation.length > 0) {
          // Harmony maxRedirects:0 may surface a 302 via headersReceive and throw
          // from request(); treat the captured headers as the redirect response.
          responseCode = 302;
          responseText = '';
          responseHeaders = receivedHeaders;
        } else {
          throw new JxfwError('无法连接教务系统，请检查网络', JxfwErrorKind.NETWORK);
        }
      }
      if (epoch !== JxfwSession.epoch()) {
        throw new JxfwError('登录账号已变化，请重新操作', JxfwErrorKind.SESSION);
      }
      if (responseCode >= 300 && responseCode < 400) {
        const location: string = headerText(responseHeaders, 'location') || headerText(receivedHeaders, 'location');
        if (isCasRedirect(location)) {
          if (detectSession) {
            return this.retryAfterLogin(method, targetUrl, body, refererUrl, epoch, cookie, allowAutoRetry);
          }
          throw new JxfwError('教务会话已失效，请到官方教务系统核对评价结果',
            JxfwErrorKind.SESSION);
        }
        if (!allowRedirects) {
          throw new JxfwError(
            `评教提交返回重定向（HTTP ${responseCode}），结果无法确认，已拒绝重发，请到官方教务系统核对`,
            JxfwErrorKind.PROTOCOL);
        }
        if (location.length === 0) {
          throw new JxfwError(`HTTP ${responseCode}`, JxfwErrorKind.NETWORK);
        }
        const nextUrl: string = this.resolveSameOrigin(targetUrl, location);
        if (!this.isTrustedQuestionnaireReadUrl(nextUrl)) {
          throw new JxfwError('教务返回了非受信问卷读取路径的重定向，已拒绝跟随',
            JxfwErrorKind.PROTOCOL);
        }
        if (redirectDepth >= 3) {
          throw new JxfwError('教务重定向次数过多', JxfwErrorKind.PROTOCOL);
        }
        return this.request(method, nextUrl, body, refererUrl, allowAutoRetry,
          detectSession, redirectDepth + 1, allowRedirects);
      }
      if (responseCode === 401) {
        if (detectSession) {
          return this.retryAfterLogin(method, targetUrl, body, refererUrl, epoch, cookie, allowAutoRetry);
        }
        throw new JxfwError('教务会话已失效，请到官方教务系统核对评价结果',
          JxfwErrorKind.SESSION);
      }
      if (responseCode < 200 || responseCode >= 400) {
        throw new JxfwError(`HTTP ${responseCode}`, JxfwErrorKind.NETWORK);
      }
      if (detectSession && (EvaluationParser.isLoginPage(responseText) ||
        isCasRedirect(EvaluationParser.staticRedirectTarget(responseText)))) {
        return this.retryAfterLogin(method, targetUrl, body, refererUrl, epoch, cookie, allowAutoRetry);
      }
      return responseText;
    } catch (error) {
      if (error instanceof Error) {
        throw error;
      }
      throw new JxfwError('无法连接教务系统，请检查网络', JxfwErrorKind.NETWORK);
    } finally {
      client.destroy();
    }
  }

  private actionPath(raw: string): string {
    let value: string = raw.trim();
    const schemeIndex: number = value.indexOf('://');
    if (schemeIndex >= 0) {
      const slashIndex: number = value.indexOf('/', schemeIndex + 3);
      value = slashIndex >= 0 ? value.substring(slashIndex) : '/';
    }
    const hashIndex: number = value.indexOf('#');
    if (hashIndex >= 0) {
      value = value.substring(0, hashIndex);
    }
    const queryIndex: number = value.indexOf('?');
    if (queryIndex >= 0) {
      value = value.substring(0, queryIndex);
    }
    return value.toLowerCase();
  }

  private actionName(raw: string): string {
    const path: string = this.actionPath(raw);
    const slash: number = path.lastIndexOf('/');
    return slash >= 0 ? path.substring(slash + 1) : path;
  }

  private isQuestionnaireReadAction(raw: string): boolean {
    const action: string = this.actionName(raw);
    return action === 'xswjxx!getwj.action' || action === 'xswjxx!teapj.action' ||
      action === 'xswjxx!pjtea.action';
  }

  private isTrustedQuestionnaireReadUrl(raw: string): boolean {
    const path: string = this.actionPath(raw);
    return path === '/xswjxx!getwj.action' || path === '/xswjxx!teapj.action' ||
      path === '/xswjxx!pjtea.action';
  }

  private isWriteAction(raw: string): boolean {
    const action: string = this.actionName(raw);
    return action === 'xswjxx!savepj.action' || action.includes('save') ||
      action.includes('delete') || action.includes('remove') ||
      action.includes('update') || action.includes('submit') ||
      action.includes('add') || action.includes('insert') ||
      action.includes('upload') || action.includes('import') ||
      action.includes('clear') || action.includes('reset') ||
      action.includes('export') || action.includes('print') ||
      action.includes('download');
  }

  private decodeQueryPart(value: string): string {
    try {
      return decodeURIComponent(value.replace(/\+/g, ' '));
    } catch (error) {
      return value;
    }
  }

  /** 0 = absent, 1 = exact match, -1 = present with a different value. */
  private queryParamState(raw: string, key: string, expected: string): number {
    let value: string = raw;
    const hashIndex: number = value.indexOf('#');
    if (hashIndex >= 0) {
      value = value.substring(0, hashIndex);
    }
    const queryIndex: number = value.indexOf('?');
    if (queryIndex < 0) {
      return 0;
    }
    const query: string = value.substring(queryIndex + 1).replace(/&amp;/gi, '&');
    for (const part of query.split('&')) {
      if (part.length === 0) {
        continue;
      }
      const equals: number = part.indexOf('=');
      const name: string = equals >= 0 ? part.substring(0, equals) : part;
      const actual: string = equals >= 0 ? part.substring(equals + 1) : '';
      if (this.decodeQueryPart(name).toLowerCase() === key.toLowerCase()) {
        return this.decodeQueryPart(actual) === expected ? 1 : -1;
      }
    }
    return 0;
  }

  private hasQuestionnairePayload(text: string): boolean {
    const trimmed: string = text.trim();
    if (trimmed.length === 0) {
      return false;
    }
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return true;
    }
    if (/\bwt\b\s*[:=]\s*[\[{'"`]/i.test(text)) {
      return true;
    }
    if (/\bwtxm\b\s*[:=]\s*[\[{'"`]/i.test(text)) {
      return true;
    }
    return false;
  }

  private async fetchReadFollowingRedirects(url: string, referer: string,
    allowAutoRetry: boolean = true): Promise<string> {
    let currentUrl: string = this.officialUrl(url);
    let currentReferer: string = referer.length > 0 ? this.officialUrl(referer) : '';
    const visited: string[] = [];
    let lastText: string = '';
    for (let hop = 0; hop <= 3; hop++) {
      visited.push(currentUrl);
      const text: string = await this.request(http.RequestMethod.GET, currentUrl, '',
        currentReferer, allowAutoRetry, true);
      lastText = text;
      if (hop >= 3 || this.hasQuestionnairePayload(text)) {
        return text;
      }
      const target: string = EvaluationParser.staticRedirectTarget(text);
      if (target.length === 0) {
        return text;
      }
      const nextUrlRaw: string = this.resolveSameOrigin(currentUrl, target);
      if (!this.isTrustedQuestionnaireReadUrl(nextUrlRaw)) {
        throw new JxfwError('评教问卷跳转目标不是受信问卷读取路径，已拒绝跟随',
          JxfwErrorKind.PROTOCOL);
      }
      const nextUrl: string = nextUrlRaw;
      if (visited.indexOf(nextUrl) >= 0) {
        throw new JxfwError('评教问卷跳转出现循环，已停止', JxfwErrorKind.PROTOCOL);
      }
      currentReferer = currentUrl;
      currentUrl = nextUrl;
    }
    return lastText;
  }

  async fetchItemPage(term: string, page: number, rows: number): Promise<string> {
    const body: string =
      `xnxqdm=${encodeURIComponent(term)}&page=${page}&rows=${rows}&sort=pdm&order=asc`;
    return this.request(http.RequestMethod.POST,
      `${JXFW_BASE}${EVALUATION_LIST_PATH}`, body,
      `${JXFW_BASE}${EVALUATION_ENTRY_PATH}`);
  }

  async fetchTeaListPage(): Promise<string> {
    return this.request(http.RequestMethod.GET,
      `${JXFW_BASE}${EVALUATION_ENTRY_PATH}`, '',
      `${JXFW_BASE}/login!welcome.action`);
  }

  private rawFieldsOf(item: EvalItem): Record<string, string> | null {
    const raw: Record<string, string> | undefined = item.rawFields;
    if (raw === undefined || raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
      return null;
    }
    return raw;
  }

  private isPjTeaAction(raw: string): boolean {
    return this.actionName(raw) === 'xswjxx!pjtea.action';
  }

  /** Mirrors the real page: encodeURI($.param(row)), preserving key order and empty values. */
  private rowQuery(raw: Record<string, string>, item: EvalItem): string {
    const pairs: string[] = [];
    let hasPdm: boolean = false;
    let hasWjdm: boolean = false;
    for (const key of Object.keys(raw)) {
      let value: string = raw[key];
      if (value === undefined || value === null) {
        value = '';
      }
      if (key === 'pdm' && item.pdm.length > 0) {
        value = item.pdm;
        hasPdm = true;
      } else if (key === 'pdm') {
        hasPdm = true;
      } else if (key === 'wjdm' && item.wjdm.length > 0) {
        value = item.wjdm;
        hasWjdm = true;
      } else if (key === 'wjdm') {
        hasWjdm = true;
      }
      pairs.push(`${encodeURIComponent(key)}=${encodeURIComponent(value)}`);
    }
    const head: string[] = [];
    if (!hasPdm && item.pdm.length > 0) {
      head.push(`pdm=${encodeURIComponent(item.pdm)}`);
    }
    if (!hasWjdm && item.wjdm.length > 0) {
      head.push(`wjdm=${encodeURIComponent(item.wjdm)}`);
    }
    return encodeURI(head.concat(pairs).join('&'));
  }

  private questionnaireUrlWithRow(path: string, item: EvalItem): string {
    const base: string = this.officialUrl(path);
    const raw: Record<string, string> | null = this.rawFieldsOf(item);
    if (raw !== null && Object.keys(raw).length > 0) {
      const query: string = this.rowQuery(raw, item);
      return query.length > 0 ? `${base}?${query}` : base;
    }
    const params: string[] = [];
    const values: Record<string, string> = {
      'pdm': item.pdm,
      'wjdm': item.wjdm,
      'xnxqdm': item.term,
      'pjdxlxdm': item.targetType,
      'pjlxdm': item.evalType,
      'pjdxdm': item.targetId,
      'pjdxbh': item.targetCode,
      'kcptdm': item.coursePlatformId,
      'jxhjdm': item.linkCode
    };
    for (const key of [
      'pdm', 'wjdm', 'xnxqdm', 'pjdxlxdm', 'pjlxdm', 'pjdxdm', 'pjdxbh', 'kcptdm', 'jxhjdm'
    ]) {
      const value: string = values[key];
      if (value !== undefined && value.length > 0) {
        params.push(`${key}=${encodeURIComponent(value)}`);
      }
    }
    let query: string = params.join('&');
    if (this.isPjTeaAction(base)) {
      query = encodeURI(query);
    }
    if (query.length === 0) {
      return base;
    }
    return base.includes('?') ? `${base}&${query}` : `${base}?${query}`;
  }

  private formUrlFor(hints: EvaluationPageHints, item: EvalItem): string {
    if (hints.questionnairePath.length > 0 && this.isPjTeaAction(hints.questionnairePath) &&
      this.isQuestionnaireReadAction(hints.questionnairePath) &&
      !this.isWriteAction(hints.questionnairePath)) {
      const raw: Record<string, string> | null = this.rawFieldsOf(item);
      if (raw !== null && Object.keys(raw).length > 0) {
        return this.questionnaireUrlWithRow(hints.questionnairePath, item);
      }
    }
    let bestUrl: string = '';
    let bestScore: number = -1;
    for (const raw of hints.urls) {
      if (!this.isQuestionnaireReadAction(raw) || this.isWriteAction(raw)) {
        continue;
      }
      const pdmState: number = this.queryParamState(raw, 'pdm', item.pdm);
      const wjdmState: number = item.wjdm.length > 0
        ? this.queryParamState(raw, 'wjdm', item.wjdm) : 0;
      if (pdmState < 0 || wjdmState < 0) {
        continue;
      }
      let score: number = 0;
      if (pdmState > 0) {
        score += 2;
      }
      if (wjdmState > 0) {
        score += 2;
      }
      if (score > bestScore && score > 0) {
        bestScore = score;
        bestUrl = raw;
      }
    }
    if (bestUrl.length > 0) {
      return this.officialUrl(bestUrl);
    }
    if (hints.questionnairePath.length === 0 ||
      !this.isQuestionnaireReadAction(hints.questionnairePath) ||
      this.isWriteAction(hints.questionnairePath)) {
      return '';
    }
    return this.questionnaireUrlWithRow(hints.questionnairePath, item);
  }

  async fetchForm(item: EvalItem): Promise<string> {
    const teaListHtml: string = await this.fetchTeaListPage();
    const hints: EvaluationPageHints = EvaluationParser.parsePageHints(teaListHtml);
    this.hints = hints;
    const url: string = this.formUrlFor(hints, item);
    if (url.length === 0) {
      throw new JxfwError('当前评教页面未提供可确认的问卷入口，请使用官方教务入口完成评价',
        JxfwErrorKind.PROTOCOL);
    }
    return await this.fetchReadFollowingRedirects(url,
      `${JXFW_BASE}${EVALUATION_ENTRY_PATH}`, true);
  }

  async submitEvaluation(form: EvalForm, submission: EvalSubmission): Promise<void> {
    if (this.hints === null) {
      const teaListHtml: string = await this.fetchTeaListPage();
      this.hints = EvaluationParser.parsePageHints(teaListHtml);
    }
    const submitPath: string = this.hints.submitPath.length > 0
      ? this.hints.submitPath : EVALUATION_SAVE_PATH;
    const fields: Record<string, string> = EvaluationLogic.buildSubmitFields(form, submission);
    const body: string = EvaluationLogic.encodeForm(fields);
    const text: string = await this.request(http.RequestMethod.POST,
      this.officialUrl(submitPath), body,
      `${JXFW_BASE}${EVALUATION_ENTRY_PATH}`, false, false, 0, false);
    const result: EvalSaveResult = EvaluationParser.parseSaveResult(text);
    if (result.outcome === EvalSaveOutcome.SUCCESS) {
      return;
    }
    if (result.outcome === EvalSaveOutcome.SESSION) {
      throw new JxfwError('教务会话已失效，请到官方教务系统核对评价结果',
        JxfwErrorKind.SESSION);
    }
    if (result.outcome === EvalSaveOutcome.FAILURE) {
      throw new JxfwError(result.message.length > 0 ? result.message : '评教提交失败',
        JxfwErrorKind.PROTOCOL);
    }
    throw new JxfwError('评教提交结果无法确认，请到官方教务系统核对，勿重复提交',
      JxfwErrorKind.PROTOCOL);
  }
}
