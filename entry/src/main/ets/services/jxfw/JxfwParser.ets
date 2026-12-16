import {
  JxfwError,
  JxfwErrorKind,
  JxfwExam,
  JxfwLesson,
  JxfwWeek,
  JxfwWeekDay,
  JxfwWeekLesson
} from './JxfwModels';

interface LessonRaw {
  kcmc?: string;
  kcbh?: string;
  jxbmc?: string;
  jcdm2?: string;
  zcs?: string;
  xq?: string;
  jxcdmcs?: string;
  teaxms?: string;
  kcrwdm?: string;
  sknrjj?: string;
}

interface WeekLessonRaw {
  kcmc?: string;
  kcbh?: string;
  jxbmc?: string;
  jcdm2?: string;
  xq?: string;
  jxcdmc?: string;
  teaxms?: string;
  zc?: string;
  sknrjj?: string;
}

interface WeekDayRaw {
  rq?: string;
  xq?: string;
  xqmc?: string;
}

interface ExamRaw {
  ksrcdm?: string;
  kcmc?: string;
  kcbh?: string;
  ksrq?: string;
  kssj?: string;
  zc?: string;
  xq?: string;
  jcdm2?: string;
  kscdmc?: string;
  xqmc?: string;
  kslbmc?: string;
  ksaplxmc?: string;
  jkteaxms?: string;
}

interface WeekEnvelope {
  data?: Object[];
}

interface ExamEnvelope {
  total?: number;
  rows?: ExamRaw[];
  error?: string | number | boolean | null;
  success?: boolean | string | number | null;
}

export class JxfwParser {
  static parseLessons(html: string): JxfwLesson[] {
    const clean: string = html.replace(/<!--[\s\S]*?-->/g, '');
    const match: RegExpExecArray | null = /var\s+kbxx\s*=\s*(\[[\s\S]*?\]);/.exec(clean);
    if (match === null) {
      throw new JxfwError('教务课表数据格式异常', JxfwErrorKind.PROTOCOL);
    }
    let raw: Object[];
    try {
      const parsed: Object = JSON.parse(match[1]) as Object;
      if (!Array.isArray(parsed)) {
        throw new JxfwError('教务课表数据格式异常', JxfwErrorKind.PROTOCOL);
      }
      raw = parsed as Object[];
    } catch (error) {
      if (error instanceof JxfwError) {
        throw error;
      }
      throw new JxfwError('教务课表数据解析失败', JxfwErrorKind.PROTOCOL);
    }
    const lessons: JxfwLesson[] = [];
    for (const entry of raw) {
      if (entry === null || entry === undefined || typeof entry !== 'object' || Array.isArray(entry)) {
        throw new JxfwError('教务课表包含无效课程记录', JxfwErrorKind.PROTOCOL);
      }
      const item: LessonRaw = entry as LessonRaw;
      const kcmc: string = JxfwParser.requiredText(item.kcmc, '教务课表缺少课程名称');
      const jcdm2: string = JxfwParser.requiredText(item.jcdm2, '教务课表缺少节次');
      const zcs: string = JxfwParser.requiredText(item.zcs, '教务课表缺少周次');
      const xq: string = JxfwParser.requiredText(item.xq, '教务课表缺少星期');
      if (!JxfwParser.validNumberList(jcdm2, 1, 12) || !JxfwParser.validNumberList(zcs, 1, 30)) {
        throw new JxfwError('教务课表的节次或周次格式无效', JxfwErrorKind.PROTOCOL);
      }
      if (!/^\d+$/.test(xq.trim())) {
        throw new JxfwError('教务课表的星期格式无效', JxfwErrorKind.PROTOCOL);
      }
      const weekday: number = Number.parseInt(xq.trim(), 10);
      if (weekday < 1 || weekday > 7) {
        throw new JxfwError('教务课表的星期超出范围', JxfwErrorKind.PROTOCOL);
      }
      lessons.push({
        kcmc: kcmc,
        kcbh: item.kcbh ?? '',
        jxbmc: item.jxbmc ?? '',
        jcdm2: jcdm2,
        zcs: zcs,
        xq: xq,
        jxcdmcs: item.jxcdmcs ?? '',
        teaxms: item.teaxms ?? '',
        kcrwdm: item.kcrwdm ?? '',
        sknrjj: JxfwParser.cleanContent(item.sknrjj ?? '')
      });
    }
    return lessons;
  }

