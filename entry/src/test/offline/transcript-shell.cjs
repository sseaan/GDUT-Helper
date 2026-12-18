'use strict';

const assert = require('node:assert/strict');
const { createLoader, fixture } = require('./harness.cjs');

const SHELL_EMPTY = '成绩单页面内容为空白';
const SHELL_REJECTED = '成绩单明确业务拒绝或暂不能发起';
const SHELL_DRAFT = '成绩单已有未完成或草稿申请';
const SHELL_NO_CSRF = '成绩单页面缺少校验信息';
const SHELL_NO_STEP = '成绩单页面缺少步骤信息';
const FIXED_MESSAGES = [
  SHELL_EMPTY,
  SHELL_REJECTED,
  SHELL_DRAFT,
  SHELL_NO_CSRF,
  SHELL_NO_STEP
];

function createParser() {
  const loader = createLoader();
  const { EgudutTranscriptParser } = loader.load('services/taskcenter/EgudutTranscriptParser');
  return EgudutTranscriptParser;
}

const tests = [
  ['成绩单壳页：无有效表单分类固定安全提示并忽略单一生词', async () => {
    const Parser = createParser();

    assert.equal(Parser.shellProblem(''), SHELL_EMPTY);
    assert.equal(Parser.shellProblem('  \r\n\t  '), SHELL_EMPTY);

    const realLikeShell = `<!DOCTYPE html>
      <html><head>
        <meta itemprop="csrfToken" content="secret-csrf-token-must-not-leak">
        <title>表单填写与审批</title>
        <script>
          var cfg = { error: 'error', denied: 'denied', errno: 0, render: true };
          var handler = function () {
            if (window.location || location.href) { refresh(); }
          };
          var text = '发起';
        </script>
      </head><body>正在加载，请稍候</body></html>`;
    const noStep = Parser.shellProblem(realLikeShell);
    assert.equal(noStep, SHELL_NO_STEP);
    assert.ok(!noStep.includes('secret-csrf-token-must-not-leak'));
    assert.ok(!noStep.includes('denied'));
    assert.notEqual(noStep, SHELL_REJECTED);

    const plainDenied = `<html><body>denied / error / 发起</body></html>`;
    const noCsrf = Parser.shellProblem(plainDenied);
    assert.equal(noCsrf, SHELL_NO_CSRF);
    assert.notEqual(noCsrf, SHELL_REJECTED);

    const rejectedMarker = 'PRIVATE-RAW-MESSAGE-901';
    assert.equal(
      Parser.shellProblem(`<p>当前暂不能发起申请：${rejectedMarker}</p>`),
      SHELL_REJECTED);
    assert.equal(Parser.shellProblem('<p>当前不在申请时间内，请稍后再试</p>'), SHELL_REJECTED);
    assert.equal(Parser.shellProblem('<p>业务明确拒绝该申请</p>'), SHELL_REJECTED);
    assert.equal(Parser.shellProblem('<p>申请已截止</p>'), SHELL_REJECTED);
    assert.equal(Parser.shellProblem('<html><body><script>const ecode="ACCESS_DENIED";</script></body></html>'), SHELL_REJECTED);
    assert.equal(Parser.staticRenderPath('<script>const ecode="ACCESS_DENIED";location.href="/infoplus/form/123/render";</script>'), '');
    assert.equal(Parser.staticRenderPath('<script>location.href="/infoplus/form/123/render";</script>'), '/infoplus/form/123/render');

    assert.equal(
      Parser.shellProblem('<p>您已有未完成申请，请先处理草稿</p>'),
      SHELL_DRAFT);
    assert.equal(Parser.shellProblem('<p>已存在草稿申请</p>'), SHELL_DRAFT);
    assert.equal(Parser.shellProblem('<p>尚有未提交表单</p>'), SHELL_DRAFT);
    assert.equal(
      Parser.shellProblem('<div>暂无未完成申请，请继续</div>'),
      SHELL_NO_CSRF,
      '否定句不应识别为已有草稿');

    assert.equal(
      Parser.shellProblem('<script>var formStepId = 1234567;</script>'),
      SHELL_NO_CSRF);
    assert.equal(
      Parser.shellProblem('<meta name="csrfToken" content="csrf-only">'),
      SHELL_NO_STEP);
    assert.equal(
      Parser.shellProblem(
        '<meta name="csrfToken" content="csrf-only"><script>var formStepId = 123;</script>'),
      '',
      '完整有效表单不返回问题提示');

    const validHtml = fixture('egudut-transcript-shell.sample.html');
    assert.equal(Parser.shellProblem(validHtml), '');

    for (const html of [
      realLikeShell,
      plainDenied,
      `<p>当前暂不能发起申请：${rejectedMarker}</p>`,
      `<p>您已有未完成申请，请先处理草稿：${rejectedMarker}</p>`,
      '<script>var formStepId = 1234567;</script>',
      '<meta name="csrfToken" content="csrf-only">'
    ]) {
      const message = Parser.shellProblem(html);
      assert.ok(FIXED_MESSAGES.includes(message) || message === '');
      assert.ok(!message.includes('PRIVATE-RAW-MESSAGE-901'));
      assert.ok(!message.includes('secret-csrf-token-must-not-leak'));
    }
  }],

  ['成绩单壳页：parseFormInfo 支持受限变体、0 回退、长 id 与显式冲突拒绝', async () => {
    const Parser = createParser();
    const renderUrl = 'https://e.gdut.edu.cn/infoplus/form/1234567/render';

    const sample = Parser.parseFormInfo(
      fixture('egudut-transcript-shell.sample.html'), renderUrl);
    assert.equal(sample.stepId, '1234567');
    assert.equal(sample.csrfToken, 'sample-csrf-token');
    assert.equal(sample.renderUrl, renderUrl);

    const shellPath = Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-path"><script>var formStepId=0;</script>',
      'https://e.gdut.edu.cn/infoplus/form/1234567/render');
    assert.equal(shellPath.stepId, '1234567');
    assert.equal(shellPath.renderUrl, 'https://e.gdut.edu.cn/infoplus/form/1234567/render');

    const longId = '1234567890123456789012345678901234567890';
    const quoted = Parser.parseFormInfo(
      `<script>var formStepId = '${longId}';</script>` +
      `<meta content='csrf-long' itemprop='csrfToken'>`);
    assert.equal(quoted.stepId, longId);
    assert.equal(quoted.csrfToken, 'csrf-long');
    assert.equal(quoted.renderUrl, '');

    const doubleQuoted = Parser.parseFormInfo(
      '<script>window.formStepId = "246813579246813579";</script>' +
      '<meta name="csrfToken" content="csrf-name">');
    assert.equal(doubleQuoted.stepId, '246813579246813579');
    assert.equal(doubleQuoted.csrfToken, 'csrf-name');

    const stepIdAlias = Parser.parseFormInfo(
      '<script>var stepId = 13579;</script>' +
      '<input type="hidden" name="csrfToken" value="csrf-hidden">');
    assert.equal(stepIdAlias.stepId, '13579');
    assert.equal(stepIdAlias.csrfToken, 'csrf-hidden');

    const hiddenOrder = Parser.parseFormInfo(
      '<script>var formStepId = 97531;</script>' +
      `<input value='csrf-order' name='csrfToken' type='hidden'>`);
    assert.equal(hiddenOrder.csrfToken, 'csrf-order');

    const sameToken = Parser.parseFormInfo(
      '<script>var formStepId = 111;</script>' +
      '<meta itemprop="csrfToken" content="same-token">' +
      '<input type="hidden" name="csrfToken" value="same-token">');
    assert.equal(sameToken.csrfToken, 'same-token');

    const zeroFallback = Parser.parseFormInfo(
      '<meta content="csrf-x" itemprop="csrfToken">' +
      '<script>var formStepId = 0;</script>',
      'https://e.gdut.edu.cn/infoplus/form/7654321/render');
    assert.equal(zeroFallback.stepId, '7654321');
    assert.equal(zeroFallback.csrfToken, 'csrf-x');

    const longUrlId = '987654321098765432109876543210987654';
    const longFallback = Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-url">' +
      '<script>var formStepId = 0;</script>',
      `https://e.gdut.edu.cn/infoplus/form/${longUrlId}/render?from=start`);
    assert.equal(longFallback.stepId, longUrlId);

    assert.equal(Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x"><script>var formStepId = 0;</script>',
      'https://e.gdut.edu.cn/infoplus/form/0/render'), null);
    assert.equal(Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x"><script>var formStepId = 0;</script>'), null);
    assert.equal(Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<input type="text" name="csrfToken" value="visible">'), null,
    '非隐藏 input 不作为校验依据');

    assert.equal(Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<script>var formStepId = 111;<\/script>',
      'https://e.gdut.edu.cn/infoplus/form/222/render'), null,
    '表单步骤与 URL 渲染步骤冲突时拒绝');
    assert.equal(Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<script>var formStepId = 111;</script><script>var formStepId = 222;</script>'), null,
    '多个步骤声明冲突时拒绝');
    assert.equal(Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<meta name="csrfToken" content="csrf-y">' +
      '<script>var formStepId = 111;</script>'), null,
    '多个校验值冲突时拒绝');
    assert.equal(Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-x">' +
      '<input type="hidden" name="csrfToken" value="csrf-y">' +
      '<script>var formStepId = 111;</script>'), null,
    'meta 与隐藏 input 校验值冲突时拒绝');

    const sameConflictSources = Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-z">' +
      '<script>var formStepId = 111;</script><script>var formStepId = 111;</script>',
      'https://e.gdut.edu.cn/infoplus/form/111/render?next=/infoplus/form/222/render');
    assert.equal(sameConflictSources.stepId, '111');
    assert.equal(sameConflictSources.csrfToken, 'csrf-z');

    const nonNumericStep = Parser.parseFormInfo(
      '<meta name="csrfToken" content="csrf-z">' +
      '<script>var formStepId = 111abc;</script>',
      'https://e.gdut.edu.cn/infoplus/form/333/render');
    assert.equal(nonNumericStep.stepId, '333');
  }],

  ['成绩单壳页：staticRenderPath 仅接受明确的静态本站渲染路径', async () => {
    const Parser = createParser();

    assert.equal(Parser.staticRenderPath(
      '<meta http-equiv="refresh" content="0;url=/infoplus/form/1234567/render">'),
    '/infoplus/form/1234567/render');
    assert.equal(Parser.staticRenderPath(
      "<meta content='5; URL=https://e.gdut.edu.cn/infoplus/form/7654321/render' http-equiv='refresh'>"),
    '/infoplus/form/7654321/render');
    assert.equal(Parser.staticRenderPath(
      '<meta http-equiv="refresh" content="0; url=&quot;/infoplus/form/55/render&quot;">'),
    '/infoplus/form/55/render');
    assert.equal(Parser.staticRenderPath(
      "<script>window.location.href = '/infoplus/form/123/render';</script>"),
    '/infoplus/form/123/render');
    assert.equal(Parser.staticRenderPath(
      '<script>location.href = "https://e.gdut.edu.cn/infoplus/form/456/render";</script>'),
    '/infoplus/form/456/render');
    assert.equal(Parser.staticRenderPath(
      "<script>window.location = '/infoplus/form/789/render';</script>"),
    '/infoplus/form/789/render');
    assert.equal(Parser.staticRenderPath(
      '<script>location.replace("/infoplus/form/321/render");</script>'),
    '/infoplus/form/321/render');
    assert.equal(Parser.staticRenderPath(
      "<script>document.location.assign('https://e.gdut.edu.cn/infoplus/form/654/render');</script>"),
    '/infoplus/form/654/render');

    assert.equal(Parser.staticRenderPath(
      '<meta http-equiv="refresh" content="0;url=/infoplus/form/123/render">' +
      "<script>window.location.href = '/infoplus/form/123/render';</script>"),
    '/infoplus/form/123/render', '相同目标的重复静态证据允许');

    assert.equal(Parser.staticRenderPath(
      '<meta http-equiv="refresh" content="0;url=/infoplus/form/123/render">' +
      "<script>location.href = '/infoplus/form/456/render';</script>"), '',
    '不同静态目标存在歧义');
    assert.equal(Parser.staticRenderPath(
      '<meta http-equiv="refresh" content="0;url=/infoplus/form/123/render">' +
      "<script>location.href = 'https://evil.example.com/infoplus/form/123/render';</script>"), '',
    '有效目标混入外域跳转时拒绝');
    assert.equal(Parser.staticRenderPath(
      '<meta http-equiv="refresh" content="0;url=/infoplus/form/123/render">' +
      '<meta http-equiv="refresh" content="0;url=/infoplus/form/456/render">'), '',
    '多个 meta refresh 目标冲突');

    const invalidTargets = [
      '',
      '<html><body>loading</body></html>',
      '<script>location.href = nextUrl;</script>',
      "<script>location.href = '/infoplus/form/123/render' + id;</script>",
      '<meta http-equiv="refresh" content="0;url=https://evil.example.com/infoplus/form/123/render">',
      '<meta http-equiv="refresh" content="0;url=http://e.gdut.edu.cn/infoplus/form/123/render">',
      "<script>location.href = '//e.gdut.edu.cn/infoplus/form/123/render';</script>",
      "<script>location.href = 'https://e.gdut.edu.cn:444/infoplus/form/123/render';</script>",
      "<script>location.href = 'https://user@e.gdut.edu.cn/infoplus/form/123/render';</script>",
      "<script>location.href = 'https://e.gdut.edu.cn.evil.com/infoplus/form/123/render';</script>",
      "<script>location.href = '/infoplus/form/0/render';</script>",
      "<script>location.href = '/infoplus/form/abc/render';</script>",
      "<script>location.href = '/infoplus/form/123/render/extra';</script>",
      "<script>location.href = '/infoplus/form/123/render?x=1';</script>",
      "<script>location.href = '/infoplus/login';</script>",
      "<script>location.href = 'javascript:location.href=\"/infoplus/form/123/render\"';</script>",
      "<script>location.href = 'infoplus/form/123/render';</script>",
      '<meta http-equiv="refresh" content="0;refresh">'
    ];
    for (const html of invalidTargets) {
      assert.equal(Parser.staticRenderPath(html), '', html);
    }

    global.__egudutShellExecuted = false;
    try {
      const html = '<script>global.__egudutShellExecuted = true;' +
        "window.location.href = '/infoplus/form/123/render';</script>";
      assert.equal(Parser.staticRenderPath(html), '/infoplus/form/123/render');
      assert.equal(global.__egudutShellExecuted, false, '解析器不得执行页面脚本');
    } finally {
      delete global.__egudutShellExecuted;
    }
  }]
];

async function runStandalone() {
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
  const timeoutMs = Number(process.env.OFFLINE_TEST_TIMEOUT_MS || 5000);
  for (const [name, run] of selected) {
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
  console.log(`\n${selected.length - failed} passed, ${failed} failed`);
  if (failed > 0) {
    process.exitCode = 1;
  }
}

module.exports = { tests };

if (require.main === module) {
  runStandalone().catch((error) => {
    console.error(error);
    process.exitCode = 1;
  });
}
