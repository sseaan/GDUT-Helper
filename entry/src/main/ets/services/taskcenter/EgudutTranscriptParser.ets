import { JxfwGrade } from '../../domain/model/GradeModels';

export interface TranscriptFormInfo {
  stepId: string;
  csrfToken: string;
  renderUrl: string;
}

export interface TranscriptRenderResult {
  errno: number;
  ecode: string;
  error: string;
  csrfToken: string;
  grades: JxfwGrade[];
}

export interface TranscriptStartInfo {
  idc: string;
  release: string;
  csrfToken: string;
}

export interface TranscriptStartResult {
  errno: number;
  ecode: string;
  error: string;
  renderUrl: string;
}

interface TranscriptEntity {
  data?: Record<string, Object>;
}

interface TranscriptEnvelope {
  errno?: number;
  ecode?: string;
  error?: string;
  entities?: Object[];
}

function text(value: Object | undefined | null): string {
  if (value === undefined || value === null) {
    return '';
  }
  return `${value}`.trim();
}

function numberValue(value: Object | undefined | null): number {
  const raw: string = text(value);
  if (raw.length === 0) {
    return 0;
  }
  const parsed: number = Number.parseFloat(raw);
  return Number.isNaN(parsed) ? 0 : parsed;
}

/** Read a table column; Infoplus stores repeated group fields as parallel arrays. */
function stringArray(data: Record<string, Object>, key: string): string[] {
  const value: Object | undefined = data[key];
  if (!Array.isArray(value)) {
    return [];
  }
  const result: string[] = [];
  for (const item of value as Object[]) {
    result.push(text(item));
  }
  return result;
}

interface StaticStringScan {
  kind: number;
  value: string;
}

const SHELL_EMPTY_MESSAGE: string = '成绩单页面内容为空白';
const SHELL_REJECTED_MESSAGE: string = '成绩单明确业务拒绝或暂不能发起';
const SHELL_DRAFT_MESSAGE: string = '成绩单已有未完成或草稿申请';
const SHELL_NO_CSRF_MESSAGE: string = '成绩单页面缺少校验信息';
const SHELL_NO_STEP_MESSAGE: string = '成绩单页面缺少步骤信息';

