import { uiMaterial } from '@kit.ArkUI';
import { hdsMaterial } from '@kit.UIDesignKit';
import { ThemeColor } from './ThemeColor';
import { AppearanceSettings } from '../state/AppearanceSettings';

/** HDS 导航和 ArkUI 控件共用外观设置，各自检查系统材质能力。 */
export class ImmersiveMaterial {
  static supported(): boolean {
    try {
      const types: hdsMaterial.MaterialType[] = hdsMaterial.getSystemMaterialTypes();
      for (let i = 0; i < types.length; i++) {
        if (types[i] === hdsMaterial.MaterialType.IMMERSIVE) {
          return true;
        }
      }
      return false;
    } catch (error) {
      return false;
    }
  }

  static control(enabled: boolean, accent: string, floating: boolean = false): uiMaterial.Material | undefined {
    if (!enabled || !ImmersiveMaterial.supported()) {
      return undefined;
    }
    try {
      if (uiMaterial.getMaterialInfo().state === uiMaterial.MaterialState.DISABLE) {
        return undefined;
      }
      if (uiMaterial.isImmersiveMaterialSupported()) {
        return new uiMaterial.ImmersiveMaterial({
          style: uiMaterial.ImmersiveStyle.REGULAR,
          interactive: true,
          applyShadow: floating,
          lightEffect: { color: ThemeColor.alpha(accent, 0.28) }
        });
      }
    } catch (error) {
      // 保留原生控件的普通底色。
    }
    return undefined;
  }

  static type(enabled: boolean = AppearanceSettings.immersiveEnabled()): hdsMaterial.MaterialType {
    return enabled && ImmersiveMaterial.supported()
      ? hdsMaterial.MaterialType.IMMERSIVE
      : hdsMaterial.MaterialType.ADAPTIVE;
  }

  static level(value: number = AppearanceSettings.materialLevel()): hdsMaterial.MaterialLevel {
    if (!ImmersiveMaterial.supported()) {
      return hdsMaterial.MaterialLevel.SMOOTH;
    }
    if (value === 0) {
      return hdsMaterial.MaterialLevel.EXQUISITE;
    }
    if (value === 1) {
      return hdsMaterial.MaterialLevel.GENTLE;
    }
    if (value === 2) {
      return hdsMaterial.MaterialLevel.SMOOTH;
    }
    return hdsMaterial.MaterialLevel.ADAPTIVE;
  }

}
