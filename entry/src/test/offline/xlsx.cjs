'use strict';

const assert = require('node:assert/strict');
const { createLoader, createUtilKit } = require('./harness.cjs');

const SOURCE_LIMIT = 15 * 1024 * 1024;
const XML_LIMIT = 20 * 1024 * 1024;

function trimSlash(value) {
  const text = String(value);
  return text.length > 1 && text.endsWith('/') ? text.slice(0, -1) : text;
}

function parentOf(value) {
  const text = trimSlash(value);
  const index = text.lastIndexOf('/');
  return index <= 0 ? '/' : text.slice(0, index);
}

function createMockPlatform() {
  const files = new Map();
  const dirs = new Set(['/']);
  const handles = new Map();
  const events = [];
  const taskpoolCalls = [];
  const rmdirCalls = [];
  let nextFd = 1;
  const state = { inTask: false, failCopy: false, failDecompress: false, failTaskpool: false };

  function record(type, path) {
    events.push({ type, path, inTask: state.inTask });
  }

  function ensureDir(path) {
    let current = trimSlash(path);
    while (current.length > 0) {
      if (dirs.has(current)) {
        break;
      }
      dirs.add(current);
      if (current === '/' || current === '.') {
        break;
      }
      const parent = parentOf(current);
      if (parent === current) {
        break;
      }
      current = parent;
    }
  }

  function putFile(path, content, size) {
    const key = trimSlash(path);
    ensureDir(parentOf(key));
    const data = Buffer.isBuffer(content) ? Buffer.from(content) : Buffer.from(String(content), 'utf8');
    files.set(key, { data, sizeOverride: typeof size === 'number' ? size : undefined });
  }

  function deleteTree(path) {
    const key = trimSlash(path);
    for (const file of Array.from(files.keys())) {
      if (file === key || file.startsWith(`${key}/`)) {
        files.delete(file);
      }
    }
    for (const dir of Array.from(dirs)) {
      if (dir === key || dir.startsWith(`${key}/`)) {
        dirs.delete(dir);
      }
    }
  }

  function fdOf(file) {
    if (typeof file === 'number') {
      return file;
    }
    if (file && typeof file.fd === 'number') {
      return file.fd;
    }
    return -1;
  }

  function handleOf(file) {
    return handles.get(fdOf(file));
  }

  function resolvePath(value) {
    if (typeof value === 'number' || (value && typeof value.fd === 'number')) {
      const handle = handleOf(value);
      return handle ? handle.path : null;
    }
    return trimSlash(value);
  }

  const OpenMode = { READ_ONLY: 0, WRITE_ONLY: 1, CREATE:2, TRUNC: 4 };
  const fileIo = {
    OpenMode,
    openSync(path, mode) {
      record('open', path);
      const key = trimSlash(path);
      const flags = mode || 0;
      const writable = (flags & OpenMode.WRITE_ONLY) !== 0;
      if (!writable && !files.has(key)) {
        throw new Error(`文件不存在：${path}`);
      }
      if (writable && (!files.has(key) || (flags & OpenMode.TRUNC) !== 0)) {
        putFile(key, '');
      }
      const fd = nextFd++;
      handles.set(fd, { path: key });
      return { fd, path: key };
    },
    closeSync(file) {
      const fd = fdOf(file);
      record('close', String(fd));
      if (!handles.has(fd)) {
        throw new Error(`无效句柄：${fd}`);
      }
      handles.delete(fd);
    },
    statSync(path) {
      record('stat', path);
      const key = trimSlash(path);
      if (files.has(key)) {
        const entry = files.get(key);
        return { size: entry.sizeOverride !== undefined ? entry.sizeOverride : entry.data.length };
      }
      if (dirs.has(key)) {
        return { size: 0 };
      }
      throw new Error(`文件不存在：${path}`);
    },
    readSync(fd, buffer) {
      record('read', String(fd));
      const handle = handles.get(fd);
      if (!handle || !files.has(handle.path)) {
        throw new Error(`无效句柄：${fd}`);
      }
      const data = files.get(handle.path).data;
      const target = new Uint8Array(buffer);
      const count = Math.min(data.length, target.length);
      target.set(data.subarray(0, count));
      return count;
    },
    writeSync(fd, text) {
      record('write', String(fd));
      const handle = handles.get(fd);
      if (!handle) {
        throw new Error(`无效句柄：${fd}`);
      }
      const data = Buffer.isBuffer(text) ? Buffer.from(text) : Buffer.from(String(text), 'utf8');
      putFile(handle.path, data);
      return data.length;
    },
    copyFileSync(source, destination) {
      record('copy', `${String(source)}->${String(destination)}`);
      if (state.failCopy) {
        throw new Error('模拟复制失败');
      }
      const sourcePath = resolvePath(source);
      const destinationPath = resolvePath(destination);
      if (sourcePath === null || destinationPath === null || !files.has(sourcePath)) {
        throw new Error('复制源或目标无效');
      }
      putFile(destinationPath, files.get(sourcePath).data);
    },
    mkdirSync(path, recursion) {
      record('mkdir', path);
      const key = trimSlash(path);
      if (dirs.has(key) || files.has(key)) {
        throw new Error(`已存在：${path}`);
      }
      if (recursion === true) {
        ensureDir(key);
        return;
      }
      if (!dirs.has(parentOf(key))) {
        throw new Error(`父目录不存在：${path}`);
      }
      dirs.add(key);
    },
    listFileSync(path) {
      record('list', path);
      const key = trimSlash(path);
      if (!dirs.has(key)) {
        throw new Error(`目录不存在：${path}`);
      }
      const names = [];
      for (const file of files.keys()) {
        if (parentOf(file) === key) {
          names.push(file.slice(file.lastIndexOf('/') + 1));
        }
      }
      return names;
    },
    readTextSync(path) {
      record('read', path);
      const key = trimSlash(path);
      return files.has(key) ? files.get(key).data.toString('utf8') : '';
    },
    accessSync(path) {
      const key = trimSlash(path);
      return files.has(key) || dirs.has(key);
    },
    unlinkSync(path) {
      record('unlink', path);
      files.delete(trimSlash(path));
    },
    async rmdir(path) {
      record('rmdir', path);
      rmdirCalls.push(path);
      const key = trimSlash(path);
      if (!dirs.has(key) && !files.has(key)) {
        throw new Error(`目录不存在：${path}`);
      }
      deleteTree(key);
    }
  };

  const zlib = {
    async decompressFile(sourcePath, outputDir) {
      record('decompress', sourcePath);
      if (state.failDecompress) {
        throw new Error('模拟解压失败');
      }
      const key = trimSlash(sourcePath);
      if (!files.has(key)) {
        throw new Error('压缩包不存在');
      }
      let archive;
      try {
        archive = JSON.parse(files.get(key).data.toString('utf8'));
      } catch (error) {
        throw new Error('压缩包损坏');
      }
      if (archive && archive.error) {
        throw new Error(archive.error);
      }
      for (const item of (archive && archive.files) || []) {
        const relative = String(item.path).replace(/^\/+/, '');
        putFile(`${trimSlash(outputDir)}/${relative}`, item.content ?? '', item.size);
      }
    }
  };

  class Task {
    constructor(nameOrFunc, ...args) {
      if (typeof nameOrFunc === 'string') {
        this.name = nameOrFunc;
        this.func = args[0];
        this.arguments = args.slice(1);
      } else {
        this.name = '';
        this.func = nameOrFunc;
        this.arguments = args;
      }
    }
  }

  const taskpool = {
    Task,
    async execute(task) {
      taskpoolCalls.push({ func: task.func, args: (task.arguments || []).slice() });
      if (state.failTaskpool) {
        throw new Error('模拟任务池失败');
      }
      const args = JSON.parse(JSON.stringify(task.arguments || []));
      state.inTask = true;
      try {
        const result = await task.func(...args);
        return result === undefined ? result : JSON.parse(JSON.stringify(result));
      } finally {
        state.inTask = false;
      }
    }
  };

  return {
    fileIo,
    zlib,
    taskpool,
    files,
    dirs,
    handles,
    events,
    taskpoolCalls,
    rmdirCalls,
    state,
    putFile
  };
}

