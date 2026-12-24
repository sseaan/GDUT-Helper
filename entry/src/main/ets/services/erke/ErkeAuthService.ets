import { CasLoginService } from '../jxfw/CasLoginService';
import { CredentialsStore, SavedCredentials } from '../jxfw/CredentialsStore';
import { JxfwError, JxfwErrorKind } from '../jxfw/JxfwModels';
import { ErkeError, ErkeErrorKind } from './ErkeModels';
import { ErkeSession } from './ErkeSession';

function accountKey(username: string): string {
  return username.trim().toLowerCase();
}

function mapJxfwError(error: JxfwError): ErkeError {
  if (error.kind === JxfwErrorKind.CREDENTIALS) {
    return new ErkeError(error.message, ErkeErrorKind.CREDENTIALS);
  }
  if (error.kind === JxfwErrorKind.CAPTCHA) {
    return new ErkeError(error.message, ErkeErrorKind.CAPTCHA);
  }
  if (error.kind === JxfwErrorKind.SMS) {
    return new ErkeError(error.message, ErkeErrorKind.SMS);
  }
  if (error.kind === JxfwErrorKind.NETWORK) {
    return new ErkeError(error.message, ErkeErrorKind.NETWORK);
  }
  if (error.kind === JxfwErrorKind.SESSION) {
    return new ErkeError(error.message, ErkeErrorKind.SESSION);
  }
  return new ErkeError(error.message, ErkeErrorKind.PROTOCOL);
}

/**
 * 复用教务已保存的统一认证账号换取二课令牌。
 *
 * 令牌仅保存在 ErkeSession 内存中；每次进入页面/账号变化时重新向 CAS 换取。
 * 进行中的登录绑定账号与世代：release 或换号后，晚到的认证结果会被丢弃，
 * 不会重新写入令牌，也不会被其它账号复用。
 * 直接调用代理扩展后的 CasLoginService.loginForErke(username, password)。
 */
export class ErkeAuthService {
  private static loginRunning: Promise<string> | null = null;
  private static loginRunningAccount: string = '';
  private static loginGeneration: number = 0;

  private static async loadSaved(): Promise<SavedCredentials | null> {
    try {
      return await CredentialsStore.load();
    } catch (error) {
      return null;
    }
  }

  private static validSaved(saved: SavedCredentials | null): boolean {
    return saved !== null && saved.username.trim().length > 0 && saved.password.length > 0;
  }

  /** 仅读取本机已保存的统一认证账号名（不发起网络请求）。 */
  static async savedAccount(): Promise<string> {
    const saved: SavedCredentials | null = await ErkeAuthService.loadSaved();
    if (!ErkeAuthService.validSaved(saved) || saved === null) {
      return '';
    }
    return accountKey(saved.username);
  }

  private static pendingFor(account: string): boolean {
    return ErkeAuthService.loginRunning !== null &&
      ErkeAuthService.loginRunningAccount === account;
  }

  /** 取得当前账号的可用令牌；force=true 时强制重新登录。 */
  static async currentToken(force: boolean = false): Promise<string> {
    const saved: SavedCredentials | null = await ErkeAuthService.loadSaved();
    if (!ErkeAuthService.validSaved(saved) || saved === null) {
      ErkeSession.clear();
      throw new ErkeError('请先在教务同步中登录统一认证，再查看第二课堂',
        ErkeErrorKind.CREDENTIALS);
    }
    const account: string = accountKey(saved.username);
    if (ErkeAuthService.pendingFor(account)) {
      const running: Promise<string> | null = ErkeAuthService.loginRunning;
      if (running !== null) {
        return await running;
      }
    }
    if (!force && ErkeSession.isLoggedIn() &&
      ErkeSession.getAccount() === account) {
      return ErkeSession.getToken();
    }
    return await ErkeAuthService.startLogin(saved, account);
  }

