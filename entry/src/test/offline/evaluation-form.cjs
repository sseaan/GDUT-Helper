'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { createLoader, MAIN_ETS } = require('./harness.cjs');

function makeItem(over) {
  const base = {
    pdm: 'P1',
    wjdm: 'W1',
    term: '202601',
    targetType: '1',
    evalType: '2',
    targetId: 'DX1',
    targetCode: 'BH1',
    targetName: '张三',
    teacherName: '张三',
    coursePlatformId: 'KCPT1',
    courseName: '高等数学（上）',
    linkCode: 'JH1',
    linkName: '理论课',
    scheduleType: '',
    requireImpression: false,
    impressionRatio: 0,
    impressionLabel: '',
    hasComment: false,
    commentLabel: '',
    questionnaireType: '1',
    surveyIndicator: '',
    evaluatedCount: 0,
    evaluated: false
  };
  return Object.assign(base, over || {});
}

function realEntryHtml() {
  return `<html><body>
<script>
var row = { pdm: "P1", wjdm: "W1", xnxqdm: "202601" };
var item = { href: 'xswjxx!pjTea.action?' + encodeURI($.param(row)) };
</script>
<a href="xswjxx!teaList.action">刷新</a>
</body></html>`;
}

function fiveByFiveFormHtml() {
  const ratios = [100, 80, 60, 40, 20];
  const questions = [];
  for (let q = 1; q <= 5; q++) {
    const options = ratios.map((ratio, index) => ({
      wtxmid: `o${q}_${index + 1}`,
      wtid: `q${q}`,
      px: index + 1,
      wtxmmc: `选项${index + 1}`,
      fzbl: ratio
    }));
    questions.push({
      wtid: `q${q}`,
      wtdm: `T${q}`,
      number: q,
      wtnr: `题目${q}`,
      wtlx: '1',
      fz: 20,
      wtxm: options
    });
  }
  return `<html><body>
<script>
var wt = ${JSON.stringify(questions)};
var saveUrl = "xswjxx!savePj.action";
</script>
</body></html>`;
}

function expectedRowQuery(row, item) {
  const pairs = [];
  let hasPdm = false;
  let hasWjdm = false;
  for (const key of Object.keys(row)) {
    let value = row[key];
    if (key === 'pdm' && item.pdm) {
      value = item.pdm;
      hasPdm = true;
    } else if (key === 'pdm') {
      hasPdm = true;
    } else if (key === 'wjdm' && item.wjdm) {
      value = item.wjdm;
      hasWjdm = true;
    } else if (key === 'wjdm') {
      hasWjdm = true;
    }
    pairs.push(`${encodeURIComponent(key)}=${encodeURIComponent(value)}`);
  }
  const head = [];
  if (!hasPdm && item.pdm) {
    head.push(`pdm=${encodeURIComponent(item.pdm)}`);
  }
  if (!hasWjdm && item.wjdm) {
    head.push(`wjdm=${encodeURIComponent(item.wjdm)}`);
  }
  return encodeURI(head.concat(pairs).join('&'));
}

