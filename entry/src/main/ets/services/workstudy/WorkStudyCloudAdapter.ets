import {
  WORK_STUDY_DEFAULT_EVALUATION,
  WorkStudyAdapter,
  WorkStudyBrief,
  WorkStudyError,
  WorkStudyErrorKind,
  WorkStudyJobApplication,
  WorkStudyRemoteMonth,
  WorkStudyStudentInfo,
  WorkStudySubmitEntry,
  WorkStudySubmitResult,
  WorkStudyTimesheetItem
} from './WorkStudyModels';
import {
  isIsoDate,
  isValidMonth,
  normalizeBriefValue
} from './WorkStudyLogic';

export const WORK_STUDY_ROUTE_JOBS: string = 'api.student.work-study.job.apply';
export const WORK_STUDY_ROUTE_TIMESHEET_ITEMS: string = 'api.student.work-study.timesheet.items';
export const WORK_STUDY_ROUTE_TIMESHEET_EDIT: string = 'api.student.work-study.timesheet.edit';
export const WORK_STUDY_ROUTE_BASE_INFO: string = 'api.student.base.info';

/**
 * Logical route names confirmed from the public student web JS. Physical JSON
 * paths must be mapped/verified by the transport before enabling real network
 * calls; this module intentionally contains no hard-coded host or URL path.
 */
export interface WorkStudyProtocolRoutes {
  baseInfo: string;
  jobs: string;
  items: string;
  edit: string;
}

export function defaultWorkStudyRoutes(): WorkStudyProtocolRoutes {
  return {
    baseInfo: WORK_STUDY_ROUTE_BASE_INFO,
    jobs: WORK_STUDY_ROUTE_JOBS,
    items: WORK_STUDY_ROUTE_TIMESHEET_ITEMS,
    edit: WORK_STUDY_ROUTE_TIMESHEET_EDIT
  };
}

/** One logical API call handed to an injected, verified transport. */
export interface WorkStudyRpcRequest {
  method: string;
  route: string;
  query: Record<string, string>;
  body: Record<string, Object> | null;
}

export interface WorkStudyRpcTransport {
  request(request: WorkStudyRpcRequest): Promise<Object>;
}

function isRecord(value: Object | null | undefined): boolean {
  return value !== null && value !== undefined && typeof value === 'object' &&
    !Array.isArray(value);
}

function asRecord(value: Object | null | undefined): Record<string, Object> {
  if (value === null || value === undefined || typeof value !== 'object' || Array.isArray(value)) {
    return {};
  }
  return value as Record<string, Object>;
}

function parsePayload(raw: Object | string): Object | null {
  if (raw === null || raw === undefined) {
    throw new WorkStudyError('学工系统响应为空', WorkStudyErrorKind.PROTOCOL);
  }
  if (typeof raw === 'string') {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      throw new WorkStudyError('学工系统响应为空', WorkStudyErrorKind.PROTOCOL);
    }
    try {
      return JSON.parse(trimmed) as Object;
    } catch (error) {
      throw new WorkStudyError('学工系统响应不是有效 JSON', WorkStudyErrorKind.PROTOCOL);
    }
  }
  return raw;
}

function envelopeErrorText(record: Record<string, Object>): string {
  const message: Object = record['message'];
  if (typeof message === 'string' && message.trim().length > 0 &&
    message.trim().length <= 180) {
    return message.trim();
  }
  const result: Object = record['result'];
  if (typeof result === 'string' && result.trim().length > 0 &&
    result.trim().length <= 180) {
    return result.trim();
  }
  return '学工系统返回失败';
}

function assertEnvelopeSuccess(record: Record<string, Object>): void {
  const status: Object = record['status'];
  if (typeof status === 'string' && status.trim().length > 0) {
    const normalized: string = status.trim().toUpperCase();
    if (normalized !== 'SUCCESS') {
      throw new WorkStudyError(envelopeErrorText(record), WorkStudyErrorKind.PROTOCOL);
    }
  }
  if (record['success'] === false) {
    throw new WorkStudyError(envelopeErrorText(record), WorkStudyErrorKind.PROTOCOL);
  }
}

/**
 * Unwraps verified envelopes (`{status:"SUCCESS", result:...}` and legacy
 * `{res:{result:...}}`). Error/null/empty payloads throw instead of becoming
 * an empty month or empty job list.
 */
