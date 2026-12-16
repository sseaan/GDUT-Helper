import { ClassroomOccupancy, OccupancyType } from './JwcwxModels';

const PERIOD_COUNT: number = 12;
const FREE_COLOR: string = '#E4E7EC';
const COURSE_COLOR: string = '#BBD8FF';
const OTHER_COLOR: string = '#FFC1C1';

interface RoomBuildState {
  items: ClassroomOccupancy[];
  occupied: boolean[];
  firstByPeriod: (ClassroomOccupancy | null)[];
}

export interface RoomOccupancyView {
  items: ClassroomOccupancy[];
  occupied: boolean[];
  firstByPeriod: (ClassroomOccupancy | null)[];
  barColors: string[];
  freePeriods: number[];
  freeText: string;
  summary: string;
  allFree: boolean;
}

function occupiedGrid(): boolean[] {
  const result: boolean[] = [];
  for (let period = 0; period <= PERIOD_COUNT; period++) {
    result.push(false);
  }
  return result;
}

function firstGrid(): (ClassroomOccupancy | null)[] {
  const result: (ClassroomOccupancy | null)[] = [];
  for (let period = 0; period <= PERIOD_COUNT; period++) {
    result.push(null);
  }
  return result;
}

/** 某楼栋某日占用数据的房间索引：一次遍历分组到房间与 12 节。 */
export class ClassroomOccupancyIndex {
  private static sharedEmpty: ClassroomOccupancyIndex | null = null;
  private rooms: Map<string, RoomOccupancyView> = new Map<string, RoomOccupancyView>();
  private emptyView: RoomOccupancyView;

  constructor() {
    const freePeriods: number[] = [];
    const colors: string[] = [];
    for (let period = 1; period <= PERIOD_COUNT; period++) {
      freePeriods.push(period);
      colors.push(FREE_COLOR);
    }
    this.emptyView = {
      items: [],
      occupied: occupiedGrid(),
      firstByPeriod: firstGrid(),
      barColors: colors,
      freePeriods: freePeriods,
      freeText: '1-12',
      summary: '全天空闲',
      allFree: true
    };
  }

  static empty(): ClassroomOccupancyIndex {
    const existing: ClassroomOccupancyIndex | null = ClassroomOccupancyIndex.sharedEmpty;
    if (existing !== null) {
      return existing;
    }
    const created: ClassroomOccupancyIndex = new ClassroomOccupancyIndex();
    ClassroomOccupancyIndex.sharedEmpty = created;
    return created;
  }

  static build(items: ClassroomOccupancy[]): ClassroomOccupancyIndex {
    const grouped: Map<string, RoomBuildState> = new Map<string, RoomBuildState>();
    for (const item of items) {
      const roomCode: string = item.roomCode;
      let state: RoomBuildState | undefined = grouped.get(roomCode);
      if (state === undefined) {
        state = {
          items: [],
          occupied: occupiedGrid(),
          firstByPeriod: firstGrid()
        };
        grouped.set(roomCode, state);
      }
      state.items.push(item);
      for (const period of item.periods) {
        if (period >= 1 && period <= PERIOD_COUNT && !state.occupied[period]) {
          state.occupied[period] = true;
          state.firstByPeriod[period] = item;
        }
      }
    }
    const index: ClassroomOccupancyIndex = new ClassroomOccupancyIndex();
    grouped.forEach((state: RoomBuildState, code: string) => {
      index.rooms.set(code, ClassroomOccupancyIndex.viewOf(state));
    });
    return index;
  }

  private static viewOf(state: RoomBuildState): RoomOccupancyView {
    const freePeriods: number[] = [];
    const barColors: string[] = [];
    for (let period = 1; period <= PERIOD_COUNT; period++) {
      if (!state.occupied[period]) {
        freePeriods.push(period);
      }
      barColors.push(ClassroomOccupancyIndex.colorOf(state.firstByPeriod[period]));
    }
    return {
      items: state.items,
      occupied: state.occupied,
      firstByPeriod: state.firstByPeriod,
      barColors: barColors,
      freePeriods: freePeriods,
      freeText: ClassroomOccupancyIndex.formatPeriods(freePeriods),
      summary: ClassroomOccupancyIndex.summaryOf(state.items),
      allFree: freePeriods.length === PERIOD_COUNT
    };
  }

