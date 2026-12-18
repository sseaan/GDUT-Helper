import { JxfwError, JxfwErrorKind } from '../jxfw/JxfwModels';
import {
  EvalForm,
  EvalItem,
  EvalOption,
  EvalQuestion,
  EvalSaveOutcome,
  EvalSaveResult,
  EvaluationPageHints
} from './EvaluationModels';

interface StringRead {
  content: string;
  end: number;
}

interface QuestionEntry {
  record: Record<string, Object>;
  fallbackId: string;
}

export interface ParsedItemPage {
  items: EvalItem[];
  rawRowCount: number;
  total: number;
}

interface FormRawFields {
  wt: Object | null;
  wtxm: Object | null;
}

interface ParsedLiteralExpression {
  value: Object;
  end: number;
}

const EVALUATION_LIST_RAW_FIELDS: string[] = [
  'wjaplx', 'pdm', 'xnxqdm', 'pjdxlxdm', 'pjlxdm', 'pjdxdm', 'pjdxmc',
  'jxhjdm', 'pjdxbh', 'kcptdm', 'pjrs', 'wjdm', 'jxhjmc', 'isyxf',
  'smzdf', 'smzgf', 'yxfbl', 'yxfmc', 'isyjjy', 'yjjymc', 'wjlx', 'kcmc',
  'isdczbzl', 'rownum_'
];

export class EvaluationParser {
  private static asRecord(value: Object | null | undefined): Record<string, Object> | null {
    if (value === null || value === undefined || typeof value !== 'object' || Array.isArray(value)) {
      return null;
    }
    return value as Record<string, Object>;
  }

  private static rawText(value: Object | null | undefined): string {
    if (value === null || value === undefined) {
      return '';
    }
    if (typeof value === 'string') {
      return (value as string).trim();
    }
    if (typeof value === 'number' || typeof value === 'boolean') {
      return `${value}`;
    }
    return '';
  }

  /** Exact scalar text for identifiers: preserve string whitespace and digits. */
  private static scalarText(value: Object | null | undefined): string | null {
    if (value === null || value === undefined) {
      return null;
    }
    if (typeof value === 'string') {
      return value as string;
    }
    if (typeof value === 'number') {
      const numberValue: number = value as number;
      return Number.isFinite(numberValue) ? `${numberValue}` : null;
    }
    if (typeof value === 'boolean') {
      return `${value}`;
    }
    return null;
  }

  private static rawFieldsFromRow(record: Record<string, Object>): Record<string, string> {
    const fields: Record<string, string> = {};
    for (const key of Object.keys(record)) {
      if (EVALUATION_LIST_RAW_FIELDS.indexOf(key) < 0) {
        continue;
      }
      const value: Object | undefined = record[key];
      if (value === undefined) {
        continue;
      }
      if (value === null) {
        fields[key] = '';
        continue;
      }
      const valueType: string = typeof value;
      if (valueType === 'string') {
        fields[key] = value as string;
      } else if (valueType === 'number' || valueType === 'boolean') {
        fields[key] = `${value}`;
      }
    }
    return fields;
  }

  private static isUnsafeIntegerToken(token: string): boolean {
    let digits: string = token;
    if (digits.startsWith('-')) {
      digits = digits.substring(1);
    }
    if (digits.length < 16) {
      return false;
    }
    if (digits.length > 16) {
      return true;
    }
    return digits > '9007199254740991';
  }

