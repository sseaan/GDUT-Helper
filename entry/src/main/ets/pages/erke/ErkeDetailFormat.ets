import {
  ErkeActivity,
  ErkeActivityDetail,
  ErkeActivityVisualState,
  ErkeApplyState,
  ErkeParticipateRecord
} from '../../services/erke/ErkeModels';
import {
  erkeVisualStateLabel,
  formatErkeDateTime,
  formatErkePeriods,
  parseErkeDateTime,
  resolveErkeActivityVisualState,
  resolveErkeApplyState
} from '../../services/erke/ErkeLogic';

export interface ErkeDetailInfoRow {
  label: string;
  value: string;
}

export interface ErkeDetailInfoSections {
  core: ErkeDetailInfoRow[];
  extra: ErkeDetailInfoRow[];
}

export interface ErkeDetailRecordLine {
  key: string;
  text: string;
}

const EMPTY_PLACEHOLDERS: string[] = [
  'null', 'undefined', 'nil', 'n/a', 'na', 'none', '[object object]',
  '-', '--', '—', '–', '暂无', '暂无数据', '暂无内容', '待定', '未定', '待公布',
  '尚未公布', '未知', '无', '未提供'
];

function stripErkeHtml(text: string): string {
  let result: string = text.replace(/<script[\s\S]*?<\/script>/gi, ' ');
  result = result.replace(/<style[\s\S]*?<\/style>/gi, ' ');
  result = result.replace(/<!--[\s\S]*?-->/g, ' ');
  result = result.replace(/<\s*br\s*\/?\s*>/gi, '\n');
  result = result.replace(/<\s*\/\s*(?:p|div|li|tr|h[1-6]|section|article|blockquote|pre)\s*>/gi, '\n');
  result = result.replace(/<\s*li[^>]*>/gi, '\n· ');
  result = result.replace(/<\s*(?:p|div|section|article|blockquote|pre|ul|ol|table|thead|tbody|tr)[^>]*>/gi, '\n');
  result = result.replace(/<\/?[a-zA-Z][^<>]*>/g, ' ');
  return result;
}

function decodeErkeEntities(text: string): string {
  let result: string = text
    .replace(/&amp;/gi, '&')
    .replace(/&nbsp;/gi, ' ')
    .replace(/&ensp;/gi, ' ')
    .replace(/&emsp;/gi, ' ')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&quot;/gi, '"')
    .replace(/&apos;|&#39;/gi, "'")
    .replace(/&hellip;/gi, '…')
    .replace(/&mdash;/gi, '—')
    .replace(/&ndash;/gi, '–')
    .replace(/&ldquo;/gi, '“')
    .replace(/&rdquo;/gi, '”')
    .replace(/&lsquo;/gi, '‘')
    .replace(/&rsquo;/gi, '’')
    .replace(/&middot;/gi, '·')
    .replace(/&sect;/gi, '§');
  result = result.replace(/&#x([0-9a-fA-F]+);/g, (match: string, code: string) => {
    const value: number = Number.parseInt(code, 16);
    return Number.isFinite(value) && value > 0 && value <= 0xFFFF ? String.fromCharCode(value) : ' ';
  });
  result = result.replace(/&#(\d+);/g, (match: string, code: string) => {
    const value: number = Number.parseInt(code, 10);
    return Number.isFinite(value) && value > 0 && value <= 0xFFFF ? String.fromCharCode(value) : ' ';
  });
  return result;
}

function stripErkeNamespaces(text: string): string {
  let result: string = text.replace(
    /\b(?:App|Illuminate|Laravel|Symfony|Gdut|Erke)(?:\\{1,2}[A-Za-z_][A-Za-z0-9_]*)+\b/g, ' ');
  result = result.replace(/\b[A-Z][A-Za-z0-9_]*(?:\\{1,2}[A-Z][A-Za-z0-9_]*)+\b/g, ' ');
  result = result.replace(/\\{2,}/g, ' ');
  return result;
}

function isPlaceholderToken(text: string): boolean {
  const token: string = text.trim().toLowerCase();
  if (token.length === 0) {
    return true;
  }
  if (EMPTY_PLACEHOLDERS.indexOf(token) >= 0) {
    return true;
  }
  return /^[\-—–_=~·.。\s]+$/.test(token);
}

/**
 * 清洗二课接口文本：移除 HTML 标签/实体、脚本样式、命名空间与常见占位符。
 * `multiline` 用于详情正文，保留段落换行。
 */