export function unwrapWorkStudyResult(raw: Object | string): Object | null {
  let value: Object | null = parsePayload(raw);
  for (let depth: number = 0; depth < 8; depth++) {
    if (value === null || value === undefined) {
      throw new WorkStudyError('学工系统响应为空', WorkStudyErrorKind.PROTOCOL);
    }
    if (Array.isArray(value)) {
      return value;
    }
    if (!isRecord(value)) {
      throw new WorkStudyError('学工系统响应格式异常', WorkStudyErrorKind.PROTOCOL);
    }
    const record: Record<string, Object> = asRecord(value);
    assertEnvelopeSuccess(record);
    const res: Object = record['res'];
    if (isRecord(res) || Array.isArray(res)) {
      value = res;
      continue;
    }
    if (record['result'] !== undefined) {
      const result: Object = record['result'];
      if (result === null) {
        throw new WorkStudyError('学工系统响应缺少结果', WorkStudyErrorKind.PROTOCOL);
      }
      value = result;
      continue;
    }
    return record;
  }
  throw new WorkStudyError('学工系统响应嵌套过深', WorkStudyErrorKind.PROTOCOL);
}

function readField(record: Record<string, Object>, names: string[]): Object | undefined {
  for (const name of names) {
    if (record[name] !== undefined && record[name] !== null) {
      return record[name];
    }
  }
  return undefined;
}

function fieldString(record: Record<string, Object>, names: string[]): string {
  const value: Object | undefined = readField(record, names);
  if (typeof value === 'string') {
    return value.trim();
  }
  if (typeof value === 'number' && Number.isFinite(value)) {
    return `${value}`;
  }
  return '';
}

function fieldNumber(record: Record<string, Object>, names: string[], fallback: number = 0): number {
  const value: Object | undefined = readField(record, names);
  if (typeof value === 'number' && Number.isFinite(value) && value >= 0) {
    return value;
  }
  if (typeof value === 'string') {
    const parsed: number = Number(value.trim());
    if (Number.isFinite(parsed) && parsed >= 0) {
      return parsed;
    }
  }
  return fallback;
}

function fieldBoolean(record: Record<string, Object>, names: string[]): boolean {
  const value: Object | undefined = readField(record, names);
  if (value === true) {
    return true;
  }
  if (typeof value === 'number') {
    return value === 1;
  }
  if (typeof value === 'string') {
    const normalized: string = value.trim().toLowerCase();
    return normalized === 'true' || normalized === '1' || normalized === 'yes';
  }
  return false;
}

function optionalBooleanField(record: Record<string, Object>, names: string[]): boolean | null {
  const value: Object | undefined = readField(record, names);
  if (value === undefined) {
    return null;
  }
  if (value === true) {
    return true;
  }
  if (value === false) {
    return false;
  }
  if (typeof value === 'number') {
    return value === 1;
  }
  if (typeof value === 'string') {
    const normalized: string = value.trim().toLowerCase();
    if (normalized === 'true' || normalized === '1' || normalized === 'yes') {
      return true;
    }
    if (normalized === 'false' || normalized === '0' || normalized === 'no') {
      return false;
    }
  }
  return false;
}

function fieldStringArray(record: Record<string, Object>, names: string[]): string[] {
  const value: Object | undefined = readField(record, names);
  const result: string[] = [];
  if (!Array.isArray(value)) {
    return result;
  }
  for (const item of value as Object[]) {
    if (typeof item === 'string' && item.trim().length > 0) {
      result.push(item.trim());
    }
  }
  return result;
}

function extractArray(value: Object | null): Object[] {
  if (value === null || value === undefined) {
    throw new WorkStudyError('学工岗位响应为空', WorkStudyErrorKind.PROTOCOL);
  }
  if (Array.isArray(value)) {
    return value as Object[];
  }
  if (!isRecord(value)) {
    throw new WorkStudyError('学工岗位响应格式异常', WorkStudyErrorKind.PROTOCOL);
  }
  const record: Record<string, Object> = asRecord(value);
  const candidates: string[] = ['items', 'rows', 'records', 'list', 'data', 'jobs', 'applications'];
  for (const key of candidates) {
    const child: Object = record[key];
    if (Array.isArray(child)) {
      return child as Object[];
    }
  }
  throw new WorkStudyError('学工岗位响应缺少列表数据', WorkStudyErrorKind.PROTOCOL);
}

