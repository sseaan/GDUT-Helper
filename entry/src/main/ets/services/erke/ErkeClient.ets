import { http } from '@kit.NetworkKit';
import { headerText, isErkeAuthRedirect } from '../jxfw/AuthResponse';
import {
  ERKE_APPLY_PATH,
  ERKE_BASE_URL,
  ERKE_COURSE_PATH,
  ERKE_MY_ACTIVITY_PATH,
  ERKE_OVERVIEW_PATH,
  ERKE_PAGE_SIZE,
  ERKE_PARTICIPATE_RECORD_PATH,
  ERKE_PERIOD_PATH,
  ERKE_SQUARE_ACTIVITY_PATH,
  ErkeActivity,
  ErkeActivityDetail,
  ErkeActivityPage,
  ErkeActivityQuery,
  ErkeApplyPayload,
  ErkeApplyPayloadBuilder,
  ErkeDashboardModules,
  ErkeError,
  ErkeErrorKind,
  ErkeOverview,
  ErkeParticipateRecord,
  ErkePeriodRecord
} from './ErkeModels';
import { buildErkeActivityQueryString, buildErkeMyActivityQueryString } from './ErkeLogic';
import { ErkeParser } from './ErkeParser';
import { ErkeAuthService } from './ErkeAuthService';
import { ErkeSession } from './ErkeSession';

const USER_AGENT: string =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';

/**
 * 原生二课 API 客户端。
 *
 * - 令牌来自内存 ErkeSession，只通过 `Authorization: Bearer` 发送；
 * - 401/419 或业务 code=401 时静默重新换取一次令牌并重试；
 * - 报名写请求默认完全不发送，只有外部显式注入已核实的
 *   ErkeApplyPayloadBuilder 后才会 POST /api/student/activity/apply。
 */
export class ErkeClient {
  private static applyBuilder: ErkeApplyPayloadBuilder | null = null;

  static configureApplyPayloadBuilder(builder: ErkeApplyPayloadBuilder | null): void {
    ErkeClient.applyBuilder = builder;
  }

  private static scopeCurrent(account: string, revision: number): boolean {
    return ErkeSession.isLoggedIn() &&
      ErkeSession.getAccount() === account &&
      ErkeSession.getRevision() === revision;
  }

  private static validateResponse(code: number, raw: string): void {
    if (code === 401 || code === 419) {
      throw new ErkeError('二课会话已失效，请重新登录', ErkeErrorKind.SESSION);
    }
    if (code < 200 || code >= 300) {
      if (code >= 500 || code === 429) {
        throw new ErkeError(`第二课堂服务暂时不可用（HTTP ${code}）`, ErkeErrorKind.NETWORK);
      }
      throw new ErkeError(`二课接口返回错误（HTTP ${code}）`, ErkeErrorKind.PROTOCOL);
    }
    // 校验 JSON 包装、业务错误码与会话失效；协议错误直接上抛。
    ErkeParser.decode(raw);
  }

  private static async requestRaw(method: http.RequestMethod, path: string,
    body: string = '', allowRetry: boolean = true): Promise<string> {
    const token: string = await ErkeAuthService.currentToken();
    const account: string = ErkeSession.getAccount();
    const revision: number = ErkeSession.getRevision();
    // Only read requests may transparently refresh a session and retry once.
    const retryable: boolean = allowRetry && method === http.RequestMethod.GET;
    const client = http.createHttp();
    let responseCode: number = 0;
    let raw: string = '';
    let location: string = '';
    try {
      if (typeof client.on === 'function') {
        client.on('headersReceive', (received: Object) => {
          location = headerText(received, 'location');
        });
      }
      const headers: Record<string, string> = {
        'User-Agent': USER_AGENT,
        'Accept': 'application/json, text/plain, */*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'Content-Type': 'application/json;charset=UTF-8',
        'Referer': 'https://erke.gdut.edu.cn/student',
        'Authorization': `Bearer ${token}`
      };
      const response: http.HttpResponse = await client.request(`${ERKE_BASE_URL}${path}`, {
        method: method,
        header: headers,
        connectTimeout: 15000,
        readTimeout: 25000,
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        maxRedirects: 0,
        extraData: body.length > 0 ? body : undefined
      });
      responseCode = response.responseCode;
      location = headerText(response.header, 'location') || location;
      raw = typeof response.result === 'string' ? response.result : '';
    } catch (error) {
      if (error instanceof ErkeError) {
        throw error;
      }
      if (location.length === 0) {
        throw new ErkeError('无法连接第二课堂，请检查网络', ErkeErrorKind.NETWORK);
      }
      responseCode = 302;
    } finally {
      try {
        client.destroy();
      } catch (error) {
        // Destroy failures are not request failures.
      }
    }
    if (!ErkeClient.scopeCurrent(account, revision)) {
      throw new ErkeError('二课登录账号已变化，请重新登录', ErkeErrorKind.SESSION);
    }
    try {
      if (responseCode >= 300 && responseCode < 400 && isErkeAuthRedirect(location)) {
        throw new ErkeError('二课会话已失效，请重新登录', ErkeErrorKind.SESSION);
      }
      ErkeClient.validateResponse(responseCode, raw);
    } catch (error) {
      if (error instanceof ErkeError && error.kind === ErkeErrorKind.SESSION) {
        if (retryable) {
          const refreshed: string =
            await ErkeAuthService.refreshToken(token, account);
          if (refreshed.length > 0 && ErkeSession.getToken() === refreshed &&
            ErkeClient.scopeCurrent(account, revision)) {
            return await ErkeClient.requestRaw(method, path, body, false);
          }
        } else if (ErkeSession.getToken() === token &&
          ErkeClient.scopeCurrent(account, revision)) {
          ErkeAuthService.releaseSession();
        }
        throw error;
      }
      if (error instanceof Error) {
        throw error;
      }
      throw new ErkeError('第二课堂请求失败', ErkeErrorKind.PROTOCOL);
    }
    return raw;
  }