  static parseWeek(json: string): JxfwWeek {
    try {
      const parsed: Object = JSON.parse(json) as Object;
      let raw: Object[] = [];
      if (Array.isArray(parsed)) {
        raw = parsed as Object[];
      } else {
        raw = (parsed as WeekEnvelope).data ?? [];
      }
      if (raw.length < 1) {
        return { lessons: [], days: [] };
      }
      const rawLessons: WeekLessonRaw[] = raw[0] as WeekLessonRaw[];
      const rawDays: WeekDayRaw[] = raw.length > 1 ? raw[1] as WeekDayRaw[] : [];
      const lessons: JxfwWeekLesson[] = [];
      for (const item of rawLessons) {
        if ((item.kcmc ?? '').length === 0) {
          continue;
        }
        lessons.push({
          kcmc: item.kcmc ?? '',
          kcbh: item.kcbh ?? '',
          jxbmc: item.jxbmc ?? '',
          jcdm2: item.jcdm2 ?? '',
          xq: item.xq ?? '',
          jxcdmc: item.jxcdmc ?? '',
          teaxms: item.teaxms ?? '',
          zc: item.zc ?? '',
          sknrjj: JxfwParser.cleanContent(item.sknrjj ?? '')
        });
      }
      const days: JxfwWeekDay[] = [];
      for (const item of rawDays) {
        days.push({ rq: item.rq ?? '', xq: item.xq ?? '', xqmc: item.xqmc ?? '' });
      }
      return { lessons: lessons, days: days };
    } catch (error) {
      return { lessons: [], days: [] };
    }
  }