function strictNumberField(
  record: Record<string, Object>,
  names: string[],
  label: string
): number {
  const value: Object | undefined = readField(record, names);
  if (value === undefined) {
    throw new WorkStudyError(`学工工时汇总缺少 ${label}`, WorkStudyErrorKind.PROTOCOL);
  }
  if (typeof value === 'number' && Number.isFinite(value) && value >= 0) {
    return value;
  }
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed: number = Number(value.trim());
    if (Number.isFinite(parsed) && parsed >= 0) {
      return parsed;
    }
  }
  throw new WorkStudyError(`学工工时汇总 ${label} 格式异常`, WorkStudyErrorKind.PROTOCOL);
}

function parseBrief(record: Record<string, Object>): WorkStudyBrief {
  return {
    workDays: normalizeBriefValue(strictNumberField(
      record, ['workDays', 'work_days'], 'workDays')),
    hourlyWage: normalizeBriefValue(strictNumberField(
      record, ['hourlyWage', 'hourly_wage'], 'hourlyWage')),
    workingHours: normalizeBriefValue(strictNumberField(
      record, ['workingHours', 'working_hours', 'hours'], 'workingHours')),
    wage: normalizeBriefValue(strictNumberField(
      record, ['wage', 'wages'], 'wage'))
  };
}

function parseTimesheetItem(raw: Object): WorkStudyTimesheetItem | null {
  if (!isRecord(raw)) {
    return null;
  }
  const record: Record<string, Object> = asRecord(raw);
  const workDate: string = fieldString(record, ['workDate', 'work_date']);
  if (!isIsoDate(workDate)) {
    return null;
  }
  return {
    id: fieldString(record, ['id', 'timesheetId', 'timesheet_id']),
    jobApplicationId: fieldString(record,
      ['jobApplicationId', 'job_application_id', 'jobApplyId', 'job_apply_id']),
    workDate: workDate,
    timeSequence: fieldStringArray(record, ['timeSequence', 'time_sequence', 'timeSeq', 'time_seq']),
    evaluation: fieldString(record, ['evaluation', 'evaluationType', 'evaluation_type']),
    workingHours: normalizeBriefValue(fieldNumber(record,
      ['workingHours', 'working_hours', 'hours']))
  };
}

function fallbackBrief(items: WorkStudyTimesheetItem[]): WorkStudyBrief {
  const dates: Set<string> = new Set<string>();
  let hours: number = 0;
  for (const item of items) {
    dates.add(item.workDate);
    hours += item.workingHours;
  }
  return {
    workDays: dates.size,
    hourlyWage: 0,
    workingHours: hours,
    wage: 0
  };
}

/** Parses `res.result.brief` / `res.result.items` into a remote month payload. */
export function parseWorkStudyTimesheet(
  raw: Object,
  month: string,
  jobApplicationId: string,
  jobName: string = ''
): WorkStudyRemoteMonth {
  if (!isValidMonth(month)) {
    throw new WorkStudyError('月份格式应为 YYYY-MM', WorkStudyErrorKind.PROTOCOL);
  }
  const result: Object | null = unwrapWorkStudyResult(raw);
  if (!isRecord(result)) {
    throw new WorkStudyError('学工工时响应格式异常', WorkStudyErrorKind.PROTOCOL);
  }
  const record: Record<string, Object> = asRecord(result);
  const rawItems: Object = record['items'];
  if (!Array.isArray(rawItems)) {
    throw new WorkStudyError('学工工时响应缺少排班记录', WorkStudyErrorKind.PROTOCOL);
  }
  const rawBrief: Object = record['brief'];
  if (!isRecord(rawBrief)) {
    throw new WorkStudyError('学工工时响应缺少工时汇总', WorkStudyErrorKind.PROTOCOL);
  }
  const brief: WorkStudyBrief = parseBrief(asRecord(rawBrief));
  const items: WorkStudyTimesheetItem[] = [];
  for (const entry of rawItems as Object[]) {
    const item: WorkStudyTimesheetItem | null = parseTimesheetItem(entry);
    if (item === null) {
      throw new WorkStudyError('学工工时记录格式异常', WorkStudyErrorKind.PROTOCOL);
    }
    items.push(item);
  }
  return {
    month: month,
    jobApplicationId: jobApplicationId,
    jobName: jobName,
    brief: brief,
    items: items
  };
}

