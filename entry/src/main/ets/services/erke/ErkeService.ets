import { common } from '@kit.AbilityKit';
import { isRecentPersonalData } from '../../common/PersonalDataCache';
import { TimetableRepository } from '../../data/TimetableRepository';
import { Event, Semester } from '../../domain/model/TimetableModels';
import { TimetableState } from '../../state/TimetableState';
import { JxfwSession } from '../jxfw/JxfwSession';
import { ErkeAuthService } from './ErkeAuthService';
import { ErkeClient } from './ErkeClient';
import {
  ERKE_PAGE_SIZE,
  ERKE_SQUARE_MAX_AUTO_PAGES,
  ERKE_SQUARE_MIN_VISIBLE,
  ErkeActivity,
  ErkeActivityDetail,
  ErkeActivityPage,
  ErkeActivityQuery,
  ErkeApplyResult,
  ErkeApplyState,
  ErkeDashboard,
  ErkeDashboardModules,
  ErkeError,
  ErkeErrorKind,
  ErkeModuleProgress,
  ErkeOverview,
  ErkePeriodRecord
} from './ErkeModels';
import {
  erkeApplyStateLabel,
  filterErkeActivitiesByQuery,
  formatErkePeriods,
  mergeErkeActivities,
  resolveErkeApplyState
} from './ErkeLogic';
import { erkeCurrentTermPeriods } from './ErkeProgress';
import { ErkeSession } from './ErkeSession';
import {
  buildErkeScheduleChangeSet,
  ErkeScheduleChangeSet,
  ErkeScheduleResult,
  erkeActivityEventId
} from './ErkeSchedule';

interface ErkeRequestScope {
  account: string;
  revision: number;
}

interface ErkePersonalContext {
  account: string;
  jxfwEpoch: number;
}

interface ErkeMyActivityPageEntry {
  page: ErkeActivityPage;
  fetchedAt: number;
}

function normalizeErkeAccount(account: string): string {
  return typeof account === 'string' ? account.trim().toLowerCase() : '';
}

/**
 * 二课门面：仪表盘聚合、分页加载、详情、报名门禁与本地日程去重。
 *
 * 概览/模块/学时明细/我的活动分页只在进程内存中按账号隔离保留，
 * 成功刷新后 72 小时内跨页面复用；退出页面仍释放内存令牌与详情缓存。
 */
export class ErkeService {
  private static dashboardCache: ErkeDashboard | null = null;
  private static myPageCaches: Map<string, ErkeMyActivityPageEntry> = new Map();
  private static personalAccount: string = '';
  private static personalJxfwEpoch: number = -1;
  private static detailCache: Map<number, ErkeActivityDetail> = new Map();
  private static detailAccount: string = '';
  private static detailRevision: number = -1;
  private static requestSeq: number = 0;
  private static dashboardLatestSeq: number = 0;
  private static myPageLatestSeq: Map<string, number> = new Map();
  private static releaseEpoch: number = 0;

  private static clearPersonalCache(): void {
    ErkeService.dashboardCache = null;
    ErkeService.myPageCaches = new Map();
    ErkeService.myPageLatestSeq = new Map();
    ErkeService.dashboardLatestSeq = ++ErkeService.requestSeq;
  }

  private static resetPersonalCache(): void {
    ErkeService.clearPersonalCache();
    ErkeService.personalAccount = '';
    ErkeService.personalJxfwEpoch = -1;
    ErkeService.releaseEpoch++;
  }

  private static clearDetailCache(): void {
    ErkeService.detailCache = new Map();
  }

  private static syncPersonalIdentity(account: string, jxfwEpoch: number): void {
    const normalized: string = normalizeErkeAccount(account);
    if (ErkeService.personalAccount !== normalized ||
      ErkeService.personalJxfwEpoch !== jxfwEpoch) {
      ErkeService.clearPersonalCache();
      ErkeService.personalAccount = normalized;
      ErkeService.personalJxfwEpoch = jxfwEpoch;
    }
  }

