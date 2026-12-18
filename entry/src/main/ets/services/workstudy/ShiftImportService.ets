import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { Database } from '../../data/Database';
import { TimetableRepository } from '../../data/TimetableRepository';
import { XlsxParser, XlsxRow } from '../importexport/XlsxParser';
import { ShiftImportFile } from './ShiftImportFile';
import {
  COURSE_SOURCE_MANUAL,
  Course,
  Semester
} from '../../domain/model/TimetableModels';
import { TimetableState } from '../../state/TimetableState';
import {
  SHIFT_IMPORT_ID_PREFIX,
  SHIFT_IMPORT_MAX_PERIOD,
  ShiftImportParseOptions,
  ShiftImportParseResult,
  ShiftImportPreview,
  ShiftImportResult,
  ShiftImportRow,
  buildShiftImportPreview,
  findShiftImportConflicts,
  parseShiftImportText,
  resolveShiftImportTitle,
  shiftImportSemesterContext,
  shiftImportWeekLimit
} from './ShiftImportLogic';

export interface ShiftImportFileOptions {
  fileName?: string;
  jobTitle?: string;
  title?: string;
  personName?: string;
  person?: string;
}

function bumpTimetable(): void {
  try {
    TimetableState.bump();
  } catch (error) {
    // Headless/offline tests may not install AppStorage.
  }
}

function addUniqueWeek(target: number[], value: number): void {
  if (target.indexOf(value) < 0) {
    target.push(value);
  }
}

function normalizeRowForWrite(row: ShiftImportRow, maxWeeks: number): ShiftImportRow {
  if (row === null || row === undefined) {
    throw new Error('导入预览包含无效行');
  }
  const name: string = typeof row.name === 'string' ? row.name.trim() : '';
  if (name.length === 0) {
    throw new Error('导入预览存在空课程名');
  }
  if (name.length > 120) {
    throw new Error('导入预览课程名过长');
  }
  if (!Number.isInteger(row.weekday) || row.weekday < 1 || row.weekday > 7) {
    throw new Error('导入预览星期无效');
  }
  if (!Number.isInteger(row.startPeriod) || !Number.isInteger(row.endPeriod) ||
    row.startPeriod < 1 || row.endPeriod > SHIFT_IMPORT_MAX_PERIOD ||
    row.startPeriod > row.endPeriod) {
    throw new Error('导入预览节次无效');
  }
  if (!Array.isArray(row.weeks)) {
    throw new Error('导入预览缺少周次');
  }
  const weeks: number[] = [];
  for (const raw of row.weeks) {
    if (!Number.isInteger(raw) || raw < 1 || raw > maxWeeks) {
      throw new Error(`导入预览周次超出范围（1-${maxWeeks}）`);
    }
    addUniqueWeek(weeks, raw);
  }
  if (weeks.length === 0) {
    throw new Error('导入预览缺少有效周次');
  }
  weeks.sort((a: number, b: number) => a - b);
  return {
    line: Number.isInteger(row.line) && row.line > 0 ? row.line : 0,
    name: name,
    weekday: row.weekday,
    startPeriod: row.startPeriod,
    endPeriod: row.endPeriod,
    weeks: weeks,
    room: typeof row.room === 'string' ? row.room.trim() : '',
    teacher: typeof row.teacher === 'string' ? row.teacher.trim() : '',
    date: typeof row.date === 'string' ? row.date.trim() : ''
  };
}

function nextShiftImportId(usedIds: string[]): string {
  let raw: string = '';
  try {
    raw = util.generateRandomUUID();
  } catch (error) {
    raw = '';
  }
  if (typeof raw !== 'string' || raw.length === 0) {
    raw = `${Date.now()}`;
  }
  const base: string = `${SHIFT_IMPORT_ID_PREFIX}${raw}`;
  let candidate: string = base;
  let suffix: number = 1;
  while (usedIds.indexOf(candidate) >= 0) {
    suffix++;
    candidate = `${base}-${suffix}`;
  }
  return candidate;
}

/**
 * Safe CSV/TSV + clipboard schedule import.
 *
 * Preview parses input against the current semester and reports conflicts. Confirm
 * re-checks the current semester and existing courses inside one Database.transaction,
 * inserts brand-new manual shift: courses only, and rolls back the whole batch on
 * any failure. Existing records are never updated or deleted.
 */
