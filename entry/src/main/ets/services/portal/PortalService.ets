import { isRecentPersonalData } from '../../common/PersonalDataCache';
import { JxfwSession } from '../jxfw/JxfwSession';
import { PortalClient } from './PortalClient';
import {
  PortalDashboard,
  PortalError,
  PortalErrorKind,
  PortalNewsItem,
  PortalNewsPage,
  PortalNewsPreview,
  PORTAL_NEWS_CHANNELS,
  PortalPersonalCard
} from './PortalModels';
import { PortalSession } from './PortalSession';

const NEWS_TTL_MS: number = 3 * 60 * 1000;

interface PortalDetailOutcome {
  card: PortalPersonalCard;
  complete: boolean;
}

function findCard(cards: PortalPersonalCard[], keyword: string): PortalPersonalCard | null {
  const card: PortalPersonalCard | undefined =
    cards.find((item: PortalPersonalCard) => item.title.includes(keyword));
  return card === undefined ? null : card;
}

export class PortalService {
  private static dashboardCache: PortalDashboard | null = null;
  private static dashboardAccount: string = '';
  private static dashboardEpoch: number = -1;
  private static dashboardScopeReady: boolean = false;
  private static dashboardGeneration: number = 0;
  private static newsPreviewCache: PortalNewsPreview | null = null;
  private static newsPages: Map<string, PortalNewsPage> = new Map();

  private static clearDashboardCache(): void {
    PortalService.dashboardCache = null;
    PortalService.dashboardGeneration++;
  }

  private static syncDashboardScope(): void {
    const account: string = JxfwSession.getUsername().trim();
    const epoch: number = JxfwSession.epoch();
    if (!PortalService.dashboardScopeReady ||
      PortalService.dashboardAccount !== account ||
      PortalService.dashboardEpoch !== epoch) {
      PortalService.clearDashboardCache();
      PortalService.dashboardAccount = account;
      PortalService.dashboardEpoch = epoch;
      PortalService.dashboardScopeReady = true;
    }
  }

  private static ensureDashboardScope(account: string, epoch: number,
    generation: number): void {
    const currentAccount: string = JxfwSession.getUsername().trim();
    if (JxfwSession.epoch() !== epoch || currentAccount !== account ||
      PortalService.dashboardGeneration !== generation) {
      throw new PortalError('登录账号已变化，请重新操作', PortalErrorKind.SESSION);
    }
  }

  static cachedDashboard(): PortalDashboard | null {
    PortalService.syncDashboardScope();
    return PortalService.dashboardCache;
  }

  static cachedNewsPreview(): PortalNewsPreview | null {
    return PortalService.newsPreviewCache;
  }

  static clearCache(): void {
    PortalService.clearDashboardCache();
    PortalService.newsPreviewCache = null;
    PortalService.newsPages.clear();
  }

  static clearSession(): void {
    PortalService.clearCache();
    PortalSession.clear();
  }