  private static syncScope(): void {
    const account: string = normalizeErkeAccount(ErkeSession.getAccount());
    const revision: number = ErkeSession.getRevision();
    if (ErkeService.detailAccount !== account ||
      ErkeService.detailRevision !== revision) {
      ErkeService.clearDetailCache();
      ErkeService.detailAccount = account;
      ErkeService.detailRevision = revision;
    }
  }

  private static captureScope(): ErkeRequestScope {
    return {
      account: ErkeSession.getAccount(),
      revision: ErkeSession.getRevision()
    };
  }

  private static scopeCurrent(scope: ErkeRequestScope): boolean {
    return ErkeSession.isLoggedIn() &&
      ErkeSession.getAccount() === scope.account &&
      ErkeSession.getRevision() === scope.revision;
  }

  private static ensureScope(scope: ErkeRequestScope): void {
    if (!ErkeService.scopeCurrent(scope)) {
      throw new ErkeError('二课登录账号已变化，请重新加载', ErkeErrorKind.SESSION);
    }
  }

  private static async savedAccount(): Promise<string> {
    return normalizeErkeAccount(await ErkeAuthService.savedAccount());
  }

  /**
   * 读取本机账号与 Jxfw 会话世代，并确认等待期间没有发生 release/登出；
   * 避免页面退出后才重新启动二课认证，或在换号后复用旧账号数据。
   */
  private static async preparePersonalContext(): Promise<ErkePersonalContext> {
    const releaseBefore: number = ErkeService.releaseEpoch;
    const epochBefore: number = JxfwSession.epoch();
    const account: string = await ErkeService.savedAccount();
    const epochAfter: number = JxfwSession.epoch();
    if (ErkeService.releaseEpoch !== releaseBefore || epochAfter !== epochBefore) {
      throw new ErkeError('二课登录状态已变化，请重新加载', ErkeErrorKind.SESSION);
    }
    ErkeService.syncPersonalIdentity(account, epochAfter);
    return { account: account, jxfwEpoch: epochAfter };
  }

  private static async personalSnapshotContext(): Promise<ErkePersonalContext | null> {
    try {
      return await ErkeService.preparePersonalContext();
    } catch (error) {
      return null;
    }
  }

  private static async verifyPersonalLoad(scope: ErkeRequestScope,
    identity: ErkePersonalContext): Promise<string> {
    ErkeService.ensureScope(scope);
    const scopeAccount: string = normalizeErkeAccount(scope.account);
    if (scopeAccount.length === 0 || scopeAccount !== identity.account ||
      JxfwSession.epoch() !== identity.jxfwEpoch) {
      ErkeService.syncPersonalIdentity(scopeAccount, JxfwSession.epoch());
      throw new ErkeError('二课登录账号已变化，请重新登录', ErkeErrorKind.SESSION);
    }
    const epochBefore: number = JxfwSession.epoch();
    const latestAccount: string = await ErkeService.savedAccount();
    const epochAfter: number = JxfwSession.epoch();
    ErkeService.ensureScope(scope);
    if (latestAccount.length === 0 || latestAccount !== scopeAccount ||
      latestAccount !== identity.account ||
      epochBefore !== identity.jxfwEpoch || epochAfter !== identity.jxfwEpoch) {
      ErkeService.syncPersonalIdentity(latestAccount, epochAfter);
      throw new ErkeError('二课登录账号已变化，请重新登录', ErkeErrorKind.SESSION);
    }
    if (ErkeService.personalAccount !== scopeAccount ||
      ErkeService.personalJxfwEpoch !== identity.jxfwEpoch) {
      ErkeService.syncPersonalIdentity(scopeAccount, identity.jxfwEpoch);
    }
    return scopeAccount;
  }

  private static normalizedPage(page: number): number {
    return Number.isFinite(page) && page > 0 ? Math.floor(page) : 1;
  }

  private static normalizedPageSize(pageSize: number): number {
    return Number.isFinite(pageSize) && pageSize > 0 ? Math.floor(pageSize) : ERKE_PAGE_SIZE;
  }

  private static myPageKey(page: number, pageSize: number): string {
    return `${ErkeService.normalizedPage(page)}:${ErkeService.normalizedPageSize(pageSize)}`;
  }