export function parseWorkStudyJobs(raw: Object): WorkStudyJobApplication[] {
  const result: Object | null = unwrapWorkStudyResult(raw);
  const array: Object[] = extractArray(result);
  const jobs: WorkStudyJobApplication[] = [];
  for (const entry of array) {
    if (!isRecord(entry)) {
      throw new WorkStudyError('学工岗位记录格式异常', WorkStudyErrorKind.PROTOCOL);
    }
    const record: Record<string, Object> = asRecord(entry);
    const nested: Record<string, Object> =
      isRecord(record['job']) ? asRecord(record['job']) : {};
    const id: string = fieldString(record, ['id', 'applicationId', 'application_id']);
    const jobId: string = fieldString(record, ['jobId', 'job_id']) ||
      fieldString(nested, ['id', 'jobId', 'job_id']);
    if (id.length === 0 && jobId.length === 0) {
      continue;
    }
    const topName: string = fieldString(record, ['jobName', 'job_name', 'name', 'title']);
    const nestedName: string = fieldString(nested, ['name', 'jobName', 'job_name', 'title']);
    const topSelf: boolean | null =
      optionalBooleanField(record, ['isSelfReport', 'is_self_report']);
    const nestedSelf: boolean | null =
      optionalBooleanField(nested, ['isSelfReport', 'is_self_report']);
    const isSelfReport: boolean = topSelf !== null ? topSelf
      : (nestedSelf !== null ? nestedSelf : false);
    jobs.push({
      id: id,
      jobId: jobId,
      jobName: topName.length > 0 ? topName : nestedName,
      status: fieldString(record, ['status', 'statusText', 'status_text', 'state']),
      isSelfReport: isSelfReport,
      createdAt: fieldString(record, ['createdAt', 'created_at']) ||
        fieldString(nested, ['createdAt', 'created_at']),
      updatedAt: fieldString(record, ['updatedAt', 'updated_at']) ||
        fieldString(nested, ['updatedAt', 'updated_at'])
    });
  }
  return jobs;
}

export function parseWorkStudyStudentInfo(raw: Object): WorkStudyStudentInfo {
  const result: Object | null = unwrapWorkStudyResult(raw);
  if (!isRecord(result)) {
    throw new WorkStudyError('学工学生信息响应格式异常', WorkStudyErrorKind.PROTOCOL);
  }
  const record: Record<string, Object> = asRecord(result);
  const name: string = fieldString(record, ['name', 'studentName', 'student_name', 'xm']);
  const studentNumber: string = fieldString(record,
    ['studentNumber', 'student_number', 'studentNo', 'student_no', 'xh']);
  if (name.length === 0 && studentNumber.length === 0) {
    throw new WorkStudyError('学工学生信息响应为空', WorkStudyErrorKind.PROTOCOL);
  }
  return { name: name, studentNumber: studentNumber };
}

function assertSubmitSuccess(raw: Object): Object | null {
  const value: Object | null = parsePayload(raw);
  if (!isRecord(value)) {
    throw new WorkStudyError('学工系统报送响应格式异常，结果未确认',
      WorkStudyErrorKind.SUBMIT);
  }
  const record: Record<string, Object> = asRecord(value);
  const status: Object = record['status'];
  if (typeof status !== 'string' || status.trim().toUpperCase() !== 'SUCCESS') {
    const reason: string = envelopeErrorText(record);
    throw new WorkStudyError(`学工系统未明确确认报送成功：${reason}`,
      WorkStudyErrorKind.SUBMIT);
  }
  if (record['success'] === false) {
    throw new WorkStudyError('学工系统未明确确认报送成功',
      WorkStudyErrorKind.SUBMIT);
  }
  const result: Object = record['result'];
  if (result === false) {
    throw new WorkStudyError('学工系统未明确确认报送成功',
      WorkStudyErrorKind.SUBMIT);
  }
  return result === undefined ? null : result;
}

