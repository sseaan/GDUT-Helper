import { common } from '@kit.AbilityKit';
import {
  ColorMetrics,
  LengthMetrics,
  SegmentButtonV2Items,
  TabSegmentButtonV2
} from '@kit.ArkUI';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppTheme } from '../../common/Theme';
import { ImmersiveMaterial } from '../../common/ImmersiveMaterial';
import { immersiveTitleBar } from '../../common/TitleBarOptions';
import { AppearanceSettings, ThemeMode } from '../../state/AppearanceSettings';
import { ThemeColor, ThemeColorOption } from '../../common/ThemeColor';

const MODE_OPTIONS: ThemeMode[] = [ThemeMode.SYSTEM, ThemeMode.LIGHT, ThemeMode.DARK];
const MATERIAL_LEVELS: number[] = [10, 0, 1, 2];

@ComponentV2
struct AppearanceSegment {
  @Param forLevel: boolean = false;
  @Param selectedIndex: number = 0;
  @Param brandColor: string = '#0A59F7';
  @Param onBrandColor: string = '#FFFFFF';
  @Event onSelect: (index: number) => void = () => {};
  private modeItems: SegmentButtonV2Items = new SegmentButtonV2Items([
    { text: '跟随系统' },
    { text: '浅色' },
    { text: '深色' }
  ]);
  private levelItems: SegmentButtonV2Items = new SegmentButtonV2Items([
    { text: '跟随系统' },
    { text: '精致' },
    { text: '柔和' },
    { text: '流畅' }
  ]);

  build() {
    TabSegmentButtonV2({
      items: this.forLevel ? this.levelItems : this.modeItems,
      selectedIndex: this.selectedIndex,
      $selectedIndex: (index: number) => {
        this.onSelect(index);
      },
      itemFontSize: LengthMetrics.fp(13),
      itemSelectedFontSize: LengthMetrics.fp(13),
      itemFontColor: ColorMetrics.resourceColor(AppTheme.TEXT_SECONDARY),
      itemSelectedFontColor: ColorMetrics.resourceColor(this.onBrandColor),
      itemSelectedBackgroundColor: ColorMetrics.resourceColor(this.brandColor),
      itemFontWeight: FontWeight.Normal,
      itemSelectedFontWeight: FontWeight.Medium,
      itemMinHeight: LengthMetrics.vp(40),
      buttonMinHeight: LengthMetrics.vp(44),
      itemPadding: {
        top: LengthMetrics.vp(6),
        bottom: LengthMetrics.vp(6),
        start: LengthMetrics.vp(4),
        end: LengthMetrics.vp(4)
      },
      itemMinFontScale: 0.8,
      itemMaxFontScale: 1
    })
  }
}

@Component
struct AppearanceToggleRow {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Prop icon: Resource;
  @Prop title: string = '';
  @Prop detail: string = '';
  @Prop isOn: boolean = false;
  @Prop isAvailable: boolean = true;
  onToggle: (value: boolean) => void = () => {};

  build() {
    Row({ space: 12 }) {
      SymbolGlyph(this.icon)
        .fontSize(20)
        .fontColor([AppTheme.TEXT_SECONDARY])
      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(AppTheme.FONT_BODY)
          .fontColor(AppTheme.TEXT_PRIMARY)
        if (this.detail.length > 0) {
          Text(this.detail)
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.isOn })
        .selectedColor(this.brandTextColor)
        .enabled(this.isAvailable)
        .opacity(this.isAvailable ? 1 : 0.45)
        .onChange((value: boolean) => this.onToggle(value))
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .accessibilityText(this.title)
  }
}