  private static summaryOf(items: ClassroomOccupancy[]): string {
    if (items.length === 0) {
      return '全天空闲';
    }
    const parts: string[] = [];
    const count: number = Math.min(items.length, 2);
    for (let i = 0; i < count; i++) {
      parts.push(ClassroomOccupancyIndex.titleOf(items[i]));
    }
    return parts.join(' · ');
  }

  static colorOf(item: ClassroomOccupancy | null): string {
    if (item === null) {
      return FREE_COLOR;
    }
    return item.type === OccupancyType.COURSE ? COURSE_COLOR : OTHER_COLOR;
  }

  static typeLabel(type: OccupancyType): string {
    if (type === OccupancyType.COURSE) {
      return '上课';
    }
    if (type === OccupancyType.BORROWED) {
      return '借用';
    }
    if (type === OccupancyType.LOCKED) {
      return '锁定';
    }
    if (type === OccupancyType.EXAM) {
      return '考试';
    }
    return '占用';
  }

  static titleOf(item: ClassroomOccupancy): string {
    if (item.courseName.length > 0) {
      return item.courseName;
    }
    if (item.note.length > 0) {
      return item.note;
    }
    return ClassroomOccupancyIndex.typeLabel(item.type);
  }

  static formatPeriods(periods: number[]): string {
    if (periods.length === 0) {
      return '无';
    }
    const result: string[] = [];
    let start: number = periods[0];
    let previous: number = periods[0];
    for (let i = 1; i <= periods.length; i++) {
      const current: number = i < periods.length ? periods[i] : -1;
      if (current !== previous + 1) {
        result.push(start === previous ? `${start}` : `${start}-${previous}`);
        start = current;
      }
      previous = current === -1 ? previous : current;
    }
    return result.join('、');
  }

  private view(roomCode: string): RoomOccupancyView {
    const room: RoomOccupancyView | undefined = this.rooms.get(roomCode);
    return room === undefined ? this.emptyView : room;
  }

  itemsForRoom(roomCode: string): ClassroomOccupancy[] {
    return this.view(roomCode).items;
  }

  isOccupied(roomCode: string, period: number): boolean {
    if (period >= 1 && period <= PERIOD_COUNT) {
      return this.view(roomCode).occupied[period];
    }
    return this.occupancyAt(roomCode, period) !== null;
  }

  occupancyAt(roomCode: string, period: number): ClassroomOccupancy | null {
    if (period >= 1 && period <= PERIOD_COUNT) {
      return this.view(roomCode).firstByPeriod[period];
    }
    const items: ClassroomOccupancy[] = this.view(roomCode).items;
    for (const item of items) {
      if (item.periods.includes(period)) {
        return item;
      }
    }
    return null;
  }

  isFree(roomCode: string, period: number): boolean {
    if (period < 1 || period > PERIOD_COUNT) {
      return false;
    }
    return !this.view(roomCode).occupied[period];
  }

  freePeriods(roomCode: string): number[] {
    return this.view(roomCode).freePeriods;
  }

  freePeriodCount(roomCode: string): number {
    return this.view(roomCode).freePeriods.length;
  }

  freePeriodText(roomCode: string): string {
    return this.view(roomCode).freeText;
  }

  summary(roomCode: string): string {
    return this.view(roomCode).summary;
  }

  isAllFree(roomCode: string): boolean {
    return this.view(roomCode).allFree;
  }

  colorAt(roomCode: string, period: number): string {
    if (period >= 1 && period <= PERIOD_COUNT) {
      return this.view(roomCode).barColors[period - 1];
    }
    return ClassroomOccupancyIndex.colorOf(this.occupancyAt(roomCode, period));
  }
}