export function cleanErkeDetailText(value: string, multiline: boolean = false): string {
  if (typeof value !== 'string' || value.length === 0) {
    return '';
  }
  let text: string = value.replace(/\r\n?/g, '\n');
  text = stripErkeHtml(text);
  text = decodeErkeEntities(text);
  text = stripErkeHtml(text);
  text = stripErkeNamespaces(text);
  text = text.replace(/[\u200B-\u200D\uFEFF]/g, '');
  if (multiline) {
    const lines: string[] = [];
    for (const rawLine of text.split('\n')) {
      const line: string = rawLine.replace(/[ \t\u00A0]+/g, ' ').trim();
      if (line.length === 0) {
        if (lines.length > 0 && lines[lines.length - 1].length > 0) {
          lines.push('');
        }
      } else {
        lines.push(line);
      }
    }
    while (lines.length > 0 && lines[lines.length - 1].length === 0) {
      lines.pop();
    }
    text = lines.join('\n');
  } else {
    text = text.replace(/\s+/g, ' ').trim();
  }
  const normalized: string = text.trim();
  if (normalized.length === 0 || isPlaceholderToken(normalized)) {
    return '';
  }
  return normalized;
}

/** 仅保留自然中文文本，屏蔽后端枚举/代码原样展示。 */
export function cleanErkeNaturalText(value: string): string {
  const cleaned: string = cleanErkeDetailText(value, false);
  if (cleaned.length === 0) {
    return '';
  }
  return /[\u3400-\u9FFF]/.test(cleaned) ? cleaned : '';
}

export function erkeDetailContentText(value: string): string {
  return cleanErkeDetailText(value, true);
}

export function isErkeDetailContentLong(text: string): boolean {
  if (text.length > 220) {
    return true;
  }
  return text.split('\n').length > 6;
}

export function formatErkeDetailDateTime(ms: number,
  fallbackText: string = '', fallbackIso: string = ''): string {
  const fromMs: string = formatErkeDateTime(ms, '');
  if (fromMs.length > 0) {
    return fromMs;
  }
  const candidates: string[] = [fallbackText, fallbackIso];
  for (const candidate of candidates) {
    const cleaned: string = cleanErkeDetailText(candidate, false);
    if (cleaned.length === 0) {
      continue;
    }
    if (/^0{4}[-/]0{1,2}[-/]0{1,2}/.test(cleaned)) {
      continue;
    }
    const parsed: number = parseErkeDateTime(cleaned);
    if (parsed > 0) {
      const normalized: string = formatErkeDateTime(parsed, '');
      if (normalized.length > 0) {
        return normalized;
      }
    }
    return cleaned;
  }
  return '';
}

export function erkeDetailActivityTimeText(activity: ErkeActivity): string {
  const start: string = formatErkeDetailDateTime(activity.startTimeMs,
    activity.startTimeText, activity.startTimeIso);
  const end: string = formatErkeDetailDateTime(activity.endTimeMs,
    activity.endTimeText, activity.endTimeIso);
  if (start.length > 0 && end.length > 0) {
    const sameDay: boolean =
      /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}/.test(start) &&
      /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}/.test(end) &&
      start.substring(0, 10) === end.substring(0, 10);
    if (sameDay) {
      return `${start} ~ ${end.substring(11, 16)}`;
    }
    return `${start} ~ ${end}`;
  }
  if (start.length > 0) {
    return `${start} 开始`;
  }
  if (end.length > 0) {
    return `${end} 结束`;
  }
  return '';
}

export function erkeActivityApplyTimeText(activity: ErkeActivity): string {
  const start: string = formatErkeDetailDateTime(activity.applyStartTimeMs,
    activity.applyStartTimeText, activity.applyStartTimeIso);
  const end: string = formatErkeDetailDateTime(activity.applyEndTimeMs,
    activity.applyEndTimeText, activity.applyEndTimeIso);
  if (start.length > 0 && end.length > 0) {
    return `${start} ~ ${end}`;
  }
  if (start.length > 0) {
    return `${start} 开始`;
  }
  if (end.length > 0) {
    return `截止 ${end}`;
  }
  return '';
}

export function erkeActivityDetailMetaText(activity: ErkeActivity): string {
  const parts: string[] = [];
  if (activity.periods > 0) {
    parts.push(`${formatErkePeriods(activity.periods)} 学时`);
  } else {
    parts.push('学时未提供');
  }
  if (activity.isLabour) {
    parts.push('劳动学时');
  }
  if (activity.isApplyNeedAudit) {
    parts.push('报名需审核');
  }
  return parts.join(' · ');
}

