export interface IcsEvent {
  externalId: string;
  title: string;
  startTime: number;
  endTime: number;
  allDay: boolean;
  location: string;
  note: string;
}

export interface IcsParseResult {
  events: IcsEvent[];
  warnings: string[];
}

interface IcsProperty {
  name: string;
  value: string;
  tzid: string;
}

interface ParsedDate {
  time: number;
  allDay: boolean;
}

interface DateParseOutcome {
  parsed: ParsedDate | null;
  unknownTimezone: string;
}

const SHANGHAI_OFFSET_MINUTES: number = 8 * 60;
const HOUR_MS: number = 3600000;
const DAY_MS: number = 86400000;
const DAYS_IN_MONTH: number[] = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];

function unescapeText(value: string): string {
  return value
    .replace(/\\n/gi, '\n')
    .replace(/\\,/g, ',')
    .replace(/\\;/g, ';')
    .replace(/\\\\/g, '\\')
    .trim();
}

function stripQuotes(value: string): string {
  let text: string = value.trim();
  if (text.length >= 2 && text.charAt(0) === '"' && text.charAt(text.length - 1) === '"') {
    text = text.substring(1, text.length - 1).trim();
  }
  return text;
}

/**
 * Returns the fixed UTC offset in minutes for timezones that can be converted
 * reliably, or null for an unknown/ambiguous timezone.
 */
function timezoneOffsetMinutes(raw: string): number | null {
  const tzid: string = stripQuotes(raw);
  if (tzid.length === 0) {
    return 0;
  }
  const key: string = tzid.toLowerCase();
  if (key === 'asia/shanghai' || key === 'asia/chongqing' || key === 'asia/harbin' ||
    key === 'asia/hong_kong' || key === 'asia/macau' || key === 'asia/taipei' ||
    key === 'asia/singapore' || key === 'prc' || key === 'china standard time') {
    return SHANGHAI_OFFSET_MINUTES;
  }
  if (key === 'utc' || key === 'gmt' || key === 'etc/utc' || key === 'etc/gmt' ||
    key === 'z' || key === 'zulu' || key === 'etc/zulu') {
    return 0;
  }
  const etcMatch: RegExpExecArray | null = /^etc\/gmt([+-])(\d{1,2})$/.exec(key);
  if (etcMatch !== null) {
    const hours: number = Number.parseInt(etcMatch[2], 10);
    if (hours > 14) {
      return null;
    }
    // POSIX/IANA Etc/GMT-8 is UTC+8, the sign is reversed.
    const offsetHours: number = etcMatch[1] === '-' ? hours : -hours;
    return offsetHours * 60;
  }
  const offsetMatch: RegExpExecArray | null =
    /^(?:utc|gmt)?([+-])(\d{1,2})(?::?(\d{2}))?$/.exec(key);
  if (offsetMatch !== null) {
    const hours: number = Number.parseInt(offsetMatch[2], 10);
    const minutes: number = offsetMatch[3] === undefined ? 0 : Number.parseInt(offsetMatch[3], 10);
    if (hours > 14 || minutes > 59) {
      return null;
    }
    const sign: number = offsetMatch[1] === '-' ? -1 : 1;
    return sign * (hours * 60 + minutes);
  }
  return null;
}

/**
 * Converts an iCalendar date/time into the RDB convention: UTC epoch
 * milliseconds whose UTC calendar components are the intended wall-clock time.
 * Floating/Shanghai wall times are kept as-is; UTC instants are shown in
 * Asia/Shanghai wall time, matching export and display semantics.
 */
function isValidDateTime(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  second: number
): boolean {
  if (month < 1 || month > 12 || day < 1 || hour < 0 || hour > 23 ||
    minute < 0 || minute > 59 || second < 0 || second > 59) {
    return false;
  }
  let maxDay: number = DAYS_IN_MONTH[month - 1];
  const leap: boolean = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
  if (month === 2 && leap) {
    maxDay = 29;
  }
  return day <= maxDay;
}

