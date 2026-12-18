'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { MAIN_ETS, createLoader, compileSnippet } = require('./harness.cjs');

const PERIOD_LIST = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function loadClassroomProbe() {
  const loader = createLoader();
  const models = loader.load('services/jwcwx/JwcwxModels');
  const occupancyIndex = loader.load('services/jwcwx/ClassroomOccupancyIndex');
  const engine = loader.load('domain/timetable/TimetableEngine');
  const periods = loader.load('domain/model/Periods');
  const RealIndex = occupancyIndex.ClassroomOccupancyIndex;
  let buildCalls = 0;
  class CountingIndex extends RealIndex {
    static build(items) {
      buildCalls++;
      return RealIndex.build(items);
    }
  }
  const source = fs.readFileSync(path.join(MAIN_ETS, 'pages/classroom/EmptyClassroomPage.ets'), 'utf8');
  const structStart = source.indexOf('export struct EmptyClassroomPage');
  const firstBuilder = source.indexOf('@Builder', structStart);
  assert.ok(structStart >= 0 && firstBuilder > structStart, '页面结构未找到');
  const members = source.slice(structStart, firstBuilder)
    .replace('export struct EmptyClassroomPage', 'class Probe')
    .replace(/@(?:State|Prop|Link|Consume|Provide|Observed|ObjectLink|Watch|StorageLink|StorageProp)(?:\([^)]*\))?\s*/g, '');
  const code = `${members}\n}`;
  const cacheState = {
    savedOccupancy: new Map(),
    savedRooms: new Map(),
    cachedOccupancy: new Map(),
    cachedRooms: new Map()
  };
  const cache = {
    async saveBuildings() {},
    async loadBuildings() { return []; },
    async saveRooms(context, building, rooms) { cacheState.savedRooms.set(building, rooms); },
    async loadRooms(context, building) { return cacheState.cachedRooms.get(building) || []; },
    async saveOccupancy(context, building, date, items) {
      cacheState.savedOccupancy.set(`${building}|${date}`, items);
    },
    async loadOccupancy(context, building, date) {
      return cacheState.cachedOccupancy.get(`${building}|${date}`) || [];
    },
    async loadOccupancyIfPresent(context, building, date) {
      const key = `${building}|${date}`;
      return cacheState.cachedOccupancy.has(key) ? cacheState.cachedOccupancy.get(key) : null;
    }
  };
  const deps = {
    TimetableRepository: { getCurrentSemester: async () => null },
    JwcwxClient: class {},
    JwcwxCache: cache,
    JwcwxError: models.JwcwxError,
    JwcwxErrorKind: models.JwcwxErrorKind,
    OccupancyType: models.OccupancyType,
    ClassroomOccupancyIndex: CountingIndex,
    isoDate: engine.isoDate,
    mondayOf: engine.mondayOf,
    parseIsoDate: engine.parseIsoDate,
    weekOf: engine.weekOf,
    DEFAULT_PERIOD_TIMES: periods.DEFAULT_PERIOD_TIMES
  };
  const prefix = "const PERIODS = [1,2,3,4,5,6,7,8,9,10,11,12];\n" +
    "const WEEKDAYS = ['一','二','三','四','五','六','日'];\n";
  const Probe = compileSnippet(`${prefix}${code}`, deps, 'Probe');
  return { Probe, models, RealIndex, cacheState, buildCalls: () => buildCalls };
}

function occupancyItem(id, roomCode, periods, extra) {
  return {
    id,
    roomCode,
    roomName: '教室',
    periods,
    periodCode: '',
    courseName: '',
    teacher: '',
    className: '',
    note: '',
    type: 'COURSE',
    count: 1,
    ...(extra || {})
  };
}

function makeClassroomProbe(env, building, date, rooms) {
  const requests = [];
  const roomCalls = [];
  const defaultRooms = rooms || null;
  const client = {
    async fetchRooms(code) {
      roomCalls.push(code);
      if (defaultRooms !== null) {
        return defaultRooms.slice();
      }
      return [{ code: `room-${code}`, name: '教室', capacity: 30 }];
    },
    fetchOccupancy(code, day) {
      const request = deferred();
      requests.push({ building: code, date: day, ...request });
      return request.promise;
    }
  };
  const probe = new env.Probe();
  Object.assign(probe, {
    client,
    selectedBuildingCode: building,
    selectedDate: date,
    rooms: defaultRooms !== null ? defaultRooms.slice() :
      [{ code: `room-${building}`, name: '教室', capacity: 30 }],
    roomsBuildingCode: building,
    occupancyDataKey: '',
    occupancyReady: false,
    requestSeq: 0,
    occupancies: [],
    loading: false,
    error: '',
    offline: false,
    needLogin: false,
    context: () => ({})
  });
  return { probe, requests, roomCalls };
}

const JWCWX_BUILDINGS_JSON = JSON.stringify({
  code: 0,
  message: '',
  data: [{
    jzwdm: 'B1',
    jzwbh: '01',
    jzwmc: '一号楼',
    szxqdm: 'C1',
    xqmc: '大学城'
  }]
});

