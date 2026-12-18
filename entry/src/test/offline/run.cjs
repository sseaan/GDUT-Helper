'use strict';

process.env.TZ = process.env.TZ || 'Asia/Shanghai';

const SUITES = [
  './regression.cjs',
  './transactions.cjs',
  './calendar.cjs',
  './reminder.cjs',
  './classroom.cjs',
  './library-portal-auth.cjs',
  './agenda.cjs',
  './today.cjs',
  './widget.cjs',
  './xlsx.cjs',
  './fileio.cjs',
  './selection.cjs',
  './settings.cjs',
  './term-selection.cjs',
  './dot.cjs',
  './transcript.cjs',
  './transcript-shell.cjs',
  './erke.cjs',
  './erke-progress.cjs',
  './erke-cas.cjs',
  './evaluation.cjs',
  './evaluation-form.cjs',
  './workstudy.cjs',
  './shift-import.cjs'
];
const tests = SUITES.flatMap((file) => {
  const suite = require(file);
  if (!Array.isArray(suite.tests)) {
    throw new Error(`套件缺少 tests 导出：${file}`);
  }
  return suite.tests;
});

const TIMEOUT_MS = Number(process.env.OFFLINE_TEST_TIMEOUT_MS || 5000);

async function main() {
  const filters = process.argv.slice(2);
  const selected = filters.length === 0
    ? tests
    : tests.filter(([name]) => filters.some((filter) => name.includes(filter)));
  if (selected.length === 0) {
    console.error('没有匹配的测试');
    process.exitCode = 1;
    return;
  }
  let failed = 0;
  for (const [name, run] of selected) {
    let timer;
    try {
      await Promise.race([
        run(),
        new Promise((resolve, reject) => {
          timer = setTimeout(() => reject(new Error(`测试超时（${TIMEOUT_MS}ms）`)), TIMEOUT_MS);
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
  console.log(`\n${selected.length - failed} passed, ${failed} failed`);
  if (failed > 0) {
    process.exitCode = 1;
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
