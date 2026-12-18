import { JxfwError, JxfwErrorKind } from '../jxfw/JxfwModels';
import { EvaluationHttpClient } from './EvaluationClient';
import { EvaluationLogic } from './EvaluationLogic';
import {
  EVALUATION_LIST_ROWS,
  EvalBatchError,
  EvalBatchProgress,
  EvalBatchResult,
  EvalForm,
  EvalItem,
  EvalPreset,
  EvalSubmission,
  EvalValidationResult,
  EvaluationTransport
} from './EvaluationModels';
import { EvaluationParser } from './EvaluationParser';

const MAX_LIST_PAGES: number = 20;

export class EvaluationService {
  private static sharedTransport: EvaluationTransport | null = null;

  private static defaultTransport(): EvaluationTransport {
    if (EvaluationService.sharedTransport === null) {
      EvaluationService.sharedTransport = new EvaluationHttpClient();
    }
    return EvaluationService.sharedTransport;
  }

  /** Loads all pages of the teacher evaluation list (POST getTeaDataList, rows=50). */
  static async loadItems(term: string,
    transport?: EvaluationTransport): Promise<EvalItem[]> {
    const active: EvaluationTransport =
      transport !== undefined ? transport : EvaluationService.defaultTransport();
    const items: EvalItem[] = [];
    const seen: string[] = [];
    let rawRowsSeen: number = 0;
    let declaredTotal: number = -1;
    for (let page = 1; page <= MAX_LIST_PAGES; page++) {
      const raw: string = await active.fetchItemPage(term, page, EVALUATION_LIST_ROWS);
      if (EvaluationParser.isLoginPage(raw)) {
        throw new JxfwError('教务会话已失效，请先到教务同步重新登录', JxfwErrorKind.SESSION);
      }
      const parsedPage = EvaluationParser.parseItemPage(raw, term);
      for (const item of parsedPage.items) {
        if (seen.indexOf(item.pdm) < 0) {
          seen.push(item.pdm);
          items.push(item);
        }
      }
      rawRowsSeen += parsedPage.rawRowCount;
      if (parsedPage.total > declaredTotal) {
        declaredTotal = parsedPage.total;
      }
      if (parsedPage.rawRowCount === 0) {
        break;
      }
      if (declaredTotal >= 0) {
        if (rawRowsSeen >= declaredTotal) {
          break;
        }
        continue;
      }
      if (parsedPage.rawRowCount < EVALUATION_LIST_ROWS) {
        break;
      }
    }
    if (typeof active.fetchTeaListPage === 'function') {
      const teaListRaw: string = await active.fetchTeaListPage();
      if (EvaluationParser.isLoginPage(teaListRaw)) {
        throw new JxfwError('教务会话已失效，请先到教务同步重新登录', JxfwErrorKind.SESSION);
      }
      const finishedPdms: string[] = EvaluationParser.parseFinishedPdms(teaListRaw);
      for (const item of items) {
        item.evaluated = finishedPdms.indexOf(item.pdm) >= 0;
      }
    }
    return items;
  }

  static async loadForm(item: EvalItem, transport?: EvaluationTransport): Promise<EvalForm> {
    const active: EvaluationTransport =
      transport !== undefined ? transport : EvaluationService.defaultTransport();
    const raw: string = await active.fetchForm(item);
    if (EvaluationParser.isLoginPage(raw)) {
      throw new JxfwError('教务会话已失效，请先到教务同步重新登录', JxfwErrorKind.SESSION);
    }
    const form: EvalForm = EvaluationParser.parseForm(raw, item);
    if (form.item.pdm !== item.pdm) {
      throw new JxfwError('评教问卷与目标课程不一致', JxfwErrorKind.PROTOCOL);
    }
    return form;
  }

  /** Caller must have explicit user confirmation before invoking this write path. */
  static async submitOne(form: EvalForm, submission: EvalSubmission,
    transport?: EvaluationTransport): Promise<void> {
    const validation: EvalValidationResult =
      EvaluationLogic.validateSubmission(form, submission);
    if (!validation.valid) {
      throw new Error(validation.errors.length > 0 ? validation.errors[0] : '评教表单不完整');
    }
    const active: EvaluationTransport =
      transport !== undefined ? transport : EvaluationService.defaultTransport();
    await active.submitEvaluation(form, submission);
  }

  private static notify(progress: (value: EvalBatchProgress) => void,
    value: EvalBatchProgress): void {
    try {
      progress(value);
    } catch (error) {
      // UI progress callbacks must never interrupt the batch sequence.
    }
  }

  /**
   * Batch-submits pending courses only. Each course is parsed/validated/submitted
   * independently; one failure is recorded and never aborts the remaining items.
   * No automatic retry is performed for a write failure.
   */
  static async submitAll(items: EvalItem[], preset: EvalPreset, comment: string,
    onProgress?: (progress: EvalBatchProgress) => void,
    transport?: EvaluationTransport,
    shouldContinue?: () => boolean): Promise<EvalBatchResult> {
    const active: EvaluationTransport =
      transport !== undefined ? transport : EvaluationService.defaultTransport();
    const pending: EvalItem[] = items.filter((item: EvalItem) => !item.evaluated);
    const result: EvalBatchResult = { submitted: 0, failed: 0, errors: [] };
    const total: number = pending.length;
    for (let index = 0; index < pending.length; index++) {
      if (shouldContinue !== undefined && !shouldContinue()) {
        break;
      }
      const item: EvalItem = pending[index];
      if (onProgress !== undefined) {
        EvaluationService.notify(onProgress, {
          done: index,
          total: total,
          submitted: result.submitted,
          failed: result.failed,
          currentPdm: item.pdm,
          currentCourseName: item.courseName
        });
      }
      try {
        const form: EvalForm = await EvaluationService.loadForm(item, active);
        if (shouldContinue !== undefined && !shouldContinue()) {
          break;
        }
        if (form.item.pdm !== item.pdm) {
          throw new Error('评教问卷与目标课程不一致');
        }
        const submission: EvalSubmission =
          EvaluationLogic.buildPresetSubmission(form.item, form, preset, comment);
        const validation: EvalValidationResult =
          EvaluationLogic.validateSubmission(form, submission);
        if (!validation.valid) {
          throw new Error(validation.errors.length > 0 ? validation.errors[0] : '评教表单不完整');
        }
        await active.submitEvaluation(form, submission);
        result.submitted++;
      } catch (error) {
        result.failed++;
        const batchError: EvalBatchError = {
          pdm: item.pdm,
          courseName: item.courseName,
          message: error instanceof Error ? error.message : '提交失败'
        };
        result.errors.push(batchError);
      }
      if (onProgress !== undefined) {
        EvaluationService.notify(onProgress, {
          done: index + 1,
          total: total,
          submitted: result.submitted,
          failed: result.failed,
          currentPdm: '',
          currentCourseName: ''
        });
      }
    }
    return result;
  }
}