function createXlsxEnv() {
  const loader = createLoader();
  const platform = createMockPlatform();
  loader.provide('@kit.AbilityKit', { common: {} });
  loader.provide('@kit.CoreFileKit', { fileIo: platform.fileIo });
  loader.provide('@kit.BasicServicesKit', { zlib: platform.zlib });
  const utilKit = createUtilKit();
  loader.provide('@kit.ArkTS', {
    util: utilKit.util,
    taskpool: platform.taskpool
  });
  const { XlsxParser } = loader.load('services/importexport/XlsxParser');
  return { loader, XlsxParser, ...platform };
}

function escapeXml(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function columnName(index) {
  let value = index + 1;
  let name = '';
  while (value > 0) {
    const remainder = (value - 1) % 26;
    name = String.fromCharCode(65 + remainder) + name;
    value = Math.floor((value - 1) / 26);
  }
  return name;
}

function buildWorkbook(rows, inline) {
  const shared = [];
  const sharedIndex = new Map();
  const sheetRows = rows.map((row, rowIndex) => {
    const cells = [];
    row.forEach((value, columnIndex) => {
      if (value === null || value === undefined) {
        return;
      }
      const ref = `${columnName(columnIndex)}${rowIndex + 1}`;
      if (inline) {
        cells.push(`<c r="${ref}" t="inlineStr"><is><t>${escapeXml(value)}</t></is></c>`);
      } else {
        const text = String(value);
        let index = sharedIndex.get(text);
        if (index === undefined) {
          index = shared.length;
          shared.push(text);
          sharedIndex.set(text, index);
        }
        cells.push(`<c r="${ref}" t="s"><v>${index}</v></c>`);
      }
    });
    return `<row r="${rowIndex + 1}">${cells.join('')}</row>`;
  }).join('');
  const sharedXml = `<sst>${shared.map((value) => `<si><t>${escapeXml(value)}</t></si>`).join('')}</sst>`;
  const sheetXml = `<worksheet><sheetData>${sheetRows}</sheetData></worksheet>`;
  return { sharedXml, sheetXml };
}

function putArchive(env, uri, workbook, sheetName) {
  const files = [
    { path: `xl/worksheets/${sheetName || 'sheet1.xml'}`, content: workbook.sheetXml }
  ];
  if (workbook.sharedXml !== null) {
    files.unshift({ path: 'xl/sharedStrings.xml', content: workbook.sharedXml });
  }
  env.putFile(uri, Buffer.from(JSON.stringify({ files }), 'utf8'));
}

function parseRows(env, rows, options) {
  const uri = (options && options.uri) || 'virtual:///courses.xlsx';
  const workbook = buildWorkbook(rows, Boolean(options && options.inline));
  putArchive(env, uri, workbook, options && options.sheetName);
  return env.XlsxParser.parse({ cacheDir: '/cache' }, uri);
}

function assertClean(env) {
  assert.equal(env.handles.size, 0, '所有文件句柄应关闭');
  assert.ok(env.rmdirCalls.length > 0, 'finally 应调用临时目录清理');
  assert.ok(env.taskpoolCalls.length > 0, '应通过 taskpool 执行解析');
  const tempRoot = env.taskpoolCalls[env.taskpoolCalls.length - 1].args[1];
  for (const call of env.taskpoolCalls) {
    assert.equal(call.args.length, 2);
    assert.ok(call.args.every((value) => typeof value === 'string'), 'taskpool 参数只能是路径字符串');
  }
  assert.ok(env.rmdirCalls.includes(tempRoot), '清理路径应为传入 taskpool 的唯一临时目录');
  for (const key of env.files.keys()) {
    assert.ok(!key.startsWith(`${tempRoot}/`) && key !== tempRoot, `临时文件未清理：${key}`);
  }
  for (const dir of env.dirs) {
    assert.ok(!dir.startsWith(tempRoot), `临时目录未清理：${dir}`);
  }
  const heavyTypes = new Set(['open', 'copy', 'stat', 'read', 'list', 'mkdir', 'decompress']);
  for (const event of env.events) {
    if (heavyTypes.has(event.type)) {
      assert.equal(event.inTask, true, `${event.type} 应在 taskpool 中执行`);
    }
    if (event.type === 'rmdir') {
      assert.equal(event.inTask, false, '清理应在任务完成后执行');
    }
  }
}

const HEADER = ['课程名称', '教师', '教室', '星期', '开始节次', '结束节次', '周次'];

const tests = [
  ['XLSX：共享字符串、稀疏列、单双周与警告', async () => {
    const env = createXlsxEnv();
    const rows = [
      HEADER,
      ['高等数学', '张老师', 'A101', '星期一', '1', '2', '1-8(单)'],
      ['大学英语', null, 'B202', '周三', '3', '4', '2-8双'],
      ['无周次课', null, null, '7', '5', '5', ''],
      ['合计', '', '', '', '', '', ''],
      ['坏星期', '', '', '9', '1', '2', '1-2'],
      ['坏节次', '', '', '2', '0', '0', '1-2']
    ];
    const result = await parseRows(env, rows);
    assert.equal(result.rows.length, 3);
    assert.deepEqual(result.rows[0], {
      name: '高等数学', teacher: '张老师', room: 'A101', weekday: 1,
      startPeriod: 1, endPeriod: 2, weeks: [1, 3, 5, 7]
    });
    assert.deepEqual(result.rows[1], {
      name: '大学英语', teacher: '', room: 'B202', weekday: 3,
      startPeriod: 3, endPeriod: 4, weeks: [2, 4, 6, 8]
    });
    assert.equal(result.rows[2].weekday, 7);
    assert.equal(result.rows[2].weeks.length, 16);
    assert.deepEqual(result.warnings, [
      '第 4 行周次为空，按 1-16 周导入：无周次课',
      '第 6 行星期无效，已跳过：坏星期',
      '第 7 行节次无效，已跳过：坏节次'
    ]);
    assertClean(env);
  }],

  ['XLSX：列引用定位、自闭合单元格与 sheet2 选择', async () => {
    const env = createXlsxEnv();
    const sheetXml = [
      '<worksheet><sheetData>',
      '<row r="1">',
      '<c r="A1" t="inlineStr"><is><t>课程名称</t></is></c>',
      '<c r="B1" t="inlineStr"><is><t>星期</t></is></c>',
      '<c r="C1" t="inlineStr"><is><t>节次</t></is></c>',
      '<c r="D1" t="inlineStr"><is><t>周次</t></is></c>',
      '</row>',
      '<row r="2">',
      '<c r="A2" t="inlineStr"><is><t>离散数学</t></is></c>',
      '<c r="B2"><v>2</v></c>',
      '<c r="C2" t="inlineStr"><is><t>1-2节</t></is></c>',
      '<c r="D2"/>',
      '<c r="ZZZZZZZZZZ2" t="inlineStr"><is><t>大列丢弃</t></is></c>',
      '</row>',
      '</sheetData></worksheet>'
    ].join('');
    putArchive(env, 'virtual:///sheet2.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml
    }, 'sheet2.xml');
    const result = await env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///sheet2.xlsx');
    assert.equal(result.rows.length, 1);
    assert.deepEqual(result.rows[0], {
      name: '离散数学', teacher: '', room: '', weekday: 2,
      startPeriod: 1, endPeriod: 2, weeks: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
    });
    assert.match(result.warnings[0], /周次为空/);
    assertClean(env);
  }],

  ['XLSX：按属性分组排序合并相邻节次并保留首现顺序和重复行', async () => {
    const env = createXlsxEnv();
    const rows = [
      HEADER,
      ['课程A', '老师', 'A1', '1', '1', '2', '1-4'],
      ['课程B', '老师', 'B1', '1', '1', '2', '1-4'],
      ['课程A', '老师', 'A1', '1', '3', '4', '1-4'],
      ['课程C', '老师', 'C1', '2', '5', '6', '1-4'],
      ['课程C', '老师', 'C1', '2', '5', '6', '1-4'],
      ['课程D', '老师', 'D1', '3', '3', '4', '1-4'],
      ['课程D', '老师', 'D1', '3', '1', '2', '1-4']
    ];
    const result = await parseRows(env, rows);
    assert.deepEqual(result.rows.map((row) => [
      row.name, row.startPeriod, row.endPeriod, row.weekday
    ]), [
      ['课程A', 1, 4, 1],
      ['课程B', 1, 2, 1],
      ['课程C', 5, 6, 2],
      ['课程C', 5, 6, 2],
      ['课程D', 1, 4, 3]
    ]);
    assertClean(env);
  }],

  ['XLSX：超大周次范围和单双周解析有界', async () => {
    const env = createXlsxEnv();
    const rows = [
      HEADER,
      ['大范围', '', '', '1', '1', '2', '1-100000000'],
      ['单周', '', '', '2', '1', '2', '1-8单'],
      ['重复周', '', '', '3', '1', '2', '5,3,3,1,5']
    ];
    const result = await parseRows(env, rows);
    assert.equal(result.rows.length, 3);
    assert.equal(result.rows[0].weeks.length, 30);
    assert.equal(result.rows[0].weeks[0], 1);
    assert.equal(result.rows[0].weeks[29], 30);
    assert.deepEqual(result.rows[1].weeks, [1, 3, 5, 7]);
    assert.deepEqual(result.rows[2].weeks, [1, 3, 5]);
    assert.equal(result.warnings.length, 0);
    assertClean(env);
  }],

  ['XLSX：第 5001 行立即拒绝，5000 行允许解析', async () => {
    const env = createXlsxEnv();
    function boundarySheet(count) {
      const lines = [
        '<worksheet><sheetData>',
        '<row r="1">',
        '<c r="A1" t="inlineStr"><is><t>课程名称</t></is></c>',
        '<c r="B1" t="inlineStr"><is><t>星期</t></is></c>',
        '<c r="C1" t="inlineStr"><is><t>节次</t></is></c>',
        '<c r="D1" t="inlineStr"><is><t>周次</t></is></c>',
        '</row>'
      ];
      for (let row = 2; row <= count; row++) {
        lines.push(`<row r="${row}"/>`);
      }
      lines.push('</sheetData></worksheet>');
      return lines.join('');
    }
    putArchive(env, 'virtual:///rows5000.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml: boundarySheet(5000)
    });
    const ok = await env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///rows5000.xlsx');
    assert.equal(ok.rows.length, 0);
    assertClean(env);

    env.events.length = 0;
    env.rmdirCalls.length = 0;
    putArchive(env, 'virtual:///rows5001.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml: boundarySheet(5001)
    });
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///rows5001.xlsx'),
      /表格行数超过 5000 行限制/
    );
    assertClean(env);
    const tempDirs = env.taskpoolCalls.map((call) => call.args[1]);
    assert.equal(new Set(tempDirs).size, tempDirs.length, '每次解析应使用唯一临时目录');
  }],

  ['XLSX：解压后 XML 超过 20MB 限制即拒绝', async () => {
    const env = createXlsxEnv();
    putArchive(env, 'virtual:///huge-sheet.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml: '<worksheet></worksheet>'
    });
    const source = JSON.parse(env.files.get('virtual:///huge-sheet.xlsx').data.toString('utf8'));
    source.files.find((item) => item.path === 'xl/worksheets/sheet1.xml').size = XML_LIMIT + 1;
    env.putFile('virtual:///huge-sheet.xlsx', Buffer.from(JSON.stringify(source), 'utf8'));
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///huge-sheet.xlsx'),
      /20MB 限制/
    );
    assertClean(env);

    env.events.length = 0;
    env.rmdirCalls.length = 0;
    putArchive(env, 'virtual:///huge-shared.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml: '<worksheet><sheetData></sheetData></worksheet>'
    });
    const sharedSource = JSON.parse(env.files.get('virtual:///huge-shared.xlsx').data.toString('utf8'));
    sharedSource.files.find((item) => item.path === 'xl/sharedStrings.xml').size = XML_LIMIT + 1;
    env.putFile('virtual:///huge-shared.xlsx', Buffer.from(JSON.stringify(sharedSource), 'utf8'));
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///huge-shared.xlsx'),
      /20MB 限制/
    );
    assertClean(env);
  }],

  ['XLSX：15MB 限制、复制/解压失败仍清理临时目录和句柄', async () => {
    const env = createXlsxEnv();
    env.putFile('virtual:///bige.xlsx', Buffer.alloc(SOURCE_LIMIT + 1, 120));
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///bige.xlsx'),
      /表格超过 15MB 限制/
    );
    assertClean(env);

    env.events.length = 0;
    env.rmdirCalls.length = 0;
    env.state.failCopy = true;
    putArchive(env, 'virtual:///copy-fail.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml: '<worksheet></worksheet>'
    });
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///copy-fail.xlsx'),
      /模拟复制失败/
    );
    assertClean(env);
    env.state.failCopy = false;

    env.events.length = 0;
    env.rmdirCalls.length = 0;
    env.putFile('virtual:///bad.xlsx', Buffer.from(JSON.stringify({ error: '压缩包损坏' }), 'utf8'));
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///bad.xlsx'),
      /压缩包损坏/
    );
    assertClean(env);
  }],

  ['XLSX：空表、缺表头与任务池失败的错误路径和清理', async () => {
    const env = createXlsxEnv();
    putArchive(env, 'virtual:///empty.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml: '<worksheet><sheetData></sheetData></worksheet>'
    });
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///empty.xlsx'),
      /表格为空/
    );
    assertClean(env);

    env.events.length = 0;
    env.rmdirCalls.length = 0;
    putArchive(env, 'virtual:///no-header.xlsx', {
      sharedXml: '<sst></sst>',
      sheetXml: '<worksheet><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>随便</t></is></c></row></sheetData></worksheet>'
    });
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///no-header.xlsx'),
      /未找到课程\/星期\/周次表头/
    );
    assertClean(env);

    env.events.length = 0;
    env.rmdirCalls.length = 0;
    env.state.failTaskpool = true;
    env.putFile('virtual:///task-fail.xlsx', Buffer.from(JSON.stringify({ files: [] }), 'utf8'));
    await assert.rejects(
      () => env.XlsxParser.parse({ cacheDir: '/cache' }, 'virtual:///task-fail.xlsx'),
      /模拟任务池失败/
    );
    assertClean(env);
  }]
];

module.exports = { tests };
