import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { ErkeCapsuleSurface, ErkeSegmentedControl } from '../../components/ErkeCapsule';
import { AppTheme } from '../../common/Theme';
import { ThemeColor } from '../../common/ThemeColor';
import { immersiveTitleBar, titleBarAction } from '../../common/TitleBarOptions';
import {
  ERKE_PAGE_SIZE,
  ErkeActivity,
  ErkeActivityDetail,
  ErkeActivityPage,
  ErkeActivityQuery,
  ErkeActivitySort,
  ErkeActivityStatusFilter,
  ErkeActivityVisualState,
  ErkeApplyState,
  ErkeDashboard,
  ErkeError,
  ErkeErrorKind,
  ErkeModuleProgress,
  ErkeOverview,
  ErkeParticipateRecord,
  ErkePeriodRecord
} from '../../services/erke/ErkeModels';
import {
  applyErkeActivityQuery,
  buildErkeCampusFilterIds,
  erkeApplyDisabled,
  erkeApplyStateLabel,
  erkeCampusLabel,
  erkeVisualStateLabel,
  filterErkeActivitiesByKeyword,
  filterErkePeriodRecords,
  formatErkeDateTime,
  formatErkePeriods,
  mergeErkeActivities,
  resolveErkeActivityVisualState,
  resolveErkeApplyState
} from '../../services/erke/ErkeLogic';
import { ErkeService } from '../../services/erke/ErkeService';
import {
  buildErkeModuleRows,
  erkeModuleDisplayName,
  erkeTermSummary,
  resolveErkeModuleProgressPercent,
  sortErkePeriods,
  withErkeActivityTimes
} from '../../services/erke/ErkeProgress';
import {
  buildErkeDetailInfoSections,
  buildErkeDetailRecordLines,
  cleanErkeDetailText,
  erkeActivityApplyTimeText,
  erkeActivityDetailMetaText,
  erkeActivityDetailVisualLabel,
  erkeDetailContentText,
  ErkeDetailInfoRow,
  ErkeDetailInfoSections,
  ErkeDetailRecordLine,
  isErkeDetailContentLong
} from './ErkeDetailFormat';

const STATUS_OPTIONS: ErkeActivityStatusFilter[] = [
  ErkeActivityStatusFilter.ALL,
  ErkeActivityStatusFilter.APPLYING,
  ErkeActivityStatusFilter.ONGOING,
  ErkeActivityStatusFilter.ENDED
];

const SORT_OPTIONS: ErkeActivitySort[] = [
  ErkeActivitySort.DEFAULT,
  ErkeActivitySort.LATEST,
  ErkeActivitySort.SOONEST,
  ErkeActivitySort.MOST_PERIODS
];

/**
 * 广场筛选胶囊必须用独立组件的 @Prop：多参数 @Builder 按值传递，
 * 筛选标签/菜单更新时不会重绘，界面会一直停在首次渲染的文案。
 */
@Component
struct ErkeSquareFilterPill {
  @Prop label: string = '';
  @Prop brandColor: string = '#0A59F7';
  @Prop optionLabels: string[] = [];
  onSelectIndex: (index: number) => void = () => {};

  private menuItems(): MenuElement[] {
    const items: MenuElement[] = [];
    for (let i = 0; i < this.optionLabels.length; i++) {
      const index: number = i;
      items.push({
        value: this.optionLabels[i],
        action: () => {
          this.onSelectIndex(index);
        }
      });
    }
    return items;
  }

  build() {
    ErkeCapsuleSurface({
      brandColor: this.brandColor,
      capsuleHeight: 40,
      capsuleRadius: 20,
      weight: 1
    }) {
      Row({ space: 4 }) {
        Text(this.label)
          .fontSize(AppTheme.FONT_CHIP)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_down'))
          .fontSize(12)
          .fontColor([AppTheme.TEXT_TERTIARY])
      }
      .width('100%')
      .height('100%')
      .padding({ left: 12, right: 10 })
      .accessibilityText(this.label)
      .bindMenu(this.menuItems())
    }
  }
}

@Component
struct ErkeLoadMoreButton {
  @Prop loading: boolean = false;
  @Prop brandTextColor: string = '#0A59F7';
  onTap: () => void = () => {};

  build() {
    Button(this.loading ? '加载中…' : '加载更多')
      .width('100%')
      .height(40)
      .fontSize(AppTheme.FONT_CAPTION)
      .fontColor(this.brandTextColor)
      .backgroundColor(AppTheme.CARD_BG)
      .borderRadius(20)
      .enabled(!this.loading)
      .accessibilityText(this.loading ? '正在加载更多' : '加载更多')
      .onClick(() => {
        this.onTap();
      })
  }
}