export function erkeActivityDetailVisualLabel(activity: ErkeActivity, now: number): string {
  if (activity.startTimeMs <= 0) {
    return '';
  }
  return erkeVisualStateLabel(resolveErkeActivityVisualState(activity, now));
}

export function erkeDetailCapacityText(activity: ErkeActivity): string {
  const parts: string[] = [];
  if (activity.capacity > 0) {
    const enrolled: number = activity.enrolled > 0 ? activity.enrolled : 0;
    parts.push(`已报名 ${enrolled} / ${activity.capacity} 人`);
  } else if (activity.enrolled > 0) {
    parts.push(`已报名 ${activity.enrolled} 人`);
  } else {
    parts.push('未提供');
  }
  const applyType: string = cleanErkeNaturalText(activity.applyType);
  if (applyType.length > 0) {
    parts.push(applyType);
  }
  return parts.join(' · ');
}

export function buildErkeDetailInfoSections(detail: ErkeActivityDetail,
  now: number): ErkeDetailInfoSections {
  const core: ErkeDetailInfoRow[] = [];
  const extra: ErkeDetailInfoRow[] = [];
  const activity: ErkeActivity = detail.activity;

  const timeText: string = erkeDetailActivityTimeText(activity);
  core.push({ label: '时间', value: timeText.length > 0 ? timeText : '时间待定' });
  const address: string = cleanErkeDetailText(activity.address, false);
  core.push({ label: '地点', value: address.length > 0 ? address : '未提供' });
  const host: string = cleanErkeDetailText(activity.host, false);
  core.push({ label: '主办', value: host.length > 0 ? host : '未提供' });

  const visualState: ErkeActivityVisualState =
    resolveErkeActivityVisualState(activity, now);
  const applyState: ErkeApplyState =
    resolveErkeApplyState(activity, now, detail.isApplied);
  const keepQuotaInCore: boolean = applyState === ErkeApplyState.CAN_APPLY &&
    (visualState === ErkeActivityVisualState.ONGOING ||
      visualState === ErkeActivityVisualState.UPCOMING);
  const capacityRow: ErkeDetailInfoRow = {
    label: '名额',
    value: erkeDetailCapacityText(activity)
  };
  if (keepQuotaInCore) {
    core.push(capacityRow);
  } else {
    extra.push(capacityRow);
  }
  const applyTime: string = erkeActivityApplyTimeText(activity);
  extra.push({ label: '报名时间', value: applyTime.length > 0 ? applyTime : '未提供' });

  const groupName: string = cleanErkeDetailText(activity.groupName, false);
  core.push({ label: '分类', value: groupName.length > 0 ? groupName : '未提供' });
  const department: string = cleanErkeDetailText(detail.departmentName, false);
  if (department.length > 0) {
    extra.push({ label: '部门', value: department });
  }
  const colleges: string[] = [];
  for (const college of detail.colleges) {
    const cleaned: string = cleanErkeDetailText(college, false);
    if (cleaned.length > 0 && colleges.indexOf(cleaned) < 0) {
      colleges.push(cleaned);
    }
  }
  if (colleges.length > 0) {
    extra.push({ label: '面向学院', value: colleges.join('、') });
  }

  const way: string = cleanErkeNaturalText(detail.participateWay);
  const type: string = cleanErkeNaturalText(detail.participateType);
  const wayParts: string[] = [];
  if (way.length > 0) {
    wayParts.push(way);
  }
  if (type.length > 0) {
    wayParts.push(type);
  }
  if (wayParts.length > 0) {
    extra.push({ label: '参与方式', value: wayParts.join(' · ') });
  }
  if (detail.isLocationLimit) {
    extra.push({ label: '地点限制', value: '仅限指定地点参与' });
  }
  return { core: core, extra: extra };
}

export function buildErkeDetailRecordLines(
  records: ErkeParticipateRecord[]): ErkeDetailRecordLine[] {
  const lines: ErkeDetailRecordLine[] = [];
  let index: number = 0;
  for (const record of records) {
    const status: string = cleanErkeNaturalText(record.status);
    const created: string = formatErkeDetailDateTime(0, record.createdAtText, '');
    const parts: string[] = [];
    if (status.length > 0) {
      parts.push(status);
    }
    if (record.periods > 0) {
      parts.push(`${formatErkePeriods(record.periods)} 学时`);
    }
    if (created.length > 0) {
      parts.push(created);
    }
    lines.push({
      key: `${record.id}-${record.activityId}-${index}-${status}-${created}`,
      text: parts.length > 0 ? parts.join(' · ') : '未提供记录信息'
    });
    index++;
  }
  return lines;
}
