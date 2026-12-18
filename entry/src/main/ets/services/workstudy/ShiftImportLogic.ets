import {
  Course,
  Semester,
  formatWeeks,
  weekdayLabel
} from '../../domain/model/TimetableModels';

export const SHIFT_IMPORT_ID_PREFIX: string = 'shift:';
export const SHIFT_IMPORT_MAX_ROWS: number = 500;
export const SHIFT_IMPORT_MAX_TEXT_LENGTH: number = 200000;
export const SHIFT_IMPORT_MAX_PERIOD: number = 12;
export const SHIFT_IMPORT_MAX_WEEK: number = 30;
export const SHIFT_IMPORT_DEFAULT_TITLE: string = '勤工俭学';

export interface ShiftImportSemester {
  id: string;
  name: string;
  startDate: string;
  totalWeeks: number;
}

export interface ShiftImportRow {
  line: number;
  name: string;
  weekday: number;
  startPeriod: number;
  endPeriod: number;
  weeks: number[];
  room: string;
  teacher: string;
  date: string;
}

export interface ShiftImportConflict {
  kind: string;
  rowLine: number;
  otherRowLine: number;
  existingCourseId: string;
  existingCourseName: string;
  weekday: number;
  startPeriod: number;
  endPeriod: number;
  periods: number[];
  weeks: number[];
  message: string;
}

export interface ShiftImportParseResult {
  rows: ShiftImportRow[];
  errors: string[];
  warnings: string[];
}

export interface ShiftImportPreview {
  semesterId: string;
  semesterName: string;
  semesterStartDate: string;
  semesterTotalWeeks: number;
  rows: ShiftImportRow[];
  conflicts: ShiftImportConflict[];
  errors: string[];
  warnings: string[];
  existingCourseCount: number;
  canConfirm: boolean;
}

export interface ShiftImportResult {
  semesterId: string;
  importedCount: number;
  courses: Course[];
  ids: string[];
}

export interface ShiftImportParseOptions {
  fallbackName?: string;
  jobTitle?: string;
  fileName?: string;
  personName?: string;
  person?: string;
  allowNameFallback?: boolean;
}

interface DelimitedRow {
  line: number;
  cells: string[];
}

interface HeaderColumns {
  index: number;
  length: number;
  name: number;
  weekday: number;
  periods: number;
  startPeriod: number;
  endPeriod: number;
  weeks: number;
  room: number;
  teacher: number;
  date: number;
  person: number;
}

function errorText(error: Object): string {
  if (error instanceof Error && error.message.length > 0) {
    return error.message;
  }
  return '未知错误';
}

function pushError(errors: string[], message: string): void {
  if (errors.length < 100) {
    errors.push(message);
  } else if (errors.length === 100) {
    errors.push('错误过多，仅显示前 100 条');
  }
}

function addUnique(target: number[], value: number): void {
  if (target.indexOf(value) < 0) {
    target.push(value);
  }
}

function normalizeHeader(value: string): string {
  return value
    .replace(/^\uFEFF/, '')
    .replace(/\s+/g, '')
    .replace(/[：:*＊]/g, '')
    .toLowerCase();
}

function findHeaderColumn(headers: string[], aliases: string[]): number {
  for (let i = 0; i < headers.length; i++) {
    if (aliases.indexOf(headers[i]) >= 0) {
      return i;
    }
  }
  return -1;
}

