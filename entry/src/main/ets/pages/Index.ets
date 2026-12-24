import {
  HdsNavigation,
  HdsNavigationTitleMode,
  HdsTabs,
  HdsTabsController
} from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { MainTabIcon } from '../components/MainTabIcon';
import { AppTheme } from '../common/Theme';
import { ThemeColor } from '../common/ThemeColor';
import { ImmersiveMaterial } from '../common/ImmersiveMaterial';
import { immersiveTitleBar, titleBarAction } from '../common/TitleBarOptions';
import { ScanService, ScanError } from '../services/scan/ScanService';
import { ScanDispatcher } from '../services/scan/ScanDispatcher';
import { ScanPayload } from '../services/scan/ScanRoute';
import { TodayPage } from './today/TodayPage';
import { TimetablePage } from './timetable/TimetablePage';
import { CalendarPage } from './calendar/CalendarPage';
import { CampusPage } from './campus/CampusPage';
import { CampusNewsPage } from './campus/CampusNewsPage';
import { CampusNewsDetailPage } from './campus/CampusNewsDetailPage';
import { LibraryPage } from './library/LibraryPage';
import { LibraryLoginPage } from './library/LibraryLoginPage';
import { LibrarySearchPage } from './library/LibrarySearchPage';
import { LibraryBookPage } from './library/LibraryBookPage';
import { LibraryBook } from '../services/library/LibraryModels';
import { ProfilePage } from './profile/ProfilePage';
import { AppearancePage } from './profile/AppearancePage';
import { FeatureSettingsPage } from './profile/FeatureSettingsPage';
import { DataBackupPage } from './profile/DataBackupPage';
import { CalDavPage } from './profile/CalDavPage';
import { DotSyncPage } from './profile/DotSyncPage';
import { AboutPage } from './profile/AboutPage';
import { MoreServicesPage } from './campus/MoreServicesPage';
import { PowerPage } from './electric/PowerPage';
import { EmptyClassroomPage } from './classroom/EmptyClassroomPage';
import { SelectionPage } from './selection/SelectionPage';
import { SelectionTaskPage } from './selection/SelectionTaskPage';
import { GradesPage } from './grades/GradesPage';
import { ErkePage } from './erke/ErkePage';
import { EvaluationPage } from './evaluation/EvaluationPage';
import { WorkStudyPage } from './workstudy/WorkStudyPage';
import { ShiftImportPage } from './workstudy/ShiftImportPage';
import { PhysicalTestPage } from './physical/PhysicalTestPage';
import { TzcsLoginPage } from './physical/TzcsLoginPage';
import { CourseEditPage } from './course/CourseEditPage';
import { SemesterSetupPage } from './semester/SemesterSetupPage';
import { SyncPage } from './sync/SyncPage';
import { EventEditPage } from './event/EventEditPage';
import { AppNavActions } from '../common/AppNavActions';
import { ClockTicker } from '../state/ClockTicker';
import { DotSyncService } from '../services/dot/DotSyncService';
import { CourseEditParam, EvaluationParam, EventEditParam } from '../domain/model/NavParams';