function parseOptionalSubmitTimesheet(
  result: Object | null,
  month: string,
  jobApplicationId: string
): WorkStudyRemoteMonth | null {
  if (result === null || result === undefined || !isRecord(result)) {
    return null;
  }
  const record: Record<string, Object> = asRecord(result);
  if (!Array.isArray(record['items']) || !isRecord(record['brief'])) {
    return null;
  }
  try {
    const envelope: Record<string, Object> = {};
    envelope['status'] = 'SUCCESS';
    envelope['result'] = result;
    return parseWorkStudyTimesheet(envelope as Object, month, jobApplicationId, '');
  } catch (error) {
    // The write is already confirmed by the explicit SUCCESS envelope. An
    // unparsable optional snapshot is ignored; the service re-fetches later.
    return null;
  }
}

function validateSubmitEntry(entry: WorkStudySubmitEntry): void {
  if (entry === null || entry === undefined) {
    throw new WorkStudyError('排班条目为空', WorkStudyErrorKind.PROTOCOL);
  }
  if (!isIsoDate(entry.workDate)) {
    throw new WorkStudyError('排班日期无效', WorkStudyErrorKind.PROTOCOL);
  }
  if (entry.evaluation.trim().length === 0) {
    throw new WorkStudyError('考核评价不能为空', WorkStudyErrorKind.PROTOCOL);
  }
  if (!Array.isArray(entry.timeSequence) || entry.timeSequence.length === 0) {
    throw new WorkStudyError('排班至少需要一个时间段', WorkStudyErrorKind.PROTOCOL);
  }
  for (const item of entry.timeSequence) {
    if (typeof item !== 'string' || item.trim().length === 0) {
      throw new WorkStudyError('排班时间段无效', WorkStudyErrorKind.PROTOCOL);
    }
  }
}

/**
 * Protocol adapter for the confirmed xsgl logical routes. It only performs
 * additive edits without `id` (never overwrite existing remote entries) and
 * exposes no delete call. All network details live behind the injected
 * transport so unverified physical paths are never guessed here.
 */
export class WorkStudyProtocolAdapter implements WorkStudyAdapter {
  private readonly transport: WorkStudyRpcTransport;
  private readonly routes: WorkStudyProtocolRoutes;

  constructor(
    transport: WorkStudyRpcTransport,
    routes: WorkStudyProtocolRoutes = defaultWorkStudyRoutes()
  ) {
    this.transport = transport;
    this.routes = routes;
  }

  isSupported(): boolean {
    return true;
  }

  resetSession(): void {
    // Authentication/session lifecycle belongs to the injected transport.
  }

  async fetchBaseInfo(): Promise<WorkStudyStudentInfo> {
    if (this.routes.baseInfo.trim().length === 0) {
      throw new WorkStudyError('学生基础信息接口尚未确认', WorkStudyErrorKind.UNSUPPORTED);
    }
    const raw: Object = await this.transport.request({
      method: 'GET',
      route: this.routes.baseInfo,
      query: {},
      body: null
    });
    return parseWorkStudyStudentInfo(raw);
  }

  async fetchJobs(pageSize: number): Promise<WorkStudyJobApplication[]> {
    if (this.routes.jobs.trim().length === 0) {
      throw new WorkStudyError('学生岗位列表接口尚未确认', WorkStudyErrorKind.UNSUPPORTED);
    }
    const size: number = Number.isInteger(pageSize) && pageSize > 0 ? pageSize : 50;
    const query: Record<string, string> = {};
    query['page_size'] = `${size}`;
    const request: WorkStudyRpcRequest = {
      method: 'GET',
      route: this.routes.jobs,
      query: query,
      body: null
    };
    const raw: Object = await this.transport.request(request);
    return parseWorkStudyJobs(raw);
  }

  async fetchTimesheet(month: string, jobApplicationId: string): Promise<WorkStudyRemoteMonth> {
    if (!isValidMonth(month)) {
      throw new WorkStudyError('月份格式应为 YYYY-MM', WorkStudyErrorKind.PROTOCOL);
    }
    const jobId: string = typeof jobApplicationId === 'string' ? jobApplicationId.trim() : '';
    if (jobId.length === 0) {
      throw new WorkStudyError('缺少岗位申请 ID', WorkStudyErrorKind.JOB);
    }
    const query: Record<string, string> = {};
    query['month'] = month;
    query['job_application_id'] = jobId;
    const request: WorkStudyRpcRequest = {
      method: 'GET',
      route: this.routes.items,
      query: query,
      body: null
    };
    const raw: Object = await this.transport.request(request);
    return parseWorkStudyTimesheet(raw, month, jobId, '');
  }