export class ShiftImportService {
  static async preview(context: common.Context, text: string): Promise<ShiftImportPreview> {
    const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
    const existing: Course[] = semester === null
      ? [] : await TimetableRepository.listCourses(context, semester.id);
    const semesterContext = shiftImportSemesterContext(semester);
    const parsed = parseShiftImportText(text, semesterContext);
    const extraErrors: string[] = [];
    if (semester === null) {
      extraErrors.push('当前没有学期，请先创建学期后再导入排班');
    }
    return buildShiftImportPreview(parsed, semesterContext, existing, extraErrors);
  }

  static async previewImport(context: common.Context, text: string): Promise<ShiftImportPreview> {
    return ShiftImportService.preview(context, text);
  }

  static async pickFile(context: common.UIAbilityContext): Promise<string> {
    return ShiftImportFile.pickFile(context);
  }

  private static fileOptions(
    options: ShiftImportFileOptions | null,
    fileName: string
  ): ShiftImportParseOptions {
    const jobTitle: string = options !== null && options !== undefined
      ? (options.jobTitle !== undefined && options.jobTitle.trim().length > 0
        ? options.jobTitle.trim()
        : (options.title !== undefined ? options.title.trim() : ''))
      : '';
    const personName: string = options !== null && options !== undefined
      ? (options.personName !== undefined ? options.personName.trim()
        : (options.person !== undefined ? options.person.trim() : ''))
      : '';
    return {
      fallbackName: resolveShiftImportTitle(jobTitle, fileName),
      jobTitle: jobTitle,
      fileName: fileName,
      personName: personName,
      allowNameFallback: true
    };
  }

  private static escapeTsvCell(value: string): string {
    return value.replace(/\t/g, ' ').replace(/\r/g, ' ').replace(/\n/g, ' ');
  }

  private static xlsxRowToTsv(rows: XlsxRow[]): string {
    const lines: string[] = ['课程名\t星期\t开始节次\t结束节次\t周次\t地点\t教师'];
    for (const row of rows) {
      lines.push([
        ShiftImportService.escapeTsvCell(row.name),
        `${row.weekday}`,
        `${row.startPeriod}`,
        `${row.endPeriod}`,
        row.weeks.join(','),
        ShiftImportService.escapeTsvCell(row.room),
        ShiftImportService.escapeTsvCell(row.teacher)
      ].join('\t'));
    }
    return lines.join('\n');
  }

  /**
   * Load a real user-selected CSV/TSV/XLSX file and return the same transaction
   * preview used by paste import. XLSX currently uses the shared header-list
   * parser (single worksheet, table headers); raw multi-sheet/merged-cell
   * matrices are not advertised as supported.
   */
  static async previewFile(
    context: common.Context,
    uri: string,
    options: ShiftImportFileOptions | null = null
  ): Promise<ShiftImportPreview> {
    if (typeof uri !== 'string' || uri.trim().length === 0) {
      throw new Error('文件路径为空');
    }
    const fileName: string = options !== null && options !== undefined &&
      options.fileName !== undefined && options.fileName.trim().length > 0
      ? options.fileName.trim() : ShiftImportFile.fileNameFromUri(uri);
    const extension: string = ShiftImportFile.extensionOf(fileName);
    const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
    const existing: Course[] = semester === null
      ? [] : await TimetableRepository.listCourses(context, semester.id);
    const semesterContext = shiftImportSemesterContext(semester);
    const parseOptions: ShiftImportParseOptions =
      ShiftImportService.fileOptions(options, fileName);
    let parsed: ShiftImportParseResult;
    if (extension === 'xlsx') {
      const workbook = await XlsxParser.parse(context as common.UIAbilityContext, uri);
      const tsv: string = ShiftImportService.xlsxRowToTsv(workbook.rows);
      parsed = parseShiftImportText(tsv, semesterContext, parseOptions);
      if (workbook.warnings.length > 0) {
        const merged: string[] = workbook.warnings.slice();
        for (const warning of parsed.warnings) {
          merged.push(warning);
        }
        parsed = { rows: parsed.rows, errors: parsed.errors, warnings: merged };
      }
    } else if (extension === 'csv' || extension === 'tsv' || extension === 'txt') {
      const text: string = await ShiftImportFile.readTextFile(context, uri);
      parsed = parseShiftImportText(text, semesterContext, parseOptions);
    } else {
      throw new Error('不支持的文件类型，请选择 .csv、.tsv 或 .xlsx 文件');
    }
    const extraErrors: string[] = [];
    if (semester === null) {
      extraErrors.push('当前没有学期，请先创建学期后再导入排班');
    }
    return buildShiftImportPreview(parsed, semesterContext, existing, extraErrors);
  }

