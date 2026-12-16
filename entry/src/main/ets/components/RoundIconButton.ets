import { ImmersiveMaterial } from '../common/ImmersiveMaterial';
import { AppTheme } from '../common/Theme';

const FLOATING_SHADOW: ShadowOptions = {
  radius: 18,
  color: '#24000000',
  offsetY: 6
};

@Component
export struct RoundIconButton {
  @Consume('brandColor') brandColor: string = '#0A59F7';
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @StorageProp('immersiveEnabled') immersiveEnabled: boolean = true;
  @Prop icon: Resource = $r('sys.symbol.chevron_left');
  @Prop label: string = '';
  @Prop isEnabled: boolean = true;
  @Prop accent: boolean = false;
  @Prop floating: boolean = false;
  onTap: () => void = () => {};

  private buttonSize(): number {
    return this.floating ? 56 : 40;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(this.icon)
          .fontSize(this.floating ? 24 : 18)
          .fontColor([this.accent ? this.brandTextColor : AppTheme.TEXT_PRIMARY])
          .hitTestBehavior(HitTestMode.None)
      }
      .width(this.buttonSize())
      .height(this.buttonSize())
      .padding(0)
      .borderRadius(this.buttonSize() / 2)
      .buttonStyle(ButtonStyleMode.TEXTUAL)
      .systemMaterial(ImmersiveMaterial.control(this.immersiveEnabled, this.brandColor, this.floating))
      .accessibilityText(this.label)
      .onClick(() => {
        if (this.isEnabled) {
          this.onTap();
        }
      })
    }
    .width(this.buttonSize())
    .height(this.buttonSize())
    .borderRadius(this.buttonSize() / 2)
    .backgroundColor(this.floating ? AppTheme.FAB_BG : AppTheme.CARD_BG)
    .border({
      width: this.floating ? 0.5 : 0,
      color: '#80FFFFFF'
    })
    .shadow(this.floating ? FLOATING_SHADOW : undefined)
    .enabled(this.isEnabled)
    .clip(false)
  }
}