@Entry
@Component
struct Index {
  private stack: NavPathStack = new NavPathStack();
  private tabsController: HdsTabsController = new HdsTabsController();
  @State currentTab: number = 0;
  @StorageLink('themeColorId') @Watch('onThemeColorChange') themeColorId: string = ThemeColor.DEFAULT;
  @Provide('brandColor') brandColor: string = ThemeColor.of(ThemeColor.DEFAULT);
  @Provide('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Provide('brandTextColor') brandTextColor: string = ThemeColor.of(ThemeColor.DEFAULT);
  @StorageLink('immersiveEnabled') immersiveEnabled: boolean = true;
  @StorageLink('materialLevel') materialLevel: number = 10;
  @StorageLink('handednessEnabled') handednessEnabled: boolean = true;
  @StorageLink('timetableRevision') @Watch('onTimetableRevision') timetableRevision: number = 0;
  @State private pageVisible: boolean = true;
  @State private navBarVisible: boolean = true;
  private navActions: AppNavActions = new AppNavActions();
  private scanBusy: boolean = false;
  /** 「我的」在底栏的索引，扫码按钮只挂在这个 tab 的标题栏上。 */
  private static readonly PROFILE_TAB: number = 4;

  private tabTitles: ResourceStr[] = [
    $r('app.string.tab_today'),
    $r('app.string.tab_timetable'),
    $r('app.string.tab_calendar'),
    $r('app.string.tab_campus'),
    $r('app.string.tab_profile')
  ];
  private tabIcons: Resource[] = [
    $r('sys.symbol.clock'),
    $r('sys.symbol.list_bullet_square_fill'),
    $r('sys.symbol.calendar'),
    $r('sys.symbol.square_fill_grid_2x2'),
    $r('sys.symbol.person')
  ];

  private rootTitleBar(): Record<string, Object> {
    const actions: Record<string, Object>[] = [];
    if (this.currentTab === Index.PROFILE_TAB) {
      actions.push(titleBarAction($r('app.string.scan_button_label'),
        $r('sys.symbol.barcode_viewfinder'), () => {
          this.onScan();
        }));
    }
    return immersiveTitleBar(this.tabTitles[this.currentTab], actions);
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (error) {
      // Toast is optional.
    }
  }

  /** 扫码 → 分类：URL 进浏览器，ISBN 进馆藏检索，其余文本交给弹窗。 */
  private async onScan(): Promise<void> {
    if (this.scanBusy) {
      return;
    }
    this.scanBusy = true;
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const payload: ScanPayload | null = await ScanService.scan(context);
      if (payload === null) {
        return;
      }
      await ScanDispatcher.dispatch(this.getUIContext(), payload, (isbn: string) => {
        this.stack.pushPathByName('library-search', isbn);
      });
    } catch (error) {
      this.toast(error instanceof ScanError ? error.message : '扫码失败，请重试');
    } finally {
      this.scanBusy = false;
    }
  }

  onThemeColorChange(): void {
    this.brandColor = ThemeColor.of(this.themeColorId);
    this.onBrandColor = ThemeColor.onBrand(this.themeColorId);
    this.brandTextColor = ThemeColor.text(this.themeColorId);
  }

  aboutToAppear(): void {
    this.brandColor = ThemeColor.of(this.themeColorId);
    this.onBrandColor = ThemeColor.onBrand(this.themeColorId);
    this.brandTextColor = ThemeColor.text(this.themeColorId);
    ClockTicker.start();
    this.navActions.onOpenSemester = () => {
      this.stack.pushPathByName('semester', null);
    };
    this.navActions.onAddCourse = (semesterId: string) => {
      this.stack.pushPathByName('course-edit', { semesterId: semesterId, courseId: '' } as CourseEditParam);
    };
    this.navActions.onAddMakeup = (semesterId: string, sourceCourseId: string, week: number) => {
      this.stack.pushPathByName('course-edit',
        { semesterId: semesterId, courseId: '', sourceCourseId: sourceCourseId, makeupWeek: week } as CourseEditParam);
    };
    this.navActions.onAddEvent = (semesterId: string, date: string, eventId: string) => {
      this.stack.pushPathByName('event-edit', { semesterId: semesterId, date: date, eventId: eventId } as EventEditParam);
    };
    this.navActions.onOpenSync = () => {
      this.stack.pushPathByName('sync', null);
    };
    this.navActions.onEditCourse = (semesterId: string, courseId: string, week?: number) => {
      this.stack.pushPathByName('course-edit',
        { semesterId: semesterId, courseId: courseId, week: week } as CourseEditParam);
    };
  }

  onTimetableRevision(): void {
    try {
      const context: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      DotSyncService.refreshIfEnabled(context).catch(() => {});
    } catch (error) {
      // Automatic upload must never affect navigation or timetable updates.
    }
  }

  onPageShow(): void {
    this.pageVisible = true;
  }

  onPageHide(): void {
    this.pageVisible = false;
  }

  aboutToDisappear(): void {
    ClockTicker.stop();
  }

