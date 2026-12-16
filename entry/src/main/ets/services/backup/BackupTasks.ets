import { BackupBundle } from './BackupModels';

/** 仅接收备份文本，在 taskpool 线程解析 JSON，不访问 Context、偏好或 RDB。 */
@Concurrent
export function parseBackupJsonTask(text: string): BackupBundle {
  return JSON.parse(text) as BackupBundle;
}
