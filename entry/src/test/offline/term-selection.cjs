'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const assert = require('node:assert/strict');
const { createLoader } = require('./harness.cjs');

function semester(id, termCode, overrides = {}) {
  return {
    id,
    name: termCode,
    startDate: '2026-08-31',
    totalWeeks: 20,
    termCode,
    isCurrent: false,
    createdAt: 1,
    updatedAt: 1,
    ...overrides
  };
}

const loader = createLoader();
const { JxfwTermSelection } = loader.load('services/jxfw/JxfwTermSelection');

const tests = [
  ['学期选择：保持相邻学期顺序并补入有效本地学期', async () => {
    const now = new Date(2026, 8, 15);
    const current = semester('current', ' 202502 ');
    const local = [
      semester('dup-current', '202601'),
      semester('extra-a', ' 202401 '),
      semester('invalid', 'not-a-term'),
      semester('dup-next', '202602'),
      semester('extra-b', '202501')
    ];
    const result = JxfwTermSelection.project(local, current, '202401', now);
    assert.deepEqual(result.termOptions, ['202502', '202601', '202602', '202401', '202501']);
    assert.equal(result.selectedTerm, '202401');
    assert.equal(result.selectedExisting, local[1]);
  }],

  ['学期选择：保留合法旧选择并匹配本地已有学期', async () => {
    const now = new Date(2026, 8, 15);
    const local = [
      semester('a', '202401'),
      semester('b', '202402')
    ];
    const current = semester('current', '202601');
    const kept = JxfwTermSelection.project(local, current, '202402', now);
    assert.deepEqual(kept.termOptions, ['202502', '202601', '202602', '202401', '202402']);
    assert.equal(kept.selectedTerm, '202402');
    assert.equal(kept.selectedExisting, local[1]);

    const adjacent = JxfwTermSelection.project(local, current, '202602', now);
    assert.equal(adjacent.selectedTerm, '202602');
    assert.equal(adjacent.selectedExisting, null);
  }],

  ['学期选择：旧选择失效时回退到当前学期或日期学期', async () => {
    const now = new Date(2026, 8, 15);
    const local = [semester('local', '202301')];
    const extraCurrent = semester('current', '202301');
    const toCurrent = JxfwTermSelection.project(local, extraCurrent, '202402', now);
    assert.deepEqual(toCurrent.termOptions, ['202502', '202601', '202602', '202301']);
    assert.equal(toCurrent.selectedTerm, '202301');
    assert.equal(toCurrent.selectedExisting, local[0]);

    const noCurrent = JxfwTermSelection.project(local, null, '202402', now);
    assert.deepEqual(noCurrent.termOptions, ['202502', '202601', '202602', '202301']);
    assert.equal(noCurrent.selectedTerm, '202601');
    assert.equal(noCurrent.selectedExisting, null);

    const blankSelection = JxfwTermSelection.project([], null, '', now);
    assert.equal(blankSelection.selectedTerm, '202601');
  }],

  ['学期选择：空数据返回相邻学期且支持日期参数', async () => {
    const autumn = JxfwTermSelection.project([], null, '', new Date(2026, 8, 15));
    assert.deepEqual(autumn.termOptions, ['202502', '202601', '202602']);
    assert.equal(autumn.selectedTerm, '202601');
    assert.equal(autumn.selectedExisting, null);

    const spring = JxfwTermSelection.project([], null, '', new Date(2026, 1, 10));
    assert.deepEqual(spring.termOptions, ['202501', '202502', '202601']);
    assert.equal(spring.selectedTerm, '202502');
    assert.equal(spring.selectedExisting, null);

    const missingSelection = JxfwTermSelection.project([], null, '199901', new Date(2026, 8, 15));
    assert.equal(missingSelection.selectedTerm, '202601');
  }],

  ['学期选择：不合法当前学期与本地学期不进入选项', async () => {
    const now = new Date(2026, 8, 15);
    const local = [
      semester('bad-local', 'bad'),
      semester('valid-local', ' 202301 ')
    ];
    const invalidCurrent = semester('bad-current', '202599');
    const result = JxfwTermSelection.project(local, invalidCurrent, '', now);
    assert.deepEqual(result.termOptions, ['202502', '202601', '202602', '202301']);
    assert.equal(result.selectedTerm, '202601');
    assert.equal(result.selectedExisting, null);
  }]
];

if (require.main === module) {
  const timeoutMs = Number(process.env.OFFLINE_TEST_TIMEOUT_MS || 5000);
  (async () => {
    let failed = 0;
    for (const [name, run] of tests) {
      let timer;
      try {
        await Promise.race([
          run(),
          new Promise((resolve, reject) => {
            timer = setTimeout(() => reject(new Error(`测试超时（${timeoutMs}ms）`)), timeoutMs);
          })
        ]);
        console.log(`PASS  ${name}`);
      } catch (error) {
        failed++;
        console.log(`FAIL  ${name}`);
        console.log(`      ${error && error.stack ? error.stack.split('\n').slice(0, 4).join('\n      ') : error}`);
      } finally {
        clearTimeout(timer);
      }
    }
    console.log(`\n${tests.length - failed} passed, ${failed} failed`);
    if (failed > 0) {
      process.exitCode = 1;
    }
  })();
}

module.exports = { tests };
