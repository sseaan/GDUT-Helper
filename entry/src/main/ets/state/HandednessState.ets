import { motion } from '@kit.MultimodalAwarenessKit';

/**
 * 跟随系统握姿/操作手：当前有效的单手握持优先，操作手作为兜底，
 * 未知、禁用或设备不支持时恢复默认右侧。
 */
export class HandednessState {
  private listener: (left: boolean) => void;
  private active: boolean = false;
  private disposed: boolean = false;
  private leftHanded: boolean = false;
  private generation: number = 0;
  private operatingStatus: motion.OperatingHandStatus = motion.OperatingHandStatus.UNKNOWN_STATUS;
  private holdingStatus: motion.HoldingHandStatus = motion.HoldingHandStatus.UNKNOWN_STATUS;
  private operatingCallback: ((status: motion.OperatingHandStatus) => void) | null = null;
  private holdingCallback: ((status: motion.HoldingHandStatus) => void) | null = null;

  constructor(listener: (left: boolean) => void) {
    this.listener = listener;
  }

  /** 仅在开关开启且页面可见时订阅；关闭时立即注销并恢复默认右侧。 */
  setActive(active: boolean): void {
    if (this.disposed || active === this.active) {
      return;
    }
    if (active) {
      this.active = true;
      this.generation += 1;
      this.clearStatus();
      // 最近操作手只做初始化，且先于订阅读取，避免旧值覆盖新事件。
      this.readRecent();
      this.subscribe();
      this.updateSide();
      return;
    }
    this.active = false;
    this.generation += 1;
    this.unsubscribe();
    this.clearStatus();
    this.publish(false);
  }

  dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.active = false;
    this.generation += 1;
    this.unsubscribe();
    this.clearStatus();
    this.leftHanded = false;
  }

  private clearStatus(): void {
    this.operatingStatus = motion.OperatingHandStatus.UNKNOWN_STATUS;
    this.holdingStatus = motion.HoldingHandStatus.UNKNOWN_STATUS;
  }

  private subscribe(): void {
    const generation: number = this.generation;
    if (this.operatingCallback === null) {
      const operating = (status: motion.OperatingHandStatus): void => {
        if (!this.active || this.disposed || generation !== this.generation) {
          return;
        }
        this.operatingStatus = status;
        this.updateSide();
      };
      this.operatingCallback = operating;
      try {
        motion.on('operatingHandChanged', operating);
      } catch (error) {
        this.operatingCallback = null;
      }
    }
    if (this.holdingCallback === null) {
      const holding = (status: motion.HoldingHandStatus): void => {
        if (!this.active || this.disposed || generation !== this.generation) {
          return;
        }
        this.holdingStatus = status;
        this.updateSide();
      };
      this.holdingCallback = holding;
      try {
        motion.on('holdingHandChanged', holding);
      } catch (error) {
        this.holdingCallback = null;
      }
    }
  }

  private readRecent(): void {
    try {
      this.operatingStatus = motion.getRecentOperatingHandStatus();
    } catch (error) {
      // 不支持或权限受限时保留默认/握姿兜底。
    }
  }

  private unsubscribe(): void {
    const operating: ((status: motion.OperatingHandStatus) => void) | null = this.operatingCallback;
    this.operatingCallback = null;
    if (operating !== null) {
      try {
        motion.off('operatingHandChanged', operating);
      } catch (error) {
        // 注销失败时由 generation 拦截迟到回调。
      }
    }
    const holding: ((status: motion.HoldingHandStatus) => void) | null = this.holdingCallback;
    this.holdingCallback = null;
    if (holding !== null) {
      try {
        motion.off('holdingHandChanged', holding);
      } catch (error) {
        // 注销失败时由 generation 拦截迟到回调。
      }
    }
  }

  private updateSide(): void {
    if (this.holdingStatus === motion.HoldingHandStatus.LEFT_HAND_HELD) {
      this.publish(true);
      return;
    }
    if (this.holdingStatus === motion.HoldingHandStatus.RIGHT_HAND_HELD) {
      this.publish(false);
      return;
    }
    if (this.operatingStatus === motion.OperatingHandStatus.LEFT_HAND_OPERATED) {
      this.publish(true);
      return;
    }
    this.publish(false);
  }

  private publish(left: boolean): void {
    if (this.leftHanded === left) {
      return;
    }
    this.leftHanded = left;
    this.listener(left);
  }
}
