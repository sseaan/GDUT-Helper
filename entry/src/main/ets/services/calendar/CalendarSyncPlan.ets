import { calendarManager } from '@kit.CalendarKit';
import { stableHash } from '../../common/StableHash';
import { AgendaIndex, AgendaItem, AgendaKind } from '../../domain/agenda/AgendaEngine';
import { Course, CourseException, Event, Semester } from '../../domain/model/TimetableModels';

export const CALENDAR_MARKER: string = 'GDUT Helper';
const DAYS_AHEAD: number = 21;
const MAX_EVENTS: number = 80;

export interface CalendarEventDraft {
  title: string;
  startTime: number;
  endTime: number;
  isAllDay: boolean;
  location: string;
  description: string;
  reminderTime: number[];
}

export interface DesiredCalendarEvent {
  key: string;
  fingerprint: string;
  draft: CalendarEventDraft;
}

function eventTitle(item: AgendaItem): string {
  if (item.course !== null && item.course.name.length > 0) {
    return item.course.name;
  }
  return item.title;
}

function eventDescription(item: AgendaItem): string {
  const parts: string[] = [];
  if (item.location.length > 0) {
    parts.push(item.location);
  }
  if (item.course !== null && item.course.teacher.length > 0) {
    parts.push(item.course.teacher);
  }
  parts.push(CALENDAR_MARKER);
  return parts.join(' · ');
}

function businessKey(item: AgendaItem): string {
  if (item.course !== null) {
    // exceptionId 会随重新生成的调课/停课记录变化，业务键只保留课程与周次。
    return `course:${item.course.courseId}:${item.course.week}`;
  }
  if (item.event !== null) {
    return `event:${item.event.id}`;
  }
  return `item:${item.id}`;
}

function fingerprint(
  title: string,
  startTime: number,
  endTime: number,
  isAllDay: boolean,
  location: string,
  description: string,
  reminderTime: number[]
): string {
  return stableHash(JSON.stringify([
    title, startTime, endTime, isAllDay ? 1 : 0, location, description, reminderTime.join(',')
  ]));
}

export function fingerprintOfDraft(draft: CalendarEventDraft): string {
  return fingerprint(draft.title, draft.startTime, draft.endTime, draft.isAllDay,
    draft.location, draft.description, draft.reminderTime);
}

export function fingerprintOfEvent(event: calendarManager.Event): string {
  const title: string = typeof event.title === 'string' ? event.title : '';
  const startTime: number = typeof event.startTime === 'number' ? event.startTime : 0;
  const endTime: number = typeof event.endTime === 'number' ? event.endTime : 0;
  const location: string = event.location !== undefined && event.location !== null &&
    typeof event.location.location === 'string' ? event.location.location : '';
  const description: string = typeof event.description === 'string' ? event.description : '';
  const reminders: number[] = [];
  if (Array.isArray(event.reminderTime)) {
    for (const value of event.reminderTime) {
      if (typeof value === 'number') {
        reminders.push(value);
      }
    }
  }
  return fingerprint(title, startTime, endTime, event.isAllDay === true, location, description, reminders);
}

export function isOwnedEvent(event: calendarManager.Event): boolean {
  return typeof event.description === 'string' &&
    event.description.indexOf(CALENDAR_MARKER) >= 0;
}

export function toSystemEvent(draft: CalendarEventDraft, id: number): calendarManager.Event {
  const event: calendarManager.Event = {
    type: calendarManager.EventType.NORMAL,
    title: draft.title,
    startTime: draft.startTime,
    endTime: draft.endTime,
    isAllDay: draft.isAllDay,
    location: { location: draft.location },
    description: draft.description,
    reminderTime: draft.reminderTime.slice()
  };
  if (id > 0) {
    event.id = id;
  }
  return event;
}

export function buildDesired(
  courses: Course[],
  exceptions: CourseException[],
  events: Event[],
  semester: Semester
): DesiredCalendarEvent[] {
  const desired: DesiredCalendarEvent[] = [];
  const seenKeys: Set<string> = new Set<string>();
  const today: Date = new Date();
  const index: AgendaIndex = new AgendaIndex(courses, exceptions, events, semester);
  for (let offset = 0; offset < DAYS_AHEAD && desired.length < MAX_EVENTS; offset++) {
    const date: Date = new Date(Date.UTC(today.getFullYear(), today.getMonth(), today.getDate() + offset));
    const items: AgendaItem[] = index.forDate(date);
    for (const item of items) {
      if (desired.length >= MAX_EVENTS) {
        break;
      }
      const key: string = businessKey(item);
      if (seenKeys.has(key)) {
        continue;
      }
      const draft: CalendarEventDraft = {
        title: eventTitle(item),
        startTime: item.startTime,
        endTime: item.endTime,
        isAllDay: item.allDay,
        location: item.location,
        description: eventDescription(item),
        reminderTime: [item.kind === AgendaKind.EXAM ? 30 : 10]
      };
      seenKeys.add(key);
      desired.push({ key, fingerprint: fingerprintOfDraft(draft), draft });
    }
  }
  return desired;
}