  /** Quote unsafe JSON integer literals so large pdm values keep exact digits. */
  private static quoteUnsafeIntegersInJson(text: string): string {
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const ch: string = text.charAt(i);
      if (ch === '"') {
        const read: StringRead | null = EvaluationParser.readQuoted(text, i);
        if (read === null) {
          out += text.substring(i);
          break;
        }
        out += text.substring(i, read.end);
        i = read.end;
        continue;
      }
      if (ch === '-' || (ch >= '0' && ch <= '9')) {
        const start: number = i;
        if (ch === '-') {
          i++;
        }
        const digitsStart: number = i;
        while (i < text.length && text.charAt(i) >= '0' && text.charAt(i) <= '9') {
          i++;
        }
        if (i === digitsStart) {
          i = start + 1;
          out += text.substring(start, i);
          continue;
        }
        let isInteger: boolean = true;
        if (i < text.length) {
          const next: string = text.charAt(i);
          if (next === '.' || next === 'e' || next === 'E') {
            isInteger = false;
            i++;
            while (i < text.length && /[0-9eE+\-.]/.test(text.charAt(i))) {
              i++;
            }
          }
        }
        const token: string = text.substring(start, i);
        if (isInteger && EvaluationParser.isUnsafeIntegerToken(token)) {
          out += '"' + token + '"';
        } else {
          out += token;
        }
        continue;
      }
      out += ch;
      i++;
    }
    return out;
  }

  private static fieldValue(record: Record<string, Object>, keys: string[]): Object | null {
    for (const key of keys) {
      const value: Object | undefined = record[key];
      if (value !== undefined && value !== null) {
        return value;
      }
    }
    return null;
  }

  private static fieldText(record: Record<string, Object>, keys: string[]): string {
    for (const key of keys) {
      const value: Object | undefined = record[key];
      if (value !== undefined && value !== null) {
        const text: string = EvaluationParser.rawText(value);
        if (text.length > 0) {
          return text;
        }
      }
    }
    return '';
  }

  private static parseNumberValue(value: Object | null | undefined): number {
    if (value === null || value === undefined) {
      return Number.NaN;
    }
    if (typeof value === 'number') {
      return Number.isFinite(value as number) ? value as number : Number.NaN;
    }
    if (typeof value === 'string') {
      const text: string = (value as string).trim().replace(/%/g, '');
      if (text.length === 0) {
        return Number.NaN;
      }
      const parsed: number = Number.parseFloat(text);
      return Number.isNaN(parsed) ? Number.NaN : parsed;
    }
    return Number.NaN;
  }

  private static numberField(record: Record<string, Object>, keys: string[],
    fallback: number = 0): number {
    for (const key of keys) {
      const value: Object | undefined = record[key];
      if (value === undefined || value === null) {
        continue;
      }
      const parsed: number = EvaluationParser.parseNumberValue(value);
      if (!Number.isNaN(parsed)) {
        return parsed;
      }
    }
    return fallback;
  }

  private static optionalNumberField(record: Record<string, Object>, keys: string[]): number | undefined {
    for (const key of keys) {
      const value: Object | undefined = record[key];
      if (value === undefined || value === null) {
        continue;
      }
      const parsed: number = EvaluationParser.parseNumberValue(value);
      if (!Number.isNaN(parsed)) {
        return parsed;
      }
    }
    return undefined;
  }

  private static intField(record: Record<string, Object>, keys: string[],
    fallback: number = 0): number {
    const value: number = EvaluationParser.numberField(record, keys, fallback);
    if (!Number.isFinite(value)) {
      return fallback;
    }
    return Math.trunc(value);
  }

  private static parseBool(value: Object | null | undefined, fallback: boolean = false): boolean {
    if (value === null || value === undefined) {
      return fallback;
    }
    if (typeof value === 'boolean') {
      return value as boolean;
    }
    if (typeof value === 'number') {
      const numberValue: number = value as number;
      return numberValue !== 0 && !Number.isNaN(numberValue);
    }
    const text: string = `${value}`.trim().toLowerCase();
    if (['1', 'true', 'yes', 'y', '是', '有', '已评', '完成'].indexOf(text) >= 0) {
      return true;
    }
    if (['0', 'false', 'no', 'n', '否', '无', '未评', ''].indexOf(text) >= 0) {
      return false;
    }
    return fallback;
  }

  private static boolField(record: Record<string, Object>, keys: string[],
    fallback: boolean = false): boolean {
    const value: Object | null = EvaluationParser.fieldValue(record, keys);
    return EvaluationParser.parseBool(value, fallback);
  }

  private static decodeHtmlEntities(text: string): string {
    return text
      .replace(/&quot;/gi, '"')
      .replace(/&#34;/g, '"')
      .replace(/&#39;/g, "'")
      .replace(/&lt;/gi, '<')
      .replace(/&gt;/gi, '>')
      .replace(/&amp;/gi, '&');
  }

  private static parseJsonLoose(text: string,
    preserveLargeIntegers: boolean = false): Object | null {
    const trimmed: string = text.trim();
    if (trimmed.length === 0) {
      return null;
    }
    try {
      const source: string = preserveLargeIntegers
        ? EvaluationParser.quoteUnsafeIntegersInJson(trimmed) : trimmed;
      return JSON.parse(source) as Object;
    } catch (error) {
      return null;
    }
  }

  /** Tolerant literal parser for JS object/array text (single quotes, unquoted keys). */
  private static parseLooseJsLiteral(source: string,
    preserveLargeIntegers: boolean = false): Object | null {
    const trimmed: string = source.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) {
      return null;
    }
    let out: string = '';
    let i: number = 0;
    let prev: string = '';
    while (i < trimmed.length) {
      const ch: string = trimmed.charAt(i);
      if (ch === '"' || ch === "'" || ch === '`') {
        const read: StringRead | null = EvaluationParser.readQuoted(trimmed, i);
        if (read === null) {
          return null;
        }
        if (ch === '`' && read.content.includes('${')) {
          return null;
        }
        out += JSON.stringify(read.content);
        prev = 'v';
        i = read.end;
        continue;
      }
      if (/[A-Za-z_$]/.test(ch)) {
        let end: number = i + 1;
        while (end < trimmed.length && /[A-Za-z0-9_$]/.test(trimmed.charAt(end))) {
          end++;
        }
        const token: string = trimmed.substring(i, end);
        let k: number = end;
        while (k < trimmed.length && /\s/.test(trimmed.charAt(k))) {
          k++;
        }
        if (trimmed.charAt(k) === ':' && (prev === '{' || prev === ',')) {
          out += JSON.stringify(token);
        } else {
          out += token;
        }
        prev = 'v';
        i = end;
        continue;
      }
      if (ch === ',') {
        let k: number = i + 1;
        while (k < trimmed.length && /\s/.test(trimmed.charAt(k))) {
          k++;
        }
        const next: string = k < trimmed.length ? trimmed.charAt(k) : '';
        if (next === '}' || next === ']') {
          i++;
          continue;
        }
      }
      if (!/\s/.test(ch)) {
        prev = ch;
      }
      out += ch;
      i++;
    }
    const parsed: Object | null =
      EvaluationParser.parseJsonLoose(out, preserveLargeIntegers);
    if (parsed === null) {
      return null;
    }
    return parsed;
  }

  private static parseSerializedJson(text: string,
    preserveLargeIntegers: boolean = false): Object | null {
    let current: string = text.trim();
    for (let attempt = 0; attempt < 3; attempt++) {
      const direct: Object | null =
        EvaluationParser.parseJsonLoose(current, preserveLargeIntegers);
      if (direct !== null) {
        if (typeof direct === 'string') {
          current = (direct as string).trim();
          continue;
        }
        return direct;
      }
      const decoded: string = EvaluationParser.decodeHtmlEntities(current);
      const fromHtml: Object | null =
        EvaluationParser.parseJsonLoose(decoded, preserveLargeIntegers);
      if (fromHtml !== null) {
        if (typeof fromHtml === 'string') {
          current = (fromHtml as string).trim();
          continue;
        }
        return fromHtml;
      }
      const loose: Object | null =
        EvaluationParser.parseLooseJsLiteral(decoded, preserveLargeIntegers);
      if (loose !== null) {
        return loose;
      }
      return null;
    }
    return null;
  }

  private static decodeValue(value: Object | null,
    preserveLargeIntegers: boolean = false): Object | null {
    if (value === null || value === undefined) {
      return null;
    }
    if (typeof value === 'string') {
      return EvaluationParser.parseSerializedJson(value as string, preserveLargeIntegers);
    }
    if (typeof value === 'object') {
      return value;
    }
    return null;
  }

  /** Safe shape summary for diagnostics: never includes response values or personal data. */
  private static safeShape(raw: string): string {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return '空响应';
    }
    const lower: string = trimmed.toLowerCase();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      const parsed: Object | null = EvaluationParser.parseJsonLoose(trimmed);
      if (parsed !== null) {
        if (Array.isArray(parsed)) {
          return `JSON数组(长度${(parsed as Object[]).length})`;
        }
        const record: Record<string, Object> | null = EvaluationParser.asRecord(parsed);
        if (record !== null) {
          const keys: string[] = Object.keys(record).slice(0, 12).map((key: string) =>
            key.replace(/[^A-Za-z0-9_$-]/g, '?').substring(0, 40));
          return `JSON对象(字段:${keys.join(',') || '无'})`;
        }
      }
      return `JSON样式(长度${trimmed.length})`;
    }
    if (trimmed.startsWith('<')) {
      const isHtml: boolean = lower.includes('<html') || lower.includes('<!doctype') ||
        lower.includes('<body') || lower.includes('<script') || lower.includes('<div') ||
        lower.includes('<a ') || lower.includes('<form');
      return `${isHtml ? 'HTML页面' : 'HTML片段'}(长度${trimmed.length})`;
    }
    return `文本(长度${trimmed.length})`;
  }

  private static findRows(value: Object | null, depth: number,
    preserveLargeIntegers: boolean = false): Object[] | null {
    if (value === null || depth > 6) {
      return null;
    }
    const decoded: Object | null =
      EvaluationParser.decodeValue(value, preserveLargeIntegers);
    if (decoded === null) {
      return null;
    }
    if (Array.isArray(decoded)) {
      return decoded as Object[];
    }
    const record: Record<string, Object> | null = EvaluationParser.asRecord(decoded);
    if (record === null) {
      return null;
    }
    const rowKeys: string[] = ['rows', 'list', 'records', 'items', 'rowList', 'resultList',
      'dataList', 'content', 'teaList', 'teaDataList', 'dataRows', 'resultRows', 'rowsList'];
    for (const key of rowKeys) {
      const candidate: Object | undefined = record[key];
      if (candidate !== undefined && candidate !== null) {
        const found: Object[] | null =
          EvaluationParser.findRows(candidate, depth + 1, preserveLargeIntegers);
        if (found !== null) {
          return found;
        }
      }
    }
    const wrapperKeys: string[] = ['data', 'result', 'response', 'body', 'payload', 'page',
      'resultData', 'dataInfo'];
    for (const key of wrapperKeys) {
      const candidate: Object | undefined = record[key];
      if (candidate !== undefined && candidate !== null) {
        const found: Object[] | null =
          EvaluationParser.findRows(candidate, depth + 1, preserveLargeIntegers);
        if (found !== null) {
          return found;
        }
      }
    }
    for (const key of Object.keys(record)) {
      if (rowKeys.indexOf(key) >= 0 || wrapperKeys.indexOf(key) >= 0) {
        continue;
      }
      const nested: Object | null =
        EvaluationParser.decodeValue(record[key], preserveLargeIntegers);
      if (nested === null) {
        continue;
      }
      if (Array.isArray(nested)) {
        if ((nested as Object[]).length === 0) {
          const lowerKey: string = key.toLowerCase();
          if (lowerKey.includes('list') || lowerKey.includes('rows') ||
            lowerKey.includes('record') || lowerKey.includes('data')) {
            return nested as Object[];
          }
        }
        const first: Record<string, Object> | null =
          EvaluationParser.asRecord((nested as Object[])[0]);
        if (first !== null && EvaluationParser.fieldValue(first,
          ['pdm', 'wj_pdm', 'pdbm', 'kcmc', 'courseName']) !== null) {
          return nested as Object[];
        }
      } else {
        const found: Object[] | null =
          EvaluationParser.findRows(nested, depth + 1, preserveLargeIntegers);
        if (found !== null) {
          return found;
        }
      }
    }
    return null;
  }

  private static findTotal(value: Object | null, depth: number,
    preserveLargeIntegers: boolean = false): number {
    if (value === null || depth > 6) {
      return -1;
    }
    const decoded: Object | null =
      EvaluationParser.decodeValue(value, preserveLargeIntegers);
    const record: Record<string, Object> | null = EvaluationParser.asRecord(decoded);
    if (record === null) {
      return -1;
    }
    for (const key of ['total', 'totalCount', 'recordsTotal', 'totalNum', 'recordCount',
      'count', 'totalRows']) {
      const candidate: Object | undefined = record[key];
      if (candidate !== undefined && candidate !== null) {
        const parsed: number = EvaluationParser.parseNumberValue(candidate);
        if (!Number.isNaN(parsed) && parsed >= 0) {
          return Math.trunc(parsed);
        }
      }
    }
    for (const key of ['data', 'result', 'response', 'body', 'payload', 'page', 'rows',
      'list', 'records', 'items']) {
      const candidate: Object | undefined = record[key];
      if (candidate !== undefined && candidate !== null) {
        const found: number =
          EvaluationParser.findTotal(candidate, depth + 1, preserveLargeIntegers);
        if (found >= 0) {
          return found;
        }
      }
    }
    return -1;
  }

  private static parseListPayload(raw: string): Object | null {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return null;
    }
    const direct: Object | null = EvaluationParser.parseSerializedJson(trimmed, true);
    if (direct !== null) {
      return direct;
    }
    if (!trimmed.includes('<')) {
      return null;
    }
    const scriptRegex: RegExp = /<script\b[^>]*>([\s\S]*?)<\/script>/gi;
    let scriptCount: number = 0;
    let match: RegExpExecArray | null = scriptRegex.exec(trimmed);
    while (match !== null && scriptCount < 30) {
      scriptCount++;
      const content: string = match[1].trim();
      if (content.length > 0) {
        const parsedScript: Object | null =
          EvaluationParser.parseSerializedJson(content, true);
        if (parsedScript !== null &&
          EvaluationParser.findRows(parsedScript, 0, true) !== null) {
          return parsedScript;
        }
        for (const name of ['data', 'rows', 'list', 'records', 'items', 'result',
          'teaDataList', 'pageData']) {
          const assigned: Object | null =
            EvaluationParser.extractAssignedValue(content, name, true);
          if (assigned !== null && EvaluationParser.findRows(assigned, 0, true) !== null) {
            return assigned;
          }
        }
      }
      match = scriptRegex.exec(trimmed);
    }
    let attempts: number = 0;
    for (let i = 0; i < trimmed.length && attempts < 40; i++) {
      const ch: string = trimmed.charAt(i);
      if (ch !== '{' && ch !== '[') {
        continue;
      }
      attempts++;
      const balanced: string = EvaluationParser.readBalanced(trimmed, i);
      if (balanced.length === 0) {
        continue;
      }
      const candidate: Object | null = EvaluationParser.parseSerializedJson(
        ch + balanced + (ch === '[' ? ']' : '}'), true);
      if (candidate !== null && EvaluationParser.findRows(candidate, 0, true) !== null) {
        return candidate;
      }
      i += balanced.length + 1;
    }
    return null;
  }

  private static readQuoted(source: string, start: number): StringRead | null {
    const quote: string = source.charAt(start);
    if (quote !== '"' && quote !== "'" && quote !== '`') {
      return null;
    }
    let result: string = '';
    let i: number = start + 1;
    while (i < source.length) {
      const ch: string = source.charAt(i);
      if (ch === '\\') {
        i++;
        if (i >= source.length) {
          break;
        }
        const escaped: string = source.charAt(i);
        if (escaped === 'n') {
          result += '\n';
        } else if (escaped === 'r') {
          result += '\r';
        } else if (escaped === 't') {
          result += '\t';
        } else if (escaped === 'u' && i + 4 < source.length) {
          const hex: string = source.substring(i + 1, i + 5);
          const code: number = Number.parseInt(hex, 16);
          if (!Number.isNaN(code)) {
            result += String.fromCharCode(code);
            i += 5;
            continue;
          }
          result += 'u';
        } else {
          result += escaped;
        }
        i++;
        continue;
      }
      if (ch === quote) {
        return { content: result, end: i + 1 };
      }
      result += ch;
      i++;
    }
    return null;
  }

  private static readBalanced(source: string, openIndex: number): string {
    const openChar: string = source.charAt(openIndex);
    let closeChar: string = ')';
    if (openChar === '[') {
      closeChar = ']';
    } else if (openChar === '{') {
      closeChar = '}';
    }
    let depth: number = 0;
    let quote: string = '';
    for (let i = openIndex; i < source.length; i++) {
      const ch: string = source.charAt(i);
      if (quote.length > 0) {
        if (ch === '\\') {
          i++;
          continue;
        }
        if (ch === quote) {
          quote = '';
        }
        continue;
      }
      if (ch === '"' || ch === "'" || ch === '`') {
        quote = ch;
        continue;
      }
      if (ch === openChar) {
        depth++;
      } else if (ch === closeChar) {
        depth--;
        if (depth === 0) {
          return source.substring(openIndex + 1, i);
        }
      }
    }
    return '';
  }

  private static parseExpressionValue(source: string, start: number,
    preserveLargeIntegers: boolean = false): Object | null {
    let i: number = start;
    while (i < source.length && /\s/.test(source.charAt(i))) {
      i++;
    }
    if (i >= source.length) {
      return null;
    }
    const tail: string = source.substring(i);
    if (tail.startsWith('JSON.parse')) {
      const open: number = source.indexOf('(', i);
      if (open < 0) {
        return null;
      }
      const innerExpression: string = EvaluationParser.readBalanced(source, open).trim();
      if (innerExpression.length === 0) {
        return null;
      }
      if (innerExpression.startsWith('"') || innerExpression.startsWith("'")) {
        const read: StringRead | null = EvaluationParser.readQuoted(innerExpression, 0);
        if (read === null) {
          return null;
        }
        return EvaluationParser.parseSerializedJson(read.content, preserveLargeIntegers);
      }
      return EvaluationParser.parseSerializedJson(innerExpression, preserveLargeIntegers);
    }
    const first: string = source.charAt(i);
    if (first === '"' || first === "'" || first === '`') {
      const read: StringRead | null = EvaluationParser.readQuoted(source, i);
      if (read === null) {
        return null;
      }
      return EvaluationParser.parseSerializedJson(read.content, preserveLargeIntegers);
    }
    if (first === '[' || first === '{') {
      const balanced: string = EvaluationParser.readBalanced(source, i);
      if (balanced.length === 0) {
        return null;
      }
      return EvaluationParser.parseSerializedJson(source.charAt(i) + balanced +
        (first === '[' ? ']' : '}'), preserveLargeIntegers);
    }
    return null;
  }

  private static extractAssignedValue(source: string, name: string,
    preserveLargeIntegers: boolean = false): Object | null {
    const regex: RegExp = new RegExp(`(?:\\b(?:var|let|const)\\s+)?\\b${name}\\b\\s*=\\s*`, 'g');
    let found: Object | null = null;
    let match: RegExpExecArray | null = regex.exec(source);
    while (match !== null) {
      const value: Object | null = EvaluationParser.parseExpressionValue(
        source, regex.lastIndex, preserveLargeIntegers);
      if (value !== null) {
        found = value;
      }
      match = regex.exec(source);
    }
    return found;
  }

  static isLoginPage(text: string): boolean {
    if (text.includes('使用统一认证中心登录') || text.includes('请输入学号或工号')) {
      return true;
    }
    const lower: string = text.toLowerCase();
    if (lower.includes('pwdencryptsalt') || lower.includes('name="execution"') ||
      lower.includes('/authserver/login')) {
      return true;
    }
    if (text.includes('教学管理系统') || text.includes('xswjxx') ||
      (text.includes('wt') && text.includes('wtxm'))) {
      return false;
    }
    const head: string = text.trimStart();
    if (head.startsWith('<!DOCTYPE') || head.startsWith('<html')) {
      return text.includes('登录') || text.includes('统一认证');
    }
    return false;
  }

  private static parseItem(entry: Object, fallbackTerm: string): EvalItem | null {
    const record: Record<string, Object> | null = EvaluationParser.asRecord(entry);
    if (record === null) {
      return null;
    }
    const pdmValue: Object | null = EvaluationParser.fieldValue(record,
      ['pdm', 'wj_pdm', 'pdbm', 'id']);
    const pdmText: string | null = EvaluationParser.scalarText(pdmValue);
    const pdm: string = pdmText === null ? '' : pdmText;
    if (pdm.trim().length === 0) {
      return null;
    }
    const targetName: string = EvaluationParser.fieldText(record, ['targetName', 'pjdxmc']);
    const courseName: string = EvaluationParser.fieldText(record,
      ['courseName', 'kcmc', 'course_name', 'kc_name', 'wjmc', 'course']) || targetName;
    if (courseName.length === 0) {
      return null;
    }
    const teacherName: string = EvaluationParser.fieldText(record,
      ['teacherName', 'jsxm', 'teacher', 'skjs', 'teaxms', 'teaxm', 'pjdxmc']) || targetName;
    const term: string = EvaluationParser.fieldText(record,
      ['xnxqdm', 'term', 'xnxq', 'xqdm', 'semester']) || fallbackTerm;
    const evaluatedCount: number = Math.max(0, EvaluationParser.intField(record,
      ['evaluatedCount', 'ypcs', 'yjcs', 'ypsl'], 0));
    const evaluatedRaw: Object | null = EvaluationParser.fieldValue(record,
      ['evaluated', 'isEvaluated', 'sfyp', 'ypbz', 'pjzt']);
    let evaluated: boolean = evaluatedCount > 0;
    if (evaluatedCount <= 0 && evaluatedRaw !== null) {
      const evaluatedText: string = EvaluationParser.rawText(evaluatedRaw);
      if (evaluatedText.length > 0) {
        evaluated = EvaluationParser.parseBool(evaluatedRaw, false);
      }
    }
    const item: EvalItem = {
      pdm: pdm,
      wjdm: EvaluationParser.fieldText(record, ['wjdm', 'wj_dm', 'wjid', 'questionnaireId']),
      term: term,
      targetType: EvaluationParser.fieldText(record,
        ['targetType', 'pjdxlxdm', 'pjdxlx', 'mblx', 'target_type']),
      evalType: EvaluationParser.fieldText(record,
        ['evalType', 'pjlxdm', 'pjlx', 'eval_type']),
      targetId: EvaluationParser.fieldText(record, ['targetId', 'pjdxdm', 'target_id']),
      targetCode: EvaluationParser.fieldText(record, ['targetCode', 'pjdxbh', 'target_code']),
      targetName: targetName,
      teacherName: teacherName,
      coursePlatformId: EvaluationParser.fieldText(record,
        ['coursePlatformId', 'kcptdm', 'kcpt', 'course_platform_id']),
      courseName: courseName,
      linkCode: EvaluationParser.fieldText(record, ['linkCode', 'jxhjdm', 'link_code']),
      linkName: EvaluationParser.fieldText(record, ['linkName', 'jxhjmc', 'link_name']),
      scheduleType: EvaluationParser.fieldText(record, ['scheduleType', 'skfs', 'schedule_type']),
      requireImpression: EvaluationParser.boolField(record,
        ['requireImpression', 'isyxf', 'need_impression', 'is_impression'], false),
      minScoreForReason: EvaluationParser.optionalNumberField(record,
        ['smzdf', 'minScoreForReason', 'min_score_for_reason', 'pfsmMin', 'minScore']),
      maxScoreForReason: EvaluationParser.optionalNumberField(record,
        ['smzgf', 'maxScoreForReason', 'max_score_for_reason', 'pfsmMax', 'maxScore']),
      impressionRatio: EvaluationParser.numberField(record,
        ['impressionRatio', 'yxfbl', 'impression_ratio'], 0),
      impressionLabel: EvaluationParser.fieldText(record,
        ['impressionLabel', 'impression_label', 'yxfmc', 'yxmc']),
      hasComment: EvaluationParser.boolField(record,
        ['hasComment', 'isyjjy', 'need_comment', 'has_comment', 'sfpy'], false),
      commentLabel: EvaluationParser.fieldText(record,
        ['commentLabel', 'yjjymc', 'comment_label', 'pymc']),
      questionnaireType: EvaluationParser.fieldText(record,
        ['questionnaireType', 'wjlx', 'questionnaire_type']),
      surveyIndicator: EvaluationParser.fieldText(record,
        ['surveyIndicator', 'wjzb', 'survey_indicator', 'isdczbzl']),
      evaluatedCount: evaluatedCount,
      evaluated: evaluated,
      rawFields: EvaluationParser.rawFieldsFromRow(record)
    };
    return item;
  }

  private static envelopeRecordFailed(record: Record<string, Object>,
    rowsEmpty: boolean): boolean {
    const successValue: Object | null = EvaluationParser.fieldValue(record,
      ['success', 'ok', 'succeeded']);
    if (successValue !== null) {
      const successText: string = EvaluationParser.rawText(successValue).toLowerCase();
      if (['false', '0', 'no', 'fail', 'failed', '失败', 'error'].indexOf(successText) >= 0) {
        return true;
      }
    }
    const errorValue: Object | null = EvaluationParser.fieldValue(record,
      ['error', 'errmsg', 'err_msg', 'exception']);
    if (errorValue !== null) {
      const errorText: string = EvaluationParser.rawText(errorValue).toLowerCase();
      if (errorText.length > 0 &&
        ['0', 'false', 'none', 'null', 'ok', 'success', 'succeed', 'succeeded'].indexOf(errorText) < 0) {
        return true;
      }
    }
    if (rowsEmpty) {
      const messageValue: Object | null = EvaluationParser.fieldValue(record,
        ['message', 'msg', 'info', 'returnMsg', 'returnmsg']);
      const messageText: string = EvaluationParser.rawText(messageValue);
      if (messageText.includes('失败') || messageText.includes('错误') ||
        messageText.includes('异常') || messageText.includes('无效') ||
        messageText.includes('未登录') || messageText.includes('过期') ||
        messageText.toLowerCase().includes('error') ||
        messageText.toLowerCase().includes('fail') ||
        messageText.toLowerCase().includes('exception')) {
        return true;
      }
      const codeValue: Object | null = EvaluationParser.fieldValue(record,
        ['errcode', 'errno', 'code', 'status']);
      if (codeValue !== null) {
        const codeText: string = EvaluationParser.rawText(codeValue).toLowerCase();
        if (['0', '1', '200', 'true', 'success', 'ok', ''].indexOf(codeText) < 0) {
          return true;
        }
      }
    }
    for (const key of ['data', 'result', 'response', 'body', 'payload', 'page']) {
      const nested: Object | null = EvaluationParser.decodeValue(record[key]);
      const nestedRecord: Record<string, Object> | null =
        EvaluationParser.asRecord(nested);
      if (nestedRecord !== null &&
        EvaluationParser.envelopeRecordFailed(nestedRecord, rowsEmpty)) {
        return true;
      }
    }
    return false;
  }

  private static isFailureEnvelope(parsed: Object | null, rowsEmpty: boolean): boolean {
    const record: Record<string, Object> | null = EvaluationParser.asRecord(parsed);
    if (record === null) {
      return false;
    }
    return EvaluationParser.envelopeRecordFailed(record, rowsEmpty);
  }

  private static stripJsComments(source: string): string {
    let out: string = '';
    let i: number = 0;
    let quote: string = '';
    while (i < source.length) {
      const ch: string = source.charAt(i);
      if (quote.length > 0) {
        out += ch;
        if (ch === '\\') {
          if (i + 1 < source.length) {
            out += source.charAt(i + 1);
            i += 2;
            continue;
          }
        } else if (ch === quote) {
          quote = '';
        }
        i++;
        continue;
      }
      if (ch === '"' || ch === "'" || ch === '`') {
        quote = ch;
        out += ch;
        i++;
        continue;
      }
      if (ch === '/' && i + 1 < source.length) {
        const next: string = source.charAt(i + 1);
        if (next === '/') {
          i += 2;
          while (i < source.length && source.charAt(i) !== '\n' && source.charAt(i) !== '\r') {
            i++;
          }
          continue;
        }
        if (next === '*') {
          i += 2;
          while (i < source.length) {
            if (source.charAt(i) === '*' && i + 1 < source.length &&
              source.charAt(i + 1) === '/') {
              i += 2;
              break;
            }
            if (source.charAt(i) === '\n') {
              out += '\n';
            }
            i++;
          }
          out += ' ';
          continue;
        }
      }
      out += ch;
      i++;
    }
    return out;
  }

  private static scriptContents(raw: string): string {
    const scriptRegex: RegExp = /<script\b[^>]*>([\s\S]*?)<\/script>/gi;
    let combined: string = '';
    let count: number = 0;
    let match: RegExpExecArray | null = scriptRegex.exec(raw);
    if (match === null) {
      return raw;
    }
    while (match !== null && count < 30) {
      combined += match[1] + '\n';
      count++;
      match = scriptRegex.exec(raw);
    }
    return combined;
  }

  private static findFinishedAssignments(code: string): number[] {
    const positions: number[] = [];
    let i: number = 0;
    while (i < code.length) {
      const ch: string = code.charAt(i);
      if (ch === '"' || ch === "'" || ch === '`') {
        const read: StringRead | null = EvaluationParser.readQuoted(code, i);
        if (read === null) {
          break;
        }
        i = read.end;
        continue;
      }
      if (/[A-Za-z_$]/.test(ch)) {
        let end: number = i + 1;
        while (end < code.length && /[A-Za-z0-9_$]/.test(code.charAt(end))) {
          end++;
        }
        if (code.substring(i, end) === 'finished') {
          const before: string = i > 0 ? code.charAt(i - 1) : '';
          if (before !== '.') {
            let cursor: number = end;
            while (cursor < code.length && /\s/.test(code.charAt(cursor))) {
              cursor++;
            }
            if (cursor < code.length && code.charAt(cursor) === '=' &&
              code.charAt(cursor + 1) !== '=') {
              positions.push(cursor + 1);
              i = cursor + 1;
              continue;
            }
          }
        }
        i = end;
        continue;
      }
      i++;
    }
    return positions;
  }

  private static parseFinishedExpression(source: string, start: number): ParsedLiteralExpression | null {
    let i: number = start;
    while (i < source.length && /\s/.test(source.charAt(i))) {
      i++;
    }
    if (i >= source.length) {
      return null;
    }
    let parsed: Object | null = null;
    let end: number = -1;
    if (source.substring(i, i + 10) === 'JSON.parse') {
      let cursor: number = i + 10;
      while (cursor < source.length && /\s/.test(source.charAt(cursor))) {
        cursor++;
      }
      if (cursor >= source.length || source.charAt(cursor) !== '(') {
        return null;
      }
      const rawInner: string = EvaluationParser.readBalanced(source, cursor);
      const innerExpression: string = rawInner.trim();
      if (innerExpression.length === 0 ||
        cursor + 1 + rawInner.length >= source.length ||
        source.charAt(cursor + 1 + rawInner.length) !== ')') {
        return null;
      }
      const read: StringRead | null = EvaluationParser.readQuoted(innerExpression, 0);
      if (read === null || innerExpression.substring(read.end).trim().length > 0) {
        return null;
      }
      parsed = EvaluationParser.parseSerializedJson(read.content, true);
      end = cursor + 2 + rawInner.length;
    } else if (source.charAt(i) === '[') {
      const inner: string = EvaluationParser.readBalanced(source, i);
      if (i + 1 + inner.length >= source.length ||
        source.charAt(i + 1 + inner.length) !== ']') {
        return null;
      }
      end = i + 2 + inner.length;
      parsed = EvaluationParser.parseSerializedJson(source.substring(i, end), true);
    } else {
      return null;
    }
    if (parsed === null || !Array.isArray(parsed)) {
      return null;
    }
    let trailing: number = end;
    while (trailing < source.length &&
      (source.charAt(trailing) === ' ' || source.charAt(trailing) === '\t')) {
      trailing++;
    }
    if (trailing < source.length) {
      const next: string = source.charAt(trailing);
      if (next === ';') {
        end = trailing + 1;
      } else if (next !== '\n' && next !== '\r' && next !== '}') {
        return null;
      }
    }
    return { value: parsed, end: end };
  }

  private static finishedPdmsFromValue(value: Object | null): string[] | null {
    if (value === null || !Array.isArray(value)) {
      return null;
    }
    const entries: Object[] = value as Object[];
    const result: string[] = [];
    for (const entry of entries) {
      const record: Record<string, Object> | null = EvaluationParser.asRecord(entry);
      if (record === null) {
        return null;
      }
      const pdmValue: Object | undefined = record['pdm'];
      const pdm: string | null = EvaluationParser.scalarText(pdmValue);
      if (pdm === null || pdm.trim().length === 0) {
        return null;
      }
      result.push(pdm);
    }
    return result;
  }

  private static finishedParseError(raw: string): JxfwError {
    return new JxfwError(
      `评教已完成名单解析失败（${EvaluationParser.safeShape(raw)}；请提供脱敏页面样例以便核对字段）`,
      JxfwErrorKind.PROTOCOL);
  }

  /** Parse active `var finished` pdm list without evaluating page scripts. */
  static parseFinishedPdms(raw: string): string[] {
    if (raw.trim().length === 0) {
      throw EvaluationParser.finishedParseError(raw);
    }
    const code: string = EvaluationParser.stripJsComments(
      EvaluationParser.scriptContents(raw));
    const positions: number[] = EvaluationParser.findFinishedAssignments(code);
    if (positions.length === 0) {
      throw EvaluationParser.finishedParseError(raw);
    }
    const parsed: ParsedLiteralExpression | null =
      EvaluationParser.parseFinishedExpression(code, positions[positions.length - 1]);
    if (parsed === null) {
      throw EvaluationParser.finishedParseError(raw);
    }
    const pdms: string[] | null = EvaluationParser.finishedPdmsFromValue(parsed.value);
    if (pdms === null) {
      throw EvaluationParser.finishedParseError(raw);
    }
    return pdms;
  }

  static parseFinished(raw: string): string[] {
    return EvaluationParser.parseFinishedPdms(raw);
  }

  static parseItemPage(raw: string, fallbackTerm: string = ''): ParsedItemPage {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      throw new JxfwError('评教名单响应为空；请提供脱敏响应样例以便核对字段',
        JxfwErrorKind.PROTOCOL);
    }
    const parsed: Object | null = EvaluationParser.parseListPayload(trimmed);
    if (parsed === null) {
      throw new JxfwError(
        `评教名单数据解析失败（${EvaluationParser.safeShape(raw)}；请提供脱敏响应样例以便核对字段）`,
        JxfwErrorKind.PROTOCOL);
    }
    const rows: Object[] | null = EvaluationParser.findRows(parsed, 0, true);
    if (rows === null) {
      throw new JxfwError(
        `评教名单数据格式异常（${EvaluationParser.safeShape(raw)}；请提供脱敏响应样例以便核对字段）`,
        JxfwErrorKind.PROTOCOL);
    }
    if (EvaluationParser.isFailureEnvelope(parsed, rows.length === 0)) {
      throw new JxfwError(
        `评教名单返回失败响应（${EvaluationParser.safeShape(raw)}；请提供脱敏响应样例以便核对字段）`,
        JxfwErrorKind.PROTOCOL);
    }
    const items: EvalItem[] = [];
    const seen: string[] = [];
    for (const entry of rows) {
      const item: EvalItem | null = EvaluationParser.parseItem(entry, fallbackTerm);
      if (item === null || seen.indexOf(item.pdm) >= 0) {
        continue;
      }
      seen.push(item.pdm);
      items.push(item);
    }
    if (rows.length > 0 && items.length === 0) {
      throw new JxfwError(
        `评教名单非空但全部无法识别（${EvaluationParser.safeShape(raw)}；请提供脱敏响应样例以便核对字段）`,
        JxfwErrorKind.PROTOCOL);
    }
    return {
      items: items,
      rawRowCount: rows.length,
      total: EvaluationParser.findTotal(parsed, 0, true)
    };
  }

  static parseItems(raw: string, fallbackTerm: string = ''): EvalItem[] {
    return EvaluationParser.parseItemPage(raw, fallbackTerm).items;
  }

  private static optionFromRecord(record: Record<string, Object>, fallbackQuestionId: string,
    index: number): EvalOption | null {
    const id: string = EvaluationParser.fieldText(record,
      ['id', 'wtxmid', 'wtxm_id', 'optionId', 'option_id', 'xmdm', 'xm_id', 'code', 'bh']);
    if (id.length === 0) {
      return null;
    }
    const questionId: string = EvaluationParser.fieldText(record,
      ['questionId', 'question_id', 'wtid', 'wt_id', 'wtdm', 'wtbh', 'qid', 'wt']) || fallbackQuestionId;
    const label: string = EvaluationParser.fieldText(record,
      ['label', 'wtxmmc', 'xmmc', 'name', 'mc', 'content', 'text', 'wtxm']) || id;
    const order: number = EvaluationParser.intField(record,
      ['order', 'px', 'xh', 'sort', 'seq', 'orderNo'], index + 1);
    const ratio: number = EvaluationParser.numberField(record,
      ['ratio', 'fzbl', 'bfb', 'percent', 'score', 'fz'], 0);
    return {
      id: id,
      questionId: questionId,
      order: order,
      label: label,
      ratio: ratio
    };
  }

  private static isOptionRecord(record: Record<string, Object>): boolean {
    if (EvaluationParser.fieldValue(record,
      ['id', 'wtxmid', 'wtxm_id', 'optionId', 'option_id', 'xmdm', 'xm_id', 'code', 'bh']) === null) {
      return false;
    }
    const nestedKeys: string[] = ['rows', 'list', 'items', 'options', 'optionlist',
      'records', 'data', 'wtxm', 'wtxms'];
    for (const key of Object.keys(record)) {
      if (nestedKeys.indexOf(key.toLowerCase()) >= 0 &&
        record[key] !== null && record[key] !== undefined &&
        typeof record[key] === 'object') {
        return false;
      }
    }
    return true;
  }

  private static optionEntries(value: Object | null, fallbackQuestionId: string,
    depth: number = 0): EvalOption[] {
    if (value === null || depth > 6) {
      return [];
    }
    const decoded: Object | null = EvaluationParser.decodeValue(value);
    if (decoded === null) {
      return [];
    }
    const result: EvalOption[] = [];
    if (Array.isArray(decoded)) {
      const array: Object[] = decoded as Object[];
      for (let i = 0; i < array.length; i++) {
        const record: Record<string, Object> | null =
          EvaluationParser.asRecord(EvaluationParser.decodeValue(array[i]));
        if (record !== null) {
          const option: EvalOption | null =
            EvaluationParser.optionFromRecord(record, fallbackQuestionId, i);
          if (option !== null) {
            result.push(option);
          }
        }
      }
      return result;
    }
    const record: Record<string, Object> | null = EvaluationParser.asRecord(decoded);
    if (record === null) {
      return [];
    }
    if (EvaluationParser.isOptionRecord(record)) {
      const option: EvalOption | null =
        EvaluationParser.optionFromRecord(record, fallbackQuestionId, 0);
      if (option !== null) {
        result.push(option);
      }
      return result;
    }
    const wrapperKeys: string[] = ['rows', 'list', 'items', 'options', 'optionlist',
      'records', 'data', 'wtxm', 'wtxms'];
    let mapIndex: number = 0;
    for (const key of Object.keys(record)) {
      const nested: Object | null = EvaluationParser.decodeValue(record[key]);
      if (nested === null) {
        continue;
      }
      const lowerKey: string = key.toLowerCase();
      if (wrapperKeys.indexOf(lowerKey) >= 0) {
        const options: EvalOption[] = EvaluationParser.optionEntries(
          nested, fallbackQuestionId, depth + 1);
        for (const option of options) {
          result.push(option);
        }
        mapIndex++;
        continue;
      }
      if (Array.isArray(nested)) {
        const options: EvalOption[] = EvaluationParser.optionEntries(nested, key, depth + 1);
        for (const option of options) {
          result.push(option);
        }
      } else {
        const nestedRecord: Record<string, Object> | null =
          EvaluationParser.asRecord(nested);
        if (nestedRecord !== null) {
          if (EvaluationParser.isOptionRecord(nestedRecord)) {
            const option: EvalOption | null =
              EvaluationParser.optionFromRecord(nestedRecord, key, mapIndex);
            if (option !== null) {
              result.push(option);
            }
          } else {
            const options: EvalOption[] =
              EvaluationParser.optionEntries(nestedRecord, key, depth + 1);
            for (const option of options) {
              result.push(option);
            }
          }
        }
      }
      mapIndex++;
    }
    return result;
  }

  private static looksLikeQuestionRecord(record: Record<string, Object>): boolean {
    return EvaluationParser.fieldValue(record,
      ['wtnr', 'wtmc', 'wt_title', 'question', 'tm', 'title', 'wtid', 'wt_id', 'wtdm',
        'questionId', 'question_id', 'tm_id']) !== null;
  }

  private static questionEntries(value: Object | null, depth: number = 0): QuestionEntry[] | null {
    if (value === null || depth > 6) {
      return null;
    }
    const decoded: Object | null = EvaluationParser.decodeValue(value);
    if (decoded === null) {
      return null;
    }
    const entries: QuestionEntry[] = [];
    if (Array.isArray(decoded)) {
      const array: Object[] = decoded as Object[];
      for (const item of array) {
        const record: Record<string, Object> | null =
          EvaluationParser.asRecord(EvaluationParser.decodeValue(item));
        if (record !== null) {
          entries.push({ record: record, fallbackId: '' });
        }
      }
      return entries;
    }
    const record: Record<string, Object> | null = EvaluationParser.asRecord(decoded);
    if (record === null) {
      return null;
    }
    for (const key of ['rows', 'list', 'items', 'questions', 'wtList', 'wtlist', 'wts',
      'questionList', 'data', 'result']) {
      const valueAtKey: Object | undefined = record[key];
      if (valueAtKey !== undefined && valueAtKey !== null) {
        const nested: Object | null = EvaluationParser.decodeValue(valueAtKey);
        if (nested !== null) {
          const sub: QuestionEntry[] | null =
            EvaluationParser.questionEntries(nested, depth + 1);
          if (sub !== null && (sub.length > 0 || Array.isArray(nested))) {
            return sub;
          }
        }
      }
    }
    if (EvaluationParser.looksLikeQuestionRecord(record)) {
      entries.push({ record: record, fallbackId: '' });
      return entries;
    }
    for (const key of Object.keys(record)) {
      const nested: Object | null = EvaluationParser.decodeValue(record[key]);
      if (nested === null) {
        continue;
      }
      if (Array.isArray(nested)) {
        const sub: QuestionEntry[] | null =
          EvaluationParser.questionEntries(nested, depth + 1);
        if (sub !== null) {
          for (const entry of sub) {
            if (entry.fallbackId.length === 0) {
              entry.fallbackId = key;
            }
            entries.push(entry);
          }
        }
      } else {
        const nestedRecord: Record<string, Object> | null =
          EvaluationParser.asRecord(nested);
        if (nestedRecord !== null) {
          if (EvaluationParser.looksLikeQuestionRecord(nestedRecord)) {
            entries.push({ record: nestedRecord, fallbackId: key });
          } else {
            const sub: QuestionEntry[] | null =
              EvaluationParser.questionEntries(nestedRecord, depth + 1);
            if (sub !== null) {
              for (const entry of sub) {
                if (entry.fallbackId.length === 0) {
                  entry.fallbackId = key;
                }
                entries.push(entry);
              }
            }
          }
        }
      }
    }
    return entries;
  }

  private static dedupeOptions(options: EvalOption[]): EvalOption[] {
    const result: EvalOption[] = [];
    const seen: string[] = [];
    for (const option of options) {
      if (seen.indexOf(option.id) >= 0) {
        continue;
      }
      seen.push(option.id);
      result.push(option);
    }
    result.sort((a: EvalOption, b: EvalOption) => {
      if (a.order !== b.order) {
        return a.order - b.order;
      }
      return 0;
    });
    return result;
  }

  private static parseQuestion(entry: QuestionEntry, index: number,
    topOptions: EvalOption[]): EvalQuestion {
    const record: Record<string, Object> = entry.record;
    let id: string = EvaluationParser.fieldText(record,
      ['id', 'wtid', 'wt_id', 'questionId', 'question_id', 'tm_id', 'wtdm', 'code', 'bh']);
    if (id.length === 0) {
      id = entry.fallbackId;
    }
    if (id.length === 0) {
      id = `q${index + 1}`;
    }
    let code: string = EvaluationParser.fieldText(record,
      ['wtdm', 'wtbh', 'bh', 'number', 'code', 'wtid', 'id']);
    if (code.length === 0) {
      code = id;
    }
    let number: number = EvaluationParser.intField(record,
      ['number', 'wtbh', 'xh', 'px', 'order', 'sort', 'seq'], 0);
    if (number <= 0) {
      const numericCode: number = Number.parseInt(code, 10);
      number = Number.isNaN(numericCode) || numericCode <= 0 ? index + 1 : numericCode;
    }
    const fallbackTitle: string = `第 ${number} 题`;
    const title: string = EvaluationParser.fieldText(record,
      ['title', 'wtnr', 'wtmc', 'wt_title', 'content', 'name', 'question', 'tm', 'text', 'wt']) ||
      fallbackTitle;
    const type: string = EvaluationParser.fieldText(record,
      ['type', 'wtlx', 'questionType', 'question_type', 'lx', 'xmlx']);
    const weight: number = EvaluationParser.numberField(record,
      ['weight', 'fz', 'qz', 'score', 'weightValue'], 0);
    const nestedRaw: Object | null = EvaluationParser.fieldValue(record,
      ['options', 'wtxm', 'items', 'xms', 'wtxmlist', 'optionList']);
    const options: EvalOption[] = EvaluationParser.optionEntries(nestedRaw, id);
    for (const option of topOptions) {
      if (option.questionId === id || option.questionId === code ||
        option.questionId === record['wtdm']) {
        options.push(option);
      }
    }
    return {
      id: id,
      number: number,
      title: title,
      type: type,
      weight: weight,
      options: EvaluationParser.dedupeOptions(options),
      code: code
    };
  }

  private static deepField(value: Object | null, keys: string[],
    depth: number = 0): Object | null {
    if (value === null || depth > 6) {
      return null;
    }
    const decoded: Object | null = EvaluationParser.decodeValue(value);
    if (decoded === null) {
      return null;
    }
    const record: Record<string, Object> | null = EvaluationParser.asRecord(decoded);
    if (record === null) {
      return null;
    }
    for (const key of Object.keys(record)) {
      const lowerKey: string = key.toLowerCase();
      for (const wanted of keys) {
        if (lowerKey === wanted.toLowerCase()) {
          const candidate: Object | undefined = record[key];
          if (candidate !== undefined && candidate !== null) {
            return candidate;
          }
        }
      }
    }
    for (const key of Object.keys(record)) {
      const nested: Object | null = EvaluationParser.decodeValue(record[key]);
      if (nested === null || typeof nested !== 'object') {
        continue;
      }
      const found: Object | null = EvaluationParser.deepField(nested, keys, depth + 1);
      if (found !== null) {
        return found;
      }
    }
    return null;
  }

  private static rawFieldsFromValue(value: Object | null): FormRawFields {
    if (value === null) {
      return { wt: null, wtxm: null };
    }
    if (Array.isArray(value)) {
      return { wt: value, wtxm: null };
    }
    const wtValue: Object | null = EvaluationParser.deepField(value,
      ['wt', 'wtList', 'wtlist', 'wts', 'questions', 'questionList', 'subjectList',
        'subjects', 'questionnaire', 'timu'], 0);
    let wtxmValue: Object | null = EvaluationParser.deepField(value,
      ['wtxm', 'wtxmList', 'wtxmlist', 'wtxms', 'options', 'optionList'], 0);
    if (wtValue === null) {
      for (const fallbackKey of ['rows', 'list', 'data', 'result']) {
        const candidate: Object | null = EvaluationParser.deepField(value,
          [fallbackKey], 0);
        if (candidate !== null) {
          const entries: QuestionEntry[] | null =
            EvaluationParser.questionEntries(candidate, 0);
          if (entries !== null && entries.length > 0) {
            return { wt: candidate, wtxm: wtxmValue };
          }
        }
      }
    }
    return { wt: wtValue, wtxm: wtxmValue };
  }

  private static assignedVariableName(content: string, index: number): string {
    let cursor: number = index - 1;
    while (cursor >= 0 && /\s/.test(content.charAt(cursor))) {
      cursor--;
    }
    let end: number = cursor + 1;
    while (cursor >= 0 && /[A-Za-z0-9_$]/.test(content.charAt(cursor))) {
      cursor--;
    }
    const name: string = content.substring(cursor + 1, end);
    if (name.length === 0) {
      return '';
    }
    return name;
  }

  private static rawFieldsFromScripts(raw: string): FormRawFields {
    let fields: FormRawFields = { wt: null, wtxm: null };
    const scriptRegex: RegExp = /<script\b[^>]*>([\s\S]*?)<\/script>/gi;
    let count: number = 0;
    let match: RegExpExecArray | null = scriptRegex.exec(raw);
    while (match !== null && count < 30) {
      count++;
      const content: string = match[1];
      const parsedContent: Object | null = EvaluationParser.parseSerializedJson(content);
      if (parsedContent !== null) {
        const fromJson: FormRawFields = EvaluationParser.rawFieldsFromValue(parsedContent);
        if (fields.wt === null && fromJson.wt !== null) {
          fields.wt = fromJson.wt;
        }
        if (fields.wtxm === null && fromJson.wtxm !== null) {
          fields.wtxm = fromJson.wtxm;
        }
      }
      const assignRegex: RegExp = /=/g;
      let attempts: number = 0;
      let assign: RegExpExecArray | null = assignRegex.exec(content);
      while (assign !== null && attempts < 60) {
        const prev: string = assign.index > 0 ? content.charAt(assign.index - 1) : '';
        const next: string = assign.index + 1 < content.length
          ? content.charAt(assign.index + 1) : '';
        if (next !== '=' && prev !== '=' && prev !== '!' && prev !== '<' && prev !== '>') {
          attempts++;
          const variable: string = EvaluationParser.assignedVariableName(content, assign.index);
          const value: Object | null =
            EvaluationParser.parseExpressionValue(content, assign.index + 1);
          if (value !== null) {
            const lowerName: string = variable.toLowerCase();
            if (lowerName === 'wtxm' || lowerName === 'wtxmlist' || lowerName === 'wtxms' ||
              lowerName === 'options' || lowerName === 'optionlist') {
              if (fields.wtxm === null) {
                fields.wtxm = value;
              }
            } else if (lowerName === 'wt' || lowerName === 'wts' || lowerName === 'wtlist') {
              if (fields.wt === null) {
                fields.wt = value;
              }
            } else {
              const fromAssign: FormRawFields = EvaluationParser.rawFieldsFromValue(value);
              if (fields.wt === null && fromAssign.wt !== null) {
                fields.wt = fromAssign.wt;
              }
              if (fields.wtxm === null && fromAssign.wtxm !== null) {
                fields.wtxm = fromAssign.wtxm;
              }
            }
          }
        }
        assign = assignRegex.exec(content);
      }
      match = scriptRegex.exec(raw);
    }
    return fields;
  }

  static parseForm(raw: string, item: EvalItem): EvalForm {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      throw new JxfwError('评教问卷响应为空；请提供脱敏响应样例以便核对问卷字段',
        JxfwErrorKind.PROTOCOL);
    }
    let wtValue: Object | null = null;
    let wtxmValue: Object | null = null;
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      const parsed: Object | null = EvaluationParser.parseSerializedJson(trimmed);
      if (parsed !== null) {
        const fields: FormRawFields = EvaluationParser.rawFieldsFromValue(parsed);
        wtValue = fields.wt;
        wtxmValue = fields.wtxm;
      }
    }
    if (wtValue === null) {
      const scriptFields: FormRawFields = EvaluationParser.rawFieldsFromScripts(raw);
      if (scriptFields.wt !== null) {
        wtValue = scriptFields.wt;
      }
      if (wtxmValue === null && scriptFields.wtxm !== null) {
        wtxmValue = scriptFields.wtxm;
      }
    }
    if (wtValue === null) {
      wtValue = EvaluationParser.extractAssignedValue(raw, 'wt');
      if (wtxmValue === null) {
        wtxmValue = EvaluationParser.extractAssignedValue(raw, 'wtxm');
      }
    }
    if (wtValue === null) {
      throw new JxfwError(
        `评教问卷解析失败，未发现 wt/wtxm（${EvaluationParser.safeShape(raw)}；请提供脱敏响应样例以便核对问卷字段）`,
        JxfwErrorKind.PROTOCOL);
    }
    const topOptions: EvalOption[] = EvaluationParser.optionEntries(wtxmValue, '', 0);
    const entries: QuestionEntry[] | null = EvaluationParser.questionEntries(wtValue, 0);
    if (entries === null || entries.length === 0) {
      throw new JxfwError(
        `评教问卷题目为空或无法识别（${EvaluationParser.safeShape(raw)}；请提供脱敏响应样例以便核对问卷字段）`,
        JxfwErrorKind.PROTOCOL);
    }
    const questions: EvalQuestion[] = [];
    for (let i = 0; i < entries.length; i++) {
      questions.push(EvaluationParser.parseQuestion(entries[i], i, topOptions));
    }
    if (questions.length === 0) {
      throw new JxfwError(
        `评教问卷题目为空（${EvaluationParser.safeShape(raw)}；请提供脱敏响应样例以便核对问卷字段）`,
        JxfwErrorKind.PROTOCOL);
    }
    return { item: item, questions: questions };
  }

  private static normalizeHintQuery(rawQuery: string): string {
    if (rawQuery.length === 0) {
      return '';
    }
    let query: string = rawQuery.replace(/&amp;/gi, '&');
    query = query.replace(/[.,;)\]}]+$/g, '');
    return query;
  }

  static parsePageHints(html: string): EvaluationPageHints {
    const regex: RegExp =
      /(?:(https?:\/\/[A-Za-z0-9.-]+))?((?:\/[A-Za-z0-9_.-]+)*\/)?([A-Za-z0-9_]+![A-Za-z0-9_]+\.action)(\?[^"'<>\s]*)?/gi;
    const urls: string[] = [];
    let questionnairePath: string = '';
    let bestScore: number = -1;
    let submitPath: string = '';
    let validatePath: string = '';
    let recognized: number = 0;
    let match: RegExpExecArray | null = regex.exec(html);
    while (match !== null) {
      const host: string = match[1] === undefined ? '' : match[1].toLowerCase();
      const action: string = match[3];
      const actionLower: string = action.toLowerCase();
      if (host.length > 0 && host !== 'https://jxfw.gdut.edu.cn') {
        match = regex.exec(html);
        continue;
      }
      if (!actionLower.startsWith('xswjxx!')) {
        match = regex.exec(html);
        continue;
      }
      let prefix: string = match[2] === undefined ? '' : match[2];
      if (prefix.startsWith('./')) {
        prefix = prefix.substring(1);
      } else if (prefix.length > 0 && !prefix.startsWith('/')) {
        prefix = `/${prefix}`;
      }
      const path: string = prefix.length > 0 ? `${prefix}${action}` : `/${action}`;
      const query: string = match[4] === undefined ? '' : EvaluationParser.normalizeHintQuery(match[4]);
      const fullUrl: string = path + query;
      recognized++;
      if (urls.indexOf(fullUrl) < 0) {
        urls.push(fullUrl);
      }
      const isList: boolean = actionLower === 'xswjxx!tealist.action' ||
        actionLower === 'xswjxx!getteadatalist.action';
      if (isList) {
        match = regex.exec(html);
        continue;
      }
      const isWrite: boolean = actionLower === 'xswjxx!savepj.action' ||
        actionLower.includes('save') || actionLower.includes('delete') ||
        actionLower.includes('remove') || actionLower.includes('update') ||
        actionLower.includes('submit') || actionLower.includes('add') ||
        actionLower.includes('insert') || actionLower.includes('upload') ||
        actionLower.includes('import') || actionLower.includes('clear') ||
        actionLower.includes('reset') || actionLower.includes('export') ||
        actionLower.includes('print') || actionLower.includes('download');
      const isSubmit: boolean = actionLower === 'xswjxx!savepj.action';
      const isValidation: boolean = actionLower === 'xswjxx!checkpj.action';
      if (isSubmit || isWrite) {
        if (isSubmit && submitPath.length === 0) {
          submitPath = path;
        }
        match = regex.exec(html);
        continue;
      }
      if (isValidation) {
        if (validatePath.length === 0) {
          validatePath = path;
        }
        match = regex.exec(html);
        continue;
      }
      const isQuestionnaire: boolean = actionLower === 'xswjxx!getwj.action' ||
        actionLower === 'xswjxx!teapj.action' || actionLower === 'xswjxx!pjtea.action';
      if (isQuestionnaire) {
        const before: string = html.substring(Math.max(0, match.index - 140), match.index);
        const explicitHref: boolean = /href\s*[:=]\s*["'][^"']*$/i.test(before);
        let score: number = 1;
        if (explicitHref) {
          score += 10;
        }
        if (query.toLowerCase().includes('pdm') || query.toLowerCase().includes('wjdm')) {
          score += 4;
        }
        if (actionLower === 'xswjxx!getwj.action' || actionLower === 'xswjxx!pjtea.action') {
          score += 1;
        }
        if (score > bestScore) {
          bestScore = score;
          questionnairePath = path;
        }
      }
      match = regex.exec(html);
    }
    if (recognized === 0) {
      throw new JxfwError(
        `评教页面结构无法识别（${EvaluationParser.safeShape(html)}；请使用官方教务入口完成评价，` +
        '或提供脱敏页面样例以便核对入口路径）', JxfwErrorKind.PROTOCOL);
    }
    return {
      questionnairePath: questionnairePath,
      submitPath: submitPath,
      validatePath: validatePath,
      urls: urls
    };
  }

  private static staticRedirectString(source: string, start: number): string {
    const read: StringRead | null = EvaluationParser.readQuoted(source, start);
    if (read === null) {
      return '';
    }
    let cursor: number = read.end;
    while (cursor < source.length && /\s/.test(source.charAt(cursor))) {
      cursor++;
    }
    if (cursor < source.length) {
      const next: string = source.charAt(cursor);
      if (next === '+' || next === '?' || next === '|' || next === '&') {
        return '';
      }
    }
    return EvaluationParser.decodeHtmlEntities(read.content).trim();
  }

  /** Only questionnaire list/form read actions are trusted as automatic redirect targets. */
  static isTrustedQuestionnaireTarget(raw: string): boolean {
    let value: string = raw.trim();
    if (value.length === 0 || /[\u0000-\u001f\u007f\s\\]/.test(value)) {
      return false;
    }
    if (value.startsWith('https://')) {
      const rest: string = value.substring(8);
      const slash: number = rest.indexOf('/');
      if (slash < 0 || rest.substring(0, slash).toLowerCase() !== 'jxfw.gdut.edu.cn') {
        return false;
      }
      value = rest.substring(slash);
    } else if (value.startsWith('//')) {
      return false;
    } else if (value.startsWith('http://')) {
      return false;
    } else if (/^[A-Za-z][A-Za-z0-9+.-]*:/.test(value)) {
      return false;
    }
    const hashIndex: number = value.indexOf('#');
    if (hashIndex >= 0) {
      value = value.substring(0, hashIndex);
    }
    const queryIndex: number = value.indexOf('?');
    if (queryIndex >= 0) {
      value = value.substring(0, queryIndex);
    }
    if (value.startsWith('./')) {
      value = value.substring(1);
    }
    let path: string = value.toLowerCase();
    if (!path.startsWith('/')) {
      const lastSlash: number = path.lastIndexOf('/');
      path = lastSlash >= 0 ? path.substring(lastSlash) : `/${path}`;
    }
    return path === '/xswjxx!getwj.action' || path === '/xswjxx!teapj.action' ||
      path === '/xswjxx!pjtea.action';
  }

  /** Find a trusted static HTML/JS redirect target (meta refresh or literal location assignment). */
  static staticRedirectTarget(html: string): string {
    if (html.length === 0) {
      return '';
    }
    const metaRegex: RegExp = /<meta\b[^>]*>/gi;
    let meta: RegExpExecArray | null = metaRegex.exec(html);
    let metaCount: number = 0;
    while (meta !== null && metaCount < 24) {
      metaCount++;
      const tag: string = meta[0];
      if (/http-equiv\s*=\s*(?:"refresh"|'refresh'|refresh)/i.test(tag)) {
        const contentMatch: RegExpExecArray | null =
          /content\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(tag);
        if (contentMatch !== null) {
          const content: string = contentMatch[1] !== undefined
            ? contentMatch[1]
            : (contentMatch[2] !== undefined ? contentMatch[2] : contentMatch[3]);
          const urlMatch: RegExpExecArray | null =
            /url\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s]+))/i.exec(content);
          if (urlMatch !== null) {
            const target: string = urlMatch[1] !== undefined
              ? urlMatch[1]
              : (urlMatch[2] !== undefined ? urlMatch[2] : urlMatch[3]);
            const cleaned: string = EvaluationParser.decodeHtmlEntities(target)
              .trim().replace(/;+$/g, '');
            if (cleaned.length > 0 && EvaluationParser.isTrustedQuestionnaireTarget(cleaned)) {
              return cleaned;
            }
          }
        }
      }
      meta = metaRegex.exec(html);
    }
    const assignRegex: RegExp =
      /(^|[^A-Za-z0-9_$.])(?:(?:window|document|top|self|parent)\s*\.\s*)?location(?:\s*\.\s*href)?\s*=\s*/g;
    let assign: RegExpExecArray | null = assignRegex.exec(html);
    let assignCount: number = 0;
    while (assign !== null && assignCount < 24) {
      assignCount++;
      const target: string =
        EvaluationParser.staticRedirectString(html, assign.index + assign[0].length);
      if (target.length > 0 && EvaluationParser.isTrustedQuestionnaireTarget(target)) {
        return target;
      }
      assign = assignRegex.exec(html);
    }
    const callRegex: RegExp =
      /(^|[^A-Za-z0-9_$.])(?:(?:window|document|top|self|parent)\s*\.\s*)?location\s*\.\s*(?:replace|assign)\s*\(\s*/g;
    let call: RegExpExecArray | null = callRegex.exec(html);
    let callCount: number = 0;
    while (call !== null && callCount < 24) {
      callCount++;
      const target: string =
        EvaluationParser.staticRedirectString(html, call.index + call[0].length);
      if (target.length > 0 && EvaluationParser.isTrustedQuestionnaireTarget(target)) {
        return target;
      }
      call = callRegex.exec(html);
    }
    const frameRegex: RegExp = /<(?:iframe|frame)\b[^>]*>/gi;
    let frame: RegExpExecArray | null = frameRegex.exec(html);
    let frameCount: number = 0;
    while (frame !== null && frameCount < 12) {
      frameCount++;
      const tag: string = frame[0];
      const srcMatch: RegExpExecArray | null =
        /\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(tag);
      if (srcMatch !== null) {
        const target: string = srcMatch[1] !== undefined
          ? srcMatch[1]
          : (srcMatch[2] !== undefined ? srcMatch[2] : srcMatch[3]);
        const cleaned: string = EvaluationParser.decodeHtmlEntities(target).trim();
        const lower: string = cleaned.toLowerCase();
        if (EvaluationParser.isTrustedQuestionnaireTarget(cleaned)) {
          return cleaned;
        }
      }
      frame = frameRegex.exec(html);
    }
    return '';
  }

  static parseSaveResult(raw: string): EvalSaveResult {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return { outcome: EvalSaveOutcome.UNCERTAIN, message: '教务返回空响应，无法确认是否提交成功' };
    }
    const lower: string = trimmed.toLowerCase();
    if (trimmed.includes('使用统一认证中心登录') || trimmed.includes('请输入学号或工号') ||
      lower.includes('pwdencryptsalt') || lower.includes('/authserver/login')) {
      return { outcome: EvalSaveOutcome.SESSION, message: '教务会话已失效' };
    }
    if (['1', 'true', '"1"', 'ok', 'success'].indexOf(lower) >= 0) {
      return { outcome: EvalSaveOutcome.SUCCESS, message: '提交成功' };
    }
    if (['0', 'false', '"0"'].indexOf(lower) >= 0) {
      return { outcome: EvalSaveOutcome.FAILURE, message: '教务返回提交失败' };
    }
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      const parsed: Object | null = EvaluationParser.parseJsonLoose(trimmed);
      const record: Record<string, Object> | null = EvaluationParser.asRecord(parsed);
      if (record !== null) {
        const successValue: Object | undefined = record['success'];
        const messageValue: Object | null =
          EvaluationParser.fieldValue(record, ['message', 'msg', 'error', 'info']);
        const message: string = EvaluationParser.rawText(messageValue);
        if (successValue !== undefined) {
          const explicitText: string = `${successValue}`.trim().toLowerCase();
          const success: boolean = typeof successValue === 'boolean'
            ? successValue as boolean
            : (explicitText === '1' || explicitText === 'true' || explicitText === 'yes');
          if (success) {
            return { outcome: EvalSaveOutcome.SUCCESS, message: message.length > 0 ? message : '提交成功' };
          }
          return {
            outcome: EvalSaveOutcome.FAILURE,
            message: message.length > 0 ? message : '教务返回提交失败'
          };
        }
        if (message.includes('失败') || message.includes('错误') || message.includes('异常')) {
          return { outcome: EvalSaveOutcome.FAILURE, message: message };
        }
      }
      return { outcome: EvalSaveOutcome.UNCERTAIN, message: '教务返回结果无法确认，请到官方系统核对' };
    }
    if (trimmed.includes('<') || trimmed.includes('>') || lower.includes('<script') ||
      trimmed.includes('登录成功') || trimmed.includes('登陆成功')) {
      return { outcome: EvalSaveOutcome.UNCERTAIN, message: '教务返回结果无法确认，请到官方系统核对' };
    }
    if (['保存成功', '提交成功', '操作成功', '评价成功', '评教成功'].indexOf(trimmed) >= 0) {
      return { outcome: EvalSaveOutcome.SUCCESS, message: trimmed };
    }
    if (trimmed.includes('失败') || trimmed.includes('错误') || trimmed.includes('异常')) {
      const shortMessage: string = trimmed.length > 120 ? trimmed.substring(0, 120) : trimmed;
      return { outcome: EvalSaveOutcome.FAILURE, message: shortMessage };
    }
    return { outcome: EvalSaveOutcome.UNCERTAIN, message: '教务返回结果无法确认，请到官方系统核对' };
  }
}