function parseDateTime(value: string, tzidRaw: string): DateParseOutcome {
  const text: string = value.trim();
  const compact: RegExpExecArray | null =
    /^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z)?)?$/.exec(text);
  if (compact === null) {
    return { parsed: null, unknownTimezone: '' };
  }
  const year: number = Number.parseInt(compact[1], 10);
  const monthNumber: number = Number.parseInt(compact[2], 10);
  const day: number = Number.parseInt(compact[3], 10);
  const dateOnly: boolean = compact[4] === undefined;
  const hour: number = dateOnly ? 0 : Number.parseInt(compact[4], 10);
  const minute: number = dateOnly ? 0 : Number.parseInt(compact[5], 10);
  const second: number = dateOnly ? 0 : Number.parseInt(compact[6], 10);
  if (!isValidDateTime(year, monthNumber, day, hour, minute, second)) {
    return { parsed: null, unknownTimezone: '' };
  }
  const month: number = monthNumber - 1;
  const base: number = Date.UTC(year, month, day, hour, minute, second);
  if (dateOnly) {
    return { parsed: { time: base, allDay: true }, unknownTimezone: '' };
  }
  if (compact[7] === 'Z') {
    return {
      parsed: { time: base + SHANGHAI_OFFSET_MINUTES * 60000, allDay: false },
      unknownTimezone: ''
    };
  }
  const tzid: string = stripQuotes(tzidRaw);
  if (tzid.length === 0) {
    return { parsed: { time: base, allDay: false }, unknownTimezone: '' };
  }
  const offsetMinutes: number | null = timezoneOffsetMinutes(tzid);
  if (offsetMinutes === null) {
    return { parsed: null, unknownTimezone: tzid };
  }
  const shanghaiWall: number = base + (SHANGHAI_OFFSET_MINUTES - offsetMinutes) * 60000;
  return { parsed: { time: shanghaiWall, allDay: false }, unknownTimezone: '' };
}

function parseDuration(value: string): number {
  const text: string = value.trim().toUpperCase();
  if (text.length === 0) {
    return 0;
  }
  const match: RegExpExecArray | null =
    /^P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$/.exec(text);
  if (match === null) {
    return 0;
  }
  const weeks: number = match[1] === undefined ? 0 : Number.parseInt(match[1], 10);
  const days: number = match[2] === undefined ? 0 : Number.parseInt(match[2], 10);
  const hours: number = match[3] === undefined ? 0 : Number.parseInt(match[3], 10);
  const minutes: number = match[4] === undefined ? 0 : Number.parseInt(match[4], 10);
  const seconds: number = match[5] === undefined ? 0 : Number.parseInt(match[5], 10);
  return (((weeks * 7 + days) * 24 + hours) * 60 * 60 + minutes * 60 + seconds) * 1000;
}

function shortHash(value: string): string {
  let hash: number = 5381;
  for (let i = 0; i < value.length; i++) {
    hash = ((hash << 5) + hash) + value.charCodeAt(i);
    hash = hash & 0x7fffffff;
  }
  return hash.toString(16);
}

function parsePropertyLine(line: string): IcsProperty | null {
  const firstColon: number = line.indexOf(':');
  if (firstColon <= 0) {
    return null;
  }
  const initialName: string = line.substring(0, firstColon).split(';')[0].trim().toUpperCase();
  let colon: number = firstColon;
  if (initialName === 'DTSTART' || initialName === 'DTEND') {
    const lastColon: number = line.lastIndexOf(':');
    if (lastColon > 0) {
      colon = lastColon;
    }
  }
  const left: string = line.substring(0, colon);
  const value: string = line.substring(colon + 1);
  const parts: string[] = left.split(';');
  const name: string = parts[0].trim().toUpperCase();
  let tzid: string = '';
  for (let i = 1; i < parts.length; i++) {
    const part: string = parts[i];
    const eq: number = part.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    const key: string = part.substring(0, eq).trim().toUpperCase();
    if (key === 'TZID') {
      tzid = stripQuotes(part.substring(eq + 1));
    }
  }
  return { name: name, value: value, tzid: tzid };
}

