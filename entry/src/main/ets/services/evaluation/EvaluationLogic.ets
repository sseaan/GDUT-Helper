import {
  EVALUATION_SUBMIT_FIELDS,
  EvalCourseMatch,
  EvalForm,
  EvalItem,
  EvalOption,
  EvalPreset,
  EvalQuestion,
  EvalSubmission,
  EvalValidationResult,
  EvaluationPresets
} from './EvaluationModels';

interface DecimalParts {
  negative: boolean;
  digits: string;
  scale: number;
}

function padLeft(text: string, length: number, pad: string): string {
  let result: string = text;
  while (result.length < length) {
    result = pad + result;
  }
  return result;
}

function parseDecimal(value: number): DecimalParts {
  if (!Number.isFinite(value)) {
    return { negative: false, digits: '0', scale: 0 };
  }
  let text: string = `${value}`.trim();
  let negative: boolean = false;
  if (text.startsWith('-')) {
    negative = true;
    text = text.substring(1);
  }
  let exponent: number = 0;
  const lower: string = text.toLowerCase();
  const eIndex: number = lower.indexOf('e');
  if (eIndex >= 0) {
    exponent = Number.parseInt(lower.substring(eIndex + 1), 10);
    if (Number.isNaN(exponent)) {
      exponent = 0;
    }
    text = text.substring(0, eIndex);
  }
  let fractionLength: number = 0;
  const dot: number = text.indexOf('.');
  let digits: string = text;
  if (dot >= 0) {
    fractionLength = text.length - dot - 1;
    digits = text.substring(0, dot) + text.substring(dot + 1);
  }
  let scale: number = fractionLength - exponent;
  if (scale < 0) {
    let zeros: string = '';
    for (let i = 0; i < -scale; i++) {
      zeros += '0';
    }
    digits += zeros;
    scale = 0;
  }
  let firstNonZero: number = 0;
  while (firstNonZero < digits.length && digits.charAt(firstNonZero) === '0') {
    firstNonZero++;
  }
  digits = firstNonZero >= digits.length ? '0' : digits.substring(firstNonZero);
  if (digits === '0') {
    negative = false;
  }
  return { negative: negative, digits: digits, scale: scale };
}

function multiplyDigits(a: string, b: string): string {
  if (a === '0' || b === '0') {
    return '0';
  }
  const result: number[] = [];
  const length: number = a.length + b.length;
  for (let i = 0; i < length; i++) {
    result.push(0);
  }
  for (let i = a.length - 1; i >= 0; i--) {
    const digitA: number = a.charCodeAt(i) - 48;
    for (let j = b.length - 1; j >= 0; j--) {
      const digitB: number = b.charCodeAt(j) - 48;
      result[i + j + 1] += digitA * digitB;
    }
  }
  for (let i = result.length - 1; i > 0; i--) {
    if (result[i] >= 10) {
      result[i - 1] += Math.floor(result[i] / 10);
      result[i] = result[i] % 10;
    }
  }
  let text: string = '';
  for (const digit of result) {
    text += `${digit}`;
  }
  let first: number = 0;
  while (first < text.length - 1 && text.charAt(first) === '0') {
    first++;
  }
  return text.substring(first);
}

/** Rounds a non-negative scaled digit string to an integer with HALF_UP. */
function roundScaledToInt(digits: string, scale: number): number {
  if (digits === '0') {
    return 0;
  }
  if (scale <= 0) {
    let text: string = digits;
    for (let i = 0; i < -scale; i++) {
      text += '0';
    }
    const value: number = Number.parseInt(text, 10);
    return Number.isNaN(value) ? 0 : value;
  }
  let integerPart: string = '0';
  let fractionPart: string = '';
  if (digits.length <= scale) {
    fractionPart = padLeft(digits, scale, '0');
  } else {
    integerPart = digits.substring(0, digits.length - scale);
    fractionPart = digits.substring(digits.length - scale);
  }
  let whole: number = Number.parseInt(integerPart, 10);
  if (Number.isNaN(whole)) {
    whole = 0;
  }
  if (fractionPart.length > 0 && fractionPart.charAt(0) >= '5') {
    whole += 1;
  }
  return whole;
}

function scoreCents(weight: number, ratio: number): number {
  const a: DecimalParts = parseDecimal(weight);
  const b: DecimalParts = parseDecimal(ratio);
  if (a.digits === '0' || b.digits === '0') {
    return 0;
  }
  const product: string = multiplyDigits(a.digits, b.digits);
  const rounded: number = roundScaledToInt(product, a.scale + b.scale);
  return a.negative !== b.negative ? -rounded : rounded;
}