function attributeValue(tag: string, name: string): string | null {
  const pattern: RegExp = new RegExp(
    `(?:^|[\\s<])${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, 'i');
  const match: RegExpExecArray | null = pattern.exec(tag);
  if (match === null) {
    return null;
  }
  if (match[1] !== undefined) {
    return match[1];
  }
  if (match[2] !== undefined) {
    return match[2];
  }
  return match[3] !== undefined ? match[3] : '';
}

function decodeBasicEntities(value: string): string {
  return value
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&nbsp;/gi, ' ')
    .replace(/&amp;/gi, '&');
}

function isPositiveStepText(value: string): boolean {
  return /^[1-9][0-9]*$/.test(value);
}

function readStepLiteral(source: string, start: number): string | null {
  let i: number = start;
  while (i < source.length && /\s/.test(source.charAt(i))) {
    i++;
  }
  if (i >= source.length) {
    return null;
  }
  const quote: string = source.charAt(i);
  let value: string = '';
  let end: number = i;
  if (quote === '"' || quote === "'") {
    let j: number = i + 1;
    while (j < source.length) {
      const ch: string = source.charAt(j);
      if (ch === '\\' || ch === '\n' || ch === '\r') {
        return null;
      }
      if (ch === quote) {
        break;
      }
      j++;
    }
    if (j >= source.length) {
      return null;
    }
    value = source.substring(i + 1, j);
    end = j + 1;
  } else {
    const match: RegExpExecArray | null = /^[0-9]+/.exec(source.substring(i));
    if (match === null) {
      return null;
    }
    value = match[0];
    end = i + value.length;
    if (end < source.length && /[A-Za-z0-9_$.]/.test(source.charAt(end))) {
      return null;
    }
  }
  let k: number = end;
  while (k < source.length && /\s/.test(source.charAt(k))) {
    k++;
  }
  if (k < source.length) {
    const next: string = source.charAt(k);
    if (next === '+' || next === '?' || next === '|' || next === '&' || next === '.') {
      return null;
    }
  }
  return isPositiveStepText(value) ? value : null;
}

function collectStepIds(html: string): string[] {
  const ids: string[] = [];
  const regex: RegExp =
    /(?:^|[^A-Za-z0-9_$.])(?:window\s*\.\s*)?(?:formStepId|stepId)\s*=\s*(?!=)/g;
  let match: RegExpExecArray | null = regex.exec(html);
  while (match !== null) {
    const start: number = match.index + match[0].length;
    const value: string | null = readStepLiteral(html, start);
    if (value !== null) {
      ids.push(value);
    }
    match = regex.exec(html);
  }
  return ids;
}

function collectUrlStepIds(url: string): string[] {
  if (url.length === 0) {
    return [];
  }
  let pathPart: string = url;
  const hashIndex: number = pathPart.indexOf('#');
  if (hashIndex >= 0) {
    pathPart = pathPart.substring(0, hashIndex);
  }
  const queryIndex: number = pathPart.indexOf('?');
  if (queryIndex >= 0) {
    pathPart = pathPart.substring(0, queryIndex);
  }
  const ids: string[] = [];
  const regex: RegExp = /(?:^|\/)infoplus\/form\/([0-9]+)\/render$/;
  const match: RegExpExecArray | null = regex.exec(pathPart);
  if (match !== null && isPositiveStepText(match[1])) {
    ids.push(match[1]);
  }
  return ids;
}

function collectCsrfTokens(html: string): string[] {
  const tokens: string[] = [];
  const metaRegex: RegExp = /<meta\b[^>]*>/gi;
  let meta: RegExpExecArray | null = metaRegex.exec(html);
  while (meta !== null) {
    const tag: string = meta[0];
    const itemprop: string | null = attributeValue(tag, 'itemprop');
    const name: string | null = attributeValue(tag, 'name');
    const isCsrf: boolean =
      (itemprop !== null && itemprop.trim().toLowerCase() === 'csrftoken') ||
      (name !== null && name.trim().toLowerCase() === 'csrftoken');
    if (isCsrf) {
      const content: string | null = attributeValue(tag, 'content');
      if (content !== null && content.length > 0) {
        tokens.push(content);
      }
    }
    meta = metaRegex.exec(html);
  }
  const inputRegex: RegExp = /<input\b[^>]*>/gi;
  let input: RegExpExecArray | null = inputRegex.exec(html);
  while (input !== null) {
    const tag: string = input[0];
    const type: string | null = attributeValue(tag, 'type');
    const name: string | null = attributeValue(tag, 'name');
    if (type !== null && type.trim().toLowerCase() === 'hidden' &&
      name !== null && name.trim().toLowerCase() === 'csrftoken') {
      const value: string | null = attributeValue(tag, 'value');
      if (value !== null && value.length > 0) {
        tokens.push(value);
      }
    }
    input = inputRegex.exec(html);
  }
  return tokens;
}

function consistentNonEmptyValue(values: string[]): string {
  let result: string = '';
  for (const value of values) {
    if (value.length === 0) {
      continue;
    }
    if (result.length === 0) {
      result = value;
    } else if (result !== value) {
      return '';
    }
  }
  return result;
}

function shellSearchText(html: string): string {
  return decodeBasicEntities(html.replace(/<[^>]*>/g, ' '))
    .replace(/\s+/g, ' ')
    .trim();
}

function hasDraftHint(textValue: string): boolean {
  const patterns: RegExp[] = [
    /(?:已有|存在|尚有|发现有|您有|你有|当前有|名下有|账号有|该账号有)[^。；;]{0,24}(?:未完成|草稿|待提交|未提交|进行中)/g,
    /(?:未完成|草稿|待提交|未提交)[^。；;]{0,24}(?:申请|表单|流程|办件|记录)/g,
    /(?:申请|表单|流程|办件)[^。；;]{0,16}(?:未完成|草稿|待提交|未提交)/g
  ];
  for (const pattern of patterns) {
    let match: RegExpExecArray | null = pattern.exec(textValue);
    while (match !== null) {
      const before: string = textValue.substring(Math.max(0, match.index - 8), match.index);
      if (!/(?:暂无|没有|不存在|并无|未有|无)/.test(before)) {
        return true;
      }
      match = pattern.exec(textValue);
    }
  }
  return false;
}

function hasRejectionHint(textValue: string): boolean {
  const patterns: RegExp[] = [
    /\b(?:ACCESS_DENIED|START_DENIED|START_PERMISSION_DENIED|START_ACCESS_DENIED|PROCESS_START_DENIED|FORM_START_DENIED|START_NOT_ALLOWED|PERMISSION_DENIED|USER_DENIED|ACCESS_FORBIDDEN|START_FORBIDDEN)\b/i,
    /(?:暂不能|暂不可|暂时不能|暂时不可|暂不|不能|不可|无法|不允许|禁止|无权|暂停|停止)(?:发起|申请|提交|办理)/,
    /(?:暂未开放|尚未开放|暂不开放)(?:申请|办理|受理)?|(?:未开放|未开始)(?:申请|办理|受理)/,
    /(?:申请|办理|受理)(?:时间)?(?:已过|已结束|已截止|已关闭|未开始|未开放|暂未开放|尚未开放|未到|尚未开始)/,
    /(?:申请|办理|受理)(?:入口|通道|系统|功能)?(?:已|暂)?(?:关闭|停用|暂停|结束|截止)/,
    /(?:不在|非)(?:申请|办理|受理)(?:时间|时段|期限)?/,
    /明确(?:的)?(?:业务)?拒绝/,
    /业务(?:明确)?拒绝/,
    /(?:申请|请求|办理)被拒绝/,
    /拒绝(?:发起|申请|提交|受理|办理)/,
    /(?:无|没有|不具备)(?:申请|办理)(?:资格|权限)?/,
    /(?:无权限|权限不足|无权)(?:发起|申请|提交|办理)/
  ];
  for (const pattern of patterns) {
    if (pattern.test(textValue)) {
      return true;
    }
  }
  return false;
}

function staticJsString(source: string, start: number): StaticStringScan {
  let i: number = start;
  while (i < source.length && /\s/.test(source.charAt(i))) {
    i++;
  }
  if (i >= source.length) {
    return { kind: 0, value: '' };
  }
  const quote: string = source.charAt(i);
  if (quote !== '"' && quote !== "'") {
    return { kind: 0, value: '' };
  }
  let j: number = i + 1;
  let value: string = '';
  while (j < source.length) {
    const ch: string = source.charAt(j);
    if (ch === '\\' || ch === '\n' || ch === '\r') {
      return { kind: 0, value: '' };
    }
    if (ch === quote) {
      break;
    }
    value += ch;
    j++;
  }
  if (j >= source.length) {
    return { kind: 0, value: '' };
  }
  let k: number = j + 1;
  while (k < source.length && /\s/.test(source.charAt(k))) {
    k++;
  }
  if (k < source.length) {
    const next: string = source.charAt(k);
    if (next === '+' || next === '?' || next === '|' || next === '&' ||
      next === '.' || next === ',' || next === '[') {
      return { kind: 2, value: '' };
    }
  }
  return { kind: 1, value: value };
}

function trustedRenderPath(raw: string): string {
  if (raw.length === 0 || /[\u0000-\u0020\u007f\\]/.test(raw)) {
    return '';
  }
  if (raw.startsWith('//')) {
    return '';
  }
  let path: string = '';
  if (raw.startsWith('/')) {
    path = raw;
  } else {
    const lower: string = raw.toLowerCase();
    const prefix: string = 'https://e.gdut.edu.cn';
    if (!lower.startsWith(prefix)) {
      return '';
    }
    const rest: string = raw.substring(prefix.length);
    if (!rest.startsWith('/')) {
      return '';
    }
    path = rest;
  }
  if (!/^\/infoplus\/form\/[1-9][0-9]*\/render$/.test(path)) {
    return '';
  }
  return path;
}

function trustedDynamicRenderUrl(raw: string): string {
  if (raw.length === 0 || raw.length > 512 ||
    /[\u0000-\u0020\u007f\\#]/.test(raw) || raw.startsWith('//')) {
    return '';
  }
  let url: string = '';
  if (raw.startsWith('https://e.gdut.edu.cn/')) {
    url = raw;
  } else if (raw.startsWith('/')) {
    url = `https://e.gdut.edu.cn${raw}`;
  } else {
    return '';
  }
  if (!/^https:\/\/e\.gdut\.edu\.cn\/infoplus\/form\/[1-9][0-9]*\/render(?:\?[^\s#\\]*)?$/.test(url)) {
    return '';
  }
  return url;
}

/** Parse the Infoplus form shell for step id and CSRF token. */
export class EgudutTranscriptParser {
  /** Parse the official /start loading page without executing its scripts. */
  static parseStartForm(html: string): TranscriptStartInfo | null {
    if (html.length === 0 || !html.includes('/infoplus/interface/start')) {
      return null;
    }
    let idc: string = '';
    let release: string = '';
    const inputRegex: RegExp = /<input\b[^>]*>/gi;
    let input: RegExpExecArray | null = inputRegex.exec(html);
    while (input !== null) {
      const tag: string = input[0];
      const type: string | null = attributeValue(tag, 'type');
      if (type !== null && type.trim().toLowerCase() === 'hidden') {
        const id: string | null = attributeValue(tag, 'id');
        const name: string | null = attributeValue(tag, 'name');
        const key: string = id !== null ? id.trim() : (name !== null ? name.trim() : '');
        if (key === 'idc') {
          const value: string | null = attributeValue(tag, 'value');
          idc = value === null ? '' : decodeBasicEntities(value).trim();
        } else if (key === 'release') {
          const value: string | null = attributeValue(tag, 'value');
          release = value === null ? '' : decodeBasicEntities(value).trim();
        }
      }
      input = inputRegex.exec(html);
    }
    const csrfToken: string = consistentNonEmptyValue(collectCsrfTokens(html));
    if (idc !== 'BKSZWCJD' || !/^[A-Za-z0-9_.-]{0,64}$/.test(release) || csrfToken.length === 0) {
      return null;
    }
    return { idc: idc, release: release, csrfToken: csrfToken };
  }

  static parseStartResult(raw: string): TranscriptStartResult {
    const result: TranscriptStartResult = {
      errno: -1,
      ecode: '',
      error: '',
      renderUrl: ''
    };
    let envelope: Record<string, Object>;
    try {
      const parsed: Object = JSON.parse(raw) as Object;
      if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
        return result;
      }
      envelope = parsed as Record<string, Object>;
    } catch (error) {
      return result;
    }
    if (typeof envelope['errno'] === 'number') {
      result.errno = envelope['errno'] as number;
    }
    result.ecode = text(envelope['ecode']);
    result.error = text(envelope['error']);
    if (Array.isArray(envelope['entities'])) {
      const entities: Object[] = envelope['entities'] as Object[];
      if (entities.length > 0 && typeof entities[0] === 'string') {
        result.renderUrl = trustedDynamicRenderUrl((entities[0] as string).trim());
      }
    }
    return result;
  }

  static parseFormInfo(html: string, url: string = ''): TranscriptFormInfo | null {
    const searchable: string = shellSearchText(html);
    if (hasRejectionHint(html) || hasRejectionHint(searchable) || hasDraftHint(searchable)) {
      return null;
    }
    const steps: string[] = collectStepIds(html);
    for (const urlStep of collectUrlStepIds(url)) {
      steps.push(urlStep);
    }
    const stepId: string = consistentNonEmptyValue(steps);
    const csrfToken: string = consistentNonEmptyValue(collectCsrfTokens(html));
    if (stepId.length === 0 || csrfToken.length === 0) {
      return null;
    }
    return { stepId: stepId, csrfToken: csrfToken, renderUrl: url };
  }

  /** Classify a non-form Infoplus shell without echoing any page content. */
  static shellProblem(html: string): string {
    if (html.trim().length === 0) {
      return SHELL_EMPTY_MESSAGE;
    }
    const searchable: string = shellSearchText(html);
    if (hasRejectionHint(html) || hasRejectionHint(searchable)) {
      return SHELL_REJECTED_MESSAGE;
    }
    if (hasDraftHint(searchable)) {
      return SHELL_DRAFT_MESSAGE;
    }
    if (EgudutTranscriptParser.parseFormInfo(html) !== null) {
      return '';
    }
    const csrfToken: string = consistentNonEmptyValue(collectCsrfTokens(html));
    if (csrfToken.length === 0) {
      return SHELL_NO_CSRF_MESSAGE;
    }
    const stepId: string = consistentNonEmptyValue(collectStepIds(html));
    if (stepId.length === 0) {
      return SHELL_NO_STEP_MESSAGE;
    }
    return '';
  }

  /** Extract only an explicit static render redirect path; never execute scripts. */
  static staticRenderPath(html: string): string {
    if (html.length === 0) {
      return '';
    }
    const searchable: string = shellSearchText(html);
    if (hasRejectionHint(html) || hasRejectionHint(searchable) || hasDraftHint(searchable)) {
      return '';
    }
    const targets: string[] = [];
    const metaRegex: RegExp = /<meta\b[^>]*>/gi;
    let meta: RegExpExecArray | null = metaRegex.exec(html);
    while (meta !== null) {
      const tag: string = meta[0];
      const equiv: string | null = attributeValue(tag, 'http-equiv');
      if (equiv !== null && equiv.trim().toLowerCase() === 'refresh') {
        const content: string | null = attributeValue(tag, 'content');
        if (content !== null) {
          const decoded: string = decodeBasicEntities(content);
          const urlMatch: RegExpExecArray | null =
            /(?:^|;)\s*url\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s;]*))/i.exec(decoded);
          if (urlMatch !== null) {
            const target: string = urlMatch[1] !== undefined
              ? urlMatch[1]
              : (urlMatch[2] !== undefined ? urlMatch[2] : urlMatch[3]);
            targets.push(target.trim());
          }
        }
      }
      meta = metaRegex.exec(html);
    }
    const assignRegex: RegExp =
      /(^|[^A-Za-z0-9_$.])(?:(?:window|document|top|self|parent)\s*\.\s*)?location(?:\s*\.\s*href)?\s*=\s*(?!=)/g;
    let assign: RegExpExecArray | null = assignRegex.exec(html);
    while (assign !== null) {
      const start: number = assign.index + assign[0].length;
      const scan: StaticStringScan = staticJsString(html, start);
      if (scan.kind === 1) {
        targets.push(scan.value);
      } else if (scan.kind === 2) {
        targets.push('');
      }
      assign = assignRegex.exec(html);
    }
    const callRegex: RegExp =
      /(^|[^A-Za-z0-9_$.])(?:(?:window|document|top|self|parent)\s*\.\s*)?location\s*\.\s*(?:replace|assign)\s*\(\s*/g;
    let call: RegExpExecArray | null = callRegex.exec(html);
    while (call !== null) {
      const start: number = call.index + call[0].length;
      const scan: StaticStringScan = staticJsString(html, start);
      if (scan.kind === 1) {
        targets.push(scan.value);
      } else if (scan.kind === 2) {
        targets.push('');
      }
      call = callRegex.exec(html);
    }
    if (targets.length === 0) {
      return '';
    }
    let path: string = '';
    for (const target of targets) {
      const candidate: string = trustedRenderPath(target);
      if (candidate.length === 0) {
        return '';
      }
      if (path.length === 0) {
        path = candidate;
      } else if (path !== candidate) {
        return '';
      }
    }
    return path;
  }

  static isLoginPage(html: string): boolean {
    return html.includes('统一身份认证平台') || html.includes('pwdEncryptSalt') ||
      html.includes('使用统一认证中心登录');
  }

  /** Portal labels such as `2026秋季` / `2026春季` map to jxfw term codes. */
  static normalizeTerm(label: string): string {
    const trimmed: string = label.trim();
    if (/^\d{6}$/.test(trimmed)) {
      return trimmed;
    }
    const compact: string = trimmed.replace(/\s+/g, '');
    const academic: RegExpExecArray | null =
      /^(\d{4})(?:-(\d{4}))?(?:学年)?(?:第)?([一二12])(?:学期)?$/.exec(compact);
    if (academic !== null) {
      return `${academic[1]}${academic[3] === '二' || academic[3] === '2' ? '02' : '01'}`;
    }
    const academicSeason: RegExpExecArray | null =
      /^(\d{4})-\d{4}年?(秋季|春季)(?:学期)?$/.exec(compact);
    if (academicSeason !== null) {
      return `${academicSeason[1]}${academicSeason[2] === '秋季' ? '01' : '02'}`;
    }
    const season: RegExpExecArray | null = /^(\d{4})年?(秋季|春季)(?:学期)?$/.exec(compact);
    if (season !== null) {
      const year: number = Number.parseInt(season[1], 10);
      return season[2] === '秋季' ? `${year}01` : `${year - 1}02`;
    }
    return trimmed;
  }

  private static parseData(data: Record<string, Object>): JxfwGrade[] {
    const terms: string[] = stringArray(data, 'fieldCJXXXQ');
    const codes: string[] = stringArray(data, 'fieldCJXXKCBH');
    const names: string[] = stringArray(data, 'fieldCJXXKCMC');
    const categories: string[] = stringArray(data, 'fieldCJXXKCXZ');
    const scores: string[] = stringArray(data, 'fieldCJXXCJ');
    const credits: string[] = stringArray(data, 'fieldCJXXXF');
    const gpas: string[] = stringArray(data, 'fieldCJXXCJJD');
    const scoreModes: string[] = stringArray(data, 'fieldCJXXCJFS');
    const examTypes: string[] = stringArray(data, 'fieldCJXXKSXZ');

    let count: number = names.length;
    const lengths: number[] = [terms.length, codes.length, categories.length, scores.length,
      credits.length, gpas.length, scoreModes.length, examTypes.length];
    for (const length of lengths) {
      if (length > count) {
        count = length;
      }
    }

    const grades: JxfwGrade[] = [];
    for (let i = 0; i < count; i++) {
      const name: string = names[i] ?? '';
      const code: string = codes[i] ?? '';
      const score: string = scores[i] ?? '';
      if (name.length === 0 && code.length === 0 && score.length === 0) {
        continue;
      }
      const examType: string = (examTypes[i] ?? '').length > 0
        ? (examTypes[i] ?? '') : (scoreModes[i] ?? '');
      grades.push({
        term: EgudutTranscriptParser.normalizeTerm(terms[i] ?? ''),
        code: code,
        name: name,
        credit: numberValue(credits[i]),
        score: score,
        gpa: numberValue(gpas[i]),
        category: categories[i] ?? '',
        studyMode: '',
        examType: examType,
        status: ''
      });
    }
    return grades;
  }

  static parseRender(raw: string): TranscriptRenderResult {
    const result: TranscriptRenderResult = {
      errno: -1,
      ecode: 'INVALID',
      error: '',
      csrfToken: '',
      grades: []
    };
    let envelope: TranscriptEnvelope;
    try {
      envelope = JSON.parse(raw) as TranscriptEnvelope;
    } catch (error) {
      result.error = '成绩单返回无法解析';
      return result;
    }
    if (envelope === null || typeof envelope !== 'object') {
      result.error = '成绩单返回无法解析';
      return result;
    }
    result.errno = typeof envelope.errno === 'number' ? envelope.errno : -1;
    result.ecode = text(envelope.ecode);
    result.error = text(envelope.error);
    const entities: Object[] | undefined = envelope.entities;
    if (Array.isArray(entities) && entities.length > 0) {
      const first: Object = entities[0];
      if (typeof first === 'string') {
        result.csrfToken = text(first);
      } else if (first !== null && typeof first === 'object') {
        const entity: TranscriptEntity = first as TranscriptEntity;
        if (entity.data !== undefined && entity.data !== null) {
          result.grades = EgudutTranscriptParser.parseData(entity.data);
        }
      }
    }
    return result;
  }
}
