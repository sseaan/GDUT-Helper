import { JxfwGrade } from '../../domain/model/GradeModels';

function copyGrade(grade: JxfwGrade): JxfwGrade {
  const copied: JxfwGrade = {
    term: grade.term,
    code: grade.code,
    name: grade.name,
    credit: grade.credit,
    score: grade.score,
    gpa: grade.gpa,
    category: grade.category,
    studyMode: grade.studyMode,
    examType: grade.examType,
    status: grade.status
  };
  if (grade.unevaluated !== undefined) {
    copied.unevaluated = grade.unevaluated;
  }
  return copied;
}

function hasScore(grade: JxfwGrade): boolean {
  return grade.score.trim().length > 0 || grade.gpa > 0;
}

function isUngraded(grade: JxfwGrade): boolean {
  return grade.score.trim().length === 0 && grade.gpa <= 0;
}

function isPendingStatus(status: string): boolean {
  const text: string = status.trim();
  return text.includes('未出分') || text.includes('待出分') || text.includes('未评教') ||
    text.includes('未公布') || text.includes('未录入') || text.includes('未发布');
}

function isDeferred(grade: JxfwGrade): boolean {
  return grade.status.trim().includes('缓考') || grade.examType.trim().includes('缓考') ||
    grade.score.trim() === '缓考';
}

function isMissingGrade(grade: JxfwGrade): boolean {
  return grade.score.trim().length === 0 && !isDeferred(grade);
}

/**
 * Pure merge rules for combining jxfw grades, the portal transcript and cached rows.
 * Matching follows term + code when both codes exist, otherwise term + name.
 */
export class GradeMerge {
  /** A single row still lacks a score and is not a deferred exam. */
  static isMissingGrade(grade: JxfwGrade): boolean {
    return isMissingGrade(grade);
  }

  static hasMissingGrades(grades: JxfwGrade[]): boolean {
    return grades.some((grade: JxfwGrade) => isMissingGrade(grade));
  }

  /**
   * Stable key for the current missing-grade state:
   * - empty grade list: 'EMPTY'
   * - complete (including deferred-only rows): ''
   * - missing rows sorted by term|code|name and concatenated with ';'
   */
  static missingSignature(grades: JxfwGrade[]): string {
    if (grades.length === 0) {
      return 'EMPTY';
    }
    const keys: string[] = [];
    for (const grade of grades) {
      if (isMissingGrade(grade)) {
        keys.push(`${grade.term}|${grade.code}|${grade.name}`);
      }
    }
    if (keys.length === 0) {
      return '';
    }
    keys.sort((a: string, b: string) => a.localeCompare(b));
    return keys.join(';');
  }

  static isSameCourse(a: JxfwGrade, b: JxfwGrade): boolean {
    if (a.term.trim() !== b.term.trim()) {
      return false;
    }
    const codeA: string = a.code.trim();
    const codeB: string = b.code.trim();
    if (codeA.length > 0 && codeB.length > 0) {
      return codeA === codeB;
    }
    return a.name.trim() === b.name.trim();
  }

  /**
   * Merge transcript rows into existing grades:
   * - matched row: transcript overwrites score / gpa / credit when present;
   *   existing category / studyMode / examType win unless empty;
   * - unmatched row: appended in transcript order.
   */
  static mergeTranscript(transcript: JxfwGrade[], existing: JxfwGrade[]): JxfwGrade[] {
    if (transcript.length === 0) {
      return existing;
    }
    const merged: JxfwGrade[] = existing.slice();
    for (const row of transcript) {
      let index: number = -1;
      for (let i = 0; i < merged.length; i++) {
        if (GradeMerge.isSameCourse(merged[i], row)) {
          index = i;
          break;
        }
      }
      if (index < 0) {
        merged.push(copyGrade(row));
        continue;
      }
      const updated: JxfwGrade = copyGrade(merged[index]);
      const score: string = row.score.trim();
      if (score.length > 0) {
        updated.score = row.score;
        updated.gpa = row.gpa;
        if (isPendingStatus(updated.status)) {
          updated.status = row.status;
        }
      } else if (row.gpa > 0) {
        updated.gpa = row.gpa;
      }
      if (row.credit > 0) {
        updated.credit = row.credit;
      }
      if (updated.category.trim().length === 0) {
        updated.category = row.category;
      }
      if (updated.studyMode.trim().length === 0) {
        updated.studyMode = row.studyMode;
      }
      if (updated.examType.trim().length === 0) {
        updated.examType = row.examType;
      }
      if (updated.status.trim().length === 0) {
        updated.status = row.status;
      }
      if (row.score.trim().length > 0 || row.gpa > 0) {
        updated.unevaluated = row.unevaluated === true;
      } else if (row.unevaluated !== undefined) {
        updated.unevaluated = row.unevaluated;
      }
      merged[index] = updated;
    }
    return merged;
  }

  /**
   * Keep scores filled by a previous transcript lookup when jxfw still returns
   * an ungraded / hidden row for the same course. Fresh jxfw scores always win.
   */
  static carryOverHidden(fresh: JxfwGrade[], existing: JxfwGrade[]): JxfwGrade[] {
    if (existing.length === 0) {
      return fresh;
    }
    return fresh.map((row: JxfwGrade) => {
      const old: JxfwGrade | undefined =
        existing.find((item: JxfwGrade) => GradeMerge.isSameCourse(item, row));
      if (old === undefined || !isUngraded(row) || !hasScore(old)) {
        return row;
      }
      const updated: JxfwGrade = copyGrade(row);
      if (old.score.trim().length > 0) {
        updated.score = old.score;
      }
      if (old.gpa > 0) {
        updated.gpa = old.gpa;
      }
      if (old.credit > 0) {
        updated.credit = old.credit;
      }
      if (isPendingStatus(updated.status)) {
        updated.status = old.status;
      } else if (updated.status.trim().length === 0) {
        updated.status = old.status;
      }
      if (old.unevaluated === false || old.score.trim().length > 0) {
        updated.unevaluated = false;
      } else if (updated.unevaluated === undefined && old.unevaluated !== undefined) {
        updated.unevaluated = old.unevaluated;
      }
      return updated;
    });
  }
}