function centsText(cents: number): string {
  const negative: boolean = cents < 0;
  const absolute: number = Math.abs(cents);
  const whole: number = Math.floor(absolute / 100);
  const fraction: string = padLeft(`${absolute % 100}`, 2, '0');
  return `${negative ? '-' : ''}${whole}.${fraction}`;
}

function questionScoreCents(question: EvalQuestion, option: EvalOption): number {
  return scoreCents(question.weight, option.ratio);
}

export class EvaluationLogic {
  /** Choose the option closest to targetRatio; ties prefer higher ratio, then larger order. */
  static pickOption(options: EvalOption[], targetRatio: number): EvalOption | null {
    let best: EvalOption | null = null;
    let bestDiff: number = 0;
    for (const option of options) {
      const diff: number = Math.abs(option.ratio - targetRatio);
      if (best === null) {
        best = option;
        bestDiff = diff;
        continue;
      }
      if (diff < bestDiff) {
        best = option;
        bestDiff = diff;
        continue;
      }
      if (diff === bestDiff) {
        if (option.ratio > best.ratio) {
          best = option;
        } else if (option.ratio === best.ratio && option.order > best.order) {
          best = option;
        }
      }
    }
    return best;
  }

  static buildPresetAnswers(form: EvalForm, preset: EvalPreset): Map<string, string> {
    const answers: Map<string, string> = new Map<string, string>();
    for (const question of form.questions) {
      if (question.options.length === 0) {
        continue;
      }
      const option: EvalOption | null = EvaluationLogic.pickOption(question.options, preset.targetRatio);
      if (option !== null) {
        answers.set(question.id, option.id);
      }
    }
    return answers;
  }

  /** weight * ratio / 100, rounded HALF_UP to two decimals using exact decimal arithmetic. */
  static questionScore(weight: number, ratio: number): number {
    return scoreCents(weight, ratio) / 100;
  }

  static questionScoreText(weight: number, ratio: number): string {
    return centsText(scoreCents(weight, ratio));
  }

  static computeScore(form: EvalForm, answers: Map<string, string>): number {
    let totalCents: number = 0;
    for (const question of form.questions) {
      const selected: string | undefined = answers.get(question.id);
      if (selected === undefined || selected.length === 0) {
        continue;
      }
      const option: EvalOption | undefined =
        question.options.find((item: EvalOption) => item.id === selected);
      if (option === undefined) {
        continue;
      }
      totalCents += questionScoreCents(question, option);
    }
    return totalCents / 100;
  }

  static isComplete(form: EvalForm, answers: Map<string, string>): boolean {
    if (form.questions.length === 0) {
      return false;
    }
    for (const question of form.questions) {
      const selected: string | undefined = answers.get(question.id);
      if (selected === undefined || selected.length === 0) {
        return false;
      }
      if (!question.options.some((option: EvalOption) => option.id === selected)) {
        return false;
      }
    }
    return true;
  }

  /** Requires a score reason only when both thresholds exist and trunc(score) < min. */
  static requiresScoreReason(item: EvalItem, score: number): boolean {
    if (item.minScoreForReason === undefined || item.maxScoreForReason === undefined) {
      return false;
    }
    if (!Number.isFinite(item.minScoreForReason) || !Number.isFinite(item.maxScoreForReason)) {
      return false;
    }
    return Math.trunc(score) < item.minScoreForReason;
  }

  static validateSubmission(form: EvalForm, submission: EvalSubmission): EvalValidationResult {
    const errors: string[] = [];
    const missingQuestionIds: string[] = [];
    if (form.questions.length === 0) {
      errors.push('问卷没有题目');
    }
    for (const question of form.questions) {
      const selected: string | undefined = submission.selectedOptionIds.get(question.id);
      const valid: boolean = selected !== undefined && selected.length > 0 &&
        question.options.some((option: EvalOption) => option.id === selected);
      if (!valid) {
        if (missingQuestionIds.indexOf(question.id) < 0) {
          missingQuestionIds.push(question.id);
        }
      }
    }
    if (missingQuestionIds.length > 0) {
      errors.push(`还有 ${missingQuestionIds.length} 题未选择`);
    }
    const item: EvalItem = submission.item;
    if (form.item.pdm !== item.pdm) {
      errors.push('问卷与提交目标不一致');
    }
    if (item.requireImpression) {
      const value: number = submission.impressionScore;
      if (!Number.isFinite(value) || Math.floor(value) !== value || value < 1 || value > 100) {
        errors.push('印象分需为 1-100 的整数');
      }
    }
    const score: number = EvaluationLogic.computeScore(form, submission.selectedOptionIds);
    const reasonRequired: boolean = EvaluationLogic.requiresScoreReason(item, score);
    if (reasonRequired && submission.scoreReason.trim().length === 0) {
      errors.push('当前评分低于要求，请填写评分说明');
    }
    return {
      valid: errors.length === 0,
      errors: errors,
      missingQuestionIds: missingQuestionIds,
      score: score,
      requiresScoreReason: reasonRequired
    };
  }

