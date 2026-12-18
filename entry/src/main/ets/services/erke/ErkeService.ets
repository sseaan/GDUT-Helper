import { common } from '@kit.AbilityKit';
import { TimetableRepository } from '../../data/TimetableRepository';
import { Event, Semester } from '../../domain/model/TimetableModels';
import { TimetableState } from '../../state/TimetableState';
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
  filterErkeActivitiesByCampus,
  mergeErkeActivities,
  resolveErkeApplyState
} from './ErkeLogic';
import { ErkeSession } from './ErkeSession';
import {
  buildErkeScheduleChangeSet,
  ErkeScheduleChangeSet,
  ErkeScheduleResult,
  erkeActivityEventId
} from './ErkeSchedule';

const DASHBOARD_TTL_MS: number = 60 * 1000;

interface ErkeRequestScope {
  account: string;
  revision: number;
}

/**
 * 二课门面：仪表盘聚合、分页加载、详情、报名门禁与本地日程去重。
 *
 * 所有缓存只存在内存中，并按当前登录账号隔离；页面退出时调用 release()
 * 同时清除缓存和内存令牌。
 */
export class ErkeService {
  private static dashboardCache: ErkeDashboard | null = null;
  private static detailCache: Map<number, ErkeActivityDetail> = new Map();
  private static cacheAccount: string = '';
  private static cacheRevision: number = -1;

  private static clearCacheInternal(): void {
    ErkeService.dashboardCache = null;
    ErkeService.detailCache = new Map();
  }

  private static syncScope(): void {
    const account: string = ErkeSession.getAccount();
    const revision: number = ErkeSession.getRevision();
    if (ErkeService.cacheAccount !== account || ErkeService.cacheRevision !== revision) {
      ErkeService.clearCacheInternal();
      ErkeService.cacheAccount = account;
      ErkeService.cacheRevision = revision;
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

  static cachedDashboard(): ErkeDashboard | null {
    if (!ErkeSession.isLoggedIn()) {
      return null;
    }
    return ErkeService.cacheAccount === ErkeSession.getAccount() &&
      ErkeService.cacheRevision === ErkeSession.getRevision()
      ? ErkeService.dashboardCache : null;
  }

  static clearCache(): void {
    ErkeService.clearCacheInternal();
    ErkeService.cacheRevision = -1;
  }

  /** 页面退出/登出时调用：清空内存缓存与内存令牌，避免残留。 */
  static release(): void {
    ErkeService.clearCacheInternal();
    ErkeService.cacheAccount = '';
    ErkeService.cacheRevision = -1;
    ErkeAuthService.releaseSession();
  }

  static async loadDashboard(force: boolean = false): Promise<ErkeDashboard> {
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    ErkeService.syncScope();
    const now: number = Date.now();
    const cached: ErkeDashboard | null = ErkeService.dashboardCache;
    if (!force && cached !== null && now - cached.fetchedAt < DASHBOARD_TTL_MS) {
      ErkeService.ensureScope(scope);
      return cached;
    }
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
    ErkeService.syncScope();
    ErkeService.ensureScope(scope);
    ErkeService.dashboardCache = dashboard;
    return dashboard;
  }

  static async loadMyActivities(page: number = 1,
    pageSize: number = ERKE_PAGE_SIZE): Promise<ErkeActivityPage> {
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    ErkeService.syncScope();
    const result: ErkeActivityPage = await new ErkeClient().fetchMyActivities(page, pageSize);
    ErkeService.ensureScope(scope);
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
   * 活动广场首屏：最多自动连拉 4 页，直到所选校区可见活动 >= 10 条
   * 或没有下一页。
   */
  static async loadSquareFirstScreen(query: ErkeActivityQuery): Promise<ErkeActivityPage> {
    await ErkeAuthService.currentToken();
    const scope: ErkeRequestScope = ErkeService.captureScope();
    ErkeService.syncScope();
    const client: ErkeClient = new ErkeClient();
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
      const visible: number = filterErkeActivitiesByCampus(merged, query.campusId).length;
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