@Component
export struct AppearancePage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @State mode: ThemeMode = ThemeMode.SYSTEM;
  @StorageLink('themeColorId') themeColorId: string = ThemeColor.DEFAULT;
  @StorageLink('immersiveEnabled') immersiveEnabled: boolean = true;
  @StorageLink('materialLevel') materialLevel: number = 10;
  @StorageLink('handednessEnabled') handednessEnabled: boolean = true;
  @State immersiveSupported: boolean = false;

  aboutToAppear(): void {
    this.immersiveSupported = ImmersiveMaterial.supported();
    AppearanceSettings.load(this.context()).then((mode: ThemeMode) => {
      this.mode = mode;
    }).catch(() => {});
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private modeIndex(): number {
    return Math.max(0, MODE_OPTIONS.indexOf(this.mode));
  }

  private materialLevelIndex(): number {
    return Math.max(0, MATERIAL_LEVELS.indexOf(this.materialLevel));
  }

  private immersiveDetail(): string {
    if (!this.immersiveSupported) {
      return '当前设备不支持此效果';
    }
    return this.immersiveEnabled ? '标题栏和悬浮控件更通透' : '已关闭，使用系统普通底色';
  }

  private async selectThemeColor(id: string): Promise<void> {
    this.themeColorId = id;
    this.brandColor = ThemeColor.of(id);
    this.onBrandColor = ThemeColor.onBrand(id);
    this.brandTextColor = ThemeColor.text(id);
    await AppearanceSettings.setThemeColor(this.context(), id);
  }

  @Builder
  sectionLabel(text: string) {
    Text(text)
      .fontSize(AppTheme.FONT_TINY)
      .fontColor(AppTheme.TEXT_TERTIARY)
      .width('100%')
      .padding({ left: 6, top: 2 })
  }

  build() {
    HdsNavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          this.sectionLabel('主题模式')
          Column() {
            AppearanceSegment({
              selectedIndex: this.modeIndex(),
              brandColor: this.brandColor,
              onBrandColor: this.onBrandColor,
              onSelect: (index: number) => {
                if (index >= 0 && index < MODE_OPTIONS.length) {
                  const mode: ThemeMode = MODE_OPTIONS[index];
                  this.mode = mode;
                  AppearanceSettings.set(this.context(), mode);
                }
              }
            })
          }
          .width('100%')
          .padding(AppTheme.CARD_PADDING)
          .backgroundColor(AppTheme.CARD_BG)
          .borderRadius(AppTheme.CARD_RADIUS)

          this.sectionLabel('主题色')
          Column({ space: 12 }) {
            Row({ space: 8 }) {
              ForEach(ThemeColor.OPTIONS, (option: ThemeColorOption) => {
                Column({ space: 6 }) {
                  Stack() {
                    Column()
                      .width(38)
                      .height(38)
                      .borderRadius(19)
                      .backgroundColor(option.value)
                    if (this.themeColorId === option.id) {
                      SymbolGlyph($r('sys.symbol.checkmark'))
                        .fontSize(17)
                        .fontColor([ThemeColor.onBrand(option.id)])
                    }
                  }
                  .width(44)
                  .height(44)
                  .borderRadius(22)
                  .border({
                    width: this.themeColorId === option.id ? 2 : 0,
                    color: this.brandTextColor
                  })
                  .align(Alignment.Center)
                  Text(option.name)
                    .fontSize(AppTheme.FONT_CAPTION)
                    .fontWeight(this.themeColorId === option.id ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(this.themeColorId === option.id ? this.brandTextColor : AppTheme.TEXT_PRIMARY)
                    .maxLines(1)
                  Text(option.detail)
                    .fontSize(AppTheme.FONT_TINY)
                    .fontColor(AppTheme.TEXT_SECONDARY)
                    .maxLines(1)
                }
                .layoutWeight(1)
                .padding({ top: 12, bottom: 12 })
                .backgroundColor(this.themeColorId === option.id
                  ? ThemeColor.alpha(this.brandColor, 0.08) : Color.Transparent)
                .borderRadius(AppTheme.ROW_RADIUS)
                .onClick(() => this.selectThemeColor(option.id))
              }, (option: ThemeColorOption) => option.id)
            }
            .width('100%')
            Text('用于按钮、选中态和课程高亮。')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .width('100%')
          }
          .width('100%')
          .padding(AppTheme.CARD_PADDING)
          .backgroundColor(AppTheme.CARD_BG)
          .borderRadius(AppTheme.CARD_RADIUS)

          this.sectionLabel('光感与握姿')
          Column() {
            AppearanceToggleRow({
              icon: $r('sys.symbol.wand_and_stars'),
              title: '沉浸光感',
              detail: this.immersiveDetail(),
              isOn: this.immersiveEnabled,
              isAvailable: this.immersiveSupported,
              onToggle: (value: boolean) => {
                AppearanceSettings.setImmersive(this.context(), value);
              }
            })
            if (this.immersiveSupported && this.immersiveEnabled) {
              Divider().color(AppTheme.DIVIDER).margin({ left: 16, right: 16 })
              Column({ space: 8 }) {
                Text('光感强度')
                  .fontSize(AppTheme.FONT_BODY)
                  .fontColor(AppTheme.TEXT_PRIMARY)
                AppearanceSegment({
                  forLevel: true,
                  selectedIndex: this.materialLevelIndex(),
                  brandColor: this.brandColor,
                  onBrandColor: this.onBrandColor,
                  onSelect: (index: number) => {
                    if (index >= 0 && index < MATERIAL_LEVELS.length) {
                      AppearanceSettings.setMaterialLevel(this.context(), MATERIAL_LEVELS[index]);
                    }
                  }
                })
                Text('跟随系统会按设备性能自动选择。')
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(AppTheme.TEXT_SECONDARY)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 16, right: 16, top: 12, bottom: 14 })
            }
            Divider().color(AppTheme.DIVIDER).margin({ left: 16, right: 16 })
            AppearanceToggleRow({
              icon: $r('sys.symbol.phone_and_hand'),
              title: '智感握姿',
              detail: '底栏和日历加号随握姿换边',
              isOn: this.handednessEnabled,
              onToggle: (value: boolean) => {
                AppearanceSettings.setHandedness(this.context(), value);
              }
            })
          }
          .width('100%')
          .backgroundColor(AppTheme.CARD_BG)
          .borderRadius(AppTheme.CARD_RADIUS)
          .clip(true)

          Text('外观设置会立即应用并保存。')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 4 })
        }
        .width('100%')
        .padding({
          left: AppTheme.PAGE_PADDING,
          right: AppTheme.PAGE_PADDING,
          top: AppTheme.TALL_PAGE_TOP_INSET + 24,
          bottom: AppTheme.CONTENT_BOTTOM_INSET
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)
    }
    .titleBar(immersiveTitleBar('外观'))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .backgroundColor(AppTheme.BG)
  }
}
