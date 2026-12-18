import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { AppTheme } from '../../common/Theme';
import { immersiveTitleBar } from '../../common/TitleBarOptions';
import { formatWeeks, weekdayLabel } from '../../domain/model/TimetableModels';
import {
  ShiftImportConflict,
  ShiftImportPreview,
  ShiftImportRow
} from '../../services/workstudy/ShiftImportLogic';
import { ShiftImportService } from '../../services/workstudy/ShiftImportService';

/**
 * 排班导入：支持从剪贴板或输入框粘贴 CSV/TSV。
 *
 * 预览阶段按当前学期校验并展示冲突；确认阶段在单一事务内复核当前学期后
 * 新增 shift: 前缀的手动课程，不修改或覆盖已有课程，失败整批回滚。
 */
@Component
export struct ShiftImportPage {
  @Consume('brandTextColor') brandTextColor: string = '#0A59F7';
  @Consume('onBrandColor') onBrandColor: string = '#FFFFFF';
  @Consume('brandColor') brandColor: string = '#0A59F7';

  onDone: () => void = () => {};

  @State inputText: string = '';
  @State preview: ShiftImportPreview | null = null;
  @State busy: boolean = false;
  @State readingFile: boolean = false;
  @State importing: boolean = false;
  @State error: string = '';
  @State status: string = '';
  @State personFilter: string = '';
  @State jobTitle: string = '';
  @State pickedFileName: string = '';

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (error) {
      // Toast is optional.
    }
  }

  private resetResult(): void {
    this.preview = null;
    this.error = '';
    this.status = '';
  }

  private async readClipboard(): Promise<void> {
    if (this.busy || this.importing) {
      return;
    }
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text: string = data.getPrimaryText();
      if (text.trim().length === 0) {
        this.toast('剪贴板没有文本');
        return;
      }
      this.inputText = text;
      this.resetResult();
      this.toast('已读取剪贴板文本');
    } catch (error) {
      this.toast('读取剪贴板失败，请长按输入框手动粘贴');
    }
  }

  private applyPreviewResult(result: ShiftImportPreview, sourceLabel: string): void {
    this.preview = result;
    if (result.errors.length > 0) {
      this.error = result.errors[0];
      this.status = '';
    } else if (result.conflicts.length > 0) {
      this.status = `${sourceLabel}发现 ${result.conflicts.length} 处冲突，请调整后再导入`;
    } else {
      this.status = `${sourceLabel}解析成功：共 ${result.rows.length} 条排班，确认后可导入`;
    }
  }

  /**
   * 真实系统文件选择：通过 picker.DocumentViewPicker 选择 .csv/.tsv/.xlsx，
   * 读取完成后仍调用 ShiftImportService.previewFile 生成同一事务预览。
   */
  private async pickFileAndPreview(): Promise<void> {
    if (this.busy || this.importing || this.readingFile) {
      return;
    }
    this.readingFile = true;
    this.error = '';
    this.status = '';
    try {
      const uri: string = await ShiftImportService.pickFile(this.context());
      this.pickedFileName = uri.substring(uri.lastIndexOf('/') + 1);
      this.preview = null;
      this.busy = true;
      const result: ShiftImportPreview = await ShiftImportService.previewFile(
        this.context(), uri, {
          personName: this.personFilter.trim(),
          jobTitle: this.jobTitle.trim()
        });
      this.applyPreviewResult(result, `文件 ${this.pickedFileName} `);
    } catch (error) {
      const message: string = error instanceof Error ? error.message : '读取文件失败';
      if (message.includes('未选择文件')) {
        this.status = '已取消选择文件';
      } else {
        this.preview = null;
        this.error = message;
        this.status = '';
        this.toast(message);
      }
    } finally {
      this.busy = false;
      this.readingFile = false;
    }
  }

  private async runPreview(): Promise<void> {
    if (this.busy || this.importing) {
      return;
    }
    if (this.inputText.trim().length === 0) {
      this.preview = null;
      this.status = '';
      this.error = '请粘贴或输入 CSV/TSV 排班内容';
      this.toast(this.error);
      return;
    }
    this.busy = true;
    this.preview = null;
    this.error = '';
    this.status = '';
    try {
      const result: ShiftImportPreview =
        await ShiftImportService.preview(this.context(), this.inputText);
      this.applyPreviewResult(result, '');
    } catch (error) {
      this.preview = null;
      this.error = error instanceof Error ? error.message : '解析预览失败';
    } finally {
      this.busy = false;
    }
  }

  private async confirmImport(): Promise<void> {
    const preview: ShiftImportPreview | null = this.preview;
    if (preview === null || this.busy || this.importing) {
      return;
    }
    if (!preview.canConfirm || preview.errors.length > 0 || preview.conflicts.length > 0) {
      this.toast('请先修正错误或冲突后再导入');
      return;
    }
    this.importing = true;
    this.error = '';
    try {
      const result = await ShiftImportService.confirm(this.context(), preview);
      const message: string = `已导入 ${result.importedCount} 条排班`;
      this.preview = null;
      this.status = message;
      this.toast(message);
      this.onDone();
    } catch (error) {
      this.preview = null;
      this.error = error instanceof Error ? error.message : '导入失败，已回滚';
      this.status = '';
      this.toast(this.error);
    } finally {
      this.importing = false;
    }
  }

  private rowSummary(row: ShiftImportRow): string {
    const parts: string[] = [
      `第 ${row.line} 行`,
      row.name,
      `${weekdayLabel(row.weekday)} 第 ${row.startPeriod}-${row.endPeriod} 节`,
      `周次 ${formatWeeks(row.weeks)}`
    ];
    if (row.room.length > 0) {
      parts.push(row.room);
    }
    if (row.teacher.length > 0) {
      parts.push(row.teacher);
    }
    return parts.join(' · ');
  }

  build() {
    HdsNavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 12 }) {
            Text('支持从系统文件选择器选择 CSV/TSV/XLSX，也可粘贴 CSV/TSV 文本。XLSX 当前按共享表头列表解析（单工作表），不支持多工作表、复杂合并矩阵。')
              .fontSize(AppTheme.FONT_CAPTION)
              .fontColor(AppTheme.TEXT_SECONDARY)
              .width('100%')
              .lineHeight(19)

            Text('表头需包含「课程名」「节次」，以及「星期」「周次」或「日期」（YYYY-MM-DD，也支持 Excel 序列日期/斜杠日期）。可选「地点」「教师」「姓名/人员」。文件导入可用岗位/文件名兜底课程名；含多个人员时请填写人员筛选。')
              .fontSize(AppTheme.FONT_TINY)
              .fontColor(AppTheme.TEXT_TERTIARY)
              .width('100%')
              .lineHeight(17)

            TextInput({ text: this.personFilter, placeholder: '人员筛选（可选，匹配姓名/人员列）' })
              .height(44)
              .fontSize(AppTheme.FONT_CAPTION)
              .backgroundColor($r('app.color.sheet_card_bg'))
              .borderRadius(12)
              .padding({ left: 12, right: 12 })
              .onChange((value: string) => {
                this.personFilter = value;
              })

            TextInput({ text: this.jobTitle, placeholder: '岗位/标题（可选，缺省用文件名或「勤工俭学」兜底）' })
              .height(44)
              .fontSize(AppTheme.FONT_CAPTION)
              .backgroundColor($r('app.color.sheet_card_bg'))
              .borderRadius(12)
              .padding({ left: 12, right: 12 })
              .onChange((value: string) => {
                this.jobTitle = value;
              })

            Button(this.readingFile ? '读取文件…' : '选择文件（CSV/TSV/XLSX）')
              .width('100%')
              .height(44)
              .fontSize(AppTheme.FONT_BODY)
              .backgroundColor(this.brandColor)
              .fontColor(this.onBrandColor)
              .enabled(!this.busy && !this.importing && !this.readingFile)
              .onClick(() => {
                this.pickFileAndPreview();
              })

            TextArea({
              text: this.inputText,
              placeholder: '例如：\n课程名\t星期\t节次\t周次\t地点\t教师\n图书馆助理\t周一\t1-2\t1-16\t图书馆 201\t张老师'
            })
              .height(220)
              .fontSize(AppTheme.FONT_CAPTION)
              .backgroundColor($r('app.color.sheet_card_bg'))
              .borderRadius(12)
              .padding(12)
              .onChange((value: string) => {
                this.inputText = value;
                this.resetResult();
              })

            Row({ space: 8 }) {
              PasteButton({
                icon: PasteIconStyle.LINES,
                text: PasteDescription.PASTE
              })
                .height(44)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(this.onBrandColor)
                .backgroundColor(this.brandColor)
                .onClick((event: ClickEvent, result: PasteButtonOnClickResult) => {
                  if (result === PasteButtonOnClickResult.SUCCESS) {
                    this.readClipboard();
                  } else {
                    this.toast('剪贴板授权失败，请长按输入框手动粘贴');
                  }
                })
              Button(this.busy ? '解析中…' : '解析并预览')
                .layoutWeight(1)
                .height(44)
                .fontSize(AppTheme.FONT_CAPTION)
                .backgroundColor(this.brandColor)
                .fontColor(this.onBrandColor)
                .enabled(!this.busy && !this.importing)
                .onClick(() => {
                  this.runPreview();
                })
              Button('清空')
                .height(44)
                .fontSize(AppTheme.FONT_CAPTION)
                .backgroundColor($r('app.color.sheet_card_bg'))
                .fontColor(AppTheme.TEXT_PRIMARY)
                .enabled(!this.busy && !this.importing)
                .onClick(() => {
                  this.inputText = '';
                  this.pickedFileName = '';
                  this.resetResult();
                })
            }
            .width('100%')

            if (this.error.length > 0) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
                  .fontSize(16)
                  .fontColor([$r('app.color.status_fail')])
                Text(this.error)
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor($r('app.color.status_fail'))
                  .layoutWeight(1)
                  .lineHeight(18)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            }

            if (this.status.length > 0) {
              Text(this.status)
                .fontSize(AppTheme.FONT_CAPTION)
                .fontColor(AppTheme.TEXT_SECONDARY)
                .width('100%')
                .lineHeight(18)
            }
          }
          .width('100%')
          .padding(AppTheme.CARD_PADDING)
          .backgroundColor($r('app.color.profile_card_bg'))
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
          .borderRadius(AppTheme.CARD_RADIUS)
          .border({ width: 0.5, color: '#66FFFFFF' })
          .alignItems(HorizontalAlign.Start)

          if (this.preview !== null) {
            Column({ space: 12 }) {
              Column({ space: 4 }) {
                Text(this.preview.semesterName.length > 0
                  ? `当前学期：${this.preview.semesterName} · 已有课程 ${this.preview.existingCourseCount} 门`
                  : `当前学期：未设置 · 已有课程 ${this.preview.existingCourseCount} 门`)
                  .fontSize(AppTheme.FONT_CAPTION)
                  .fontColor(AppTheme.TEXT_PRIMARY)
                  .width('100%')
                Text(`解析到 ${this.preview.rows.length} 条排班 · 冲突 ${this.preview.conflicts.length} 处 · 错误 ${this.preview.errors.length} 条`)
                  .fontSize(AppTheme.FONT_TINY)
                  .fontColor(AppTheme.TEXT_SECONDARY)
                  .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              if (this.preview.errors.length > 0) {
                Divider().color(AppTheme.DIVIDER).opacity(0.5)
                Column({ space: 4 }) {
                  Row({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
                      .fontSize(14)
                      .fontColor([$r('app.color.status_fail')])
                    Text('需要修正的错误')
                      .fontSize(AppTheme.FONT_CAPTION)
                      .fontColor($r('app.color.status_fail'))
                  }
                  .width('100%')
                  ForEach(this.preview.errors, (message: string) => {
                    Text(message)
                      .fontSize(AppTheme.FONT_TINY)
                      .fontColor($r('app.color.status_fail'))
                      .width('100%')
                      .lineHeight(16)
                  }, (message: string) => message)
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }

              if (this.preview.conflicts.length > 0) {
                Divider().color(AppTheme.DIVIDER).opacity(0.5)
                Column({ space: 4 }) {
                  Row({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
                      .fontSize(14)
                      .fontColor([$r('app.color.status_blocked')])
                    Text('排班冲突（存在冲突时不能导入）')
                      .fontSize(AppTheme.FONT_CAPTION)
                      .fontColor($r('app.color.status_blocked'))
                  }
                  .width('100%')
                  ForEach(this.preview.conflicts, (conflict: ShiftImportConflict) => {
                    Text(conflict.message)
                      .fontSize(AppTheme.FONT_TINY)
                      .fontColor($r('app.color.status_blocked'))
                      .width('100%')
                      .lineHeight(16)
                  }, (conflict: ShiftImportConflict) =>
                    `${conflict.kind}-${conflict.rowLine}-${conflict.otherRowLine}-${conflict.existingCourseId}-${conflict.weekday}-${conflict.startPeriod}-${conflict.endPeriod}`)
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }

              if (this.preview.rows.length > 0) {
                Divider().color(AppTheme.DIVIDER).opacity(0.5)
                Column({ space: 4 }) {
                  Text('待导入排班')
                    .fontSize(AppTheme.FONT_CAPTION)
                    .fontColor(AppTheme.TEXT_PRIMARY)
                    .width('100%')
                  ForEach(this.preview.rows, (row: ShiftImportRow) => {
                    Text(this.rowSummary(row))
                      .fontSize(AppTheme.FONT_TINY)
                      .fontColor(AppTheme.TEXT_SECONDARY)
                      .width('100%')
                      .lineHeight(16)
                  }, (row: ShiftImportRow) => `${row.line}-${row.name}-${row.weekday}-${row.startPeriod}-${row.endPeriod}`)
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
              }

              Divider().color(AppTheme.DIVIDER).opacity(0.5)

              Text('确认后将新增课程（ID 以 shift: 开头，来源 MANUAL），在单一事务内写入；任何一步失败整批回滚，绝不覆盖已有课程。')
                .fontSize(AppTheme.FONT_TINY)
                .fontColor(AppTheme.TEXT_TERTIARY)
                .width('100%')
                .lineHeight(16)

              Button(this.importing ? '导入中…' : '确认导入')
                .width('100%')
                .height(44)
                .fontSize(AppTheme.FONT_BODY)
                .backgroundColor(this.preview.canConfirm && !this.busy && !this.importing
                  ? this.brandColor : $r('app.color.sheet_card_bg'))
                .fontColor(this.preview.canConfirm && !this.busy && !this.importing
                  ? this.onBrandColor : AppTheme.TEXT_SECONDARY)
                .enabled(this.preview.canConfirm && !this.busy && !this.importing)
                .onClick(() => {
                  this.confirmImport();
                })
            }
            .width('100%')
            .padding(AppTheme.CARD_PADDING)
            .backgroundColor($r('app.color.profile_card_bg'))
            .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
            .borderRadius(AppTheme.CARD_RADIUS)
            .border({ width: 0.5, color: '#66FFFFFF' })
            .alignItems(HorizontalAlign.Start)
          }

          Text('排班仅保存在本机课表；导入前会按当前学期复核周次与星期，发现冲突会阻止写入。')
            .fontSize(AppTheme.FONT_TINY)
            .fontColor(AppTheme.TEXT_TERTIARY)
            .width('100%')
            .lineHeight(17)
            .padding({ top: 4, bottom: 20 })
        }
        .width('100%')
        .padding({
          left: AppTheme.PAGE_PADDING,
          right: AppTheme.PAGE_PADDING,
          top: AppTheme.TALL_PAGE_TOP_INSET + 20,
          bottom: AppTheme.SPACE_XXL
        })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)
    }
    .titleBar(immersiveTitleBar('导入排班'))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .backgroundColor(AppTheme.BG)
  }
}
