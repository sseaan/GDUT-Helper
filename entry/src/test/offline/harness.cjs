'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const MAIN_ETS = path.resolve(__dirname, '../../main/ets');
const FIXTURE_DIR = path.resolve(__dirname, '../fixtures');

function loadTypeScript() {
  const candidates = [];
  if (process.env.DEVECO_HOME) {
    candidates.push(path.join(process.env.DEVECO_HOME,
      'tools/hvigor/hvigor/node_modules/typescript/lib/typescript.js'));
    candidates.push(path.join(process.env.DEVECO_HOME,
      'Contents/tools/hvigor/hvigor/node_modules/typescript/lib/typescript.js'));
  }
  try {
    return require('typescript');
  } catch (error) {
    // Fall through to the DevEco Studio installation.
  }
  candidates.push('/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript/lib/typescript.js');
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) {
      return require(candidate);
    }
  }
  throw new Error('未找到 TypeScript：请设置 DEVECO_HOME 或安装 typescript');
}

const ts = loadTypeScript();

function transpile(source, fileName) {
  // ArkTS 的 @Concurrent 顶层注解只看独立行时剥离，保留其余源码与装饰器。
  const normalized = source.replace(/^[ \t]*@Concurrent[ \t]*(\r?\n|$)/gm, '$1');
  return ts.transpileModule(normalized, {
    fileName,
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2020,
      experimentalDecorators: true
    }
  }).outputText;
}

/** 转译并加载真实 .ets 源码，平台模块由测试显式提供替身。 */
function createLoader() {
  const virtual = new Map();
  const relativeMocks = new Map();
  const cache = new Map();

  function mockPath(relPath) {
    return path.resolve(MAIN_ETS, relPath).replace(/\.(ets|ts)$/, '');
  }

  function provide(specifier, exports) {
    virtual.set(specifier, exports);
  }

  function mock(relPath, exports) {
    relativeMocks.set(mockPath(relPath), exports);
  }

  function requireFrom(id, dir, fromFile) {
    if (!id.startsWith('.')) {
      if (virtual.has(id)) {
        return virtual.get(id);
      }
      throw new Error(`缺少离线替身 ${id}（来自 ${path.relative(MAIN_ETS, fromFile)}）`);
    }
    const base = path.resolve(dir, id);
    const candidates = [base, `${base}.ets`, `${base}.ts`, path.join(base, 'index.ets')];
    for (const candidate of candidates) {
      const mocked = relativeMocks.get(candidate.replace(/\.(ets|ts)$/, ''));
      if (mocked !== undefined) {
        return mocked;
      }
    }
    for (const candidate of candidates) {
      if (fs.existsSync(candidate) && fs.statSync(candidate).isFile()) {
        return loadFile(candidate);
      }
    }
    throw new Error(`无法解析模块 ${id}（来自 ${path.relative(MAIN_ETS, fromFile)}）`);
  }

  function loadFile(file) {
    if (cache.has(file)) {
      return cache.get(file).exports;
    }
    const module = { exports: {} };
    cache.set(file, module);
    const js = transpile(fs.readFileSync(file, 'utf8'), file);
    const dir = path.dirname(file);
    const localRequire = (id) => requireFrom(id, dir, file);
    new Function('exports', 'require', 'module', '__filename', '__dirname', js)(
      module.exports, localRequire, module, file, dir);
    return module.exports;
  }

  return {
    load(relPath) {
      return loadFile(path.resolve(MAIN_ETS, relPath.endsWith('.ets') ? relPath : `${relPath}.ets`));
    },
    provide,
    mock
  };
}

function compileSnippet(source, deps, returnExpr) {
  const js = transpile(source, 'offline-snippet.ts');
  const names = ['exports', 'require', 'module', ...Object.keys(deps)];
  const factory = new Function(...names, `${js}\nreturn (${returnExpr});`);
  const module = { exports: {} };
  const localRequire = (id) => {
    throw new Error(`snippet 未提供模块替身：${id}`);
  };
  return factory(module.exports, localRequire, module, ...Object.values(deps));
}

function fixture(name) {
  return fs.readFileSync(path.join(FIXTURE_DIR, name), 'utf8');
}

