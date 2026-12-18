import { uiMaterial } from '@kit.ArkUI';
import { ImmersiveMaterial } from '../common/ImmersiveMaterial';
import { AppTheme } from '../common/Theme';

/** 分段胶囊与筛选胶囊共用：40vp 触摸区 + 上下 3vp 内边距 = 46vp 胶囊。 */
const SEGMENT_PADDING: number = 3;
const SEGMENT_TOUCH: number = 40;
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
export struct ErkeCapsuleSurface {
  @BuilderParam content: () => void = this.emptyContent;
  @Prop @Watch('refreshMaterial') brandColor: string = '#0A59F7';
  @Prop capsuleHeight: number = SEGMENT_HEIGHT;
  @Prop capsuleRadius: number = SEGMENT_RADIUS;
  @Prop fullWidth: boolean = false;
  @Prop weight: number = 0;
  @Prop floating: boolean = false;
  @StorageProp('immersiveEnabled') @Watch('refreshMaterial') immersiveEnabled: boolean = true;
  @State private materialReady: boolean = false;
  private material: uiMaterial.Material | undefined = undefined;

  @Builder
  emptyContent() {
  }

  aboutToAppear(): void {
    this.refreshMaterial();
  }

  refreshMaterial(): void {
    this.material = ImmersiveMaterial.control(this.immersiveEnabled, this.brandColor, this.floating);
    this.materialReady = this.material !== undefined;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.materialReady) {
        // 透明 Toggle 仅承载系统材质，不拦截触控，也不进入无障碍焦点。
        Toggle({ type: ToggleType.Button, isOn: false })
          .width('100%')
          .height('100%')
          .borderRadius(this.capsuleRadius)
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
    .width(this.fullWidth ? '100%' : undefined)
    .height(this.capsuleHeight)
    .layoutWeight(this.weight)
    .borderRadius(this.capsuleRadius)
    .backgroundColor(this.materialReady ? Color.Transparent : AppTheme.CARD_BG)
    .border({
      width: !this.materialReady && this.floating ? FALLBACK_BORDER_WIDTH : 0,
      color: FALLBACK_BORDER
    })
    .shadow(!this.materialReady && this.floating ? FALLBACK_SHADOW : undefined)
    .clip(false)
  }
}

@Component
export struct ErkeSegmentedControl {
  @Prop selectedIndex: number = 0;
  @Prop labels: string[] = [];
  @Prop brandColor: string = '#0A59F7';
  @Prop onBrandColor: string = '#FFFFFF';
  onSelect: (index: number) => void = () => {};
  @State private trackWidth: number = 0;

  private segmentCount(): number {
    return this.labels.length > 0 ? this.labels.length : 1;
  }

  private segmentWidth(): number {
    const inner: number = this.trackWidth - SEGMENT_PADDING * 2;
    if (inner <= 0) {
      return 0;
    }
    return inner / this.segmentCount();
  }

  private selectedOffset(): number {
    return SEGMENT_PADDING + this.selectedIndex * this.segmentWidth();
  }

  build() {
    ErkeCapsuleSurface({
      brandColor: this.brandColor,
      capsuleHeight: SEGMENT_HEIGHT,
      capsuleRadius: SEGMENT_RADIUS,
      fullWidth: true,
      floating: true
    }) {
      Stack({ alignContent: Alignment.Start }) {
        if (this.segmentWidth() > 0) {
          // 选中滑块始终存在，只对 offset 做 220ms 补间，避免牵动下方内容。
          Row()
            .width(this.segmentWidth())
            .height(SEGMENT_TOUCH)
            .borderRadius(SEGMENT_TOUCH / 2)
            .backgroundColor(this.brandColor)
            .offset({ x: this.selectedOffset() })
            .animation({ duration: 220, curve: Curve.EaseOut })
        }

        Row() {
          ForEach(this.labels, (label: string, index: number) => {
            Button({ type: ButtonType.Normal }) {
              Text(label)
                .fontSize(LABEL_SIZE)
                .fontWeight(this.selectedIndex === index ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.selectedIndex === index ? this.onBrandColor : AppTheme.TEXT_PRIMARY)
                .maxLines(1)
                .hitTestBehavior(HitTestMode.None)
            }
            .layoutWeight(1)
            .height(SEGMENT_TOUCH)
            .padding(0)
            .borderRadius(SEGMENT_TOUCH / 2)
            .backgroundColor(Color.Transparent)
            .accessibilityText(label)
            .accessibilitySelected(this.selectedIndex === index)
            .onClick(() => {
              this.onSelect(index);
            })
          }, (label: string, index: number) => `${index}-${label}`)
        }
        .width('100%')
        .padding(SEGMENT_PADDING)
      }
      .width('100%')
      .height('100%')
      .onAreaChange((oldValue: Area, newValue: Area) => {
        const width: number = Number(newValue.width);
        if (width > 0 && Math.abs(width - this.trackWidth) > 0.5) {
          this.trackWidth = width;
        }
      })
    }
  }
}