const JWCWX_ROOMS_HTML =
  '<table><tr><th class="js">101</th><td class="qk-A101-seat" data-rnrs="30"></td></tr></table>';

const JWCWX_OCCUPANCY_JSON = JSON.stringify({
  code: 0,
  message: '',
  data: [{
    dm: 'occ-1',
    jxcddm: 'A101',
    jxcdmc: '101',
    jcdm: '0102',
    jcdm2: '1,2',
    kcmc: '高等数学',
    teaxms: '张老师',
    jxbmc: '1班',
    sknrjj: '',
    sytype: '1',
    rs: 30
  }]
});

async function waitForJwcwx(predicate, label) {
  for (let i = 0; i < 100; i++) {
    if (predicate()) {
      return;
    }
    await new Promise((resolve) => setImmediate(resolve));
  }
  throw new Error(`等待超时：${label}`);
}

function createJwcwxHttpEnv(options) {
  const settings = options || {};
  const loader = createLoader();
  const state = {
    requests: [],
    logins: [],
    credLoads: 0,
    destroyed: 0,
    credentials: settings.credentials === undefined
      ? { username: 'student-1', password: 'password-1' }
      : settings.credentials,
    handler: settings.handler || (() => ({
      responseCode: 200,
      result: JWCWX_BUILDINGS_JSON,
      header: {},
      cookies: ''
    })),
    loginSource: settings.loginSource || ((username, password, count) =>
      `JSESSIONID=session-${count}`)
  };
  const http = {
    RequestMethod: { GET: 'GET', POST: 'POST' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      return {
        on() {},
        async request(url, requestOptions) {
          const call = {
            url,
            method: requestOptions.method,
            header: { ...(requestOptions.header || {}) },
            usingCache: requestOptions.usingCache,
            maxRedirects: requestOptions.maxRedirects
          };
          state.requests.push(call);
          const response = await state.handler(call, state);
          if (response === null || response === undefined) {
            return { responseCode: 500, header: {}, cookies: '', result: '' };
          }
          if (response.reject !== undefined) {
            throw new Error(String(response.reject));
          }
          return {
            responseCode: response.responseCode === undefined ? 200 : response.responseCode,
            header: response.header || {},
            cookies: typeof response.cookies === 'string' ? response.cookies : '',
            result: typeof response.result === 'string' ? response.result : ''
          };
        },
        destroy() {
          state.destroyed++;
        }
      };
    }
  };
  loader.provide('@kit.NetworkKit', { http });
  loader.provide('@kit.BasicServicesKit', {
    BusinessError: class BusinessError extends Error {}
  });
  loader.mock('services/jxfw/CredentialsStore', {
    CredentialsStore: {
      async load() {
        state.credLoads++;
        return state.credentials;
      },
      async save() {},
      async clear() {}
    },
    SavedCredentials: class SavedCredentials {}
  });
  loader.mock('services/jxfw/CasLoginService', {
    CasLoginService: {
      async loginForService(username, password, service) {
        const entry = {
          username,
          password,
          service,
          index: state.logins.length + 1
        };
        state.logins.push(entry);
        return await state.loginSource(username, password, entry.index, service);
      }
    }
  });
  const { JwcwxClient } = loader.load('services/jwcwx/JwcwxClient');
  const models = loader.load('services/jwcwx/JwcwxModels');
  return {
    loader,
    models,
    JwcwxClient,
    state,
    calls: state.requests
  };
}

function refTitle(item) {
  if (item.courseName.length > 0) {
    return item.courseName;
  }
  if (item.note.length > 0) {
    return item.note;
  }
  if (item.type === 'COURSE') {
    return '上课';
  }
  if (item.type === 'BORROWED') {
    return '借用';
  }
  if (item.type === 'LOCKED') {
    return '锁定';
  }
  if (item.type === 'EXAM') {
    return '考试';
  }
  return '占用';
}

function refFree(items, roomCode) {
  return PERIOD_LIST.filter((period) =>
    !items.some((item) => item.roomCode === roomCode && item.periods.includes(period)));
}

function refPeriodText(periods) {
  if (periods.length === 0) {
    return '无';
  }
  const result = [];
  let start = periods[0];
  let previous = periods[0];
  for (let i = 1; i <= periods.length; i++) {
    const current = i < periods.length ? periods[i] : -1;
    if (current !== previous + 1) {
      result.push(start === previous ? `${start}` : `${start}-${previous}`);
      start = current;
    }
    previous = current === -1 ? previous : current;
  }
  return result.join('、');
}

function refSummary(items, roomCode) {
  const roomItems = items.filter((item) => item.roomCode === roomCode);
  if (roomItems.length === 0) {
    return '全天空闲';
  }
  return roomItems.slice(0, 2).map(refTitle).join(' · ');
}

