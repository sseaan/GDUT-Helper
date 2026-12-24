import { LengthMetrics } from '@kit.ArkUI';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppTheme } from '../../common/Theme';
import { ThemeColor } from '../../common/ThemeColor';
import { immersiveTitleBar, titleBarAction } from '../../common/TitleBarOptions';
import { JxfwError, JxfwErrorKind } from '../../services/jxfw/JxfwModels';
import { JxfwSession } from '../../services/jxfw/JxfwSession';
import { currentTermCode, isValidTermCode, termLabel } from '../../services/jxfw/JxfwTerms';
import { EvaluationLogic } from '../../services/evaluation/EvaluationLogic';
import {
  EvalBatchError,
  EvalBatchProgress,
  EvalBatchResult,
  EvalCourseMatch,
  EvalForm,
  EvalItem,
  EvalOption,
  EvalPreset,
  EvalQuestion,
  EvalSubmission,
  EvalValidationResult,
  EvaluationPresets,
  evalDoneCount,
  evalPendingCount
} from '../../services/evaluation/EvaluationModels';
import { EvaluationService } from '../../services/evaluation/EvaluationService';

@Component
struct EvalStat {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Prop label: string = '';
  @Prop value: string = '';

  @Prop compact: boolean = false;

  build() {
    Column({ space: 2 }) {
      Text(this.value)
        .fontSize(this.compact ? AppTheme.FONT_BODY : 18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.brandTextColor)
        .maxLines(1)
        .lineHeight(this.compact ? 20 : 24)
        .textAlign(TextAlign.Center)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.label)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .maxLines(1)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Center)
  }
}

@Component
struct EvalOptionItem {
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Prop label: string = '';
  @Prop selected: boolean = false;
  onSelect: () => void = () => {};

  build() {
    Column({ space: 2 }) {
      Text(this.label)
        .fontSize(AppTheme.FONT_CAPTION)
        .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.selected ? this.brandTextColor : AppTheme.TEXT_PRIMARY)
        .lineHeight(18)
        .textAlign(TextAlign.Center)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.selected) {
        Row()
          .width(16)
          .height(2)
          .borderRadius(1)
          .backgroundColor(this.brandColor)
      }
    }
    .alignItems(HorizontalAlign.Center)
    .constraintSize({ minWidth: 56, minHeight: 42, maxWidth: '100%' })
    .justifyContent(FlexAlign.Center)
    .padding({ left: 9, right: 9, top: 5, bottom: 5 })
    .backgroundColor(this.selected ? ThemeColor.alpha(this.brandColor, 0.16) : AppTheme.BG)
    .border({ width: this.selected ? 1.5 : 0.5,
      color: this.selected ? this.brandColor : AppTheme.DIVIDER })
    .borderRadius(12)
    .accessibilityText(this.label)
    .accessibilitySelected(this.selected)
    .onClick(() => this.onSelect())
  }
}

@Component
struct EvalPresetText {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Prop label: string = '';
  @Prop selected: boolean = false;
  onSelect: () => void = () => {};

  build() {
    Text(this.label)
      .fontSize(AppTheme.FONT_CHIP)
      .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Regular)
      .fontColor(this.selected ? this.brandTextColor : AppTheme.TEXT_SECONDARY)
      .height(40)
      .constraintSize({ minWidth: 40 })
      .textAlign(TextAlign.Center)
      .padding({ left: 4, right: 4 })
      .onClick(() => this.onSelect())
  }
}

