import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util, taskpool } from '@kit.ArkTS';

export const SHIFT_IMPORT_MAX_FILE_BYTES: number = 5 * 1024 * 1024;
export const SHIFT_IMPORT_FILE_FILTERS: string[] = ['排班表格|.csv,.tsv,.xlsx'];

export interface ShiftImportPickedFile {
  uri: string;
  name: string;
  extension: string;
}

@Concurrent
async function readTextFileTask(uri: string, maxBytes: number): Promise<string> {
  const stat = fs.statSync(uri);
  if (stat.size > maxBytes) {
    throw new Error(`文件超过 ${Math.floor(maxBytes / 1024 / 1024)}MB 限制`);
  }
  if (stat.size <= 0) {
    return '';
  }
  const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
    const count: number = fs.readSync(file.fd, buffer);
    const length: number = count > 0 && count < stat.size ? count : stat.size;
    const bytes: Uint8Array = new Uint8Array(buffer, 0, length);
    return new util.TextDecoder('utf-8').decodeToString(bytes).replace(/^\uFEFF/, '');
  } finally {
    fs.closeSync(file.fd);
  }
}

export class ShiftImportFile {
  static async pickFile(context: common.UIAbilityContext): Promise<string> {
    const pickerInstance = new picker.DocumentViewPicker(context);
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = SHIFT_IMPORT_FILE_FILTERS;
    const uris: string[] = await pickerInstance.select(options);
    if (uris.length === 0) {
      throw new Error('未选择文件');
    }
    return uris[0];
  }

  static async pick(context: common.UIAbilityContext): Promise<ShiftImportPickedFile> {
    const uri: string = await ShiftImportFile.pickFile(context);
    const name: string = ShiftImportFile.fileNameFromUri(uri);
    return {
      uri: uri,
      name: name,
      extension: ShiftImportFile.extensionOf(name)
    };
  }

  static fileNameFromUri(uri: string): string {
    if (typeof uri !== 'string') {
      return '';
    }
    let text: string = uri.trim();
    const query: number = text.search(/[?#]/);
    if (query >= 0) {
      text = text.substring(0, query);
    }
    const slash: number = Math.max(text.lastIndexOf('/'), text.lastIndexOf('\\'));
    if (slash >= 0) {
      text = text.substring(slash + 1);
    }
    try {
      text = decodeURIComponent(text);
    } catch (error) {
      // Keep the raw file name if URI decoding fails.
    }
    return text.trim();
  }

  static extensionOf(fileName: string): string {
    const lower: string = typeof fileName === 'string' ? fileName.trim().toLowerCase() : '';
    const dot: number = lower.lastIndexOf('.');
    return dot >= 0 ? lower.substring(dot + 1) : '';
  }

  static async readTextFile(
    context: common.Context,
    uri: string,
    maxBytes: number = SHIFT_IMPORT_MAX_FILE_BYTES
  ): Promise<string> {
    if (typeof uri !== 'string' || uri.trim().length === 0) {
      throw new Error('文件路径为空');
    }
    const task = new taskpool.Task(readTextFileTask, uri, maxBytes);
    const result = await taskpool.execute(task);
    return result as string;
  }
}

export async function pickShiftImportFile(context: common.UIAbilityContext): Promise<string> {
  return ShiftImportFile.pickFile(context);
}
