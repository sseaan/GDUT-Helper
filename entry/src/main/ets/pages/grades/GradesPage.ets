import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppTheme } from '../../common/Theme';
import { isRecentPersonalData } from '../../common/PersonalDataCache';
import { immersiveTitleBar, titleBarAction } from '../../common/TitleBarOptions';
import { GradeCache, GradeSummary, JxfwGrade } from '../../domain/model/GradeModels';
import { GradeService } from '../../services/grades/GradeService';
import { JxfwGradeParser } from '../../services/jxfw/JxfwGradeParser';
import { JxfwError, JxfwErrorKind } from '../../services/jxfw/JxfwModels';
import { JxfwSession } from '../../services/jxfw/JxfwSession';
import { START_REPLAY_STOPPED_MESSAGE } from '../../services/taskcenter/EgudutTranscriptClient';

@Component
struct GradeStat {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @Prop label: ResourceStr = '';
  @Prop value: string = '';

  build() {
    Column({ space: 3 }) {
      Text(this.value)
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.brandTextColor)
      Text(this.label)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }
}

@Component
export struct GradesPage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @StorageLink('jxfwSessionRevision') @Watch('onSessionChange') sessionRevision: number = 0;
  onOpenSync: () => void = () => {};
  onOpenEvaluation: (course: string, term: string) => void = () => {};
  @State grades: JxfwGrade[] = [];
  @State summary: GradeSummary = {
    totalCredits: 0,
    earnedCredits: 0,
    gpaCredits: 0,
    weightedGpa: 0,
    count: 0
  };
  @State terms: string[] = [];
  @State selectedTerm: string = '';
  @State categories: string[] = [];
  @State selectedCategory: string = '';
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State updatedAt: string = '';
  @State error: string = '';
  @State errorNeedsLogin: boolean = false;
  private sessionEpoch: number = 0;
  private sessionActive: boolean = false;
  private sessionAccount: string = '';
  private syncBusy: boolean = false;
  private syncEpoch: number = -1;
  private syncAccount: string = '';
  private transcriptBusy: boolean = false;
  private transcriptEpoch: number = -1;
  private transcriptAccount: string = '';
  private pendingReload: boolean = false;
  private cacheClearDeferred: boolean = false;
  private clearingCache: boolean = false;

  aboutToAppear(): void {
    this.sessionActive = JxfwSession.isLoggedIn();
    this.sessionAccount = this.sessionActive ? JxfwSession.getUsername().trim() : '';
    this.load();
  }

  onSessionChange(): void {
    const loggedIn: boolean = JxfwSession.isLoggedIn();
    const account: string = loggedIn ? JxfwSession.getUsername().trim() : '';
    if (!loggedIn) {
      const hadSession: boolean = this.sessionActive || this.sessionAccount.length > 0;
      this.sessionActive = false;
      this.sessionAccount = '';
      this.pendingReload = false;
      if (hadSession) {
        this.discardSessionData(true);
      }
      return;
    }
    const wasActive: boolean = this.sessionActive;
    const previousAccount: string = this.sessionAccount;
    const accountChanged: boolean = wasActive &&
      previousAccount.length > 0 && account.length > 0 && previousAccount !== account;
    this.sessionActive = true;
    if (account.length > 0) {
      this.sessionAccount = account;
    }
    if (accountChanged) {
      this.pendingReload = false;
      this.discardSessionData(true);
    }
    if (!wasActive || accountChanged) {
      this.scheduleReloadForSession();
    }
  }

  private discardSessionData(clearCache: boolean): void {
    this.sessionEpoch++;
    this.grades = [];
    this.summary = {
      totalCredits: 0,
      earnedCredits: 0,
      gpaCredits: 0,
      weightedGpa: 0,
      count: 0
    };
    this.terms = [];
    this.selectedTerm = '';
    this.categories = [];
    this.selectedCategory = '';
    this.loading = false;
    this.refreshing = false;
    this.updatedAt = '';
    this.clearError();
    if (clearCache) {
      if (this.syncBusy || this.transcriptBusy) {
        this.cacheClearDeferred = true;
      } else {
        this.startCacheClear();
      }
    }
  }

  private startCacheClear(): void {
    if (this.clearingCache) {
      return;
    }
    this.clearingCache = true;
    GradeService.clearCache(this.context()).then(() => {
      this.clearingCache = false;
      this.startPendingLoad();
    }).catch(() => {
      this.clearingCache = false;
      this.startPendingLoad();
    });
  }

  private canRecoverRequestForSession(busy: boolean, account: string): boolean {
    if (!busy || !this.sessionActive || !JxfwSession.isLoggedIn()) {
      return false;
    }
    if (account.length === 0) {
      return true;
    }
    const currentAccount: string = JxfwSession.getUsername().trim();
    return currentAccount.length > 0 && currentAccount === account;
  }

  private resultAppliesToSession(epoch: number, account: string): boolean {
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

  private cancelDeferredClearForRecovery(): void {
    this.cacheClearDeferred = false;
    this.pendingReload = false;
  }

  private scheduleReloadForSession(): void {
    if (this.clearingCache || this.syncBusy || this.transcriptBusy) {
      if (this.syncBusy && this.canRecoverRequestForSession(this.syncBusy, this.syncAccount)) {
        this.cancelDeferredClearForRecovery();
        return;
      }
      if (this.transcriptBusy &&
        this.canRecoverRequestForSession(this.transcriptBusy, this.transcriptAccount)) {
        this.cancelDeferredClearForRecovery();
        return;
      }
      const syncCurrent: boolean = this.syncBusy && this.syncEpoch === this.sessionEpoch;
      const transcriptCurrent: boolean = this.transcriptBusy &&
        this.transcriptEpoch === this.sessionEpoch;
      if (!syncCurrent && !transcriptCurrent) {
        this.pendingReload = true;
      }
      return;
    }
    this.load();
  }

  private startPendingLoad(): void {
    if (this.clearingCache || this.syncBusy || this.transcriptBusy) {
      return;
    }
    if (!this.pendingReload) {
      return;
    }
    this.pendingReload = false;
    if (this.sessionActive) {
      this.load();
    }
  }

  private finishRequest(): void {
    if (this.syncBusy || this.transcriptBusy) {
      return;
    }
    if (this.cacheClearDeferred) {
      this.cacheClearDeferred = false;
      this.startCacheClear();
      return;
    }
    this.startPendingLoad();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async load(): Promise<void> {
    const epoch: number = this.sessionEpoch;
    if (this.grades.length === 0) {
      this.loading = true;
    }
    let cache: GradeCache | null = null;
    try {
      cache = await GradeService.loadCache(this.context());
      if (this.sessionEpoch !== epoch) {
        return;
      }
      if (cache !== null) {
        this.apply(cache);
      }
    } catch (error) {
      // Cache is optional.
    } finally {
      if (this.sessionEpoch === epoch) {
        this.loading = false;
      }
    }
    if (this.sessionEpoch !== epoch) {
      return;
    }
    if (cache !== null && isRecentPersonalData(cache.updatedAt)) {
      // 72 小时内的成功缓存直接展示，不重拉教务也不创建成绩单草稿；
      // 仍保留缺失提示，手动刷新和缓存过期后继续走原兜底流程。
      if (GradeService.hasMissingGrades(cache.grades)) {
        this.error = this.missingMessage();
        this.errorNeedsLogin = false;
      } else {
        this.clearError();
      }
      return;
    }
    await this.refresh(false);
  }

  private clearError(): void {
    this.error = '';
    this.errorNeedsLogin = false;
  }

  private adoptRecoveredSession(epoch: number): void {
    if (this.sessionEpoch !== epoch) {
      this.adoptLiveSession();
      this.cancelDeferredClearForRecovery();
    }
  }

  private incomplete(): boolean {
    return this.grades.length === 0 || GradeService.hasMissingGrades(this.grades);
  }

  private missingMessage(): string {
    return this.grades.length > 0
      ? '部分课程成绩暂时无法查询，请稍后重试'
      : '暂时无法查询成绩，请稍后重试';
  }

  private shouldFallbackTranscript(cache: GradeCache | null, manual: boolean): boolean {
    if (cache === null) {
      return true;
    }
    return GradeService.shouldQueryTranscript(cache, manual);
  }

  private titleBarOptions(): Record<string, Object> {
    return immersiveTitleBar($r('app.string.campus_grades'), [
      titleBarAction('刷新', $r('sys.symbol.arrow_clockwise'), () => {
        this.refresh(true);
      }, !this.loading && !this.refreshing && !this.syncBusy && !this.transcriptBusy)
    ]);
  }

  private async refresh(manual: boolean = false): Promise<void> {
    if (this.syncBusy || this.transcriptBusy) {
      return;
    }
    const epoch: number = this.sessionEpoch;
    const account: string = this.sessionAccount;
    this.syncBusy = true;
    this.syncEpoch = epoch;
    this.syncAccount = account;
    this.refreshing = true;
    this.clearError();
    let jxfwFailed: boolean = false;
    let jxfwNeedsLogin: boolean = false;
    let shouldQuery: boolean = false;
    try {
      try {
        const cache: GradeCache = await GradeService.sync(this.context());
        if (!this.resultAppliesToSession(epoch, account)) {
          return;
        }
        this.adoptRecoveredSession(epoch);
        this.apply(cache);
        shouldQuery = GradeService.shouldQueryTranscript(cache, manual);
      } catch (error) {
        if (!this.resultAppliesToSession(epoch, account)) {
          return;
        }
        this.adoptRecoveredSession(epoch);
        jxfwFailed = true;
        jxfwNeedsLogin = error instanceof JxfwError &&
          (error.kind === JxfwErrorKind.SESSION || error.kind === JxfwErrorKind.CREDENTIALS);
        let cached: GradeCache | null = null;
        try {
          cached = await GradeService.loadCache(this.context());
          if (!this.resultAppliesToSession(epoch, account)) {
            return;
          }
          this.adoptRecoveredSession(epoch);
          if (cached !== null) {
            this.apply(cached);
          }
        } catch (cacheError) {
          // Old cache is optional; keep whatever is already displayed.
        }
        shouldQuery = this.shouldFallbackTranscript(cached, manual);
      }
      if (shouldQuery) {
        this.transcriptBusy = true;
        this.transcriptEpoch = epoch;
        this.transcriptAccount = account;
        try {
          const transcriptCache: GradeCache = await GradeService.syncTranscript(this.context());
          if (!this.resultAppliesToSession(epoch, account)) {
            return;
          }
          this.adoptRecoveredSession(epoch);
          this.apply(transcriptCache);
          if (this.incomplete()) {
            this.error = this.missingMessage();
          } else if (jxfwFailed) {
            this.error = '';
            this.errorNeedsLogin = false;
          }
          if (manual && this.error.length === 0) {
            this.toast('成绩已更新');
          }
        } catch (error) {
          if (!this.resultAppliesToSession(epoch, account)) {
            return;
          }
          this.adoptRecoveredSession(epoch);
          let needsLogin: boolean = jxfwNeedsLogin;
          let diagnostic: string = '';
          if (error instanceof JxfwError) {
            needsLogin = needsLogin || error.kind === JxfwErrorKind.CREDENTIALS;
            diagnostic = this.safeTranscriptDiagnostic(error);
          } else {
            diagnostic = '成绩单查询失败，请稍后重试';
          }
          this.errorNeedsLogin = needsLogin;
          this.error = this.incomplete()
            ? this.missingMessage()
            : '成绩更新失败，当前显示本地缓存';
          if (manual && diagnostic.length > 0) {
            this.toast(diagnostic);
          }
        } finally {
          this.transcriptBusy = false;
          this.transcriptEpoch = -1;
          this.transcriptAccount = '';
        }
      } else if (jxfwFailed) {
        this.errorNeedsLogin = jxfwNeedsLogin;
        this.error = this.incomplete()
          ? this.missingMessage()
          : '成绩更新失败，当前显示本地缓存';
      } else if (this.incomplete()) {
        this.error = this.missingMessage();
      } else if (manual) {
        this.toast('成绩已更新');
      }
    } finally {
      this.syncBusy = false;
      this.syncEpoch = -1;
      this.syncAccount = '';
      if (this.sessionEpoch === epoch) {
        this.refreshing = false;
      }
      this.finishRequest();
    }
  }

  private safeTranscriptProtocolDetail(message: string): string {
    const exact: string[] = [
      '统一认证页面结构已变化，请稍后重试',
      '统一认证登录失败，请检查账号或稍后重试',
      '统一认证跳转失败，请稍后重试',
      '统一认证跳转次数过多',
      '统一认证已通过，但目标系统会话建立失败',
      '统一认证缺少加密参数',
      '统一认证成功，但未取得成绩单服务会话',
      '办事大厅未确认登录，请稍后重试',
      '无权访问成绩单服务（HTTP 403）',
      '无权访问成绩单服务',
      '成绩单页面结构已变化，请稍后重试',
      '学校办事大厅暂不允许读取成绩单表单',
      '成绩单启动页信息无效，请稍后重试',
      '成绩单启动申请失败，请稍后重试',
      '成绩单明确业务拒绝或暂不能发起',
      '成绩单已有未完成或草稿申请',
      '成绩单页面缺少校验信息',
      '成绩单页面缺少步骤信息',
      '成绩单页面内容为空白',
      '成绩单页面返回了非预期的官方地址',
      '成绩单页面跳转次数过多',
      '成绩单接口校验失败，请稍后重试',
      '成绩单查询失败，请稍后重试',
      '成绩单页面加载失败，请稍后重试',
      '成绩单返回无法解析',
      '成绩单接口返回错误'
    ];
    for (const item of exact) {
      if (message === item) {
        return item;
      }
    }
    if (/^成绩单页面返回异常（HTTP \d{3}）$/.test(message) ||
      /^成绩单服务 HTTP \d{3}$/.test(message)) {
      return message;
    }
    return '办事大厅成绩单接口返回异常，请稍后重试';
  }

  private safeTranscriptDiagnostic(error: JxfwError): string {
    switch (error.kind) {
      case JxfwErrorKind.SESSION:
        return error.message === START_REPLAY_STOPPED_MESSAGE
          ? '申请流程会话已失效，已停止重试，请确认后再查询'
          : '重新登录后仍无法读取成绩单，请稍后再试';
      case JxfwErrorKind.CREDENTIALS:
        return '统一认证凭据不可用，请到教务同步检查账号和密码';
      case JxfwErrorKind.CAPTCHA:
        return '统一认证需要验证码，请先在浏览器完成验证后重试';
      case JxfwErrorKind.SMS:
        return '统一认证需要短信验证，请先完成验证后重试';
      case JxfwErrorKind.NETWORK: {
        if (error.message.indexOf('统一认证') >= 0) {
          return '无法连接学校统一认证，请检查网络后重试';
        }
        const httpMatch: RegExpExecArray | null = /HTTP (\d{3})/.exec(error.message);
        if (httpMatch !== null) {
          return `成绩单服务网络请求失败（HTTP ${httpMatch[1]}），请稍后重试`;
        }
        if (error.message.indexOf('办事大厅') >= 0) {
          return '无法连接学校办事大厅，请检查网络后重试';
        }
        return '成绩单查询网络请求失败，请检查网络后重试';
      }
      case JxfwErrorKind.PROTOCOL:
        return this.safeTranscriptProtocolDetail(error.message);
      default:
        return '成绩单查询失败，当前显示本地缓存';
    }
  }

  private apply(cache: GradeCache): void {
    this.grades = cache.grades;
    this.summary = JxfwGradeParser.summary(cache.grades);
    const terms: string[] = [];
    for (const grade of cache.grades) {
      if (terms.indexOf(grade.term) < 0) {
        terms.push(grade.term);
      }
    }
    terms.sort((a: string, b: string) => b.localeCompare(a));
    this.terms = terms;
    if (this.selectedTerm.length > 0 && terms.indexOf(this.selectedTerm) < 0) {
      this.selectedTerm = '';
    }
    const categories: string[] = [];
    for (const grade of cache.grades) {
      const key: string = this.categoryKey(grade);
      if (categories.indexOf(key) < 0) {
        categories.push(key);
      }
    }
    categories.sort((a: string, b: string) => a.localeCompare(b));
    this.categories = categories;
    if (this.selectedCategory.length > 0 && categories.indexOf(this.selectedCategory) < 0) {
      this.selectedCategory = '';
    }
    this.updatedAt = this.formatTime(cache.updatedAt);
  }

  private formatTime(value: number): string {
    if (value <= 0) {
      return '';
    }
    const date: Date = new Date(value);
    return `更新于 ${date.getMonth() + 1}月${date.getDate()}日 ${`${date.getHours()}`.padStart(2, '0')}:${`${date.getMinutes()}`.padStart(2, '0')}`;
  }

  private categoryKey(grade: JxfwGrade): string {
    return grade.category.length > 0 ? grade.category : '__none__';
  }

  private categoryLabel(category: string): string {
    return category === '__none__' ? '未分类' : category;
  }

  private gradeKey(grade: JxfwGrade): string {
    return [grade.term, grade.code, grade.name, grade.credit, grade.score, grade.gpa,
      grade.category, grade.studyMode, grade.examType, grade.status,
      grade.unevaluated === true ? 'unevaluated' : 'normal'].join('|');
  }

  private filtered(): JxfwGrade[] {
    return this.grades.filter((grade: JxfwGrade) => {
      if (this.selectedTerm.length > 0 && grade.term !== this.selectedTerm) {
        return false;
      }
      if (this.selectedCategory.length > 0 && this.categoryKey(grade) !== this.selectedCategory) {
        return false;
      }
      return true;
    });
  }

  private gpaText(): string {
    return this.summary.weightedGpa > 0 ? this.summary.weightedGpa.toFixed(2) : '--';
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (error) {
      // ignore
    }
  }

  @Builder
  gradeRow(grade: JxfwGrade) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(grade.name)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .maxLines(1)
        Text(`${grade.code} · ${grade.credit} 学分${grade.category.length > 0 ? ' · ' + grade.category : ''}`)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_TERTIARY)
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Column({ space: 2 }) {
        Text(grade.score.length > 0 ? grade.score : '待出分')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(JxfwGradeParser.isPassed(grade) || grade.score.length === 0
            ? AppTheme.TEXT_PRIMARY : '#C7362B')
        if (JxfwGradeParser.isUnevaluated(grade)) {
          Row({ space: 4 }) {
            Text('未评教')
              .fontSize(9)
              .fontColor('#C7362B')
            Text('去评教')
              .fontSize(9)
              .fontColor(this.brandTextColor)
              .onClick(() => this.onOpenEvaluation(grade.name, grade.term))
          }
        } else {
          Text(grade.gpa > 0 ? `绩点 ${grade.gpa.toFixed(1)}` : grade.status)
            .fontSize(9)
            .fontColor(AppTheme.TEXT_TERTIARY)
        }
      }
      .alignItems(HorizontalAlign.End)
    }
    .width('100%')
    .height(64)
    .padding({ left: 16, right: 16 })
    .onClick(() => {
      // Detail expansion is intentionally minimal; the row already shows score and GPA.
    })
  }

  build() {
    HdsNavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          if (this.error.length > 0) {
            Row({ space: 8 }) {
              Text(this.error)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor('#C7362B')
                .layoutWeight(1)
              if (this.errorNeedsLogin) {
                Text('去教务登录')
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(this.brandTextColor)
                  .onClick(() => this.onOpenSync())
              }
            }
            .width('100%')
            .padding(12)
            .backgroundColor('#FFF0EE')
            .borderRadius(14)
          }

          Row() {
            GradeStat({ label: '学分加权均绩', value: this.gpaText() })
            GradeStat({ label: '已修学分', value: this.summary.earnedCredits.toFixed(1) })
            GradeStat({ label: '课程数', value: `${this.summary.count}` })
          }
          .width('100%')
          .padding({ top: 16, bottom: 16 })
          .backgroundColor($r('app.color.profile_card_bg'))
          .borderRadius(24)
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
          .border({ width: 0.5, color: '#66FFFFFF' })

          Row() {
            Text(this.refreshing ? '正在补齐成绩…' :
              (this.updatedAt.length > 0 ? this.updatedAt : '本地缓存'))
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
            Blank()
          }
          .width('100%')

          Scroll() {
            Row({ space: 8 }) {
              Text('全部学期')
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(this.selectedTerm.length === 0 ? this.onBrandColor : AppTheme.TEXT_PRIMARY)
                .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                .backgroundColor(this.selectedTerm.length === 0 ? this.brandColor : AppTheme.CARD_BG)
                .borderRadius(16)
                .onClick(() => { this.selectedTerm = ''; })
              ForEach(this.terms, (term: string) => {
                Text(JxfwGradeParser.termLabel(term))
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(this.selectedTerm === term ? this.onBrandColor : AppTheme.TEXT_PRIMARY)
                  .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                  .backgroundColor(this.selectedTerm === term ? this.brandColor : AppTheme.CARD_BG)
                  .borderRadius(16)
                  .onClick(() => { this.selectedTerm = term; })
              }, (term: string) => term)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .align(Alignment.TopStart)
          .width('100%')

          if (this.categories.length > 0) {
            Scroll() {
              Row({ space: 8 }) {
                Text('全部类别')
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor(this.selectedCategory.length === 0 ? this.onBrandColor : AppTheme.TEXT_PRIMARY)
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .backgroundColor(this.selectedCategory.length === 0 ? this.brandColor : AppTheme.CARD_BG)
                  .borderRadius(14)
                  .onClick(() => { this.selectedCategory = ''; })
                ForEach(this.categories, (category: string) => {
                  Text(this.categoryLabel(category))
                    .fontSize(AppTheme.FONT_TINY)
                    .fontColor(this.selectedCategory === category ? this.onBrandColor : AppTheme.TEXT_PRIMARY)
                    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                    .backgroundColor(this.selectedCategory === category ? this.brandColor : AppTheme.CARD_BG)
                    .borderRadius(14)
                    .onClick(() => { this.selectedCategory = category; })
                }, (category: string) => category)
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }

          if (this.filtered().length === 0) {
            Column({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.doc_plaintext'))
                .fontSize(34)
                .fontColor([AppTheme.TEXT_TERTIARY])
              Text(this.loading ? '正在读取成绩…' : '暂无成绩')
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_SECONDARY)
            }
            .width('100%')
            .padding(40)
          } else {
            ForEach(this.filtered(), (grade: JxfwGrade) => {
              Column() {
                this.gradeRow(grade)
              }
              .width('100%')
              .backgroundColor(AppTheme.CARD_BG)
              .borderRadius(16)
            }, (grade: JxfwGrade) => this.gradeKey(grade))
          }
        }
        .width('100%')
        .padding({
          left: AppTheme.PAGE_PADDING,
          right: AppTheme.PAGE_PADDING,
          top: AppTheme.TALL_PAGE_TOP_INSET + 20,
          bottom: AppTheme.CONTENT_BOTTOM_INSET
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
  }
}