  @Builder
  tabIcon(index: number) {
    MainTabIcon({
      title: this.tabTitles[index],
      icon: this.tabIcons[index],
      active: this.currentTab === index
    })
  }

  private evaluationCourse(param: Object): string {
    if (typeof param === 'string') {
      return param as string;
    }
    if (param === null || param === undefined) {
      return '';
    }
    const evaluation: EvaluationParam = param as EvaluationParam;
    return evaluation.course !== undefined ? evaluation.course : '';
  }

  private evaluationTerm(param: Object): string {
    if (param === null || param === undefined || typeof param === 'string') {
      return '';
    }
    const evaluation: EvaluationParam = param as EvaluationParam;
    return evaluation.term !== undefined ? evaluation.term : '';
  }

  @Builder
  routeMap(name: string, param: Object) {
    if (name === 'classroom') {
      EmptyClassroomPage({ onOpenSync: () => this.stack.pushPathByName('sync', null) })
    } else if (name === 'appearance') {
      AppearancePage()
    } else if (name === 'features') {
      FeatureSettingsPage()
    } else if (name === 'campus-news') {
      CampusNewsPage({
        onOpenSync: () => this.stack.pushPathByName('sync', null),
        onOpenNewsArticle: (url: string) => this.stack.pushPathByName('news-detail', url)
      })
    } else if (name === 'news-detail') {
      CampusNewsDetailPage({ url: param as string })
    } else if (name === 'library') {
      LibraryPage({
        onOpenLogin: () => this.stack.pushPathByName('library-login', null),
        onOpenSearch: (keyword: string) => this.stack.pushPathByName('library-search', keyword)
      })
    } else if (name === 'library-search') {
      LibrarySearchPage({
        initialQuery: param as string,
        onOpenBook: (book: LibraryBook) => this.stack.pushPathByName('library-book', book)
      })
    } else if (name === 'library-book') {
      LibraryBookPage({ book: param as LibraryBook })
    } else if (name === 'library-login') {
      LibraryLoginPage({ onDone: () => this.stack.pop() })
    } else if (name === 'data-backup') {
      DataBackupPage({ onOpenCalDav: () => this.stack.pushPathByName('caldav', null) })
    } else if (name === 'caldav') {
      CalDavPage()
    } else if (name === 'dot-sync') {
      DotSyncPage()
    } else if (name === 'about') {
      AboutPage()
    } else if (name === 'more-services') {
      MoreServicesPage({
        onOpenSync: () => this.stack.pushPathByName('sync', null),
        onOpenLibrary: () => this.stack.pushPathByName('library', null),
        onOpenSelection: () => this.stack.pushPathByName('selection', null),
        onOpenElectricity: () => this.stack.pushPathByName('electricity', null),
        onOpenPhysical: () => this.stack.pushPathByName('physical', null),
        onOpenEvaluation: () => this.stack.pushPathByName('evaluation', { term: '', course: '' } as EvaluationParam),
        onOpenWorkStudy: () => this.stack.pushPathByName('workstudy', null)
      })
    } else if (name === 'selection') {
      SelectionPage({
        onOpenSync: () => this.stack.pushPathByName('sync', null),
        onOpenTask: () => this.stack.pushPathByName('selection-task', null)
      })
    } else if (name === 'electricity') {
      PowerPage()
    } else if (name === 'selection-task') {
      SelectionTaskPage()
    } else if (name === 'grades') {
      GradesPage({
        onOpenSync: () => this.stack.pushPathByName('sync', null),
        onOpenEvaluation: (course: string, term: string) =>
          this.stack.pushPathByName('evaluation', { course: course, term: term } as EvaluationParam)
      })
    } else if (name === 'erke') {
      ErkePage({ onOpenSync: () => this.stack.pushPathByName('sync', null) })
    } else if (name === 'evaluation') {
      EvaluationPage({
        onOpenSync: () => this.stack.pushPathByName('sync', null),
        initialCourse: this.evaluationCourse(param),
        initialTerm: this.evaluationTerm(param)
      })
    } else if (name === 'workstudy') {
      WorkStudyPage({
        onOpenSync: () => this.stack.pushPathByName('sync', null),
        onOpenImport: () => this.stack.pushPathByName('shift-import', null)
      })
    } else if (name === 'shift-import') {
      ShiftImportPage({ onDone: () => this.stack.pop() })
    } else if (name === 'physical') {
      PhysicalTestPage({ onOpenLogin: () => this.stack.pushPathByName('tzcs-login', null) })
    } else if (name === 'tzcs-login') {
      TzcsLoginPage({ onDone: () => this.stack.pop() })
    } else if (name === 'sync') {
      SyncPage()
    } else if (name === 'semester') {
      SemesterSetupPage({
        onDone: () => this.stack.pop(),
        onOpenSync: () => this.stack.pushPathByName('sync', null)
      })
    } else if (name === 'event-edit') {
      EventEditPage({
        param: param as EventEditParam,
        onDone: () => this.stack.pop()
      })
    } else if (name === 'course-edit') {
      CourseEditPage({
        param: param as CourseEditParam,
        onDone: () => this.stack.pop()
      })
    }
  }