function createUtilKit() {
  class TextEncoder {
    encodeInto(value) {
      return new Uint8Array(Buffer.from(`${value}`, 'utf8'));
    }
    encode(value) {
      return new Uint8Array(Buffer.from(`${value}`, 'utf8'));
    }
  }
  class TextDecoder {
    decodeToString(bytes) {
      return Buffer.from(bytes).toString('utf8');
    }
  }
  class Base64Helper {
    encodeToStringSync(bytes) {
      return Buffer.from(bytes).toString('base64');
    }
    decodeSync(value) {
      return new Uint8Array(Buffer.from(value, 'base64'));
    }
  }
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
      this.args = this.arguments;
    }
  }
  return {
    util: {
      TextEncoder,
      TextDecoder,
      Base64Helper,
      generateRandomUUID: () => crypto.randomUUID()
    },
    taskpool: {
      Task,
      async execute(target, ...args) {
        if (typeof target === 'function') {
          return await target(...args);
        }
        if (target && typeof target === 'object' && typeof target.func === 'function') {
          const taskArgs = Array.isArray(target.arguments)
            ? target.arguments
            : (Array.isArray(target.args) ? target.args : []);
          return await target.func(...taskArgs, ...args);
        }
        throw new TypeError('taskpool.execute 需要函数或 Task');
      }
    }
  };
}

function createCryptoKit() {
  return {
    cryptoFramework: {
      createMd() {
        const chunks = [];
        return {
          async update(input) {
            chunks.push(Buffer.from(input.data));
          },
          async digest() {
            const digest = crypto.createHash('sha256').update(Buffer.concat(chunks)).digest();
            return { data: new Uint8Array(digest) };
          }
        };
      }
    }
  };
}

function createPreferences() {
  const stores = new Map();
  function storeFor(name) {
    if (!stores.has(name)) {
      stores.set(name, new Map());
    }
    const values = stores.get(name);
    return {
      async get(key, fallback) {
        return values.has(key) ? values.get(key) : fallback;
      },
      async put(key, value) {
        values.set(key, value);
      },
      async delete(key) {
        values.delete(key);
      },
      async flush() {}
    };
  }
  return {
    preferences: {
      async getPreferences(context, name) {
        return storeFor(name);
      },
      async deletePreferences(context, name) {
        stores.delete(name);
      }
    },
    stores
  };
}

function createVirtualFs() {
  const files = new Map();
  const handles = new Map();
  let nextFd = 1;
  let lastSaved = '';
  const OpenMode = { READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2, TRUNC: 4 };
  const fileIo = {
    OpenMode,
    openSync(uri, mode) {
      const fd = nextFd++;
      handles.set(fd, uri);
      if (!files.has(uri) || (mode & OpenMode.TRUNC) !== 0) {
        files.set(uri, '');
      }
      return { fd, path: uri };
    },
    statSync(uri) {
      return { size: Buffer.byteLength(files.get(uri) || '', 'utf8') };
    },
    readSync(fd, buffer) {
      const data = Buffer.from(files.get(handles.get(fd)) || '', 'utf8');
      new Uint8Array(buffer).set(data.subarray(0, buffer.byteLength));
      return data.length;
    },
    writeSync(fd, text) {
      files.set(handles.get(fd), String(text));
      return Buffer.byteLength(String(text), 'utf8');
    },
    closeSync(fd) {
      handles.delete(fd);
    },
    accessSync(uri) {
      return files.has(uri);
    },
    readTextSync(uri) {
      return files.get(uri) || '';
    },
    unlinkSync(uri) {
      files.delete(uri);
    }
  };
  class DocumentSaveOptions {}
  class DocumentSelectOptions {}
  class DocumentViewPicker {
    constructor(context) {
      this.context = context;
    }
    async save(options) {
      const name = (options && options.newFileNames && options.newFileNames[0]) || 'backup.json';
      lastSaved = `virtual:///${name}`;
      files.set(lastSaved, '');
      return [lastSaved];
    }
    async select() {
      return lastSaved ? [lastSaved] : [];
    }
  }
  return {
    fs: fileIo,
    picker: { DocumentViewPicker, DocumentSaveOptions, DocumentSelectOptions },
    files,
    lastSaved: () => lastSaved
  };
}

/** Database 模块替身：兼容 get 与 transaction(context, async tx => ...)。 */
function createDatabaseMock(store) {
  const database = {
    async get() {
      return store;
    },
    async transaction(context, work) {
      const tx = typeof store.createTransaction === 'function'
        ? await store.createTransaction()
        : store;
      try {
        const result = await work(tx);
        if (tx && typeof tx.commit === 'function') {
          await tx.commit();
        }
        return result;
      } catch (error) {
        if (tx && typeof tx.rollback === 'function') {
          await tx.rollback();
        }
        throw error;
      }
    }
  };
  return { Database: database };
}

module.exports = {
  MAIN_ETS,
  FIXTURE_DIR,
  createLoader,
  compileSnippet,
  fixture,
  createUtilKit,
  createCryptoKit,
  createPreferences,
  createVirtualFs,
  createDatabaseMock
};
