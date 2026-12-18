/** NetworkKit can expose headers on either the response or headersReceive. */
export function headerText(raw: Object | null | undefined, name: string): string {
  if (raw === null || raw === undefined) {
    return '';
  }
  let parsed: Object = raw;
  if (typeof raw === 'string') {
    try {
      parsed = JSON.parse(raw) as Object;
    } catch (error) {
      return '';
    }
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return '';
  }
  const record: Record<string, Object> = parsed as Record<string, Object>;
  for (const key of Object.keys(record)) {
    if (key.toLowerCase() === name.toLowerCase()) {
      const value: Object = record[key];
      if (Array.isArray(value)) {
        return (value as Object[]).map((item: Object) => String(item)).join(', ');
      }
      return String(value);
    }
  }
  return '';
}

export function isExplicitLoginPage(raw: string): boolean {
  return /pwdEncryptSalt|\/authserver\/login\b|统一身份认证|请输入学号|使用统一认证中心登录/i.test(raw);
}

// Compare only an exact HTTPS endpoint or its root-relative form. These
// predicates classify redirects, they never follow a URL from a response.
function endpoint(location: string): string {
  const value: string = location.trim().split(/[?#]/)[0];
  return value.startsWith('//') ? `https:${value}` : value;
}

export function isCasRedirect(location: string): boolean {
  return endpoint(location) === 'https://authserver.gdut.edu.cn/authserver/login';
}

function isLoginRedirect(location: string, origin: string, paths: string[]): boolean {
  const target: string = endpoint(location);
  return isCasRedirect(location) || paths.some((path: string) => target === path || target === origin + path);
}

export function isTrustedLibraryAuthRedirect(location: string): boolean {
  return isLoginRedirect(location, 'https://opac.gdut.edu.cn', [
    '/sso-cas/cas/index/gdut', '/sso-cas/cas/gdut/init', '/find/sso/login/gdut/0'
  ]);
}

export function isTrustedPortalAuthRedirect(location: string): boolean {
  return isLoginRedirect(location, 'https://ehall.gdut.edu.cn', ['/login']);
}

export function isErkeAuthRedirect(location: string): boolean {
  return isLoginRedirect(location, 'https://erke.gdut.edu.cn', ['/cgi/cas-login']);
}
