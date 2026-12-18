import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { GradeCache, JxfwGrade } from '../../domain/model/GradeModels';
import { JxfwClient } from '../jxfw/JxfwClient';
import { JxfwGradeParser } from '../jxfw/JxfwGradeParser';
import { EgudutTranscriptClient } from '../taskcenter/EgudutTranscriptClient';
import { GradeMerge } from './GradeMerge';

const STORE_NAME: string = 'grade_cache';
const CACHE_KEY: string = 'grades';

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

  static async loadCache(context: common.Context): Promise<GradeCache | null> {
    try {
      const store = await preferences.getPreferences(context, STORE_NAME);
      const raw = await store.get(CACHE_KEY, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return null;
      }
      return JSON.parse(raw) as GradeCache;
    } catch (error) {
      return null;
    }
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
    const previous: GradeCache | null = await GradeService.loadCache(context);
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
    let merged: JxfwGrade[] = all;
    if (previous !== null) {
      merged = GradeMerge.carryOverHidden(all, previous.grades);
      if (previous.transcriptGrades !== undefined && previous.transcriptGrades.length > 0) {
        merged = GradeMerge.mergeTranscript(previous.transcriptGrades, merged);
      }
    }
    const cache: GradeCache = { updatedAt: Date.now(), grades: merged };
    if (previous !== null && previous.transcriptGrades !== undefined) {
      cache.transcriptGrades = previous.transcriptGrades;
    }
    if (previous !== null && previous.transcriptUpdatedAt !== undefined) {
      cache.transcriptUpdatedAt = previous.transcriptUpdatedAt;
    }
    if (previous !== null && previous.transcriptCheckedKey !== undefined) {
      cache.transcriptCheckedKey = previous.transcriptCheckedKey;
    }
    await GradeService.saveCache(context, cache);
    return cache;
  }

  /**
   * Transcript lookup through the e.gdut task-center app as a fallback for
   * incomplete or failed jxfw results. Each call creates an unsubmitted
   * application draft, so callers use the missing-signature check to deduplicate.
   */
  static async syncTranscript(context: common.Context): Promise<GradeCache> {
    const fetched: JxfwGrade[] = await EgudutTranscriptClient.fetchGrades();
    const previous: GradeCache | null = await GradeService.loadCache(context);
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
    await GradeService.saveCache(context, cache);
    return cache;
  }
}
