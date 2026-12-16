import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { taskpool } from '@kit.ArkTS';
import { TimetableRepository } from '../../data/TimetableRepository';
import { Database } from '../../data/Database';
import { Event, Semester } from '../../domain/model/TimetableModels';
import { IcsEvent, IcsParseResult, IcsParser } from './IcsParser';
import { parseIcsTask } from './IcsImportTasks';

export interface IcsPreview {
  semester: Semester;
  events: IcsEvent[];
  duplicates: number;
  warnings: string[];
}

async function parseIcsOffThread(source: string): Promise<IcsParseResult> {
  try {
    const result: Object = await taskpool.execute(parseIcsTask, source);
    if (result !== null && result !== undefined) {
      return result as IcsParseResult;
    }
  } catch (error) {
    // Taskpool may be unavailable in offline harnesses; parse directly.
  }
  return IcsParser.parse(source);
}

export class IcsImportService {
  static async preview(context: common.Context, source: string): Promise<IcsPreview> {
    const semester: Semester | null = await TimetableRepository.getCurrentSemester(context);
    if (semester === null) {
      throw new Error('请先设置当前学期');
    }
    const parsed: IcsParseResult = await parseIcsOffThread(source);
    const existing: Event[] = await TimetableRepository.listEvents(context, semester.id);
    const knownIds: Set<string> = new Set<string>();
    for (const event of existing) {
      if (event.externalId.length > 0) {
        knownIds.add(event.externalId);
      }
    }
    const events: IcsEvent[] = [];
    let duplicates: number = 0;
    for (const event of parsed.events) {
      if (knownIds.has(event.externalId)) {
        duplicates++;
      } else {
        knownIds.add(event.externalId);
        events.push(event);
      }
    }
    return {
      semester: semester,
      events: events,
      duplicates: duplicates,
      warnings: parsed.warnings
    };
  }

  static async apply(context: common.Context, preview: IcsPreview): Promise<number> {
    const semesterId: string = preview.semester.id;
    const sources: IcsEvent[] = preview.events;
    return Database.transaction(context,
      async (tx: relationalStore.Transaction): Promise<number> => {
        const semester: Semester | null = await TimetableRepository.getSemester(context, semesterId, tx);
        if (semester === null) {
          throw new Error('学期已失效，请重新预览后再导入');
        }
        const existing: Event[] = await TimetableRepository.listEvents(context, semester.id, tx);
        const knownIds: Set<string> = new Set<string>();
        for (const event of existing) {
          if (event.externalId.length > 0) {
            knownIds.add(event.externalId);
          }
        }
        const now: number = Date.now();
        let added: number = 0;
        for (const source of sources) {
          if (knownIds.has(source.externalId)) {
            continue;
          }
          knownIds.add(source.externalId);
          const event: Event = {
            id: '',
            semesterId: semester.id,
            title: source.title,
            startTime: source.startTime,
            endTime: source.endTime,
            allDay: source.allDay,
            location: source.location,
            note: source.note,
            category: source.title.includes('考试') ? 'EXAM' : 'GENERAL',
            source: 'ICS',
            externalId: source.externalId,
            createdAt: now,
            updatedAt: now
          };
          await TimetableRepository.upsertEvent(context, event, tx);
          added++;
        }
        return added;
      });
  }
}
