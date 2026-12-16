import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { util, taskpool } from '@kit.ArkTS';
import { parseWorkbook } from './XlsxCore';

export interface XlsxRow {
  name: string;
  teacher: string;
  room: string;
  weekday: number;
  startPeriod: number;
  endPeriod: number;
  weeks: number[];
}

export interface XlsxParseResult {
  rows: XlsxRow[];
  warnings: string[];
}

let tempSequence: number = 0;

@Concurrent
async function parseXlsxTask(uri: string, tempDir: string): Promise<XlsxParseResult> {
  const maxSourceBytes: number = 15 * 1024 * 1024;
  const maxXmlBytes: number = 20 * 1024 * 1024;
  const stat = fs.statSync(uri);
  if (stat.size > maxSourceBytes) {
    throw new Error('表格超过 15MB 限制');
  }
  const sourcePath: string = `${tempDir}/source.xlsx`;
  const outputDir: string = `${tempDir}/unzipped`;
  fs.mkdirSync(tempDir, true);
  fs.mkdirSync(outputDir, true);
  const source = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const destination = fs.openSync(sourcePath,
      fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      fs.copyFileSync(source.fd, destination.fd);
    } finally {
      fs.closeSync(destination.fd);
    }
  } finally {
    fs.closeSync(source.fd);
  }
  await zlib.decompressFile(sourcePath, outputDir, {});
  const sharedPath: string = `${outputDir}/xl/sharedStrings.xml`;
  let sharedSize: number = 0;
  let sharedExists: boolean = false;
  try {
    sharedSize = fs.statSync(sharedPath).size;
    sharedExists = true;
  } catch (error) {
    sharedExists = false;
  }
  if (sharedExists && sharedSize > maxXmlBytes) {
    throw new Error('表格内容超过 20MB 限制');
  }
  let sharedXml: string = '';
  if (sharedExists && sharedSize > 0) {
    try {
      const file = fs.openSync(sharedPath, fs.OpenMode.READ_ONLY);
      try {
        const buffer: ArrayBuffer = new ArrayBuffer(sharedSize);
        fs.readSync(file.fd, buffer);
        sharedXml = new util.TextDecoder('utf-8').decodeToString(new Uint8Array(buffer));
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (error) {
      sharedXml = '';
    }
  }
  let sheetPath: string = `${outputDir}/xl/worksheets/sheet1.xml`;
  try {
    const files: string[] = fs.listFileSync(`${outputDir}/xl/worksheets`);
    for (const name of files) {
      if (name.startsWith('sheet') && name.endsWith('.xml')) {
        sheetPath = `${outputDir}/xl/worksheets/${name}`;
        break;
      }
    }
  } catch (error) {
    // Fall back to sheet1.xml.
  }
  let sheetSize: number = 0;
  let sheetExists: boolean = false;
  try {
    sheetSize = fs.statSync(sheetPath).size;
    sheetExists = true;
  } catch (error) {
    sheetExists = false;
  }
  if (sheetExists && sheetSize > maxXmlBytes) {
    throw new Error('表格内容超过 20MB 限制');
  }
  let sheetXml: string = '';
  if (sheetExists && sheetSize > 0) {
    try {
      const file = fs.openSync(sheetPath, fs.OpenMode.READ_ONLY);
      try {
        const buffer: ArrayBuffer = new ArrayBuffer(sheetSize);
        fs.readSync(file.fd, buffer);
        sheetXml = new util.TextDecoder('utf-8').decodeToString(new Uint8Array(buffer));
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (error) {
      sheetXml = '';
    }
  }
  return parseWorkbook(sharedXml, sheetXml);
}

async function removeTempDir(path: string): Promise<void> {
  try {
    await fs.rmdir(path);
  } catch (error) {
    // 临时目录可能尚未创建或已清理。
  }
}

export class XlsxParser {
  static async parse(context: common.UIAbilityContext, uri: string): Promise<XlsxParseResult> {
    tempSequence++;
    const tempDir: string =
      `${context.cacheDir}/xlsx-${Date.now()}-${tempSequence}-${Math.floor(Math.random() * 1000000)}`;
    try {
      const task = new taskpool.Task(parseXlsxTask, uri, tempDir);
      const result = await taskpool.execute(task);
      return result as XlsxParseResult;
    } finally {
      await removeTempDir(tempDir);
    }
  }
}