  static buildPresetSubmission(item: EvalItem, form: EvalForm, preset: EvalPreset,
    comment: string): EvalSubmission {
    return {
      item: item,
      selectedOptionIds: EvaluationLogic.buildPresetAnswers(form, preset),
      impressionScore: preset.impressionDefault,
      comment: comment,
      scoreReason: comment
    };
  }

  static composeSubmissionText(submission: EvalSubmission): string {
    const comment: string = submission.comment.trim();
    const reason: string = submission.scoreReason.trim();
    if (comment.length === 0) {
      return reason;
    }
    if (reason.length === 0 || reason === comment) {
      return comment;
    }
    return `${comment}\n评分说明：${reason}`;
  }

  /** Exact form fields expected by POST xswjxx!savePj.action. */
  static buildSubmitFields(form: EvalForm, submission: EvalSubmission): Record<string, string> {
    const item: EvalItem = submission.item;
    if (form.item.pdm !== item.pdm) {
      throw new Error('问卷与提交目标不一致');
    }
    const questionCodes: string[] = [];
    const optionCodes: string[] = [];
    const optionLabels: string[] = [];
    const scores: string[] = [];
    for (const question of form.questions) {
      const selected: string | undefined = submission.selectedOptionIds.get(question.id);
      if (selected === undefined || selected.length === 0) {
        continue;
      }
      const option: EvalOption | undefined =
        question.options.find((itemOption: EvalOption) => itemOption.id === selected);
      if (option === undefined) {
        continue;
      }
      const code: string = question.code !== undefined && question.code.length > 0
        ? question.code : question.id;
      questionCodes.push(code);
      optionCodes.push(option.id);
      optionLabels.push(option.label);
      scores.push(centsText(questionScoreCents(question, option)));
    }
    const fields: Record<string, string> = {};
    fields['pdm'] = item.pdm;
    fields['wjdm'] = item.wjdm;
    fields['pjdxlxdm'] = item.targetType;
    fields['pjlxdm'] = item.evalType;
    fields['kcptdm'] = item.coursePlatformId;
    fields['pjdxbh'] = item.targetCode;
    fields['pjdxdm'] = item.targetId;
    fields['xnxqdm'] = item.term;
    fields['pjdxmc'] = item.targetName.length > 0 ? item.targetName : item.teacherName;
    fields['yxf'] = `${submission.impressionScore}`;
    fields['jy'] = EvaluationLogic.composeSubmissionText(submission);
    fields['pfsm'] = submission.scoreReason.trim();
    fields['wtdms'] = questionCodes.join(',');
    fields['xmdmvals'] = optionCodes.join(',');
    fields['xmmcs'] = optionLabels.join(',');
    fields['xzfzs'] = scores.join(',');
    return fields;
  }

  static encodeForm(fields: Record<string, string>): string {
    const parts: string[] = [];
    for (const key of EVALUATION_SUBMIT_FIELDS) {
      const value: string = fields[key] === undefined ? '' : fields[key];
      parts.push(`${key}=${encodeURIComponent(value)}`);
    }
    return parts.join('&');
  }

  /** Match a course name from the grades page to the evaluation list. */
  static resolveInitialCourse(items: EvalItem[], course: string): EvalCourseMatch {
    const target: string = course.trim();
    if (target.length === 0) {
      return { status: 'EMPTY', item: null, count: 0 };
    }
    const matches: EvalItem[] = items.filter((item: EvalItem) => item.courseName.trim() === target);
    if (matches.length === 0) {
      return { status: 'NONE', item: null, count: 0 };
    }
    if (matches.length === 1) {
      return { status: 'UNIQUE', item: matches[0], count: 1 };
    }
    return { status: 'MULTIPLE', item: null, count: matches.length };
  }

  static presetByKey(key: string): EvalPreset | null {
    for (const preset of EvaluationPresets.ALL) {
      if (preset.key === key) {
        return preset;
      }
    }
    return null;
  }
}