  static async previewImportFile(
    context: common.Context,
    uri: string,
    options: ShiftImportFileOptions | null = null
  ): Promise<ShiftImportPreview> {
    return ShiftImportService.previewFile(context, uri, options);
  }

  static async previewUri(
    context: common.Context,
    uri: string,
    options: ShiftImportFileOptions | null = null
  ): Promise<ShiftImportPreview> {
    return ShiftImportService.previewFile(context, uri, options);
  }

  static async confirm(
    context: common.Context,
    preview: ShiftImportPreview
  ): Promise<ShiftImportResult> {
    if (preview === null || preview === undefined) {
      throw new Error('缺少导入预览，请重新解析');
    }
    if (Array.isArray(preview.errors) && preview.errors.length > 0) {
      throw new Error('导入预览存在错误，请修正后重新预览');
    }
    if (Array.isArray(preview.conflicts) && preview.conflicts.length > 0) {
      throw new Error('导入预览存在排班冲突，请重新预览');
    }
    if (!Array.isArray(preview.rows) || preview.rows.length === 0) {
      throw new Error('没有可导入的排班行');
    }
    if (typeof preview.semesterId !== 'string' || preview.semesterId.length === 0) {
      throw new Error('导入预览缺少学期信息，请重新预览');
    }
    const result: ShiftImportResult = await Database.transaction(context,
      async (tx: relationalStore.Transaction): Promise<ShiftImportResult> => {
        const semester: Semester | null =
          await TimetableRepository.getCurrentSemester(context, tx);
        if (semester === null) {
          throw new Error('当前没有学期，无法导入排班');
        }
        if (semester.id !== preview.semesterId) {
          throw new Error('当前学期已变更，请重新预览后再导入');
        }
        if (typeof preview.semesterStartDate === 'string' &&
          preview.semesterStartDate.length > 0 &&
          preview.semesterStartDate !== semester.startDate) {
          throw new Error('当前学期开学日期已变更，请重新预览后再导入');
        }
        if (preview.semesterTotalWeeks > 0 && preview.semesterTotalWeeks !== semester.totalWeeks) {
          throw new Error('当前学期总周次已变更，请重新预览后再导入');
        }
        const maxWeeks: number = shiftImportWeekLimit({
          id: semester.id,
          name: semester.name,
          startDate: semester.startDate,
          totalWeeks: semester.totalWeeks
        });
        const rows: ShiftImportRow[] = [];
        for (const row of preview.rows) {
          rows.push(normalizeRowForWrite(row, maxWeeks));
        }
        const existing: Course[] =
          await TimetableRepository.listCourses(context, semester.id, tx);
        const conflicts = findShiftImportConflicts(rows, existing);
        if (conflicts.length > 0) {
          throw new Error(`当前排班存在 ${conflicts.length} 处冲突，请重新预览后再导入`);
        }
        const usedIds: string[] = [];
        for (const course of existing) {
          usedIds.push(course.id);
        }
        const now: number = Date.now();
        const imported: Course[] = [];
        const ids: string[] = [];
        for (const row of rows) {
          const id: string = nextShiftImportId(usedIds);
          usedIds.push(id);
          const course: Course = {
            id: id,
            semesterId: semester.id,
            name: row.name,
            teacher: row.teacher,
            room: row.room,
            weekday: row.weekday,
            startPeriod: row.startPeriod,
            endPeriod: row.endPeriod,
            weeks: row.weeks.slice(),
            colorKey: 0,
            content: '',
            note: '',
            source: COURSE_SOURCE_MANUAL,
            createdAt: now,
            updatedAt: 0
          };
          await TimetableRepository.saveCourse(context, course, tx);
          imported.push(course);
          ids.push(id);
        }
        return {
          semesterId: semester.id,
          importedCount: imported.length,
          courses: imported,
          ids: ids
        };
      });
    bumpTimetable();
    return result;
  }

  static async confirmImport(
    context: common.Context,
    preview: ShiftImportPreview
  ): Promise<ShiftImportResult> {
    return ShiftImportService.confirm(context, preview);
  }
}

export async function previewShiftImport(
  context: common.Context,
  text: string
): Promise<ShiftImportPreview> {
  return ShiftImportService.preview(context, text);
}

export async function confirmShiftImport(
  context: common.Context,
  preview: ShiftImportPreview
): Promise<ShiftImportResult> {
  return ShiftImportService.confirm(context, preview);
}

export async function previewShiftImportFile(
  context: common.Context,
  uri: string,
  options: ShiftImportFileOptions | null = null
): Promise<ShiftImportPreview> {
  return ShiftImportService.previewFile(context, uri, options);
}
