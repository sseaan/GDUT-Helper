import { uiMaterial } from '@kit.ArkUI';
import { ImmersiveMaterial } from '../common/ImmersiveMaterial';
import { AppTheme } from '../common/Theme';

/** 月/周分段控件：40vp 触摸区 + 上下 3vp 内边距 = 86×46vp 胶囊。 */
const SEGMENT_PADDING: number = 3;
const SEGMENT_TOUCH: number = 40;
const SEGMENT_WIDTH: number = SEGMENT_TOUCH * 2 + SEGMENT_PADDING * 2;
const SEGMENT_HEIGHT: number = SEGMENT_TOUCH + SEGMENT_PADDING * 2;
const SEGMENT_RADIUS: number = SEGMENT_HEIGHT / 2;
const LABEL_SIZE: number = 14;
const FALLBACK_BORDER_WIDTH: number = 0.5;
const FALLBACK_BORDER: string = '#66FFFFFF';
const FALLBACK_SHADOW: ShadowOptions = {
  radius: 18,
  color: '#24000000',
  offsetY: 6
};

@Component
struct CalendarControlSurface {
  @BuilderParam content: () => void;
  @Prop controlWidth: number = SEGMENT_HEIGHT;
  @Prop @Watch('refreshMaterial') brandColor: string = '#0A59F7';
  @StorageProp('immersiveEnabled') @Watch('refreshMaterial') immersiveEnabled: boolean = true;
  @State private materialReady: boolean = false;
  private material: uiMaterial.Material | undefined = undefined;

  aboutToAppear(): void {
    this.refreshMaterial();
  }

  refreshMaterial(): void {
    this.material = ImmersiveMaterial.control(this.immersiveEnabled, this.brandColor, true);
    this.materialReady = this.material !== undefined;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.materialReady) {
        // 透明 Toggle 仅承载系统材质，不拦截触控，也不进入无障碍焦点。
        Toggle({ type: ToggleType.Button, isOn: false })
          .width('100%')
          .height('100%')
          .borderRadius(SEGMENT_RADIUS)
          .clip(true)
          .backgroundColor(Color.Transparent)
          .selectedColor(Color.Transparent)
          .systemMaterial(this.material)
          .hitTestBehavior(HitTestMode.None)
          .focusable(false)
          .accessibilityLevel('no')
      }

      this.content()
    }
    .width(this.controlWidth)
    .height(SEGMENT_HEIGHT)
    .borderRadius(SEGMENT_RADIUS)
    .backgroundColor(this.materialReady ? Color.Transparent : AppTheme.CARD_BG)
    .border({
      width: this.materialReady ? 0 : FALLBACK_BORDER_WIDTH,
      color: FALLBACK_BORDER
    })
    .shadow(this.materialReady ? undefined : FALLBACK_SHADOW)
    .clip(false)
  }
}

@Component
export struct CalendarTodayButton {
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  onTap: () => void = () => {};

  build() {
    CalendarControlSurface({ brandColor: this.brandColor }) {
      Button({ type: ButtonType.Circle }) {
        Text('今')
          .fontSize(LABEL_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.brandTextColor)
          .maxLines(1)
          .hitTestBehavior(HitTestMode.None)
      }
      .width(SEGMENT_HEIGHT)
      .height(SEGMENT_HEIGHT)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .accessibilityText('回到今天')
      .onClick(() => {
        this.onTap();
      })
    }
  }
}

@Component
export struct CalendarViewCapsule {
  @Prop selectedIndex: number = 0;
  @Prop brandColor: string = '#0A59F7';
  @Prop onBrandColor: string = '#FFFFFF';
  onSelect: (index: number) => void = () => {};

  private selectedOffset(): number {
    return SEGMENT_PADDING + (this.selectedIndex === 1 ? 1 : 0) * SEGMENT_TOUCH;
  }

  @Builder
  segmentButton(index: number, label: Resource, accessibilityLabel: string) {
    Button({ type: ButtonType.Circle }) {
      Text(label)
        .fontSize(LABEL_SIZE)
        .fontWeight(this.selectedIndex === index ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.selectedIndex === index ? this.onBrandColor : AppTheme.TEXT_SECONDARY)
        .maxLines(1)
        .hitTestBehavior(HitTestMode.None)
    }
    .width(SEGMENT_TOUCH)
    .height(SEGMENT_TOUCH)
    .padding(0)
    .borderRadius(SEGMENT_TOUCH / 2)
    .backgroundColor(Color.Transparent)
    .accessibilityText(accessibilityLabel)
    .accessibilitySelected(this.selectedIndex === index)
    .onClick(() => {
      this.onSelect(index);
    })
  }

  build() {
    CalendarControlSurface({ controlWidth: SEGMENT_WIDTH, brandColor: this.brandColor }) {
      Stack({ alignContent: Alignment.Start }) {
        // 选中滑块始终存在，只对 offset 做 220ms 补间，避免牵动下方内容。
        Row()
          .width(SEGMENT_TOUCH)
          .height(SEGMENT_TOUCH)
          .borderRadius(SEGMENT_TOUCH / 2)
          .backgroundColor(this.brandColor)
          .offset({ x: this.selectedOffset() })
          .animation({ duration: 220, curve: Curve.EaseOut })

        Row() {
          this.segmentButton(0, $r('app.string.calendar_month'), '月视图')
          this.segmentButton(1, $r('app.string.calendar_week'), '周视图')
        }
        .padding(SEGMENT_PADDING)
      }
      .width('100%')
      .height('100%')
    }
  }
}