export class IcsParser {
  static parse(source: string): IcsParseResult {
    const events: IcsEvent[] = [];
    const warnings: string[] = [];
    const unfolded: string = source.replace(/\r?\n[ \t]/g, '');
    const lines: string[] = unfolded.split(/\r?\n/);
    let inEvent: boolean = false;
    let nestedDepth: number = 0;
    let properties: Map<string, IcsProperty> = new Map<string, IcsProperty>();

    const flush = (): void => {
      const statusProperty: IcsProperty | undefined = properties.get('STATUS');
      const status: string = statusProperty === undefined
        ? '' : statusProperty.value.trim().toUpperCase();
      if (status === 'CANCELLED') {
        return;
      }
      const summaryProperty: IcsProperty | undefined = properties.get('SUMMARY');
      const title: string = unescapeText(summaryProperty === undefined ? '' : summaryProperty.value);
      if (title.length === 0) {
        warnings.push('跳过缺少 SUMMARY 的事件');
        return;
      }
      const startProperty: IcsProperty | undefined = properties.get('DTSTART');
      if (startProperty === undefined) {
        warnings.push(`跳过时间无效的事件：${title}`);
        return;
      }
      const startOutcome: DateParseOutcome = parseDateTime(startProperty.value, startProperty.tzid);
      if (startOutcome.unknownTimezone.length > 0) {
        warnings.push(`跳过未知时区的事件：${title}（${startOutcome.unknownTimezone}）`);
        return;
      }
      if (startOutcome.parsed === null) {
        warnings.push(`跳过时间无效的事件：${title}`);
        return;
      }
      const start: ParsedDate = startOutcome.parsed;
      const allDay: boolean = start.allDay;
      let end: number = 0;
      const endProperty: IcsProperty | undefined = properties.get('DTEND');
      if (endProperty !== undefined && endProperty.value.trim().length > 0) {
        let endTzid: string = endProperty.tzid;
        if (endTzid.length === 0 && startProperty.tzid.length > 0 &&
          !endProperty.value.trim().endsWith('Z') && !/^\d{8}$/.test(endProperty.value.trim())) {
          endTzid = startProperty.tzid;
        }
        const endOutcome: DateParseOutcome = parseDateTime(endProperty.value, endTzid);
        if (endOutcome.unknownTimezone.length > 0) {
          warnings.push(`跳过未知时区的事件：${title}（${endOutcome.unknownTimezone}）`);
          return;
        }
        if (endOutcome.parsed !== null) {
          end = endOutcome.parsed.time;
        }
      }
      if (end <= start.time) {
        const durationProperty: IcsProperty | undefined = properties.get('DURATION');
        const duration: number = durationProperty === undefined ? 0 : parseDuration(durationProperty.value);
        end = duration > 0 ? start.time + duration : (allDay ? start.time + DAY_MS : start.time + HOUR_MS);
      }
      const uidProperty: IcsProperty | undefined = properties.get('UID');
      const uid: string = unescapeText(uidProperty === undefined ? '' : uidProperty.value);
      const externalId: string = `ics:${uid.length > 0 ? uid : shortHash(`${title}|${start.time}`)}`;
      const locationProperty: IcsProperty | undefined = properties.get('LOCATION');
      const descriptionProperty: IcsProperty | undefined = properties.get('DESCRIPTION');
      events.push({
        externalId: externalId,
        title: title,
        startTime: start.time,
        endTime: end,
        allDay: allDay,
        location: unescapeText(locationProperty === undefined ? '' : locationProperty.value),
        note: unescapeText(descriptionProperty === undefined ? '' : descriptionProperty.value)
      });
    };

    for (const rawLine of lines) {
      const line: string = rawLine.trim();
      const upper: string = line.toUpperCase();
      if (upper === 'BEGIN:VEVENT') {
        inEvent = true;
        nestedDepth = 0;
        properties = new Map<string, IcsProperty>();
        continue;
      }
      if (!inEvent) {
        continue;
      }
      if (upper.startsWith('BEGIN:')) {
        nestedDepth++;
        continue;
      }
      if (upper.startsWith('END:')) {
        if (upper === 'END:VEVENT') {
          if (nestedDepth === 0) {
            flush();
          }
          inEvent = false;
          nestedDepth = 0;
        } else if (nestedDepth > 0) {
          nestedDepth--;
        }
        continue;
      }
      if (nestedDepth > 0) {
        continue;
      }
      const property: IcsProperty | null = parsePropertyLine(line);
      if (property === null) {
        continue;
      }
      if (property.name === 'DTSTART' || property.name === 'DTEND' || property.name === 'DURATION' ||
        property.name === 'STATUS' || property.name === 'SUMMARY' || property.name === 'LOCATION' ||
        property.name === 'DESCRIPTION' || property.name === 'UID') {
        properties.set(property.name, property);
      }
    }
    return { events: events, warnings: warnings };
  }
}