function createEnv(handler, options) {
  const settings = options || {};
  const loader = createLoader();
  const calls = [];
  const auth = {
    autoLoginCalls: 0,
    autoLoginResult: true,
    beforeAutoLogin: null,
    autoLoginForces: []
  };
  let sessionRef = null;
  const http = {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      let headersListener = null;
      return {
        on(name, callback) {
          if (name === 'headersReceive') {
            headersListener = callback;
          }
        },
        destroy() {},
        async request(url, requestOptions) {
          const call = {
            url: url,
            method: requestOptions.method,
            header: requestOptions.header || {},
            body: requestOptions.extraData || '',
            maxRedirects: requestOptions.maxRedirects,
            usingCache: requestOptions.usingCache
          };
          calls.push(call);
          const raw = await handler(call);
          if (raw && raw.throwHeaders) {
            if (typeof headersListener === 'function') {
              headersListener(raw.throwHeaders);
            }
            throw new Error('simulated 302 transport exception');
          }
          const response = {
            responseCode: raw.responseCode,
            header: raw.header || {},
            cookies: raw.cookies || '',
            result: raw.result || ''
          };
          if (typeof headersListener === 'function') {
            headersListener(response.header);
          }
          return response;
        }
      };
    }
  };
  loader.provide('@kit.NetworkKit', { http });
  loader.mock('services/jxfw/CasLoginService', {
    CasLoginService: {
      async autoLogin(force = false) {
        auth.autoLoginCalls++;
        auth.autoLoginForces.push(force);
        if (typeof auth.beforeAutoLogin === 'function') {
          auth.beforeAutoLogin(sessionRef ? sessionRef.getCookie() : '');
        }
        if (auth.autoLoginResult && sessionRef) {
          sessionRef.setCookie('JSESSIONID=renewed', '3124000000');
        }
        return auth.autoLoginResult;
      }
    }
  });
  const previous = global.AppStorage;
  const store = new Map();
  global.AppStorage = {
    get(key) { return store.get(key); },
    setOrCreate(key, value) { store.set(key, value); }
  };
  const { JxfwSession } = loader.load('services/jxfw/JxfwSession');
  sessionRef = JxfwSession;
  if (settings.initialCookie === false) {
    JxfwSession.clear();
  } else {
    JxfwSession.setCookie('JSESSIONID=test-cookie', '3124000000');
  }
  const { EvaluationHttpClient } = loader.load('services/evaluation/EvaluationClient');
  const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
  const { EvaluationLogic } = loader.load('services/evaluation/EvaluationLogic');
  const { EvaluationPresets } = loader.load('services/evaluation/EvaluationModels');
  return {
    loader: loader,
    calls: calls,
    auth: auth,
    JxfwSession: JxfwSession,
    EvaluationHttpClient: EvaluationHttpClient,
    EvaluationParser: EvaluationParser,
    EvaluationLogic: EvaluationLogic,
    EvaluationPresets: EvaluationPresets,
    restore() {
      if (previous === undefined) {
        delete global.AppStorage;
      } else {
        global.AppStorage = previous;
      }
    }
  };
}

function okResponse(result) {
  return { responseCode: 200, result: result, header: {} };
}

function makeSubmission(env, item, form) {
  const answers = env.EvaluationLogic.buildPresetAnswers(form, env.EvaluationPresets.EXCELLENT);
  return {
    item: item,
    selectedOptionIds: answers,
    impressionScore: 98,
    comment: '评语',
    scoreReason: ''
  };
}

