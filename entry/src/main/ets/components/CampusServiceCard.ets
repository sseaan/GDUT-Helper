import { AppTheme } from '../common/Theme';

/**
 * 带右上角指标的校园服务入口卡片。
 *
 * 必须是独立组件而不是多参数 `@Builder`：`@Builder` 按值传递，
 * 异步读取到的指标变化不会触发刷新；`@Prop` 才会随父组件状态更新。
 */
@Component
export struct CampusServiceCard {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Prop icon: Resource = $r('sys.symbol.doc_plaintext');
  @Prop title: ResourceStr = '';
  @Prop desc: ResourceStr = '';
  @Prop metric: string = '--';
  @Prop metricLabel: string = '';
  onOpen: () => void = () => {};

  private metricText(): string {
    const value: string = typeof this.metric === 'string' ? this.metric.trim() : '';
    return value.length > 0 ? value : '--';
  }

  private metricAccessibility(): string {
    const value: string = this.metricText();
    if (this.metricLabel.length === 0) {
      return value === '--' ? '暂无数据' : value;
    }
    return value === '--'
      ? `${this.metricLabel}暂无数据`
      : `${this.metricLabel} ${value}`;
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 4 }) {
        SymbolGlyph(this.icon)
          .fontSize(26)
          .fontColor([this.brandTextColor])
          .accessibilityLevel('no')
        Column({ space: 1 }) {
          Text(this.metricText())
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .lineHeight(14)
            .fontColor(this.metricText() === '--' ? AppTheme.TEXT_TERTIARY : this.brandTextColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .accessibilityLevel('no')
          if (this.metricLabel.length > 0) {
            Text(this.metricLabel)
              .fontSize(9)
              .lineHeight(10)
              .fontColor(AppTheme.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .accessibilityLevel('no')
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.End)
        .accessibilityText(this.metricAccessibility())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.title)
        .fontSize(AppTheme.FONT_TITLE)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.TEXT_PRIMARY)
        .maxLines(1)
      Text(this.desc)
        .fontSize(AppTheme.FONT_TINY)
        .fontColor(AppTheme.TEXT_SECONDARY)
        .maxLines(2)
        .lineHeight(15)
    }
    .width('100%')
    .height(118)
    .padding(14)
    .backgroundColor(AppTheme.CARD_BG)
    .borderRadius(AppTheme.CARD_RADIUS)
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Center)
    .onClick(() => this.onOpen())
  }
}