  static cachedDashboard(): ErkeDashboard | null {
    if (!ErkeSession.isLoggedIn() ||
      JxfwSession.epoch() !== ErkeService.personalJxfwEpoch) {
      return null;
    }
    const account: string = normalizeErkeAccount(ErkeSession.getAccount());
    return account.length > 0 && ErkeService.personalAccount === account
      ? ErkeService.dashboardCache : null;
  }

  /** 读取最近一次成功刷新的个人数据快照，用于刷新失败时展示旧值。 */
  static async cachedDashboardSnapshot(): Promise<ErkeDashboard | null> {
    const identity: ErkePersonalContext | null = await ErkeService.personalSnapshotContext();
    if (identity === null || identity.account.length === 0 ||
      ErkeService.personalAccount !== identity.account ||
      ErkeService.personalJxfwEpoch !== identity.jxfwEpoch) {
      return null;
    }
    return ErkeService.dashboardCache;
  }

  static async cachedMyActivities(page: number = 1,
    pageSize: number = ERKE_PAGE_SIZE): Promise<ErkeActivityPage | null> {
    const identity: ErkePersonalContext | null = await ErkeService.personalSnapshotContext();
    if (identity === null || identity.account.length === 0 ||
      ErkeService.personalAccount !== identity.account ||
      ErkeService.personalJxfwEpoch !== identity.jxfwEpoch) {
      return null;
    }
    const entry: ErkeMyActivityPageEntry | undefined =
      ErkeService.myPageCaches.get(ErkeService.myPageKey(page, pageSize));
    return entry === undefined ? null : entry.page;
  }

  /**
   * 入口卡片当前学期总学时：只读取已有同账号内存快照，不刷新、不联网、
   * 不获取或释放令牌；过期快照仍展示，没有可用快照时返回 '--'。
   */
  static async cardTermPeriods(): Promise<string> {
    try {
      const dashboard: ErkeDashboard | null =
        await ErkeService.cachedDashboardSnapshot();
      if (dashboard === null) {
        return '--';
      }
      const periods: number | null = erkeCurrentTermPeriods(dashboard);
      if (periods === null) {
        return '--';
      }
      return `${formatErkePeriods(periods)} 学时`;
    } catch (error) {
      return '--';
    }
  }

  static clearCache(): void {
    ErkeService.resetPersonalCache();
    ErkeService.clearDetailCache();
    ErkeService.detailAccount = '';
    ErkeService.detailRevision = -1;
  }

  /** 页面退出时释放内存令牌与详情缓存；概览/学时/我的活动个人缓存保留。 */
  static release(): void {
    ErkeService.releaseEpoch++;
    ErkeService.clearDetailCache();
    ErkeService.detailAccount = '';
    ErkeService.detailRevision = -1;
    ErkeAuthService.releaseSession();
  }

  static async loadDashboard(force: boolean = false): Promise<ErkeDashboard> {
    const now: number = Date.now();
    const identity: ErkePersonalContext = await ErkeService.preparePersonalContext();
    const cached: ErkeDashboard | null = ErkeService.dashboardCache;
    if (!force && identity.account.length > 0 &&
      ErkeService.personalAccount === identity.account &&
      ErkeService.personalJxfwEpoch === identity.jxfwEpoch &&
      cached !== null && isRecentPersonalData(cached.fetchedAt, now)) {
      return cached;
    }
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    const scopeAccount: string = normalizeErkeAccount(scope.account);
    if (scopeAccount !== identity.account ||
      JxfwSession.epoch() !== identity.jxfwEpoch) {
      ErkeService.syncPersonalIdentity(scopeAccount, JxfwSession.epoch());
      throw new ErkeError('二课登录账号已变化，请重新登录', ErkeErrorKind.SESSION);
    }
    ErkeService.syncScope();
    const fetchSeq: number = ++ErkeService.requestSeq;
    ErkeService.dashboardLatestSeq = fetchSeq;
    const client: ErkeClient = new ErkeClient();
    const overview: ErkeOverview = await client.fetchOverview();
    ErkeService.ensureScope(scope);
    const modulesResult: ErkeDashboardModules = await client.fetchDashboardModules();
    ErkeService.ensureScope(scope);
    const modules: ErkeModuleProgress[] = modulesResult.modules;
    for (const module of modules) {
      module.entryYear = overview.entryYear;
    }
    const periodRecords: ErkePeriodRecord[] = await client.fetchPeriodRecords();
    ErkeService.ensureScope(scope);
    const records: ErkePeriodRecord[] = periodRecords.length > 0
      ? periodRecords : modulesResult.periodRecords;
    const dashboard: ErkeDashboard = {
      overview: overview,
      modules: modules,
      periodRecords: records,
      fetchedAt: Date.now()
    };
    const storedAccount: string = await ErkeService.verifyPersonalLoad(scope, identity);
    if (ErkeService.personalAccount === storedAccount &&
      ErkeService.personalJxfwEpoch === identity.jxfwEpoch &&
      ErkeService.dashboardLatestSeq === fetchSeq) {
      ErkeService.dashboardCache = dashboard;
    }
    return dashboard;
  }