  /**
   * 401 后刷新令牌：若其它并发请求已经换到新令牌则直接复用，
   * 否则强制重新登录一次。expectedAccount 用于避免旧账号请求复用新账号令牌。
   */
  static async refreshToken(staleToken: string, expectedAccount: string = ''): Promise<string> {
    const saved: SavedCredentials | null = await ErkeAuthService.loadSaved();
    if (!ErkeAuthService.validSaved(saved) || saved === null) {
      ErkeSession.clear();
      throw new ErkeError('请先在教务同步中登录统一认证，再查看第二课堂',
        ErkeErrorKind.CREDENTIALS);
    }
    const account: string = accountKey(saved.username);
    if (expectedAccount.trim().length > 0 &&
      accountKey(expectedAccount) !== account) {
      throw new ErkeError('二课登录账号已变化，请重新登录', ErkeErrorKind.SESSION);
    }
    if (ErkeAuthService.pendingFor(account)) {
      const running: Promise<string> | null = ErkeAuthService.loginRunning;
      if (running !== null) {
        return await running;
      }
    }
    const current: string = ErkeSession.getToken();
    if (ErkeSession.isLoggedIn() &&
      ErkeSession.getAccount() === account &&
      current.length > 0 && current !== staleToken) {
      return current;
    }
    return await ErkeAuthService.startLogin(saved, account);
  }

  private static startLogin(saved: SavedCredentials, account: string): Promise<string> {
    if (ErkeAuthService.pendingFor(account)) {
      const running: Promise<string> | null = ErkeAuthService.loginRunning;
      if (running !== null) {
        return running;
      }
    }
    // Any pending login for another account is superseded and invalidated.
    const generation: number = ++ErkeAuthService.loginGeneration;
    const existingAccount: string = ErkeSession.getAccount();
    if (existingAccount.length > 0 && existingAccount !== account) {
      ErkeSession.clear();
    }
    const revision: number = ErkeSession.getRevision();
    const task: Promise<string> =
      ErkeAuthService.performLogin(saved, account, generation, revision);
    ErkeAuthService.loginRunning = task;
    ErkeAuthService.loginRunningAccount = account;
    task.then(() => {
      if (ErkeAuthService.loginRunning === task) {
        ErkeAuthService.loginRunning = null;
        ErkeAuthService.loginRunningAccount = '';
      }
    }, () => {
      if (ErkeAuthService.loginRunning === task) {
        ErkeAuthService.loginRunning = null;
        ErkeAuthService.loginRunningAccount = '';
      }
    });
    return task;
  }

  private static async performLogin(saved: SavedCredentials, account: string,
    generation: number, startRevision: number): Promise<string> {
    try {
      const token: string =
        await CasLoginService.loginForErke(saved.username.trim(), saved.password);
      const cleaned: string = typeof token === 'string' ? token.trim() : '';
      if (cleaned.length === 0) {
        throw new ErkeError('统一认证已通过，但未取得第二课堂会话', ErkeErrorKind.SESSION);
      }
      if (generation !== ErkeAuthService.loginGeneration ||
        ErkeSession.getRevision() !== startRevision ||
        (ErkeAuthService.loginRunningAccount.length > 0 &&
          ErkeAuthService.loginRunningAccount !== account)) {
        throw new ErkeError('二课登录状态已变化，请重新登录', ErkeErrorKind.SESSION);
      }
      ErkeSession.setToken(cleaned, account);
      return cleaned;
    } catch (error) {
      if (generation === ErkeAuthService.loginGeneration &&
        ErkeSession.getRevision() === startRevision) {
        ErkeSession.clear();
      }
      if (error instanceof ErkeError) {
        throw error;
      }
      if (error instanceof JxfwError) {
        throw mapJxfwError(error);
      }
      throw new ErkeError('登录第二课堂失败，请稍后重试', ErkeErrorKind.NETWORK);
    }
  }

  /** 退出页面/切换账号：使所有晚到认证失效并清空内存令牌。 */
  static releaseSession(): void {
    ErkeAuthService.loginGeneration++;
    ErkeAuthService.loginRunning = null;
    ErkeAuthService.loginRunningAccount = '';
    ErkeSession.clear();
  }
}
