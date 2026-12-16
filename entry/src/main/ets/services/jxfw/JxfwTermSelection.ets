import { Semester } from '../../domain/model/TimetableModels';
import { isValidTermCode, surroundingTermCodes } from './JxfwTerms';

export interface JxfwTermSelectionResult {
  termOptions: string[];
  selectedTerm: string;
  selectedExisting: Semester | null;
}

/**
 * Projects the semester picker state without touching repositories or UI state.
 *
 * The surrounding terms keep their display order; the current semester and
 * valid local terms are appended once. A still-available selection is kept,
 * otherwise the current semester (or the date's current term) is preferred.
 */
export class JxfwTermSelection {
  static project(
    localSemesters: Semester[],
    currentSemester: Semester | null,
    selectedTerm: string,
    now: Date
  ): JxfwTermSelectionResult {
    const surrounding: string[] = surroundingTermCodes(now);
    const termOptions: string[] = surrounding.slice();
    const currentCode: string = currentSemester !== null && isValidTermCode(currentSemester.termCode)
      ? currentSemester.termCode.trim() : '';
    if (currentCode.length > 0 && termOptions.indexOf(currentCode) < 0) {
      termOptions.push(currentCode);
    }
    for (const item of localSemesters) {
      const code: string = item.termCode.trim();
      if (isValidTermCode(code) && termOptions.indexOf(code) < 0) {
        termOptions.push(code);
      }
    }
    const preferred: string = currentCode.length > 0 ? currentCode : surrounding[1];
    let resolvedTerm: string = selectedTerm;
    if (resolvedTerm.length === 0 || termOptions.indexOf(resolvedTerm) < 0) {
      if (termOptions.indexOf(preferred) >= 0) {
        resolvedTerm = preferred;
      } else {
        resolvedTerm = termOptions.length > 0 ? termOptions[0] : '';
      }
    }
    const existing: Semester | undefined =
      localSemesters.find((item: Semester) => item.termCode.trim() === resolvedTerm);
    return {
      termOptions: termOptions,
      selectedTerm: resolvedTerm,
      selectedExisting: existing === undefined ? null : existing
    };
  }
}
