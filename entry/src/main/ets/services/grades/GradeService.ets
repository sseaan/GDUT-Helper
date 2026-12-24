import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { GradeCache, JxfwGrade } from '../../domain/model/GradeModels';
import { stableHash } from '../../common/StableHash';
import { CredentialsStore, SavedCredentials } from '../jxfw/CredentialsStore';
import { JxfwClient } from '../jxfw/JxfwClient';
import { JxfwError, JxfwErrorKind } from '../jxfw/JxfwModels';
import { JxfwGradeParser } from '../jxfw/JxfwGradeParser';
import { JxfwSession } from '../jxfw/JxfwSession';
import { EgudutTranscriptClient } from '../taskcenter/EgudutTranscriptClient';
import { GradeMerge } from './GradeMerge';

const STORE_NAME: string = 'grade_cache';
const CACHE_KEY: string = 'grades';

interface GradeRequestScope {
  epoch: number;
  account: string;
}

export class GradeService {
  /** Whether the grade list/cache is empty or has a missing non-deferred score. */
  static hasMissingGrades(value: GradeCache | JxfwGrade[]): boolean {
    const grades: JxfwGrade[] = Array.isArray(value)
      ? (value as JxfwGrade[])
      : (value as GradeCache).grades;
    return GradeMerge.missingSignature(grades).length > 0;
  }

  /**
   * Decide whether the transcript fallback should run for the current cache:
   * complete results never query it; missing states query once automatically,
   * while manual refresh may retry the same missing state.
   */
  static shouldQueryTranscript(cache: GradeCache | null, manual: boolean): boolean {
    if (cache === null) {
      return true;
    }
    const signature: string = GradeMerge.missingSignature(cache.grades);
    if (signature.length === 0) {
      return false;
    }
    if (manual) {
      return true;
    }
    return cache.transcriptCheckedKey !== signature;
  }

  private static currentAccount(): string {
    return JxfwSession.getUsername().trim();
  }

  private static accountKeyOf(account: string): string {
    return account.length > 0 ? stableHash(account) : '';
  }

  private static async resolveAccount(): Promise<string> {
    const current: string = GradeService.currentAccount();
    if (current.length > 0) {
      return current;
    }
    try {
      const saved: SavedCredentials | null = await CredentialsStore.load();
      if (saved !== null && typeof saved.username === 'string') {
        return saved.username.trim();
      }
    } catch (error) {
      // Cold-start account lookup is best effort.
    }
    return '';
  }

  private static async cacheBelongsToCurrentAccount(cache: GradeCache): Promise<boolean> {
    const owner: string = typeof cache.accountKey === 'string' ? cache.accountKey : '';
    if (owner.length === 0) {
      return true;
    }
    const account: string = await GradeService.resolveAccount();
    if (account.length === 0) {
      return false;
    }
    return owner === GradeService.accountKeyOf(account);
  }

  private static async captureScope(): Promise<GradeRequestScope> {
    const epoch: number = JxfwSession.epoch();
    const account: string = await GradeService.resolveAccount();
    return {
      epoch: epoch,
      account: account
    };
  }

  private static ensureScope(scope: GradeRequestScope): void {
    if (JxfwSession.epoch() !== scope.epoch) {
      throw new JxfwError('登录账号已变化，请重新操作', JxfwErrorKind.SESSION);
    }
    const current: string = GradeService.currentAccount();
    if (scope.account.length > 0 && current.length > 0 && current !== scope.account) {
      throw new JxfwError('登录账号已变化，请重新操作', JxfwErrorKind.SESSION);
    }
  }

  private static scopeAccountKey(scope: GradeRequestScope): string {
    const account: string = scope.account.length > 0
      ? scope.account : GradeService.currentAccount();
    return GradeService.accountKeyOf(account);
  }

