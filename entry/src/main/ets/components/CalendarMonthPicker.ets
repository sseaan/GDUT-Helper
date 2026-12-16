import { AppTheme } from '../common/Theme';
import { ThemeColor } from '../common/ThemeColor';

const DEFAULT_YEAR: number = new Date().getFullYear();
const DEFAULT_MONTH: number = new Date().getMonth();
const MIN_YEAR: number = 1900;
const MAX_YEAR: number = 2100;
const ROW_HEIGHT: number = 40;
const VISIBLE_ROWS: number = 5;
const WHEEL_HEIGHT: number = ROW_HEIGHT * VISIBLE_ROWS;
const MONTH_LABELS: string[] = [
  '1月', '2月', '3月', '4月', '5月', '6月',
  '7月', '8月', '9月', '10月', '11月', '12月'
];

/**
 * 文件内复用的平面单列滚轮。
 *
 * 居中限位由 scrollSnapAlign(CENTER) 负责，首尾项由框架自动留白居中，
 * 因此不再叠加 contentStartOffset/contentEndOffset。
 */
@Component
struct CalendarWheel {
  @Prop items: string[] = [];
  @Prop @Watch('onCenterIndexChange') centerIndex: number = 0;
  @Prop brandColor: string = '#0A59F7';
  @Prop highlightColor: string = '#0A59F7';
  onCenterChange: (index: number) => void = () => {};

  @State private selectedIndex: number = 0;
  private initialIndex: number = 0;
  private scroller: Scroller = new Scroller();
  private userScrolling: boolean = false;

  aboutToAppear(): void {
    const index: number = this.clampIndex(this.centerIndex);
    this.initialIndex = index;
    this.selectedIndex = index;
  }

  onCenterIndexChange(): void {
    const next: number = this.clampIndex(this.centerIndex);
    if (next === this.selectedIndex) {
      return;
    }
    this.initialIndex = next;
    this.selectedIndex = next;
    this.scroller.scrollToIndex(next, false, ScrollAlign.CENTER);
  }

  private clampIndex(index: number): number {
    const maxIndex: number = Math.max(0, this.items.length - 1);
    return Math.max(0, Math.min(maxIndex, Math.floor(index)));
  }

  private applyCenterIndex(center: number): void {
    const next: number = this.clampIndex(center);
    if (next === this.selectedIndex) {
      return;
    }
    this.selectedIndex = next;
    this.onCenterChange(next);
  }

  private selectIndex(index: number): void {
    const next: number = this.clampIndex(index);
    if (next !== this.selectedIndex) {
      this.selectedIndex = next;
      this.onCenterChange(next);
    }
    this.scroller.scrollToIndex(next, false, ScrollAlign.CENTER);
  }

  private rowColor(distance: number): ResourceColor {
    if (distance === 0) {
      return this.highlightColor;
    }
    return distance === 1 ? AppTheme.TEXT_SECONDARY : AppTheme.TEXT_TERTIARY;
  }

  private rowOpacity(distance: number): number {
    if (distance === 0) {
      return 1;
    }
    return distance === 1 ? 0.82 : 0.46;
  }

  private rowWeight(distance: number): FontWeight {
    return distance === 0 ? FontWeight.Medium : FontWeight.Normal;
  }

  private rowFontSize(distance: number): number {
    if (distance === 0) {
      return 20;
    }
    return distance === 1 ? 17 : 16;
  }