  async submitEntries(
    month: string,
    jobApplicationId: string,
    entries: WorkStudySubmitEntry[],
    localTotalHours: number
  ): Promise<WorkStudySubmitResult> {
    if (!isValidMonth(month)) {
      throw new WorkStudyError('月份格式应为 YYYY-MM', WorkStudyErrorKind.PROTOCOL);
    }
    const jobId: string = typeof jobApplicationId === 'string' ? jobApplicationId.trim() : '';
    if (jobId.length === 0) {
      throw new WorkStudyError('缺少岗位申请 ID', WorkStudyErrorKind.JOB);
    }
    const list: WorkStudySubmitEntry[] = Array.isArray(entries) ? entries : [];
    let submittedCount: number = 0;
    let timesheet: WorkStudyTimesheetItem[] = [];
    let brief: WorkStudyBrief | null = null;
    for (const entry of list) {
      validateSubmitEntry(entry);
      // Add-only payload: no `id`, so an existing remote entry can never be overwritten.
      const body: Record<string, Object> = {
        'job_application_id': jobId,
        'work_date': entry.workDate,
        'evaluation': entry.evaluation.trim().length > 0
          ? entry.evaluation.trim() : WORK_STUDY_DEFAULT_EVALUATION,
        'time_sequence': entry.timeSequence.slice()
      };
      const raw: Object = await this.transport.request({
        method: 'POST',
        route: this.routes.edit,
        query: {},
        body: body
      });
      const confirmed: Object | null = assertSubmitSuccess(raw);
      submittedCount++;
      const parsed: WorkStudyRemoteMonth | null =
        parseOptionalSubmitTimesheet(confirmed, month, jobId);
      if (parsed !== null) {
        timesheet = parsed.items;
        brief = parsed.brief;
      }
    }
    return {
      submittedCount: submittedCount,
      timesheet: timesheet,
      brief: brief
    };
  }
}

export class UnavailableWorkStudyAdapter implements WorkStudyAdapter {
  private fail(): void {
    throw new WorkStudyError(
      '学工系统接口尚未接入，请先通过学校融合门户核对，并使用手工核对清单',
      WorkStudyErrorKind.UNSUPPORTED
    );
  }

  isSupported(): boolean {
    return false;
  }

  resetSession(): void {
    // Nothing to reset while the adapter is unavailable.
  }

  async fetchBaseInfo(): Promise<WorkStudyStudentInfo> {
    this.fail();
    return { name: '', studentNumber: '' };
  }

  async fetchJobs(pageSize: number): Promise<WorkStudyJobApplication[]> {
    this.fail();
    return [];
  }

  async fetchTimesheet(month: string, jobApplicationId: string): Promise<WorkStudyRemoteMonth> {
    this.fail();
    return {
      month: month,
      jobApplicationId: jobApplicationId,
      jobName: '',
      brief: { workDays: 0, hourlyWage: 0, workingHours: 0, wage: 0 },
      items: []
    };
  }

  async submitEntries(
    month: string,
    jobApplicationId: string,
    entries: WorkStudySubmitEntry[],
    localTotalHours: number
  ): Promise<WorkStudySubmitResult> {
    this.fail();
    return { submittedCount: 0, timesheet: [], brief: null };
  }
}

/** Process-wide adapter seam; remains unavailable until a transport is explicitly verified and wired. */
export class WorkStudyCloudRuntime {
  private static active: WorkStudyAdapter = new UnavailableWorkStudyAdapter();

  static adapter(): WorkStudyAdapter {
    return WorkStudyCloudRuntime.active;
  }

  static setAdapter(adapter: WorkStudyAdapter): void {
    WorkStudyCloudRuntime.active = adapter;
  }

  static resetAdapter(): void {
    WorkStudyCloudRuntime.active = new UnavailableWorkStudyAdapter();
  }
}
