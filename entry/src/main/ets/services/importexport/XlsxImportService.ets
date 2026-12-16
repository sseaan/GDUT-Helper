import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { TimetableRepository } from '../../data/TimetableRepository';
import { Database } from '../../data/Database';
import { Course, Semester } from '../../domain/model/TimetableModels';
import { XlsxParseResult, XlsxParser, XlsxRow } from './XlsxParser';

export interface XlsxPreview {
  semester: Semester;
  courses: Course[];
  duplicates: number;
  warnings: string[];
}

function hash(value: string): string {
  let result: number = 5381;
  for (let i = 0; i < value.length; i++) {
    result = ((result << 5) + result) + value.charCodeAt(i);
    result = result & 0x7fffffff;
  }
  return result.toString(16);
}

function signature(course: Course): string {
  return [course.name, course.weekday, course.startPeriod, course.endPeriod,
    course.weeks.join(','), course.room].join('|');
}

function normalizeWeeks(weeks: number[], totalWeeks: number): number[] {
  const result: number[] = [];
  for (const week of weeks) {
    if (week >= 1 && week <= totalWeeks && Math.floor(week) === week &&
      result.indexOf(week) < 0) {
      result.push(week);
    }
  }
  result.sort((a: number, b: number) => a - b);
  return result;
}

function copyCourse(course: Course, weeks: number[]): Course {
  return {
    id: course.id,
    semesterId: course.semesterId,
    name: course.name,
    teacher: course.teacher,
    room: course.room,
    weekday: course.weekday,
    startPeriod: course.startPeriod,
    endPeriod: course.endPeriod,
    weeks: weeks,
    colorKey: course.colorKey,
    content: course.content,
    note: course.note,
    source: course.source,
    createdAt: course.createdAt,
    updatedAt: course.updatedAt
  };
}

function fromRow(row: XlsxRow, semester: Semester, index: number): Course {
  const now: number = Date.now();
  const key: string = `${semester.id}:${row.weekday}:${row.startPeriod}-${row.endPeriod}:${hash(`${row.name}|${row.room}|${row.weeks.join(',')}`)}`;
  return {
    id: `xlsx:${key}`,
    semesterId: semester.id,
    name: row.name,
    teacher: row.teacher,
    room: row.room,
    weekday: row.weekday,
    startPeriod: row.startPeriod,
    endPeriod: row.endPeriod,
    weeks: row.weeks,
    colorKey: Math.abs(Number.parseInt(hash(row.name), 16)) % 12,
    content: '',
    note: 'XLSX 导入',
    source: 'XLSX',
    createdAt: now,
    updatedAt: now
  };
}

export class XlsxImportService {
  static async preview(context: common.UIAbilityContext, uri: string): Promise<XlsxPreview> {
    const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
    if (semester === null) {
      throw new Error('请先设置当前学期');
    }
    const parsed: XlsxParseResult = await XlsxParser.parse(context, uri);
    const existing: Course[] = await TimetableRepository.listCourses(context, semester.id);
    const knownIds: Set<string> = new Set<string>();
    const knownSignatures: Set<string> = new Set<string>();
    for (const course of existing) {
      knownIds.add(course.id);
      knownSignatures.add(signature(course));
    }
    const warnings: string[] = parsed.warnings.slice();
    const courses: Course[] = [];
    let duplicates: number = 0;
    for (let i = 0; i < parsed.rows.length; i++) {
      const course: Course = fromRow(parsed.rows[i], semester, i);
      course.weeks = normalizeWeeks(course.weeks, semester.totalWeeks);
      if (course.weeks.length === 0) {
        warnings.push(`周次无有效值，已跳过：${course.name}`);
        continue;
      }
      const key: string = signature(course);
      if (knownIds.has(course.id) || knownSignatures.has(key)) {
        duplicates++;
      } else {
        knownIds.add(course.id);
        knownSignatures.add(key);
        courses.push(course);
      }
    }
    return {
      semester: semester,
      courses: courses,
      duplicates: duplicates,
      warnings: warnings
    };
  }

  static async apply(context: common.Context, preview: XlsxPreview): Promise<number> {
    const semesterId: string = preview.semester.id;
    const sources: Course[] = preview.courses;
    return Database.transaction(context,
      async (tx: relationalStore.Transaction): Promise<number> => {
        const semester: Semester | null = await TimetableRepository.getSemester(context, semesterId, tx);
        if (semester === null) {
          throw new Error('学期已失效，请重新预览后再导入');
        }
        const totalWeeks: number = semester.totalWeeks > 0
          ? semester.totalWeeks : preview.semester.totalWeeks;
        const existing: Course[] = await TimetableRepository.listCourses(context, semester.id, tx);
        const knownIds: Set<string> = new Set<string>();
        const knownSignatures: Set<string> = new Set<string>();
        for (const course of existing) {
          knownIds.add(course.id);
          knownSignatures.add(signature(course));
        }
        let added: number = 0;
        for (const source of sources) {
          const weeks: number[] = normalizeWeeks(source.weeks, totalWeeks);
          if (weeks.length === 0) {
            continue;
          }
          const course: Course = copyCourse(source, weeks);
          const key: string = signature(course);
          if (knownIds.has(course.id) || knownSignatures.has(key)) {
            continue;
          }
          knownIds.add(course.id);
          knownSignatures.add(key);
          await TimetableRepository.saveCourse(context, course, tx);
          added++;
        }
        return added;
      });
  }
}
