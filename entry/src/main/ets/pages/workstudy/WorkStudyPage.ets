import { common, Want } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppTheme } from '../../common/Theme';
import { immersiveTitleBar } from '../../common/TitleBarOptions';
import { RoundIconButton } from '../../components/RoundIconButton';
import { weekdayLabel } from '../../domain/model/TimetableModels';
import {
  WORK_STUDY_DEFAULT_EVALUATION,
  WORK_STUDY_FRESH_MS,
  WORK_STUDY_OFFICIAL_PORTAL_URL,
  WorkStudyMonthCache,
  WorkStudyMonthSummary,
  WorkStudySettings,
  WorkStudyShift,
  WorkStudySubmitEntry,
  WorkStudySubmitPreview,
  WorkStudyUndoToken,
  defaultWorkStudySettings,
  emptyMonthSummary
} from '../../services/workstudy/WorkStudyModels';
import {
  buildManualSubmitText,
  compareWithRemote,
  monthLabel,
  monthOfLocal,
  parseWeekSpec,
  shiftMonth
} from '../../services/workstudy/WorkStudyLogic';
import { WorkStudyService } from '../../services/workstudy/WorkStudyService';
import { WorkStudySettingsStore } from '../../services/workstudy/WorkStudySettings';
import { WorkStudyCloudRuntime } from '../../services/workstudy/WorkStudyCloudAdapter';