  build() {
    HdsNavigation(this.stack) {
      HdsTabs({ controller: this.tabsController }) {
        TabContent() {
          TodayPage({ nav: this.navActions })
        }.tabBar(this.tabIcon(0))

        TabContent() {
          TimetablePage({ nav: this.navActions })
        }.tabBar(this.tabIcon(1))

        TabContent() {
          CalendarPage({
            nav: this.navActions,
            visible: this.pageVisible && this.navBarVisible && this.currentTab === 2
          })
        }.tabBar(this.tabIcon(2))

        TabContent() {
          CampusPage({
            visible: this.pageVisible && this.navBarVisible && this.currentTab === 3,
            onOpenClassroom: () => this.stack.pushPathByName('classroom', null),
            onOpenGrades: () => this.stack.pushPathByName('grades', null),
            onOpenErke: () => this.stack.pushPathByName('erke', null),
            onOpenMoreServices: () => this.stack.pushPathByName('more-services', null),
            onOpenSync: () => this.stack.pushPathByName('sync', null),
            onOpenCampusNews: () => this.stack.pushPathByName('campus-news', null),
            onOpenNewsArticle: (url: string) => this.stack.pushPathByName('news-detail', url)
          })
        }.tabBar(this.tabIcon(3))

        TabContent() {
          ProfilePage({
            nav: this.navActions,
            onOpenSync: () => this.navActions.onOpenSync(),
            onOpenFeatures: () => this.stack.pushPathByName('features', null),
            onOpenAppearance: () => this.stack.pushPathByName('appearance', null),
            onOpenDataBackup: () => this.stack.pushPathByName('data-backup', null),
            onOpenDotSync: () => this.stack.pushPathByName('dot-sync', null),
            onOpenAbout: () => this.stack.pushPathByName('about', null)
          })
        }.tabBar(this.tabIcon(4))
      }
      .barOverlap(true)
      .barPosition(BarPosition.End)
      .barMode(BarMode.Fixed)
      .scrollable(false)
      .animationDuration(280)
      .barFloatingStyle({
        barWidth: { mediumWidth: 420, largeWidth: 500 },
        barSideMargin: 12,
        barBottomMargin: AppTheme.TAB_BAR_BOTTOM_MARGIN,
        adaptToHandedness: this.handednessEnabled,
        lightColor: ThemeColor.alpha(this.brandColor, 0.28),
        systemMaterialEffect: {
          materialType: ImmersiveMaterial.type(this.immersiveEnabled),
          materialLevel: ImmersiveMaterial.level(this.materialLevel)
        }
      })
      .onChange((index: number) => {
        this.currentTab = index;
      })
      .width('100%')
      .height('100%')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    }
    .titleBar(this.rootTitleBar())
    .titleMode(HdsNavigationTitleMode.MINI)
    .mode(NavigationMode.Stack)
    .navDestination(this.routeMap)
    .hideBackButton(true)
    .onNavBarStateChange((visible: boolean) => {
      this.navBarVisible = visible;
    })
    .backgroundColor(AppTheme.BG)
    .width('100%')
    .height('100%')
  }
}
