export const EVALUATION_OFFICIAL_URL: string = 'https://jxfw.gdut.edu.cn/';
export const EVALUATION_ENTRY_PATH: string = '/xswjxx!teaList.action';
export const EVALUATION_LIST_PATH: string = '/xswjxx!getTeaDataList.action';
export const EVALUATION_SAVE_PATH: string = '/xswjxx!savePj.action';
export const EVALUATION_LIST_ROWS: number = 50;
export const EVALUATION_SUBMIT_FIELDS: string[] = [
  'pdm',
  'wjdm',
  'pjdxlxdm',
  'pjlxdm',
  'kcptdm',
  'pjdxbh',
  'pjdxdm',
  'xnxqdm',
  'pjdxmc',
  'yxf',
  'jy',
  'pfsm',
  'wtdms',
  'xmdmvals',
  'xmmcs',
  'xzfzs'
];

/** One course/teacher evaluation record from xswjxx!getTeaDataList.action. */
export interface EvalItem {
  pdm: string;
  wjdm: string;
  term: string;
  targetType: string;
  evalType: string;
  targetId: string;
  targetCode: string;
  targetName: string;
  teacherName: string;
  coursePlatformId: string;
  courseName: string;
  linkCode: string;
  linkName: string;
  scheduleType: string;
  requireImpression: boolean;
  minScoreForReason?: number;
  maxScoreForReason?: number;
  impressionRatio: number;
  impressionLabel: string;
  hasComment: boolean;
  commentLabel: string;
  questionnaireType: string;
  surveyIndicator: string;
  evaluatedCount: number;
  evaluated: boolean;
  /** Whitelisted raw scalar fields from the list row; kept in memory only. */
  rawFields?: Record<string, string>;
}

/** An option under a questionnaire question (front-end `wtxm`). */
export interface EvalOption {
  id: string;
  questionId: string;
  order: number;
  label: string;
  ratio: number;
}

/** A questionnaire question (front-end `wt`). */
export interface EvalQuestion {
  id: string;
  number: number;
  title: string;
  type: string;
  weight: number;
  options: EvalOption[];
  /** Raw question code used by `wtdms` when it differs from `id`. */
  code?: string;
}

export interface EvalForm {
  item: EvalItem;
  questions: EvalQuestion[];
}

export interface EvalPreset {
  key: string;
  label: string;
  targetRatio: number;
  impressionDefault: number;
}

export class EvaluationPresets {
  static readonly EXCELLENT: EvalPreset = {
    key: 'EXCELLENT',
    label: '满分',
    targetRatio: 100,
    impressionDefault: 98
  };
  static readonly GOOD: EvalPreset = {
    key: 'GOOD',
    label: '良好',
    targetRatio: 80,
    impressionDefault: 85
  };
  static readonly AVERAGE: EvalPreset = {
    key: 'AVERAGE',
    label: '一般',
    targetRatio: 60,
    impressionDefault: 70
  };
  static readonly ALL: EvalPreset[] = [
    EvaluationPresets.EXCELLENT,
    EvaluationPresets.GOOD,
    EvaluationPresets.AVERAGE
  ];
}

export interface EvalSubmission {
  item: EvalItem;
  selectedOptionIds: Map<string, string>;
  impressionScore: number;
  comment: string;
  scoreReason: string;
}

export interface EvalValidationResult {
  valid: boolean;
  errors: string[];
  missingQuestionIds: string[];
  score: number;
  requiresScoreReason: boolean;
}

export interface EvalBatchError {
  pdm: string;
  courseName: string;
  message: string;
}

export interface EvalBatchResult {
  submitted: number;
  failed: number;
  errors: EvalBatchError[];
}

export interface EvalBatchProgress {
  done: number;
  total: number;
  submitted: number;
  failed: number;
  currentPdm: string;
  currentCourseName: string;
}

export interface EvalState {
  term: string;
  items: EvalItem[];
  loading: boolean;
  submittingPdm: string;
  batchDone: number;
  batchTotal: number;
  fetchedAt: number;
  lastError: string;
  lastErrorKind?: string;
}

export enum EvalSaveOutcome {
  SUCCESS = 'SUCCESS',
  FAILURE = 'FAILURE',
  UNCERTAIN = 'UNCERTAIN',
  SESSION = 'SESSION'
}

export interface EvalSaveResult {
  outcome: EvalSaveOutcome;
  message: string;
}

export interface EvaluationPageHints {
  questionnairePath: string;
  submitPath: string;
  validatePath: string;
  urls: string[];
}

export interface EvalCourseMatch {
  status: string;
  item: EvalItem | null;
  count: number;
}

/** Transport abstraction so parser/service can be tested offline with explicit fakes. */
export interface EvaluationTransport {
  fetchItemPage(term: string, page: number, rows: number): Promise<string>;
  /** Optional teaList page fetch used to resolve the user's finished evaluations. */
  fetchTeaListPage?(): Promise<string>;
  fetchForm(item: EvalItem): Promise<string>;
  submitEvaluation(form: EvalForm, submission: EvalSubmission): Promise<void>;
}

export function evalPendingCount(items: EvalItem[]): number {
  let count: number = 0;
  for (const item of items) {
    if (!item.evaluated) {
      count++;
    }
  }
  return count;
}

export function evalDoneCount(items: EvalItem[]): number {
  let count: number = 0;
  for (const item of items) {
    if (item.evaluated) {
      count++;
    }
  }
  return count;
}

export function evalBatchRunning(done: number, total: number): boolean {
  return total > 0 && done < total;
}
