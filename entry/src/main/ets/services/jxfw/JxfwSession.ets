export const JXFW_SESSION_REVISION_KEY: string = 'jxfwSessionRevision';

/** In-memory jxfw session created by native CAS login. */
export class JxfwSession {
  private static cookie: string = '';
  private static username: string = '';

  private static accountEpoch: number = 0;

  static epoch(): number {
    return JxfwSession.accountEpoch;
  }

  static setCookie(cookie: string, username: string = ''): void {
    const previous: string = JxfwSession.username;
    if (previous.length > 0 && previous !== username) {
      JxfwSession.accountEpoch++;
    }
    JxfwSession.cookie = cookie;
    JxfwSession.username = username;
    // Same-account renewal should not dismiss sheets or trigger page reloads.
    if (previous.length === 0 || previous !== username) {
      AppStorage.setOrCreate(JXFW_SESSION_REVISION_KEY, JxfwSession.revision() + 1);
    }
  }

  /** Invalidate only the rejected cookie, preserving identity during renewal. */
  static expire(cookie: string): void {
    if (JxfwSession.cookie === cookie) {
      JxfwSession.cookie = '';
    }
  }

  static getCookie(): string {
    return JxfwSession.cookie;
  }

  static getUsername(): string {
    return JxfwSession.username;
  }

  static isLoggedIn(): boolean {
    return JxfwSession.cookie.length > 0;
  }

  static clear(): void {
    JxfwSession.accountEpoch++;
    JxfwSession.cookie = '';
    JxfwSession.username = '';
    AppStorage.setOrCreate(JXFW_SESSION_REVISION_KEY, JxfwSession.revision() + 1);
  }

  private static revision(): number {
    const value: number | undefined = AppStorage.get<number>(JXFW_SESSION_REVISION_KEY);
    return value === undefined ? 0 : value;
  }
}
