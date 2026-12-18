import { Event } from '../../domain/model/TimetableModels';
import { ErkeActivity } from './ErkeModels';
import { formatErkePeriods, toErkeBusinessTimestamp } from './ErkeLogic';

export const ERKE_SCHEDULE_PREFIX: string = 'erke-activity/';
export const ERKE_SCHEDULE_REMINDER_MINUTES: number = 30;
const ALL_DAY_THRESHOLD_MS: number = 3 * 60 * 60 * 1000;

export enum ErkeScheduleReason {
  OK = 'OK',
  DUPLICATE = 'DUPLICATE',
  INVALID_TIME = 'INVALID_TIME'
}

/** 本地日程事件（额外携带 30 分钟提醒常量，供调用方展示/后续系统日历使用）。 */
export interface ErkeScheduleEvent extends Event {
  reminderMinutes: number;
}

export interface ErkeScheduleChangeSet {
  create: boolean;
  duplicate: boolean;
  reason: ErkeScheduleReason;
  event: ErkeScheduleEvent | null;
  existingId: string;
}

export interface ErkeScheduleResult {
  added: boolean;
  duplicate: boolean;
  event: ErkeScheduleEvent | null;
  eventId: string;
}

export function erkeActivityEventId(activityId: number): string {
  return `${ERKE_SCHEDULE_PREFIX}${activityId}`;
}

function sameShanghaiDay(startBusinessMs: number, endBusinessMs: number): boolean {
  const start: Date = new Date(startBusinessMs);
  const end: Date = new Date(endBusinessMs);
  return start.getUTCFullYear() === end.getUTCFullYear() &&
    start.getUTCMonth() === end.getUTCMonth() &&
    start.getUTCDate() === end.getUTCDate();
}

/**
 * 构造确定性的本地日程事件：
 * - ID 固定为 `erke-activity/<id>`；
 * - 跨天或时长超过 3 小时自动按全天事件处理；
 * - 备注包含地点、主办方与学时；source=IMPORT；
 * - 提醒常量 30 分钟。
 */
export function buildErkeScheduleEvent(activity: ErkeActivity,
  semesterId: string): ErkeScheduleEvent | null {
  if (semesterId.trim().length === 0) {
    return null;
  }
  const startEpoch: number = activity.startTimeMs;
  const endEpoch: number = activity.endTimeMs;
  if (startEpoch <= 0 || endEpoch <= 0 || endEpoch <= startEpoch) {
    return null;
  }
  const startBusiness: number = toErkeBusinessTimestamp(startEpoch);
  const endBusiness: number = toErkeBusinessTimestamp(endEpoch);
  const duration: number = endEpoch - startEpoch;
  const allDay: boolean = !sameShanghaiDay(startBusiness, endBusiness) ||
    duration > ALL_DAY_THRESHOLD_MS;
  let eventStart: number = startBusiness;
  let eventEnd: number = endBusiness;
  if (allDay) {
    const startDate: Date = new Date(startBusiness);
    const endDate: Date = new Date(endBusiness);
    eventStart = Date.UTC(startDate.getUTCFullYear(), startDate.getUTCMonth(),
      startDate.getUTCDate(), 0, 0, 0, 0);
    eventEnd = Date.UTC(endDate.getUTCFullYear(), endDate.getUTCMonth(),
      endDate.getUTCDate(), 23, 59, 0, 0);
  }
  const title: string = activity.name.trim().length > 0 ? activity.name.trim() : '第二课堂活动';
  const noteParts: string[] = [];
  if (activity.address.trim().length > 0) {
    noteParts.push(`地点：${activity.address.trim()}`);
  }
  if (activity.host.trim().length > 0) {
    noteParts.push(`主办：${activity.host.trim()}`);
  }
  noteParts.push(`学时：${formatErkePeriods(activity.periods)}`);
  if (activity.isLabour) {
    noteParts.push('劳动学时');
  }
  noteParts.push('第二课堂活动');
  const eventId: string = erkeActivityEventId(activity.id);
  return {
    id: eventId,
    semesterId: semesterId.trim(),
    title: title,
    startTime: eventStart,
    endTime: eventEnd,
    allDay: allDay,
    location: activity.address.trim(),
    note: noteParts.join(' · '),
    category: 'GENERAL',
    source: 'IMPORT',
    externalId: eventId,
    createdAt: 0,
    updatedAt: 0,
    reminderMinutes: ERKE_SCHEDULE_REMINDER_MINUTES
  };
}

/** 先按确定性 ID / externalId 去重，再判断时间是否可生成事件。 */
export function buildErkeScheduleChangeSet(activity: ErkeActivity, semesterId: string,
  existingEvents: Event[]): ErkeScheduleChangeSet {
  const eventId: string = erkeActivityEventId(activity.id);
  for (const existing of existingEvents) {
    if (existing.id === eventId ||
      (existing.externalId.length > 0 && existing.externalId === eventId)) {
      return {
        create: false,
        duplicate: true,
        reason: ErkeScheduleReason.DUPLICATE,
        event: null,
        existingId: existing.id
      };
    }
  }
  const event: ErkeScheduleEvent | null = buildErkeScheduleEvent(activity, semesterId);
  if (event === null) {
    return {
      create: false,
      duplicate: false,
      reason: ErkeScheduleReason.INVALID_TIME,
      event: null,
      existingId: ''
    };
  }
  return {
    create: true,
    duplicate: false,
    reason: ErkeScheduleReason.OK,
    event: event,
    existingId: ''
  };
}