  build() {
    List({ space: 0, scroller: this.scroller, initialIndex: this.initialIndex }) {
      Repeat<string>(this.items)
        .each((entry: RepeatItem<string>) => {
          ListItem() {
            Row() {
              Text(entry.item)
                .fontSize(this.rowFontSize(Math.abs(entry.index - this.selectedIndex)))
                .fontWeight(this.rowWeight(Math.abs(entry.index - this.selectedIndex)))
                .fontColor(this.rowColor(Math.abs(entry.index - this.selectedIndex)))
                .opacity(this.rowOpacity(Math.abs(entry.index - this.selectedIndex)))
                .maxLines(1)
                .textAlign(TextAlign.Center)
                .hitTestBehavior(HitTestMode.None)
            }
            .width('100%')
            .height(ROW_HEIGHT)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .height(ROW_HEIGHT)
          .accessibilityText(entry.item)
          .accessibilitySelected(entry.index === this.selectedIndex)
          .onClick(() => {
            this.selectIndex(entry.index);
          })
        })
        .key((item: string, index: number): string => `${index}-${item}`)
        .virtualScroll()
    }
    .width('100%')
    .height('100%')
    .scrollSnapAlign(ScrollSnapAlign.CENTER)
    .edgeEffect(EdgeEffect.None)
    .scrollBar(BarState.Off)
    .clip(true)
    .onAppear(() => {
      this.scroller.scrollToIndex(this.initialIndex, false, ScrollAlign.CENTER);
    })
    .onScrollStart(() => {
      this.userScrolling = true;
    })
    .onScrollIndex((start: number, end: number, center: number) => {
      if (this.userScrolling) {
        this.applyCenterIndex(center);
      }
    })
  }
}

/**
 * 平面年月滚轮卡片内容。
 *
 * 弹窗的材质、圆角与降级由 CalendarPage.bindPopup 承载；这里只负责
 * 单层透明内容、独立吸附的两列滚轮与底部操作按钮。
 */
@Component
export struct CalendarMonthPicker {
  @Prop year: number = DEFAULT_YEAR;
  @Prop monthIndex: number = DEFAULT_MONTH;
  @Prop brandColor: string = '#0A59F7';
  @Prop brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  onCancel: () => void = () => {};
  onConfirm: (year: number, monthIndex: number) => void = () => {};

  @State private years: string[] = [];
  private draftYear: number = DEFAULT_YEAR;
  private draftMonth: number = DEFAULT_MONTH;
  private minYear: number = MIN_YEAR;
  private maxYear: number = MAX_YEAR;
  private initialYearIndex: number = 0;
  private initialMonthIndex: number = DEFAULT_MONTH;

  aboutToAppear(): void {
    const rawYear: number = Number.isFinite(this.year) ? Math.floor(this.year) : DEFAULT_YEAR;
    const rawMonth: number = Number.isFinite(this.monthIndex) ? Math.floor(this.monthIndex) : DEFAULT_MONTH;
    this.minYear = Math.min(MIN_YEAR, rawYear);
    this.maxYear = Math.max(MAX_YEAR, rawYear);
    this.draftYear = Math.max(this.minYear, Math.min(this.maxYear, rawYear));
    this.draftMonth = Math.max(0, Math.min(11, rawMonth));
    this.initialYearIndex = this.draftYear - this.minYear;
    this.initialMonthIndex = this.draftMonth;
    const labels: string[] = [];
    for (let y = this.minYear; y <= this.maxYear; y++) {
      labels.push(`${y}年`);
    }
    this.years = labels;
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width('100%')
          .height(ROW_HEIGHT)
          .borderRadius(12)
          .backgroundColor(ThemeColor.alpha(this.brandColor, 0.14))
          .hitTestBehavior(HitTestMode.None)

        Row() {
          Column() {
            CalendarWheel({
              items: this.years,
              centerIndex: this.initialYearIndex,
              brandColor: this.brandColor,
              highlightColor: this.brandTextColor,
              onCenterChange: (index: number) => {
                this.draftYear = this.minYear + index;
              }
            })
          }
          .layoutWeight(1)
          .height(WHEEL_HEIGHT)

          Column() {
            CalendarWheel({
              items: MONTH_LABELS,
              centerIndex: this.initialMonthIndex,
              brandColor: this.brandColor,
              highlightColor: this.brandTextColor,
              onCenterChange: (index: number) => {
                this.draftMonth = index;
              }
            })
          }
          .layoutWeight(1)
          .height(WHEEL_HEIGHT)
        }
        .width('100%')
        .height(WHEEL_HEIGHT)
      }
      .width('100%')
      .height(WHEEL_HEIGHT)

      Divider()
        .strokeWidth(0.5)
        .color(AppTheme.DIVIDER)
        .opacity(0.7)
        .margin({ top: 2, bottom: 10 })

      Row({ space: 8 }) {
        Button('取消')
          .layoutWeight(1)
          .height(40)
          .borderRadius(20)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.TEXT_PRIMARY)
          .backgroundColor(AppTheme.SHEET_CARD_BG)
          .onClick(() => {
            this.onCancel();
          })

        Button('确定')
          .layoutWeight(1)
          .height(40)
          .borderRadius(20)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.onBrandColor)
          .backgroundColor(this.brandColor)
          .onClick(() => {
            this.onConfirm(this.draftYear, this.draftMonth);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 12 })
    .backgroundColor(Color.Transparent)
  }
}
