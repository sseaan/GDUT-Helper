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
  }]
];

module.exports = { tests };
