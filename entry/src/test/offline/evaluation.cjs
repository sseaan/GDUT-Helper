'use strict';

const assert = require('node:assert/strict');
const { createLoader } = require('./harness.cjs');

function pureLoader() {
  const loader = createLoader();
  loader.provide('@kit.AbilityKit', { common: {} });
  return loader;
}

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
    courseName: '高等数学',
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

function simulatorRow(pdm, over) {
  const base = {
    wjaplx: '1',
    pdm: pdm,
    xnxqdm: '202601',
    pjdxlxdm: '1',
    pjlxdm: '2',
    pjdxdm: 'DX' + pdm,
    pjdxmc: '张三',
    jxhjdm: 'JH1',
    pjdxbh: 'BH' + pdm,
    kcptdm: 'KCPT1',
    pjrs: 38,
    wjdm: 'W' + pdm,
    jxhjmc: '理论课',
    isyxf: '1',
    smzdf: '60',
    smzgf: '100',
    yxfbl: '10%',
    yxfmc: '印象分',
    isyjjy: '1',
    yjjymc: '评语',
    wjlx: '1',
    kcmc: '课程' + pdm,
    isdczbzl: '0',
    rownum_: 1
  };
  return Object.assign(base, over || {});
}

function finishedHtml(pdms, commentPdms) {
  const commented = JSON.stringify((commentPdms || ['DECOY']).map((pdm) => ({ pdm: pdm })));
  const active = JSON.stringify(pdms.map((pdm) => ({ pdm: pdm })));
  return `<html><body><script>
// var finished = JSON.parse('${commented}');
var finished = ${active};
</script></body></html>`;
}

function rawRow(pdm, over) {
  const base = {
    pdm: pdm,
    xnxqdm: '202601',
    pjdxlxdm: '1',
    pjlxdm: '2',
    pjdxdm: 'DX' + pdm,
    pjdxmc: '张三',
    jxhjdm: 'JH1',
    pjdxbh: 'BH' + pdm,
    kcptdm: 'KCPT1',
    wjdm: 'W' + pdm,
    jxhjmc: '理论课',
    isyxf: '1',
    yxfbl: '10%',
    isyjjy: '1',
    yjjymc: '评语',
    wjlx: '1',
    kcmc: '课程' + pdm,
    isdczbzl: '0'
  };
  return Object.assign(base, over || {});
}

function makeFormHtml(wt, wtxm) {
  return `<html><script>
${`var wt = ${JSON.stringify(JSON.stringify(wt))};`}
${`var wtxm = ${JSON.stringify(JSON.stringify(wtxm))};`}
</script></html>`;
}

function makeDirectFormHtml(wt, wtxm) {
  return `<html><script>
var wt = ${JSON.stringify(wt)};
var wtxm = ${JSON.stringify(wtxm)};
</script></html>`;
}

function makeQuestion(id, over) {
  return Object.assign({
    id: id,
    number: 1,
    title: '题目' + id,
    type: '1',
    weight: 50
  }, over || {});
}

function makeOption(id, questionId, over) {
  return Object.assign({
    id: id,
    questionId: questionId,
    order: 1,
    label: '选项' + id,
    ratio: 100
  }, over || {});
}

function makeSimpleForm(loader, item, over) {
  const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
  const html = over && over.direct
    ? makeDirectFormHtml(over.wt, over.wtxm)
    : makeFormHtml(over.wt, over.wtxm);
  return EvaluationParser.parseForm(html, item);
}

