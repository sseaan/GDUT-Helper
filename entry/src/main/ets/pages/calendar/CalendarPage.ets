import { common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import { AppTheme } from '../../common/Theme';
import { ImmersiveMaterial } from '../../common/ImmersiveMaterial';
import { ThemeColor } from '../../common/ThemeColor';
import { AppNavActions } from '../../common/AppNavActions';
import { CoursePalette } from '../../common/CoursePalette';
import { CalendarTodayButton, CalendarViewCapsule } from '../../components/CalendarViewCapsule';
import { CalendarMonthPicker } from '../../components/CalendarMonthPicker';
import { CourseSheet } from '../../components/CourseSheet';
import { RoundIconButton } from '../../components/RoundIconButton';
import { HandednessState } from '../../state/HandednessState';
import {
  Course,
  CourseException,
  Event,
  ExpandedCourse,
  Semester
} from '../../domain/model/TimetableModels';
import { DEFAULT_PERIOD_TIMES } from '../../domain/model/Periods';
import { isCourseEndedOn, isoDate, weekOf } from '../../domain/timetable/TimetableEngine';
import { TimetableRepository } from '../../data/TimetableRepository';
import { contentSignature } from '../../common/RenderKey';
import { AgendaIndex, AgendaItem, AgendaKind } from '../../domain/agenda/AgendaEngine';

interface CalendarCell {
  day: number;
  inMonth: boolean;
  date: Date;
}

interface MonthPickerPopupStateChangeEvent {
  isVisible: boolean;
}

function todayUtc(): Date {
  const now: Date = new Date();
  return new Date(Date.UTC(now.getFullYear(), now.getMonth(), now.getDate()));
}

const MONTH_PICKER_RADIUS: number = 24;
const MONTH_PICKER_FALLBACK_SHADOW: ShadowOptions = {
  radius: 18,
  color: '#24000000',
  offsetY: 6
};
const MONTH_PICKER_NO_SHADOW: ShadowOptions = {
  radius: -1,
  color: '#00000000'
};

@Component
export struct CalendarPage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';
  nav: AppNavActions = new AppNavActions();
  @StorageLink('timetableRevision') @Watch('onRevisionChange') revision: number = 0;
  @StorageLink('clockTick') @Watch('onClockTick') clockTick: number = 0;
  @StorageLink('handednessEnabled') @Watch('syncHandedness') handednessEnabled: boolean = true;
  @StorageProp('immersiveEnabled') @Watch('onImmersiveEnabledChange') immersiveEnabled: boolean = true;
  @Prop @Watch('onPageVisibleChange') visible: boolean = false;
  @State semester: Semester | null = null;
  @State selectedTime: number = todayUtc().getTime();
  @State mode: string = 'month';
  @State nowMs: number = Date.now();
  @State courses: Course[] = [];
  @State selectedCourse: ExpandedCourse | null = null;
  @State showSheet: boolean = false;
  @State private monthPickerVisible: boolean = false;
  @State private monthPickerMaterialReady: boolean = false;
  @State sheetMode: string = 'course';
  @State weekStripWidth: number = 0;
  @State weekHighlightX: number = 0;
  @State weekHighlightWidth: number = 0;
  @State exceptions: CourseException[] = [];
  @State dbEvents: Event[] = [];
  @State private markerRevision: number = 0;
  @State private fabOnLeft: boolean = false;
  private monthPickerMaterial: uiMaterial.Material | undefined = undefined;
  private handedness: HandednessState | null = null;
  private weekdays: string[] = ['一', '二', '三', '四', '五', '六', '日'];
  private weekdayShort: string[] = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  private agendaIndex: AgendaIndex | null = null;
  private agendaIndexRevision: number = -1;
  private agendaIndexSemester: Semester | null = null;
  private agendaIndexCourses: Course[] | null = null;
  private agendaIndexExceptions: CourseException[] | null = null;
  private agendaIndexEvents: Event[] | null = null;
  private selectedAgendaIndex: AgendaIndex | null = null;
  private selectedAgendaTime: number = 0;
  private selectedAgendaItems: AgendaItem[] = [];
  private loadToken: number = 0;

  aboutToAppear(): void {
    if (this.handedness === null) {
      this.handedness = new HandednessState((left: boolean) => {
        this.setFabLeft(left);
      });
    }
    this.syncHandedness();
    this.load();
  }

  aboutToDisappear(): void {
    this.monthPickerVisible = false;
    if (this.handedness !== null) {
      this.handedness.dispose();
      this.handedness = null;
    }
    this.fabOnLeft = false;
  }

  onPageVisibleChange(): void {
    this.syncHandedness();
    if (!this.visible) {
      this.monthPickerVisible = false;
    }
  }

  onImmersiveEnabledChange(): void {
    if (this.monthPickerVisible) {
      this.refreshMonthPickerMaterial();
    }
  }

  private refreshMonthPickerMaterial(): void {
    this.monthPickerMaterial = ImmersiveMaterial.control(this.immersiveEnabled, this.brandColor, true);
    this.monthPickerMaterialReady = this.monthPickerMaterial !== undefined;
  }

  onRevisionChange(): void {
    this.load();
  }

  syncHandedness(): void {
    const state: HandednessState | null = this.handedness;
    if (state === null) {
      return;
    }
    state.setActive(this.handednessEnabled && this.visible);
  }

  private isFabLeft(): boolean {
    return this.handednessEnabled && this.fabOnLeft;
  }

  private setFabLeft(left: boolean): void {
    const next: boolean = this.handednessEnabled ? left : false;
    if (this.fabOnLeft === next) {
      return;
    }
    try {
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
        this.fabOnLeft = next;
      });
    } catch (error) {
      this.fabOnLeft = next;
    }
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private invalidateAgendaIndex(): void {
    this.agendaIndex = null;
    this.agendaIndexRevision = -1;
    this.agendaIndexSemester = null;
    this.agendaIndexCourses = null;
    this.agendaIndexExceptions = null;
    this.agendaIndexEvents = null;
    this.selectedAgendaIndex = null;
    this.selectedAgendaTime = 0;
    this.selectedAgendaItems = [];
  }

  private currentAgendaIndex(): AgendaIndex | null {
    if (this.semester === null) {
      return null;
    }
    if (this.agendaIndex === null ||
      this.agendaIndexRevision !== this.revision ||
      this.agendaIndexSemester !== this.semester ||
      this.agendaIndexCourses !== this.courses ||
      this.agendaIndexExceptions !== this.exceptions ||
      this.agendaIndexEvents !== this.dbEvents) {
      this.agendaIndex = new AgendaIndex(this.courses, this.exceptions, this.dbEvents, this.semester);
      this.agendaIndexRevision = this.revision;
      this.agendaIndexSemester = this.semester;
      this.agendaIndexCourses = this.courses;
      this.agendaIndexExceptions = this.exceptions;
      this.agendaIndexEvents = this.dbEvents;
    }
    return this.agendaIndex;
  }

  private applySnapshot(semester: Semester | null, courses: Course[],
    exceptions: CourseException[], events: Event[]): void {
    this.semester = semester;
    this.courses = courses;
    this.exceptions = exceptions;
    this.dbEvents = events;
    this.markerRevision += 1;
    this.invalidateAgendaIndex();
  }

  private async load(): Promise<void> {
    const token: number = (this.loadToken || 0) + 1;
    this.loadToken = token;
    try {
      const context: common.UIAbilityContext = this.context();
      const semester: Semester | null =
        await TimetableRepository.getCurrentSemester(context);
      if (token !== this.loadToken) {
        return;
      }
      let courses: Course[] = [];
      let exceptions: CourseException[] = [];
      let events: Event[] = [];
      if (semester !== null) {
        courses = await TimetableRepository.listCourses(context, semester.id);
        if (token !== this.loadToken) {
          return;
        }
        exceptions = await TimetableRepository.listExceptions(context, semester.id);
        if (token !== this.loadToken) {
          return;
        }
        events = await TimetableRepository.listEvents(context, semester.id);
      }
      if (token !== this.loadToken) {
        return;
      }
      this.applySnapshot(semester, courses, exceptions, events);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      this.applySnapshot(null, [], [], []);
    }
  }

  private currentMonth(): Date {
    const selected: Date = this.selectedDate();
    return new Date(Date.UTC(selected.getUTCFullYear(), selected.getUTCMonth(), 1));
  }

  private monthLabel(): string {
    const month: Date = this.currentMonth();
    return `${month.getUTCFullYear()}年${month.getUTCMonth() + 1}月`;
  }

  private toggleMonthPicker(): void {
    if (this.monthPickerVisible) {
      this.monthPickerVisible = false;
      return;
    }
    this.refreshMonthPickerMaterial();
    this.monthPickerVisible = true;
  }

  private closeMonthPicker(): void {
    this.monthPickerVisible = false;
  }

  private confirmMonthSelection(year: number, monthIndex: number): void {
    const selected: Date = this.selectedDate();
    const targetYear: number = year;
    const targetMonth: number = Math.max(0, Math.min(11, Math.floor(monthIndex)));
    const lastDay: number = new Date(Date.UTC(targetYear, targetMonth + 1, 0)).getUTCDate();
    const day: number = Math.min(selected.getUTCDate(), lastDay);
    this.selectDate(new Date(Date.UTC(targetYear, targetMonth, day)));
    this.monthPickerVisible = false;
  }

  private weeks(): CalendarCell[][] {
    const month: Date = this.currentMonth();
    const year: number = month.getUTCFullYear();
    const monthIndex: number = month.getUTCMonth();
    const firstDay: Date = new Date(Date.UTC(year, monthIndex, 1));
    const firstWeekday: number = (firstDay.getUTCDay() + 6) % 7;
    const daysInMonth: number = new Date(Date.UTC(year, monthIndex + 1, 0)).getUTCDate();
    const previousMonthDays: number = new Date(Date.UTC(year, monthIndex, 0)).getUTCDate();
    const cells: CalendarCell[] = [];
    for (let i = firstWeekday; i > 0; i--) {
      const day: number = previousMonthDays - i + 1;
      cells.push({
        day: day,
        inMonth: false,
        date: new Date(Date.UTC(year, monthIndex - 1, day))
      });
    }
    for (let day = 1; day <= daysInMonth; day++) {
      cells.push({
        day: day,
        inMonth: true,
        date: new Date(Date.UTC(year, monthIndex, day))
      });
    }
    let nextDay: number = 1;
    while (cells.length % 7 !== 0) {
      cells.push({
        day: nextDay,
        inMonth: false,
        date: new Date(Date.UTC(year, monthIndex + 1, nextDay))
      });
      nextDay++;
    }
    const result: CalendarCell[][] = [];
    for (let i = 0; i < cells.length; i += 7) {
      result.push(cells.slice(i, i + 7));
    }
    return result;
  }

  private selectedDate(): Date {
    return new Date(this.selectedTime);
  }

  private weekSelectedIndex(): number {
    return (this.selectedDate().getUTCDay() + 6) % 7;
  }

  private weekStartTime(): number {
    return this.weekStart().getTime();
  }

  private updateWeekHighlight(animated: boolean): void {
    if (this.weekStripWidth <= 0) {
      return;
    }
    const columnWidth: number = this.weekStripWidth / 7;
    const targetX: number = this.weekSelectedIndex() * columnWidth;
    if (animated) {
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
        this.weekHighlightX = targetX;
        this.weekHighlightWidth = columnWidth;
      });
    } else {
      this.weekHighlightX = targetX;
      this.weekHighlightWidth = columnWidth;
    }
  }

  private selectDate(date: Date): void {
    const oldWeekStart: number = this.weekStartTime();
    this.selectedTime = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(),
      date.getUTCDate())).getTime();
    const sameWeek: boolean = oldWeekStart === this.weekStartTime();
    this.updateWeekHighlight(this.mode === 'week' && sameWeek);
  }

  private selectMode(index: number): void {
    const next: string = index === 1 ? 'week' : 'month';
    if (this.mode === next) {
      return;
    }
    this.mode = next;
    if (this.mode === 'week') {
      this.updateWeekHighlight(false);
    }
  }

  private selectedDateLabel(): string {
    const date: Date = this.selectedDate();
    return `${date.getUTCMonth() + 1}月${date.getUTCDate()}日 ${this.weekdayShort[(date.getUTCDay() + 6) % 7]}`;
  }

  private coursesForDate(date: Date): ExpandedCourse[] {
    const index: AgendaIndex | null = this.currentAgendaIndex();
    if (index === null) {
      return [];
    }
    const dayCourses: ExpandedCourse[] = index.coursesForDate(date);
    dayCourses.sort((a: ExpandedCourse, b: ExpandedCourse) => a.startPeriod - b.startPeriod);
    return dayCourses;
  }

  private selectedWeek(): number {
    if (this.semester === null) {
      return 0;
    }
    return weekOf(this.semester.startDate, this.selectedDate());
  }

  /** Agenda 用内容指纹做 key，避免改课地点/教师后日程列表仍显示旧值。 */
  private agendaKey(item: AgendaItem): string {
    const ended: string = item.course !== null && this.isEnded(item.course) ? '1' : '0';
    const signature: number = contentSignature([
      item.title, item.subtitle, item.location, `${item.startTime}`, `${item.endTime}`,
      item.kind, `${item.colorKey}`, ended
    ]);
    return `${item.id}-${signature}`;
  }

  private agenda(): AgendaItem[] {
    const index: AgendaIndex | null = this.currentAgendaIndex();
    if (index === null) {
      return [];
    }
    const date: Date = this.selectedDate();
    const time: number = date.getTime();
    if (this.selectedAgendaIndex !== index || this.selectedAgendaTime !== time) {
      this.selectedAgendaItems = index.forCalendarDate(date);
      this.selectedAgendaIndex = index;
      this.selectedAgendaTime = time;
    }
    return this.selectedAgendaItems;
  }

  private eventTime(event: Event): string {
    const start: Date = new Date(event.startTime);
    const end: Date = new Date(event.endTime);
    const pad = (value: number): string => `${value}`.padStart(2, '0');
    return `${pad(start.getUTCHours())}:${pad(start.getUTCMinutes())}–${pad(end.getUTCHours())}:${pad(end.getUTCMinutes())}`;
  }

  private isTodayDate(date: Date): boolean {
    const today: Date = todayUtc();
    return isoDate(date) === isoDate(today);
  }

  private isSelectedDate(date: Date): boolean {
    return isoDate(date) === isoDate(this.selectedDate());
  }

  private hasCoursesOn(date: Date): boolean {
    const index: AgendaIndex | null = this.currentAgendaIndex();
    return index !== null && index.coursesForDate(date).length > 0;
  }

  private hasExamOn(date: Date): boolean {
    const index: AgendaIndex | null = this.currentAgendaIndex();
    return index !== null && index.eventsForDate(date).length > 0;
  }

  private previous(): void {
    if (this.mode === 'week') {
      this.shiftDays(-7);
    } else {
      const month: Date = this.currentMonth();
      this.selectDate(new Date(Date.UTC(month.getUTCFullYear(), month.getUTCMonth() - 1, 1)));
    }
  }

  private next(): void {
    if (this.mode === 'week') {
      this.shiftDays(7);
    } else {
      const month: Date = this.currentMonth();
      this.selectDate(new Date(Date.UTC(month.getUTCFullYear(), month.getUTCMonth() + 1, 1)));
    }
  }

  private shiftDays(days: number): void {
    const selected: Date = this.selectedDate();
    this.selectDate(new Date(Date.UTC(selected.getUTCFullYear(), selected.getUTCMonth(),
      selected.getUTCDate() + days)));
  }

  private goToday(): void {
    this.selectDate(todayUtc());
  }

  private weekStart(): Date {
    const selected: Date = this.selectedDate();
    const offset: number = (selected.getUTCDay() + 6) % 7;
    return new Date(Date.UTC(selected.getUTCFullYear(), selected.getUTCMonth(),
      selected.getUTCDate() - offset));
  }

  private weekDay(index: number): Date {
    const start: Date = this.weekStart();
    return new Date(Date.UTC(start.getUTCFullYear(), start.getUTCMonth(), start.getUTCDate() + index));
  }

  private weekDate(index: number): string {
    const date: Date = this.weekDay(index);
    return `${date.getUTCMonth() + 1}/${date.getUTCDate()}`;
  }

  private addCourse(): void {
    this.sheetMode = 'add';
    this.showSheet = true;
  }

  private confirmAddCourse(): void {
    this.showSheet = false;
    if (this.semester !== null) {
      this.nav.onAddCourse(this.semester.id);
    } else {
      this.nav.onOpenSync();
    }
  }

  private isEnded(course: ExpandedCourse): boolean {
    return isCourseEndedOn(this.selectedDate(), course.endPeriod, new Date(this.nowMs));
  }

  private onClockTick(): void {
    this.nowMs = Date.now();
  }

  private courseBackground(course: ExpandedCourse): string {
    return this.isEnded(course)
      ? CoursePalette.PAST_BACKGROUND : CoursePalette.background(course.colorKey);
  }

  private courseForeground(course: ExpandedCourse): string {
    return this.isEnded(course)
      ? CoursePalette.PAST_FOREGROUND : CoursePalette.foreground(course.colorKey);
  }

  private openCourse(course: ExpandedCourse): void {
    this.selectedCourse = course;
    this.sheetMode = 'course';
    this.showSheet = true;
  }

  private timeLabel(course: ExpandedCourse): string {
    const index: number = course.startPeriod - 1;
    if (index < 0 || index >= DEFAULT_PERIOD_TIMES.length) {
      return '';
    }
    return DEFAULT_PERIOD_TIMES[index][0];
  }

  @Builder
  dayCell(cell: CalendarCell) {
    Column({ space: 2 }) {
      Text(`${cell.day}`)
        .fontSize(AppTheme.FONT_CHIP)
        .fontColor(
          this.isSelectedDate(cell.date)
            ? this.onBrandColor
            : (this.isTodayDate(cell.date) ? this.brandTextColor
              : (cell.inMonth ? AppTheme.TEXT_PRIMARY : AppTheme.TEXT_TERTIARY))
        )
        .width(28)
        .height(28)
        .textAlign(TextAlign.Center)
        .backgroundColor(this.isSelectedDate(cell.date) ? this.brandColor : Color.Transparent)
        .borderRadius(14)
      Row({ space: 3 }) {
        if (this.hasCoursesOn(cell.date)) {
          Column()
            .width(4)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.brandColor)
        }
        if (this.hasExamOn(cell.date)) {
          Column()
            .width(4)
            .height(4)
            .borderRadius(2)
            .backgroundColor('#E96565')
        }
      }
      .height(4)
    }
    .layoutWeight(1)
    .height(40)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onClick(() => {
      this.selectDate(cell.date);
      this.mode = 'month';
    })
  }

  @Builder
  eventCard(event: ExpandedCourse) {
    Row({ space: AppTheme.SPACE_MD }) {
      Column({ space: 2 }) {
        Text(this.timeLabel(event))
          .fontSize(AppTheme.FONT_CAPTION)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.courseForeground(event))
        Text(`${event.startPeriod}–${event.endPeriod} 节`)
          .fontSize(9)
          .fontColor(this.courseForeground(event))
          .opacity(0.7)
      }
      .width(50)
      .alignItems(HorizontalAlign.Start)
      Column({ space: 2 }) {
        Text(event.name)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.courseForeground(event))
          .maxLines(1)
        Text(`${event.room.length > 0 ? event.room : '未填写教室'}${event.teacher.length > 0 ? ' · ' + event.teacher : ''}`)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(this.courseForeground(event))
          .opacity(0.8)
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .height(64)
    .padding({ left: AppTheme.CARD_PADDING, right: AppTheme.CARD_PADDING })
    .backgroundColor(this.courseBackground(event))
    .borderRadius(14)
    .onClick(() => this.openCourse(event))
  }

  @Builder
  examCard(event: Event) {
    Row({ space: AppTheme.SPACE_MD }) {
      Column({ space: 2 }) {
        Text(this.eventTime(event))
          .fontSize(AppTheme.FONT_CAPTION)
          .fontWeight(FontWeight.Medium)
          .fontColor(event.category === 'EXAM' ? '#5C1712' : '#203B52')
        Text(event.category === 'EXAM' ? '考试' : '日程')
          .fontSize(9)
          .fontColor(event.category === 'EXAM' ? '#5C1712' : '#203B52')
          .opacity(0.72)
      }
      .width(64)
      .alignItems(HorizontalAlign.Start)
      Column({ space: 2 }) {
        Text(event.title)
          .fontSize(AppTheme.FONT_BODY)
          .fontWeight(FontWeight.Medium)
          .fontColor(event.category === 'EXAM' ? '#5C1712' : '#203B52')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${event.location.length > 0 ? event.location : '地点待定'}${event.note.length > 0 ? ' · ' + event.note : ''}`)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(event.category === 'EXAM' ? '#5C1712' : '#203B52')
          .opacity(0.8)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .height(64)
    .padding({ left: AppTheme.CARD_PADDING, right: AppTheme.CARD_PADDING })
    .backgroundColor(event.category === 'EXAM' ? '#FBE4E1' : '#DCEBF5')
    .borderRadius(14)
    .onClick(() => {
      if (this.semester !== null) {
        this.nav.onAddEvent(this.semester.id, isoDate(this.selectedDate()), event.id);
      }
    })
  }

  @Builder
  courseSheetBuilder() {
    CourseSheet({
      course: this.selectedCourse,
      week: this.selectedWeek(),
      onEdit: () => {
        this.showSheet = false;
        if (this.semester !== null && this.selectedCourse !== null) {
          this.nav.onEditCourse(this.semester.id, this.selectedCourse.courseId,
            this.selectedCourse.week);
        }
      },
      onAddMakeup: () => {
        if (this.semester !== null && this.selectedCourse !== null) {
          this.nav.onAddMakeup(this.semester.id, this.selectedCourse.courseId, this.selectedWeek());
        }
        this.showSheet = false;
      },
      onChanged: () => this.load(),
      onClose: () => {
        this.showSheet = false;
      }
    })
  }

  @Builder
  addActionRow(icon: Resource, title: ResourceStr, desc: ResourceStr, action: () => void) {
    Row({ space: 14 }) {
      Stack() {
        SymbolGlyph(icon)
          .fontSize(21)
          .fontColor([this.brandTextColor])
      }
      .width(42)
      .height(42)
      .borderRadius(14)
      .backgroundColor(ThemeColor.alpha(this.brandColor, 0.1))
      Column({ space: 3 }) {
        Text(title)
          .fontSize(AppTheme.FONT_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
        Text(desc)
          .fontSize(AppTheme.FONT_TINY)
          .fontColor(AppTheme.TEXT_SECONDARY)
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([AppTheme.TEXT_TERTIARY])
    }
    .width('100%')
    .height(68)
    .padding({ left: 14, right: 14 })
    .backgroundColor(AppTheme.SHEET_CARD_BG)
    .borderRadius(20)
    .onClick(action)
  }

  @Builder
  addSheetBuilder() {
    Column({ space: AppTheme.SPACE_SM }) {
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
      Row() {
        Column({ space: 3 }) {
          Text($r('app.string.calendar_add_title'))
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.TEXT_PRIMARY)
          Text('选择要添加的内容')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .margin({ bottom: AppTheme.SPACE_SM })
      this.addActionRow(
        $r('sys.symbol.calendar'),
        $r('app.string.today_add_course'),
        $r('app.string.calendar_add_course_desc'),
        () => this.confirmAddCourse()
      )
      this.addActionRow(
        $r('sys.symbol.clock'),
        $r('app.string.calendar_add_event'),
        $r('app.string.calendar_add_event_desc'),
        () => {
          this.showSheet = false;
          if (this.semester !== null) {
            this.nav.onAddEvent(this.semester.id, isoDate(this.selectedDate()), '');
          }
        }
      )
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 4, bottom: AppTheme.SPACE_XXL })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  monthPickerPopupBuilder() {
    if (this.monthPickerVisible) {
      CalendarMonthPicker({
        year: this.selectedDate().getUTCFullYear(),
        monthIndex: this.selectedDate().getUTCMonth(),
        brandColor: this.brandColor,
        brandTextColor: this.brandTextColor,
        onCancel: () => {
          this.closeMonthPicker();
        },
        onConfirm: (year: number, monthIndex: number) => {
          this.confirmMonthSelection(year, monthIndex);
        }
      })
    }
  }

  @Builder
  sheetBuilder() {
    if (this.sheetMode === 'add') {
      this.addSheetBuilder()
    } else {
      this.courseSheetBuilder()
    }
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Scroll() {
        Column({ space: AppTheme.SPACE_LG }) {
          Row() {
            Row({ space: 2 }) {
              Text(this.monthLabel())
                .fontSize(AppTheme.FONT_DISPLAY)
                .fontWeight(FontWeight.Bold)
                .fontColor(AppTheme.TEXT_PRIMARY)
                .maxLines(1)
                .minFontSize(18)
                .maxFontSize(AppTheme.FONT_DISPLAY)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(14)
                .fontColor([AppTheme.TEXT_SECONDARY])
            }
            .height(44)
            .layoutWeight(1)
            .alignItems(VerticalAlign.Center)
            .accessibilityGroup(true)
            .accessibilityText(`${this.monthLabel()}，选择年月`)
            .onClick(() => {
              this.toggleMonthPicker();
            })
            .bindPopup(this.monthPickerVisible, {
              builder: this.monthPickerPopupBuilder(),
              placement: Placement.BottomLeft,
              width: 288,
              radius: MONTH_PICKER_RADIUS,
              popupColor: this.monthPickerMaterialReady ? Color.Transparent : AppTheme.CARD_BG,
              enableArrow: false,
              backgroundBlurStyle: this.monthPickerMaterialReady ? BlurStyle.NONE : BlurStyle.COMPONENT_THIN,
              shadow: this.monthPickerMaterialReady ? MONTH_PICKER_NO_SHADOW : MONTH_PICKER_FALLBACK_SHADOW,
              systemMaterial: this.monthPickerMaterial,
              outlineWidth: 0,
              borderWidth: 0,
              autoCancel: true,
              focusable: true,
              onStateChange: (event: MonthPickerPopupStateChangeEvent) => {
                this.monthPickerVisible = event.isVisible;
              }
            })

            Row({ space: 8 }) {
              if (!this.isTodayDate(this.selectedDate())) {
                CalendarTodayButton({
                  onTap: () => this.goToday()
                })
              }

              CalendarViewCapsule({
                selectedIndex: this.mode === 'week' ? 1 : 0,
                brandColor: this.brandColor,
                onBrandColor: this.onBrandColor,
                onSelect: (index: number) => {
                  this.selectMode(index);
                }
              })
            }
          }
          .width('100%')

          Row() {
            RoundIconButton({
              icon: $r('sys.symbol.chevron_left'),
              label: this.mode === 'week' ? '上一周' : '上一月',
              onTap: () => this.previous()
            })
            Blank()
            if (this.semester !== null) {
              Text(`${this.semester.name}`)
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_TERTIARY)
                .maxLines(1)
            }
            Blank()
            RoundIconButton({
              icon: $r('sys.symbol.chevron_right'),
              label: this.mode === 'week' ? '下一周' : '下一月',
              onTap: () => this.next()
            })
          }
          .width('100%')

          if (this.mode === 'month') {
            Column({ space: AppTheme.SPACE_XS }) {
              Row() {
                ForEach(this.weekdays, (day: string) => {
                  Text(day)
                    .layoutWeight(1)
                    .textAlign(TextAlign.Center)
                    .fontSize(AppTheme.FONT_TINY)
                    .fontColor(AppTheme.TEXT_SECONDARY)
                }, (day: string) => day)
              }
              .width('100%')

              ForEach(this.weeks(), (week: CalendarCell[], weekIndex: number) => {
                Row() {
                  ForEach(week, (cell: CalendarCell, dayIndex: number) => {
                    this.dayCell(cell)
                  }, (cell: CalendarCell, dayIndex: number) =>
                    `${this.monthLabel()}-${weekIndex}-${dayIndex}-${this.markerRevision}-${isoDate(this.selectedDate())}`)
                }
                .width('100%')
              }, (week: CalendarCell[], weekIndex: number) =>
                `${this.monthLabel()}-week-${weekIndex}-${this.markerRevision}`)
            }
            .width('100%')
            .padding({ left: AppTheme.SPACE_SM, right: AppTheme.SPACE_SM, top: AppTheme.SPACE_SM, bottom: AppTheme.SPACE_SM })
            .backgroundColor(AppTheme.CARD_BG)
            .borderRadius(AppTheme.CARD_RADIUS)
          } else {
            Column() {
              Stack({ alignContent: Alignment.TopStart }) {
                if (this.weekHighlightWidth > 0) {
                  Column()
                    .width(this.weekHighlightWidth)
                    .height(54)
                    .borderRadius(14)
                    .backgroundColor(ThemeColor.alpha(this.brandColor, 0.1))
                    .border({ width: 1, color: this.brandColor })
                    .position({ x: this.weekHighlightX, y: 0 })
                }
                Row() {
                  ForEach(this.weekdays, (day: string, index: number) => {
                    Column({ space: 2 }) {
                      Text(this.weekdayShort[index])
                        .fontSize(AppTheme.FONT_TINY)
                        .fontColor(this.isSelectedDate(this.weekDay(index))
                          ? this.brandTextColor : AppTheme.TEXT_SECONDARY)
                      Text(this.weekDate(index))
                        .fontSize(AppTheme.FONT_BODY)
                        .fontWeight(this.isSelectedDate(this.weekDay(index))
                          ? FontWeight.Medium : FontWeight.Normal)
                        .fontColor(this.isSelectedDate(this.weekDay(index))
                          ? this.brandTextColor : AppTheme.TEXT_PRIMARY)
                      Row({ space: 3 }) {
                        if (this.hasCoursesOn(this.weekDay(index))) {
                          Column()
                            .width(4)
                            .height(4)
                            .borderRadius(2)
                            .backgroundColor(this.brandTextColor)
                        }
                        if (this.hasExamOn(this.weekDay(index))) {
                          Column()
                            .width(4)
                            .height(4)
                            .borderRadius(2)
                            .backgroundColor('#E96565')
                        }
                      }
                      .height(4)
                    }
                    .layoutWeight(1)
                    .height(54)
                    .justifyContent(FlexAlign.Center)
                    .onClick(() => {
                      this.selectDate(this.weekDay(index));
                    })
                  }, (day: string, index: number) =>
                    `${this.selectedDate().getTime()}-weekday-${index}-${this.markerRevision}`)
                }
                .width('100%')
                .height(54)
              }
              .width('100%')
              .height(54)
              .onAreaChange((oldValue: Area, newValue: Area) => {
                const width: number = Number(newValue.width);
                if (width > 0 && width !== this.weekStripWidth) {
                  this.weekStripWidth = width;
                  this.updateWeekHighlight(false);
                }
              })
            }
            .width('100%')
            .padding(AppTheme.SPACE_SM)
            .backgroundColor(AppTheme.CARD_BG)
            .borderRadius(AppTheme.CARD_RADIUS)
          }

          Column({ space: AppTheme.SPACE_SM }) {
            Row() {
              Text(this.selectedDateLabel())
                .fontSize(AppTheme.FONT_TITLE)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppTheme.TEXT_PRIMARY)
              Blank()
              Text($r('app.string.calendar_event_count', this.agenda().length))
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_SECONDARY)
            }
            .width('100%')

            if (this.agenda().length > 0) {
              ForEach(this.agenda(), (item: AgendaItem) => {
                if (item.kind === AgendaKind.COURSE && item.course !== null) {
                  this.eventCard(item.course)
                } else if (item.event !== null) {
                  this.examCard(item.event)
                }
              }, (item: AgendaItem) => this.agendaKey(item))
            } else {
              Text(this.semester === null
                ? $r('app.string.today_no_semester_title') : $r('app.string.calendar_empty_title'))
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_TERTIARY)
                .width('100%')
                .padding(AppTheme.CARD_PADDING)
                .backgroundColor(AppTheme.CARD_BG)
                .borderRadius(AppTheme.CARD_RADIUS)
            }
          }
          .width('100%')
        }
        .width('100%')
        .padding({
          left: AppTheme.PAGE_PADDING,
          right: AppTheme.PAGE_PADDING,
          top: AppTheme.TALL_PAGE_TOP_INSET,
          bottom: 160
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .align(Alignment.TopStart)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
      .scrollBar(BarState.Off)

      Row() {
        RoundIconButton({
          icon: $r('sys.symbol.plus'),
          label: '添加课程或日程',
          accent: true,
          floating: true,
          onTap: () => this.addCourse()
        })
      }
      .width('100%')
      .height(56)
      .padding({ left: 16, right: 16 })
      .justifyContent(this.isFabLeft() ? FlexAlign.Start : FlexAlign.End)
      .margin({ bottom: 92 })
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    .backgroundColor(AppTheme.BG)
    .bindSheet(this.showSheet, this.sheetBuilder(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      showClose: false,
      blurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
      backgroundColor: AppTheme.SHEET_BG,
      radius: { topLeft: 32, topRight: 32, bottomLeft: 0, bottomRight: 0 },
      onDisappear: () => {
        this.showSheet = false;
      }
    })
  }
}
