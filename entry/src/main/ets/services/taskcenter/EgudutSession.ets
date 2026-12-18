/** In-memory e.gdut / Infoplus session cookie created by the native CAS login. */
export class EgudutSession {
  private static cookie: string = '';

  static setCookie(cookie: string): void {
    EgudutSession.cookie = cookie;
  }

  static getCookie(): string {
    return EgudutSession.cookie;
  }

  static isLoggedIn(): boolean {
    for (const part of EgudutSession.cookie.split(';')) {
      const trimmed: string = part.trim();
      const equals: number = trimmed.indexOf('=');
      if (equals > 0 && trimmed.substring(0, equals).trim() === 'SESSION' &&
        trimmed.substring(equals + 1).trim().length > 0) {
        return true;
      }
    }
    return false;
  }

  static clear(): void {
    EgudutSession.cookie = '';
  }
}
