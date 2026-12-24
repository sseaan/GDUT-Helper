import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { TzcsCache, TzcsReport } from './TzcsModels';

const STORE_NAME: string = 'tzcs_cache';
const CACHE_KEY: string = 'reports';

export class TzcsCacheService {
  static async load(context: common.Context): Promise<TzcsCache | null> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(CACHE_KEY, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return null;
      }
      return JSON.parse(raw) as TzcsCache;
    } catch (error) {
      return null;
    }
  }

  /** Read the latest cached physical-test total for the campus card, without network or writes. */
  static async cardScore(context: common.Context): Promise<string> {
    const cache: TzcsCache | null = await TzcsCacheService.load(context);
    if (cache === null || !Array.isArray(cache.reports) || cache.reports.length === 0) {
      return '--';
    }
    let latest: TzcsReport | null = null;
    for (const report of cache.reports) {
      if (report === null || typeof report !== 'object' ||
        typeof report.year !== 'number' || !Number.isFinite(report.year)) {
        continue;
      }
      if (latest === null || report.year > latest.year) {
        latest = report;
      }
    }
    if (latest === null || typeof latest.totalScore !== 'string') {
      return '--';
    }
    const value: string = latest.totalScore.trim().replace(/[\s分]+$/, '').trim();
    if (value.length === 0 || value === '—' || value === '-' || value === '--') {
      return '--';
    }
    return `${value} 分`;
  }

  static async clear(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(CACHE_KEY, '');
      await store.flush();
    } catch (error) {
      // ignore
    }
  }

  static async save(context: common.Context, reports: TzcsReport[]): Promise<void> {
    try {
      const cache: TzcsCache = { updatedAt: Date.now(), reports: reports };
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(CACHE_KEY, JSON.stringify(cache));
      await store.flush();
    } catch (error) {
      // Cache failure does not invalidate the fetched reports.
    }
  }
}
