export const ERKE_SESSION_REVISION_KEY: string = 'erkeSessionRevision';

/**
 * 二课会话只保存在进程内存中：令牌不写 Preferences / Asset / 文件，
 * 也不进入日志、备份。页面退出或切换账号时由 ErkeService.release() /
 * ErkeAuthService.releaseSession() 清除。
 */
export class ErkeSession {
  private static token: string = '';
  private static account: string = '';
  private static revision: number = 0;

  static setToken(token: string, account: string): void {
    const normalized: string = account.trim().toLowerCase();
    const previousAccount: string = ErkeSession.account;
    const previousToken: string = ErkeSession.token;
    const accountChanged: boolean = previousAccount.length > 0 &&
      previousAccount !== normalized;
    const newLogin: boolean = previousToken.length === 0 || previousAccount.length === 0;
    ErkeSession.token = token;
    ErkeSession.account = normalized;
    // Same-account token refresh must not invalidate in-flight requests, but a
    // new login or account switch starts a fresh scope generation.
    if (accountChanged || newLogin) {
      ErkeSession.revision++;
    }
    ErkeSession.bump();
  }

  /** Monotonic scope generation for account/release isolation. */
  static getRevision(): number {
    return ErkeSession.revision;
  }

  static getToken(): string {
    return ErkeSession.token;
  }

  /** 当前令牌所属账号（仅内存，用于账号隔离与缓存失效）。 */
  static getAccount(): string {
    return ErkeSession.account;
  }

  static isLoggedIn(): boolean {
    return ErkeSession.token.length > 0;
  }

  static clear(): void {
    const hadSession: boolean = ErkeSession.token.length > 0 || ErkeSession.account.length > 0;
    ErkeSession.token = '';
    ErkeSession.account = '';
    // Always advance the generation: release must invalidate any pending login
    // even when no token was present yet.
    ErkeSession.revision++;
    if (hadSession) {
      ErkeSession.bump();
    }
  }

  private static bump(): void {
    try {
      const value: number | undefined = AppStorage.get<number>(ERKE_SESSION_REVISION_KEY);
      AppStorage.setOrCreate(ERKE_SESSION_REVISION_KEY, (value === undefined ? 0 : value) + 1);
    } catch (error) {
      // AppStorage is optional in pure unit contexts.
    }
  }
}
