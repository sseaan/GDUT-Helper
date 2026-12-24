/** 个人数据（成绩/GPA、校园数据等）成功刷新后的自动刷新窗口：72 小时。 */
export const PERSONAL_DATA_CACHE_TTL_MS: number = 72 * 60 * 60 * 1000;

/**
 * Whether a successful personal-data refresh is still within the 72-hour
 * automatic-refresh window. Non-positive, non-finite or future timestamps
 * (including a non-finite `now`) are treated as stale.
 */
export function isRecentPersonalData(fetchedAt: number, now: number = Date.now()): boolean {
  if (!Number.isFinite(fetchedAt) || !Number.isFinite(now)) {
    return false;
  }
  if (fetchedAt <= 0 || fetchedAt > now) {
    return false;
  }
  return now - fetchedAt < PERSONAL_DATA_CACHE_TTL_MS;
}