  static parseExams(json: string): JxfwExam[] {
    let parsed: Object;
    try {
      parsed = JSON.parse(json) as Object;
    } catch (error) {
      throw new JxfwError('教务考试数据解析失败', JxfwErrorKind.PROTOCOL);
    }
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      throw new JxfwError('教务考试数据格式异常', JxfwErrorKind.PROTOCOL);
    }
    const envelope: ExamEnvelope = parsed as ExamEnvelope;
    if (envelope.error !== undefined && envelope.error !== null &&
      (typeof envelope.error !== 'string' || envelope.error.trim().length > 0)) {
      throw new JxfwError('教务考试数据返回异常', JxfwErrorKind.PROTOCOL);
    }
    if (envelope.success !== undefined && envelope.success !== true) {
      throw new JxfwError('教务考试数据返回异常', JxfwErrorKind.PROTOCOL);
    }
    if (typeof envelope.total !== 'number' || !Number.isInteger(envelope.total) ||
      envelope.total < 0) {
      throw new JxfwError('教务考试数据缺少有效的 total', JxfwErrorKind.PROTOCOL);
    }
    if (!Array.isArray(envelope.rows)) {
      throw new JxfwError('教务考试数据缺少有效的 rows', JxfwErrorKind.PROTOCOL);
    }
    const rows: Object[] = envelope.rows as Object[];
    if (rows.length !== envelope.total) {
      throw new JxfwError('教务考试数据分页不完整', JxfwErrorKind.PROTOCOL);
    }
    const exams: JxfwExam[] = [];
    const seenIds: string[] = [];
    for (const entry of rows) {
      if (entry === null || entry === undefined || typeof entry !== 'object' || Array.isArray(entry)) {
        throw new JxfwError('教务考试数据包含无效记录', JxfwErrorKind.PROTOCOL);
      }
      const row: ExamRaw = entry as ExamRaw;
      const ksrcdm: string = JxfwParser.requiredText(row.ksrcdm, '教务考试缺少考试编号').trim();
      const kcmc: string = JxfwParser.requiredText(row.kcmc, '教务考试缺少课程名称');
      const ksrq: string = JxfwParser.requiredText(row.ksrq, '教务考试缺少考试日期').trim();
      const kssj: string = JxfwParser.requiredText(row.kssj, '教务考试缺少考试时间').trim();
      if (seenIds.indexOf(ksrcdm) >= 0) {
        throw new JxfwError('教务考试数据存在重复记录', JxfwErrorKind.PROTOCOL);
      }
      seenIds.push(ksrcdm);
      const times: number[] = JxfwParser.examTimes(ksrq, kssj);
      if (times[0] <= 0 || times[1] <= times[0]) {
        throw new JxfwError('教务考试时间无效', JxfwErrorKind.PROTOCOL);
      }
      exams.push({
        ksrcdm: ksrcdm,
        kcmc: kcmc,
        kcbh: row.kcbh ?? '',
        ksrq: ksrq,
        kssj: kssj,
        zc: row.zc ?? '',
        xq: row.xq ?? '',
        jcdm2: row.jcdm2 ?? '',
        kscdmc: row.kscdmc ?? '',
        xqmc: row.xqmc ?? '',
        kslbmc: row.kslbmc ?? '',
        ksaplxmc: row.ksaplxmc ?? '',
        jkteaxms: row.jkteaxms ?? ''
      });
    }
    return exams;
  }

  static firstMonday(week: JxfwWeek): string {
    for (const day of week.days) {
      if ((day.xqmc === '1' || day.xq === '1') && /^\d{4}-\d{2}-\d{2}$/.test(day.rq)) {
        return day.rq;
      }
    }
    return '';
  }

  static periods(text: string): number[] {
    return JxfwParser.numberList(text, 1, 12);
  }

  static weeks(text: string): number[] {
    return JxfwParser.numberList(text, 1, 30);
  }

  private static requiredText(value: string | undefined, message: string): string {
    if (typeof value !== 'string' || value.trim().length === 0) {
      throw new JxfwError(message, JxfwErrorKind.PROTOCOL);
    }
    return value;
  }

  private static validNumberList(text: string, min: number, max: number): boolean {
    let tokens: number = 0;
    for (const part of text.split(',')) {
      const token: string = part.trim();
      if (token.length === 0) {
        continue;
      }
      const match: RegExpExecArray | null = /^(\d+)(?:\s*-\s*(\d+))?$/.exec(token);
      if (match === null) {
        return false;
      }
      const start: number = Number.parseInt(match[1], 10);
      const end: number = match[2] !== undefined ? Number.parseInt(match[2], 10) : start;
      if (start < min || start > max || end < min || end > max) {
        return false;
      }
      tokens++;
    }
    return tokens > 0;
  }

  private static clockMinutes(text: string): number {
    const match: RegExpExecArray | null = /^(\d{1,2}):(\d{2})$/.exec(text);
    if (match === null) {
      return -1;
    }
    const hour: number = Number.parseInt(match[1], 10);
    const minute: number = Number.parseInt(match[2], 10);
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) {
      return -1;
    }
    return hour * 60 + minute;
  }

  /** Accepts both "01,02" and "01-04" forms; returns sorted unique values. */
  private static numberList(text: string, min: number, max: number): number[] {
    const result: number[] = [];
    for (const part of text.split(',')) {
      const token: string = part.trim();
      if (token.length === 0) {
        continue;
      }
      const dash: number = token.indexOf('-');
      const start: number = Number.parseInt(dash > 0 ? token.substring(0, dash) : token, 10);
      const end: number = dash > 0 ? Number.parseInt(token.substring(dash + 1), 10) : start;
      if (Number.isNaN(start) || Number.isNaN(end)) {
        continue;
      }
      const from: number = Math.max(min, Math.min(start, end));
      const to: number = Math.min(max, Math.max(start, end));
      for (let value = from; value <= to; value++) {
        if (result.indexOf(value) < 0) {
          result.push(value);
        }
      }
    }
    result.sort((a: number, b: number) => a - b);
    return result;
  }

  static cleanTeacher(text: string): string {
    return text.replace(/\[[^\]]*\]/g, '').trim();
  }

  static normalizeRoom(text: string): string {
    const rooms: string[] = [];
    for (const item of text.split(',')) {
      const room: string = item.trim();
      if (room.length > 0 && rooms.indexOf(room) < 0) {
        rooms.push(room);
      }
    }
    rooms.sort();
    return rooms.join(' / ');
  }

  /** sknrjj is HTML-ish; strip tags/entities before it reaches cards. */
  static cleanContent(value: string): string {
    let text: string = value.replace(/<[^>]*>/g, ' ');
    text = text.replace(/&nbsp;/g, ' ')
      .replace(/&amp;/g, '&')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&quot;/g, '"')
      .replace(/&#39;/g, "'")
      .replace(/&sect;/g, '§')
      .replace(/&hellip;/g, '…')
      .replace(/&mdash;/g, '—')
      .replace(/&ndash;/g, '–');
    text = text.replace(/&#(\d+);/g, (match: string, code: string) => {
      return String.fromCharCode(Number.parseInt(code, 10));
    });
    return text.replace(/\s+/g, ' ').trim();
  }

  /** Remove the class sequence suffix from PE course names: 体育（1）→ 体育. */
  static normalizeCourseName(name: string): string {
    return name.trim().replace(/^体育[（(]\d+[)）]$/, '体育');
  }

  /**
   * Extracts the student name from jxfw pages. Different pages expose it as an
   * input value, a labelled cell, or plain text; try the common shapes and keep
   * only Han-character names so labels such as 学号/性别 are never shown.
   */
  static studentName(html: string): string {
    if (html.length === 0) {
      return '';
    }
    const inputPatterns: RegExp[] = [
      /<input[^>]*(?:id|name)\s*=\s*["'](?:xm|xsxm|sname|studentName|cnname|xm_zh)["'][^>]*value\s*=\s*["']([^"']{2,20})["']/i,
      /<input[^>]*value\s*=\s*["']([^"']{2,20})["'][^>]*(?:id|name)\s*=\s*["'](?:xm|xsxm|sname|studentName|cnname|xm_zh)["']/i,
      /<(?:span|div|td|label)[^>]*(?:id|name)\s*=\s*["'](?:xm|xsxm|sname|studentName|cnname)["'][^>]*>([^<]{2,20})</i
    ];
    for (const pattern of inputPatterns) {
      const match: RegExpExecArray | null = pattern.exec(html);
      if (match !== null) {
        const name: string = JxfwParser.validStudentName(match[1]);
        if (name.length > 0) {
          return name;
        }
      }
    }
    const text: string = html
      .replace(/<script[\s\S]*?<\/script>/gi, ' ')
      .replace(/<style[\s\S]*?<\/style>/gi, ' ')
      .replace(/<!--[\s\S]*?-->/g, ' ')
      .replace(/<[^>]+>/g, ' ')
      .replace(/&nbsp;/g, ' ')
      .replace(/&amp;/g, '&')
      .replace(/\s+/g, ' ');
    const textPatterns: RegExp[] = [
      /(?:学生姓名|姓\s*名)\s*[：:]\s*([\u3400-\u9fff·]{2,12})/,
      /(?:学生姓名|姓\s*名)\s+([\u3400-\u9fff·]{2,12})/,
      /(?:欢迎[您你]?)\s*[：:，,\s]+([\u3400-\u9fff·]{2,12})/
    ];
    for (const pattern of textPatterns) {
      const match: RegExpExecArray | null = pattern.exec(text);
      if (match !== null) {
        const name: string = JxfwParser.validStudentName(match[1]);
        if (name.length > 0) {
          return name;
        }
      }
    }
    return '';
  }

  private static validStudentName(value: string): string {
    const name: string = value.replace(/\s+/g, '').trim();
    if (!/^[\u3400-\u9fff·]{2,12}$/.test(name)) {
      return '';
    }
    const blocked: string[] = ['姓名', '学生姓名', '学号', '性别', '出生', '民族', '学院',
      '专业', '班级', '校区', '学籍', '在读', '欢迎'];
    for (const word of blocked) {
      if (name.includes(word)) {
        return '';
      }
    }
    return name;
  }

  static colorKey(name: string): number {
    let hash: number = 0;
    for (let i = 0; i < name.length; i++) {
      hash = (hash * 31 + name.charCodeAt(i)) & 0x7fffffff;
    }
    return hash % 7;
  }

  static examTimes(date: string, time: string): number[] {
    const dateMatch: RegExpExecArray | null =
      /^(\d{4})-(\d{2})-(\d{2})$/.exec(date.trim());
    if (dateMatch === null) {
      return [0, 0];
    }
    const year: number = Number.parseInt(dateMatch[1], 10);
    const month: number = Number.parseInt(dateMatch[2], 10);
    const day: number = Number.parseInt(dateMatch[3], 10);
    if (year < 1000 || month < 1 || month > 12 || day < 1 || day > 31) {
      return [0, 0];
    }
    const probe: Date = new Date(Date.UTC(year, month - 1, day));
    if (probe.getUTCFullYear() !== year || probe.getUTCMonth() !== month - 1 ||
      probe.getUTCDate() !== day) {
      return [0, 0];
    }
    const parts: string[] = time.trim().split('--');
    if (parts.length !== 2) {
      return [0, 0];
    }
    const start: number = JxfwParser.clockMinutes(parts[0].trim());
    const end: number = JxfwParser.clockMinutes(parts[1].trim());
    if (start < 0 || end <= start) {
      return [0, 0];
    }
    return [
      Date.UTC(year, month - 1, day, Math.floor(start / 60), start % 60),
      Date.UTC(year, month - 1, day, Math.floor(end / 60), end % 60)
    ];
  }
}
