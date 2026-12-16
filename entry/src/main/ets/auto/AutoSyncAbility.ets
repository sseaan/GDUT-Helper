import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TimetableRepository } from '../data/TimetableRepository';
import { Semester } from '../domain/model/TimetableModels';
import { TimetableSyncService } from '../services/sync/TimetableSyncService';
import { SystemCalendarSyncService } from '../services/calendar/SystemCalendarSyncService';
import { ReminderService } from '../services/reminder/ReminderService';
import { WidgetSnapshotService } from '../services/widget/WidgetSnapshotService';
import { TimetableState } from '../state/TimetableState';
import { LocalNotificationService } from '../services/notification/LocalNotificationService';
import { DotSyncService } from '../services/dot/DotSyncService';

export default class AutoSyncAbility extends WorkSchedulerExtensionAbility {
  onWorkStart(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, 'AutoSync', 'work start %{public}d', work.workId);
    this.run(work);
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    hilog.info(0x0000, 'AutoSync', 'work stop %{public}d', work.workId);
  }

  private async safe<T>(label: string, task: Promise<T>): Promise<void> {
    try {
      await task;
    } catch (error) {
      hilog.warn(0x0000, 'AutoSync', '%{public}s failed: %{public}s', label, (error as Error).message);
    }
  }

  private async run(work: workScheduler.WorkInfo): Promise<void> {
    try {
      await this.safe('notification load', LocalNotificationService.load(this.context));
      let semester: Semester | null = null;
      let synced: boolean = true;
      try {
        semester = await TimetableRepository.getCurrentSemester(this.context);
        if (semester !== null) {
          await TimetableSyncService.fullSync(this.context, semester);
          TimetableState.bump();
        }
      } catch (error) {
        synced = false;
        hilog.warn(0x0000, 'AutoSync', 'sync failed: %{public}s', (error as Error).message);
      }
      if (!synced) {
        await this.safe('widget write', WidgetSnapshotService.write(this.context));
        return;
      }
      const tasks: Promise<void>[] = [
        this.safe('reminder refresh', ReminderService.refreshIfEnabled(this.context)),
        this.safe('calendar refresh', SystemCalendarSyncService.refreshIfEnabled(this.context)),
        this.safe('widget write', WidgetSnapshotService.write(this.context)),
        this.safe('dot refresh', DotSyncService.refreshIfEnabled(this.context))
      ];
      if (semester !== null) {
        tasks.push(this.safe('notify', LocalNotificationService.notify(this.context, '课程表已同步',
          `${semester.name} 的后台同步已完成`, 'auto-sync')));
      }
      await Promise.all(tasks);
    } catch (error) {
      hilog.warn(0x0000, 'AutoSync', 'work failed: %{public}s', (error as Error).message);
    } finally {
      try {
        workScheduler.stopWork(work, false);
      } catch (error) {
        // Work may already be finishing.
      }
    }
  }
}