  static async loadMyActivities(page: number = 1,
    pageSize: number = ERKE_PAGE_SIZE,
    force: boolean = false): Promise<ErkeActivityPage> {
    const targetPage: number = ErkeService.normalizedPage(page);
    const targetSize: number = ErkeService.normalizedPageSize(pageSize);
    const key: string = ErkeService.myPageKey(targetPage, targetSize);
    const now: number = Date.now();
    const identity: ErkePersonalContext = await ErkeService.preparePersonalContext();
    const cached: ErkeMyActivityPageEntry | undefined = ErkeService.myPageCaches.get(key);
    if (!force && identity.account.length > 0 &&
      ErkeService.personalAccount === identity.account &&
      ErkeService.personalJxfwEpoch === identity.jxfwEpoch &&
      cached !== undefined && isRecentPersonalData(cached.fetchedAt, now)) {
      return cached.page;
    }
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    const scopeAccount: string = normalizeErkeAccount(scope.account);
    if (scopeAccount !== identity.account ||
      JxfwSession.epoch() !== identity.jxfwEpoch) {
      ErkeService.syncPersonalIdentity(scopeAccount, JxfwSession.epoch());
      throw new ErkeError('二课登录账号已变化，请重新登录', ErkeErrorKind.SESSION);
    }
    ErkeService.syncScope();
    const fetchSeq: number = ++ErkeService.requestSeq;
    ErkeService.myPageLatestSeq.set(key, fetchSeq);
    const result: ErkeActivityPage =
      await new ErkeClient().fetchMyActivities(targetPage, targetSize);
    const storedAccount: string = await ErkeService.verifyPersonalLoad(scope, identity);
    if (ErkeService.personalAccount === storedAccount &&
      ErkeService.personalJxfwEpoch === identity.jxfwEpoch &&
      ErkeService.myPageLatestSeq.get(key) === fetchSeq) {
      if (targetPage <= 1) {
        ErkeService.myPageCaches = new Map();
        ErkeService.myPageLatestSeq = new Map([[key, fetchSeq]]);
      }
      ErkeService.myPageCaches.set(key, {
        page: result,
        fetchedAt: Date.now()
      });
    }
    return result;
  }

  static async loadSquare(query: ErkeActivityQuery, page: number): Promise<ErkeActivityPage> {
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    ErkeService.syncScope();
    const result: ErkeActivityPage = await new ErkeClient().fetchSquareActivities(query, page);
    ErkeService.ensureScope(scope);
    return result;
  }

