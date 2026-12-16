import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppTheme } from '../../common/Theme';
import { immersiveTitleBar } from '../../common/TitleBarOptions';
import { DotSyncService, DotSyncSettings } from '../../services/dot/DotSyncService';

/**
 * 外部推送设置。
 *
 * 只把当前学期的本地课表/考试（含调停课）上传到用户自建服务（公网必须 HTTPS；
 * 本机或局域网私有地址可使用 HTTP，界面会提示明文风险），
 * 不新增教务登录；令牌只保存在系统安全存储，页面不回显已保存的令牌。
 */
@Component
export struct DotSyncPage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';

  @State pushEnabled: boolean = false;
  @State savedEnabled: boolean = false;
  @State baseUrl: string = '';
  @State savedBaseUrl: string = '';
  @State token: string = '';
  @State hasToken: boolean = false;
  @State lastSuccess: number = 0;
  @State lastError: string = '';
  @State busy: boolean = false;
  @State status: string = '';
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (failure) {
      // Toast is optional.
    }
  }

  private errorText(failure: Object, fallback: string): string {
    if (failure instanceof Error && failure.message.length > 0) {
      return failure.message;
    }
    return fallback;
  }

  private normalizeUrl(value: string): string {
    let normalized: string = value.trim();
    while (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  private usesCleartextHttp(): boolean {
    return this.baseUrl.trim().toLowerCase().startsWith('http://');
  }

  private hasChanges(): boolean {
    return this.token.length > 0 ||
      this.normalizeUrl(this.baseUrl) !== this.normalizeUrl(this.savedBaseUrl);
  }

  private applySettings(settings: DotSyncSettings): void {
    this.pushEnabled = settings.enabled;
    this.savedEnabled = settings.enabled;
    this.baseUrl = settings.baseUrl;
    this.savedBaseUrl = settings.baseUrl;
    this.hasToken = settings.hasToken;
    this.lastSuccess = settings.lastSuccess;
    this.lastError = settings.lastError;
  }

  private async load(): Promise<void> {
    try {
      const settings: DotSyncSettings = await DotSyncService.load(this.context());
      this.applySettings(settings);
    } catch (failure) {
      this.error = this.errorText(failure as Object, '读取推送设置失败');
    }
  }

  private async reload(): Promise<void> {
    try {
      const settings: DotSyncSettings = await DotSyncService.load(this.context());
      this.applySettings(settings);
    } catch (failure) {
      // Keep the last known state when reloading fails.
    }
  }

  private primaryLabel(): string {
    if (this.busy) {
      return '处理中…';
    }
    if (!this.savedEnabled) {
      return '开启并立即上传';
    }
    if (this.hasChanges()) {
      return '保存并立即上传';
    }
    return '立即重传';
  }

  private async submit(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.error = '';
    this.status = '';
    if (this.savedEnabled && !this.hasChanges()) {
      await this.pushNow();
      return;
    }
    await this.saveAndPush();
  }

  private async saveAndPush(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.error = '';
    this.status = '';
    this.busy = true;
    try {
      await DotSyncService.save(this.context(), true, this.baseUrl.trim(), this.token);
      this.token = '';
      await this.reload();
      try {
        await DotSyncService.push(this.context());
        await this.reload();
        this.status = '当前学期的课程与考试已上传';
        this.toast('已上传到外部推送服务');
      } catch (failure) {
        this.error = this.errorText(failure as Object, '上传失败，请稍后重试');
        await this.reload();
      }
    } catch (failure) {
      this.error = this.errorText(failure as Object, '保存推送设置失败');
      if (!this.savedEnabled) {
        this.pushEnabled = false;
      }
    } finally {
      this.busy = false;
    }
  }

  private async pushNow(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.error = '';
    this.status = '';
    if (!this.pushEnabled) {
      this.error = '请先开启外部推送';
      return;
    }
    this.busy = true;
    try {
      await DotSyncService.push(this.context());
      await this.reload();
      this.status = '已重新上传当前学期的课程与考试';
      this.toast('已重新上传到外部推送服务');
    } catch (failure) {
      this.error = this.errorText(failure as Object, '上传失败，请稍后重试');
      await this.reload();
    } finally {
      this.busy = false;
    }
  }

  private async disable(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.pushEnabled = false;
    this.error = '';
    this.status = '';
    this.busy = true;
    try {
      const url: string = this.savedBaseUrl.length > 0 ? this.savedBaseUrl : this.baseUrl.trim();
      await DotSyncService.save(this.context(), false, url, '');
      await this.reload();
      this.status = '已关闭本机自动上传';
      this.toast('已关闭外部推送');
    } catch (failure) {
      this.pushEnabled = this.savedEnabled;
      this.error = this.errorText(failure as Object, '关闭失败，请重试');
    } finally {
      this.busy = false;
    }
  }

  private confirmClear(): void {
    if (this.busy) {
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '清除推送配置',
      message: '将删除本机服务地址、上传令牌和上传记录；自建服务仍会继续按已有学期表推送。确定继续？',
      autoCancel: true,
      buttons: [
        { value: '取消', action: () => {} },
        {
          value: '清除',
          action: () => {
            this.clearConfig();
          }
        }
      ]
    });
  }

  private async clearConfig(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.error = '';
    this.status = '';
    try {
      await DotSyncService.clear(this.context());
      this.pushEnabled = false;
      this.savedEnabled = false;
      this.baseUrl = '';
      this.savedBaseUrl = '';
      this.token = '';
      this.hasToken = false;
      this.lastSuccess = 0;
      this.lastError = '';
      this.status = '已清除本机配置和上传令牌';
      this.toast('已清除外部推送配置');
    } catch (failure) {
      this.error = this.errorText(failure as Object, '清除配置失败，请重试');
    } finally {
      this.busy = false;
    }
  }

  private timeLabel(): string {
    if (this.lastSuccess <= 0) {
      return '尚未成功上传';
    }
    const date: Date = new Date(this.lastSuccess);
    const pad = (value: number): string => `${value}`.padStart(2, '0');
    return `上次成功上传 ${date.getMonth() + 1}/${date.getDate()} ` +
      `${pad(date.getHours())}:${pad(date.getMinutes())}`;
  }

  private tokenHint(): string {
    if (this.hasToken) {
      return '已保存令牌不回显；同地址留空保留。';
    }
    return '至少 16 位可见 ASCII，不含空白；仅保存在系统安全存储。';
  }

  @Builder
  fieldLabel(text: string) {
    Text(text)
      .fontSize(AppTheme.FONT_TINY)
      .fontColor(AppTheme.TEXT_TERTIARY)
      .width('100%')
  }

  build() {
    HdsNavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          Text('将当前学期的课程、考试和时间地点（含调停课）上传到自建服务；' +
            '不新增教务登录，失败不影响原流程。')
            .fontSize(AppTheme.FONT_CAPTION)
            .fontColor(AppTheme.TEXT_SECONDARY)
            .width('100%')
            .lineHeight(19)

          if (this.error.length > 0 && this.error !== this.lastError) {
            Text(this.error)
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor('#C7362B')
              .width('100%')
              .padding(12)
              .backgroundColor('#FFF0EE')
              .borderRadius(14)
          }
          if (this.status.length > 0) {
            Text(this.status)
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor('#2F6B4F')
              .width('100%')
              .padding(12)
              .backgroundColor('#DFF0E4')
              .borderRadius(14)
          }

          Column({ space: 10 }) {
            this.fieldLabel('自建服务根地址')
            TextInput({ text: this.baseUrl, placeholder: 'https://dot.example.com' })
              .height(44)
              .fontSize(AppTheme.FONT_BODY)
              .backgroundColor(AppTheme.BG)
              .borderRadius(12)
              .onChange((value: string) => {
                this.baseUrl = value;
              })
            Text('公网需使用 HTTPS。本机或内网可填 HTTP 地址，如 http://10.144.144.5:8787。')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .width('100%')
              .lineHeight(16)
            if (this.usesCleartextHttp()) {
              Text('HTTP 会明文传输令牌和课表，请仅在可信网络中使用。')
                .fontSize(AppTheme.FONT_TINY)
                .fontColor('#C7362B')
                .width('100%')
                .lineHeight(16)
            }

            Divider().color(AppTheme.DIVIDER).opacity(0.5)

            this.fieldLabel('上传令牌')
            TextInput({
              text: this.token,
              placeholder: this.hasToken ? '已保存，留空保持不变' : '至少 16 位可见 ASCII，无空白'
            })
              .type(InputType.Password)
              .height(44)
              .fontSize(AppTheme.FONT_BODY)
              .backgroundColor(AppTheme.BG)
              .borderRadius(12)
              .onChange((value: string) => {
                this.token = value;
              })
            Text(this.tokenHint())
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .width('100%')
              .lineHeight(16)
          }
          .width('100%')
          .padding(AppTheme.CARD_PADDING)
          .backgroundColor($r('app.color.profile_card_bg'))
          .borderRadius(18)
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
          .border({ width: 0.5, color: '#66FFFFFF' })
          .alignItems(HorizontalAlign.Start)

          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(19)
              .fontColor([AppTheme.TEXT_SECONDARY])
            Column({ space: 2 }) {
              Text('启用外部推送')
                .fontSize(AppTheme.FONT_BODY)
                .fontColor(AppTheme.TEXT_PRIMARY)
              Text('课表同步、编辑或切换学期后自动上传；默认关闭')
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_TERTIARY)
                .maxLines(2)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.pushEnabled })
              .selectedColor(this.brandTextColor)
              .enabled(!this.busy)
              .onChange((value: boolean) => {
                if (value) {
                  this.pushEnabled = true;
                  this.saveAndPush();
                } else {
                  this.pushEnabled = false;
                  this.disable();
                }
              })
          }
          .width('100%')
          .height(66)
          .padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.profile_card_bg'))
          .borderRadius(18)
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
          .border({ width: 0.5, color: '#66FFFFFF' })

          Button(this.primaryLabel())
            .width('100%')
            .height(44)
            .fontSize(AppTheme.FONT_BODY)
            .backgroundColor(this.brandColor)
            .fontColor(this.onBrandColor)
            .enabled(!this.busy)
            .onClick(() => this.submit())

          Column({ space: 6 }) {
            Row() {
              Text(this.timeLabel())
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_SECONDARY)
                .layoutWeight(1)
              Text('清除配置')
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor('#C7362B')
                .onClick(() => this.confirmClear())
            }
            .width('100%')

            if (this.lastError.length > 0) {
              Text(`上次上传失败：${this.lastError}`)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor('#C7362B')
                .width('100%')
                .lineHeight(18)
            }
            Text('关闭或清除配置只影响本机，自建服务仍会按已有学期表继续推送。')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .width('100%')
              .lineHeight(16)
              .padding({ top: 2 })
          }
          .width('100%')
          .padding(AppTheme.CARD_PADDING)
          .backgroundColor($r('app.color.profile_card_bg'))
          .borderRadius(18)
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
          .border({ width: 0.5, color: '#66FFFFFF' })
          .alignItems(HorizontalAlign.Start)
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
      .scrollBar(BarState.Off)
    }
    .titleBar(immersiveTitleBar('外部推送'))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .backgroundColor(AppTheme.BG)
  }
}