@Component
export struct ErkePage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @StorageLink('jxfwSessionRevision') @Watch('onJxfwSession') jxfwSessionRevision: number = 0;
  onOpenSync: () => void = () => {};

  @State section: number = 0;
  @State overview: ErkeOverview | null = null;
  @State modules: ErkeModuleProgress[] = [];
  @State periodRecords: ErkePeriodRecord[] = [];
  @State selectedModuleId: number = 0;
  @State updatedAt: number = 0;
  @State loading: boolean = false;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State needLogin: boolean = false;
  @State nowMs: number = Date.now();

  @State myActivities: ErkeActivity[] = [];
  @State myPage: number = 1;
  @State myHasMore: boolean = false;
  @State myLoading: boolean = false;
  @State myAppending: boolean = false;
  @State myError: string = '';
  @State myKeyword: string = '';

  @State squareActivities: ErkeActivity[] = [];
  @State squarePage: number = 1;
  @State squareHasMore: boolean = false;
  @State squareLoading: boolean = false;
  @State squareAppending: boolean = false;
  @State squareError: string = '';
  @State squareKeyword: string = '';
  @State appliedSquareKeyword: string = '';
  @State squareStatus: ErkeActivityStatusFilter = ErkeActivityStatusFilter.ALL;
  @State squareSort: ErkeActivitySort = ErkeActivitySort.DEFAULT;
  @State squareCampusId: number = 0;
  @State campusIds: number[] = [0, 1, 2, 3, 4, 5];

  @State showDetail: boolean = false;
  @State detail: ErkeActivityDetail | null = null;
  @State detailLoading: boolean = false;
  @State detailError: string = '';
  @State detailApplying: boolean = false;
  @State detailScheduleBusy: boolean = false;
  @State detailScheduled: boolean = false;
  @State detailContentExpanded: boolean = false;
  @State detailMoreExpanded: boolean = false;
  @State applyNotice: string = '';
  @State scheduleNotice: string = '';

  private dashboardRequestId: number = 0;
  private detailRequestId: number = 0;
  private detailSessionId: number = 0;
  private detailCurrentId: number = 0;
  private myRequestId: number = 0;
  private squareRequestId: number = 0;
  private squareQueryKey: string = '';
  private myLoaded: boolean = false;
  private squareLoaded: boolean = false;
  private campusInitialized: boolean = false;

  aboutToAppear(): void {
    this.loadDashboard(false);
  }

  aboutToDisappear(): void {
    ErkeService.release();
    this.resetState();
  }

  private onJxfwSession(): void {
    ErkeService.release();
    this.resetState();
    this.loadDashboard(false);
  }

  private resetState(): void {
    this.dashboardRequestId++;
    this.detailRequestId++;
    this.detailSessionId++;
    this.myRequestId++;
    this.squareRequestId++;
    this.loading = false;
    this.refreshing = false;
    this.overview = null;
    this.modules = [];
    this.periodRecords = [];
    this.selectedModuleId = 0;
    this.updatedAt = 0;
    this.error = '';
    this.needLogin = false;
    this.myActivities = [];
    this.myPage = 1;
    this.myHasMore = false;
    this.myLoading = false;
    this.myAppending = false;
    this.myError = '';
    this.squareActivities = [];
    this.squarePage = 1;
    this.squareHasMore = false;
    this.squareLoading = false;
    this.squareAppending = false;
    this.squareError = '';
    this.showDetail = false;
    this.detail = null;
    this.detailCurrentId = 0;
    this.detailLoading = false;
    this.detailError = '';
    this.detailApplying = false;
    this.detailScheduleBusy = false;
    this.detailScheduled = false;
    this.detailContentExpanded = false;
    this.detailMoreExpanded = false;
    this.applyNotice = '';
    this.scheduleNotice = '';
    this.myLoaded = false;
    this.squareLoaded = false;
    this.campusInitialized = false;
    this.squareCampusId = 0;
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

  private isAuthError(error: Object): boolean {
    if (!(error instanceof ErkeError)) {
      return false;
    }
    return error.kind === ErkeErrorKind.CREDENTIALS ||
      error.kind === ErkeErrorKind.SESSION ||
      error.kind === ErkeErrorKind.CAPTCHA ||
      error.kind === ErkeErrorKind.SMS;
  }

  private errorText(error: Object, fallback: string): string {
    return error instanceof ErkeError ? error.message : fallback;
  }

  private applyDashboard(dashboard: ErkeDashboard, autoSyncPeriods: boolean = true): void {
    this.overview = dashboard.overview;
    this.modules = dashboard.modules;
    this.periodRecords = dashboard.periodRecords;
    this.updatedAt = dashboard.fetchedAt;
    this.nowMs = Date.now();
    if (this.selectedModuleId > 0 &&
      !this.modules.some((item: ErkeModuleProgress) => item.id === this.selectedModuleId)) {
      this.selectedModuleId = 0;
    }
    this.campusIds = buildErkeCampusFilterIds(dashboard.overview.campusId, this.squareActivities);
    if (!this.campusInitialized) {
      this.squareCampusId = dashboard.overview.campusId > 0 ? dashboard.overview.campusId : 0;
      this.campusInitialized = true;
    }
    if (this.section === 1 && autoSyncPeriods) {
      this.ensurePeriodActivityTimes();
    }
  }

  private applyMyPage(result: ErkeActivityPage, reset: boolean, fallbackPage: number): void {
    this.myLoaded = true;
    this.myPage = result.currentPage > 0 ? result.currentPage : fallbackPage;
    this.myHasMore = result.currentPage < result.lastPage;
    this.myActivities = reset ? result.items
      : mergeErkeActivities(this.myActivities, result.items);
    this.nowMs = Date.now();
  }

  private async loadDashboard(force: boolean, autoLoadSection: boolean = true): Promise<void> {
    if (this.loading || this.refreshing) {
      return;
    }
    const requestId: number = ++this.dashboardRequestId;
    const initial: boolean = this.overview === null;
    if (initial) {
      this.loading = true;
    } else {
      this.refreshing = true;
    }
    this.error = '';
    this.needLogin = false;
    try {
      const dashboard: ErkeDashboard = await ErkeService.loadDashboard(force);
      if (requestId !== this.dashboardRequestId) {
        return;
      }
      this.applyDashboard(dashboard);
      if (autoLoadSection) {
        if (this.section === 0 && !this.myLoaded && !this.myLoading) {
          this.loadMy(true);
        } else if (this.section === 2 && !this.squareLoaded && !this.squareLoading) {
          this.loadSquare(true);
        }
      }
    } catch (error) {
      if (requestId !== this.dashboardRequestId) {
        return;
      }
      const stale: ErkeDashboard | null = await ErkeService.cachedDashboardSnapshot();
      if (requestId !== this.dashboardRequestId) {
        return;
      }
      let staleMy: ErkeActivityPage | null = null;
      if (this.myActivities.length === 0) {
        staleMy = await ErkeService.cachedMyActivities(1, ERKE_PAGE_SIZE);
        if (requestId !== this.dashboardRequestId) {
          return;
        }
      }
      if (stale !== null) {
        this.applyDashboard(stale, false);
      }
      if (staleMy !== null) {
        this.applyMyPage(staleMy, true, 1);
      }
      this.error = this.errorText(error, '第二课堂数据加载失败，请稍后重试');
      if (this.isAuthError(error)) {
        this.needLogin = true;
      }
    } finally {
      if (requestId === this.dashboardRequestId) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private switchSection(index: number): void {
    if (index < 0 || index > 2) {
      return;
    }
    this.section = index;
    if (index === 0 && !this.myLoaded && !this.myLoading) {
      this.loadMy(true);
    } else if (index === 2 && !this.squareLoaded && !this.squareLoading) {
      this.loadSquare(true);
    }
    if (index === 1) {
      this.ensurePeriodActivityTimes();
    }
  }

  private refreshBusy(): boolean {
    return this.loading || this.refreshing ||
      this.myLoading || this.myAppending ||
      this.squareLoading || this.squareAppending;
  }

  private async refreshCurrent(): Promise<void> {
    if (this.refreshBusy()) {
      return;
    }
    const dashboardTask: Promise<void> = this.loadDashboard(true, false);
    if (this.section === 0) {
      this.loadMy(true, true, true);
    } else if (this.section === 2) {
      this.loadSquare(true);
    }
    await dashboardTask;
  }

  private titleBarOptions(): Record<string, Object> {
    return immersiveTitleBar('第二课堂', [
      titleBarAction('刷新', $r('sys.symbol.arrow_clockwise'), () => {
        this.refreshCurrent();
      }, !this.refreshBusy())
    ]);
  }

  private retryDashboard(): void {
    this.loadDashboard(true);
    if (this.section === 0 || this.myLoaded) {
      this.loadMy(true, true, true);
    }
  }

  private applyMySearch(): void {
    this.myKeyword = this.myKeyword.trim();
    if (!this.myLoaded && !this.myLoading) {
      this.loadMy(true);
    }
  }

  private currentSquareQuery(): ErkeActivityQuery {
    return {
      keyword: this.appliedSquareKeyword,
      status: this.squareStatus,
      sort: this.squareSort,
      campusId: this.squareCampusId,
      pageSize: ERKE_PAGE_SIZE
    };
  }

  private async loadMy(reset: boolean, autoSyncPeriods: boolean = true,
    force: boolean = false): Promise<boolean> {
    if (!reset && (this.myLoading || this.myAppending || !this.myHasMore)) {
      return false;
    }
    const requestId: number = ++this.myRequestId;
    const targetPage: number = reset ? 1 : this.myPage + 1;
    if (reset) {
      this.myLoading = true;
      this.myAppending = false;
      this.myError = '';
    } else {
      this.myAppending = true;
    }
    let succeeded: boolean = false;
    try {
      const result = await ErkeService.loadMyActivities(targetPage, ERKE_PAGE_SIZE, force);
      if (requestId !== this.myRequestId) {
        return false;
      }
      this.applyMyPage(result, reset, targetPage);
      succeeded = true;
      return true;
    } catch (error) {
      if (requestId !== this.myRequestId) {
        return false;
      }
      const message: string = this.errorText(error, '我的活动加载失败，请稍后重试');
      if (reset) {
        const stale = await ErkeService.cachedMyActivities(targetPage, ERKE_PAGE_SIZE);
        if (requestId !== this.myRequestId) {
          return false;
        }
        if (stale !== null && this.myActivities.length === 0) {
          this.applyMyPage(stale, true, targetPage);
        }
        this.myError = message;
      } else {
        this.toast(message);
      }
      if (this.isAuthError(error)) {
        this.needLogin = true;
      }
      return false;
    } finally {
      if (requestId === this.myRequestId) {
        this.myLoading = false;
        this.myAppending = false;
        if (succeeded && autoSyncPeriods && this.section === 1) {
          this.ensurePeriodActivityTimes();
        }
      }
    }
  }

  private loadMoreMy(): void {
    if (!this.myHasMore || this.myLoading || this.myAppending) {
      return;
    }
    this.loadMy(false);
  }

  private async loadSquare(reset: boolean): Promise<void> {
    if (!reset && (this.squareLoading || this.squareAppending || !this.squareHasMore)) {
      return;
    }
    const requestId: number = ++this.squareRequestId;
    const query: ErkeActivityQuery = this.currentSquareQuery();
    const queryKey: string = this.squareQuerySignature();
    const queryChanged: boolean = reset && this.squareQueryKey !== queryKey;
    if (reset) {
      this.squareQueryKey = queryKey;
      this.squareLoading = true;
      this.squareAppending = false;
      this.squareError = '';
      if (queryChanged) {
        // 仅查询条件变更时丢弃旧列表，避免加载中/失败后与新筛选标签错配；
        // 同条件手动刷新/重试保留旧列表，网络失败也能继续展示。
        this.squareLoaded = false;
        this.squareActivities = [];
        this.squarePage = 1;
        this.squareHasMore = false;
      }
    } else {
      this.squareAppending = true;
    }
    try {
      const targetPage: number = reset ? 1 : this.squarePage + 1;
      const result = reset
        ? await ErkeService.loadSquareFirstScreen(query)
        : await ErkeService.loadSquare(query, targetPage);
      if (requestId !== this.squareRequestId) {
        return;
      }
      this.squareLoaded = true;
      this.squareActivities = reset ? result.items
        : mergeErkeActivities(this.squareActivities, result.items);
      this.squarePage = result.currentPage > 0 ? result.currentPage : targetPage;
      this.squareHasMore = result.currentPage < result.lastPage;
      this.campusIds = buildErkeCampusFilterIds(
        this.overview !== null ? this.overview.campusId : 0, this.squareActivities);
      this.nowMs = Date.now();
    } catch (error) {
      if (requestId !== this.squareRequestId) {
        return;
      }
      const message: string = this.errorText(error, '活动广场加载失败，请稍后重试');
      if (reset) {
        this.squareError = message;
        if (queryChanged) {
          this.squareLoaded = false;
          this.squareActivities = [];
          this.squarePage = 1;
          this.squareHasMore = false;
        }
      } else {
        this.toast(message);
      }
      if (this.isAuthError(error)) {
        this.needLogin = true;
      }
    } finally {
      if (requestId === this.squareRequestId) {
        this.squareLoading = false;
        this.squareAppending = false;
      }
    }
  }

  private loadMoreSquare(): void {
    if (!this.squareHasMore || this.squareLoading || this.squareAppending) {
      return;
    }
    this.loadSquare(false);
  }

  private searchSquare(): void {
    this.appliedSquareKeyword = this.squareKeyword.trim();
    this.loadSquare(true);
  }

  private selectStatus(status: ErkeActivityStatusFilter): void {
    if (this.squareStatus === status) {
      return;
    }
    this.squareStatus = status;
    this.loadSquare(true);
  }

  private selectSort(sort: ErkeActivitySort): void {
    if (this.squareSort === sort) {
      return;
    }
    this.squareSort = sort;
    this.loadSquare(true);
  }

  private selectCampus(campusId: number): void {
    if (this.squareCampusId === campusId) {
      return;
    }
    this.squareCampusId = campusId;
    this.loadSquare(true);
  }

  private statusPillLabel(): string {
    return this.squareStatus === ErkeActivityStatusFilter.ALL
      ? '状态' : this.statusLabel(this.squareStatus);
  }

  private sortPillLabel(): string {
    return this.squareSort === ErkeActivitySort.DEFAULT
      ? '排序' : this.sortLabel(this.squareSort);
  }

  private campusPillLabel(): string {
    return this.squareCampusId === 0
      ? '校区' : erkeCampusLabel(this.squareCampusId);
  }

  private statusOptionLabels(): string[] {
    const labels: string[] = [];
    for (let i = 0; i < STATUS_OPTIONS.length; i++) {
      labels.push(this.statusLabel(STATUS_OPTIONS[i]));
    }
    return labels;
  }

  private sortOptionLabels(): string[] {
    const labels: string[] = [];
    for (let i = 0; i < SORT_OPTIONS.length; i++) {
      labels.push(this.sortLabel(SORT_OPTIONS[i]));
    }
    return labels;
  }

  private campusOptionLabels(): string[] {
    const labels: string[] = [];
    for (let i = 0; i < this.campusIds.length; i++) {
      labels.push(erkeCampusLabel(this.campusIds[i]));
    }
    return labels;
  }

  private selectStatusAt(index: number): void {
    if (index < 0 || index >= STATUS_OPTIONS.length) {
      return;
    }
    this.selectStatus(STATUS_OPTIONS[index]);
  }

  private selectSortAt(index: number): void {
    if (index < 0 || index >= SORT_OPTIONS.length) {
      return;
    }
    this.selectSort(SORT_OPTIONS[index]);
  }

  private selectCampusAt(index: number): void {
    if (index < 0 || index >= this.campusIds.length) {
      return;
    }
    this.selectCampus(this.campusIds[index]);
  }

  private myFiltered(): ErkeActivity[] {
    return filterErkeActivitiesByKeyword(this.myActivities, this.myKeyword);
  }

  private squareQuerySignature(): string {
    return `${this.appliedSquareKeyword}\u0001${this.squareStatus}\u0001${this.squareSort}\u0001${this.squareCampusId}`;
  }

  private squareItemKey(activity: ErkeActivity): string {
    return [
      this.squareQuerySignature(),
      `${activity.id}`,
      activity.name,
      activity.host,
      activity.groupName,
      activity.address,
      `${activity.campusId}`,
      `${activity.periods}`,
      activity.isLabour ? '1' : '0',
      `${activity.startTimeMs}`,
      `${activity.endTimeMs}`,
      `${activity.enrolled}`,
      `${activity.capacity}`,
      activity.isApplied ? '1' : '0',
      activity.applyStatus,
      activity.activityStatus,
      `${this.visualState(activity)}`,
      `${this.applyStateOf(activity)}`
    ].join('\u0001');
  }

  private squareVisible(): ErkeActivity[] {
    return applyErkeActivityQuery(this.squareActivities, this.currentSquareQuery(), this.nowMs);
  }

  private filteredPeriodRecords(): ErkePeriodRecord[] {
    let selected: ErkeModuleProgress | null = null;
    if (this.selectedModuleId > 0) {
      const found: ErkeModuleProgress | undefined = this.modules.find(
        (item: ErkeModuleProgress) => item.id === this.selectedModuleId);
      selected = found === undefined ? null : found;
    }
    return filterErkePeriodRecords(this.periodRecords, selected);
  }

  private toggleModule(module: ErkeModuleProgress): void {
    if (this.section === 1 && this.selectedModuleId === module.id) {
      this.selectedModuleId = 0;
      this.ensurePeriodActivityTimes();
      return;
    }
    this.selectedModuleId = module.id;
    this.switchSection(1);
  }

  private sortedPeriodRecords(): ErkePeriodRecord[] {
    const withTimes: ErkePeriodRecord[] =
      withErkeActivityTimes(this.filteredPeriodRecords(), this.myActivities);
    return sortErkePeriods(withTimes, true);
  }

  private async ensurePeriodActivityTimes(budget: number = 3): Promise<void> {
    if (this.section !== 1 || this.myLoading || this.myAppending || budget <= 0) {
      return;
    }
    if (!this.myLoaded) {
      const loaded: boolean = await this.loadMy(true, false);
      if (!loaded || this.section !== 1) {
        return;
      }
    }
    let remaining: number = budget;
    while (remaining > 0 && this.section === 1 && this.myHasMore &&
      this.myPage < 5 && this.hasUnmatchedActivityPeriods() &&
      !this.myLoading && !this.myAppending) {
      const pageBefore: number = this.myPage;
      const countBefore: number = this.myActivities.length;
      const loaded: boolean = await this.loadMy(false, false);
      remaining--;
      if (!loaded || this.section !== 1) {
        return;
      }
      if (this.myPage <= pageBefore && this.myActivities.length <= countBefore) {
        return;
      }
    }
  }

  private hasUnmatchedActivityPeriods(): boolean {
    const records: ErkePeriodRecord[] = this.filteredPeriodRecords();
    for (const record of records) {
      if (this.sourceTypeLabel(record.sourceType) !== '活动' || record.activityId <= 0) {
        continue;
      }
      const matched: ErkeActivity | undefined = this.myActivities.find(
        (activity: ErkeActivity) => activity.id === record.activityId);
      if (matched === undefined) {
        return true;
      }
    }
    return false;
  }

  private periodRecordKey(record: ErkePeriodRecord): string {
    const activityTime: string = record.activityTimeText !== undefined ? record.activityTimeText : '';
    return `${record.id}-${record.activityId}-${activityTime}-${record.createdAtText}-${record.periods}`;
  }

  private selectedModuleName(): string {
    if (this.selectedModuleId <= 0) {
      return '全部模块';
    }
    const found: ErkeModuleProgress | undefined = this.modules.find(
      (item: ErkeModuleProgress) => item.id === this.selectedModuleId);
    return found === undefined ? '全部模块' : this.moduleDisplayName(found);
  }

  private moduleDisplayName(module: ErkeModuleProgress): string {
    const name: string = erkeModuleDisplayName(module.name);
    return name.trim().length > 0 ? name : `模块 ${module.id}`;
  }

  private moduleRows(): ErkeModuleProgress[][] {
    return buildErkeModuleRows(this.modules);
  }

  private moduleKey(module: ErkeModuleProgress): string {
    return `${module.id}-${module.name}-${module.earnedPeriods}-${module.minPeriods}-${module.ratio}-${erkeTermSummary(module)}-${resolveErkeModuleProgressPercent(module)}`;
  }

  private moduleRowKey(row: ErkeModuleProgress[]): string {
    return row.map((module: ErkeModuleProgress) => this.moduleKey(module)).join('|');
  }

  private updatedText(): string {
    if (this.updatedAt <= 0) {
      return '';
    }
    const date: Date = new Date(this.updatedAt);
    const hour: string = `${date.getHours()}`.padStart(2, '0');
    const minute: string = `${date.getMinutes()}`.padStart(2, '0');
    return `更新于 ${date.getMonth() + 1}月${date.getDate()}日 ${hour}:${minute}`;
  }

  private visualState(activity: ErkeActivity): ErkeActivityVisualState {
    return resolveErkeActivityVisualState(activity, this.nowMs);
  }

  private applyStateOf(activity: ErkeActivity): ErkeApplyState {
    return resolveErkeApplyState(activity, this.nowMs);
  }

  private applyStateListLabel(activity: ErkeActivity): string {
    const state: ErkeApplyState = this.applyStateOf(activity);
    if (state === ErkeApplyState.CAN_APPLY) {
      return '报名见详情';
    }
    return erkeApplyStateLabel(state);
  }

  private visualLabel(activity: ErkeActivity): string {
    return erkeVisualStateLabel(this.visualState(activity));
  }

  private visualColor(activity: ErkeActivity): ResourceColor {
    if (this.visualState(activity) === ErkeActivityVisualState.ENDED) {
      return AppTheme.TEXT_TERTIARY;
    }
    return this.brandTextColor;
  }

  private activityTimeText(activity: ErkeActivity): string {
    const start: string = formatErkeDateTime(activity.startTimeMs,
      activity.startTimeText.length > 0 ? activity.startTimeText : activity.startTimeIso);
    const end: string = formatErkeDateTime(activity.endTimeMs,
      activity.endTimeText.length > 0 ? activity.endTimeText : activity.endTimeIso);
    if (start.length === 0 && end.length === 0) {
      return '时间待定';
    }
    if (end.length === 0) {
      return start;
    }
    return `${start.length > 0 ? start : '时间待定'} ~ ${end}`;
  }

  private activityMeta(activity: ErkeActivity): string {
    const parts: string[] = [];
    if (activity.groupName.length > 0) {
      parts.push(activity.groupName);
    }
    if (activity.host.length > 0) {
      parts.push(activity.host);
    }
    if (activity.address.length > 0) {
      parts.push(activity.address);
    }
    return parts.join(' · ');
  }

  private capacityText(activity: ErkeActivity): string {
    if (activity.capacity > 0) {
      return `${activity.enrolled}/${activity.capacity}`;
    }
    return activity.enrolled > 0 ? `${activity.enrolled}` : '不限';
  }

  private statusLabel(status: ErkeActivityStatusFilter): string {
    if (status === ErkeActivityStatusFilter.APPLYING) {
      return '报名中';
    }
    if (status === ErkeActivityStatusFilter.ONGOING) {
      return '进行中';
    }
    if (status === ErkeActivityStatusFilter.ENDED) {
      return '已结束';
    }
    return '全部';
  }

  private sortLabel(sort: ErkeActivitySort): string {
    if (sort === ErkeActivitySort.LATEST) {
      return '最新';
    }
    if (sort === ErkeActivitySort.SOONEST) {
      return '最快开始';
    }
    if (sort === ErkeActivitySort.MOST_PERIODS) {
      return '最高学时';
    }
    return '默认';
  }

  private resetDetailState(): void {
    this.detail = null;
    this.detailLoading = false;
    this.detailError = '';
    this.detailApplying = false;
    this.detailScheduleBusy = false;
    this.detailScheduled = false;
    this.detailContentExpanded = false;
    this.detailMoreExpanded = false;
    this.applyNotice = '';
    this.scheduleNotice = '';
  }

  private closeDetail(): void {
    this.detailRequestId++;
    this.detailSessionId++;
    this.showDetail = false;
    this.detailCurrentId = 0;
    this.resetDetailState();
  }

  private async openDetail(activity: ErkeActivity): Promise<void> {
    if (this.showDetail && this.detailCurrentId === activity.id &&
      (this.detailLoading || this.detail !== null ||
        this.detailApplying || this.detailScheduleBusy)) {
      return;
    }
    const requestId: number = ++this.detailRequestId;
    const sessionId: number = ++this.detailSessionId;
    this.resetDetailState();
    this.detailCurrentId = activity.id;
    this.nowMs = Date.now();
    this.showDetail = true;
    this.detailLoading = true;
    try {
      const detail: ErkeActivityDetail = await ErkeService.loadDetail(activity.id);
      if (requestId !== this.detailRequestId || sessionId !== this.detailSessionId) {
        return;
      }
      this.detail = detail;
    } catch (error) {
      if (requestId !== this.detailRequestId || sessionId !== this.detailSessionId) {
        return;
      }
      this.detailError = cleanErkeDetailText(
        this.errorText(error, '活动详情加载失败，请稍后重试'), true) ||
        '活动详情加载失败，请稍后重试';
      if (this.isAuthError(error)) {
        this.needLogin = true;
      }
    } finally {
      if (requestId === this.detailRequestId && sessionId === this.detailSessionId) {
        this.detailLoading = false;
      }
    }
  }

  private retryDetail(): void {
    if (this.detailCurrentId > 0 && !this.detailLoading) {
      this.loadDetailById(this.detailCurrentId);
    }
  }

  private async loadDetailById(id: number): Promise<void> {
    if (id <= 0 || this.detailLoading) {
      return;
    }
    const requestId: number = ++this.detailRequestId;
    const sessionId: number = this.detailSessionId;
    this.detailCurrentId = id;
    this.detailLoading = true;
    this.detailError = '';
    try {
      const detail: ErkeActivityDetail = await ErkeService.loadDetail(id, true);
      if (requestId !== this.detailRequestId || sessionId !== this.detailSessionId) {
        return;
      }
      this.detail = detail;
    } catch (error) {
      if (requestId !== this.detailRequestId || sessionId !== this.detailSessionId) {
        return;
      }
      this.detailError = cleanErkeDetailText(
        this.errorText(error, '活动详情加载失败，请稍后重试'), true) ||
        '活动详情加载失败，请稍后重试';
      if (this.isAuthError(error)) {
        this.needLogin = true;
      }
    } finally {
      if (requestId === this.detailRequestId && sessionId === this.detailSessionId) {
        this.detailLoading = false;
      }
    }
  }

  private detailApplyState(): ErkeApplyState {
    if (this.detail === null) {
      return ErkeApplyState.CLOSED;
    }
    return resolveErkeApplyState(this.detail.activity, Date.now(), this.detail.isApplied);
  }

  private applyButtonLabel(): string {
    if (this.detailApplying) {
      return '提交中…';
    }
    return erkeApplyStateLabel(this.detailApplyState());
  }

  private applyButtonEnabled(): boolean {
    return this.detail !== null && !this.detailLoading && !this.detailApplying &&
      !erkeApplyDisabled(this.detailApplyState());
  }

  private scheduleButtonLabel(): string {
    if (this.detailScheduleBusy) {
      return '处理中…';
    }
    return this.detailScheduled ? '已加入本地日程' : '加入本地日程';
  }

  private confirmApply(): void {
    if (this.detail === null || this.detailLoading || this.detailApplying) {
      return;
    }
    if (this.detailApplyState() !== ErkeApplyState.CAN_APPLY) {
      return;
    }
    const activity: ErkeActivity = this.detail.activity;
    const detailApplied: boolean = this.detail.isApplied;
    const name: string = cleanErkeDetailText(activity.name, false);
    this.getUIContext().showAlertDialog({
      title: '确认报名',
      message: `确认报名「${name.length > 0 ? name : '该活动'}」？本应用会先检查报名条件；` +
        '若报名请求体尚未核实，不会向服务器发送写请求。',
      autoCancel: true,
      buttons: [
        { value: '取消', action: () => {} },
        {
          value: '确认',
          action: () => {
            this.submitApply(activity, detailApplied);
          }
        }
      ]
    });
  }

  private async submitApply(activity: ErkeActivity, detailApplied: boolean): Promise<void> {
    if (this.detailApplying) {
      return;
    }
    const sessionId: number = this.detailSessionId;
    this.detailApplying = true;
    this.applyNotice = '';
    try {
      const result = await ErkeService.applyActivity(activity, detailApplied);
      if (sessionId !== this.detailSessionId) {
        return;
      }
      const rawMessage: string = result.needsAudit
        ? '已提交报名，等待审核' : cleanErkeDetailText(result.message, false);
      const message: string = rawMessage.length > 0 ? rawMessage : '报名请求已提交';
      this.applyNotice = message;
      this.toast(message);
      await this.loadDetailById(activity.id);
      if (sessionId !== this.detailSessionId) {
        return;
      }
    } catch (error) {
      if (sessionId !== this.detailSessionId) {
        return;
      }
      if (error instanceof ErkeError && error.kind === ErkeErrorKind.UNSUPPORTED) {
        const notice: string = '报名请求参数尚未核实，本应用未发送报名请求。';
        this.applyNotice = notice;
        this.toast(notice);
      } else {
        const message: string = cleanErkeDetailText(
          this.errorText(error, '报名失败，请稍后重试'), true) || '报名失败，请稍后重试';
        this.applyNotice = message;
        this.toast(message);
        if (this.isAuthError(error)) {
          this.needLogin = true;
        }
      }
    } finally {
      if (sessionId === this.detailSessionId) {
        this.detailApplying = false;
      }
    }
  }

  private async addToSchedule(): Promise<void> {
    if (this.detail === null || this.detailScheduleBusy) {
      return;
    }
    const activity: ErkeActivity = this.detail.activity;
    const sessionId: number = this.detailSessionId;
    this.detailScheduleBusy = true;
    this.scheduleNotice = '';
    try {
      const result = await ErkeService.addActivityToSchedule(this.context(), activity);
      if (sessionId !== this.detailSessionId) {
        return;
      }
      if (result.added) {
        this.detailScheduled = true;
        this.scheduleNotice = '已加入本地日程';
        this.toast('已加入本地日程');
      } else if (result.duplicate) {
        this.detailScheduled = true;
        this.scheduleNotice = '该活动已在本机日程中，未重复添加';
        this.toast('已在本机日程中');
      }
    } catch (error) {
      if (sessionId !== this.detailSessionId) {
        return;
      }
      const message: string = cleanErkeDetailText(
        this.errorText(error, '加入本地日程失败'), true) || '加入本地日程失败';
      this.scheduleNotice = message;
      this.toast(message);
    } finally {
      if (sessionId === this.detailSessionId) {
        this.detailScheduleBusy = false;
      }
    }
  }

  @Builder
  authBanner() {
    Column({ space: 8 }) {
      Text('需要登录统一认证')
        .fontSize(AppTheme.FONT_TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .width('100%')
      Text('第二课堂复用教务已保存的统一认证账号；登录令牌只保存在本页内存中，退出本页即清除。')
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width('100%')
        .lineHeight(18)
      Row({ space: 12 }) {
        Button('去教务同步登录')
          .height(40)
          .padding({ left: 16, right: 16 })
          .fontSize(AppTheme.FONT_CAPTION)
          .backgroundColor(this.brandColor)
          .fontColor(this.onBrandColor)
          .accessibilityText('去教务同步登录')
          .onClick(() => this.onOpenSync())
      }
      .width('100%')
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .backgroundColor(AppTheme.CARD_BG)
    .borderRadius(AppTheme.CARD_RADIUS)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  errorBanner() {
    Row({ space: 8 }) {
      Text(this.error)
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor($r('app.color.status_fail'))
        .lineHeight(18)
        .layoutWeight(1)
      Button('重试')
        .height(40)
        .constraintSize({ minWidth: 56 })
        .padding({ left: 14, right: 14 })
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(this.brandTextColor)
        .backgroundColor(AppTheme.BG)
        .borderRadius(20)
        .accessibilityText('重试加载第二课堂数据')
        .onClick(() => this.retryDashboard())
    }
    .width('100%')
    .padding({ left: 12, right: 8, top: 6, bottom: 6 })
    .backgroundColor(AppTheme.CARD_BG)
    .borderRadius(14)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  sectionErrorBanner(message: string, retry: () => void) {
    Row({ space: 8 }) {
      Text(message)
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor($r('app.color.status_fail'))
        .lineHeight(18)
        .layoutWeight(1)
      Button('重试')
        .height(40)
        .constraintSize({ minWidth: 56 })
        .padding({ left: 14, right: 14 })
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(this.brandTextColor)
        .backgroundColor(AppTheme.BG)
        .borderRadius(20)
        .accessibilityText('重试')
        .onClick(retry)
    }
    .width('100%')
    .padding({ left: 12, right: 8, top: 6, bottom: 6 })
    .backgroundColor(AppTheme.CARD_BG)
    .borderRadius(14)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  overviewCard() {
    Column({ space: 12 }) {
      if (this.overview !== null) {
        if (this.overviewInfo().length > 0 || this.updatedText().length > 0) {
          Column({ space: 4 }) {
            if (this.overviewInfo().length > 0) {
              Text(this.overviewInfo())
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_SECONDARY)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .lineHeight(18)
                .width('100%')
            }
            if (this.updatedText().length > 0) {
              Text(this.updatedText())
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_TERTIARY)
                .maxLines(1)
                .width('100%')
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }

        Row() {
          this.statBlock('累计学时', formatErkePeriods(this.overview.totalPeriods))
          Divider()
            .vertical(true)
            .height(30)
            .color(AppTheme.DIVIDER)
            .strokeWidth(0.5)
          this.statBlock('参与活动', `${this.overview.activitiesCount}`)
          Divider()
            .vertical(true)
            .height(30)
            .color(AppTheme.DIVIDER)
            .strokeWidth(0.5)
          this.statBlock('劳动学时', formatErkePeriods(this.overview.labourPeriods))
        }
        .width('100%')
      } else if (this.loading) {
        Row({ space: 8 }) {
          LoadingProgress().width(20).height(20).color(this.brandTextColor)
          Text('正在读取概览…')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })
      } else {
        Text('尚未读取到概览数据，请稍后重试。')
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .width('100%')
          .lineHeight(18)
      }
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .backgroundColor($r('app.color.profile_card_bg'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .border({ width: 0.5, color: '#66FFFFFF' })
    .borderRadius(AppTheme.CARD_RADIUS)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  statBlock(label: string, value: string) {
    Column({ space: 2 }) {
      Text(value)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.brandTextColor)
        .maxLines(1)
      Text(label)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  segmentTabs() {
    ErkeSegmentedControl({
      selectedIndex: this.section,
      labels: ['我的活动', '学时明细', '活动广场'],
      brandColor: this.brandColor,
      onBrandColor: this.onBrandColor,
      onSelect: (index: number) => {
        this.switchSection(index);
      }
    })
  }

  private overviewInfo(): string {
    if (this.overview === null) {
      return '';
    }
    const parts: string[] = [];
    if (this.overview.collegeName.length > 0) {
      parts.push(this.overview.collegeName);
    }
    if (this.overview.majorName.length > 0) {
      parts.push(this.overview.majorName);
    }
    return parts.join(' · ');
  }

  @Builder
  modulesCard() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Column({ space: 1 }) {
          Text('模块进度')
            .fontSize(AppTheme.FONT_BODY)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.selectedModuleId > 0 ? '再次点击取消筛选' : '点击模块查看明细')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.modules.length > 0) {
          Text('累计 / 本学期')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textAlign(TextAlign.End)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)

      if (this.modules.length === 0) {
        Text(this.loading ? '正在读取模块进度…' : '暂无模块进度数据')
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .width('100%')
          .padding({ top: 2, bottom: 2 })
      } else {
        Column({ space: 8 }) {
          ForEach(this.moduleRows(), (row: ErkeModuleProgress[]) => {
            Row({ space: 8 }) {
              ForEach(row, (module: ErkeModuleProgress) => {
                this.moduleCell(module)
              }, (module: ErkeModuleProgress) => this.moduleKey(module))
              if (row.length < 3) {
                Blank().layoutWeight(1)
              }
              if (row.length < 2) {
                Blank().layoutWeight(1)
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }, (row: ErkeModuleProgress[]) => this.moduleRowKey(row))
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor($r('app.color.profile_card_bg'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .border({ width: 0.5, color: '#66FFFFFF' })
    .borderRadius(AppTheme.CARD_RADIUS)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  moduleCell(module: ErkeModuleProgress) {
    Column({ space: 2 }) {
      Text(this.moduleDisplayName(module))
        .fontSize(AppTheme.FONT_CAPTION)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.selectedModuleId === module.id ? this.brandTextColor : AppTheme.TEXT_PRIMARY)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .lineHeight(16)
        .width('100%')
        .textAlign(TextAlign.Center)
      Progress({
        value: resolveErkeModuleProgressPercent(module),
        total: 100,
        type: ProgressType.Linear
      })
        .width('100%')
        .height(6)
        .color(this.brandTextColor)
        .backgroundColor(ThemeColor.alpha(this.brandColor, 0.12))
        .style({ strokeWidth: 4 })
        .borderRadius(2)
      Text(erkeTermSummary(module))
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(this.selectedModuleId === module.id ? this.brandTextColor : AppTheme.TEXT_SECONDARY)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .lineHeight(14)
        .width('100%')
        .textAlign(TextAlign.Center)
      Text(`累计 ${formatErkePeriods(module.earnedPeriods)}`)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(this.selectedModuleId === module.id ? this.brandTextColor : AppTheme.TEXT_TERTIARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
    }
    .layoutWeight(1)
    .constraintSize({ minHeight: 64 })
    .padding({ left: 4, right: 4, top: 6, bottom: 6 })
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.selectedModuleId === module.id
      ? ThemeColor.alpha(this.brandColor, 0.08) : Color.Transparent)
    .borderRadius(10)
    .accessibilityText(`${this.moduleDisplayName(module)}，${erkeTermSummary(module)}`)
    .onClick(() => this.toggleModule(module))
  }

  @Builder
  periodCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('学时明细')
          .fontSize(AppTheme.FONT_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .maxLines(1)
        Blank()
        if (this.selectedModuleId > 0) {
          Row() {
            Row({ space: 4 }) {
              Text(this.selectedModuleName())
                .fontSize(AppTheme.FONT_CAPTION)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.brandTextColor)
                .flexShrink(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(12)
                .fontColor([this.brandTextColor])
            }
            .height(28)
            .padding({ left: 10, right: 8 })
            .backgroundColor(ThemeColor.alpha(this.brandColor, 0.12))
            .borderRadius(14)
            .alignItems(VerticalAlign.Center)
            .constraintSize({ maxWidth: '100%' })
          }
          .height(40)
          .constraintSize({ maxWidth: '62%' })
          .alignItems(VerticalAlign.Center)
          .accessibilityText('显示全部模块学时')
          .onClick(() => {
            this.selectedModuleId = 0;
            this.ensurePeriodActivityTimes();
          })
        } else {
          Text('全部模块')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 40 })
      .alignItems(VerticalAlign.Center)

      if (this.sortedPeriodRecords().length === 0) {
        Text(this.periodRecords.length === 0 ? '暂无学时明细' : '该模块下暂无学时记录')
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .width('100%')
          .padding({ top: 8, bottom: 8 })
      } else {
        ForEach(this.sortedPeriodRecords(), (record: ErkePeriodRecord) => {
          Row({ space: 10 }) {
            Column({ space: 3 }) {
              Text(record.activityName.length > 0 ? record.activityName : '未命名活动')
                .fontSize(AppTheme.FONT_BODY)
                .fontColor(AppTheme.TEXT_PRIMARY)
                .maxLines(2)
                .width('100%')
              Text(this.recordMeta(record))
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_TERTIARY)
                .maxLines(1)
                .width('100%')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Text(`+${formatErkePeriods(record.periods)} 学时`)
              .fontSize(AppTheme.FONT_CAPTION)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.status_pass'))
          }
          .width('100%')
          .padding({ top: 6, bottom: 6 })
        }, (record: ErkePeriodRecord) => this.periodRecordKey(record))
      }
    }
    .width('100%')
    .padding(AppTheme.CARD_PADDING)
    .backgroundColor($r('app.color.profile_card_bg'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .border({ width: 0.5, color: '#66FFFFFF' })
    .borderRadius(AppTheme.CARD_RADIUS)
    .alignItems(HorizontalAlign.Start)
  }

  private recordMeta(record: ErkePeriodRecord): string {
    const parts: string[] = [];
    if (record.termLabel.length > 0) {
      parts.push(record.termLabel);
    } else if (record.schoolYear.length > 0) {
      parts.push(record.schoolYear);
    }
    const sourceLabel: string = this.sourceTypeLabel(record.sourceType);
    if (sourceLabel.length > 0) {
      parts.push(sourceLabel);
    }
    const activityTime: string = record.activityTimeText !== undefined ? record.activityTimeText : '';
    if (activityTime.length > 0) {
      parts.push(activityTime);
    } else if (record.createdAtText.length > 0) {
      parts.push(`入账 ${record.createdAtText}`);
    }
    return parts.join(' · ');
  }

  private sourceTypeLabel(sourceType: string): string {
    const value: string = sourceType.trim();
    if (value.length === 0) {
      return '';
    }
    if (value === 'App\\Models\\Activity' || value.toLowerCase() === 'activity') {
      return '活动';
    }
    if (value.includes('\\')) {
      return '';
    }
    return sourceType;
  }

  @Builder
  periodsSection() {
    if (this.loading && this.overview === null) {
      Column({ space: 8 }) {
        LoadingProgress().width(26).height(26).color(this.brandTextColor)
        Text('正在读取模块与学时明细…')
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_TERTIARY)
      }
      .width('100%')
      .padding(32)
      .backgroundColor(AppTheme.CARD_BG)
      .borderRadius(AppTheme.CARD_RADIUS)
    } else {
      this.periodCard()
    }
  }

  @Builder
  searchBar(placeholder: string, keyword: string, onChange: (value: string) => void,
    onSubmit: () => void, actionLabel: string) {
    Row({ space: 8 }) {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(15)
          .fontColor([AppTheme.TEXT_TERTIARY])
        TextInput({ text: keyword, placeholder: placeholder })
          .layoutWeight(1)
          .height(40)
          .backgroundColor(Color.Transparent)
          .padding(0)
          .fontSize(AppTheme.FONT_BODY)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .placeholderColor(AppTheme.TEXT_TERTIARY)
          .onChange((value: string) => onChange(value))
          .onSubmit(() => onSubmit())
      }
      .layoutWeight(1)
      .height(44)
      .padding({ left: 12, right: 8 })
      .backgroundColor(AppTheme.CARD_BG)
      .borderRadius(22)

      Button(actionLabel)
        .height(40)
        .padding({ left: 14, right: 14 })
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(this.onBrandColor)
        .backgroundColor(this.brandColor)
        .borderRadius(20)
        .accessibilityText(actionLabel)
        .onClick(() => onSubmit())
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  activityCard(activity: ErkeActivity) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(activity.name.length > 0 ? activity.name : '未命名活动')
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.visualLabel(activity))
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(this.visualColor(activity))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor(this.visualState(activity) === ErkeActivityVisualState.ONGOING
            ? ThemeColor.alpha(this.brandColor, 0.12) : AppTheme.BG)
          .borderRadius(8)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Text(this.activityTimeText(activity))
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      if (this.activityMeta(activity).length > 0) {
        Text(this.activityMeta(activity))
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_TERTIARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }

      Row({ space: 8 }) {
        Text(`${formatErkePeriods(activity.periods)} 学时`)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(this.brandTextColor)
        if (activity.isLabour) {
          Text('劳动学时')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
        }
        Blank()
        Text(this.applyStateListLabel(activity))
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_TERTIARY)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(AppTheme.CARD_BG)
    .borderRadius(AppTheme.ROW_RADIUS)
    .onClick(() => this.openDetail(activity))
  }

  @Builder
  mySection() {
    Column({ space: 10 }) {
      this.searchBar('搜索我的活动：名称/主办/社团/地点', this.myKeyword,
        (value: string) => { this.myKeyword = value; },
        () => { this.applyMySearch(); }, '搜索')

      if (this.myError.length > 0) {
        this.sectionErrorBanner(this.myError, () => { this.loadMy(true, true, true); })
      }

      if (this.myLoading && this.myActivities.length === 0) {
        Column({ space: 8 }) {
          LoadingProgress().width(24).height(24).color(this.brandTextColor)
          Text('正在读取我的活动…')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_TERTIARY)
        }
        .width('100%')
        .padding(32)
        .backgroundColor(AppTheme.CARD_BG)
        .borderRadius(AppTheme.CARD_RADIUS)
      } else if (this.myFiltered().length === 0) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.list_square'))
            .fontSize(32)
            .fontColor([AppTheme.TEXT_TERTIARY])
          Text(this.myKeyword.trim().length > 0 ? '没有匹配的活动' : '暂无我的活动')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
          Text(this.myKeyword.trim().length > 0 ? '试试更换关键词，或清空搜索框查看全部'
            : '登录后可查看已报名与参与过的第二课堂活动')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .padding(32)
        .backgroundColor(AppTheme.CARD_BG)
        .borderRadius(AppTheme.CARD_RADIUS)
      } else {
        ForEach(this.myFiltered(), (activity: ErkeActivity) => {
          this.activityCard(activity)
        }, (activity: ErkeActivity) => `${activity.id}-${activity.activityStatus}-${activity.enrolled}`)

        if (this.myHasMore) {
          ErkeLoadMoreButton({
            loading: this.myAppending,
            brandTextColor: this.brandTextColor,
            onTap: () => { this.loadMoreMy(); }
          })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  squareSection() {
    Column({ space: 10 }) {
      this.searchBar('搜索活动名称', this.squareKeyword,
        (value: string) => { this.squareKeyword = value; },
        () => { this.searchSquare(); }, '搜索')

      Row({ space: 8 }) {
        ErkeSquareFilterPill({
          label: this.campusPillLabel(),
          brandColor: this.brandColor,
          optionLabels: this.campusOptionLabels(),
          onSelectIndex: (index: number) => { this.selectCampusAt(index); }
        })
        ErkeSquareFilterPill({
          label: this.statusPillLabel(),
          brandColor: this.brandColor,
          optionLabels: this.statusOptionLabels(),
          onSelectIndex: (index: number) => { this.selectStatusAt(index); }
        })
        ErkeSquareFilterPill({
          label: this.sortPillLabel(),
          brandColor: this.brandColor,
          optionLabels: this.sortOptionLabels(),
          onSelectIndex: (index: number) => { this.selectSortAt(index); }
        })
      }
      .width('100%')

      if (this.squareError.length > 0) {
        Row({ space: 8 }) {
          Text(this.squareError)
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor($r('app.color.status_fail'))
            .lineHeight(18)
            .layoutWeight(1)
          Button('重试')
            .height(40)
            .constraintSize({ minWidth: 56 })
            .padding({ left: 14, right: 14 })
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(this.brandTextColor)
            .backgroundColor(AppTheme.BG)
            .borderRadius(20)
            .accessibilityText('重试加载活动广场')
            .onClick(() => { this.loadSquare(true); })
        }
        .width('100%')
        .padding({ left: 12, right: 8, top: 6, bottom: 6 })
        .backgroundColor(AppTheme.CARD_BG)
        .borderRadius(14)
        .alignItems(VerticalAlign.Center)
      }

      if (this.squareLoading && this.squareActivities.length === 0) {
        Column({ space: 8 }) {
          LoadingProgress().width(24).height(24).color(this.brandTextColor)
          Text('正在读取活动广场…')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_TERTIARY)
        }
        .width('100%')
        .padding(32)
        .backgroundColor(AppTheme.CARD_BG)
        .borderRadius(AppTheme.CARD_RADIUS)
      } else {
        if (this.squareVisible().length === 0) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.list_square'))
              .fontSize(32)
              .fontColor([AppTheme.TEXT_TERTIARY])
            Text('当前条件下没有活动')
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor(AppTheme.TEXT_SECONDARY)
            Text('可切换校区、状态或调整搜索关键词')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding(32)
          .backgroundColor(AppTheme.CARD_BG)
          .borderRadius(AppTheme.CARD_RADIUS)
        } else {
          ForEach(this.squareVisible(), (activity: ErkeActivity) => {
            this.activityCard(activity)
          }, (activity: ErkeActivity) => this.squareItemKey(activity))
        }

        if (this.squareHasMore) {
          ErkeLoadMoreButton({
            loading: this.squareAppending,
            brandTextColor: this.brandTextColor,
            onTap: () => { this.loadMoreSquare(); }
          })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private detailTitle(detail: ErkeActivityDetail): string {
    const name: string = cleanErkeDetailText(detail.activity.name, false);
    return name.length > 0 ? name : '活动详情';
  }

  private detailVisualLabel(detail: ErkeActivityDetail): string {
    return erkeActivityDetailVisualLabel(detail.activity, Date.now());
  }

  private detailSections(): ErkeDetailInfoSections {
    if (this.detail === null) {
      return { core: [], extra: [] };
    }
    return buildErkeDetailInfoSections(this.detail, Date.now());
  }

  private detailCoreRows(): ErkeDetailInfoRow[] {
    return this.detailSections().core;
  }

  private detailExtraRows(): ErkeDetailInfoRow[] {
    return this.detailSections().extra;
  }

  private detailContentText(): string {
    if (this.detail === null) {
      return '';
    }
    return erkeDetailContentText(this.detail.content);
  }

  private detailContentIsLong(): boolean {
    return isErkeDetailContentLong(this.detailContentText());
  }

  private detailRecordLines(): ErkeDetailRecordLine[] {
    if (this.detail === null) {
      return [];
    }
    return buildErkeDetailRecordLines(this.detail.participateRecords);
  }

  private detailNoticeText(value: string): string {
    return cleanErkeDetailText(value, true);
  }

  @Builder
  detailCloseButton() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.xmark'))
        .fontSize(16)
        .fontColor([AppTheme.TEXT_SECONDARY])
    }
    .width(40)
    .height(40)
    .backgroundColor(AppTheme.SHEET_CARD_BG)
    .accessibilityText('关闭')
    .onClick(() => {
      this.closeDetail();
    })
  }

  @Builder
  detailHeader(detail: ErkeActivityDetail) {
    Column({ space: 6 }) {
      Row({ space: 10 }) {
        Text(this.detailTitle(detail))
          .fontSize(AppTheme.FONT_HEADING)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        this.detailCloseButton()
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Row({ space: 6 }) {
        if (this.detailVisualLabel(detail).length > 0) {
          Text(this.detailVisualLabel(detail))
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(this.visualColor(detail.activity))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor(AppTheme.SHEET_CARD_BG)
            .borderRadius(9)
        }
        Text(erkeActivityDetailMetaText(detail.activity))
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .lineHeight(16)
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  detailInfoRow(label: string, value: string) {
    Row({ space: 10 }) {
      Text(label)
        .fontSize(AppTheme.FONT_CAPTION)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .width(58)
      Text(value.length > 0 ? value : '未提供')
        .fontSize(AppTheme.FONT_CHIP)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .layoutWeight(1)
        .lineHeight(19)
    }
    .width('100%')
    .padding({ top: 7, bottom: 7 })
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  detailSheet() {
    Column({ space: 10 }) {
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

      if (this.detail !== null) {
        this.detailHeader(this.detail)
      } else {
        Row({ space: 10 }) {
          Text('活动详情')
            .fontSize(AppTheme.FONT_HEADING)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.TEXT_PRIMARY)
            .layoutWeight(1)
          this.detailCloseButton()
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      }

      if (this.detailLoading && this.detail === null) {
        Row({ space: 8 }) {
          LoadingProgress().width(20).height(20).color(this.brandTextColor)
          Text('正在读取活动详情…')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
        }
        .width('100%')
        .padding({ top: 18, bottom: 18 })
        .justifyContent(FlexAlign.Center)
      } else if (this.detailError.length > 0 && this.detail === null) {
        Column({ space: 10 }) {
          Text(this.detailError)
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor($r('app.color.status_fail'))
            .textAlign(TextAlign.Center)
            .width('100%')
            .lineHeight(18)
          Button('重新加载')
            .height(36)
            .fontSize(AppTheme.FONT_CAPTION)
            .backgroundColor(AppTheme.SHEET_CARD_BG)
            .fontColor(this.brandTextColor)
            .onClick(() => {
              this.retryDetail();
            })
        }
        .width('100%')
        .padding({ top: 12, bottom: 12 })
        .alignItems(HorizontalAlign.Center)
      } else if (this.detail !== null) {
        Scroll() {
          Column({ space: 10 }) {
            if (this.detailLoading) {
              Row({ space: 6 }) {
                LoadingProgress().width(14).height(14).color(this.brandTextColor)
                Text('正在刷新活动详情…')
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor(AppTheme.TEXT_SECONDARY)
              }
              .width('100%')
            }
            if (this.detailError.length > 0) {
              Row({ space: 8 }) {
                Text(this.detailError)
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor($r('app.color.status_fail'))
                  .layoutWeight(1)
                  .lineHeight(16)
                Text('重试')
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor(this.brandTextColor)
                  .onClick(() => {
                    this.retryDetail();
                  })
              }
              .width('100%')
              .padding(10)
              .backgroundColor(AppTheme.SHEET_CARD_BG)
              .borderRadius(12)
            }

            Column() {
              ForEach(this.detailCoreRows(), (row: ErkeDetailInfoRow, index: number) => {
                if (index > 0) {
                  Divider()
                    .color(AppTheme.DIVIDER)
                    .strokeWidth(0.5)
                    .opacity(0.55)
                }
                this.detailInfoRow(row.label, row.value)
              }, (row: ErkeDetailInfoRow) => row.label)
              if (this.detailExtraRows().length > 0) {
                Divider()
                  .color(AppTheme.DIVIDER)
                  .strokeWidth(0.5)
                  .opacity(0.55)
                Row() {
                  Text(this.detailMoreExpanded ? '收起更多信息' : '更多信息')
                    .fontSize(AppTheme.FONT_CAPTION)
                    .fontColor(this.brandTextColor)
                }
                .width('100%')
                .height(40)
                .alignItems(VerticalAlign.Center)
                .onClick(() => {
                  this.detailMoreExpanded = !this.detailMoreExpanded;
                })
                if (this.detailMoreExpanded) {
                  ForEach(this.detailExtraRows(), (row: ErkeDetailInfoRow) => {
                    Column() {
                      Divider()
                        .color(AppTheme.DIVIDER)
                        .strokeWidth(0.5)
                        .opacity(0.55)
                      this.detailInfoRow(row.label, row.value)
                    }
                    .width('100%')
                  }, (row: ErkeDetailInfoRow) => row.label)
                }
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 3, bottom: 3 })
            .backgroundColor(AppTheme.SHEET_CARD_BG)
            .borderRadius(18)

            Column({ space: 6 }) {
              Text('活动详情')
                .fontSize(AppTheme.FONT_TITLE)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppTheme.TEXT_PRIMARY)
                .width('100%')
              if (this.detailContentText().length > 0) {
                Text(this.detailContentText())
                  .fontSize(AppTheme.FONT_BODY)
                  .fontColor(AppTheme.TEXT_PRIMARY)
                  .width('100%')
                  .lineHeight(20)
                  .maxLines(this.detailContentExpanded ? 1000 : 7)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.detailContentIsLong()) {
                  Row() {
                    Text(this.detailContentExpanded ? '收起' : '展开全文')
                      .fontSize(AppTheme.FONT_CAPTION)
                      .fontColor(this.brandTextColor)
                  }
                  .width('100%')
                  .height(40)
                  .alignItems(VerticalAlign.Center)
                  .onClick(() => {
                    this.detailContentExpanded = !this.detailContentExpanded;
                  })
                }
              } else {
                Text('活动方未提供详情正文')
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(AppTheme.TEXT_TERTIARY)
                  .width('100%')
                  .lineHeight(19)
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor(AppTheme.SHEET_CARD_BG)
            .borderRadius(18)
            .alignItems(HorizontalAlign.Start)

            if (this.detailRecordLines().length > 0) {
              Column({ space: 6 }) {
                Text('参与记录')
                  .fontSize(AppTheme.FONT_TITLE)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppTheme.TEXT_PRIMARY)
                  .width('100%')
                ForEach(this.detailRecordLines(), (line: ErkeDetailRecordLine) => {
                  Text(line.text)
                    .fontSize(AppTheme.FONT_TINY)
                    .fontColor(AppTheme.TEXT_SECONDARY)
                    .width('100%')
                    .lineHeight(17)
                }, (line: ErkeDetailRecordLine) => line.key)
              }
              .width('100%')
              .padding(14)
              .backgroundColor(AppTheme.SHEET_CARD_BG)
              .borderRadius(18)
              .alignItems(HorizontalAlign.Start)
            }

            if (this.detailNoticeText(this.applyNotice).length > 0) {
              Text(this.detailNoticeText(this.applyNotice))
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_SECONDARY)
                .width('100%')
                .padding(10)
                .backgroundColor(AppTheme.SHEET_CARD_BG)
                .borderRadius(12)
                .lineHeight(17)
            }
            if (this.detailNoticeText(this.scheduleNotice).length > 0) {
              Text(this.detailNoticeText(this.scheduleNotice))
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_SECONDARY)
                .width('100%')
                .padding(10)
                .backgroundColor(AppTheme.SHEET_CARD_BG)
                .borderRadius(12)
                .lineHeight(17)
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .constraintSize({ maxHeight: 360 })
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)

        Row({ space: 8 }) {
          Button(this.applyButtonLabel())
            .layoutWeight(1)
            .height(44)
            .fontSize(AppTheme.FONT_BODY)
            .backgroundColor(this.applyButtonEnabled() ? this.brandColor : AppTheme.BG)
            .fontColor(this.applyButtonEnabled() ? this.onBrandColor : AppTheme.TEXT_SECONDARY)
            .enabled(this.applyButtonEnabled())
            .onClick(() => {
              this.confirmApply();
            })
          Button(this.scheduleButtonLabel())
            .layoutWeight(1)
            .height(44)
            .fontSize(AppTheme.FONT_BODY)
            .backgroundColor(AppTheme.SHEET_CARD_BG)
            .fontColor(this.detailScheduleBusy || this.detailScheduled
              ? AppTheme.TEXT_SECONDARY : this.brandTextColor)
            .enabled(!this.detailScheduleBusy && !this.detailScheduled)
            .onClick(() => {
              this.addToSchedule();
            })
        }
        .width('100%')
      } else {
        Text('未选择活动')
          .fontSize(AppTheme.FONT_CAPTION)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .width('100%')
          .padding({ top: 18, bottom: 18 })
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 4, bottom: AppTheme.SPACE_XL })
    .alignItems(HorizontalAlign.Start)
  }

  private applyTimeText(activity: ErkeActivity): string {
    return erkeActivityApplyTimeText(activity);
  }

  build() {
    HdsNavDestination() {
      Scroll() {
        Column({ space: 12 }) {
          if (this.needLogin) {
            this.authBanner()
          }
          if (this.error.length > 0) {
            this.errorBanner()
          }
          this.overviewCard()
          this.modulesCard()
          this.segmentTabs()
          if (this.section === 0) {
            this.mySection()
          } else if (this.section === 1) {
            this.periodsSection()
          } else {
            this.squareSection()
          }
        }
        .width('100%')
        .padding({
          left: AppTheme.PAGE_PADDING,
          right: AppTheme.PAGE_PADDING,
          top: AppTheme.TALL_PAGE_TOP_INSET + 16,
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
    .bindSheet(this.showDetail, this.detailSheet(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      showClose: false,
      blurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
      backgroundColor: AppTheme.SHEET_BG,
      radius: { topLeft: 32, topRight: 32, bottomLeft: 0, bottomRight: 0 },
      onDisappear: () => {
        this.closeDetail();
      }
    })
  }
}