function refMatches(items, roomCode, filter) {
  if (filter === 'all') {
    return true;
  }
  const free = refFree(items, roomCode);
  if (filter === 'free') {
    return free.length === PERIOD_LIST.length;
  }
  const bounds = filter.split('-');
  if (bounds.length !== 2) {
    return true;
  }
  const start = Number.parseInt(bounds[0], 10);
  const end = Number.parseInt(bounds[1], 10);
  if (Number.isNaN(start) || Number.isNaN(end)) {
    return true;
  }
  for (let period = start; period <= end; period++) {
    if (!free.includes(period)) {
      return false;
    }
  }
  return true;
}

function refColor(item) {
  if (item === null) {
    return '#E4E7EC';
  }
  return item.type === 'COURSE' ? '#BBD8FF' : '#FFC1C1';
}

function makeEquivalenceFixture() {
  const rooms = [
    { code: 'A', name: 'A101', capacity: 30 },
    { code: 'B', name: 'B202', capacity: 40 },
    { code: 'C', name: 'C303', capacity: 50 },
    { code: 'D', name: 'D404', capacity: 60 },
    { code: 'E', name: 'E505', capacity: 70 }
  ];
  const items = [
    occupancyItem('a1', 'A', [1, 2], { courseName: '数学' }),
    occupancyItem('a2', 'A', [2, 5], { note: '借用', type: 'BORROWED' }),
    occupancyItem('a3', 'A', [5, 6], { type: 'LOCKED' }),
    occupancyItem('b1', 'B', [12], { note: '考试', type: 'EXAM' }),
    occupancyItem('b2', 'B', [11], { type: 'OTHER' }),
    occupancyItem('d1', 'D', [], { courseName: '空节' }),
    occupancyItem('e1', 'E', [0, 13], { type: 'LOCKED' }),
    occupancyItem('z1', 'Z', [1], { courseName: '别处' })
  ];
  return { rooms, items };
}