  static async loadCache(context: common.Context): Promise<GradeCache | null> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(CACHE_KEY, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return null;
      }
      const cache: GradeCache = JSON.parse(raw) as GradeCache;
      if (cache === null || typeof cache !== 'object' || !Array.isArray(cache.grades)) {
        return null;
      }
      if (!(await GradeService.cacheBelongsToCurrentAccount(cache))) {
        return null;
      }
      return cache;
    } catch (error) {
      return null;
    }
  }

  /** Read the cached weighted GPA for the campus card without any network refresh. */
  static async cardGpa(context: common.Context): Promise<string> {
    const cache: GradeCache | null = await GradeService.loadCache(context);
    if (cache === null) {
      return '--';
    }
    const gpa: number = JxfwGradeParser.summary(cache.grades).weightedGpa;
    return Number.isFinite(gpa) && gpa > 0 ? gpa.toFixed(2) : '--';
  }

  static async clearCache(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      await store.put(CACHE_KEY, '');
      await store.flush();
    } catch (error) {
      // Cache cleanup is best effort.
    }
  }

  private static async saveCache(context: common.Context, cache: GradeCache): Promise<void> {
    const store = await preferences.getPreferences(context, STORE_NAME);
    await store.put(CACHE_KEY, JSON.stringify(cache));
    await store.flush();
  }

  /** Refresh jxfw grades, preserving transcript-filled scores and transcript-only rows. */
  static async sync(context: common.Context): Promise<GradeCache> {
    const scope: GradeRequestScope = await GradeService.captureScope();
    const previous: GradeCache | null = await GradeService.loadCache(context);
    GradeService.ensureScope(scope);
    const client: JxfwClient = new JxfwClient();
    const all: JxfwGrade[] = [];
    for (let page = 1; page <= 10; page++) {
      const raw: string = await client.fetchGradePage('', page, 100);
      const rows: JxfwGrade[] = JxfwGradeParser.parsePage(raw);
      for (const grade of rows) {
        const key: string = `${grade.term}|${grade.code}|${grade.name}`;
        if (!all.some((item: JxfwGrade) => `${item.term}|${item.code}|${item.name}` === key)) {
          all.push(grade);
        }
      }
      if (rows.length < 100) {
        break;
      }
    }
    GradeService.ensureScope(scope);
    let merged: JxfwGrade[] = all;
    if (previous !== null) {
      merged = GradeMerge.carryOverHidden(all, previous.grades);
      if (previous.transcriptGrades !== undefined && previous.transcriptGrades.length > 0) {
        merged = GradeMerge.mergeTranscript(previous.transcriptGrades, merged);
      }
    }
    const cache: GradeCache = { updatedAt: Date.now(), grades: merged };
    const owner: string = GradeService.scopeAccountKey(scope);
    if (owner.length > 0) {
      cache.accountKey = owner;
    }
    if (previous !== null && previous.transcriptGrades !== undefined) {
      cache.transcriptGrades = previous.transcriptGrades;
    }
    if (previous !== null && previous.transcriptUpdatedAt !== undefined) {
      cache.transcriptUpdatedAt = previous.transcriptUpdatedAt;
    }
    if (previous !== null && previous.transcriptCheckedKey !== undefined) {
      cache.transcriptCheckedKey = previous.transcriptCheckedKey;
    }
    GradeService.ensureScope(scope);
    await GradeService.saveCache(context, cache);
    return cache;
  }

  /**
   * Transcript lookup through the e.gdut task-center app as a fallback for
   * incomplete or failed jxfw results. Each call creates an unsubmitted
   * application draft, so callers use the missing-signature check to deduplicate.
   */
  static async syncTranscript(context: common.Context): Promise<GradeCache> {
    const scope: GradeRequestScope = await GradeService.captureScope();
    const fetched: JxfwGrade[] = await EgudutTranscriptClient.fetchGrades();
    GradeService.ensureScope(scope);
    const previous: GradeCache | null = await GradeService.loadCache(context);
    GradeService.ensureScope(scope);
    const existing: JxfwGrade[] = previous !== null ? previous.grades : [];
    const transcriptRows: JxfwGrade[] = fetched.length > 0
      ? fetched
      : (previous !== null && previous.transcriptGrades !== undefined
        ? previous.transcriptGrades : []);
    const merged: JxfwGrade[] = GradeMerge.mergeTranscript(transcriptRows, existing);
    const now: number = Date.now();
    const cache: GradeCache = {
      updatedAt: now,
      grades: merged,
      transcriptGrades: transcriptRows,
      transcriptUpdatedAt: now,
      transcriptCheckedKey: GradeMerge.missingSignature(merged)
    };
    const owner: string = GradeService.scopeAccountKey(scope);
    if (owner.length > 0) {
      cache.accountKey = owner;
    }
    GradeService.ensureScope(scope);
    await GradeService.saveCache(context, cache);
    return cache;
  }
}