export function shiftImportBaseFileName(value: string): string {
  if (typeof value !== 'string') {
    return '';
  }
  let text: string = value.trim();
  if (text.length === 0) {
    return '';
  }
  const query: number = text.search(/[?#]/);
  if (query >= 0) {
    text = text.substring(0, query);
  }
  const slash: number = Math.max(text.lastIndexOf('/'), text.lastIndexOf('\\'));
  if (slash >= 0) {
    text = text.substring(slash + 1);
  }
  try {
    text = decodeURIComponent(text);
  } catch (error) {
    // Keep the raw name when the URI contains malformed escapes.
  }
  return text.trim();
}

export function resolveShiftImportTitle(
  jobTitle: string = '',
  fileName: string = ''
): string {
  const job: string = typeof jobTitle === 'string' ? jobTitle.trim() : '';
  if (job.length > 0) {
    return job.length > 120 ? job.substring(0, 120) : job;
  }
  let base: string = shiftImportBaseFileName(typeof fileName === 'string' ? fileName : '');
  const dot: number = base.lastIndexOf('.');
  if (dot > 0) {
    base = base.substring(0, dot).trim();
  }
  if (base.length > 0) {
    return base.length > 120 ? base.substring(0, 120) : base;
  }
  return SHIFT_IMPORT_DEFAULT_TITLE;
}

export function resolveShiftTitle(
  jobTitle: string = '',
  fileName: string = ''
): string {
  return resolveShiftImportTitle(jobTitle, fileName);
}

export function shiftImportWeekLimit(semester: ShiftImportSemester | null): number {
  if (semester === null) {
    return SHIFT_IMPORT_MAX_WEEK;
  }
  if (Number.isInteger(semester.totalWeeks) && semester.totalWeeks > 0) {
    return Math.min(semester.totalWeeks, SHIFT_IMPORT_MAX_WEEK);
  }
  return SHIFT_IMPORT_MAX_WEEK;
}

function isoDayNumber(value: string): number {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    return -1;
  }
  const year: number = Number.parseInt(value.substring(0, 4), 10);
  const month: number = Number.parseInt(value.substring(5, 7), 10);
  const day: number = Number.parseInt(value.substring(8, 10), 10);
  if (!Number.isInteger(year) || !Number.isInteger(month) || !Number.isInteger(day)) {
    return -1;
  }
  const ms: number = Date.UTC(year, month - 1, day);
  const check: Date = new Date(ms);
  if (check.getUTCFullYear() !== year || check.getUTCMonth() !== month - 1 ||
    check.getUTCDate() !== day) {
    return -1;
  }
  return Math.floor(ms / 86400000);
}

export function isValidShiftIsoDate(value: string): boolean {
  return isoDayNumber(value) >= 0;
}

export function weekdayFromIsoDate(value: string): number {
  const dayNumber: number = isoDayNumber(value);
  if (dayNumber < 0) {
    return 0;
  }
  const day: number = new Date(dayNumber * 86400000).getUTCDay();
  return day === 0 ? 7 : day;
}

export function parseShiftWeekday(value: string): number {
  if (typeof value !== 'string') {
    return 0;
  }
  const text: string = value.trim().replace(/\s+/g, '');
  if (text.length === 0) {
    return 0;
  }
  if (/^[1-7]$/.test(text)) {
    return Number.parseInt(text, 10);
  }
  let body: string = text;
  if (body.indexOf('星期') === 0) {
    body = body.substring(2);
  } else if (body.indexOf('礼拜') === 0) {
    body = body.substring(2);
  } else if (body.indexOf('周') === 0) {
    body = body.substring(1);
  }
  if (/^[1-7]$/.test(body)) {
    return Number.parseInt(body, 10);
  }
  const cn: string = '一二三四五六日天';
  if (body.length === 1 && cn.indexOf(body) >= 0) {
    const index: number = cn.indexOf(body);
    return index === 7 ? 7 : index + 1;
  }
  const upper: string = text.toUpperCase().replace(/\./g, '');
  const names: string[] = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
  const full: string[] = ['MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY', 'SATURDAY', 'SUNDAY'];
  for (let i = 0; i < names.length; i++) {
    if (upper === names[i] || upper === full[i]) {
      return i + 1;
    }
  }
  return 0;
}

export function parseShiftPeriods(value: string): number[] {
  if (typeof value !== 'string') {
    throw new Error('节次为空');
  }
  const text: string = value.trim().replace(/\s+/g, '')
    .replace(/第/g, '').replace(/节/g, '')
    .replace(/[，]/g, ',')
    .replace(/[~～—–至]/g, '-');
  if (text.length === 0) {
    throw new Error('节次为空');
  }
  let start: number = 0;
  let end: number = 0;
  if (text.indexOf(',') >= 0) {
    const parts: string[] = text.split(',');
    const values: number[] = [];
    for (const part of parts) {
      if (!/^\d+$/.test(part)) {
        throw new Error('节次格式无效');
      }
      const parsed: number = Number.parseInt(part, 10);
      if (values.indexOf(parsed) < 0) {
        values.push(parsed);
      }
    }
    if (values.length === 0) {
      throw new Error('节次格式无效');
    }
    values.sort((a: number, b: number) => a - b);
    for (let i = 1; i < values.length; i++) {
      if (values[i] !== values[i - 1] + 1) {
        throw new Error('节次必须是连续节次');
      }
    }
    start = values[0];
    end = values[values.length - 1];
  } else {
    const match: RegExpExecArray | null = /^(\d+)(?:-(\d+))?$/.exec(text);
    if (match === null) {
      throw new Error('节次格式无效');
    }
    start = Number.parseInt(match[1], 10);
    end = match[2] === undefined ? start : Number.parseInt(match[2], 10);
  }
  if (!Number.isInteger(start) || !Number.isInteger(end) ||
    start < 1 || end > SHIFT_IMPORT_MAX_PERIOD || start > end) {
    throw new Error(`节次需在 1-${SHIFT_IMPORT_MAX_PERIOD} 之间且开始不晚于结束`);
  }
  return [start, end];
}

export function parseShiftWeeks(value: string, maxWeeks: number = SHIFT_IMPORT_MAX_WEEK): number[] {
  const limit: number = Number.isInteger(maxWeeks) && maxWeeks > 0
    ? Math.min(maxWeeks, SHIFT_IMPORT_MAX_WEEK) : SHIFT_IMPORT_MAX_WEEK;
  if (typeof value !== 'string') {
    throw new Error('周次为空');
  }
  let raw: string = value.trim().replace(/\s+/g, '')
    .replace(/[，、;；]/g, ',')
    .replace(/[~～—–至]/g, '-')
    .replace(/[（(]/g, '')
    .replace(/[）)]/g, '');
  if (raw.length === 0) {
    throw new Error('周次为空');
  }
  const odd: boolean = raw.indexOf('单') >= 0;
  const even: boolean = raw.indexOf('双') >= 0;
  if (odd && even) {
    throw new Error('周次不能同时包含单周和双周');
  }
  raw = raw.replace(/[单双周]/g, '').replace(/^第/, '');
  if (raw.length === 0) {
    if (!odd && !even) {
      throw new Error('周次为空');
    }
    const all: number[] = [];
    for (let week = 1; week <= limit; week++) {
      if ((odd && week % 2 === 1) || (even && week % 2 === 0)) {
        all.push(week);
      }
    }
    if (all.length === 0) {
      throw new Error('没有有效周次');
    }
    return all;
  }
  const result: number[] = [];
  const parts: string[] = raw.split(',');
  for (const part of parts) {
    if (part.length === 0) {
      continue;
    }
    const match: RegExpExecArray | null = /^(\d+)(?:-(\d+))?$/.exec(part);
    if (match === null) {
      throw new Error(`周次格式无效：${part}`);
    }
    const start: number = Number.parseInt(match[1], 10);
    const end: number = match[2] === undefined ? start : Number.parseInt(match[2], 10);
    if (!Number.isInteger(start) || !Number.isInteger(end) || start < 1 || end < 1 || start > end) {
      throw new Error('周次范围无效');
    }
    if (start > limit || end > limit) {
      throw new Error(`周次超出当前学期范围（1-${limit}）`);
    }
    for (let week = start; week <= end; week++) {
      if ((!odd && !even) || (odd && week % 2 === 1) || (even && week % 2 === 0)) {
        addUnique(result, week);
      }
    }
  }
  if (result.length === 0) {
    throw new Error('没有有效周次');
  }
  result.sort((a: number, b: number) => a - b);
  return result;
}

function detectDelimiter(source: string): string {
  const lines: string[] = source.split(/\r\n|\n|\r/);
  for (const line of lines) {
    if (line.trim().length === 0) {
      continue;
    }
    if (line.indexOf('\t') >= 0) {
      return '\t';
    }
    if (line.indexOf(',') >= 0) {
      return ',';
    }
    if (line.indexOf('，') >= 0) {
      return '，';
    }
    if (line.indexOf(';') >= 0) {
      return ';';
    }
    return '';
  }
  return '';
}

function parseDelimited(source: string, delimiter: string): DelimitedRow[] {
  const rows: DelimitedRow[] = [];
  let cells: string[] = [];
  let field: string = '';
  let inQuotes: boolean = false;
  let line: number = 1;
  let rowStartLine: number = 1;
  let i: number = 0;
  while (i < source.length) {
    const ch: string = source.charAt(i);
    if (inQuotes) {
      if (ch === '"') {
        if (source.charAt(i + 1) === '"') {
          field += '"';
          i += 2;
        } else {
          inQuotes = false;
          i++;
        }
      } else {
        if (ch === '\n') {
          line++;
        }
        field += ch;
        i++;
      }
      continue;
    }
    if (ch === '"' && field.trim().length === 0) {
      inQuotes = true;
      field = '';
      i++;
      continue;
    }
    if (ch === delimiter) {
      cells.push(field);
      field = '';
      i++;
      continue;
    }
    if (ch === '\r' || ch === '\n') {
      if (ch === '\r' && source.charAt(i + 1) === '\n') {
        i += 2;
      } else {
        i++;
      }
      cells.push(field);
      rows.push({ line: rowStartLine, cells: cells });
      cells = [];
      field = '';
      line++;
      rowStartLine = line;
      continue;
    }
    field += ch;
    i++;
  }
  if (inQuotes) {
    throw new Error(`第 ${rowStartLine} 行引号未闭合`);
  }
  if (field.length > 0 || cells.length > 0) {
    cells.push(field);
    rows.push({ line: rowStartLine, cells: cells });
  }
  return rows;
}

function emptyToMinus(value: string): string {
  return value.length === 0 ? '' : value;
}

function headerFromRow(
  cells: string[],
  index: number,
  allowNameFallback: boolean
): HeaderColumns | null {
  const normalized: string[] = cells.map((cell: string) => normalizeHeader(cell));
  const name: number = findHeaderColumn(normalized,
    ['课程名', '课程名称', '课程', '科目', '名称', '岗位', '岗位名称']);
  const weekday: number = findHeaderColumn(normalized,
    ['星期', '周几', '星期几', '上课星期', '值班星期', 'weekday', 'day']);
  const periods: number = findHeaderColumn(normalized,
    ['节次', '上课节次', '值班节次', '节', 'periods', 'period']);
  const startPeriod: number = findHeaderColumn(normalized,
    ['开始节次', '起始节次', '开始节', '起始节', 'start']);
  const endPeriod: number = findHeaderColumn(normalized,
    ['结束节次', '终止节次', '结束节', '终止节', 'end']);
  const weeks: number = findHeaderColumn(normalized,
    ['周次', '上课周次', '教学周', '值班周次', '周', 'weeks', 'week']);
  const date: number = findHeaderColumn(normalized,
    ['日期', '上课日期', '值班日期', '工作日期', 'date']);
  const hasPeriods: boolean = periods >= 0 || startPeriod >= 0 || endPeriod >= 0;
  const hasSchedule: boolean = (weekday >= 0 && weeks >= 0) || date >= 0;
  if ((name >= 0 || allowNameFallback) && hasPeriods && hasSchedule) {
    return {
      index: index,
      length: cells.length,
      name: name,
      weekday: weekday,
      periods: periods,
      startPeriod: startPeriod,
      endPeriod: endPeriod,
      weeks: weeks,
      room: findHeaderColumn(normalized,
        ['地点', '教室', '上课地点', '值班地点', '工作地点', 'room', 'location']),
      teacher: findHeaderColumn(normalized, ['教师', '老师', '任课教师', '负责人', 'teacher']),
      date: date,
      person: findHeaderColumn(normalized,
        ['姓名', '人员', '人员姓名', '学生姓名', '值班人员', '员工姓名', '学生', 'person', 'student'])
    };
  }
  return null;
}

function findHeader(rows: DelimitedRow[], allowNameFallback: boolean): HeaderColumns | null {
  const limit: number = Math.min(rows.length, 12);
  for (let i = 0; i < limit; i++) {
    const header: HeaderColumns | null = headerFromRow(rows[i].cells, i, allowNameFallback);
    if (header !== null) {
      return header;
    }
  }
  return null;
}

function cellValue(cells: string[], index: number): string {
  if (index < 0 || index >= cells.length) {
    return '';
  }
  return cells[index].trim();
}

function normalizeShiftImportDate(value: string): string {
  const text: string = value.trim();
  if (/^\d{5}(\.\d+)?$/.test(text)) {
    const serial: number = Math.floor(Number.parseFloat(text));
    if (serial > 20000 && serial < 80000) {
      const ms: number = Date.UTC(1899, 11, 30) + serial * 86400000;
      const date: Date = new Date(ms);
      const year: number = date.getUTCFullYear();
      const month: number = date.getUTCMonth() + 1;
      const day: number = date.getUTCDate();
      const mm: string = month < 10 ? `0${month}` : `${month}`;
      const dd: string = day < 10 ? `0${day}` : `${day}`;
      return `${year}-${mm}-${dd}`;
    }
  }
  const slash: RegExpExecArray | null = /^(\d{4})[\/\.年](\d{1,2})[\/\.月](\d{1,2})日?$/.exec(text);
  if (slash !== null) {
    const month: number = Number.parseInt(slash[2], 10);
    const day: number = Number.parseInt(slash[3], 10);
    return `${slash[1]}-${month < 10 ? '0' : ''}${month}-${day < 10 ? '0' : ''}${day}`;
  }
  return text;
}

function personMatches(cell: string, target: string): boolean {
  const left: string = cell.replace(/\s+/g, '');
  const right: string = target.replace(/\s+/g, '');
  if (right.length === 0) {
    return true;
  }
  return left === right || left.indexOf(right) >= 0;
}

function resolveDateWeekdayWeek(
  dateText: string,
  semester: ShiftImportSemester | null
): number[] {
  const dayNumber: number = isoDayNumber(dateText);
  if (dayNumber < 0) {
    throw new Error('日期不是有效的 ISO 日期（YYYY-MM-DD）');
  }
  const day: number = new Date(dayNumber * 86400000).getUTCDay();
  const weekday: number = day === 0 ? 7 : day;
  if (semester === null) {
    throw new Error('缺少当前学期，无法根据日期计算周次');
  }
  const startNumber: number = isoDayNumber(semester.startDate);
  if (startNumber < 0) {
    throw new Error('当前学期开学日期无效，无法根据日期计算周次');
  }
  const limit: number = shiftImportWeekLimit(semester);
  // Match TimetableEngine.weekOf: anchor week 1 at the Monday of the week
  // containing semesterStart, then compare target-week Mondays (UTC date-only).
  const startDayOfWeek: number = new Date(startNumber * 86400000).getUTCDay();
  const startMondayNumber: number = startNumber - (startDayOfWeek + 6) % 7;
  const targetMondayNumber: number = dayNumber - (weekday - 1);
  const diff: number = targetMondayNumber - startMondayNumber;
  if (diff < 0) {
    throw new Error('日期早于当前学期开学周');
  }
  const week: number = Math.floor(diff / 7) + 1;
  if (week < 1 || week > limit) {
    throw new Error(`日期超当前学期周次范围（1-${limit}）`);
  }
  return [weekday, week];
}

export function parseShiftImportText(
  text: string,
  semester: ShiftImportSemester | null = null,
  options: ShiftImportParseOptions | null = null
): ShiftImportParseResult {
  const rows: ShiftImportRow[] = [];
  const errors: string[] = [];
  const warnings: string[] = [];
  if (typeof text !== 'string' || text.trim().length === 0) {
    errors.push('导入内容为空');
    return { rows: rows, errors: errors, warnings: warnings };
  }
  if (text.length > SHIFT_IMPORT_MAX_TEXT_LENGTH) {
    errors.push(`导入内容过长（上限 ${SHIFT_IMPORT_MAX_TEXT_LENGTH} 字符）`);
    return { rows: rows, errors: errors, warnings: warnings };
  }
  const source: string = text.replace(/^\uFEFF/, '');
  const delimiter: string = detectDelimiter(source);
  if (delimiter.length === 0) {
    errors.push('无法识别分隔符，请使用 CSV（逗号）或 TSV（制表符）格式');
    return { rows: rows, errors: errors, warnings: warnings };
  }
  let table: DelimitedRow[] = [];
  try {
    table = parseDelimited(source, delimiter);
  } catch (error) {
    errors.push(errorText(error));
    return { rows: rows, errors: errors, warnings: warnings };
  }
  const allowFallback: boolean = options !== null && options !== undefined &&
    options.allowNameFallback === true;
  const fallbackName: string = options !== null && options !== undefined
    ? (options.fallbackName !== undefined && options.fallbackName.trim().length > 0
      ? options.fallbackName.trim()
      : resolveShiftImportTitle(
        options.jobTitle !== undefined ? options.jobTitle : '',
        options.fileName !== undefined ? options.fileName : ''))
    : '';
  let header: HeaderColumns | null = findHeader(table, allowFallback);
  if (header === null) {
    errors.push('未找到表头：至少需要「课程名」「节次」，以及「星期」「周次」或「日期」列');
    return { rows: rows, errors: errors, warnings: warnings };
  }
  const personTargetRaw: string = options !== null && options !== undefined
    ? (options.personName !== undefined && options.personName.trim().length > 0
      ? options.personName.trim()
      : (options.person !== undefined ? options.person.trim() : ''))
    : '';
  let personTarget: string = personTargetRaw;
  if (header.person >= 0 && personTarget.length === 0) {
    const persons: string[] = [];
    for (let i = header.index + 1; i < table.length; i++) {
      const value: string = cellValue(table[i].cells, header.person);
      if (value.length > 0 && persons.indexOf(value) < 0) {
        persons.push(value);
      }
    }
    if (persons.length > 1) {
      errors.push(`检测到多个人员（${persons.slice(0, 4).join('、')}），请填写人员筛选后再导入`);
      return { rows: rows, errors: errors, warnings: warnings };
    }
    if (persons.length === 1) {
      personTarget = persons[0];
    }
  }
  const limitWeeks: number = shiftImportWeekLimit(semester);
  let dataCount: number = 0;
  let headerIndex: number = header.index;
  for (let i = headerIndex + 1; i < table.length; i++) {
    const record: DelimitedRow = table[i];
    const cells: string[] = record.cells;
    let allEmpty: boolean = true;
    for (const cell of cells) {
      if (cell.trim().length > 0) {
        allEmpty = false;
        break;
      }
    }
    if (allEmpty) {
      continue;
    }
    const repeatedHeader: HeaderColumns | null = headerFromRow(cells, i, allowFallback);
    if (repeatedHeader !== null) {
      header = repeatedHeader;
      continue;
    }
    if (header.person >= 0) {
      const personCell: string = cellValue(cells, header.person);
      if (personTarget.length > 0 && !personMatches(personCell, personTarget)) {
        continue;
      }
    }
    dataCount++;
    if (dataCount > SHIFT_IMPORT_MAX_ROWS) {
      pushError(errors, `导入行数超过 ${SHIFT_IMPORT_MAX_ROWS} 行限制`);
      break;
    }
    const line: number = record.line;
    let extraColumn: boolean = false;
    for (let c = header.length; c < cells.length; c++) {
      if (cells[c].trim().length > 0) {
        pushError(errors, `第 ${line} 行列数多于表头`);
        extraColumn = true;
        break;
      }
    }
    if (extraColumn) {
      continue;
    }
    let name: string = cellValue(cells, header.name);
    if (name.length === 0 && allowFallback) {
      name = fallbackName;
    }
    if (name.length === 0) {
      pushError(errors, `第 ${line} 行缺少课程名`);
      continue;
    }
    if (name.length > 120) {
      pushError(errors, `第 ${line} 行课程名过长`);
      continue;
    }
    let rowFailed: boolean = false;
    let weekday: number = 0;
    let weeks: number[] = [];
    const dateText: string = normalizeShiftImportDate(cellValue(cells, header.date));
    if (dateText.length > 0) {
      try {
        const dateSlot: number[] = resolveDateWeekdayWeek(dateText, semester);
        weekday = dateSlot[0];
        const derivedWeek: number = dateSlot[1];
        const weekdayText: string = cellValue(cells, header.weekday);
        if (weekdayText.length > 0) {
          const declaredWeekday: number = parseShiftWeekday(weekdayText);
          if (declaredWeekday <= 0) {
            throw new Error('星期无效');
          }
          if (declaredWeekday !== weekday) {
            throw new Error('星期与日期不一致');
          }
        }
        const weeksText: string = cellValue(cells, header.weeks);
        if (weeksText.length > 0) {
          const declaredWeeks: number[] = parseShiftWeeks(weeksText, limitWeeks);
          if (declaredWeeks.indexOf(derivedWeek) < 0) {
            throw new Error('周次不包含日期所在周');
          }
        }
        weeks = [derivedWeek];
      } catch (error) {
        pushError(errors, `第 ${line} 行${emptyToMinus(errorText(error))}`);
        rowFailed = true;
      }
    } else {
      const weekdayText: string = cellValue(cells, header.weekday);
      if (weekdayText.length === 0) {
        pushError(errors, `第 ${line} 行缺少星期或日期`);
        rowFailed = true;
      } else {
        weekday = parseShiftWeekday(weekdayText);
        if (weekday <= 0) {
          pushError(errors, `第 ${line} 行星期无效：${weekdayText}`);
          rowFailed = true;
        }
      }
      const weeksText: string = cellValue(cells, header.weeks);
      if (weeksText.length === 0) {
        pushError(errors, `第 ${line} 行缺少周次`);
        rowFailed = true;
      } else {
        try {
          weeks = parseShiftWeeks(weeksText, limitWeeks);
        } catch (error) {
          pushError(errors, `第 ${line} 行周次无效：${errorText(error)}`);
          rowFailed = true;
        }
      }
    }
    let startPeriod: number = 0;
    let endPeriod: number = 0;
    try {
      const startText: string = cellValue(cells, header.startPeriod);
      const endText: string = cellValue(cells, header.endPeriod);
      if (startText.length > 0 || endText.length > 0) {
        const startRange: number[] = parseShiftPeriods(startText);
        const endRange: number[] = endText.length > 0
          ? parseShiftPeriods(endText) : startRange;
        startPeriod = startRange[0];
        endPeriod = endRange[0];
        if (startPeriod > endPeriod) {
          throw new Error('开始节次不能晚于结束节次');
        }
      } else {
        const range: number[] = parseShiftPeriods(cellValue(cells, header.periods));
        startPeriod = range[0];
        endPeriod = range[1];
      }
    } catch (error) {
      pushError(errors, `第 ${line} 行节次无效：${errorText(error)}`);
      rowFailed = true;
    }
    if (rowFailed || weekday < 1 || weekday > 7 || weeks.length === 0) {
      continue;
    }
    rows.push({
      line: line,
      name: name,
      weekday: weekday,
      startPeriod: startPeriod,
      endPeriod: endPeriod,
      weeks: weeks,
      room: cellValue(cells, header.room),
      teacher: cellValue(cells, header.teacher),
      date: dateText
    });
  }
  if (dataCount === 0) {
    errors.push('表格中没有可导入的排班行');
  }
  return { rows: rows, errors: errors, warnings: warnings };
}

function intersectWeeks(left: number[], right: number[]): number[] {
  const result: number[] = [];
  for (const week of left) {
    if (right.indexOf(week) >= 0) {
      addUnique(result, week);
    }
  }
  result.sort((a: number, b: number) => a - b);
  return result;
}

function overlapPeriods(
  leftStart: number,
  leftEnd: number,
  rightStart: number,
  rightEnd: number
): number[] {
  const start: number = Math.max(leftStart, rightStart);
  const end: number = Math.min(leftEnd, rightEnd);
  if (start > end) {
    return [];
  }
  const result: number[] = [];
  for (let period = start; period <= end; period++) {
    result.push(period);
  }
  return result;
}

function conflictMessage(
  prefix: string,
  weekday: number,
  periods: number[],
  weeks: number[]
): string {
  const start: number = periods[0];
  const end: number = periods[periods.length - 1];
  return `${prefix}：${weekdayLabel(weekday)} 第 ${start}-${end} 节，周次 ${formatWeeks(weeks)}`;
}

export function findShiftImportConflicts(
  rows: ShiftImportRow[],
  existing: Course[]
): ShiftImportConflict[] {
  const conflicts: ShiftImportConflict[] = [];
  for (const row of rows) {
    for (const course of existing) {
      if (course.weekday !== row.weekday) {
        continue;
      }
      const periods: number[] = overlapPeriods(
        row.startPeriod, row.endPeriod, course.startPeriod, course.endPeriod);
      if (periods.length === 0) {
        continue;
      }
      const weeks: number[] = intersectWeeks(row.weeks, course.weeks);
      if (weeks.length === 0) {
        continue;
      }
      conflicts.push({
        kind: 'existing',
        rowLine: row.line,
        otherRowLine: 0,
        existingCourseId: course.id,
        existingCourseName: course.name,
        weekday: row.weekday,
        startPeriod: periods[0],
        endPeriod: periods[periods.length - 1],
        periods: periods,
        weeks: weeks,
        message: conflictMessage(`第 ${row.line} 行与已有课程「${course.name}」冲突`,
          row.weekday, periods, weeks)
      });
    }
  }
  for (let i = 0; i < rows.length; i++) {
    for (let j = i + 1; j < rows.length; j++) {
      const left: ShiftImportRow = rows[i];
      const right: ShiftImportRow = rows[j];
      if (left.weekday !== right.weekday) {
        continue;
      }
      const periods: number[] = overlapPeriods(
        left.startPeriod, left.endPeriod, right.startPeriod, right.endPeriod);
      if (periods.length === 0) {
        continue;
      }
      const weeks: number[] = intersectWeeks(left.weeks, right.weeks);
      if (weeks.length === 0) {
        continue;
      }
      conflicts.push({
        kind: 'batch',
        rowLine: left.line,
        otherRowLine: right.line,
        existingCourseId: '',
        existingCourseName: '',
        weekday: left.weekday,
        startPeriod: periods[0],
        endPeriod: periods[periods.length - 1],
        periods: periods,
        weeks: weeks,
        message: conflictMessage(
          `第 ${left.line} 行与第 ${right.line} 行冲突`, left.weekday, periods, weeks)
      });
    }
  }
  return conflicts;
}

export function shiftImportSemesterContext(semester: Semester | null): ShiftImportSemester | null {
  if (semester === null) {
    return null;
  }
  return {
    id: semester.id,
    name: semester.name,
    startDate: semester.startDate,
    totalWeeks: semester.totalWeeks
  };
}

export function buildShiftImportPreview(
  parsed: ShiftImportParseResult,
  semester: ShiftImportSemester | null,
  existing: Course[],
  extraErrors: string[] = []
): ShiftImportPreview {
  const errors: string[] = extraErrors.slice();
  for (const error of parsed.errors) {
    pushError(errors, error);
  }
  const warnings: string[] = parsed.warnings.slice();
  const conflicts: ShiftImportConflict[] = semester === null
    ? [] : findShiftImportConflicts(parsed.rows, existing);
  const canConfirm: boolean = semester !== null && errors.length === 0 &&
    parsed.rows.length > 0 && conflicts.length === 0;
  return {
    semesterId: semester === null ? '' : semester.id,
    semesterName: semester === null ? '' : semester.name,
    semesterStartDate: semester === null ? '' : semester.startDate,
    semesterTotalWeeks: semester === null ? 0 : semester.totalWeeks,
    rows: parsed.rows.slice(),
    conflicts: conflicts,
    errors: errors,
    warnings: warnings,
    existingCourseCount: existing.length,
    canConfirm: canConfirm
  };
}