  /**
   * 活动广场首屏：最多自动连拉 4 页，直到当前筛选条件下可见活动 >= 10 条
   * 或没有下一页。服务端可能忽略筛选参数：这里仅用本地筛选判断是否够首屏，
   * 返回合并后的原始 items，交给页面统一筛选/排序并保留动态校区菜单；
   * 分页元数据仍保留服务端 currentPage/lastPage，后续加载更多继续按页追加。
   */
  static async loadSquareFirstScreen(query: ErkeActivityQuery): Promise<ErkeActivityPage> {
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    ErkeService.syncScope();
    const client: ErkeClient = new ErkeClient();
    const now: number = Date.now();
    let merged: ErkeActivity[] = [];
    let last: ErkeActivityPage = {
      items: [],
      currentPage: 1,
      lastPage: 1,
      total: 0
    };
    let page: number = 1;
    while (page <= ERKE_SQUARE_MAX_AUTO_PAGES) {
      const result: ErkeActivityPage = await client.fetchSquareActivities(query, page);
      ErkeService.ensureScope(scope);
      last = result;
      merged = mergeErkeActivities(merged, result.items);
      const visible: number = filterErkeActivitiesByQuery(merged, query, now).length;
      if (visible >= ERKE_SQUARE_MIN_VISIBLE ||
        result.currentPage >= result.lastPage || result.items.length === 0) {
        break;
      }
      page++;
    }
    ErkeService.ensureScope(scope);
    return {
      items: merged,
      currentPage: last.currentPage,
      lastPage: last.lastPage,
      total: last.total
    };
  }

  static async loadDetail(id: number, force: boolean = false): Promise<ErkeActivityDetail> {
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    ErkeService.syncScope();
    if (!force) {
      const cached: ErkeActivityDetail | undefined = ErkeService.detailCache.get(id);
      if (cached !== undefined) {
        ErkeService.ensureScope(scope);
        return cached;
      }
    }
    const detail: ErkeActivityDetail = await new ErkeClient().fetchActivityDetail(id);
    ErkeService.ensureScope(scope);
    ErkeService.syncScope();
    ErkeService.ensureScope(scope);
    ErkeService.detailCache.set(id, detail);
    return detail;
  }

  /**
   * 报名：先按本地规则校验状态，再交给客户端。客户端默认拒绝发送写请求；
   * 若后续注入已核实请求构造器，成功后刷新详情缓存并返回服务端文案。
   */
  static async applyActivity(activity: ErkeActivity, detailApplied: boolean = false): Promise<ErkeApplyResult> {
    const state: ErkeApplyState = resolveErkeApplyState(activity, Date.now(), detailApplied);
    if (state !== ErkeApplyState.CAN_APPLY) {
      throw new ErkeError(erkeApplyStateLabel(state), ErkeErrorKind.PROTOCOL);
    }
    const message: string = await new ErkeClient().applyActivity(activity);
    ErkeService.detailCache.delete(activity.id);
    return { message: message, needsAudit: activity.isApplyNeedAudit };
  }

  /**
   * 本地加入日程：当前学期必填；按确定性 ID/externalId 去重；
   * 成功后写入 events 并递增课表修订。
   */
  static async addActivityToSchedule(context: common.Context,
    activity: ErkeActivity): Promise<ErkeScheduleResult> {
    const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
    if (semester === null) {
      throw new ErkeError('请先设置当前学期，再加入本地日程', ErkeErrorKind.PROTOCOL);
    }
    const events: Event[] = await TimetableRepository.listEvents(context, semester.id);
    const deterministicId: string = erkeActivityEventId(activity.id);
    const existingById: Event | null = await TimetableRepository.getEvent(context, deterministicId);
    if (existingById !== null &&
      events.findIndex((item: Event) => item.id === existingById.id) < 0) {
      events.push(existingById);
    }
    const changeSet: ErkeScheduleChangeSet =
      buildErkeScheduleChangeSet(activity, semester.id, events);
    if (changeSet.duplicate) {
      return {
        added: false,
        duplicate: true,
        event: null,
        eventId: changeSet.existingId.length > 0 ? changeSet.existingId : deterministicId
      };
    }
    if (!changeSet.create || changeSet.event === null) {
      throw new ErkeError('活动时间无效，无法加入本地日程', ErkeErrorKind.PROTOCOL);
    }
    await TimetableRepository.upsertEvent(context, changeSet.event);
    TimetableState.bump();
    return {
      added: true,
      duplicate: false,
      event: changeSet.event,
      eventId: changeSet.event.id
    };
  }
}
