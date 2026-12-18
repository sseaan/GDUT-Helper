import { CasLoginService } from './CasLoginService';
import { JxfwSession } from './JxfwSession';

/** Shared by academic queries and teacher evaluation, which use the same cookie. */
export async function recoverJxfwSession(epoch: number, rejected: string,
  allowLogin: boolean): Promise<boolean> {
  if (epoch !== JxfwSession.epoch()) {
    return false;
  }
  if (JxfwSession.isLoggedIn() && JxfwSession.getCookie() !== rejected) {
    // A concurrent request has already replaced the rejected cookie.
    return allowLogin;
  }
  if (allowLogin) {
    JxfwSession.expire(rejected);
    if (await CasLoginService.autoLogin(true) && epoch === JxfwSession.epoch() && JxfwSession.isLoggedIn()) {
      return true;
    }
  }
  if (epoch === JxfwSession.epoch() && JxfwSession.getUsername().length > 0 &&
    (JxfwSession.getCookie() === rejected || (allowLogin && !JxfwSession.isLoggedIn()))) {
    JxfwSession.clear();
  }
  return false;
}