  async fetchOverview(): Promise<ErkeOverview> {
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.GET, ERKE_OVERVIEW_PATH);
    return ErkeParser.parseOverview(raw);
  }

  async fetchDashboardModules(): Promise<ErkeDashboardModules> {
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.GET, ERKE_COURSE_PATH);
    return ErkeParser.parseDashboardModules(raw);
  }

  async fetchPeriodRecords(): Promise<ErkePeriodRecord[]> {
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.GET, ERKE_PERIOD_PATH);
    return ErkeParser.parsePeriodRecords(raw);
  }

  async fetchMyActivities(page: number = 1, pageSize: number = ERKE_PAGE_SIZE): Promise<ErkeActivityPage> {
    const query: string = buildErkeMyActivityQueryString(page, pageSize);
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.GET,
      `${ERKE_MY_ACTIVITY_PATH}?${query}`);
    return ErkeParser.parseActivityPage(raw, page);
  }

  async fetchSquareActivities(query: ErkeActivityQuery, page: number = 1): Promise<ErkeActivityPage> {
    const queryString: string = buildErkeActivityQueryString(query, page);
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.GET,
      `${ERKE_SQUARE_ACTIVITY_PATH}?${queryString}`);
    return ErkeParser.parseActivityPage(raw, page);
  }

  async fetchActivityDetail(id: number): Promise<ErkeActivityDetail> {
    if (id <= 0) {
      throw new ErkeError('活动编号无效', ErkeErrorKind.PROTOCOL);
    }
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.GET,
      `${ERKE_SQUARE_ACTIVITY_PATH}/${id}`);
    return ErkeParser.parseActivityDetail(raw);
  }

  async fetchParticipateRecords(): Promise<ErkeParticipateRecord[]> {
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.GET, ERKE_PARTICIPATE_RECORD_PATH);
    return ErkeParser.parseParticipateRecords(raw);
  }

  /**
   * 报名写请求。未注入已核实请求体构造器时直接拒绝，不发起任何网络请求。
   */
  async applyActivity(activity: ErkeActivity): Promise<string> {
    const builder: ErkeApplyPayloadBuilder | null = ErkeClient.applyBuilder;
    if (builder === null) {
      throw new ErkeError('二课报名请求参数尚未核实，本应用未发送报名请求',
        ErkeErrorKind.UNSUPPORTED);
    }
    const payload: ErkeApplyPayload | null = builder.build(activity);
    if (payload === null) {
      throw new ErkeError('二课报名请求参数尚未核实，本应用未发送报名请求',
        ErkeErrorKind.UNSUPPORTED);
    }
    const requestedPath: string =
      typeof payload.path === 'string' ? payload.path.trim() : '';
    const path: string = requestedPath.length > 0 ? requestedPath : ERKE_APPLY_PATH;
    if (path !== ERKE_APPLY_PATH) {
      throw new ErkeError('二课报名接口路径未核实，未发送请求', ErkeErrorKind.PROTOCOL);
    }
    const bodyText: string = typeof payload.body === 'string' ? payload.body : '';
    if (bodyText.trim().length === 0) {
      throw new ErkeError('二课报名请求体为空，未发送请求', ErkeErrorKind.PROTOCOL);
    }
    // Write requests never auto-retry, even after a 401/419 response.
    const raw: string = await ErkeClient.requestRaw(http.RequestMethod.POST, path,
      bodyText, false);
    const message: string = ErkeParser.parseMessage(raw);
    return message.length > 0 ? message : '报名申请已提交';
  }
}
