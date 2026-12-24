export interface JxfwGrade {
  term: string;
  code: string;
  name: string;
  credit: number;
  score: string;
  gpa: number;
  category: string;
  studyMode: string;
  examType: string;
  status: string;
  /** jxfw wpj=1: evaluation pending, grade hidden. Optional for old cached rows. */
  unevaluated?: boolean;
}

export interface GradeSummary {
  totalCredits: number;
  earnedCredits: number;
  gpaCredits: number;
  weightedGpa: number;
  count: number;
}

export interface GradeCache {
  updatedAt: number;
  grades: JxfwGrade[];
  /** Hashed account binding (never plaintext); omitted for legacy caches. */
  accountKey?: string;
  /** Rows last returned by the e.gdut transcript application (optional; old caches omit it). */
  transcriptGrades?: JxfwGrade[];
  transcriptUpdatedAt?: number;
  /** Missing-grade signature checked by the last transcript lookup (optional; old caches omit it). */
  transcriptCheckedKey?: string;
}