function createHttpEnv(handler) {
  const loader = createLoader();
  const calls = [];
  const http = {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      return {
        destroy() {},
        async request(url, options) {
          const call = {
            url: url,
            method: options.method,
            header: options.header || {},
            body: options.extraData || ''
          };
          calls.push(call);
          return await handler(call);
        }
      };
    }
  };
  loader.provide('@kit.NetworkKit', { http });
  const auth = {
    autoLoginCalls: 0,
    autoLoginResult: true,
    beforeAutoLogin: null,
    autoLoginForces: []
  };
  let sessionRef = null;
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
  JxfwSession.setCookie('JSESSIONID=test-cookie', '3124000000');
  const { EvaluationHttpClient } = loader.load('services/evaluation/EvaluationClient');
  const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
  const { EvaluationLogic } = loader.load('services/evaluation/EvaluationLogic');
  return {
    loader: loader,
    calls: calls,
    auth: auth,
    JxfwSession: JxfwSession,
    EvaluationHttpClient: EvaluationHttpClient,
    EvaluationParser: EvaluationParser,
    EvaluationLogic: EvaluationLogic,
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

function teaListsHtml() {
  return `<html><body>
<script>
var saveUrl = "xswjxx!savePj.action";
function openPj(pdm) { window.open("xswjxx!teaPj.action?pdm=" + pdm); }
</script>
<a href="xswjxx!teaList.action">刷新</a>
</body></html>`;
}

function formHtmlWithRawQuestions() {
  const wt = [
    { wtid: 'q1', wtdm: 'T1', number: 1, wtnr: '教学态度', wtlx: '1', fz: 50 },
    { wtid: 'q2', wtdm: 'T2', number: 2, wtnr: '课堂效果', wtlx: '1', fz: 50 }
  ];
  const wtxm = [
    { wtxmid: 'o1', wtid: 'q1', px: 1, wtxmmc: '满意', fzbl: '100%' },
    { wtxmid: 'o2', wtid: 'q1', px: 2, wtxmmc: '一般', fzbl: 60 },
    { wtxmid: 'o3', wtid: 'q2', px: 1, wtxmmc: '满意', fzbl: 100 },
    { wtxmid: 'o4', wtid: 'q2', px: 2, wtxmmc: '一般', fzbl: 60 }
  ];
  return makeFormHtml(wt, wtxm);
}

function createServiceLoader() {
  const loader = pureLoader();
  loader.mock('services/evaluation/EvaluationClient', {
    EvaluationHttpClient: class {}
  });
  return loader;
}

const tests = [
  ['教评逻辑：预设、精确 HALF_UP 计分与选项平局规则', async () => {
    const loader = pureLoader();
    const { EvaluationLogic } = loader.load('services/evaluation/EvaluationLogic');
    const { EvaluationPresets } = loader.load('services/evaluation/EvaluationModels');

    assert.deepEqual(EvaluationPresets.ALL.map((p) => [p.key, p.targetRatio, p.impressionDefault]), [
      ['EXCELLENT', 100, 98],
      ['GOOD', 80, 85],
      ['AVERAGE', 60, 70]
    ]);
    assert.equal(EvaluationLogic.questionScore(0.35, 50), 0.18);
    assert.equal(EvaluationLogic.questionScoreText(0.35, 50), '0.18');
    assert.equal(EvaluationLogic.questionScore(0.145, 100), 0.15);
    assert.equal(EvaluationLogic.questionScore(2.675, 100), 2.68);
    assert.equal(EvaluationLogic.questionScore(1.005, 100), 1.01);
    assert.equal(EvaluationLogic.questionScore(0.1, 33.33), 0.03);
    assert.equal(EvaluationLogic.questionScore(0, 100), 0);

    const opts = [
      { id: 'a', questionId: 'q', order: 1, label: 'A', ratio: 50 },
      { id: 'b', questionId: 'q', order: 2, label: 'B', ratio: 70 }
    ];
    assert.equal(EvaluationLogic.pickOption(opts, 60).id, 'b');
    const orderTie = [
      { id: 'a', questionId: 'q', order: 1, label: 'A', ratio: 80 },
      { id: 'b', questionId: 'q', order: 3, label: 'B', ratio: 80 }
    ];
    assert.equal(EvaluationLogic.pickOption(orderTie, 80).id, 'b');
    assert.equal(EvaluationLogic.pickOption([], 80), null);

    const form = {
      item: makeItem(),
      questions: [
        { id: 'q1', number: 1, title: 'Q1', type: '1', weight: 0.35, options: [
          { id: 'o1', questionId: 'q1', order: 1, label: 'O1', ratio: 50 },
          { id: 'o2', questionId: 'q1', order: 2, label: 'O2', ratio: 100 }
        ] },
        { id: 'q2', number: 2, title: 'Q2', type: '1', weight: 0.35, options: [
          { id: 'o3', questionId: 'q2', order: 1, label: 'O3', ratio: 50 }
        ] },
        { id: 'q3', number: 3, title: '开放题', type: '2', weight: 0, options: [] }
      ]
    };
    const presetAnswers = EvaluationLogic.buildPresetAnswers(form, EvaluationPresets.GOOD);
    assert.equal(presetAnswers.get('q1'), 'o2');
    assert.equal(presetAnswers.get('q2'), 'o3');
    assert.equal(presetAnswers.has('q3'), false);
    assert.equal(EvaluationLogic.computeScore(form, presetAnswers), 0.53);
    assert.equal(EvaluationLogic.computeScore(form, new Map([['q1', 'o1'], ['unknown', 'x']])), 0.18);
    assert.equal(EvaluationLogic.isComplete(form, presetAnswers), false);
    assert.equal(EvaluationLogic.isComplete({ item: makeItem(), questions: [] }, new Map()), false);
    const complete = new Map([['q1', 'o2'], ['q2', 'o3'], ['q3', 'o1']]);
    assert.equal(EvaluationLogic.isComplete(form, complete), false);
    const noOpen = { item: makeItem(), questions: form.questions.slice(0, 2) };
    assert.equal(EvaluationLogic.isComplete(noOpen, presetAnswers), true);
    assert.equal(EvaluationLogic.isComplete(noOpen, new Map([['q1', 'o2']])), false);
  }],

  ['教评逻辑：评分说明阈值、必填校验、提交字段与成绩课程匹配', async () => {
    const loader = pureLoader();
    const { EvaluationLogic } = loader.load('services/evaluation/EvaluationLogic');
    const { EvaluationPresets } = loader.load('services/evaluation/EvaluationModels');
    const item = makeItem({
      requireImpression: true,
      minScoreForReason: 60,
      maxScoreForReason: 100,
      hasComment: true
    });
    assert.equal(EvaluationLogic.requiresScoreReason(item, 59.9), true);
    assert.equal(EvaluationLogic.requiresScoreReason(item, 60), false);
    assert.equal(EvaluationLogic.requiresScoreReason(makeItem({
      minScoreForReason: 60
    }), 10), false);
    assert.equal(EvaluationLogic.requiresScoreReason(makeItem({
      maxScoreForReason: 100
    }), 10), false);

    const form = makeSimpleForm(loader, item, {
      wt: [
        makeQuestion('q1', { weight: 50, title: '问题一' }),
        makeQuestion('q2', { number: 2, weight: 50, title: '问题二' })
      ],
      wtxm: [
        makeOption('o1', 'q1', { ratio: 100, order: 1, label: '满意' }),
        makeOption('o2', 'q1', { ratio: 60, order: 2, label: '一般' }),
        makeOption('o3', 'q2', { ratio: 80, order: 1, label: '良好' }),
        makeOption('o4', 'q2', { ratio: 40, order: 2, label: '较差' })
      ]
    });
    const lowAnswers = new Map([['q1', 'o2'], ['q2', 'o4']]);
    const lowSub = {
      item: item,
      selectedOptionIds: lowAnswers,
      impressionScore: 70,
      comment: '',
      scoreReason: ''
    };
    let validation = EvaluationLogic.validateSubmission(form, lowSub);
    assert.equal(validation.valid, false);
    assert.equal(validation.requiresScoreReason, true);
    assert.ok(validation.errors.includes('当前评分低于要求，请填写评分说明'));

    lowSub.scoreReason = '原因是出勤问题';
    lowSub.impressionScore = 101;
    validation = EvaluationLogic.validateSubmission(form, lowSub);
    assert.equal(validation.valid, false);
    assert.ok(validation.errors.some((e) => e.includes('印象分')));
    lowSub.impressionScore = 70;

    const missing = {
      item: item,
      selectedOptionIds: new Map([['q1', 'o1']]),
      impressionScore: 70,
      comment: '',
      scoreReason: ''
    };
    validation = EvaluationLogic.validateSubmission(form, missing);
    assert.equal(validation.valid, false);
    assert.deepEqual(validation.missingQuestionIds, ['q2']);

    const answers = new Map([['q1', 'o1'], ['q2', 'o3']]);
    const goodSub = {
      item: item,
      selectedOptionIds: answers,
      impressionScore: 98,
      comment: '课堂很好',
      scoreReason: ''
    };
    validation = EvaluationLogic.validateSubmission(form, goodSub);
    assert.equal(validation.valid, true);
    assert.equal(validation.score, 90);

    const fields = EvaluationLogic.buildSubmitFields(form, goodSub);
    assert.deepEqual(fields, {
      pdm: 'P1',
      wjdm: 'W1',
      pjdxlxdm: '1',
      pjlxdm: '2',
      kcptdm: 'KCPT1',
      pjdxbh: 'BH1',
      pjdxdm: 'DX1',
      xnxqdm: '202601',
      pjdxmc: '张三',
      yxf: '98',
      jy: '课堂很好',
      pfsm: '',
      wtdms: '1,2',
      xmdmvals: 'o1,o3',
      xmmcs: '满意,良好',
      xzfzs: '50.00,40.00'
    });
    const encoded = EvaluationLogic.encodeForm(fields);
    assert.ok(encoded.startsWith('pdm=P1&wjdm=W1&pjdxlxdm=1&'));
    const parsed = new URLSearchParams(encoded);
    assert.equal(parsed.get('pjdxmc'), '张三');
    assert.equal(parsed.get('jy'), '课堂很好');
    assert.equal(parsed.get('pfsm'), '');
    assert.equal(parsed.get('xzfzs'), '50.00,40.00');

    const reasonedSub = {
      item: item,
      selectedOptionIds: answers,
      impressionScore: 98,
      comment: '课堂评语',
      scoreReason: '评分偏低说明'
    };
    const reasonedFields = EvaluationLogic.buildSubmitFields(form, reasonedSub);
    assert.equal(reasonedFields.jy, '课堂评语\n评分说明：评分偏低说明');
    assert.equal(reasonedFields.pfsm, '评分偏低说明');
    assert.equal(new URLSearchParams(EvaluationLogic.encodeForm(reasonedFields)).get('pfsm'),
      '评分偏低说明');
    assert.throws(() => EvaluationLogic.buildSubmitFields(form, {
      ...reasonedSub, item: makeItem({ pdm: 'P2' })
    }), /不一致/);

    const both = EvaluationLogic.composeSubmissionText({
      item: item,
      selectedOptionIds: answers,
      impressionScore: 98,
      comment: '评语',
      scoreReason: '评分说明'
    });
    assert.equal(both, '评语\n评分说明：评分说明');
    assert.equal(EvaluationLogic.composeSubmissionText({
      item: item,
      selectedOptionIds: answers,
      impressionScore: 98,
      comment: '同一段',
      scoreReason: '同一段'
    }), '同一段');

    const presetSub = EvaluationLogic.buildPresetSubmission(item, form, EvaluationPresets.AVERAGE, '批量评语');
    assert.equal(presetSub.impressionScore, 70);
    assert.equal(presetSub.scoreReason, '批量评语');

    const items = [
      makeItem({ pdm: 'A', courseName: '高等数学' }),
      makeItem({ pdm: 'B', courseName: '大学英语' }),
      makeItem({ pdm: 'C', courseName: '大学英语' })
    ];
    assert.equal(EvaluationLogic.resolveInitialCourse(items, '').status, 'EMPTY');
    assert.equal(EvaluationLogic.resolveInitialCourse(items, '不存在').status, 'NONE');
    assert.equal(EvaluationLogic.resolveInitialCourse(items, '高等数学').item.pdm, 'A');
    const multiple = EvaluationLogic.resolveInitialCourse(items, '大学英语');
    assert.equal(multiple.status, 'MULTIPLE');
    assert.equal(multiple.count, 2);
  }],

  ['教评解析：getTeaDataList 行字段映射、登录页与异常信封', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const raw = JSON.stringify({
      total: 3,
      rows: [
        rawRow('P1', { isyxf: 1, isyjjy: '1', ypcs: 0, sfyp: '否' }),
        rawRow('P2', { kcmc: '英语', pjdxmc: '李四', ypcs: 2, sfyp: '1' }),
        { pdm: '', kcmc: '无效行' }
      ]
    });
    const items = EvaluationParser.parseItems(raw, '202601');
    assert.equal(items.length, 2);
    const first = items[0];
    assert.equal(first.pdm, 'P1');
    assert.equal(first.wjdm, 'WP1');
    assert.equal(first.term, '202601');
    assert.equal(first.targetType, '1');
    assert.equal(first.evalType, '2');
    assert.equal(first.targetId, 'DXP1');
    assert.equal(first.targetCode, 'BHP1');
    assert.equal(first.targetName, '张三');
    assert.equal(first.teacherName, '张三');
    assert.equal(first.coursePlatformId, 'KCPT1');
    assert.equal(first.courseName, '课程P1');
    assert.equal(first.linkCode, 'JH1');
    assert.equal(first.linkName, '理论课');
    assert.equal(first.requireImpression, true);
    assert.equal(first.impressionRatio, 10);
    assert.equal(first.hasComment, true);
    assert.equal(first.commentLabel, '评语');
    assert.equal(first.questionnaireType, '1');
    assert.equal(first.evaluated, false);
    assert.equal(items[1].evaluated, true);
    assert.equal(items[1].evaluatedCount, 2);
    assert.equal(items[1].courseName, '英语');
    assert.equal(items[1].teacherName, '李四');

    assert.deepEqual(EvaluationParser.parseItems('{"rows":[]}', '202601'), []);
    assert.throws(() => EvaluationParser.parseItems('not-json'), (error) =>
      error && error.kind === 'PROTOCOL');
    assert.throws(() => EvaluationParser.parseItems('{}'), (error) =>
      error && error.kind === 'PROTOCOL');
    assert.equal(EvaluationParser.isLoginPage('<html>使用统一认证中心登录</html>'), true);
    assert.equal(EvaluationParser.isLoginPage('<html><script>var wt=[];</script></html>'), false);

    const dup = EvaluationParser.parseItems(JSON.stringify([
      rawRow('P1'), rawRow('P1', { kcmc: '重复' }), rawRow('P2')
    ]));
    assert.equal(dup.length, 2);
    assert.equal(dup[0].courseName, '课程P1');
  }],

  ['教评解析：问卷 wt/wtxm 双引号字符串与直接数组两种格式', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const item = makeItem();
    const wt = [
      { wtid: 'q1', wtdm: 'T1', number: 1, wtnr: '教学态度', wtlx: '1', fz: 50 },
      { wtid: 'q2', wtdm: 'T2', number: 2, wtnr: '课堂效果', wtlx: '1', fz: 50 }
    ];
    const wtxm = [
      { wtxmid: 'o1', wtid: 'q1', px: 1, wtxmmc: '满意', fzbl: '100%' },
      { wtxmid: 'o2', wtid: 'q1', px: 2, wtxmmc: '一般', fzbl: 60 },
      { wtxmid: 'o3', wtid: 'q2', px: 1, wtxmmc: '满意', fzbl: 80 }
    ];
    const fromString = EvaluationParser.parseForm(makeFormHtml(wt, wtxm), item);
    const fromArray = EvaluationParser.parseForm(makeDirectFormHtml(wt, wtxm), item);
    assert.equal(fromString.questions.length, 2);
    assert.equal(fromArray.questions.length, 2);
    assert.deepEqual(fromString.questions, fromArray.questions);
    const q1 = fromString.questions[0];
    assert.equal(q1.id, 'q1');
    assert.equal(q1.code, 'T1');
    assert.equal(q1.number, 1);
    assert.equal(q1.title, '教学态度');
    assert.equal(q1.type, '1');
    assert.equal(q1.weight, 50);
    assert.equal(q1.options.length, 2);
    assert.equal(q1.options[0].id, 'o1');
    assert.equal(q1.options[0].questionId, 'q1');
    assert.equal(q1.options[0].order, 1);
    assert.equal(q1.options[0].label, '满意');
    assert.equal(q1.options[0].ratio, 100);
    assert.equal(q1.options[1].ratio, 60);
    assert.equal(fromString.questions[1].options.length, 1);
    assert.equal(fromString.questions[1].options[0].id, 'o3');

    const nested = EvaluationParser.parseForm(JSON.stringify({
      wt: [{
        id: 'q1',
        number: 1,
        title: '嵌套题',
        type: '1',
        weight: 100,
        wtxm: [{ id: 'a', order: 1, label: 'A', ratio: 100 }]
      }]
    }), item);
    assert.equal(nested.questions.length, 1);
    assert.equal(nested.questions[0].options.length, 1);
    assert.equal(nested.questions[0].options[0].questionId, 'q1');

    const jsonStrings = JSON.stringify({
      wt: JSON.stringify(wt),
      wtxm: JSON.stringify(wtxm)
    });
    assert.equal(EvaluationParser.parseForm(jsonStrings, item).questions.length, 2);

    assert.throws(() => EvaluationParser.parseForm('<html>无问卷</html>', item), (error) =>
      error && error.kind === 'PROTOCOL');
    assert.throws(() => EvaluationParser.parseForm('', item), (error) =>
      error && error.kind === 'PROTOCOL');
  }],

  ['教评解析：teaList 页面路径线索与提交结果不臆测成功', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const html = `<html><body>
      <a href="/xswjxx!getWj.action?pdm=P1&wjdm=W1">评价</a>
      <script>
        var checkUrl = "xswjxx!checkPj.action";
        var saveUrl = "xswjxx!savePj.action";
        function openPj(pdm) { return "xswjxx!teaPj.action?pdm=" + pdm; }
      </script>
      <a href="xswjxx!teaList.action">列表</a>
    </body></html>`;
    const hints = EvaluationParser.parsePageHints(html);
    assert.equal(hints.submitPath, '/xswjxx!savePj.action');
    assert.equal(hints.validatePath, '/xswjxx!checkPj.action');
    assert.ok(hints.questionnairePath.length > 0);
    assert.notEqual(hints.questionnairePath, '/xswjxx!teaList.action');
    assert.ok(hints.urls.includes('/xswjxx!getWj.action?pdm=P1&wjdm=W1'));
    assert.ok(hints.urls.includes('/xswjxx!savePj.action'));

    assert.throws(() => EvaluationParser.parsePageHints('<div>暂无评教</div>'), (error) =>
      error && error.kind === 'PROTOCOL' && error.message.includes('官方教务入口'));
    assert.throws(() => EvaluationParser.parsePageHints(
      '<a href="other!getWj.action?pdm=P1">评价</a>'), (error) => error && error.kind === 'PROTOCOL');
    const onlyWrite = EvaluationParser.parsePageHints(
      '<script>var saveUrl = "xswjxx!savePj.action";</script>');
    assert.equal(onlyWrite.questionnairePath, '');
    const explicit = EvaluationParser.parsePageHints(`<html>
      <script>var open = "xswjxx!teaPj.action?pdm=P1";</script>
      <a href="xswjxx!getWj.action?pdm=P1&wjdm=W1">评价</a></html>`);
    assert.equal(explicit.questionnairePath, '/xswjxx!getWj.action');

    const successCases = ['1', 'true', '"1"', 'ok', 'success', '保存成功', '{"success":true}',
      '{"success":true,"message":"评价成功"}'];
    for (const raw of successCases) {
      assert.equal(EvaluationParser.parseSaveResult(raw).outcome, 'SUCCESS', raw);
    }
    assert.equal(EvaluationParser.parseSaveResult('使用统一认证中心登录').outcome, 'SESSION');
    assert.equal(EvaluationParser.parseSaveResult(
      '<html><body><form id="pwdEncryptSalt"></form></body></html>').outcome, 'SESSION');
    assert.equal(EvaluationParser.parseSaveResult('{"success":false,"message":"已评价过"}').outcome,
      'FAILURE');
    assert.equal(EvaluationParser.parseSaveResult('保存失败').outcome, 'FAILURE');
    assert.equal(EvaluationParser.parseSaveResult('').outcome, 'UNCERTAIN');
    assert.equal(EvaluationParser.parseSaveResult('<html><body>结果页</body></html>').outcome,
      'UNCERTAIN');
    assert.equal(EvaluationParser.parseSaveResult('<div>{"foo":1}</div>').outcome, 'UNCERTAIN');
    assert.equal(EvaluationParser.parseSaveResult('{"message":"操作成功"}').outcome, 'UNCERTAIN');
    assert.equal(EvaluationParser.parseSaveResult(
      '<html><script>var msg = "登录成功";</script></html>').outcome, 'UNCERTAIN');
    assert.equal(EvaluationParser.parseSaveResult(
      '<html><body>保存成功</body></html>').outcome, 'UNCERTAIN');
    assert.equal(EvaluationParser.parseSaveResult('登录成功').outcome, 'UNCERTAIN');
    assert.equal(EvaluationParser.parseSaveResult('<html>success</html>').outcome, 'UNCERTAIN');
  }],

  ['教评服务：名单分页 50 条、去重与表单解析', async () => {
    const loader = createServiceLoader();
    const { EvaluationService } = loader.load('services/evaluation/EvaluationService');
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const calls = [];
    const page1 = [];
    for (let i = 1; i <= 50; i++) {
      page1.push(rawRow(`P${i}`));
    }
    const page2 = [rawRow('P1', { kcmc: '重复课程' }), rawRow('P51')];
    const transport = {
      async fetchItemPage(term, page, rows) {
        calls.push([term, page, rows]);
        return JSON.stringify({ rows: page === 1 ? page1 : page2 });
      },
      async fetchForm() { return formHtmlWithRawQuestions(); },
      async submitEvaluation() {}
    };
    const items = await EvaluationService.loadItems('202601', transport);
    assert.deepEqual(calls, [['202601', 1, 50], ['202601', 2, 50]]);
    assert.equal(items.length, 51);
    assert.equal(items[0].courseName, '课程P1');
    assert.equal(items[50].pdm, 'P51');

    const clientTransport = {
      async fetchItemPage() { return '{"rows":[]}'; },
      async fetchForm(item) { return makeFormHtml([
        { id: 'q1', number: 1, title: '题', type: '1', weight: 100 }
      ], [
        { id: 'o1', questionId: 'q1', order: 1, label: 'A', ratio: 100 }
      ]); },
      async submitEvaluation() {}
    };
    const form = await EvaluationService.loadForm(items[0], clientTransport);
    assert.equal(form.questions.length, 1);
    assert.equal(form.item.pdm, 'P1');

    const badClient = {
      async fetchItemPage() { return '使用统一认证中心登录'; },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    await assert.rejects(EvaluationService.loadItems('202601', badClient), (error) =>
      error && error.kind === 'SESSION');
    assert.ok(EvaluationParser.isLoginPage('<html>使用统一认证中心登录</html>'));
  }],

  ['教评服务：单门校验与批量逐门失败、进度、不自动重试', async () => {
    const loader = createServiceLoader();
    const { EvaluationService } = loader.load('services/evaluation/EvaluationService');
    const { EvaluationPresets } = loader.load('services/evaluation/EvaluationModels');
    const validHtml = makeFormHtml([
      { wtid: 'q1', wtdm: 'T1', number: 1, wtnr: '题', wtlx: '1', fz: 100 }
    ], [
      { wtxmid: 'o1', wtid: 'q1', px: 1, wtxmmc: 'A', fzbl: 100 }
    ]);
    const form = makeSimpleForm(loader, makeItem(), {
      wt: [makeQuestion('q1', { weight: 100 })],
      wtxm: [makeOption('o1', 'q1', { ratio: 100 })]
    });
    const submitted = [];
    const submitTransport = {
      async fetchItemPage() { return '{"rows":[]}'; },
      async fetchForm() { return validHtml; },
      async submitEvaluation(f, s) {
        submitted.push({ form: f, submission: s });
      }
    };
    const invalidSub = {
      item: makeItem(),
      selectedOptionIds: new Map(),
      impressionScore: 98,
      comment: '',
      scoreReason: ''
    };
    await assert.rejects(EvaluationService.submitOne(form, invalidSub, submitTransport),
      /未选择/);
    assert.equal(submitted.length, 0);
    const validSub = {
      item: form.item,
      selectedOptionIds: new Map([['q1', 'o1']]),
      impressionScore: 98,
      comment: '好',
      scoreReason: ''
    };
    await EvaluationService.submitOne(form, validSub, submitTransport);
    assert.equal(submitted.length, 1);
    assert.equal(submitted[0].submission.selectedOptionIds.get('q1'), 'o1');

    const pending = [
      makeItem({ pdm: 'P1', courseName: '解析失败' }),
      makeItem({ pdm: 'P2', courseName: '成功课程' }),
      makeItem({ pdm: 'P3', courseName: '提交失败' })
    ];
    const evaluated = makeItem({ pdm: 'PE', courseName: '已评课程', evaluated: true });
    const fetchCalls = [];
    const submitCalls = [];
    const progressEvents = [];
    const batchTransport = {
      async fetchItemPage() { return '{"rows":[]}'; },
      async fetchForm(item) {
        fetchCalls.push(item.pdm);
        if (item.pdm === 'P1') {
          return '<html>没有问卷变量</html>';
        }
        return validHtml;
      },
      async submitEvaluation(f, s) {
        submitCalls.push(s.item.pdm);
        if (s.item.pdm === 'P3') {
          throw new Error('网络失败');
        }
      }
    };
    const result = await EvaluationService.submitAll([evaluated].concat(pending),
      EvaluationPresets.EXCELLENT, '批量评语', (progress) => {
        progressEvents.push(progress);
      }, batchTransport);
    assert.equal(result.submitted, 1);
    assert.equal(result.failed, 2);
    assert.equal(result.errors.length, 2);
    assert.deepEqual(fetchCalls, ['P1', 'P2', 'P3']);
    assert.deepEqual(submitCalls, ['P2', 'P3']);
    assert.ok(result.errors.some((e) => e.pdm === 'P1' && e.courseName === '解析失败'));
    assert.ok(result.errors.some((e) => e.pdm === 'P3' && e.message.includes('网络失败')));
    assert.equal(progressEvents[0].done, 0);
    assert.equal(progressEvents[0].total, 3);
    assert.equal(progressEvents[progressEvents.length - 1].done, 3);
    assert.equal(progressEvents[progressEvents.length - 1].submitted, 1);
    assert.equal(progressEvents[progressEvents.length - 1].failed, 2);
  }],

  ['教评服务：批量低分必填校验逐门失败，填写评语后通过', async () => {
    const loader = createServiceLoader();
    const { EvaluationService } = loader.load('services/evaluation/EvaluationService');
    const { EvaluationPresets } = loader.load('services/evaluation/EvaluationModels');
    const item = makeItem({ pdm: 'LOW', courseName: '低分课程', minScoreForReason: 60, maxScoreForReason: 100 });
    const lowHtml = makeFormHtml([
      { wtid: 'q1', wtdm: 'T1', number: 1, wtnr: '题', wtlx: '1', fz: 100 }
    ], [
      { wtxmid: 'lo', wtid: 'q1', px: 1, wtxmmc: '低档', fzbl: 50 },
      { wtxmid: 'hi', wtid: 'q1', px: 2, wtxmmc: '高档', fzbl: 100 }
    ]);
    const captured = [];
    const transport = {
      async fetchItemPage() { return '{"rows":[]}'; },
      async fetchForm() { return lowHtml; },
      async submitEvaluation(f, s) { captured.push(s); }
    };
    const emptyResult = await EvaluationService.submitAll([item],
      EvaluationPresets.AVERAGE, '', undefined, transport);
    assert.equal(emptyResult.submitted, 0);
    assert.equal(emptyResult.failed, 1);
    assert.ok(emptyResult.errors[0].message.includes('评分说明'));
    assert.equal(captured.length, 0);

    const okResult = await EvaluationService.submitAll([item],
      EvaluationPresets.AVERAGE, '说明原因', undefined, transport);
    assert.equal(okResult.submitted, 1);
    assert.equal(okResult.failed, 0);
    assert.equal(captured.length, 1);
    assert.equal(captured[0].impressionScore, 70);
    assert.equal(captured[0].selectedOptionIds.get('q1'), 'lo');
    assert.equal(captured[0].scoreReason, '说明原因');
    assert.equal(captured[0].comment, '说明原因');
  }],

  ['教评 HTTP：列表 POST 表单、Referer/Cookie 与真实问卷路径发现', async () => {
    const env = createHttpEnv(async (call) => {
      if (call.url.includes('!getTeaDataList.action')) {
        return okResponse(JSON.stringify({ total: 1, rows: [rawRow('P1')] }));
      }
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(teaListsHtml());
      }
      if (call.url.includes('xswjxx!teaPj.action')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new env.EvaluationHttpClient();
      const raw = await client.fetchItemPage('202601', 2, 50);
      assert.equal(env.calls.length, 1);
      const listCall = env.calls[0];
      assert.equal(listCall.method, 'POST');
      assert.ok(listCall.url.endsWith('/xswjxx!getTeaDataList.action'));
      assert.equal(listCall.body,
        'xnxqdm=202601&page=2&rows=50&sort=pdm&order=asc');
      assert.ok(listCall.header.Referer.endsWith('/xswjxx!teaList.action'));
      assert.equal(listCall.header.Cookie, 'JSESSIONID=test-cookie');
      assert.equal(listCall.header['X-Requested-With'], 'XMLHttpRequest');
      const items = env.EvaluationParser.parseItems(raw, '202601');
      assert.equal(items.length, 1);
      assert.equal(items[0].term, '202601');

      const item = items[0];
      const formText = await client.fetchForm(item);
      assert.equal(env.calls.length, 3);
      assert.equal(env.calls[1].method, 'GET');
      assert.ok(env.calls[1].url.endsWith('/xswjxx!teaList.action'));
      assert.equal(env.calls[2].method, 'GET');
      assert.ok(env.calls[2].url.includes('/xswjxx!teaPj.action?'));
      assert.ok(env.calls[2].url.includes('pdm=P1'));
      assert.ok(env.calls[2].url.includes('wjdm=WP1'));
      const form = env.EvaluationParser.parseForm(formText, item);
      assert.equal(form.questions.length, 2);
      assert.equal(form.questions[0].weight, 50);
    } finally {
      env.restore();
    }
  }],

  ['教评 HTTP：读取会话失效自动重登重试一次，写入仍不重试', async () => {
    let loginOnce = true;
    const env = createHttpEnv(async (call) => {
      if (loginOnce) {
        loginOnce = false;
        return okResponse('<html>使用统一认证中心登录</html>');
      }
      return okResponse(JSON.stringify({ total: 1, rows: [rawRow('P1')] }));
    });
    try {
      const client = new env.EvaluationHttpClient();
      const text = await client.fetchItemPage('202601', 1, 50);
      assert.equal(env.auth.autoLoginCalls, 1);
      assert.deepEqual(env.auth.autoLoginForces, [true]);
      assert.equal(env.calls.length, 2);
      assert.equal(env.EvaluationParser.parseItems(text, '202601').length, 1);
    } finally {
      env.restore();
    }

    const failEnv = createHttpEnv(async () => {
      return okResponse('<html>使用统一认证中心登录</html>');
    });
    failEnv.auth.autoLoginResult = false;
    try {
      const client = new failEnv.EvaluationHttpClient();
      await assert.rejects(client.fetchItemPage('202601', 1, 50), (error) =>
        error && error.kind === 'SESSION');
      assert.equal(failEnv.auth.autoLoginCalls, 1);
      assert.equal(failEnv.calls.length, 1);
    } finally {
      failEnv.restore();
    }
  }],

  ['教评 HTTP：具体问卷链接优先，无当前路径证据时不猜测提交入口', async () => {
    const env = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse('<html><a href="xswjxx!getWj.action?pdm=P1&wjdm=W1">评价</a></html>');
      }
      if (call.url.endsWith('/xswjxx!getWj.action?pdm=P1&wjdm=W1')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new env.EvaluationHttpClient();
      const item = makeItem();
      const formText = await client.fetchForm(item);
      assert.equal(env.calls.length, 2);
      assert.equal(env.calls[1].url,
        'https://jxfw.gdut.edu.cn/xswjxx!getWj.action?pdm=P1&wjdm=W1');
      assert.equal(env.EvaluationParser.parseForm(formText, item).questions.length, 2);
    } finally {
      env.restore();
    }

    const emptyEnv = createHttpEnv(async (call) => {
      return okResponse('<html><div>当前没有评教入口</div></html>');
    });
    try {
      const client = new emptyEnv.EvaluationHttpClient();
      await assert.rejects(client.fetchForm(makeItem()), (error) =>
        error && error.kind === 'PROTOCOL' && error.message.includes('官方教务入口'));
      assert.equal(emptyEnv.calls.length, 1);
    } finally {
      emptyEnv.restore();
    }
  }],

  ['教评 HTTP：确认后 savePj 表单字段正确，写入不重试、不确定不当成功', async () => {
    let saveResponse = '1';
    const env = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(teaListsHtml());
      }
      if (call.url.includes('xswjxx!teaPj.action')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      if (call.url.endsWith('/xswjxx!savePj.action')) {
        return okResponse(saveResponse);
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new env.EvaluationHttpClient();
      const item = makeItem();
      const formText = await client.fetchForm(item);
      const form = env.EvaluationParser.parseForm(formText, item);
      const answers = env.EvaluationLogic.buildPresetAnswers(form,
        env.loader.load('services/evaluation/EvaluationModels').EvaluationPresets.EXCELLENT);
      const submission = {
        item: item,
        selectedOptionIds: answers,
        impressionScore: 98,
        comment: '评语',
        scoreReason: ''
      };
      await client.submitEvaluation(form, submission);
      const writeCalls = env.calls.filter((c) => c.method === 'POST');
      assert.equal(writeCalls.length, 1);
      const write = writeCalls[0];
      assert.ok(write.url.endsWith('/xswjxx!savePj.action'));
      assert.equal(write.header.Referer, 'https://jxfw.gdut.edu.cn/xswjxx!teaList.action');
      const params = new URLSearchParams(write.body);
      assert.equal(params.get('pdm'), 'P1');
      assert.equal(params.get('wjdm'), 'W1');
      assert.equal(params.get('pjdxlxdm'), '1');
      assert.equal(params.get('pjlxdm'), '2');
      assert.equal(params.get('kcptdm'), 'KCPT1');
      assert.equal(params.get('pjdxbh'), 'BH1');
      assert.equal(params.get('pjdxdm'), 'DX1');
      assert.equal(params.get('xnxqdm'), '202601');
      assert.equal(params.get('pjdxmc'), '张三');
      assert.equal(params.get('yxf'), '98');
      assert.equal(params.get('jy'), '评语');
      assert.equal(params.get('pfsm'), '');
      assert.equal(params.get('wtdms'), 'T1,T2');
      assert.equal(params.get('xmdmvals'), 'o1,o3');
      assert.equal(params.get('xmmcs'), '满意,满意');
      assert.equal(params.get('xzfzs'), '50.00,50.00');
      assert.equal(env.auth.autoLoginCalls, 0);
      assert.equal(env.calls.filter((c) => c.url.includes('!getTeaDataList.action')).length, 0);

      // Session-expired response: no auto re-login, no retry write.
      saveResponse = '<html>使用统一认证中心登录</html>';
      const beforeSession = env.calls.length;
      await assert.rejects(client.submitEvaluation(form, submission), (error) =>
        error && error.kind === 'SESSION' && error.message.includes('核对'));
      assert.equal(env.calls.length, beforeSession + 1);
      assert.equal(env.auth.autoLoginCalls, 0);

      // Unrecognised HTML result: never treated as success.
      saveResponse = '<html><body>结果页</body></html>';
      const beforeUncertain = env.calls.length;
      await assert.rejects(client.submitEvaluation(form, submission), (error) =>
        error && error.kind === 'PROTOCOL' && error.message.includes('无法确认'));
      assert.equal(env.calls.length, beforeUncertain + 1);

    } finally {
      env.restore();
    }

    const failEnv = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse('<html><body>没有可用入口</body></html>');
      }
      if (call.url.includes('xswjxx!savePj.action')) {
        return { responseCode: 500, result: '', header: {} };
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new failEnv.EvaluationHttpClient();
      const item = makeItem();
      const form = makeSimpleForm(failEnv.loader, item, {
        wt: [makeQuestion('q1', { weight: 100 })],
        wtxm: [makeOption('o1', 'q1', { ratio: 100 })]
      });
      const submission = {
        item: item,
        selectedOptionIds: new Map([['q1', 'o1']]),
        impressionScore: 98,
        comment: '',
        scoreReason: ''
      };
      const callsBefore = failEnv.calls.length;
      await assert.rejects(client.submitEvaluation(form, submission), (error) =>
        error && error.kind === 'PROTOCOL' && error.message.includes('官方教务入口'));
      // parsePageHints failure is not swallowed and never falls back to a savePj POST.
      assert.equal(failEnv.calls.length, callsBefore + 1);
      const postCalls = failEnv.calls.filter((c) => c.method === 'POST');
      assert.equal(postCalls.length, 0);
      assert.equal(failEnv.auth.autoLoginCalls, 0);
    } finally {
      failEnv.restore();
    }
  }],

  ['教评 HTTP：失效会话先清理再自动重登，单次重试且不泄漏凭据到外域', async () => {
    let first = true;
    const env = createHttpEnv(async (call) => {
      if (first) {
        first = false;
        return okResponse('<html>使用统一认证中心登录</html>');
      }
      return okResponse(JSON.stringify({ total: 1, rows: [rawRow('P1')] }));
    });
    try {
      const seenCookies = [];
      env.auth.beforeAutoLogin = (cookie) => seenCookies.push(cookie);
      const client = new env.EvaluationHttpClient();
      const text = await client.fetchItemPage('202601', 1, 50);
      assert.deepEqual(seenCookies, ['']);
      assert.equal(env.auth.autoLoginCalls, 1);
      assert.deepEqual(env.auth.autoLoginForces, [true]);
      assert.equal(env.calls.length, 2);
      assert.equal(env.calls[1].header.Cookie, 'JSESSIONID=renewed');
      assert.equal(env.EvaluationParser.parseItems(text, '202601').length, 1);
    } finally {
      env.restore();
    }

    const loopEnv = createHttpEnv(async () => okResponse('<html>使用统一认证中心登录</html>'));
    try {
      const client = new loopEnv.EvaluationHttpClient();
      await assert.rejects(client.fetchItemPage('202601', 1, 50), (error) =>
        error && error.kind === 'SESSION');
      assert.equal(loopEnv.auth.autoLoginCalls, 1);
      assert.equal(loopEnv.calls.length, 2);
    } finally {
      loopEnv.restore();
    }

    const redirectEnv = createHttpEnv(async () =>
      ({ responseCode: 302, result: '', header: { Location: 'https://evil.example/steal' } }));
    try {
      const client = new redirectEnv.EvaluationHttpClient();
      await assert.rejects(client.fetchItemPage('202601', 1, 50), (error) =>
        error && error.kind === 'PROTOCOL');
      assert.equal(redirectEnv.calls.length, 1);
      assert.equal(redirectEnv.calls[0].header.Cookie, 'JSESSIONID=test-cookie');
    } finally {
      redirectEnv.restore();
    }
  }],

  ['教评解析：名单子节点/HTML 包装识别与安全诊断', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');

    const nested = EvaluationParser.parseItems(JSON.stringify({
      code: 0,
      data: {
        page: {
          total: 1,
          rows: [rawRow('PN1', { kcmc: '嵌套课程' })]
        }
      }
    }), '202601');
    assert.equal(nested.length, 1);
    assert.equal(nested[0].pdm, 'PN1');
    assert.equal(nested[0].courseName, '嵌套课程');

    const htmlWrapped = EvaluationParser.parseItems(
      `<html><script>var payload = ${JSON.stringify({
        result: { rows: [rawRow('PH1', { kcmc: '脚本课程' })] }
      })};</script></html>`, '202601');
    assert.equal(htmlWrapped.length, 1);
    assert.equal(htmlWrapped[0].pdm, 'PH1');

    const jsonScript = EvaluationParser.parseItems(
      `<html><script type="application/json">${JSON.stringify({
        data: { list: [rawRow('PJ1', { kcmc: 'JSON脚本课程' })] }
      })}</script></html>`, '202601');
    assert.equal(jsonScript.length, 1);
    assert.equal(jsonScript[0].pdm, 'PJ1');

    const page = EvaluationParser.parseItemPage(JSON.stringify({
      total: 3,
      rows: [rawRow('P1'), { pdm: '', kcmc: '无效行' }]
    }), '202601');
    assert.equal(page.items.length, 1);
    assert.equal(page.rawRowCount, 2);
    assert.equal(page.total, 3);

    assert.throws(() => EvaluationParser.parseItems(
      '{"secret":"张三","code":1}', '202601'), (error) => {
      assert.equal(error.kind, 'PROTOCOL');
      assert.ok(error.message.includes('脱敏响应样例'));
      assert.ok(!error.message.includes('张三'));
      return true;
    });

    // Failure envelopes and non-empty all-invalid pages must not look like an empty list.
    assert.throws(() => EvaluationParser.parseItems(
      '{"success":false,"message":"查询失败","rows":[]}', '202601'),
      (error) => error && error.kind === 'PROTOCOL');
    assert.throws(() => EvaluationParser.parseItems(
      '{"code":500,"msg":"系统异常","rows":[]}', '202601'),
      (error) => error && error.kind === 'PROTOCOL');
    assert.throws(() => EvaluationParser.parseItems(
      JSON.stringify({ rows: [{ pdm: '', kcmc: '坏行1' }, { pdm: 'P2' }] }), '202601'),
      (error) => error && error.kind === 'PROTOCOL');
    assert.deepEqual(EvaluationParser.parseItems('{"rows":[]}', '202601'), []);

    const evaluatedCountRow = EvaluationParser.parseItems(JSON.stringify({
      rows: [rawRow('E1', { ypcs: 2, sfyp: '' }), rawRow('E2', { ypcs: 0, sfyp: '' })]
    }), '202601');
    assert.equal(evaluatedCountRow[0].evaluated, true);
    assert.equal(evaluatedCountRow[0].evaluatedCount, 2);
    assert.equal(evaluatedCountRow[1].evaluated, false);
  }],

  ['教评解析：问卷嵌套子节点、脚本容器与嵌套选项识别', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const item = makeItem();
    const wt = [
      {
        id: 'q1',
        number: 1,
        title: '教学态度',
        type: '1',
        weight: 50,
        wtxm: {
          rows: [
            { id: 'o1', label: '满意', ratio: 100, order: 1 },
            { id: 'o2', label: '一般', ratio: 60, order: 2 }
          ]
        }
      },
      {
        id: 'q2',
        number: 2,
        title: '课堂效果',
        type: '1',
        weight: 50,
        wtxm: [{ id: 'o3', label: '满意', ratio: 100, order: 1 }]
      }
    ];
    const nestedJson = EvaluationParser.parseForm(JSON.stringify({
      code: 0,
      data: {
        wt: wt,
        wtxm: [
          { id: 'o4', wtid: 'q2', label: '额外选项', ratio: 80, order: 2 }
        ]
      }
    }), item);
    assert.equal(nestedJson.questions.length, 2);
    assert.equal(nestedJson.questions[0].options.length, 2);
    assert.equal(nestedJson.questions[0].options[0].questionId, 'q1');
    assert.equal(nestedJson.questions[1].options.length, 2);
    assert.equal(nestedJson.questions[1].options[1].id, 'o4');

    const scriptContainer = EvaluationParser.parseForm(
      `<html><script>var payload = ${JSON.stringify({ wt: wt, wtxm: [] })};</script></html>`,
      item);
    assert.equal(scriptContainer.questions.length, 2);
    assert.equal(scriptContainer.questions[0].options.length, 2);

    const scriptJsonParse = EvaluationParser.parseForm(
      `<html><script>var wt = JSON.parse(${JSON.stringify(JSON.stringify(wt))});</script></html>`,
      item);
    assert.equal(scriptJsonParse.questions.length, 2);

    const unquotedContainer = EvaluationParser.parseForm(
      `<html><script>var data = {wt: ${JSON.stringify(wt)}, wtxm: []};</script></html>`,
      item);
    assert.equal(unquotedContainer.questions.length, 2);

    const idCodeForm = EvaluationParser.parseForm(JSON.stringify({
      wt: [
        { id: 'q1', wtdm: 'T1', number: 1, title: '按 wtdm 对应', type: '1', weight: 100 },
        { wtid: 'q2', wtdm: 'T2', number: 2, title: '按 id 对应', type: '1', weight: 100 }
      ],
      wtxm: [
        { wtxmid: 'o1', wtdm: 'T1', order: 1, wtxmmc: 'A', fzbl: 100 },
        { wtxmid: 'o2', wtid: 'q2', order: 1, wtxmmc: 'B', fzbl: 80 }
      ]
    }), item);
    assert.equal(idCodeForm.questions[0].options.length, 1);
    assert.equal(idCodeForm.questions[0].options[0].id, 'o1');
    assert.equal(idCodeForm.questions[1].options.length, 1);
    assert.equal(idCodeForm.questions[1].options[0].id, 'o2');

    assert.throws(() => EvaluationParser.parseForm(
      '<html><div>秘密张三没有问卷</div></html>', item), (error) => {
      assert.equal(error.kind, 'PROTOCOL');
      assert.ok(error.message.includes('脱敏响应样例'));
      assert.ok(!error.message.includes('秘密张三'));
      return true;
    });
  }],

  ['教评解析：页面实际 GET 路径前缀、精确参数匹配与静态跳转目标', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const hints = EvaluationParser.parsePageHints(`<html>
      <a href="/jxfw/xswjxx!getWj.action?pdm=P10&wjdm=W1">错误课程</a>
      <a href="./xswjxx!getWj.action?pdm=P1&amp;wjdm=W1">正确课程</a>
      <script>var u = xswjxx!teaPj.action?pdm=P1&wjdm=W1;</script>
      <script>var saveUrl = "xswjxx!savePj.action";</script>
    </html>`);
    assert.ok(hints.urls.includes('/jxfw/xswjxx!getWj.action?pdm=P10&wjdm=W1'));
    assert.ok(hints.urls.includes('/xswjxx!getWj.action?pdm=P1&wjdm=W1'));
    assert.ok(hints.urls.includes('/xswjxx!teaPj.action?pdm=P1&wjdm=W1'));
    assert.equal(hints.submitPath, '/xswjxx!savePj.action');

    const redirectMeta = EvaluationParser.staticRedirectTarget(
      '<html><head><meta http-equiv="refresh" content="0;url=/xswjxx!getWj.action?pdm=P1&amp;wjdm=W1"></head></html>');
    assert.equal(redirectMeta, '/xswjxx!getWj.action?pdm=P1&wjdm=W1');
    const redirectJs = EvaluationParser.staticRedirectTarget(
      `<html><script>window.location.href = '/xswjxx!getWj.action?pdm=P1&wjdm=W1';</script></html>`);
    assert.equal(redirectJs, '/xswjxx!getWj.action?pdm=P1&wjdm=W1');
    assert.equal(EvaluationParser.staticRedirectTarget(
      `<script>location.href = '/xswjxx!getWj.action?pdm=' + pdm;</script>`), '');
  }],

  ['教评服务：分页按原始行数与总数继续，裸行解析缺失不提前停止', async () => {
    const loader = createServiceLoader();
    const { EvaluationService } = loader.load('services/evaluation/EvaluationService');
    const calls = [];
    const page1 = [];
    for (let i = 1; i <= 50; i++) {
      if (i === 25) {
        // Raw row present on page but dropped by parser (missing course name).
        page1.push({ pdm: 'BROKEN' });
      } else {
        page1.push(rawRow(`P${i}`));
      }
    }
    const page2 = [rawRow('P51')];
    const transport = {
      async fetchItemPage(term, page, rows) {
        calls.push([term, page, rows]);
        return JSON.stringify({ rows: page === 1 ? page1 : page2 });
      },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    const items = await EvaluationService.loadItems('202601', transport);
    assert.deepEqual(calls, [['202601', 1, 50], ['202601', 2, 50]]);
    assert.equal(items.length, 50);

    const totalCalls = [];
    const totalTransport = {
      async fetchItemPage(term, page, rows) {
        totalCalls.push(page);
        return JSON.stringify(page === 1
          ? { total: 3, rows: [rawRow('T1'), rawRow('T2')] }
          : { total: 3, rows: [rawRow('T3')] });
      },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    const totalItems = await EvaluationService.loadItems('202601', totalTransport);
    assert.deepEqual(totalCalls, [1, 2]);
    assert.deepEqual(totalItems.map((item) => item.pdm), ['T1', 'T2', 'T3']);

    const fullPage = [];
    for (let i = 1; i <= 50; i++) {
      fullPage.push(rawRow(`F${i}`));
    }
    const exactCalls = [];
    const exactTransport = {
      async fetchItemPage(term, page, rows) {
        exactCalls.push(page);
        return JSON.stringify({ total: 50, rows: fullPage });
      },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    const exactItems = await EvaluationService.loadItems('202601', exactTransport);
    assert.deepEqual(exactCalls, [1]);
    assert.equal(exactItems.length, 50);
  }],

  ['教评 HTTP：问卷 GET 静态跳转、精确参数选择与不跟随写入/外域跳转', async () => {
    const env = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(`<html><body>
          <a href="/jxfw/xswjxx!teaPj.action?pdm=P10&wjdm=W1">错误课程</a>
          <a href="xswjxx!teaPj.action?pdm=P1&amp;wjdm=W1">目标课程</a>
        </body></html>`);
      }
      if (call.url.includes('/jxfw/xswjxx!teaPj.action')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      if (call.url.endsWith('/xswjxx!teaPj.action?pdm=P1&wjdm=W1')) {
        return okResponse(
          `<html><script>window.location.href = '/xswjxx!getWj.action?pdm=P1&wjdm=W1';</script></html>`);
      }
      if (call.url.endsWith('/xswjxx!getWj.action?pdm=P1&wjdm=W1')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new env.EvaluationHttpClient();
      const item = makeItem();
      const text = await client.fetchForm(item);
      assert.equal(env.EvaluationParser.parseForm(text, item).questions.length, 2);
      assert.equal(env.calls.length, 3);
      assert.ok(env.calls[1].url.endsWith('/xswjxx!teaPj.action?pdm=P1&wjdm=W1'));
      assert.equal(env.calls[1].header.Referer,
        'https://jxfw.gdut.edu.cn/xswjxx!teaList.action');
      assert.ok(env.calls[2].url.endsWith('/xswjxx!getWj.action?pdm=P1&wjdm=W1'));
      assert.equal(env.calls[2].header.Referer,
        'https://jxfw.gdut.edu.cn/xswjxx!teaPj.action?pdm=P1&wjdm=W1');
    } finally {
      env.restore();
    }

    const metaEnv = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(`<a href="xswjxx!getWj.action?pdm=P1&wjdm=W1">评价</a>`);
      }
      if (call.url.endsWith('/xswjxx!getWj.action?pdm=P1&wjdm=W1')) {
        return okResponse(
          `<html><head><meta http-equiv="refresh" content="0;url=/xswjxx!teaPj.action?pdm=P1&wjdm=W1"></head></html>`);
      }
      if (call.url.endsWith('/xswjxx!teaPj.action?pdm=P1&wjdm=W1')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new metaEnv.EvaluationHttpClient();
      const item = makeItem();
      const text = await client.fetchForm(item);
      assert.equal(metaEnv.EvaluationParser.parseForm(text, item).questions.length, 2);
      assert.equal(metaEnv.calls.length, 3);
    } finally {
      metaEnv.restore();
    }

    const externalEnv = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(`<a href="xswjxx!getWj.action?pdm=P1&wjdm=W1">评价</a>`);
      }
      if (call.url.endsWith('/xswjxx!getWj.action?pdm=P1&wjdm=W1')) {
        return okResponse(
          `<html><script>window.location.href = 'https://evil.example/steal';</script></html>`);
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new externalEnv.EvaluationHttpClient();
      const rawExternal = await client.fetchForm(makeItem());
      assert.throws(() => externalEnv.EvaluationParser.parseForm(rawExternal, makeItem()), (error) =>
        error && error.kind === 'PROTOCOL');
      assert.equal(externalEnv.calls.length, 2);
      assert.ok(externalEnv.calls.every((call) => call.url.startsWith('https://jxfw.gdut.edu.cn/')));
    } finally {
      externalEnv.restore();
    }
  }],

  ['教评 HTTP：savePj 任何 3xx 拒绝重发，读取 HTTP 跳转仅限受信问卷路径', async () => {
    let saveRedirect = true;
    const saveEnv = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(teaListsHtml());
      }
      if (call.url.includes('xswjxx!teaPj.action')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      if (call.url.endsWith('/xswjxx!savePj.action')) {
        if (saveRedirect) {
          return { responseCode: 302, result: '', header: {
            Location: '/xswjxx!getWj.action?pdm=P1&wjdm=W1'
          } };
        }
        return okResponse('1');
      }
      if (call.url.endsWith('/xswjxx!getWj.action?pdm=P1&wjdm=W1')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new saveEnv.EvaluationHttpClient();
      const item = makeItem();
      const formText = await client.fetchForm(item);
      const form = saveEnv.EvaluationParser.parseForm(formText, item);
      const answers = saveEnv.EvaluationLogic.buildPresetAnswers(form,
        saveEnv.loader.load('services/evaluation/EvaluationModels').EvaluationPresets.EXCELLENT);
      const submission = {
        item: item,
        selectedOptionIds: answers,
        impressionScore: 98,
        comment: '评语',
        scoreReason: ''
      };
      const beforeSave = saveEnv.calls.length;
      await assert.rejects(client.submitEvaluation(form, submission), (error) => {
        assert.equal(error.kind, 'PROTOCOL');
        assert.ok(error.message.includes('核对'));
        assert.ok(error.message.includes('拒绝'));
        return true;
      });
      const afterSaveCalls = saveEnv.calls.slice(beforeSave);
      assert.equal(afterSaveCalls.length, 1);
      assert.equal(afterSaveCalls[0].method, 'POST');
      assert.ok(afterSaveCalls[0].url.endsWith('/xswjxx!savePj.action'));
      assert.equal(saveEnv.auth.autoLoginCalls, 0);

      saveRedirect = false;
      await client.submitEvaluation(form, submission);
      assert.equal(saveEnv.calls.filter((c) => c.url.includes('savePj.action')).length, 2);
    } finally {
      saveEnv.restore();
    }

    const httpRedirectEnv = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(`<a href="xswjxx!teaPj.action?pdm=P1&wjdm=W1">评价</a>`);
      }
      if (call.url.endsWith('/xswjxx!teaPj.action?pdm=P1&wjdm=W1')) {
        return { responseCode: 302, result: '', header: {
          Location: '/xswjxx!getWj.action?pdm=P1&wjdm=W1'
        } };
      }
      if (call.url.endsWith('/xswjxx!getWj.action?pdm=P1&wjdm=W1')) {
        return okResponse(formHtmlWithRawQuestions());
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new httpRedirectEnv.EvaluationHttpClient();
      const item = makeItem();
      const text = await client.fetchForm(item);
      assert.equal(httpRedirectEnv.EvaluationParser.parseForm(text, item).questions.length, 2);
      assert.equal(httpRedirectEnv.calls.length, 3);
    } finally {
      httpRedirectEnv.restore();
    }

    const untrustedRedirectEnv = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(`<a href="xswjxx!teaPj.action?pdm=P1&wjdm=W1">评价</a>`);
      }
      if (call.url.endsWith('/xswjxx!teaPj.action?pdm=P1&wjdm=W1')) {
        return { responseCode: 302, result: '', header: {
          Location: '/xswjxx!logout.action'
        } };
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new untrustedRedirectEnv.EvaluationHttpClient();
      await assert.rejects(client.fetchForm(makeItem()), (error) =>
        error && error.kind === 'PROTOCOL');
      assert.equal(untrustedRedirectEnv.calls.length, 2);
      assert.ok(untrustedRedirectEnv.calls.every((call) =>
        !call.url.includes('logout.action')));
    } finally {
      untrustedRedirectEnv.restore();
    }

    const genericLogoutHtml = `<html><script>
      function logout() { location.href = '/xswjxx!logout.action'; }
      var wt = ${JSON.stringify(JSON.stringify([
        { wtid: 'q1', wtdm: 'T1', number: 1, wtnr: '题', wtlx: '1', fz: 100 }
      ]))};
      var wtxm = ${JSON.stringify(JSON.stringify([
        { wtxmid: 'o1', wtid: 'q1', px: 1, wtxmmc: 'A', fzbl: 100 }
      ]))};
    </script></html>`;
    const genericEnv = createHttpEnv(async (call) => {
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(`<a href="xswjxx!teaPj.action?pdm=P1&wjdm=W1">评价</a>`);
      }
      if (call.url.endsWith('/xswjxx!teaPj.action?pdm=P1&wjdm=W1')) {
        return okResponse(genericLogoutHtml);
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new genericEnv.EvaluationHttpClient();
      const item = makeItem();
      const text = await client.fetchForm(item);
      assert.equal(genericEnv.EvaluationParser.parseForm(text, item).questions.length, 1);
      assert.equal(genericEnv.calls.length, 2);
      assert.ok(genericEnv.calls.every((call) => !call.url.includes('logout.action')));
    } finally {
      genericEnv.restore();
    }
  }],

  ['教评解析：名单白名单原始字段、pjrs 不计本人已评与 smzdf/smzgf 映射', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const row = simulatorRow('P1', {
      yjjymc: '',
      extra: '非白名单',
      nested: { a: 1 },
      arr: [1, 2]
    });
    const items = EvaluationParser.parseItems(JSON.stringify({ total: 1, rows: [row] }), '202601');
    assert.equal(items.length, 1);
    const item = items[0];
    assert.equal(item.evaluated, false, 'pjrs 是所有学生统计，不能当本人已评');
    assert.equal(item.evaluatedCount, 0);
    assert.equal(item.minScoreForReason, 60);
    assert.equal(item.maxScoreForReason, 100);
    assert.equal(item.impressionRatio, 10);
    assert.equal(item.impressionLabel, '印象分');
    assert.equal(item.requireImpression, true);
    assert.equal(item.hasComment, true);
    assert.equal(item.commentLabel, '');
    assert.equal(item.questionnaireType, '1');
    assert.equal(item.surveyIndicator, '0');
    assert.deepEqual(Object.keys(item.rawFields), [
      'wjaplx', 'pdm', 'xnxqdm', 'pjdxlxdm', 'pjlxdm', 'pjdxdm', 'pjdxmc',
      'jxhjdm', 'pjdxbh', 'kcptdm', 'pjrs', 'wjdm', 'jxhjmc', 'isyxf',
      'smzdf', 'smzgf', 'yxfbl', 'yxfmc', 'isyjjy', 'yjjymc', 'wjlx', 'kcmc',
      'isdczbzl', 'rownum_'
    ]);
    assert.equal(item.rawFields.pdm, 'P1');
    assert.equal(item.rawFields.pjrs, '38');
    assert.equal(item.rawFields.yjjymc, '');
    assert.equal(item.rawFields.yxfbl, '10%');
    assert.equal(item.rawFields.rownum_, '1');
    assert.equal(item.rawFields.extra, undefined);
    assert.equal(item.rawFields.nested, undefined);

    const sparse = EvaluationParser.parseItems(JSON.stringify({
      rows: [
        simulatorRow('P2', {
          smzdf: { bad: true },
          wjdm: ['bad'],
          yjjymc: null,
          rownum_: '2'
        }),
        simulatorRow('P3', { smzgf: '' })
      ]
    }), '202601');
    assert.equal(sparse.length, 2);
    assert.equal(sparse[0].rawFields.smzdf, undefined);
    assert.equal(sparse[0].rawFields.wjdm, undefined);
    assert.equal(sparse[0].rawFields.yjjymc, '');
    assert.equal(sparse[0].rawFields.rownum_, '2');
    assert.equal(sparse[0].minScoreForReason, undefined);
    assert.equal(sparse[1].minScoreForReason, 60);
    assert.equal(sparse[1].maxScoreForReason, undefined);
  }],

  ['教评解析：finished 忽略注释、兼容 JSON.parse/直接数组、空数组与异常', async () => {
    const loader = pureLoader();
    const { EvaluationParser } = loader.load('services/evaluation/EvaluationParser');
    const escaped = JSON.stringify([{ pdm: 'J1' }, { pdm: 'J2' }]);
    const direct = finishedHtml(['P1', 'P2'], ['COMMENTED']);
    assert.deepEqual(EvaluationParser.parseFinishedPdms(direct), ['P1', 'P2']);
    assert.deepEqual(EvaluationParser.parseFinished(direct), ['P1', 'P2']);

    const jsonParse = `<html><script>
// var finished = JSON.parse('[{"pdm":"DECOY"}]');
var finished = JSON.parse ( '${escaped}' );
</script></html>`;
    assert.deepEqual(EvaluationParser.parseFinishedPdms(jsonParse), ['J1', 'J2']);

    const empty = finishedHtml([], ['DECOY']);
    assert.deepEqual(EvaluationParser.parseFinishedPdms(empty), []);
    const singleQuotes = `<script>var finished = [{'pdm':'S1'},{"pdm":"S2"}];</script>`;
    assert.deepEqual(EvaluationParser.parseFinishedPdms(singleQuotes), ['S1', 'S2']);

    const big = `<script>var finished = [
      {"pdm":12345678901234567890},
      {"pdm":9007199254740993}
    ];</script>`;
    assert.deepEqual(EvaluationParser.parseFinishedPdms(big),
      ['12345678901234567890', '9007199254740993']);
    const rawBigRows = '{"rows":[' +
      '{"pdm":9007199254740993,"wjdm":"W1","kcmc":"课程A","pjdxmc":"张三"},' +
      '{"pdm":9007199254740992,"wjdm":"W2","kcmc":"课程B","pjdxmc":"李四"}' +
      ']}';
    const bigRows = EvaluationParser.parseItems(rawBigRows, '202601');
    assert.equal(bigRows[0].pdm, '9007199254740993');
    assert.equal(bigRows[1].pdm, '9007199254740992');

    const badCases = [
      '',
      '<html><body>没有完成数据</body></html>',
      `<script>// var finished = JSON.parse('[{"pdm":"P1"}]');</script>`,
      '<script>/* var finished = [{"pdm":"P1"}]; */</script>',
      '<script>var finished = {};</script>',
      '<script>var finished = [{"pdm":"P1"};</script>',
      '<script>var finished = [{"x":"P1"}];</script>',
      '<script>var finished = ["P1"];</script>',
      '<script>var finished = [] + evil;</script>'
    ];
    for (const raw of badCases) {
      assert.throws(() => EvaluationParser.parseFinishedPdms(raw), (error) => {
        assert.equal(error.kind, 'PROTOCOL');
        assert.ok(error.message.includes('脱敏页面样例'));
        assert.ok(!error.message.includes('P1'));
        return true;
      }, raw);
    }
  }],

  ['教评服务：每次加载名单拉一次 teaList，混合/全已评/空/异常与大整数精准匹配', async () => {
    const loader = createServiceLoader();
    const { EvaluationService } = loader.load('services/evaluation/EvaluationService');

    const mixedCalls = [];
    const page1 = [];
    for (let i = 1; i <= 50; i++) {
      page1.push(simulatorRow(`P${i}`));
    }
    const mixedTransport = {
      async fetchItemPage(term, page, rows) {
        mixedCalls.push(['page', term, page, rows]);
        return JSON.stringify({ rows: page === 1 ? page1 : [simulatorRow('P51')] });
      },
      async fetchTeaListPage() {
        mixedCalls.push(['teaList']);
        return finishedHtml(['P2', 'P51'], ['P3']);
      },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    const mixed = await EvaluationService.loadItems('202601', mixedTransport);
    assert.deepEqual(mixedCalls, [
      ['page', '202601', 1, 50],
      ['page', '202601', 2, 50],
      ['teaList']
    ]);
    assert.equal(mixed.length, 51);
    assert.equal(mixed.find((item) => item.pdm === 'P1').evaluated, false);
    assert.equal(mixed.find((item) => item.pdm === 'P2').evaluated, true);
    assert.equal(mixed.find((item) => item.pdm === 'P3').evaluated, false);
    assert.equal(mixed.find((item) => item.pdm === 'P51').evaluated, true);

    const allTransport = {
      async fetchItemPage() {
        return JSON.stringify({ rows: [simulatorRow('A1'), simulatorRow('A2')] });
      },
      async fetchTeaListPage() { return finishedHtml(['A1', 'A2']); },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    const allDone = await EvaluationService.loadItems('202601', allTransport);
    assert.deepEqual(allDone.map((item) => item.evaluated), [true, true]);

    const emptyTransport = {
      async fetchItemPage() {
        return JSON.stringify({ rows: [simulatorRow('E1'), simulatorRow('E2')] });
      },
      async fetchTeaListPage() { return finishedHtml([], ['E1']); },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    const emptyFinished = await EvaluationService.loadItems('202601', emptyTransport);
    assert.deepEqual(emptyFinished.map((item) => item.evaluated), [false, false]);

    const numericTransport = {
      async fetchItemPage() {
        return '{"rows":[' +
          '{"pdm":123,"wjdm":"W1","kcmc":"数字","pjdxmc":"张三"},' +
          '{"pdm":9007199254740993,"wjdm":"W2","kcmc":"大整数","pjdxmc":"李四"},' +
          '{"pdm":9007199254740992,"wjdm":"W3","kcmc":"相邻整数","pjdxmc":"王五"}' +
          ']}';
      },
      async fetchTeaListPage() {
        return finishedHtml(['123', '9007199254740993'], ['9007199254740992']);
      },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    const numeric = await EvaluationService.loadItems('202601', numericTransport);
    assert.deepEqual(numeric.map((item) => [item.pdm, item.evaluated]), [
      ['123', true],
      ['9007199254740993', true],
      ['9007199254740992', false]
    ]);

    const malformedTransport = {
      async fetchItemPage() {
        return JSON.stringify({ rows: [simulatorRow('M1'), simulatorRow('M2')] });
      },
      async fetchTeaListPage() { return '<html><script>var finished = {};</script></html>'; },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    await assert.rejects(EvaluationService.loadItems('202601', malformedTransport), (error) =>
      error && error.kind === 'PROTOCOL' && error.message.includes('已完成名单'));

    const missingTransport = {
      async fetchItemPage() {
        return JSON.stringify({ rows: [simulatorRow('N1'), simulatorRow('N2')] });
      },
      async fetchTeaListPage() { return '<html><body>页面无 finished</body></html>'; },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    await assert.rejects(EvaluationService.loadItems('202601', missingTransport), (error) =>
      error && error.kind === 'PROTOCOL');

    const loginTransport = {
      async fetchItemPage() {
        return JSON.stringify({ rows: [simulatorRow('L1')] });
      },
      async fetchTeaListPage() { return '<html>使用统一认证中心登录</html>'; },
      async fetchForm() { return ''; },
      async submitEvaluation() {}
    };
    await assert.rejects(EvaluationService.loadItems('202601', loginTransport), (error) =>
      error && error.kind === 'SESSION');
  }],

  ['教评卡片：只读同账号当前学期内存进度，不发起请求', async () => {
    const loader = pureLoader();
    let httpConstructed = 0;
    loader.mock('services/evaluation/EvaluationClient', {
      EvaluationHttpClient: class {
        constructor() { httpConstructed++; }
      }
    });
    const previous = global.AppStorage;
    const store = new Map();
    global.AppStorage = {
      get(key) { return store.get(key); },
      setOrCreate(key, value) { store.set(key, value); }
    };
    try {
      const { JxfwSession } = loader.load('services/jxfw/JxfwSession');
      const { currentTermCode, shiftTermCode } = loader.load('services/jxfw/JxfwTerms');
      const { EvaluationService } = loader.load('services/evaluation/EvaluationService');
      const term = currentTermCode();
      assert.equal(await EvaluationService.cardProgress(), '--');
      JxfwSession.setCookie('JSESSIONID=a', 'account-a');
      assert.equal(await EvaluationService.cardProgress(), '--');

      EvaluationService.recordCardProgress('account-a', term, 3, 8);
      assert.equal(await EvaluationService.cardProgress(), '3/8');
      EvaluationService.recordCardProgress('account-a', term, 0, 0);
      assert.equal(await EvaluationService.cardProgress(), '0/0');

      EvaluationService.recordCardProgress('account-a', shiftTermCode(term, 1), 9, 9);
      assert.equal(await EvaluationService.cardProgress(), '0/0');
      EvaluationService.recordCardProgress('account-a', term, 4, 8);
      assert.equal(await EvaluationService.cardProgress(), '4/8');
      EvaluationService.recordCardProgress('account-a', term, 5, 8);
      assert.equal(await EvaluationService.cardProgress(), '5/8');

      JxfwSession.setCookie('JSESSIONID=b', 'account-b');
      assert.equal(await EvaluationService.cardProgress(), '--');
      EvaluationService.recordCardProgress('account-b', term, 1, 2);
      assert.equal(await EvaluationService.cardProgress(), '1/2');
      JxfwSession.setCookie('JSESSIONID=a2', 'account-a');
      assert.equal(await EvaluationService.cardProgress(), '5/8');

      EvaluationService.recordCardProgress('', term, 1, 1);
      EvaluationService.recordCardProgress('account-a', '', 1, 1);
      assert.equal(await EvaluationService.cardProgress(), '5/8');
      assert.equal(httpConstructed, 0);
    } finally {
      if (previous === undefined) {
        delete global.AppStorage;
      } else {
        global.AppStorage = previous;
      }
    }
  }],

  ['教评 HTTP：loadItems 拉取 getTeaDataList 后 GET teaList 覆盖本人已评状态', async () => {
    const env = createHttpEnv(async (call) => {
      if (call.url.includes('!getTeaDataList.action')) {
        return okResponse(JSON.stringify({ total: 2, rows: [simulatorRow('P1'), simulatorRow('P2')] }));
      }
      if (call.url.endsWith('/xswjxx!teaList.action')) {
        return okResponse(finishedHtml(['P2'], ['P1']));
      }
      return { responseCode: 404, result: '', header: {} };
    });
    try {
      const client = new env.EvaluationHttpClient();
      const { EvaluationService } = env.loader.load('services/evaluation/EvaluationService');
      const items = await EvaluationService.loadItems('202601', client);
      assert.equal(env.calls.length, 2);
      assert.equal(env.calls[0].method, 'POST');
      assert.ok(env.calls[0].url.includes('!getTeaDataList.action'));
      assert.equal(env.calls[1].method, 'GET');
      assert.ok(env.calls[1].url.endsWith('/xswjxx!teaList.action'));
      assert.deepEqual(items.map((item) => [item.pdm, item.evaluated]), [
        ['P1', false],
        ['P2', true]
      ]);
    } finally {
      env.restore();
    }
  }],

  ['成绩联动：wpj 未评教解析、旧缓存兼容与成绩单合并保留', async () => {
    const loader = pureLoader();
    const { JxfwGradeParser } = loader.load('services/jxfw/JxfwGradeParser');
    const { GradeMerge } = loader.load('services/grades/GradeMerge');
    const raw = JSON.stringify({
      total: 4,
      rows: [
        { xnxqdm: '202601', kcbh: 'A', kcmc: '课程A', xf: '2', zcj: '', cjjd: null,
          kcdlmc: '必修', xdfsmc: '初修', ksxzmc: '正常考试', cjztmc: '未出分', wpj: 1 },
        { xnxqdm: '202601', kcbh: 'B', kcmc: '课程B', xf: '2', zcj: '', cjjd: null,
          cjztmc: '未出分', wpj: '1' },
        { xnxqdm: '202601', kcbh: 'C', kcmc: '课程C', xf: '2', zcj: '88', cjjd: 3.8,
          cjztmc: '正常', wpj: 0 },
        { xnxqdm: '202601', kcbh: 'D', kcmc: '课程D', xf: '1', zcj: '', cjjd: null,
          cjztmc: '未评教' }
      ]
    });
    const grades = JxfwGradeParser.parsePage(raw);
    assert.equal(grades.length, 4);
    assert.equal(grades[0].unevaluated, true);
    assert.equal(grades[1].unevaluated, true);
    assert.equal(grades[2].unevaluated, false);
    assert.equal(grades[3].unevaluated, true);
    assert.equal(JxfwGradeParser.isUnevaluated(grades[0]), true);
    assert.equal(JxfwGradeParser.isUnevaluated(grades[2]), false);
    const summary = JxfwGradeParser.summary(grades);
    assert.equal(summary.totalCredits, 2);
    assert.equal(summary.earnedCredits, 2);

    const oldCacheRow = JSON.parse(JSON.stringify(grades[3]));
    delete oldCacheRow.unevaluated;
    assert.equal(oldCacheRow.unevaluated, undefined);
    assert.equal(JxfwGradeParser.isUnevaluated(oldCacheRow), true);
    const legacyRowWithScore = JSON.parse(JSON.stringify(grades[3]));
    legacyRowWithScore.score = '76';
    legacyRowWithScore.unevaluated = true;
    assert.equal(JxfwGradeParser.isUnevaluated(legacyRowWithScore), false,
      '已有单科成绩时不得继续显示未评教');

    const existing = {
      term: '202601', code: 'A', name: '课程A', credit: 2, score: '', gpa: 0,
      category: '必修', studyMode: '初修', examType: '正常考试', status: '未评教',
      unevaluated: true
    };
    const transcriptRow = {
      term: '202601', code: 'A', name: '课程A', credit: 2, score: '91', gpa: 4.1,
      category: '必修', studyMode: '初修', examType: '正常考试', status: ''
    };
    const merged = GradeMerge.mergeTranscript([transcriptRow], [existing]);
    assert.equal(merged.length, 1);
    assert.equal(merged[0].score, '91');
    assert.equal(merged[0].gpa, 4.1);
    assert.equal(merged[0].unevaluated, false);
    assert.equal(JxfwGradeParser.isUnevaluated(merged[0]), false);

    const fresh = {
      term: '202601', code: 'A', name: '课程A', credit: 2, score: '', gpa: 0,
      category: '必修', studyMode: '初修', examType: '正常考试', status: ''
    };
    const carried = GradeMerge.carryOverHidden([fresh], [{
      ...existing, score: '91', gpa: 4.1, status: '', unevaluated: true
    }]);
    assert.equal(carried[0].score, '91');
    assert.equal(carried[0].gpa, 4.1);
    assert.equal(carried[0].unevaluated, false);
    assert.equal(JxfwGradeParser.isUnevaluated(carried[0]), false);

    const explicitFalse = GradeMerge.mergeTranscript([
      { ...transcriptRow, unevaluated: false }
    ], [existing]);
    assert.equal(explicitFalse[0].unevaluated, false);
    assert.equal(merged.every((g) => typeof g.unevaluated === 'boolean'), true);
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