@Component
export struct WorkStudyPage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @StorageLink('timetableRevision') @Watch('onTimetableRevision') timetableRevision: number = 0;

  onOpenSync: () => void = () => {};
  onOpenImport: () => void = () => {};

  @State month: string = monthOfLocal();
  @State summary: WorkStudyMonthSummary = emptyMonthSummary('', 23.7);
  @State settings: WorkStudySettings = defaultWorkStudySettings();
  @State hasSemester: boolean = true;
  @State totalWeeks: number = 20;
  @State loading: boolean = true;
  @State error: string = '';
  @State remote: WorkStudyMonthCache | null = null;
  @State remoteFromCache: boolean = false;
  @State remoteError: string = '';
  @State remoteLoading: boolean = false;
  @State acting: boolean = false;
  @State undoToken: WorkStudyUndoToken | null = null;
  @State undoLabel: string = '';
  @State showSheet: boolean = false;
  @State sheetMode: string = '';
  @State saving: boolean = false;

  @State addName: string = '勤工俭学排班';
  @State addWeekday: number = 1;
  @State addStartPeriod: number = 1;
  @State addEndPeriod: number = 2;
  @State addWeeksText: string = '';
  @State addRoom: string = '';

  @State wageText: string = '23.7';
  @State jobIdText: string = '';
  @State onePeriodSetting: boolean = false;

  @State preview: WorkStudySubmitPreview | null = null;
  @State previewLoading: boolean = false;
  @State includeFuture: boolean = false;
  @State reportOnePeriod: boolean = false;
  @State reportMessage: string = '';
  @State submitting: boolean = false;
  private loadSeq: number = 0;
  private previewSeq: number = 0;

  aboutToAppear(): void {
    this.init();
  }

  onTimetableRevision(): void {
    this.loadMonth();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (error) {
      // Toast is optional.
    }
  }

  private async init(): Promise<void> {
    try {
      this.settings = await WorkStudySettingsStore.load(this.context());
    } catch (error) {
      this.settings = defaultWorkStudySettings();
    }
    this.wageText = `${this.settings.hourlyWage}`;
    this.jobIdText = this.settings.jobId;
    this.onePeriodSetting = this.settings.onePeriodOneHour;
    await this.loadRemoteCache();
    await this.loadMonth();
    await this.maybeAutoRefresh();
  }

  private async maybeAutoRefresh(): Promise<void> {
    const adapter = WorkStudyCloudRuntime.adapter();
    if (adapter === null || adapter === undefined || !adapter.isSupported()) {
      return;
    }
    const fresh: boolean = this.remote !== null &&
      Date.now() - this.remote.lastSyncAt < WORK_STUDY_FRESH_MS;
    if (!fresh) {
      await this.refreshRemote();
    }
  }

  private async loadMonth(): Promise<void> {
    const seq: number = ++this.loadSeq;
    const month: string = this.month;
    this.loading = true;
    this.error = '';
    try {
      const data = await WorkStudyService.loadMonthData(
        this.context(), month, this.settings, new Date());
      if (seq !== this.loadSeq) {
        return;
      }
      this.summary = data.summary;
      this.hasSemester = data.snapshot.semester !== null;
      this.totalWeeks = data.snapshot.semester === null ||
        !(data.snapshot.semester.totalWeeks > 0)
        ? 20 : data.snapshot.semester.totalWeeks;
    } catch (error) {
      if (seq === this.loadSeq) {
        this.error = error instanceof Error ? error.message : '读取本地课表失败';
        this.hasSemester = false;
        this.summary = emptyMonthSummary(month, this.settings.hourlyWage);
      }
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
      }
    }
  }

  private async loadRemoteCache(): Promise<void> {
    const month: string = this.month;
    try {
      const cached: WorkStudyMonthCache | null =
        await WorkStudySettingsStore.loadMonth(this.context(), month);
      if (this.month === month) {
        this.remote = cached;
        this.remoteFromCache = cached !== null;
        this.remoteError = '';
      }
    } catch (error) {
      if (this.month === month) {
        this.remote = null;
        this.remoteFromCache = false;
      }
    }
  }

  private async changeMonth(delta: number): Promise<void> {
    this.month = shiftMonth(this.month, delta);
    this.undoToken = null;
    this.undoLabel = '';
    this.remote = null;
    this.remoteFromCache = false;
    this.remoteError = '';
    await this.loadRemoteCache();
    await this.loadMonth();
    await this.maybeAutoRefresh();
  }

  private async refreshRemote(): Promise<void> {
    if (this.remoteLoading) {
      return;
    }
    const month: string = this.month;
    this.remoteLoading = true;
    this.remoteError = '';
    try {
      const result = await WorkStudyService.refreshMonth(
        this.context(), month, WorkStudyCloudRuntime.adapter());
      if (this.month !== month) {
        return;
      }
      this.remote = result.remote;
      this.remoteFromCache = result.fromCache;
      this.remoteError = result.error;
      if (result.error.length === 0) {
        this.toast('已核对云端工时');
      }
    } catch (error) {
      if (this.month === month) {
        this.remoteError = error instanceof Error ? error.message : '核对云端工时失败';
      }
    } finally {
      this.remoteLoading = false;
    }
  }

  private openAddSheet(): void {
    this.addName = this.remote !== null && this.remote.jobName.length > 0
      ? `${this.remote.jobName}排班` : '勤工俭学排班';
    this.addWeekday = 1;
    this.addStartPeriod = 1;
    this.addEndPeriod = 2;
    this.addWeeksText = `1-${this.totalWeeks}`;
    this.addRoom = '';
    this.sheetMode = 'add';
    this.showSheet = true;
  }

  private openSettingsSheet(): void {
    this.wageText = `${this.settings.hourlyWage}`;
    this.jobIdText = this.settings.jobId;
    this.onePeriodSetting = this.settings.onePeriodOneHour;
    this.sheetMode = 'settings';
    this.showSheet = true;
  }

  private async openReportSheet(): Promise<void> {
    this.includeFuture = false;
    this.reportOnePeriod = this.settings.onePeriodOneHour;
    this.reportMessage = '';
    this.preview = null;
    this.sheetMode = 'report';
    this.showSheet = true;
    const adapter = WorkStudyCloudRuntime.adapter();
    const stale: boolean = this.remote === null ||
      Date.now() - this.remote.lastSyncAt >= WORK_STUDY_FRESH_MS;
    if (adapter !== null && adapter !== undefined && adapter.isSupported() && stale) {
      await this.refreshRemote();
    }
    await this.recomputePreview();
  }

  private async recomputePreview(): Promise<void> {
    const seq: number = ++this.previewSeq;
    const month: string = this.month;
    this.previewLoading = true;
    this.reportMessage = '';
    try {
      const result: WorkStudySubmitPreview = await WorkStudyService.previewSubmission(
        this.context(), month, this.includeFuture, this.reportOnePeriod,
        WORK_STUDY_DEFAULT_EVALUATION, this.remote, new Date());
      if (seq === this.previewSeq && this.month === month && this.sheetMode === 'report') {
        this.preview = result;
      }
    } catch (error) {
      if (seq === this.previewSeq) {
        this.reportMessage = error instanceof Error ? error.message : '生成补报预览失败';
      }
    } finally {
      if (seq === this.previewSeq) {
        this.previewLoading = false;
      }
    }
  }

  private onIncludeFutureChange(value: boolean): void {
    this.includeFuture = value;
    this.recomputePreview();
  }

  private onReportOnePeriodChange(value: boolean): void {
    this.reportOnePeriod = value;
    this.recomputePreview();
  }

  private async saveAddShift(): Promise<void> {
    if (this.saving) {
      return;
    }
    const name: string = this.addName.trim();
    if (name.length === 0) {
      this.toast('请填写排班名称');
      return;
    }
    if (this.addStartPeriod > this.addEndPeriod) {
      this.toast('开始节次不能晚于结束节次');
      return;
    }
    const weeks: number[] = parseWeekSpec(this.addWeeksText, this.totalWeeks);
    if (weeks.length === 0) {
      this.toast('请填写有效周次，例如 1-16');
      return;
    }
    this.saving = true;
    try {
      await WorkStudyService.addLocalShift(this.context(), {
        name: name,
        weekday: this.addWeekday,
        startPeriod: this.addStartPeriod,
        endPeriod: this.addEndPeriod,
        weeks: weeks,
        room: this.addRoom.trim(),
        teacher: '',
        note: ''
      });
      this.showSheet = false;
      this.toast('已添加本地排班');
      await this.loadMonth();
    } catch (error) {
      this.toast(error instanceof Error ? error.message : '添加排班失败');
    } finally {
      this.saving = false;
    }
  }

  private async cancelLeave(shift: WorkStudyShift): Promise<void> {
    if (this.acting) {
      return;
    }
    this.acting = true;
    try {
      const token: WorkStudyUndoToken = await WorkStudyService.cancelShiftOccurrence(
        this.context(), shift.courseId, shift.date);
      this.undoToken = token;
      this.undoLabel = `${shift.date} ${shift.startTime}-${shift.endTime}`;
      this.toast('已请假，可撤销');
      await this.loadMonth();
    } catch (error) {
      this.toast(error instanceof Error ? error.message : '请假失败');
    } finally {
      this.acting = false;
    }
  }

  private async undoLeave(): Promise<void> {
    if (this.undoToken === null || this.acting) {
      return;
    }
    this.acting = true;
    try {
      await WorkStudyService.undoCancelShift(this.context(), this.undoToken);
      this.undoToken = null;
      this.undoLabel = '';
      this.toast('已撤销请假');
      await this.loadMonth();
    } catch (error) {
      this.toast(error instanceof Error ? error.message : '撤销失败');
    } finally {
      this.acting = false;
    }
  }

  private async saveSettings(): Promise<void> {
    if (this.saving) {
      return;
    }
    const wage: number = Number(this.wageText.trim());
    if (!Number.isFinite(wage) || wage <= 0) {
      this.toast('时薪应大于 0');
      return;
    }
    this.saving = true;
    try {
      const next: WorkStudySettings = {
        hourlyWage: wage,
        jobId: this.jobIdText.trim(),
        onePeriodOneHour: this.onePeriodSetting
      };
      await WorkStudySettingsStore.save(this.context(), next);
      this.settings = next;
      this.showSheet = false;
      this.toast('设置已保存');
      await this.loadMonth();
    } catch (error) {
      this.toast('保存设置失败');
    } finally {
      this.saving = false;
    }
  }

  private confirmReport(): void {
    const preview: WorkStudySubmitPreview | null = this.preview;
    if (preview === null || this.submitting) {
      return;
    }
    if (!preview.remoteKnown) {
      this.toast('请先刷新核对云端工时，再确认报送');
      return;
    }
    if (!preview.plan.allowed) {
      this.toast(preview.plan.reason);
      return;
    }
    if (preview.plan.toSubmit.length === 0) {
      this.toast('没有需要补报的日期');
      return;
    }
    const count: number = preview.plan.toSubmit.length;
    const dates: string = preview.plan.toSubmit
      .map((entry: WorkStudySubmitEntry) => entry.workDate).join('、');
    const message: string = `将向学工系统新增 ${count} 天缺失排班，绝不修改或删除远端已有记录：\n${dates}`;
    this.getUIContext().showAlertDialog({
      title: '确认补报工时',
      message: message,
      autoCancel: false,
      buttons: [
        {
          value: '取消',
          action: () => {
          }
        },
        {
          value: '确认报送',
          action: () => {
            this.doSubmitReport(preview);
          }
        }
      ]
    });
  }

  private async doSubmitReport(preview: WorkStudySubmitPreview): Promise<void> {
    if (this.submitting) {
      return;
    }
    this.submitting = true;
    this.reportMessage = '';
    try {
      const outcome = await WorkStudyService.confirmSubmission(
        this.context(), preview.month, preview.includeFuture, preview.onePeriodOneHour,
        preview.evaluation, WorkStudyCloudRuntime.adapter(), new Date());
      if (outcome.remote !== null) {
        this.remote = outcome.remote;
        this.remoteFromCache = false;
      }
      this.reportMessage = outcome.message;
      this.toast(outcome.message);
      await this.recomputePreview();
      await this.loadMonth();
    } catch (error) {
      const message: string = error instanceof Error ? error.message : '报送失败';
      this.reportMessage = message;
      this.toast(message);
    } finally {
      this.submitting = false;
    }
  }

  private async copyToClipboard(text: string, label: string): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      await pasteboard.getSystemPasteboard().setData(data);
      this.toast(label);
    } catch (error) {
      this.toast('复制失败');
    }
  }

  private copyMonthSummary(): void {
    const text: string = buildManualSubmitText(
      this.summary, null, this.settings.onePeriodOneHour);
    this.copyToClipboard(text, '已复制本月核对清单');
  }

  private copyReport(): void {
    const preview: WorkStudySubmitPreview | null = this.preview;
    if (preview === null) {
      this.copyMonthSummary();
      return;
    }
    const text: string = buildManualSubmitText(
      preview.summary, preview.plan, preview.onePeriodOneHour);
    this.copyToClipboard(text, '已复制补报核对清单');
  }

  private async openOfficial(): Promise<void> {
    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri: WORK_STUDY_OFFICIAL_PORTAL_URL
      };
      await this.context().startAbility(want);
    } catch (error) {
      this.toast('无法打开学校融合门户');
    }
  }

  private periodOptions(): SelectOption[] {
    const options: SelectOption[] = [];
    for (let i = 1; i <= 12; i++) {
      options.push({ value: `${i}` });
    }
    return options;
  }

  private formatHours(value: number): string {
    const safe: number = Number.isFinite(value) ? value : 0;
    return `${safe.toFixed(2)} h`;
  }

  private formatMoney(value: number): string {
    const safe: number = Number.isFinite(value) ? value : 0;
    return `¥${safe.toFixed(2)}`;
  }

  private formatSyncTime(value: number): string {
    if (!(value > 0)) {
      return '';
    }
    const date: Date = new Date(value);
    const pad = (input: number): string => `${input}`.padStart(2, '0');
    return `${date.getMonth() + 1}月${date.getDate()}日 ${pad(date.getHours())}:${pad(date.getMinutes())}`;
  }

  private remoteCompareText(): string {
    if (this.remote === null) {
      return '未核对云端';
    }
    const result = compareWithRemote(this.summary, this.remote.brief.workingHours);
    if (result.isMatched) {
      return `与云端一致（${this.formatHours(result.remoteHours)}）`;
    }
    return `与云端不一致：云端 ${this.formatHours(result.remoteHours)}，本地 ${this.formatHours(result.localHours)}`;
  }

  private remoteMatched(): boolean {
    if (this.remote === null) {
      return false;
    }
    return compareWithRemote(this.summary, this.remote.brief.workingHours).isMatched;
  }

  private shiftKey(shift: WorkStudyShift): string {
    return `${shift.courseId}-${shift.date}-${shift.startPeriod}-${shift.endPeriod}`;
  }

  private shiftTimeText(shift: WorkStudyShift): string {
    return `${shift.startTime} - ${shift.endTime} · 第 ${shift.startPeriod}-${shift.endPeriod} 节`;
  }

  private previewTimeText(entry: WorkStudySubmitEntry): string {
    return entry.timeSequence.join('，');
  }

  private reportCanConfirm(): boolean {
    return !this.submitting && this.preview !== null && this.preview.remoteKnown &&
      this.preview.plan.allowed && this.preview.plan.toSubmit.length > 0;
  }

  @Builder
  summaryCard() {
    Column({ space: 12 }) {
      Row() {
        Column({ space: 4 }) {
          Text('已上工')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_SECONDARY)
          Text(this.formatHours(this.summary.workedHours))
            .fontSize(AppTheme.FONT_HEADING)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.TEXT_PRIMARY)
          Text(this.formatMoney(this.summary.workedWage))
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 4 }) {
          Text('本月预计')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_SECONDARY)
          Text(this.formatHours(this.summary.totalHours))
            .fontSize(AppTheme.FONT_HEADING)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.TEXT_PRIMARY)
          Text(this.formatMoney(this.summary.estimatedWage))
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Text(`时薪 ${this.formatMoney(this.settings.hourlyWage)} · ${this.settings.onePeriodOneHour ? '1 节课按 1 小时前后扩充' : '按实际起止时间计工时'}`)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_TERTIARY)
        .width('100%')

      Row({ space: 8 }) {
        Button('添加排班')
          .layoutWeight(1)
          .height(44)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(this.brandColor)
          .fontColor(this.onBrandColor)
          .onClick(() => this.openAddSheet())
        Button('补报预览')
          .layoutWeight(1)
          .height(44)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(AppTheme.SHEET_CARD_BG)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .onClick(() => this.openReportSheet())
      }
      .width('100%')
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .backgroundColor($r('app.color.profile_card_bg'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .borderRadius(AppTheme.CARD_RADIUS)
    .border({ width: 0.5, color: '#66FFFFFF' })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  remoteCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('云端核对')
          .fontSize(AppTheme.FONT_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .layoutWeight(1)
        if (this.remoteLoading) {
          LoadingProgress().width(16).height(16).color(this.brandTextColor)
        }
        Button(this.remoteLoading ? '核对中' : '刷新')
          .height(40)
          .fontSize(AppTheme.FONT_CAPTION)
          .backgroundColor(AppTheme.SHEET_CARD_BG)
          .fontColor(this.brandTextColor)
          .padding({ left: 14, right: 14 })
          .enabled(!this.remoteLoading)
          .onClick(() => {
            if (!this.remoteLoading) {
              this.refreshRemote();
            }
          })
      }
      .width('100%')

      Text(this.remoteCompareText())
        .fontSize(AppTheme.FONT_BODY)
        .fontColor(this.remoteMatched() ? AppTheme.TEXT_PRIMARY : $r('app.color.status_blocked'))
        .width('100%')

      if (this.remote !== null) {
        Text(`${this.remote.jobName.length > 0 ? this.remote.jobName : '在岗岗位'}` +
          `${this.remoteFromCache ? ' · 离线缓存' : ''}` +
          `${this.remote.lastSyncAt > 0 ? ' · 同步于 ' + this.formatSyncTime(this.remote.lastSyncAt) : ''}`)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .width('100%')
        Text(`云端 ${this.formatHours(this.remote.brief.workingHours)} · ${this.formatMoney(this.remote.brief.wage)} · ${this.remote.brief.workDays} 天 · 岗位 ID ${this.remote.jobApplicationId}`)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_TERTIARY)
          .width('100%')
      }
      if (this.remoteError.length > 0) {
        Text(this.remoteError)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor($r('app.color.status_fail'))
          .width('100%')
          .lineHeight(16)
      }
      Row({ space: 8 }) {
        Button('官方入口核对')
          .layoutWeight(1)
          .height(40)
          .fontSize(AppTheme.FONT_CAPTION)
          .backgroundColor(AppTheme.SHEET_CARD_BG)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .onClick(() => this.openOfficial())
        Button('复制核对清单')
          .layoutWeight(1)
          .height(40)
          .fontSize(AppTheme.FONT_CAPTION)
          .backgroundColor(AppTheme.SHEET_CARD_BG)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .onClick(() => this.copyMonthSummary())
      }
      .width('100%')
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .backgroundColor($r('app.color.profile_card_bg'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .borderRadius(AppTheme.CARD_RADIUS)
    .border({ width: 0.5, color: '#66FFFFFF' })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  shiftRow(shift: WorkStudyShift) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(`${shift.date.substring(5)} ${weekdayLabel(shift.weekday)}`)
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
        Text(shift.worked ? '已上工' : '未上工')
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(shift.worked ? AppTheme.TEXT_TERTIARY : this.brandTextColor)
        Blank()
        if (!shift.worked) {
          Button(this.acting ? '处理中' : '请假')
            .height(40)
            .fontSize(AppTheme.FONT_CAPTION)
            .backgroundColor(AppTheme.SHEET_CARD_BG)
            .fontColor(this.brandTextColor)
            .enabled(!this.acting)
            .onClick(() => {
              if (!this.acting) {
                this.cancelLeave(shift);
              }
            })
        }
      }
      .width('100%')

      Text(shift.courseName)
        .fontSize(AppTheme.FONT_BODY)
        .fontWeight(FontWeight.Medium)
        .fontColor(shift.worked ? AppTheme.TEXT_TERTIARY : AppTheme.TEXT_PRIMARY)
        .width('100%')
        .maxLines(1)
      Text(`${this.shiftTimeText(shift)} · ${this.formatHours(shift.hours)}` +
        `${shift.room.length > 0 ? ' · ' + shift.room : ''}`)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(shift.worked ? AppTheme.TEXT_TERTIARY : AppTheme.TEXT_SECONDARY)
        .width('100%')
        .maxLines(1)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .opacity(shift.worked ? 0.72 : 1)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  addSheet() {
    Column({ space: 12 }) {
      Text('添加本地排班')
        .fontSize(AppTheme.FONT_TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .width('100%')

      Text('名称')
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width('100%')
      TextInput({ text: this.addName, placeholder: '例如：图书馆助理排班' })
        .height(44)
        .fontSize(AppTheme.FONT_BODY)
        .backgroundColor(AppTheme.SHEET_CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.addName = value;
        })

      Text('星期')
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width('100%')
      Row({ space: 4 }) {
        ForEach([1, 2, 3, 4, 5, 6, 7], (day: number) => {
          Button(weekdayLabel(day).replace('周', ''))
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(this.addWeekday === day ? this.onBrandColor : AppTheme.TEXT_PRIMARY)
            .layoutWeight(1)
            .height(40)
            .padding(0)
            .backgroundColor(this.addWeekday === day ? this.brandColor : AppTheme.SHEET_CARD_BG)
            .borderRadius(20)
            .onClick(() => {
              this.addWeekday = day;
            })
        }, (day: number) => `ws-add-day-${day}`)
      }
      .width('100%')

      Row({ space: 10 }) {
        Column({ space: 4 }) {
          Text('开始节次')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_SECONDARY)
          Select(this.periodOptions())
            .selected(this.addStartPeriod - 1)
            .value(`${this.addStartPeriod}`)
            .onSelect((index: number) => {
              this.addStartPeriod = index + 1;
              if (this.addEndPeriod < this.addStartPeriod) {
                this.addEndPeriod = this.addStartPeriod;
              }
            })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 4 }) {
          Text('结束节次')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_SECONDARY)
          Select(this.periodOptions())
            .selected(this.addEndPeriod - 1)
            .value(`${this.addEndPeriod}`)
            .onSelect((index: number) => {
              this.addEndPeriod = index + 1;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Text(`周次（例如 1-${this.totalWeeks}，可用逗号分隔）`)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width('100%')
      TextInput({ text: this.addWeeksText, placeholder: `1-${this.totalWeeks}` })
        .height(44)
        .fontSize(AppTheme.FONT_BODY)
        .backgroundColor(AppTheme.SHEET_CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.addWeeksText = value;
        })

      Text('地点（可选）')
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width('100%')
      TextInput({ text: this.addRoom, placeholder: '例如：图书馆 201' })
        .height(44)
        .fontSize(AppTheme.FONT_BODY)
        .backgroundColor(AppTheme.SHEET_CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.addRoom = value;
        })

      Button(this.saving ? '保存中…' : '保存排班')
        .width('100%')
        .height(44)
        .backgroundColor(this.brandColor)
        .fontColor(this.onBrandColor)
        .enabled(!this.saving)
        .onClick(() => this.saveAddShift())
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsSheet() {
    Column({ space: 12 }) {
      Text('勤工俭学设置')
        .fontSize(AppTheme.FONT_TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .width('100%')

      Text('时薪（元/小时）')
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width('100%')
      TextInput({ text: this.wageText, placeholder: '23.7' })
        .type(InputType.Number)
        .height(44)
        .fontSize(AppTheme.FONT_BODY)
        .backgroundColor(AppTheme.SHEET_CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.wageText = value;
        })

      Text('岗位 ID（留空自动解析在岗岗位）')
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width('100%')
      TextInput({ text: this.jobIdText, placeholder: '留空自动获取' })
        .height(44)
        .fontSize(AppTheme.FONT_BODY)
        .backgroundColor(AppTheme.SHEET_CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.jobIdText = value;
        })

      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text('1 节课按 1 小时前后扩充')
            .fontSize(AppTheme.FONT_BODY)
            .fontColor(AppTheme.TEXT_PRIMARY)
          Text('统计与补报均按节次数 × 60 分钟，并避开同日前后排班重叠')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.onePeriodSetting })
          .selectedColor(this.brandTextColor)
          .onChange((value: boolean) => {
            this.onePeriodSetting = value;
          })
      }
      .width('100%')
      .height(56)

      Text('云端仅做缺失日期补报，不修改或删除远端已有记录；账号凭据不在本页保存。')
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_TERTIARY)
        .width('100%')
        .lineHeight(16)

      Button(this.saving ? '保存中…' : '保存设置')
        .width('100%')
        .height(44)
        .backgroundColor(this.brandColor)
        .fontColor(this.onBrandColor)
        .enabled(!this.saving)
        .onClick(() => this.saveSettings())
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  reportEntryRow(entry: WorkStudySubmitEntry) {
    Row({ space: 8 }) {
      Text(entry.workDate)
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .width(82)
      Text(this.previewTimeText(entry))
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .layoutWeight(1)
        .maxLines(2)
      Text(this.formatHours(entry.workingHours))
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .width(56)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 10, bottom: 10 })
    .constraintSize({ minHeight: 52 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  reportSheet() {
    Column({ space: 10 }) {
      Text('报送本月工时')
        .fontSize(AppTheme.FONT_TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .width('100%')

      if (this.previewLoading) {
        Row({ space: 8 }) {
          LoadingProgress().width(18).height(18).color(this.brandTextColor)
          Text('正在计算补报预览…')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
        }
        .width('100%')
      } else if (this.preview !== null) {
        Column({ space: 6 }) {
          Text(`本地截至今日 ${this.formatHours(this.preview.plan.localHours)} · 云端 ${this.formatHours(this.preview.plan.remoteHours)}`)
            .fontSize(AppTheme.FONT_BODY)
            .fontColor(AppTheme.TEXT_PRIMARY)
            .width('100%')
          if (!this.preview.remoteKnown) {
            Text('尚未核对云端工时：请先返回刷新云端；当前仅可预览本地待补报日期并复制核对清单。')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor($r('app.color.status_blocked'))
              .width('100%')
              .lineHeight(16)
          }
          Text(this.preview.plan.reason)
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(this.preview.plan.allowed ? AppTheme.TEXT_SECONDARY : $r('app.color.status_fail'))
            .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Divider().color(AppTheme.DIVIDER).opacity(0.5)

        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('包含今天之后的排班')
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor(AppTheme.TEXT_PRIMARY)
            Text('默认只补报截至今天的缺失日期')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.includeFuture })
            .selectedColor(this.brandTextColor)
            .onChange((value: boolean) => this.onIncludeFutureChange(value))
        }
        .width('100%')
        .height(56)

        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('1 节课按 1 小时前后扩充')
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor(AppTheme.TEXT_PRIMARY)
            Text('同一日多段排班不重叠，限制在 00:00–23:59')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.reportOnePeriod })
            .selectedColor(this.brandTextColor)
            .onChange((value: boolean) => this.onReportOnePeriodChange(value))
        }
        .width('100%')
        .height(56)

        Divider().color(AppTheme.DIVIDER).opacity(0.5)

        if (this.preview.plan.toSubmit.length > 0) {
          Text(`待补报 ${this.preview.plan.toSubmit.length} 天（只传缺失日期，远端已有日期自动跳过）`)
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
            .width('100%')
          Scroll() {
            Column() {
              ForEach(this.preview.plan.toSubmit, (entry: WorkStudySubmitEntry) => {
                this.reportEntryRow(entry)
              }, (entry: WorkStudySubmitEntry) => entry.workDate)
            }
            .width('100%')
          }
          .height(190)
          .width('100%')
          .scrollBar(BarState.Off)
        } else {
          Text('没有需要补报的日期（远端已有日期不会重复报送）')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .width('100%')
        }

        Text('绝不覆盖或删除远端已有记录；确认后仅新增缺失日期条目。')
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_TERTIARY)
          .width('100%')
          .lineHeight(16)

        if (this.reportMessage.length > 0) {
          Text(this.reportMessage)
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
            .width('100%')
        }

        Row({ space: 8 }) {
          Button('复制核对清单')
            .layoutWeight(1)
            .height(44)
            .fontSize(AppTheme.FONT_BODY)
            .backgroundColor(AppTheme.SHEET_CARD_BG)
            .fontColor(AppTheme.TEXT_PRIMARY)
            .onClick(() => this.copyReport())
          Button(this.submitting ? '报送中…' : '确认报送')
            .layoutWeight(1)
            .height(44)
            .fontSize(AppTheme.FONT_BODY)
            .backgroundColor(this.reportCanConfirm() ? this.brandColor : AppTheme.SHEET_CARD_BG)
            .fontColor(this.reportCanConfirm() ? this.onBrandColor : AppTheme.TEXT_SECONDARY)
            .enabled(this.reportCanConfirm())
            .onClick(() => this.confirmReport())
        }
        .width('100%')
      } else {
        Text(this.reportMessage.length > 0 ? this.reportMessage : '暂无预览数据')
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .width('100%')
      }
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  sheetBuilder() {
    if (this.sheetMode === 'add') {
      this.addSheet()
    } else if (this.sheetMode === 'settings') {
      this.settingsSheet()
    } else if (this.sheetMode === 'report') {
      this.reportSheet()
    }
  }

  build() {
    HdsNavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          if (!this.hasSemester && !this.loading) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
                .fontSize(18)
                .fontColor([$r('app.color.status_fail')])
              Text('当前没有学期或尚未同步课表，无法统计排班。')
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor($r('app.color.status_fail'))
                .layoutWeight(1)
                .lineHeight(18)
              Button('去同步')
                .height(42)
                .fontSize(AppTheme.FONT_CAPTION)
                .backgroundColor(this.brandColor)
                .fontColor(this.onBrandColor)
                .onClick(() => this.onOpenSync())
            }
            .width('100%')
            .padding({ left: 14, right: 12, top: 10, bottom: 10 })
            .backgroundColor($r('app.color.profile_card_bg'))
            .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
            .borderRadius(18)
            .border({ width: 0.5, color: '#66FFFFFF' })
          }

          if (this.error.length > 0) {
            Row({ space: 10 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
                .fontSize(18)
                .fontColor([$r('app.color.status_fail')])
              Text(this.error)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor($r('app.color.status_fail'))
                .layoutWeight(1)
                .lineHeight(18)
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 10, bottom: 10 })
            .backgroundColor($r('app.color.profile_card_bg'))
            .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
            .borderRadius(18)
            .border({ width: 0.5, color: '#66FFFFFF' })
          }

          Row({ space: 8 }) {
            RoundIconButton({
              icon: $r('sys.symbol.chevron_left'),
              label: '上个月',
              onTap: () => this.changeMonth(-1)
            })
            Text(monthLabel(this.month))
              .fontSize(AppTheme.FONT_TITLE)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.TEXT_PRIMARY)
              .maxLines(1)
              .textAlign(TextAlign.Center)
              .layoutWeight(1)
            RoundIconButton({
              icon: $r('sys.symbol.chevron_right'),
              label: '下个月',
              onTap: () => this.changeMonth(1)
            })
          }
          .width('100%')

          Row({ space: 8 }) {
            Button('导入排班')
              .layoutWeight(1)
              .height(40)
              .fontSize(AppTheme.FONT_CAPTION)
              .backgroundColor(AppTheme.SHEET_CARD_BG)
              .fontColor(AppTheme.TEXT_PRIMARY)
              .onClick(() => this.onOpenImport())
            Button('设置')
              .layoutWeight(1)
              .height(40)
              .fontSize(AppTheme.FONT_CAPTION)
              .backgroundColor(AppTheme.SHEET_CARD_BG)
              .fontColor(AppTheme.TEXT_PRIMARY)
              .onClick(() => this.openSettingsSheet())
          }
          .width('100%')

          this.summaryCard()
          this.remoteCard()

          if (this.undoToken !== null) {
            Row({ space: 8 }) {
              Text(`已请假：${this.undoLabel}`)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_PRIMARY)
                .layoutWeight(1)
              Button(this.acting ? '处理中' : '撤销')
                .height(40)
                .fontSize(AppTheme.FONT_CAPTION)
                .backgroundColor(AppTheme.SHEET_CARD_BG)
                .fontColor(this.brandTextColor)
                .enabled(!this.acting)
                .onClick(() => {
                  if (!this.acting) {
                    this.undoLeave();
                  }
                })
            }
            .width('100%')
            .padding({ left: 14, right: 12, top: 10, bottom: 10 })
            .backgroundColor($r('app.color.profile_card_bg'))
            .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
            .borderRadius(18)
            .border({ width: 0.5, color: '#66FFFFFF' })
          }

          Row() {
            Text('本月排班')
              .fontSize(AppTheme.FONT_TITLE)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.TEXT_PRIMARY)
            Blank()
            Text(`${this.summary.shifts.length} 次`)
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor(AppTheme.TEXT_SECONDARY)
          }
          .width('100%')

          Column() {
            if (this.loading) {
              Column({ space: 8 }) {
                LoadingProgress().width(24).height(24).color(this.brandTextColor)
                Text('正在读取本地排班…')
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(AppTheme.TEXT_TERTIARY)
              }
              .width('100%')
              .padding(30)
              .alignItems(HorizontalAlign.Center)
            } else if (this.summary.shifts.length === 0) {
              Column({ space: 10 }) {
                Text('本月暂无排班')
                  .fontSize(AppTheme.FONT_BODY)
                  .fontColor(AppTheme.TEXT_SECONDARY)
                Text('可在本地添加排班课程，或导入排班表；课程名含「排班」或 ID 以 shift: 开头的手动课程会计入统计。')
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor(AppTheme.TEXT_TERTIARY)
                  .textAlign(TextAlign.Center)
                  .lineHeight(16)
                Row({ space: 8 }) {
                  Button('添加排班')
                    .layoutWeight(1)
                    .height(42)
                    .fontSize(AppTheme.FONT_CAPTION)
                    .backgroundColor(this.brandColor)
                    .fontColor(this.onBrandColor)
                    .onClick(() => this.openAddSheet())
                  Button('导入排班')
                    .layoutWeight(1)
                    .height(42)
                    .fontSize(AppTheme.FONT_CAPTION)
                    .backgroundColor(AppTheme.SHEET_CARD_BG)
                    .fontColor(AppTheme.TEXT_PRIMARY)
                    .onClick(() => this.onOpenImport())
                }
                .width('100%')
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 24, bottom: 24 })
              .alignItems(HorizontalAlign.Center)
            } else {
              ForEach(this.summary.shifts, (shift: WorkStudyShift, index: number) => {
                this.shiftRow(shift)
                if (index < this.summary.shifts.length - 1) {
                  Divider()
                    .color(AppTheme.DIVIDER)
                    .opacity(0.5)
                    .margin({ left: 16, right: 16 })
                }
              }, (shift: WorkStudyShift) => this.shiftKey(shift))
            }
          }
          .width('100%')
          .backgroundColor($r('app.color.profile_card_bg'))
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
          .borderRadius(AppTheme.CARD_RADIUS)
          .border({ width: 0.5, color: '#66FFFFFF' })
          .clip(true)

          Text('排班工时仅保存在本机，计薪与补报结果请以学校学工系统为准；云端写入须经严格单调校验与显式确认。')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .width('100%')
            .lineHeight(17)
            .padding({ top: 4, bottom: 20 })
        }
        .width('100%')
        .padding({
          left: AppTheme.PAGE_PADDING,
          right: AppTheme.PAGE_PADDING,
          top: AppTheme.TALL_PAGE_TOP_INSET + 20,
          bottom: AppTheme.SPACE_XXL
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)
    }
    .titleBar(immersiveTitleBar('勤工俭学'))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .backgroundColor(AppTheme.BG)
    .bindSheet(this.showSheet, this.sheetBuilder(), {
      height: this.sheetMode === 'report' ? 720 : 620,
      dragBar: true,
      showClose: true,
      blurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
      backgroundColor: AppTheme.SHEET_BG,
      radius: { topLeft: 32, topRight: 32, bottomLeft: 0, bottomRight: 0 },
      onDisappear: () => {
        this.showSheet = false;
      }
    })
  }
}