const tests = [
  ['空教室索引：单趟索引与旧逐项扫描结果等价，重复读取不重建', async () => {
    const env = loadClassroomProbe();
    const { rooms, items } = makeEquivalenceFixture();
    const indexModule = env.RealIndex;
    const index = indexModule.build(items);
    for (const room of rooms) {
      const free = refFree(items, room.code);
      assert.deepEqual(index.freePeriods(room.code), free);
      assert.equal(index.freePeriodText(room.code), refPeriodText(free));
      assert.equal(index.summary(room.code), refSummary(items, room.code));
      assert.equal(index.isAllFree(room.code), free.length === PERIOD_LIST.length);
      assert.equal(index.freePeriodCount(room.code), free.length);
      for (const period of [0, 1, 2, 5, 6, 11, 12, 13]) {
        const expected = items.find((item) =>
          item.roomCode === room.code && item.periods.includes(period)) || null;
        assert.equal(index.isOccupied(room.code, period), expected !== null);
        assert.deepEqual(index.occupancyAt(room.code, period), expected);
        assert.equal(index.colorAt(room.code, period), refColor(expected));
      }
    }
    assert.deepEqual(index.itemsForRoom('A').map((item) => item.id), ['a1', 'a2', 'a3']);
    assert.equal(index.summary('missing'), '全天空闲');
    assert.equal(index.freePeriodText('missing'), '1-12');

    const probe = new env.Probe();
    Object.assign(probe, {
      occupancies: items,
      occupancyDataKey: 'B1|Mon',
      occupancyReady: true,
      rooms,
      selectedFilter: 'all',
      loading: false
    });
    assert.equal(probe.occupancyAt(rooms[0], 2).id, 'a1');
    assert.equal(env.buildCalls(), 1);
    for (const room of rooms) {
      const free = refFree(items, room.code);
      assert.deepEqual(probe.freePeriods(room), free);
      assert.equal(probe.freePeriodCount(room), free.length);
      assert.equal(probe.freePeriodText(room), refPeriodText(free));
      assert.equal(probe.periodText(free), refPeriodText(free));
      assert.equal(probe.occupiedText(room), refSummary(items, room.code));
      for (const period of PERIOD_LIST) {
        const expected = items.find((item) =>
          item.roomCode === room.code && item.periods.includes(period)) || null;
        assert.equal(probe.isOccupied(room, period), expected !== null);
        assert.deepEqual(probe.occupancyAt(room, period), expected);
        assert.equal(probe.periodColor(room, period), refColor(expected));
      }
      assert.equal(probe.occupancyColor(null), '#E4E7EC');
      assert.equal(probe.occupancyColor(probe.occupancyAt(room, 1) || items[0]),
        refColor(probe.occupancyAt(room, 1) || items[0]));
      for (const filter of ['all', 'free', '1-4', '5-8', '9-12', 'bad', '10-14']) {
        probe.selectedFilter = filter;
        assert.equal(probe.matchesFilter(room), refMatches(items, room.code, filter));
      }
    }
    for (const filter of ['all', 'free', '1-4', '5-8', '9-12', 'bad', '10-14']) {
      probe.selectedFilter = filter;
      const expectedRooms = rooms.filter((room) => refMatches(items, room.code, filter))
        .map((room) => room.code);
      assert.deepEqual(probe.visibleRooms().map((room) => room.code), expectedRooms);
      assert.deepEqual(probe.visibleRooms().map((room) => room.code), expectedRooms);
    }
    assert.equal(env.buildCalls(), 1);
  }],

  ['空教室索引：同楼同日刷新更新内容 key、只重建一次，旧响应不覆盖', async () => {
    const env = loadClassroomProbe();
    const { probe, requests } = makeClassroomProbe(env, 'B1', 'Mon');
    const room = probe.rooms[0];
    const first = probe.loadOccupancy();
    assert.equal(requests.length, 1);
    requests[0].resolve([occupancyItem('first', 'room-B1', [1], { courseName: '旧课' })]);
    await first;
    assert.equal(env.buildCalls(), 1);
    assert.equal(probe.occupiedText(room), '旧课');
    assert.equal(probe.freePeriodCount(room), 11);
    const keyBefore = probe.roomRenderKey(room);

    const refresh = probe.loadOccupancy();
    assert.equal(requests.length, 2);
    assert.equal(probe.roomRenderKey(room), keyBefore);
    requests[1].resolve([occupancyItem('second', 'room-B1', [1, 2], { courseName: '新课' })]);
    await refresh;
    assert.equal(env.buildCalls(), 2);
    assert.equal(probe.occupiedText(room), '新课');
    assert.equal(probe.freePeriodCount(room), 10);
    assert.deepEqual(probe.visibleRooms().map((item) => item.code), ['room-B1']);
    const keyAfter = probe.roomRenderKey(room);
    assert.notEqual(keyAfter, keyBefore);
    assert.deepEqual(env.cacheState.savedOccupancy.get('B1|Mon').map((item) => item.id), ['second']);

    probe.selectedFilter = 'free';
    assert.equal(probe.roomRenderKey(room), keyAfter);
    assert.deepEqual(probe.visibleRooms(), []);
    assert.equal(env.buildCalls(), 2);

    const older = probe.loadOccupancy();
    const newer = probe.loadOccupancy();
    assert.equal(requests.length, 4);
    requests[3].resolve([occupancyItem('newer', 'room-B1', [3], { courseName: '最新' })]);
    await newer;
    const keyNewest = probe.roomRenderKey(room);
    assert.equal(env.buildCalls(), 3);
    assert.equal(probe.occupiedText(room), '最新');
    requests[2].resolve([occupancyItem('older', 'room-B1', [1], { courseName: '过期' })]);
    await older;
    assert.equal(probe.occupiedText(room), '最新');
    assert.equal(probe.roomRenderKey(room), keyNewest);
    assert.equal(probe.freePeriodCount(room), 11);
    assert.equal(env.buildCalls(), 3);
    assert.deepEqual(env.cacheState.savedOccupancy.get('B1|Mon').map((item) => item.id), ['newer']);
  }],

  ['空教室索引：切日、换楼旧响应与离线无缓存/空列表不串数据', async () => {
    const env = loadClassroomProbe();
    const { probe, requests } = makeClassroomProbe(env, 'B1', 'Mon');
    const room = probe.rooms[0];
    const monLoad = probe.loadOccupancy();
    probe.selectedDate = 'Tue';
    const tueLoad = probe.loadOccupancy();
    assert.equal(requests.length, 2);
    assert.deepEqual(probe.occupancies, []);
    assert.equal(probe.occupancyReady, false);
    requests[1].resolve([occupancyItem('tue', 'room-B1', [5], { courseName: '周二课' })]);
    await tueLoad;
    assert.equal(env.buildCalls(), 1);
    assert.equal(probe.occupiedText(room), '周二课');
    assert.equal(probe.freePeriodCount(room), 11);
    const keyTue = probe.roomRenderKey(room);
    requests[0].resolve([occupancyItem('mon', 'room-B1', [1], { courseName: '周一课' })]);
    await monLoad;
    assert.equal(probe.selectedDate, 'Tue');
    assert.equal(probe.occupiedText(room), '周二课');
    assert.equal(probe.roomRenderKey(room), keyTue);
    assert.equal(env.buildCalls(), 1);
    assert.deepEqual(env.cacheState.savedOccupancy.get('B1|Tue').map((item) => item.id), ['tue']);

    probe.selectedDate = 'Wed';
    const wedOffline = probe.loadOccupancy();
    assert.deepEqual(probe.occupancies, []);
    assert.equal(probe.occupancyReady, false);
    requests[2].reject(new env.models.JwcwxError('network down', env.models.JwcwxErrorKind.NETWORK));
    await wedOffline;
    assert.deepEqual(probe.occupancies, []);
    assert.equal(probe.occupancyReady, false);
    assert.equal(probe.offline, false);
    assert.equal(probe.error, 'network down');
    assert.equal(probe.freePeriodCount(room), 12);
    assert.deepEqual(probe.visibleRooms().map((item) => item.code), ['room-B1']);
    assert.equal(env.buildCalls(), 1);

    env.cacheState.cachedOccupancy.set('B1|Thu', []);
    probe.selectedDate = 'Thu';
    const thuOffline = probe.loadOccupancy();
    requests[3].reject(new env.models.JwcwxError('network down', env.models.JwcwxErrorKind.NETWORK));
    await thuOffline;
    assert.deepEqual(probe.occupancies, []);
    assert.equal(probe.occupancyReady, true);
    assert.equal(probe.offline, true);
    assert.ok(probe.error.includes('本地缓存'));
    assert.equal(probe.occupiedText(room), '全天空闲');
    assert.equal(probe.freePeriodCount(room), 12);
    assert.equal(probe.selectedFilter, 'all');
    assert.equal(env.buildCalls(), 2);

    const env2 = loadClassroomProbe();
    const city = makeClassroomProbe(env2, 'B1', 'Mon');
    const b1Load = city.probe.loadOccupancy();
    city.probe.selectedBuildingCode = 'B2';
    const b2Load = city.probe.loadOccupancy();
    await new Promise((resolve) => setImmediate(resolve));
    const b2Request = city.requests.find((request) => request.building === 'B2');
    assert.ok(b2Request);
    b2Request.resolve([occupancyItem('b2', 'room-B2', [2], { courseName: 'B2课' })]);
    await b2Load;
    const b2Room = city.probe.rooms[0];
    assert.equal(city.probe.occupiedText(b2Room), 'B2课');
    const b2Key = city.probe.roomRenderKey(b2Room);
    assert.equal(env2.buildCalls(), 1);
    city.requests.find((request) => request.building === 'B1').resolve(
      [occupancyItem('b1', 'room-B1', [1], { courseName: 'B1课' })]);
    await b1Load;
    assert.equal(city.probe.selectedBuildingCode, 'B2');
    assert.equal(city.probe.occupiedText(b2Room), 'B2课');
    assert.equal(city.probe.roomRenderKey(b2Room), b2Key);
    assert.equal(env2.buildCalls(), 1);
    assert.deepEqual(env2.cacheState.savedOccupancy.get('B2|Mon').map((item) => item.id), ['b2']);
  }],

  ['空教室索引：周课表复用当天索引，不重复请求或扫描占用', async () => {
    const env = loadClassroomProbe();
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const { probe, requests } = makeClassroomProbe(env, 'B1', 'Mon');
    probe.days = days.map((iso, index) => ({
      iso,
      weekday: ['一', '二', '三', '四', '五', '六', '日'][index],
      label: `9/${index + 1}`,
      today: index === 0
    }));
    const room = probe.rooms[0];
    const currentLoad = probe.loadOccupancy();
    requests[0].resolve([
      occupancyItem('mon-a', 'room-B1', [1, 2], { courseName: '周一A' }),
      occupancyItem('mon-empty', 'room-B1', [], { courseName: '空节' }),
      occupancyItem('mon-other', 'room-other', [3], { courseName: '他室' })
    ]);
    await currentLoad;
    assert.equal(env.buildCalls(), 1);

    const fetchDates = [];
    probe.client = {
      async fetchRooms() {
        throw new Error('不应重取教室');
      },
      async fetchOccupancy(code, date) {
        fetchDates.push(date);
        return [
          occupancyItem(`x-${date}`, 'room-B1', [4, 5], { courseName: `${date}课` }),
          occupancyItem(`y-${date}`, 'room-B1', [], { courseName: '无节' }),
          occupancyItem(`z-${date}`, 'room-other', [6], { courseName: '他室' })
        ];
      }
    };
    await probe.openRoom(room);
    assert.deepEqual(fetchDates, ['Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']);
    assert.equal(probe.roomWeek.length, 7);
    assert.deepEqual(probe.roomWeek[0].items.map((item) => item.id), ['mon-a']);
    for (let i = 1; i < probe.roomWeek.length; i++) {
      assert.deepEqual(probe.roomWeek[i].items.map((item) => item.id), [`x-${days[i]}`]);
    }
    assert.equal(env.buildCalls(), 1);
  }],

  ['空教室 HTTP：真实客户端正常查询、关闭缓存并绑定会话 Cookie', async () => {
    const env = createJwcwxHttpEnv({
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
        }
        if (call.url.includes('/classroom/B1?')) {
          return { responseCode: 200, result: JWCWX_ROOMS_HTML, header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const client = new env.JwcwxClient();
    const buildings = await client.fetchBuildings();
    assert.equal(buildings.length, 1);
    assert.equal(buildings[0].name, '一号楼');
    const rooms = await client.fetchRooms('B1');
    assert.equal(rooms.length, 1);
    assert.equal(rooms[0].code, 'A101');
    assert.equal(rooms[0].capacity, 30);
    const occupancy = await client.fetchOccupancy('B1', '2026-09-07');
    assert.equal(occupancy.length, 1);
    assert.deepEqual(occupancy[0].periods, [1, 2]);
    assert.equal(occupancy[0].courseName, '高等数学');

    assert.equal(env.state.logins.length, 1);
    assert.equal(env.state.logins[0].service, 'http://jwcwx.gdut.edu.cn/login/cas');
    assert.equal(env.calls.length, 4);
    for (const call of env.calls) {
      assert.equal(call.url.startsWith('https://jwcwx.gdut.edu.cn/'), true);
      assert.equal(call.usingCache, false);
      assert.equal(call.maxRedirects, 0);
      assert.equal(call.header.Cookie, 'JSESSIONID=session-1');
    }
    assert.equal(env.calls[0].url,
      'https://jwcwx.gdut.edu.cn/free-class-room/buildingData?jwCode=');
    assert.ok(env.calls[2].url.endsWith('/classroom/B1?jwCode='));
    assert.ok(env.calls[3].url.endsWith(
      '/classroomUsedData?jwCode=&jzwdm=B1&rq=2026-09-07'));
    assert.equal(env.state.destroyed, env.calls.length);
  }],

  ['空教室 HTTP：401 触发只重登一次并保留业务结果', async () => {
    let occupancyCount = 0;
    const env = createJwcwxHttpEnv({
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          occupancyCount++;
          if (occupancyCount === 1) {
            return { responseCode: 401, result: '', header: {} };
          }
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const client = new env.JwcwxClient();
    const items = await client.fetchOccupancy('B1', '2026-09-07');
    assert.equal(items.length, 1);
    assert.equal(items[0].courseName, '高等数学');
    assert.equal(env.state.logins.length, 2);
    const occupancyCalls = env.calls.filter((call) =>
      call.url.includes('/classroomUsedData'));
    assert.equal(occupancyCalls.length, 2);
    assert.equal(occupancyCalls[0].header.Cookie, 'JSESSIONID=session-1');
    assert.equal(occupancyCalls[1].header.Cookie, 'JSESSIONID=session-2');
    const verifyCalls = env.calls.filter((call) => call.url.includes('/buildingData'));
    assert.equal(verifyCalls.length, 2);
    assert.equal(verifyCalls[0].header.Cookie, 'JSESSIONID=session-1');
    assert.equal(verifyCalls[1].header.Cookie, 'JSESSIONID=session-2');
    for (const call of env.calls) {
      assert.equal(call.usingCache, false);
    }

    let failOccupancy = true;
    const failEnv = createJwcwxHttpEnv({
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          if (failOccupancy) {
            return { responseCode: 401, result: '', header: {} };
          }
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const failClient = new failEnv.JwcwxClient();
    await assert.rejects(
      failClient.fetchOccupancy('B1', '2026-09-07'),
      (error) => error instanceof failEnv.models.JwcwxError &&
        error.kind === failEnv.models.JwcwxErrorKind.SESSION
    );
    assert.equal(failEnv.state.logins.length, 2);
    const failedOccupancy = failEnv.calls.filter((call) =>
      call.url.includes('/classroomUsedData'));
    assert.equal(failedOccupancy.length, 2);
    assert.equal(failedOccupancy[0].header.Cookie, 'JSESSIONID=session-1');
    assert.equal(failedOccupancy[1].header.Cookie, 'JSESSIONID=session-2');
    assert.equal(failEnv.calls.filter((call) => call.url.includes('/buildingData')).length, 2);
    failOccupancy = false;
    const recoveredItems = await failClient.fetchOccupancy('B1', '2026-09-07');
    assert.equal(recoveredItems.length, 1);
    assert.equal(failEnv.state.logins.length, 3);
    const lastCall = failEnv.calls[failEnv.calls.length - 1];
    assert.equal(lastCall.header.Cookie, 'JSESSIONID=session-3');
  }],

  ['空教室 HTTP：仅在业务 -403 明确要求登录时恢复一次', async () => {
    for (const loginRequired of [true, false]) {
      const env = createJwcwxHttpEnv({ handler: async call => {
        if (call.url.includes('/buildingData')) return { responseCode: 200, result: JWCWX_BUILDINGS_JSON };
        if (call.header.Cookie === 'JSESSIONID=session-1') {
          return { responseCode: 200, result: JSON.stringify({
            code: -403, message: loginRequired ? '您无权请求该资源，请先登录' : '无权访问'
          }) };
        }
        return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON };
      } });
      const query = new env.JwcwxClient().fetchOccupancy('B1', '2026-09-07');
      if (loginRequired) assert.equal((await query).length, 1);
      else await assert.rejects(query, error => error.kind === 'PROTOCOL');
      assert.equal(env.state.logins.length, loginRequired ? 2 : 1);
    }
  }],

  ['空教室 HTTP：拒绝跨域跳转，正常同域跳转保留 Cookie', async () => {
    let buildingCount = 0;
    const env = createJwcwxHttpEnv({
      handler: async (call) => {
        if (call.url === 'https://jwcwx.gdut.edu.cn/free-class-room/buildingData?jwCode=') {
          buildingCount++;
          if (buildingCount === 1) {
            return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
          }
          if (buildingCount === 2) {
            return {
              responseCode: 302,
              header: {
                location: 'https://other.example/collect',
                'set-cookie': 'JSESSIONID=redirect-poison; Domain=other.example'
              },
              result: ''
            };
          }
        }
        if (call.url.includes('/classroomUsedData')) {
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        if (call.url.includes('/classroom/B1?')) {
          return {
            responseCode: 302,
            header: { location: '/free-class-room/classroom-final' },
            result: ''
          };
        }
        if (call.url === 'https://jwcwx.gdut.edu.cn/free-class-room/classroom-final') {
          return { responseCode: 200, result: JWCWX_ROOMS_HTML, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const client = new env.JwcwxClient();
    await assert.rejects(client.fetchBuildings(), error => error.kind === 'PROTOCOL');
    const occupancy = await client.fetchOccupancy('B1', '2026-09-07');
    assert.equal(occupancy.length, 1);
    const rooms = await client.fetchRooms('B1');
    assert.equal(rooms.length, 1);

    const crossCalls = env.calls.filter((call) =>
      call.url === 'https://other.example/collect');
    assert.equal(crossCalls.length, 0);
    assert.equal(env.state.logins.length, 1);
    const jwcwxCalls = env.calls.filter((call) =>
      call.url.startsWith('https://jwcwx.gdut.edu.cn/'));
    assert.equal(jwcwxCalls.length, 5);
    for (const call of jwcwxCalls) {
      assert.equal(call.usingCache, false);
      assert.equal(call.header.Cookie, 'JSESSIONID=session-1');
    }
    assert.equal(env.calls.some((call) =>
      call.header.Cookie && (call.header.Cookie.includes('evil') ||
        call.header.Cookie.includes('poison'))), false);
    const redirectFollow = env.calls.find((call) =>
      call.url === 'https://jwcwx.gdut.edu.cn/free-class-room/classroom-final');
    assert.ok(redirectFollow);
    assert.equal(redirectFollow.header.Cookie, 'JSESSIONID=session-1');
  }],

  ['空教室 HTTP：并发请求共享登录与重登，旧响应不覆盖新会话', async () => {
    const coldGate = deferred();
    let coldCalls = 0;
    const coldEnv = createJwcwxHttpEnv({
      loginSource: async (username, password, count) => {
        coldCalls++;
        if (count === 1) {
          return await coldGate.promise;
        }
        return `JSESSIONID=session-${count}`;
      },
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
        }
        if (call.url.includes('/classroom/B1?')) {
          return { responseCode: 200, result: JWCWX_ROOMS_HTML, header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const coldClient = new coldEnv.JwcwxClient();
    const coldPending = Promise.all([
      coldClient.fetchRooms('B1'),
      coldClient.fetchOccupancy('B1', '2026-09-07')
    ]);
    await waitForJwcwx(() => coldEnv.state.logins.length === 1, '冷启动登录开始');
    assert.equal(coldEnv.state.logins.length, 1);
    coldGate.resolve('JSESSIONID=session-1');
    const [coldRooms, coldOccupancy] = await coldPending;
    assert.equal(coldRooms.length, 1);
    assert.equal(coldOccupancy.length, 1);
    assert.equal(coldCalls, 1);
    assert.equal(coldEnv.state.logins.length, 1);
    assert.equal(coldEnv.state.credLoads, 1);
    const coldRequests = coldEnv.calls.filter((call) =>
      !call.url.includes('/buildingData'));
    assert.equal(coldRequests.length, 2);
    for (const call of coldRequests) {
      assert.equal(call.header.Cookie, 'JSESSIONID=session-1');
      assert.equal(call.usingCache, false);
    }

    const reloginGate = deferred();
    const reloginEnv = createJwcwxHttpEnv({
      loginSource: async (username, password, count) => {
        if (count === 1) {
          return 'JSESSIONID=session-1';
        }
        if (count === 2) {
          return await reloginGate.promise;
        }
        return `JSESSIONID=session-${count}`;
      },
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          if (call.header.Cookie === 'JSESSIONID=session-1') {
            return { responseCode: 401, result: '', header: {} };
          }
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const reloginClient = new reloginEnv.JwcwxClient();
    await reloginClient.fetchBuildings();
    const concurrent = Promise.all([
      reloginClient.fetchOccupancy('B1', '2026-09-07'),
      reloginClient.fetchOccupancy('B1', '2026-09-08')
    ]);
    await waitForJwcwx(() => reloginEnv.state.logins.length === 2, '并发重登开始');
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(reloginEnv.state.logins.length, 2);
    reloginGate.resolve('JSESSIONID=session-2');
    const concurrentItems = await concurrent;
    assert.equal(concurrentItems[0].length, 1);
    assert.equal(concurrentItems[1].length, 1);
    assert.equal(reloginEnv.state.logins.length, 2);
    const reloginOccupancyCalls = reloginEnv.calls.filter((call) =>
      call.url.includes('/classroomUsedData'));
    assert.equal(reloginOccupancyCalls.length, 4);
    assert.deepEqual(reloginOccupancyCalls.map((call) => call.header.Cookie), [
      'JSESSIONID=session-1', 'JSESSIONID=session-1',
      'JSESSIONID=session-2', 'JSESSIONID=session-2'
    ]);
    assert.equal(reloginEnv.calls.every((call) => call.usingCache === false), true);

    const staleGate = deferred();
    let staleCalls = 0;
    const staleEnv = createJwcwxHttpEnv({
      loginSource: async (username, password, count) => `JSESSIONID=session-${count}`,
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          staleCalls++;
          if (staleCalls === 1) {
            return await staleGate.promise;
          }
          if (call.header.Cookie === 'JSESSIONID=session-1') {
            return { responseCode: 401, result: '', header: {} };
          }
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const staleClient = new staleEnv.JwcwxClient();
    await staleClient.fetchBuildings();
    const staleFirst = staleClient.fetchOccupancy('B1', '2026-09-07');
    await waitForJwcwx(() => staleCalls === 1, '旧请求挂起');
    const staleSecond = await staleClient.fetchOccupancy('B1', '2026-09-08');
    assert.equal(staleSecond.length, 1);
    assert.equal(staleEnv.state.logins.length, 2);
    staleGate.resolve({
      responseCode: 401,
      result: '',
      header: { 'set-cookie': 'JSESSIONID=stale; Path=/' }
    });
    const staleFirstItems = await staleFirst;
    assert.equal(staleFirstItems.length, 1);
    assert.equal(staleEnv.state.logins.length, 2);
    const staleThird = await staleClient.fetchOccupancy('B1', '2026-09-09');
    assert.equal(staleThird.length, 1);
    assert.equal(staleEnv.state.logins.length, 2);
    const staleOccupancyCalls = staleEnv.calls.filter((call) =>
      call.url.includes('/classroomUsedData'));
    assert.equal(staleOccupancyCalls.length, 5);
    assert.deepEqual(staleOccupancyCalls.map((call) => call.header.Cookie), [
      'JSESSIONID=session-1', 'JSESSIONID=session-1',
      'JSESSIONID=session-2', 'JSESSIONID=session-2', 'JSESSIONID=session-2'
    ]);
    assert.equal(staleEnv.calls.some((call) =>
      call.header.Cookie === 'JSESSIONID=stale'), false);
  }],

  ['空教室 HTTP：登录校验中会话失效不标记已登录且只重登一次', async () => {
    let buildingCount = 0;
    const env = createJwcwxHttpEnv({
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          buildingCount++;
          if (buildingCount === 1) {
            return { responseCode: 401, result: '', header: {} };
          }
          return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          return { responseCode: 200, result: JWCWX_OCCUPANCY_JSON, header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const client = new env.JwcwxClient();
    await assert.rejects(
      client.fetchOccupancy('B1', '2026-09-07'),
      (error) => error instanceof env.models.JwcwxError &&
        error.kind === env.models.JwcwxErrorKind.SESSION
    );
    assert.equal(env.state.logins.length, 1);
    assert.equal(env.calls.length, 1);
    assert.equal(env.calls[0].url.includes('/buildingData'), true);
    assert.equal(env.calls[0].header.Cookie, 'JSESSIONID=session-1');
    assert.equal(env.state.credLoads, 1);
    assert.equal(env.state.destroyed, 1);

    const items = await client.fetchOccupancy('B1', '2026-09-07');
    assert.equal(items.length, 1);
    assert.equal(env.state.logins.length, 2);
    const occupancyCalls = env.calls.filter((call) =>
      call.url.includes('/classroomUsedData'));
    assert.equal(occupancyCalls.length, 1);
    assert.equal(occupancyCalls[0].header.Cookie, 'JSESSIONID=session-2');

    let reloginBuildings = 0;
    const reloginEnv = createJwcwxHttpEnv({
      handler: async (call) => {
        if (call.url.includes('/buildingData')) {
          reloginBuildings++;
          if (reloginBuildings === 1) {
            return { responseCode: 200, result: JWCWX_BUILDINGS_JSON, header: {} };
          }
          return { responseCode: 401, result: '', header: {} };
        }
        if (call.url.includes('/classroomUsedData')) {
          return { responseCode: 401, result: '', header: {} };
        }
        return { responseCode: 404, result: '', header: {} };
      }
    });
    const reloginClient = new reloginEnv.JwcwxClient();
    await assert.rejects(
      reloginClient.fetchOccupancy('B1', '2026-09-07'),
      (error) => error instanceof reloginEnv.models.JwcwxError &&
        error.kind === reloginEnv.models.JwcwxErrorKind.SESSION
    );
    assert.equal(reloginEnv.state.logins.length, 2);
    assert.equal(reloginEnv.calls.filter((call) =>
      call.url.includes('/buildingData')).length, 2);
    assert.equal(reloginEnv.calls.filter((call) =>
      call.url.includes('/classroomUsedData')).length, 1);
    assert.equal(reloginEnv.calls[2].header.Cookie, 'JSESSIONID=session-2');
    assert.equal(reloginEnv.state.destroyed, reloginEnv.calls.length);
  }]
];

module.exports = { tests };
