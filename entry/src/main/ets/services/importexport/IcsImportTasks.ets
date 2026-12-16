import { IcsParseResult, IcsParser } from './IcsParser';

/** 仅接收 ICS 文本，在 taskpool 线程解析，不访问 Context、偏好或 RDB。 */
@Concurrent
export function parseIcsTask(source: string): IcsParseResult {
  return IcsParser.parse(source);
}