@Component
export struct EvaluationPage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @StorageLink('jxfwSessionRevision') @Watch('onSessionChange') sessionRevision: number = 0;
  onOpenSync: () => void = () => {};
  initialCourse: string = '';
  initialTerm: string = '';
  @State term: string = currentTermCode(new Date());
  @State items: EvalItem[] = [];
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State fetchedAt: string = '';
  @State submittingPdm: string = '';
  @State batchRunning: boolean = false;
  @State batchDone: number = 0;
  @State batchTotal: number = 0;
  @State batchCurrentName: string = '';
  @State batchPresetKey: string = 'EXCELLENT';
  @State batchComment: string = '';
  @State batchErrors: EvalBatchError[] = [];
  @State showSheet: boolean = false;
  @State sheetMode: string = 'detail';
  @State activeItem: EvalItem | null = null;
  @State form: EvalForm | null = null;
  @State formLoading: boolean = false;
  @State formError: string = '';
  @State answers: Map<string, string> = new Map<string, string>();
  @State impressionScore: number = EvaluationPresets.EXCELLENT.impressionDefault;
  @State comment: string = '';
  @State scoreReason: string = '';
  @State selectedPresetKey: string = '';
  @State submitting: boolean = false;
  @State validationText: string = '';
  @State showValidation: boolean = false;
  private initialHandled: boolean = false;
  private sessionEpoch: number = 0;
  private sessionActive: boolean = false;
  private sessionAccount: string = '';
  private loadInFlight: boolean = false;
  private loadEpoch: number = -1;
  private loadAccount: string = '';
  private reloadAfterLoad: boolean = false;

  aboutToAppear(): void {
    const requestedTerm: string = this.initialTerm.trim();
    if (isValidTermCode(requestedTerm)) {
      this.term = requestedTerm;
    }
    this.sessionActive = JxfwSession.isLoggedIn();
    this.sessionAccount = this.sessionActive ? JxfwSession.getUsername().trim() : '';
    this.load(true);
  }

  onSessionChange(): void {
    const loggedIn: boolean = JxfwSession.isLoggedIn();
    if (!loggedIn) {
      const hadSession: boolean = this.sessionActive || this.sessionAccount.length > 0;
      this.sessionActive = false;
      this.sessionAccount = '';
      this.reloadAfterLoad = false;
      if (hadSession) {
        this.discardSessionState();
      }
      return;
    }
    const account: string = JxfwSession.getUsername().trim();
    const wasActive: boolean = this.sessionActive;
    const previousAccount: string = this.sessionAccount;
    const accountChanged: boolean = wasActive &&
      previousAccount.length > 0 && account.length > 0 && previousAccount !== account;
    this.sessionActive = true;
    if (account.length > 0) {
      this.sessionAccount = account;
    }
    if (accountChanged) {
      this.discardSessionState();
    }
    if (!wasActive || accountChanged) {
      this.scheduleReloadForSession();
    }
  }

  private discardSessionState(): void {
    this.sessionEpoch++;
    this.resetSessionState();
  }

  private scheduleReloadForSession(): void {
    if (this.loadInFlight) {
      if (this.loadEpoch !== this.sessionEpoch && !this.canRecoverLoadForSession()) {
        this.reloadAfterLoad = true;
      }
      return;
    }
    this.load(false);
  }

  private canRecoverLoadForSession(): boolean {
    if (!this.sessionActive || !JxfwSession.isLoggedIn()) {
      return false;
    }
    if (this.loadAccount.length === 0) {
      return true;
    }
    const currentAccount: string = JxfwSession.getUsername().trim();
    return currentAccount.length > 0 && currentAccount === this.loadAccount;
  }

  private listResultApplies(epoch: number, account: string): boolean {
    if (this.sessionEpoch === epoch) {
      return true;
    }
    if (!JxfwSession.isLoggedIn()) {
      return false;
    }
    if (account.length === 0) {
      return true;
    }
    const currentAccount: string = JxfwSession.getUsername().trim();
    return currentAccount.length > 0 && currentAccount === account;
  }

  private adoptLiveSession(): void {
    if (!JxfwSession.isLoggedIn()) {
      return;
    }
    this.sessionActive = true;
    const currentAccount: string = JxfwSession.getUsername().trim();
    if (currentAccount.length > 0) {
      this.sessionAccount = currentAccount;
    }
  }

  private writeSessionValid(epoch: number, revision: number, account: string): boolean {
    if (this.sessionEpoch !== epoch || this.sessionRevision !== revision ||
      !this.sessionActive || !JxfwSession.isLoggedIn()) {
      return false;
    }
    const currentAccount: string = JxfwSession.getUsername().trim();
    return account.length === 0 || currentAccount.length === 0 || currentAccount === account;
  }

  private resetSessionState(): void {
    this.items = [];
    this.loading = false;
    this.refreshing = false;
    this.error = '';
    this.fetchedAt = '';
    this.submittingPdm = '';
    this.batchRunning = false;
    this.batchDone = 0;
    this.batchTotal = 0;
    this.batchCurrentName = '';
    this.batchErrors = [];
    this.showSheet = false;
    this.sheetMode = 'detail';
    this.activeItem = null;
    this.form = null;
    this.formLoading = false;
    this.formError = '';
    this.answers = new Map<string, string>();
    this.impressionScore = EvaluationPresets.EXCELLENT.impressionDefault;
    this.comment = '';
    this.scoreReason = '';
    this.selectedPresetKey = '';
    this.submitting = false;
    this.validationText = '';
    this.showValidation = false;
    this.initialHandled = false;
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (error) {
      // Toast is optional.
    }
  }

  private formatTime(value: number): string {
    if (value <= 0) {
      return '';
    }
    const date: Date = new Date(value);
    const pad = (input: number): string => `${input}`.padStart(2, '0');
    return `更新于 ${date.getMonth() + 1}月${date.getDate()}日 ${pad(date.getHours())}:${pad(date.getMinutes())}`;
  }

  private isActiveTermItem(item: EvalItem): boolean {
    const itemTerm: string = item.term.trim();
    const activeTerm: string = this.term.trim();
    return itemTerm.length === 0 || activeTerm.length === 0 || itemTerm === activeTerm;
  }

  private async load(manual: boolean): Promise<void> {
    if (this.loadInFlight) {
      return;
    }
    const epoch: number = this.sessionEpoch;
    const account: string = this.sessionAccount;
    this.loadInFlight = true;
    this.loadEpoch = epoch;
    this.loadAccount = account;
    this.reloadAfterLoad = false;
    this.refreshing = true;
    this.error = '';
    if (this.items.length === 0) {
      this.loading = true;
    }
    try {
      const loaded: EvalItem[] = await EvaluationService.loadItems(this.term);
      if (!this.listResultApplies(epoch, account)) {
        return;
      }
      if (this.sessionEpoch !== epoch) {
        this.adoptLiveSession();
      }
      this.items = loaded.filter((item: EvalItem) => this.isActiveTermItem(item));
      const progressAccount: string = JxfwSession.getUsername().trim().length > 0
        ? JxfwSession.getUsername().trim() : account;
      EvaluationService.recordCardProgress(progressAccount, this.term,
        this.doneCount(), this.items.length);
      this.fetchedAt = this.formatTime(Date.now());
      this.handleInitialCourse();
      if (manual && this.items.length > 0) {
        this.toast('评教名单已更新');
      }
    } catch (error) {
      if (!this.listResultApplies(epoch, account)) {
        return;
      }
      if (this.sessionEpoch !== epoch) {
        this.adoptLiveSession();
      }
      if (error instanceof JxfwError) {
        this.error = error.kind === JxfwErrorKind.SESSION
          ? '教务登录已失效，请先到教务同步重新登录'
          : error.message;
      } else {
        this.error = '评教名单加载失败，请稍后重试';
      }
    } finally {
      if (this.loadEpoch === epoch) {
        this.loadInFlight = false;
        this.loadEpoch = -1;
        this.loadAccount = '';
        if (this.sessionEpoch === epoch) {
          this.loading = false;
          this.refreshing = false;
        }
        const shouldReload: boolean = this.reloadAfterLoad;
        this.reloadAfterLoad = false;
        if (shouldReload && this.sessionActive && JxfwSession.isLoggedIn()) {
          this.load(false);
        }
      }
    }
  }

  private handleInitialCourse(): void {
    if (this.initialHandled || this.initialCourse.trim().length === 0) {
      return;
    }
    const candidates: EvalItem[] =
      this.items.filter((item: EvalItem) => this.isActiveTermItem(item));
    const match: EvalCourseMatch = EvaluationLogic.resolveInitialCourse(candidates, this.initialCourse);
    if (match.status === 'UNIQUE' && match.item !== null) {
      this.initialHandled = true;
      this.openDetail(match.item);
    } else if (match.status === 'NONE') {
      this.initialHandled = true;
      this.toast('评教名单里没有');
    } else if (match.status === 'MULTIPLE') {
      this.initialHandled = true;
      this.toast(`有 ${match.count} 门同名课程请手动选择`);
    }
  }

  private pendingItems(): EvalItem[] {
    return this.items.filter((item: EvalItem) => !item.evaluated);
  }

  private doneItems(): EvalItem[] {
    return this.items.filter((item: EvalItem) => item.evaluated);
  }

  private pendingCount(): number {
    return evalPendingCount(this.items);
  }

  private doneCount(): number {
    return evalDoneCount(this.items);
  }

  private copyAnswers(): Map<string, string> {
    const copy: Map<string, string> = new Map<string, string>();
    this.answers.forEach((value: string, key: string) => {
      copy.set(key, value);
    });
    return copy;
  }

  private emptyItem(): EvalItem {
    return {
      pdm: '', wjdm: '', term: '', targetType: '', evalType: '', targetId: '', targetCode: '',
      targetName: '', teacherName: '', coursePlatformId: '', courseName: '', linkCode: '',
      linkName: '', scheduleType: '', requireImpression: false, impressionRatio: 0,
      impressionLabel: '', hasComment: false, commentLabel: '', questionnaireType: '',
      surveyIndicator: '', evaluatedCount: 0, evaluated: false
    };
  }

  private currentSubmission(): EvalSubmission {
    let item: EvalItem = this.emptyItem();
    if (this.activeItem !== null) {
      item = this.activeItem;
    } else if (this.form !== null) {
      item = this.form.item;
    }
    return {
      item: item,
      selectedOptionIds: this.answers,
      impressionScore: this.impressionScore,
      comment: this.comment,
      scoreReason: this.scoreReason
    };
  }

  private updateValidationText(): void {
    if (this.form === null || this.activeItem === null) {
      this.validationText = '';
      return;
    }
    const validation: EvalValidationResult =
      EvaluationLogic.validateSubmission(this.form, this.currentSubmission());
    this.validationText = validation.errors.join('；');
  }

  private currentScoreText(): string {
    if (this.form === null || this.activeItem === null || this.answers.size === 0) {
      return '--';
    }
    const score: number = EvaluationLogic.computeScore(this.form, this.answers);
    let text: string = score.toFixed(2);
    if (text.endsWith('.00')) {
      return text.substring(0, text.length - 3);
    }
    if (text.endsWith('0')) {
      return text.substring(0, text.length - 1);
    }
    return text;
  }

  private termYearText(): string {
    const code: string = this.term.trim();
    if (!isValidTermCode(code)) {
      return termLabel(this.term);
    }
    const year: number = Number.parseInt(code.substring(0, 4), 10);
    return `${year}–${year + 1}`;
  }

  private termHalfLabel(): string {
    const code: string = this.term.trim();
    if (!isValidTermCode(code)) {
      return '学期';
    }
    return code.substring(4) === '01' ? '第一学期' : '第二学期';
  }

  private detailSubtitle(): string {
    if (this.activeItem === null) {
      return '';
    }
    const teacher: string = this.activeItem.teacherName.length > 0
      ? this.activeItem.teacherName : '教师未标注';
    return this.activeItem.linkName.length > 0 ? `${teacher} · ${this.activeItem.linkName}` : teacher;
  }

  private itemMeta(item: EvalItem): string {
    const teacher: string = item.teacherName.length > 0 ? item.teacherName : '教师未标注';
    return item.linkName.length > 0 ? `${teacher} · ${item.linkName}` : teacher;
  }

  private titleBarOptions(): Record<string, Object> {
    return immersiveTitleBar('教师评价', [
      titleBarAction('刷新', $r('sys.symbol.arrow_clockwise'), () => {
        this.load(true);
      }, !this.loading && !this.refreshing && !this.batchRunning)
    ]);
  }

  private reasonRequired(): boolean {
    if (this.form === null || this.activeItem === null) {
      return false;
    }
    const score: number = EvaluationLogic.computeScore(this.form, this.answers);
    return EvaluationLogic.requiresScoreReason(this.activeItem, score);
  }

  private openDetail(item: EvalItem): void {
    if (this.batchRunning) {
      return;
    }
    this.sheetMode = 'detail';
    this.activeItem = item;
    this.form = null;
    this.formError = '';
    this.formLoading = true;
    this.answers = new Map<string, string>();
    this.impressionScore = EvaluationPresets.EXCELLENT.impressionDefault;
    this.comment = '';
    this.scoreReason = '';
    this.selectedPresetKey = '';
    this.validationText = '';
    this.showValidation = false;
    this.showSheet = true;
    this.loadFormFor(item);
  }

  private async loadFormFor(item: EvalItem): Promise<void> {
    const epoch: number = this.sessionEpoch;
    this.formLoading = true;
    this.formError = '';
    try {
      const loaded: EvalForm = await EvaluationService.loadForm(item);
      if (this.sessionEpoch !== epoch) {
        return;
      }
      if (this.activeItem === null || this.activeItem.pdm !== item.pdm ||
        loaded.item.pdm !== item.pdm) {
        return;
      }
      this.form = loaded;
      this.answers = new Map<string, string>();
      this.selectedPresetKey = '';
      this.impressionScore = EvaluationPresets.EXCELLENT.impressionDefault;
      this.showValidation = false;
      this.updateValidationText();
    } catch (error) {
      if (this.sessionEpoch !== epoch) {
        return;
      }
      if (this.activeItem === null || this.activeItem.pdm !== item.pdm) {
        return;
      }
      this.formError = error instanceof JxfwError
        ? (error.kind === JxfwErrorKind.SESSION
          ? '教务会话已失效，请先到教务同步重新登录'
          : error.message)
        : '评教问卷加载失败，请稍后重试';
    } finally {
      if (this.sessionEpoch === epoch && this.activeItem !== null &&
        this.activeItem.pdm === item.pdm) {
        this.formLoading = false;
      }
    }
  }

  private retryForm(): void {
    if (this.activeItem === null || this.formLoading) {
      return;
    }
    this.loadFormFor(this.activeItem);
  }

  private applyPreset(preset: EvalPreset): void {
    if (this.form === null || this.submitting) {
      return;
    }
    this.selectedPresetKey = preset.key;
    this.answers = EvaluationLogic.buildPresetAnswers(this.form, preset);
    this.impressionScore = preset.impressionDefault;
    this.updateValidationText();
  }

  private selectOption(question: EvalQuestion, option: EvalOption): void {
    if (this.submitting || this.form === null) {
      return;
    }
    const next: Map<string, string> = this.copyAnswers();
    next.set(question.id, option.id);
    this.answers = next;
    this.selectedPresetKey = '';
    this.updateValidationText();
  }

  private confirmSingleSubmit(): void {
    if (this.submitting || this.formLoading || this.form === null || this.activeItem === null) {
      return;
    }
    if (this.form.item.pdm !== this.activeItem.pdm) {
      this.formError = '当前问卷与目标课程不一致，请重新打开课程';
      return;
    }
    const submission: EvalSubmission = this.currentSubmission();
    const validation: EvalValidationResult =
      EvaluationLogic.validateSubmission(this.form, submission);
    if (!validation.valid) {
      this.validationText = validation.errors.join('；');
      this.showValidation = true;
      this.toast(validation.errors.length > 0 ? validation.errors[0] : '请完成必填项');
      return;
    }
    const item: EvalItem = this.activeItem;
    const score: number = validation.score;
    const reSubmit: boolean = item.evaluated;
    this.getUIContext().showAlertDialog({
      title: reSubmit ? '重新提交评价' : '确认提交评价',
      message: `${item.courseName}${item.teacherName.length > 0 ? ' · ' + item.teacherName : ''}\n` +
        `当前得分 ${score.toFixed(2)}` +
        `${reSubmit ? '；该课程已评价过，重新提交会覆盖原评价。' : '。'}\n` +
        '将向教务系统提交真实评价结果，是否继续？',
      autoCancel: true,
      buttons: [
        { value: '取消', action: () => {} },
        {
          value: '确认提交',
          action: () => {
            this.submitSingle();
          }
        }
      ]
    });
  }

  private async submitSingle(): Promise<void> {
    if (this.submitting || this.form === null || this.activeItem === null) {
      return;
    }
    const epoch: number = this.sessionEpoch;
    const revision: number = this.sessionRevision;
    const account: string = this.sessionAccount;
    const form: EvalForm = this.form;
    const item: EvalItem = this.activeItem;
    if (form.item.pdm !== item.pdm) {
      this.formError = '当前问卷与目标课程不一致，请重新打开课程';
      return;
    }
    const submission: EvalSubmission = this.currentSubmission();
    this.submitting = true;
    this.submittingPdm = item.pdm;
    this.formError = '';
    try {
      await EvaluationService.submitOne(form, submission);
      if (!this.writeSessionValid(epoch, revision, account)) {
        return;
      }
      this.toast('评价已提交');
      this.showSheet = false;
      await this.load(false);
    } catch (error) {
      if (!this.writeSessionValid(epoch, revision, account)) {
        return;
      }
      if (error instanceof JxfwError) {
        if (error.kind === JxfwErrorKind.SESSION) {
          this.formError = '教务会话已失效，请先到教务同步重新登录，并到官方系统核对结果';
        } else {
          this.formError = error.message;
        }
      } else {
        this.formError = error instanceof Error ? error.message : '提交失败';
      }
      this.toast('提交未完成，请查看提示');
    } finally {
      if (this.sessionEpoch === epoch) {
        this.submitting = false;
        this.submittingPdm = '';
      }
    }
  }

  private openBatch(): void {
    if (this.batchRunning) {
      return;
    }
    const pending: number = this.pendingCount();
    if (pending === 0) {
      this.toast('没有待评课程');
      return;
    }
    this.sheetMode = 'batch';
    this.activeItem = null;
    this.form = null;
    this.formLoading = false;
    this.formError = '';
    this.batchPresetKey = 'EXCELLENT';
    this.batchComment = '';
    this.batchErrors = [];
    this.batchDone = 0;
    this.batchTotal = pending;
    this.batchCurrentName = '';
    this.showSheet = true;
  }

  private batchPreset(): EvalPreset {
    const preset: EvalPreset | null = EvaluationLogic.presetByKey(this.batchPresetKey);
    return preset !== null ? preset : EvaluationPresets.EXCELLENT;
  }

  private confirmBatch(): void {
    if (this.batchRunning) {
      return;
    }
    const pending: EvalItem[] = this.pendingItems();
    if (pending.length === 0) {
      this.toast('没有待评课程');
      return;
    }
    const preset: EvalPreset = this.batchPreset();
    this.getUIContext().showAlertDialog({
      title: '确认批量评教',
      message: `将按「${preset.label}」档位依次提交 ${pending.length} 门待评课程，` +
        '并逐门显示成功或失败。提交会修改教务系统真实评价结果，过程中不会自动重试，是否继续？',
      autoCancel: true,
      buttons: [
        { value: '取消', action: () => {} },
        {
          value: '开始提交',
          action: () => {
            this.runBatch();
          }
        }
      ]
    });
  }

  private async runBatch(): Promise<void> {
    if (this.batchRunning) {
      return;
    }
    const pending: EvalItem[] = this.pendingItems();
    if (pending.length === 0) {
      return;
    }
    const epoch: number = this.sessionEpoch;
    const revision: number = this.sessionRevision;
    const account: string = this.sessionAccount;
    const preset: EvalPreset = this.batchPreset();
    const comment: string = this.batchComment;
    this.batchRunning = true;
    this.batchDone = 0;
    this.batchTotal = pending.length;
    this.batchCurrentName = '';
    this.batchErrors = [];
    try {
      const result: EvalBatchResult = await EvaluationService.submitAll(pending, preset, comment,
        (progress: EvalBatchProgress) => {
          if (!this.writeSessionValid(epoch, revision, account)) {
            return;
          }
          this.batchDone = progress.done;
          this.batchTotal = progress.total;
          this.batchCurrentName = progress.currentCourseName;
        }, undefined, () => this.writeSessionValid(epoch, revision, account));
      if (!this.writeSessionValid(epoch, revision, account)) {
        return;
      }
      this.batchDone = pending.length;
      this.batchErrors = result.errors;
      if (result.failed === 0) {
        this.toast(`已提交 ${result.submitted} 门评价`);
        this.showSheet = false;
      } else if (result.submitted === 0) {
        this.toast(`评教提交失败 ${result.failed} 门`);
      } else {
        this.toast(`已提交 ${result.submitted} 门，失败 ${result.failed} 门`);
      }
      await this.load(false);
    } catch (error) {
      if (!this.writeSessionValid(epoch, revision, account)) {
        return;
      }
      this.toast(error instanceof Error ? error.message : '批量评教失败');
    } finally {
      if (this.sessionEpoch === epoch) {
        this.batchRunning = false;
        this.batchCurrentName = '';
        this.submittingPdm = '';
      }
    }
  }

  @Builder
  detailPresetRow() {
    Row({ space: 18 }) {
      ForEach(EvaluationPresets.ALL, (preset: EvalPreset) => {
        EvalPresetText({
          label: preset.label,
          selected: this.selectedPresetKey === preset.key,
          onSelect: () => this.applyPreset(preset)
        })
      }, (preset: EvalPreset) =>
        `${preset.key}-${this.selectedPresetKey === preset.key ? '1' : '0'}`)
    }
    .width('100%')
    .height(40)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  batchPresetRow() {
    Row({ space: 18 }) {
      ForEach(EvaluationPresets.ALL, (preset: EvalPreset) => {
        EvalPresetText({
          label: preset.label,
          selected: this.batchPresetKey === preset.key,
          onSelect: () => {
            this.batchPresetKey = preset.key;
          }
        })
      }, (preset: EvalPreset) =>
        `${preset.key}-${this.batchPresetKey === preset.key ? '1' : '0'}`)
    }
    .width('100%')
    .height(40)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  itemRow(item: EvalItem) {
    Row({ space: 8 }) {
      Column({ space: 3 }) {
        Text(item.courseName)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .lineHeight(20)
        Text(this.itemMeta(item))
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (item.evaluated && item.evaluatedCount > 1) {
        Text(`${item.evaluatedCount} 次`)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_TERTIARY)
      }
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([AppTheme.TEXT_TERTIARY])
    }
    .width('100%')
    .padding({ left: 14, right: 12, top: 12, bottom: 12 })
    .onClick(() => this.openDetail(item))
  }

  @Builder
  questionBlock(question: EvalQuestion, displayNumber: number) {
    Column({ space: 12 }) {
      Row({ space: 4 }) {
        Text(`${displayNumber}.`)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.brandTextColor)
          .lineHeight(21)
        Text(question.title)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .lineHeight(21)
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      if (question.options.length > 0) {
        Flex({
          direction: FlexDirection.Row,
          wrap: FlexWrap.Wrap,
          justifyContent: FlexAlign.Start,
          alignItems: ItemAlign.Start,
          space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(8) }
        }) {
          ForEach(question.options, (option: EvalOption) => {
            EvalOptionItem({
              label: option.label,
              selected: this.answers.get(question.id) === option.id,
              onSelect: () => this.selectOption(question, option)
            })
          }, (option: EvalOption) =>
            `${question.id}-${option.id}-${this.answers.get(question.id) === option.id ? '1' : '0'}`)
        }
        .width('100%')
      } else {
        Text('该题没有可选项')
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_TERTIARY)
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  submitButton() {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.square_and_pencil'))
          .fontSize(20)
          .fontColor([this.submitting ? AppTheme.TEXT_SECONDARY : this.onBrandColor])
        Text(this.submitting ? '提交中…' : (this.activeItem !== null && this.activeItem.evaluated
          ? '重新提交' : '提交评价'))
          .fontSize(AppTheme.FONT_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.submitting ? AppTheme.TEXT_SECONDARY : this.onBrandColor)
      }
    }
    .width('100%')
    .height(54)
    .backgroundColor(this.submitting ? AppTheme.SHEET_CARD_BG : this.brandColor)
    .borderRadius(27)
    .enabled(!this.submitting && !this.formLoading)
    .onClick(() => this.confirmSingleSubmit())
  }

  @Builder
  detailSheet() {
    Column() {
      Row() {
        Column()
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor('#26000000')
      }
      .width('100%')
      .height(10)
      .justifyContent(FlexAlign.Center)

      if (this.activeItem !== null) {
        Column({ space: 8 }) {
          Row({ space: 12 }) {
            Column({ space: 3 }) {
              Text(this.activeItem.courseName)
                .fontSize(26)
                .fontWeight(FontWeight.Bold)
                .fontColor(AppTheme.TEXT_PRIMARY)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .lineHeight(32)
              Text(this.detailSubtitle())
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Row({ space: 1 }) {
              Text(this.currentScoreText())
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.brandTextColor)
                .maxLines(1)
              if (this.currentScoreText() !== '--') {
                Text('分')
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor(this.brandTextColor)
                  .opacity(0.75)
              }
            }
            .height(30)
            .padding({ left: 12, right: 12 })
            .backgroundColor(ThemeColor.alpha(this.brandColor, 0.14))
            .borderRadius(15)
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)

          if (!this.formLoading && this.formError.length === 0 && this.form !== null) {
            this.detailPresetRow()
          }
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 4, bottom: 6 })
        .alignItems(HorizontalAlign.Start)
      }

      if (this.formLoading) {
        Column({ space: 10 }) {
          LoadingProgress().width(22).height(22).color(this.brandTextColor)
          Text('正在读取问卷…')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.formError.length > 0) {
        Column({ space: 14 }) {
          Text(this.formError)
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor($r('app.color.status_fail'))
            .textAlign(TextAlign.Center)
            .lineHeight(19)
          Button('重试')
            .height(40)
            .padding({ left: 24, right: 24 })
            .fontSize(AppTheme.FONT_BODY)
            .fontColor(this.brandTextColor)
            .backgroundColor(ThemeColor.alpha(this.brandColor, 0.12))
            .borderRadius(20)
            .onClick(() => this.retryForm())
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 24, right: 24, bottom: 32 })
        .justifyContent(FlexAlign.Center)
      } else if (this.form !== null) {
        Scroll() {
          Column({ space: 22 }) {
            ForEach(this.form.questions, (question: EvalQuestion, index: number) => {
              this.questionBlock(question, index + 1)
            }, (question: EvalQuestion) => `${question.id}-${this.answers.get(question.id)}`)

            if (this.activeItem !== null && this.activeItem.requireImpression) {
              Column({ space: 4 }) {
                Row() {
                  Text(this.activeItem.impressionLabel.length > 0
                    ? this.activeItem.impressionLabel : '印象分')
                    .fontSize(AppTheme.FONT_CAPTION)
                    .fontColor(AppTheme.TEXT_PRIMARY)
                  Blank()
                  Text(`${this.impressionScore}`)
                    .fontSize(AppTheme.FONT_BODY)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.brandTextColor)
                }
                .width('100%')
                Slider({
                  value: this.impressionScore,
                  min: 1,
                  max: 100,
                  step: 1
                })
                  .width('100%')
                  .selectedColor(this.brandColor)
                  .trackColor(AppTheme.SHEET_CARD_BG)
                  .blockColor(this.brandColor)
                  .onChange((value: number) => {
                    this.impressionScore = Math.round(value);
                    this.updateValidationText();
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }

            if (this.activeItem !== null && this.activeItem.hasComment) {
              Column({ space: 6 }) {
                Text(this.activeItem.commentLabel.length > 0
                  ? this.activeItem.commentLabel : '评语')
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(AppTheme.TEXT_PRIMARY)
                  .width('100%')
                TextArea({ text: this.comment, placeholder: '可选' })
                  .width('100%')
                  .height(76)
                  .fontSize(AppTheme.FONT_CAPTION)
                  .backgroundColor(AppTheme.SHEET_CARD_BG)
                  .borderRadius(14)
                  .padding(12)
                  .onChange((value: string) => {
                    this.comment = value;
                    this.updateValidationText();
                  })
              }
              .width('100%')
            }

            if (this.reasonRequired()) {
              Column({ space: 6 }) {
                Text('评分说明（必填）')
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor($r('app.color.status_fail'))
                  .width('100%')
                TextArea({ text: this.scoreReason, placeholder: '当前评分低于要求，请填写评分说明' })
                  .width('100%')
                  .height(76)
                  .fontSize(AppTheme.FONT_CAPTION)
                  .backgroundColor(AppTheme.SHEET_CARD_BG)
                  .borderRadius(14)
                  .padding(12)
                  .onChange((value: string) => {
                    this.scoreReason = value;
                    this.updateValidationText();
                  })
              }
              .width('100%')
            }

            Text('提交会写入教务系统真实评价结果，需再次确认；结果无法确认时请到官方系统核对，不要重复提交。')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .width('100%')
              .lineHeight(16)
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 10, bottom: 24 })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.TopStart)
        .scrollBar(BarState.Off)

        Column({ space: 8 }) {
          if (this.showValidation && this.validationText.length > 0) {
            Text(this.validationText)
              .fontSize(AppTheme.FONT_TINY)
              .fontColor($r('app.color.status_fail'))
              .width('100%')
              .lineHeight(16)
          }
          this.submitButton()
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 8, bottom: 16 })
      }
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  batchSheet() {
    Column() {
      Row() {
        Column()
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor('#26000000')
      }
      .width('100%')
      .height(10)
      .justifyContent(FlexAlign.Center)

      Column({ space: 8 }) {
        Text('批量评教')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .width('100%')
        Text(`将依次处理 ${this.pendingCount()} 门待评课程，已评课程不会重复提交。`)
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .width('100%')
          .lineHeight(18)
        this.batchPresetRow()
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 4, bottom: 6 })
      .alignItems(HorizontalAlign.Start)

      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 6 }) {
            Text('评语（可选；低分需要评分说明时作为评分说明）')
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor(AppTheme.TEXT_PRIMARY)
              .width('100%')
            TextArea({ text: this.batchComment, placeholder: '可选' })
              .width('100%')
              .height(76)
              .fontSize(AppTheme.FONT_CAPTION)
              .backgroundColor(AppTheme.SHEET_CARD_BG)
              .borderRadius(14)
              .padding(12)
              .onChange((value: string) => {
                this.batchComment = value;
              })
          }
          .width('100%')

          if (this.batchRunning) {
            Column({ space: 4 }) {
              Text(`提交进度 ${this.batchDone}/${this.batchTotal}`)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(this.brandTextColor)
                .width('100%')
              if (this.batchCurrentName.length > 0) {
                Text(`正在提交：${this.batchCurrentName}`)
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor(AppTheme.TEXT_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
            }
            .width('100%')
          }

          if (this.batchErrors.length > 0) {
            Column({ space: 4 }) {
              Text(`失败 ${this.batchErrors.length} 门`)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor($r('app.color.status_fail'))
                .width('100%')
              ForEach(this.batchErrors, (failure: EvalBatchError) => {
                Text(`${failure.courseName}：${failure.message}`)
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor($r('app.color.status_fail'))
                  .width('100%')
                  .lineHeight(16)
              }, (failure: EvalBatchError) => `${failure.pdm}-${failure.message}`)
            }
            .width('100%')
            .padding(12)
            .backgroundColor(ThemeColor.alpha(this.brandColor, 0.10))
            .borderRadius(14)
          }

          Text('批量提交会逐门读取问卷并提交；单门解析或提交失败只记录该门，不会中断其余课程，也不会自动重试写入。提交会修改教务系统真实评价结果，需再次确认。')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .width('100%')
            .lineHeight(16)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 10, bottom: 24 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)

      Column() {
        Button(this.batchRunning
          ? `提交中 ${this.batchDone}/${this.batchTotal}`
          : `确认批量评教（${this.pendingCount()} 门）`)
          .width('100%')
          .height(54)
          .borderRadius(27)
          .fontSize(AppTheme.FONT_TITLE)
          .fontWeight(FontWeight.Medium)
          .enabled(!this.batchRunning && this.pendingCount() > 0)
          .backgroundColor(this.batchRunning || this.pendingCount() === 0
            ? AppTheme.SHEET_CARD_BG : this.brandColor)
          .fontColor(this.batchRunning || this.pendingCount() === 0
            ? AppTheme.TEXT_SECONDARY : this.onBrandColor)
          .onClick(() => this.confirmBatch())
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: 16 })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  sheetContent() {
    if (this.sheetMode === 'batch') {
      this.batchSheet()
    } else {
      this.detailSheet()
    }
  }

  build() {
    HdsNavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          if (this.error.length > 0) {
            Row({ space: 8 }) {
              Text(this.error)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor($r('app.color.status_fail'))
                .lineHeight(18)
                .layoutWeight(1)
              if (this.error.includes('登录')) {
                Text('去登录')
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(this.brandTextColor)
                  .onClick(() => this.onOpenSync())
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .backgroundColor(ThemeColor.alpha(this.brandColor, 0.10))
            .borderRadius(16)
          }

          Row() {
            Column() {
              EvalStat({ label: '待评', value: `${this.pendingCount()}` })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)

            Divider()
              .vertical(true)
              .height(28)
              .color(AppTheme.DIVIDER)
              .strokeWidth(0.5)

            Column() {
              EvalStat({ label: '已评', value: `${this.doneCount()}/${this.items.length}` })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)

            Divider()
              .vertical(true)
              .height(28)
              .color(AppTheme.DIVIDER)
              .strokeWidth(0.5)

            Column() {
              EvalStat({ label: this.termHalfLabel(), value: this.termYearText(), compact: true })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.profile_card_bg'))
          .borderRadius(AppTheme.CARD_RADIUS)
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
          .border({ width: 0.5, color: '#66FFFFFF' })
          .alignItems(VerticalAlign.Center)

          Row({ space: 10 }) {
            Text(this.fetchedAt.length > 0 ? this.fetchedAt : '仅本页内存')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (this.batchRunning) {
              Text(`批量提交中 ${this.batchDone}/${this.batchTotal}`)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(this.brandTextColor)
            } else {
              Text('批量评教')
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(this.pendingCount() > 0 ? this.brandTextColor : AppTheme.TEXT_TERTIARY)
                .opacity(this.pendingCount() > 0 ? 1 : 0.6)
                .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                .backgroundColor(this.pendingCount() > 0
                  ? ThemeColor.alpha(this.brandColor, 0.12) : AppTheme.CARD_BG)
                .borderRadius(16)
                .onClick(() => {
                  if (this.pendingCount() > 0 && !this.batchRunning) {
                    this.openBatch();
                  }
                })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.loading) {
            Column({ space: 8 }) {
              LoadingProgress().width(24).height(24).color(this.brandTextColor)
              Text('正在读取评教名单…')
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_TERTIARY)
            }
            .width('100%')
            .padding(40)
          } else if (this.items.length === 0) {
            Column({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.doc_plaintext'))
                .fontSize(34)
                .fontColor([AppTheme.TEXT_TERTIARY])
              Text('暂无评教记录')
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_SECONDARY)
              Text('可能当前学期没有待评任务，或评教尚未开放。')
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_TERTIARY)
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .padding(36)
          } else {
            if (this.pendingItems().length > 0) {
              Row({ space: 6 }) {
                Row()
                  .width(6)
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor(this.brandColor)
                Text('待评')
                  .fontSize(AppTheme.FONT_CHIP)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppTheme.TEXT_PRIMARY)
                Text(`${this.pendingItems().length}`)
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(AppTheme.TEXT_SECONDARY)
              }
              .width('100%')
              .height(22)
              .alignItems(VerticalAlign.Center)

              Column() {
                ForEach(this.pendingItems(), (item: EvalItem, index: number) => {
                  Column() {
                    this.itemRow(item)
                    if (index < this.pendingItems().length - 1) {
                      Divider()
                        .color(AppTheme.DIVIDER)
                        .strokeWidth(0.5)
                        .opacity(0.6)
                        .margin({ left: 14, right: 14 })
                    }
                  }
                  .width('100%')
                }, (item: EvalItem) =>
                  `${item.pdm}-${item.evaluated ? 'done' : 'pending'}-${item.evaluatedCount}`)
              }
              .width('100%')
              .backgroundColor(AppTheme.CARD_BG)
              .borderRadius(18)
            }

            if (this.doneItems().length > 0) {
              Row({ space: 6 }) {
                Row()
                  .width(6)
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor($r('app.color.status_pass'))
                Text('已评')
                  .fontSize(AppTheme.FONT_CHIP)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppTheme.TEXT_PRIMARY)
                Text(`${this.doneItems().length}`)
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(AppTheme.TEXT_SECONDARY)
              }
              .width('100%')
              .height(22)
              .alignItems(VerticalAlign.Center)
              .margin({ top: 2 })

              Column() {
                ForEach(this.doneItems(), (item: EvalItem, index: number) => {
                  Column() {
                    this.itemRow(item)
                    if (index < this.doneItems().length - 1) {
                      Divider()
                        .color(AppTheme.DIVIDER)
                        .strokeWidth(0.5)
                        .opacity(0.6)
                        .margin({ left: 14, right: 14 })
                    }
                  }
                  .width('100%')
                }, (item: EvalItem) =>
                  `${item.pdm}-${item.evaluated ? 'done' : 'pending'}-${item.evaluatedCount}`)
              }
              .width('100%')
              .backgroundColor(AppTheme.CARD_BG)
              .borderRadius(18)
            }
          }

          Text('提交会写入教务系统真实评价结果，需手动确认。')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .width('100%')
            .lineHeight(17)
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
    .titleBar(this.titleBarOptions())
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .backgroundColor(AppTheme.BG)
    .bindSheet(this.showSheet, this.sheetContent(), {
      height: SheetSize.LARGE,
      dragBar: true,
      showClose: false,
      blurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
      backgroundColor: AppTheme.SHEET_BG,
      radius: { topLeft: 32, topRight: 32, bottomLeft: 0, bottomRight: 0 },
      keyboardAvoidMode: SheetKeyboardAvoidMode.RESIZE_ONLY,
      onDisappear: () => {
        this.showSheet = false;
      }
    })
  }
}