  static async loadDashboard(force: boolean = false): Promise<PortalDashboard> {
    PortalService.syncDashboardScope();
    const scopeAccount: string = PortalService.dashboardAccount;
    const scopeEpoch: number = PortalService.dashboardEpoch;
    const generation: number = PortalService.dashboardGeneration;
    const now: number = Date.now();
    if (!force && PortalService.dashboardCache !== null &&
      isRecentPersonalData(PortalService.dashboardCache.fetchedAt, now)) {
      return PortalService.dashboardCache;
    }
    const cards: PortalPersonalCard[] = await PortalClient.fetchPersonalCards();
    PortalService.ensureDashboardScope(scopeAccount, scopeEpoch, generation);
    let campusCard: PortalPersonalCard | null = findCard(cards, '校园卡');
    let library: PortalPersonalCard | null = findCard(cards, '图书借阅');
    let network: PortalPersonalCard | null = findCard(cards, '校园网');
    const hasUsableCard: boolean = cards.length > 0 &&
      (campusCard !== null || library !== null || network !== null);

    // 三张详情卡互不依赖，并发取；串行会让首屏多等两三个往返。
    const jobs: Promise<PortalDetailOutcome>[] = [];
    const slots: number[] = [];
    if (campusCard !== null && campusCard.needRetrieve) {
      jobs.push(PortalService.detailOr(campusCard));
      slots.push(1);
    }
    if (library !== null && library.needRetrieve) {
      jobs.push(PortalService.detailOr(library));
      slots.push(2);
    }
    if (network !== null && network.needRetrieve) {
      jobs.push(PortalService.detailOr(network));
      slots.push(3);
    }
    let detailsComplete: boolean = true;
    if (jobs.length > 0) {
      const outcomes: PortalDetailOutcome[] = await Promise.all(jobs);
      for (let index = 0; index < outcomes.length; index++) {
        const outcome: PortalDetailOutcome = outcomes[index];
        if (!outcome.complete) {
          detailsComplete = false;
        }
        if (slots[index] === 1) {
          campusCard = outcome.card;
        } else if (slots[index] === 2) {
          library = outcome.card;
        } else {
          network = outcome.card;
        }
      }
    }
    PortalService.ensureDashboardScope(scopeAccount, scopeEpoch, generation);
    if (!hasUsableCard || !detailsComplete) {
      // 空列表/无可用卡片或详情失败不能按成功刷新写入 72 小时缓存；
      // 已有缓存保留原时间戳。
      const previous: PortalDashboard | null = PortalService.dashboardCache;
      if (previous !== null) {
        return previous;
      }
      return {
        campusCard: campusCard,
        library: library,
        network: network,
        fetchedAt: 0
      };
    }
    const dashboard: PortalDashboard = {
      campusCard: campusCard,
      library: library,
      network: network,
      fetchedAt: Date.now()
    };
    PortalService.dashboardCache = dashboard;
    return dashboard;
  }

  private static async detailOr(card: PortalPersonalCard): Promise<PortalDetailOutcome> {
    try {
      const detail: PortalPersonalCard | null =
        await PortalClient.fetchPersonalCardDetail(card.wid);
      if (detail === null) {
        return { card: card, complete: false };
      }
      return { card: detail, complete: true };
    } catch (error) {
      return { card: card, complete: false };
    }
  }

  private static async enrichImage(item: PortalNewsItem | null): Promise<void> {
    if (item === null || item.picUrl.length > 0 || item.url.length === 0) {
      return;
    }
    const image: string = await PortalClient.fetchArticleImage(item.url);
    if (image.length > 0) {
      item.picUrl = image;
    }
  }

  static async loadNewsPreview(force: boolean = false): Promise<PortalNewsPreview> {
    const now: number = Date.now();
    if (!force && PortalService.newsPreviewCache !== null &&
      now - PortalService.newsPreviewCache.fetchedAt < NEWS_TTL_MS) {
      return PortalService.newsPreviewCache;
    }
    const page: PortalNewsPage =
      await PortalClient.fetchNews(PORTAL_NEWS_CHANNELS[0].id, 1);
    const hero: PortalNewsItem | null = page.items.find((item: PortalNewsItem) =>
      item.picUrl.length > 0) ?? (page.items.length > 0 ? page.items[0] : null);
    let feed: PortalNewsItem | null = null;
    if (hero !== null) {
      feed = page.items.find((item: PortalNewsItem) =>
        item.wid !== hero.wid && item.picUrl.length > 0) ?? null;
      if (feed === null) {
        feed = page.items.find((item: PortalNewsItem) => item.wid !== hero.wid) ?? null;
      }
    }
    await PortalService.enrichImage(hero);
    if (feed !== null && feed.wid !== (hero === null ? '' : hero.wid)) {
      await PortalService.enrichImage(feed);
    }
    const preview: PortalNewsPreview = {
      hero: hero,
      feed: feed,
      fetchedAt: now
    };
    PortalService.newsPreviewCache = preview;
    return preview;
  }

  static async loadNews(channelId: string, page: number,
    force: boolean = false): Promise<PortalNewsPage> {
    const key: string = `${channelId}:${page}`;
    const cached: PortalNewsPage | undefined = PortalService.newsPages.get(key);
    if (!force && cached !== undefined && Date.now() - cached.fetchedAt < NEWS_TTL_MS) {
      return cached;
    }
    const result: PortalNewsPage = await PortalClient.fetchNews(channelId, page);
    const tasks: Promise<void>[] = [];
    for (const item of result.items) {
      tasks.push(PortalService.enrichImage(item));
    }
    await Promise.all(tasks);
    PortalService.newsPages.set(key, result);
    return result;
  }
}