const tests = [
  ['教评问卷：真实入口只出现 pjTea 且无 savePj 时页面线索不报错', async () => {
    const loader = createLoader();
    loader.provide('@kit.AbilityKit', { common: {} });
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const html = `<html><body>
      <script>
        var row = { pdm: "P1", wjdm: "W1" };
        var link = { href: 'xswjxx!pjTea.action?' + encodeURI($.param(row)) };
      </script>
    </body></html>`;
    const hints = EvaluationParser.parsePageHints(html);
    assert.equal(hints.questionnairePath, '/xswjxx!pjTea.action');
    assert.equal(hints.submitPath, '');
    assert.equal(hints.validatePath, '');
    assert.ok(hints.urls.some((url) => url.toLowerCase().includes('xswjxx!pjtea.action')));
    assert.equal(EvaluationParser.isTrustedQuestionnaireTarget(
      '/xswjxx!pjTea.action?pdm=P1&wjdm=W1'), true);
    assert.equal(EvaluationParser.isTrustedQuestionnaireTarget(
      'https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?pdm=P1'), true);
    assert.equal(EvaluationParser.isTrustedQuestionnaireTarget(
      'https://evil.example/xswjxx!pjTea.action?pdm=P1'), false);
    assert.equal(EvaluationParser.isTrustedQuestionnaireTarget(
      '/xswjxx!savePj.action?pdm=P1'), false);
  }],

  ['教评问卷：真实 pjTea 入口按原始 row 构造 encodeURI($.param(row)) 并解析问卷', async () => {
    const formHtml = fiveByFiveFormHtml();
    const env = createEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(realEntryHtml());
      }
      if (call.url.startsWith('https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?')) {
        return okResponse(formHtml);
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const rawFields = {
        pdm: 'P1',
        wjdm: 'W1',
        xnxqdm: '202601',
        pjdxlxdm: '',
        pjlxdm: '2',
        pjdxdm: 'DX1',
        pjdxbh: 'BH1',
        kcptdm: '',
        jxhjdm: 'JH 1&2',
        kcmc: '高等数学（上）',
        jsxm: '张三',
        emptyTail: '',
        note: 'a=b+c/d?e#f'
      };
      const item = makeItem({ rawFields: rawFields });
      const client = new env.EvaluationHttpClient();
      const formText = await client.fetchForm(item);
      assert.equal(env.calls.length, 2);
      const entryCall = env.calls[0];
      assert.equal(entryCall.method, 'GET');
      assert.ok(entryCall.url.endsWith('/xswjxx!teaList.action'));
      assert.equal(entryCall.maxRedirects, 0);
      assert.equal(entryCall.usingCache, false);
      const formCall = env.calls[1];
      assert.equal(formCall.method, 'GET');
      assert.equal(formCall.maxRedirects, 0);
      assert.equal(formCall.usingCache, false);
      assert.equal(formCall.url,
        `https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?${expectedRowQuery(rawFields, item)}`);
      const query = formCall.url.substring(formCall.url.indexOf('?') + 1);
      assert.ok(query.includes('pdm=P1&wjdm=W1'));
      assert.ok(query.includes('pjdxlxdm='));
      assert.ok(query.includes('emptyTail='));
      assert.ok(query.includes(`jsxm=${encodeURIComponent(encodeURIComponent('张三'))}`));
      assert.ok(!query.includes('张三'));
      assert.ok(env.calls.every((call) => !call.url.includes('savePj.action')));

      const form = env.EvaluationParser.parseForm(formText, item);
      assert.equal(form.questions.length, 5);
      for (let q = 0; q < 5; q++) {
        const question = form.questions[q];
        assert.equal(question.id, `q${q + 1}`);
        assert.equal(question.code, `T${q + 1}`);
        assert.equal(question.weight, 20);
        assert.equal(question.options.length, 5);
        assert.deepEqual(question.options.map((option) => option.ratio),
          [100, 80, 60, 40, 20]);
        assert.deepEqual(question.options.map((option) => option.order), [1, 2, 3, 4, 5]);
        assert.equal(question.options[0].id, `o${q + 1}_1`);
      }
    } finally {
      env.restore();
    }
  }],

  ['教评问卷：原始 row 缺失 pdm/wjdm 时仍用目标项补齐且保留空字段', async () => {
    const env = createEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(realEntryHtml());
      }
      return okResponse(fiveByFiveFormHtml());
    });
    try {
      const rawFields = {
        xnxqdm: '202601',
        emptyField: '',
        pjdlx: '空值之后'
      };
      const item = makeItem({ pdm: 'P9', wjdm: 'W9', rawFields: rawFields });
      const client = new env.EvaluationHttpClient();
      await client.fetchForm(item);
      const formCall = env.calls[1];
      assert.equal(formCall.url,
        `https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?${expectedRowQuery(rawFields, item)}`);
      const query = formCall.url.substring(formCall.url.indexOf('?') + 1);
      assert.ok(query.startsWith('pdm=P9&wjdm=W9&xnxqdm=202601&emptyField=&'));
    } finally {
      env.restore();
    }
  }],

  ['教评 HTTP：无会话冷启动先认证、失败不发请求，读取 401 仅重新认证一次', async () => {
    const noLoginEnv = createEnv(async () => okResponse(realEntryHtml()),
      { initialCookie: false });
    noLoginEnv.auth.autoLoginResult = false;
    try {
      const client = new noLoginEnv.EvaluationHttpClient();
      await assert.rejects(client.fetchTeaListPage(), (error) =>
        error && error.kind === 'SESSION');
      assert.equal(noLoginEnv.auth.autoLoginCalls, 1);
      assert.deepEqual(noLoginEnv.auth.autoLoginForces, [true]);
      assert.equal(noLoginEnv.calls.length, 0);
    } finally {
      noLoginEnv.restore();
    }

    const coldEnv = createEnv(async (call) => {
      assert.ok(call.header.Cookie.includes('JSESSIONID=renewed'));
      return okResponse(realEntryHtml());
    }, { initialCookie: false });
    try {
      const client = new coldEnv.EvaluationHttpClient();
      const entry = await client.fetchTeaListPage();
      assert.ok(entry.includes('pjTea.action'));
      assert.equal(coldEnv.auth.autoLoginCalls, 1);
      assert.deepEqual(coldEnv.auth.autoLoginForces, [true]);
      assert.equal(coldEnv.calls.length, 1);
      assert.equal(coldEnv.calls[0].usingCache, false);
      assert.equal(coldEnv.calls[0].maxRedirects, 0);
    } finally {
      coldEnv.restore();
    }

    let attempts = 0;
    const retryEnv = createEnv(async () => {
      attempts++;
      if (attempts === 1) {
        return { responseCode: 401, result: '', header: {} };
      }
      return okResponse(JSON.stringify({ rows: [] }));
    });
    try {
      const client = new retryEnv.EvaluationHttpClient();
      const raw = await client.fetchItemPage('202601', 1, 50);
      assert.equal(retryEnv.auth.autoLoginCalls, 1);
      assert.deepEqual(retryEnv.auth.autoLoginForces, [true]);
      assert.equal(retryEnv.calls.length, 2);
      assert.equal(retryEnv.calls[1].header.Cookie, 'JSESSIONID=renewed');
      assert.deepEqual(retryEnv.EvaluationParser.parseItems(raw, '202601'), []);
    } finally {
      retryEnv.restore();
    }

    const twiceEnv = createEnv(async () => ({ responseCode: 401, result: '', header: {} }));
    try {
      const client = new twiceEnv.EvaluationHttpClient();
      await assert.rejects(client.fetchItemPage('202601', 1, 50), (error) =>
        error && error.kind === 'SESSION');
      assert.equal(twiceEnv.auth.autoLoginCalls, 1);
      assert.equal(twiceEnv.calls.length, 2);
    } finally {
      twiceEnv.restore();
    }
  }],

  ['教评 HTTP：兼容 headersReceive 抛异常的 302 登录跳转，写入不重登不重试', async () => {
    let entryRequested = 0;
    const env = createEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        entryRequested++;
        if (entryRequested === 1) {
          return {
            throwHeaders: {
              Location: 'https://authserver.gdut.edu.cn/authserver/login?service=https%3A%2F%2Fjxfw.gdut.edu.cn%2F'
            }
          };
        }
        return okResponse(realEntryHtml());
      }
      if (call.url.startsWith('https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?')) {
        return okResponse(fiveByFiveFormHtml());
      }
      if (call.url.endsWith('/xswjxx!savePj.action')) {
        return { responseCode: 401, result: '', header: {} };
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new env.EvaluationHttpClient();
      const item = makeItem();
      const formText = await client.fetchForm(item);
      assert.equal(env.calls.length, 3);
      assert.equal(env.calls[0].method, 'GET');
      assert.equal(env.calls[1].method, 'GET');
      assert.equal(env.calls[1].header.Cookie, 'JSESSIONID=renewed');
      assert.equal(env.auth.autoLoginCalls, 1);
      assert.deepEqual(env.auth.autoLoginForces, [true]);
      const form = env.EvaluationParser.parseForm(formText, item);
      const submission = makeSubmission(env, item, form);

      const beforeWrite = env.calls.length;
      await assert.rejects(client.submitEvaluation(form, submission), (error) =>
        error && error.kind === 'SESSION' && error.message.includes('核对'));
      assert.equal(env.calls.length, beforeWrite + 1);
      assert.equal(env.calls[beforeWrite].method, 'POST');
      assert.ok(env.calls[beforeWrite].url.endsWith('/xswjxx!savePj.action'));
      assert.equal(env.calls[beforeWrite].usingCache, false);
      assert.equal(env.auth.autoLoginCalls, 1);
    } finally {
      env.restore();
    }

    const write302Env = createEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(realEntryHtml());
      }
      if (call.url.startsWith('https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?')) {
        return okResponse(fiveByFiveFormHtml());
      }
      if (call.url.endsWith('/xswjxx!savePj.action')) {
        return {
          throwHeaders: {
            Location: 'https://authserver.gdut.edu.cn/authserver/login'
          }
        };
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new write302Env.EvaluationHttpClient();
      const item = makeItem();
      const formText = await client.fetchForm(item);
      const form = write302Env.EvaluationParser.parseForm(formText, item);
      const submission = makeSubmission(write302Env, item, form);
      const beforeWrite = write302Env.calls.length;
      await assert.rejects(client.submitEvaluation(form, submission), (error) =>
        error && error.kind === 'SESSION' && error.message.includes('核对'));
      assert.equal(write302Env.calls.length, beforeWrite + 1);
      assert.equal(write302Env.calls[beforeWrite].method, 'POST');
      assert.equal(write302Env.auth.autoLoginCalls, 0);
    } finally {
      write302Env.restore();
    }
  }],

  ['教评 HTTP：GET 白名单仅限同源只读问卷路径，拒绝外域与写入跳转', async () => {
    async function fetchWithRedirect(location) {
      let redirected = false;
      const env = createEnv(async (call) => {
        if (call.url.endsWith('/xswjxx!teaList.action')) {
          return okResponse(realEntryHtml());
        }
        if (call.url.startsWith('https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?')) {
          if (!redirected) {
            redirected = true;
            return { responseCode: 302, result: '', header: { Location: location } };
          }
          return okResponse(fiveByFiveFormHtml());
        }
        if (call.url === 'https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?pdm=P1&wjdm=W1') {
          return okResponse(fiveByFiveFormHtml());
        }
        return { responseCode: 404, result: '', header: {} };
      });
      try {
        const client = new env.EvaluationHttpClient();
        const item = makeItem();
        let text = '';
        let error = null;
        try {
          text = await client.fetchForm(item);
        } catch (caught) {
          error = caught;
        }
        return { text, error, calls: env.calls };
      } finally {
        env.restore();
      }
    }

    const evil = await fetchWithRedirect(
      'https://evil.example/xswjxx!pjTea.action?pdm=P1&wjdm=W1');
    assert.ok(evil.error && evil.error.kind === 'PROTOCOL');
    assert.equal(evil.calls.length, 2);
    assert.ok(evil.calls.every((call) => call.url.startsWith('https://jxfw.gdut.edu.cn/')));

    const write = await fetchWithRedirect('/xswjxx!savePj.action?pdm=P1&wjdm=W1');
    assert.ok(write.error && write.error.kind === 'PROTOCOL');
    assert.equal(write.calls.length, 2);
    assert.ok(write.calls.every((call) => !call.url.includes('savePj.action')));

    const read = await fetchWithRedirect(
      '/xswjxx!pjTea.action?pdm=P1&wjdm=W1');
    assert.equal(read.error, null);
    assert.ok(read.text.includes('var wt'));
    assert.equal(read.calls.length, 3);
    assert.equal(read.calls[2].url,
      'https://jxfw.gdut.edu.cn/xswjxx!pjTea.action?pdm=P1&wjdm=W1');
  }],

  ['教评页面视觉约束：无官方入口、均衡三栏年学期统计、大标题实时分、快捷填充、换行选项、固定提交与键盘避让', () => {
    const source = fs.readFileSync(
      path.join(MAIN_ETS, 'pages/evaluation/EvaluationPage.ets'), 'utf8');
    const slice = (startMarker, endMarker) => {
      const start = source.indexOf(startMarker);
      assert.ok(start >= 0, `缺少 ${startMarker}`);
      const end = source.indexOf(endMarker, start + startMarker.length);
      assert.ok(end > start, `缺少 ${endMarker}`);
      return source.slice(start, end);
    };

    // 不再展示官方入口卡片/按钮或外部跳转入口。
    assert.equal(source.includes('官方入口'), false);
    assert.equal(source.includes('openOfficial'), false);
    assert.equal(source.includes('startAbility'), false);
    assert.equal(source.includes('WORK_STUDY_OFFICIAL_PORTAL_URL'), false);
    assert.equal(/\bWant\b/.test(source), false);

    // EvalStat 两行统计（值在上、标签在下），支持紧凑字号；主页面三栏严格等宽居中，
    // 以年区间 + 学期标签展示，并使用细分隔线与对称留白。
    const stat = slice('struct EvalStat {', 'struct EvalOptionItem {');
    const statValue = stat.indexOf('Text(this.value)');
    const statLabel = stat.indexOf('Text(this.label)');
    assert.ok(statValue >= 0 && statLabel > statValue,
      'EvalStat 应先显示值再显示标签两行');
    assert.ok(stat.includes('Column({ space: 2 })'));
    assert.ok(stat.includes('@Prop compact: boolean = false;'));
    assert.ok(stat.includes('.fontSize(this.compact ? AppTheme.FONT_BODY : 18)'));
    assert.ok(stat.includes('.lineHeight(this.compact ? 20 : 24)'));
    assert.ok(stat.includes('.fontColor(this.brandTextColor)'));
    assert.ok(stat.includes('.fontColor(AppTheme.TEXT_SECONDARY)'));
    assert.match(source,
      /EvalStat\(\{\s*label:\s*this\.termHalfLabel\(\),\s*value:\s*this\.termYearText\(\),\s*compact:\s*true\s*\}\)/);
    const firstStatAt = source.indexOf("EvalStat({ label: '待评'");
    assert.ok(firstStatAt >= 0, '缺少待评统计项');
    const statCardStart = source.lastIndexOf('Row() {', firstStatAt);
    assert.ok(statCardStart >= 0, '缺少顶部统计卡 Row');
    const statCardEnd = source.indexOf('Row({ space: 10 }) {', firstStatAt);
    assert.ok(statCardEnd > firstStatAt, '缺少统计卡后的操作行');
    const statCard = source.slice(statCardStart, statCardEnd);
    assert.equal((statCard.match(/EvalStat\(/g) || []).length, 3);
    assert.equal((statCard.match(/\.layoutWeight\(1\)/g) || []).length, 3,
      '三个统计栏应严格等权重');
    assert.equal((statCard.match(/\.alignItems\(HorizontalAlign\.Center\)/g) || []).length, 3,
      '三个统计栏应各自居中');
    assert.equal((statCard.match(/Divider\(\)\s*\.vertical\(true\)/g) || []).length, 2,
      '三栏之间应有两条垂直细分隔线');
    assert.ok(statCard.includes('.color(AppTheme.DIVIDER)'));
    assert.ok(statCard.includes('.strokeWidth(0.5)'));
    assert.ok(statCard.includes('.padding({ left: 12, right: 12, top: 14, bottom: 14 })'));
    assert.ok(statCard.includes(".backgroundColor($r('app.color.profile_card_bg'))"));
    assert.ok(statCard.includes('.backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)'));
    assert.ok(statCard.includes(".border({ width: 0.5, color: '#66FFFFFF' })"));
    assert.ok(statCard.includes('.borderRadius(AppTheme.CARD_RADIUS)'));
    assert.equal(statCard.includes('刷新'), false, '统计卡内不应有手动刷新入口');
    assert.equal(statCard.includes('onClick'), false, '统计卡不应包含可点击刷新入口');
    const termYear = slice('private termYearText(): string {',
      'private termHalfLabel(): string {');
    assert.ok(termYear.includes('return `${year}–${year + 1}`;'));
    const termHalf = slice('private termHalfLabel(): string {',
      'private detailSubtitle(): string {');
    assert.ok(termHalf.includes(
      "return code.substring(4) === '01' ? '第一学期' : '第二学期';"));

    const detail = slice('detailSheet() {', 'batchSheet() {');

    // 参考图大标题（26vp Bold）与实时 score pill。
    assert.match(detail,
      /Text\(this\.activeItem\.courseName\)\s+\.fontSize\(26\)\s+\.fontWeight\(FontWeight\.Bold\)/);
    const scoreMethod = slice('private currentScoreText(): string {',
      'private termYearText(): string {');
    assert.ok(scoreMethod.includes('this.answers.size === 0'));
    assert.ok(scoreMethod.includes("return '--';"));
    assert.ok(scoreMethod.includes(
      'EvaluationLogic.computeScore(this.form, this.answers)'));
    const pillStart = detail.indexOf('Row({ space: 1 })');
    assert.ok(pillStart >= 0, '缺少 score pill 行');
    const pillEnd = detail.indexOf('.alignItems(VerticalAlign.Center)', pillStart);
    assert.ok(pillEnd > pillStart);
    const pill = detail.slice(pillStart, pillEnd);
    assert.ok(pill.includes('Text(this.currentScoreText())'));
    assert.ok(pill.includes('if (this.currentScoreText() !== \'--\')'));
    assert.ok(pill.includes("Text('分')"));
    assert.ok(pill.includes('.height(30)'));
    assert.ok(pill.includes(
      '.backgroundColor(ThemeColor.alpha(this.brandColor, 0.14))'));
    assert.ok(pill.includes('.borderRadius(15)'));

    // 快捷填充：详情头部展示预设行，点击应用预设答案与默认印象分。
    const presetRow = slice('detailPresetRow() {', 'batchPresetRow() {');
    assert.ok(presetRow.includes('ForEach(EvaluationPresets.ALL'));
    assert.ok(presetRow.includes('onSelect: () => this.applyPreset(preset)'));
    assert.ok(detail.includes('this.detailPresetRow()'));
    const applyPreset = slice('private applyPreset(preset: EvalPreset): void {',
      'private selectOption(');
    assert.ok(applyPreset.includes(
      'this.answers = EvaluationLogic.buildPresetAnswers(this.form, preset);'));
    assert.ok(applyPreset.includes(
      'this.impressionScore = preset.impressionDefault;'));

    // 横排 wrap 选项。
    const question = slice('questionBlock(question: EvalQuestion, displayNumber: number) {',
      'submitButton() {');
    const flexStart = question.indexOf('Flex({');
    const flexEnd = question.indexOf('}) {', flexStart);
    assert.ok(flexStart >= 0 && flexEnd > flexStart);
    const flexProps = question.slice(flexStart, flexEnd);
    assert.ok(flexProps.includes('direction: FlexDirection.Row'));
    assert.ok(flexProps.includes('wrap: FlexWrap.Wrap'));
    assert.ok(question.includes('ForEach(question.options'));
    assert.ok(question.includes('EvalOptionItem({'));
    assert.match(question, /Text\(`\$\{displayNumber\}\.\`\)/);
    assert.match(detail, /ForEach\(this\.form\.questions, \(question: EvalQuestion, index: number\) => \{\s*this\.questionBlock\(question, index \+ 1\)/);
    const optionItem = slice('struct EvalOptionItem {', 'struct EvalPresetText {');
    assert.ok(optionItem.includes('.backgroundColor(this.selected ? ThemeColor.alpha(this.brandColor, 0.16) : AppTheme.BG)'));
    assert.ok(optionItem.includes('.borderRadius(12)'));
    assert.ok(optionItem.includes('minHeight: 42'));
    assert.equal(optionItem.includes('.maxLines('), false);

    // 底部固定提交按钮：问卷 Scroll 占满剩余高度，提交按钮位于其后的页脚。
    const scrollAt = detail.indexOf('Scroll()');
    const scrollEnd = detail.indexOf('.scrollBar(BarState.Off)', scrollAt);
    assert.ok(scrollAt >= 0 && scrollEnd > scrollAt);
    assert.ok(detail.slice(scrollAt, scrollEnd).includes('.layoutWeight(1)'));
    const footerAt = detail.indexOf('Column({ space: 8 })', scrollEnd);
    assert.ok(footerAt > scrollEnd);
    const submitAt = detail.indexOf('this.submitButton()', footerAt);
    assert.ok(submitAt > footerAt);
    const submitBuilder = slice('submitButton() {', 'detailSheet() {');
    assert.ok(submitBuilder.includes('Button({ type: ButtonType.Capsule })'));
    assert.ok(submitBuilder.includes(".width('100%')"));
    assert.ok(submitBuilder.includes('.height(54)'));
    assert.ok(submitBuilder.includes('.borderRadius(27)'));
    assert.ok(submitBuilder.includes('this.confirmSingleSubmit()'));

    // 键盘避让：弹卡使用 RESIZE_ONLY。
    const bindAt = source.indexOf(
      '.bindSheet(this.showSheet, this.sheetContent(), {');
    assert.ok(bindAt >= 0);
    const bindEnd = source.indexOf('onDisappear:', bindAt);
    assert.ok(bindEnd > bindAt);
    assert.ok(source.slice(bindAt, bindEnd).includes(
      'keyboardAvoidMode: SheetKeyboardAvoidMode.RESIZE_ONLY'));

    // 无用户提交动作时不展示校验文案：更新文本不等于显示，只有提交校验失败才置 true。
    assert.ok(source.includes('@State showValidation: boolean = false;'));
    const updateValidation = slice('private updateValidationText(): void {',
      'private currentScoreText(): string {');
    assert.equal(updateValidation.includes('showValidation'), false);
    assert.equal((source.match(/this\.showValidation\s*=\s*true\s*;/g) || []).length, 1);
    const confirmSubmit = slice('private confirmSingleSubmit(): void {',
      'private async submitSingle(): Promise<void> {');
    const invalidBranch = confirmSubmit.slice(
      confirmSubmit.indexOf('if (!validation.valid)'));
    assert.ok(invalidBranch.includes('this.showValidation = true;'));
    const openDetail = slice('private openDetail(item: EvalItem): void {',
      'private async loadFormFor(item: EvalItem): Promise<void> {');
    assert.ok(openDetail.includes('this.showValidation = false;'));
    const loadForm = slice('private async loadFormFor(item: EvalItem): Promise<void> {',
      'private retryForm(): void {');
    assert.ok(loadForm.includes('this.showValidation = false;'));
    assert.ok(detail.slice(footerAt, submitAt).includes(
      'if (this.showValidation && this.validationText.length > 0)'));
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
