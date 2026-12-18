export const ERKE_CAS_ORIGIN: string = 'https://erke.gdut.edu.cn';
export const ERKE_CAS_HOST: string = 'erke.gdut.edu.cn';
export const ERKE_CAS_SERVICE: string = `${ERKE_CAS_ORIGIN}/cgi/cas-login`;
export const ERKE_STUDENT_URL: string = `${ERKE_CAS_ORIGIN}/student`;

interface JsStringScan {
  ok: boolean;
  value: string;
  end: number;
}

interface CallArguments {
  args: string[];
  end: number;
}

function escapeRegex(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function safeDecode(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch (error) {
    return '';
  }
}

/**
 * Pure helpers for the Erke (second classroom) CAS service. Everything here is
 * static parsing only: no scripts are evaluated and no network or storage is
 * touched. Tokens are only accepted from explicit fields / literals / redirect
 * URLs on the exact official HTTPS origin.
 */
export class ErkeCasProtocol {
  /** Return a canonical official HTTPS URL, or '' when the origin differs. */
  static normalizeTrustedUrl(url: string): string {
    const trimmed: string = url.trim();
    if (trimmed.length === 0 || /[\u0000-\u001f\u007f\s\\]/.test(trimmed)) {
      return '';
    }
    const scheme: RegExpExecArray | null = /^https:\/\//i.exec(trimmed);
    if (scheme === null) {
      return '';
    }
    const rest: string = trimmed.substring(scheme[0].length);
    let boundary: number = rest.length;
    for (let i = 0; i < rest.length; i++) {
      const ch: string = rest.charAt(i);
      if (ch === '/' || ch === '?' || ch === '#') {
        boundary = i;
        break;
      }
    }
    const authority: string = rest.substring(0, boundary);
    if (authority.toLowerCase() !== ERKE_CAS_HOST) {
      return '';
    }
    return `${ERKE_CAS_ORIGIN}${rest.substring(boundary)}`;
  }

  /** Resolve a redirect against a trusted Erke URL; rejects other origins. */
  static resolveTrusted(base: string, location: string): string {
    const trimmed: string = location.trim();
    if (trimmed.length === 0 || /[\u0000-\u001f\u007f\s\\]/.test(trimmed)) {
      return '';
    }
    if (trimmed.startsWith('//')) {
      return ErkeCasProtocol.normalizeTrustedUrl(`https:${trimmed}`);
    }
    if (/^[A-Za-z][A-Za-z0-9+.-]*:/.test(trimmed)) {
      return ErkeCasProtocol.normalizeTrustedUrl(trimmed);
    }
    const trustedBase: string = ErkeCasProtocol.normalizeTrustedUrl(base);
    if (trustedBase.length === 0) {
      return '';
    }
    if (trimmed.startsWith('/')) {
      return ErkeCasProtocol.normalizeTrustedUrl(`${ERKE_CAS_ORIGIN}${trimmed}`);
    }
    if (trimmed.startsWith('?')) {
      const withoutQuery: string = ErkeCasProtocol.stripAfter(trustedBase, '?');
      return ErkeCasProtocol.normalizeTrustedUrl(`${withoutQuery}${trimmed}`);
    }
    if (trimmed.startsWith('#')) {
      const withoutHash: string = ErkeCasProtocol.stripAfter(trustedBase, '#');
      return ErkeCasProtocol.normalizeTrustedUrl(`${withoutHash}${trimmed}`);
    }
    const noHash: string = ErkeCasProtocol.stripAfter(trustedBase, '#');
    const noQuery: string = ErkeCasProtocol.stripAfter(noHash, '?');
    const pathPart: string = noQuery.substring(ERKE_CAS_ORIGIN.length);
    const slash: number = pathPart.lastIndexOf('/');
    const directory: string = slash < 0 ? '/' : pathPart.substring(0, slash + 1);
    const combined: string = `${directory}${trimmed}`;
    return ErkeCasProtocol.normalizeTrustedUrl(
      `${ERKE_CAS_ORIGIN}${ErkeCasProtocol.normalizeRelativePath(combined)}`);
  }

  static isValidToken(value: string): boolean {
    if (value.length === 0 || value.length > 4096) {
      return false;
    }
    if (value !== value.trim()) {
      return false;
    }
    if (/[\u0000-\u0020\u007f"'<>\\`]/.test(value)) {
      return false;
    }
    if (/^[0-9]+\|[A-Za-z0-9]+$/.test(value)) {
      return true;
    }
    if (!/^[A-Za-z0-9._~+\/=%:\-]+$/.test(value)) {
      return false;
    }
    const lower: string = value.toLowerCase();
    return lower !== 'null' && lower !== 'undefined' && lower !== 'true' &&
      lower !== 'false' && lower !== 'success' && lower !== 'successful' &&
      lower !== 'ok' && lower !== 'error' && lower !== 'fail' &&
      lower !== 'failed' && lower !== 'invalid' && lower !== 'expired' &&
      lower !== 'unauthorized' && lower !== 'forbidden' && lower !== 'login' &&
      lower !== 'logout' && lower !== 'redirect';
  }

  /** Extract an explicit student token from a trusted redirect URL. */
  static tokenFromUrl(url: string): string {
    const trusted: string = ErkeCasProtocol.normalizeTrustedUrl(url);
    if (trusted.length === 0) {
      return '';
    }
    const hashIndex: number = trusted.indexOf('#');
    const beforeHash: string = hashIndex >= 0 ? trusted.substring(0, hashIndex) : trusted;
    const hash: string = hashIndex >= 0 ? trusted.substring(hashIndex + 1) : '';
    const queryIndex: number = beforeHash.indexOf('?');
    const query: string = queryIndex >= 0 ? beforeHash.substring(queryIndex + 1) : '';
    const fromQuery: string = ErkeCasProtocol.tokenFromQuery(query);
    if (fromQuery.length > 0) {
      return fromQuery;
    }
    if (hash.length > 0) {
      const hashQueryIndex: number = hash.indexOf('?');
      if (hashQueryIndex >= 0) {
        const fromHashQuery: string =
          ErkeCasProtocol.tokenFromQuery(hash.substring(hashQueryIndex + 1));
        if (fromHashQuery.length > 0) {
          return fromHashQuery;
        }
      }
      const fromHash: string = ErkeCasProtocol.tokenFromQuery(hash);
      if (fromHash.length > 0) {
        return fromHash;
      }
    }
    return '';
  }

  /**
   * Extract a token explicitly present in a trusted callback body. Supports
   * direct/wrapped JSON, literal localStorage.setItem calls, static redirects
   * and inline JSON objects; dynamic script expressions are ignored.
   */
  static tokenFromResponse(body: string, baseUrl: string = ERKE_CAS_ORIGIN): string {
    if (body.length === 0) {
      return '';
    }
    const trimmed: string = body.trim();
    if (trimmed.length === 0) {
      return '';
    }
    let jsonText: string = trimmed;
    if (jsonText.startsWith(")]}'")) {
      const newline: number = jsonText.indexOf('\n');
      jsonText = newline >= 0
        ? jsonText.substring(newline + 1).trim()
        : jsonText.substring(4).trim();
      while (jsonText.startsWith(',') || jsonText.startsWith(';')) {
        jsonText = jsonText.substring(1).trim();
      }
    }
    if (jsonText.startsWith('{') || jsonText.startsWith('[')) {
      const parsed: Object | null = ErkeCasProtocol.parseJson(jsonText);
      if (parsed !== null) {
        const fromJson: string = ErkeCasProtocol.extractJsonToken(parsed, 0);
        if (fromJson.length > 0) {
          return fromJson;
        }
      }
    }
    const fromHtml: string = ErkeCasProtocol.tokenFromHtml(trimmed, baseUrl);
    if (fromHtml.length > 0) {
      return fromHtml;
    }
    return ErkeCasProtocol.tokenFromInlineObjects(trimmed);
  }

  /** Find a trusted HTTP-equivalent static redirect target in an HTML page. */
  static staticRedirectUrl(body: string, baseUrl: string = ERKE_CAS_ORIGIN): string {
    if (body.length === 0) {
      return '';
    }
    const metaRegex: RegExp = /<meta\b[^>]*>/gi;
    let meta: RegExpExecArray | null = metaRegex.exec(body);
    let metaCount: number = 0;
    while (meta !== null && metaCount < 24) {
      metaCount++;
      const tag: string = meta[0];
      if (/http-equiv\s*=\s*(?:"refresh"|'refresh'|refresh)/i.test(tag)) {
        const contentMatch: RegExpExecArray | null =
          /content\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(tag);
        if (contentMatch !== null) {
          const content: string = contentMatch[1] !== undefined
            ? contentMatch[1]
            : (contentMatch[2] !== undefined ? contentMatch[2] : contentMatch[3]);
          const urlMatch: RegExpExecArray | null =
            /url\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s;]+))/i.exec(content);
          if (urlMatch !== null) {
            const rawTarget: string = urlMatch[1] !== undefined
              ? urlMatch[1]
              : (urlMatch[2] !== undefined ? urlMatch[2] : urlMatch[3]);
            const resolved: string =
              ErkeCasProtocol.resolveTrusted(baseUrl, rawTarget);
            if (resolved.length > 0) {
              return resolved;
            }
          }
        }
      }
      meta = metaRegex.exec(body);
    }
    const assignRegex: RegExp =
      /(^|[^A-Za-z0-9_$.])(?:window\s*\.\s*)?location(?:\s*\.\s*href)?\s*=\s*/g;
    let assign: RegExpExecArray | null = assignRegex.exec(body);
    let assignCount: number = 0;
    while (assign !== null && assignCount < 24) {
      assignCount++;
      const start: number = assign.index + assign[0].length;
      const scan: JsStringScan = ErkeCasProtocol.readJsStringAt(body, start);
      if (scan.ok) {
        const resolved: string =
          ErkeCasProtocol.resolveTrusted(baseUrl, scan.value);
        if (resolved.length > 0) {
          return resolved;
        }
      }
      assign = assignRegex.exec(body);
    }
    const callRegex: RegExp =
      /(^|[^A-Za-z0-9_$.])(?:window\s*\.\s*)?location\s*\.\s*(?:replace|assign)\s*\(\s*/g;
    let call: RegExpExecArray | null = callRegex.exec(body);
    let callCount: number = 0;
    while (call !== null && callCount < 24) {
      callCount++;
      const start: number = call.index + call[0].length;
      const scan: JsStringScan = ErkeCasProtocol.readJsStringAt(body, start);
      if (scan.ok) {
        const resolved: string =
          ErkeCasProtocol.resolveTrusted(baseUrl, scan.value);
        if (resolved.length > 0) {
          return resolved;
        }
      }
      call = callRegex.exec(body);
    }
    return '';
  }

  private static stripAfter(value: string, marker: string): string {
    const index: number = value.indexOf(marker);
    return index < 0 ? value : value.substring(0, index);
  }

  private static normalizeRelativePath(pathWithSuffix: string): string {
    let suffixIndex: number = pathWithSuffix.length;
    for (let i = 0; i < pathWithSuffix.length; i++) {
      const ch: string = pathWithSuffix.charAt(i);
      if (ch === '?' || ch === '#') {
        suffixIndex = i;
        break;
      }
    }
    const path: string = pathWithSuffix.substring(0, suffixIndex);
    const suffix: string = pathWithSuffix.substring(suffixIndex);
    const segments: string[] = path.split('/');
    const output: string[] = [];
    for (const segment of segments) {
      if (segment.length === 0 || segment === '.') {
        continue;
      }
      if (segment === '..') {
        if (output.length > 0) {
          output.pop();
        }
        continue;
      }
      output.push(segment);
    }
    return `/${output.join('/')}${suffix}`;
  }

  private static tokenFromQuery(query: string): string {
    if (query.length === 0) {
      return '';
    }
    const keys: string[] = ['student-token', 'studentToken', 'student_token', 'token'];
    const values: string[] = ['', '', '', ''];
    for (const pair of query.split('&')) {
      if (pair.length === 0) {
        continue;
      }
      const equals: number = pair.indexOf('=');
      if (equals <= 0) {
        continue;
      }
      const key: string = safeDecode(pair.substring(0, equals));
      if (key.length === 0) {
        continue;
      }
      const value: string = safeDecode(pair.substring(equals + 1));
      for (let i = 0; i < keys.length; i++) {
        if (key === keys[i] && values[i].length === 0) {
          values[i] = value;
          break;
        }
      }
    }
    for (const candidate of values) {
      if (candidate.length > 0) {
        return ErkeCasProtocol.isValidToken(candidate) ? candidate : '';
      }
    }
    return '';
  }

  private static parseJson(text: string): Object | null {
    try {
      const parsed: Object = JSON.parse(text) as Object;
      if (parsed === null || parsed === undefined) {
        return null;
      }
      return parsed;
    } catch (error) {
      return null;
    }
  }

  private static extractJsonToken(value: Object | null, depth: number): string {
    if (value === null || value === undefined || depth > 8) {
      return '';
    }
    if (typeof value !== 'object') {
      return '';
    }
    if (Array.isArray(value)) {
      const list: Object[] = value as Object[];
      const limit: number = list.length > 16 ? 16 : list.length;
      for (let i = 0; i < limit; i++) {
        const itemToken: string =
          ErkeCasProtocol.extractJsonToken(list[i], depth + 1);
        if (itemToken.length > 0) {
          return itemToken;
        }
      }
      return '';
    }
    const record: Record<string, Object> = value as Record<string, Object>;
    const strongValues: Object[] = [];
    const tokenValues: Object[] = [];
    const wrapperValues: Object[] = [];
    for (const key of Object.keys(record)) {
      const field: Object = record[key];
      const lower: string = key.toLowerCase();
      if (lower === 'student-token' || lower === 'studenttoken' ||
        lower === 'student_token') {
        strongValues.push(field);
      } else if (lower === 'result' || lower === 'token') {
        tokenValues.push(field);
      } else if (lower === 'data' || lower === 'res' || lower === 'response' ||
        lower === 'payload' || lower === 'body' || lower === 'content' ||
        lower === 'detail') {
        wrapperValues.push(field);
      }
    }
    const groups: Object[][] = [strongValues, tokenValues, wrapperValues];
    for (let groupIndex = 0; groupIndex < groups.length; groupIndex++) {
      const group: Object[] = groups[groupIndex];
      for (const field of group) {
        if (typeof field === 'string') {
          if (groupIndex < 2) {
            const text: string = field as string;
            if (ErkeCasProtocol.isValidToken(text)) {
              return text;
            }
          }
          continue;
        }
        if (field !== null && typeof field === 'object') {
          const nested: string =
            ErkeCasProtocol.extractJsonToken(field, depth + 1);
          if (nested.length > 0) {
            return nested;
          }
        }
      }
    }
    return '';
  }

  private static tokenFromHtml(body: string, baseUrl: string): string {
    const storageToken: string = ErkeCasProtocol.tokenFromSetItem(body);
    if (storageToken.length > 0) {
      return storageToken;
    }
    const redirect: string = ErkeCasProtocol.staticRedirectUrl(body, baseUrl);
    if (redirect.length > 0) {
      const redirectToken: string = ErkeCasProtocol.tokenFromUrl(redirect);
      if (redirectToken.length > 0) {
        return redirectToken;
      }
    }
    return ErkeCasProtocol.tokenFromJsonScripts(body);
  }

  private static tokenFromJsonScripts(body: string): string {
    const scriptRegex: RegExp =
      /<script\b[^>]*\btype\s*=\s*(?:"application\/(?:ld\+)?json"|'application\/(?:ld\+)?json'|application\/(?:ld\+)?json)[^>]*>([\s\S]*?)<\/script>/gi;
    let script: RegExpExecArray | null = scriptRegex.exec(body);
    let count: number = 0;
    while (script !== null && count < 16) {
      count++;
      const parsed: Object | null = ErkeCasProtocol.parseJson(script[1].trim());
      if (parsed !== null) {
        const token: string = ErkeCasProtocol.extractJsonToken(parsed, 0);
        if (token.length > 0) {
          return token;
        }
      }
      script = scriptRegex.exec(body);
    }
    return '';
  }

  private static tokenFromSetItem(body: string): string {
    const explicitNonStudent: boolean =
      ErkeCasProtocol.isExplicitNonStudentPage(body);
    const regex: RegExp = /localStorage\s*\.\s*setItem\s*\(/g;
    let match: RegExpExecArray | null = regex.exec(body);
    let count: number = 0;
    while (match !== null && count < 64) {
      count++;
      const before: string = match.index > 0 ? body.charAt(match.index - 1) : '';
      if (/[A-Za-z0-9_$]/.test(before)) {
        match = regex.exec(body);
        continue;
      }
      const openIndex: number = match.index + match[0].length - 1;
      const call: CallArguments = ErkeCasProtocol.readCallArguments(body, openIndex);
      if (call.args.length >= 2) {
        const key: string | null =
          ErkeCasProtocol.parseJsStringLiteral(call.args[0]);
        if (key !== null && ErkeCasProtocol.isTokenStorageKey(key)) {
          if (explicitNonStudent && key === 'student-token') {
            match = regex.exec(body);
            continue;
          }
          const token: string =
            ErkeCasProtocol.resolveSetItemValue(body, call.args[1], 0);
          if (token.length > 0) {
            return token;
          }
        }
      }
      match = regex.exec(body);
    }
    return '';
  }

  private static isTokenStorageKey(key: string): boolean {
    return key === 'student-token' || key === 'studentToken' ||
      key === 'student_token';
  }

  /** Detect an explicit JS `var/let/const type = '...'` non-student page. */
  private static isExplicitNonStudentPage(body: string): boolean {
    const regex: RegExp =
      /(?:^|[^A-Za-z0-9_$.])(?:var|let|const)\s+type\s*=\s*(['"`])/g;
    let match: RegExpExecArray | null = regex.exec(body);
    let count: number = 0;
    while (match !== null && count < 16) {
      count++;
      const quoteIndex: number = match.index + match[0].length - 1;
      const scan: JsStringScan =
        ErkeCasProtocol.readJsStringAt(body, quoteIndex);
      if (scan.ok && scan.value !== 'student') {
        return true;
      }
      match = regex.exec(body);
    }
    return false;
  }

  private static resolveSetItemValue(body: string, rawExpression: string,
    depth: number): string {
    if (depth > 4) {
      return '';
    }
    const expression: string =
      ErkeCasProtocol.stripOuterParens(rawExpression.trim());
    if (expression.length === 0) {
      return '';
    }
    const literal: string | null =
      ErkeCasProtocol.parseJsStringLiteral(expression);
    if (literal !== null) {
      return ErkeCasProtocol.isValidToken(literal) ? literal : '';
    }
    if (/^JSON\s*\.\s*stringify\s*\(/.test(expression)) {
      const open: number = expression.indexOf('(');
      const call: CallArguments = ErkeCasProtocol.readCallArguments(expression, open);
      if (call.end === expression.length && call.args.length > 0) {
        return ErkeCasProtocol.resolveSetItemValue(body, call.args[0], depth + 1);
      }
      return '';
    }
    if (/^JSON\s*\.\s*parse\s*\(/.test(expression)) {
      const open: number = expression.indexOf('(');
      const call: CallArguments = ErkeCasProtocol.readCallArguments(expression, open);
      if (call.end === expression.length && call.args.length > 0) {
        const sourceLiteral: string | null =
          ErkeCasProtocol.parseJsStringLiteral(call.args[0]);
        if (sourceLiteral !== null) {
          const parsed: Object | null =
            ErkeCasProtocol.parseJson(sourceLiteral);
          if (parsed !== null) {
            if (typeof parsed === 'string') {
              const text: string = parsed as string;
              return ErkeCasProtocol.isValidToken(text) ? text : '';
            }
            return ErkeCasProtocol.extractJsonToken(parsed, 0);
          }
        }
      }
      return '';
    }
    if (expression.startsWith('{') || expression.startsWith('[')) {
      const parsed: Object | null = ErkeCasProtocol.parseJson(expression);
      if (parsed !== null) {
        const token: string = ErkeCasProtocol.extractJsonToken(parsed, 0);
        if (token.length > 0) {
          return token;
        }
      }
      return ErkeCasProtocol.tokenFromObjectText(expression, depth + 1);
    }
    const chain: string[] = ErkeCasProtocol.parseMemberChain(expression);
    if (chain.length > 0) {
      return ErkeCasProtocol.resolveAssignedMember(body, chain, depth + 1);
    }
    return '';
  }

  private static parseMemberChain(expression: string): string[] {
    if (!/^[A-Za-z_$][A-Za-z0-9_$]*(?:\s*\.\s*[A-Za-z_$][A-Za-z0-9_$]*)*$/.test(
      expression)) {
      return [];
    }
    const chain: string[] = [];
    for (const part of expression.split('.')) {
      const segment: string = part.trim();
      if (segment.length === 0) {
        return [];
      }
      chain.push(segment);
    }
    return chain;
  }

  private static resolveAssignedMember(body: string, chain: string[],
    depth: number): string {
    if (depth > 5 || chain.length === 0) {
      return '';
    }
    if (chain.length === 1) {
      return ErkeCasProtocol.findAssignedValue(body, chain, [], depth + 1);
    }
    for (let length = chain.length - 1; length >= 1; length--) {
      const target: string[] = chain.slice(0, length);
      const path: string[] = chain.slice(length);
      const token: string =
        ErkeCasProtocol.findAssignedValue(body, target, path, depth + 1);
      if (token.length > 0) {
        return token;
      }
    }
    return '';
  }

  private static findAssignedValue(body: string, targetSegments: string[],
    remainingPath: string[], depth: number): string {
    if (depth > 6 || targetSegments.length === 0) {
      return '';
    }
    const targetParts: string[] = targetSegments.map((segment: string) =>
      escapeRegex(segment));
    const targetPattern: string = targetParts.join('\\s*\\.\\s*');
    const regex: RegExp = new RegExp(
      '(^|[^A-Za-z0-9_$\\.])' + targetPattern + '\\s*=\\s*', 'g');
    let match: RegExpExecArray | null = regex.exec(body);
    let count: number = 0;
    while (match !== null && count < 24) {
      count++;
      let start: number = match.index + match[0].length;
      while (start < body.length && /\s/.test(body.charAt(start))) {
        start++;
      }
      if (start >= body.length) {
        match = regex.exec(body);
        continue;
      }
      const ch: string = body.charAt(start);
      if (ch === '\'' || ch === '"' || ch === '`') {
        const scan: JsStringScan =
          ErkeCasProtocol.readJsStringAt(body, start);
        if (scan.ok && remainingPath.length === 0 &&
          ErkeCasProtocol.isValidToken(scan.value)) {
          return scan.value;
        }
      } else if (ch === '{' || ch === '[') {
        const objectText: string = ErkeCasProtocol.readBalanced(body, start);
        if (objectText.length > 0) {
          const parsed: Object | null = ErkeCasProtocol.parseJson(objectText);
          if (parsed !== null) {
            const target: Object | null =
              ErkeCasProtocol.traversePath(parsed, remainingPath);
            if (target !== null) {
              if (typeof target === 'string') {
                const text: string = target as string;
                if (ErkeCasProtocol.isValidToken(text)) {
                  return text;
                }
              } else {
                const token: string =
                  ErkeCasProtocol.extractJsonToken(target, 0);
                if (token.length > 0) {
                  return token;
                }
              }
            }
          } else {
            const token: string =
              ErkeCasProtocol.tokenFromObjectText(objectText, depth + 1);
            if (token.length > 0) {
              return token;
            }
          }
        }
      }
      match = regex.exec(body);
    }
    return '';
  }

  private static traversePath(value: Object | null,
    path: string[]): Object | null {
    let current: Object | null = value;
    for (const segment of path) {
      if (current === null || current === undefined ||
        typeof current !== 'object' || Array.isArray(current)) {
        return null;
      }
      const record: Record<string, Object> = current as Record<string, Object>;
      const next: Object | undefined = record[segment];
      if (next === undefined) {
        return null;
      }
      current = next;
    }
    return current;
  }

  private static tokenFromInlineObjects(body: string): string {
    const keyRegex: RegExp =
      /(?:^|[{,\[])\s*(?:"(student-token|studentToken|student_token|result|token)"|'(student-token|studentToken|student_token|result|token)'|(student-token|studentToken|student_token|result|token))\s*:/g;
    let match: RegExpExecArray | null = keyRegex.exec(body);
    let count: number = 0;
    while (match !== null && count < 64) {
      count++;
      const keyPosition: number =
        match.index + match[0].length - 1;
      let bracePosition: number = body.lastIndexOf('{', keyPosition);
      let attempts: number = 0;
      while (bracePosition >= 0 && attempts < 8) {
        attempts++;
        const objectText: string =
          ErkeCasProtocol.readBalanced(body, bracePosition);
        if (objectText.length > 0) {
          const parsed: Object | null = ErkeCasProtocol.parseJson(objectText);
          if (parsed !== null) {
            const token: string = ErkeCasProtocol.extractJsonToken(parsed, 0);
            if (token.length > 0) {
              return token;
            }
          } else {
            const token: string =
              ErkeCasProtocol.tokenFromObjectText(objectText, 0);
            if (token.length > 0) {
              return token;
            }
          }
        }
        bracePosition = bracePosition > 0
          ? body.lastIndexOf('{', bracePosition - 1)
          : -1;
      }
      match = keyRegex.exec(body);
    }
    return '';
  }

  private static tokenFromObjectText(text: string, depth: number): string {
    if (depth > 4 || text.length === 0) {
      return '';
    }
    const keys: string[] = ['student-token', 'studentToken', 'student_token',
      'result', 'token'];
    for (const key of keys) {
      const escaped: string = escapeRegex(key);
      const pattern: string = '(?:^|[{,\\[])\\s*(?:"' + escaped + '"|\'' +
        escaped + '\'|' + escaped + ')\\s*:\\s*';
      const regex: RegExp = new RegExp(pattern, 'g');
      let match: RegExpExecArray | null = regex.exec(text);
      let count: number = 0;
      while (match !== null && count < 8) {
        count++;
        const valueStart: number = match.index + match[0].length;
        const token: string =
          ErkeCasProtocol.propertyValueToken(text, valueStart, depth + 1);
        if (token.length > 0) {
          return token;
        }
        match = regex.exec(text);
      }
    }
    return '';
  }

  private static propertyValueToken(text: string, start: number,
    depth: number): string {
    if (depth > 5) {
      return '';
    }
    let index: number = start;
    while (index < text.length && /\s/.test(text.charAt(index))) {
      index++;
    }
    if (index >= text.length) {
      return '';
    }
    const ch: string = text.charAt(index);
    if (ch === '\'' || ch === '"' || ch === '`') {
      const scan: JsStringScan =
        ErkeCasProtocol.readJsStringAt(text, index);
      if (scan.ok && ErkeCasProtocol.isValidToken(scan.value)) {
        return scan.value;
      }
      return '';
    }
    if (ch === '{' || ch === '[') {
      const nestedText: string = ErkeCasProtocol.readBalanced(text, index);
      if (nestedText.length === 0) {
        return '';
      }
      const parsed: Object | null = ErkeCasProtocol.parseJson(nestedText);
      if (parsed !== null) {
        return ErkeCasProtocol.extractJsonToken(parsed, 0);
      }
      return ErkeCasProtocol.tokenFromObjectText(nestedText, depth + 1);
    }
    return '';
  }

  private static readJsStringAt(text: string, start: number): JsStringScan {
    if (start < 0 || start >= text.length) {
      return { ok: false, value: '', end: start };
    }
    const quote: string = text.charAt(start);
    if (quote !== '\'' && quote !== '"' && quote !== '`') {
      return { ok: false, value: '', end: start };
    }
    let i: number = start + 1;
    while (i < text.length) {
      const ch: string = text.charAt(i);
      if (ch === '\\') {
        i += 2;
        continue;
      }
      if (ch === quote) {
        const body: string = text.substring(start + 1, i);
        if (quote === '`' && body.includes('${')) {
          return { ok: false, value: '', end: i + 1 };
        }
        const value: string | null = ErkeCasProtocol.decodeJsStringBody(body);
        if (value === null) {
          return { ok: false, value: '', end: i + 1 };
        }
        return { ok: true, value: value, end: i + 1 };
      }
      if (quote !== '`' && (ch === '\n' || ch === '\r')) {
        return { ok: false, value: '', end: i };
      }
      i++;
    }
    return { ok: false, value: '', end: text.length };
  }

  private static decodeJsStringBody(body: string): string | null {
    let result: string = '';
    for (let i = 0; i < body.length; i++) {
      const ch: string = body.charAt(i);
      if (ch !== '\\') {
        result += ch;
        continue;
      }
      i++;
      if (i >= body.length) {
        return null;
      }
      const esc: string = body.charAt(i);
      if (esc === 'n') {
        result += '\n';
      } else if (esc === 'r') {
        result += '\r';
      } else if (esc === 't') {
        result += '\t';
      } else if (esc === 'b') {
        result += '\b';
      } else if (esc === 'f') {
        result += '\f';
      } else if (esc === 'v') {
        result += '\v';
      } else if (esc === '0') {
        result += '\0';
      } else if (esc === '\n' || esc === '\r') {
        if (esc === '\r' && i + 1 < body.length &&
          body.charAt(i + 1) === '\n') {
          i++;
        }
      } else if (esc === 'x') {
        if (i + 2 >= body.length) {
          return null;
        }
        const hex: string = body.substring(i + 1, i + 3);
        if (!/^[0-9a-fA-F]{2}$/.test(hex)) {
          return null;
        }
        result += String.fromCharCode(Number.parseInt(hex, 16));
        i += 2;
      } else if (esc === 'u') {
        if (i + 1 < body.length && body.charAt(i + 1) === '{') {
          const close: number = body.indexOf('}', i + 2);
          if (close < 0) {
            return null;
          }
          const hex: string = body.substring(i + 2, close);
          if (!/^[0-9a-fA-F]{1,6}$/.test(hex)) {
            return null;
          }
          const code: number = Number.parseInt(hex, 16);
          if (code > 0x10FFFF) {
            return null;
          }
          result += String.fromCharCode(code);
          i = close;
        } else {
          if (i + 4 >= body.length) {
            return null;
          }
          const hex: string = body.substring(i + 1, i + 5);
          if (!/^[0-9a-fA-F]{4}$/.test(hex)) {
            return null;
          }
          result += String.fromCharCode(Number.parseInt(hex, 16));
          i += 4;
        }
      } else {
        result += esc;
      }
    }
    return result;
  }

  private static parseJsStringLiteral(expression: string): string | null {
    const trimmed: string = expression.trim();
    if (trimmed.length === 0) {
      return null;
    }
    const scan: JsStringScan = ErkeCasProtocol.readJsStringAt(trimmed, 0);
    if (!scan.ok || scan.end !== trimmed.length) {
      return null;
    }
    return scan.value;
  }

  private static stripOuterParens(expression: string): string {
    let current: string = expression.trim();
    for (let round = 0; round < 4; round++) {
      if (!current.startsWith('(') || !current.endsWith(')')) {
        break;
      }
      let depth: number = 0;
      let quote: string = '';
      let matched: boolean = true;
      let i: number = 0;
      while (i < current.length) {
        const ch: string = current.charAt(i);
        if (quote.length > 0) {
          if (ch === '\\') {
            i += 2;
            continue;
          }
          if (ch === quote) {
            quote = '';
          }
          i++;
          continue;
        }
        if (ch === '\'' || ch === '"' || ch === '`') {
          quote = ch;
          i++;
          continue;
        }
        if (ch === '(') {
          depth++;
        } else if (ch === ')') {
          depth--;
          if (depth === 0 && i !== current.length - 1) {
            matched = false;
            break;
          }
        }
        i++;
      }
      if (!matched || depth !== 0) {
        break;
      }
      current = current.substring(1, current.length - 1).trim();
    }
    return current;
  }

  private static readCallArguments(source: string, openIndex: number): CallArguments {
    const args: string[] = [];
    if (openIndex < 0 || openIndex >= source.length ||
      source.charAt(openIndex) !== '(') {
      return { args: args, end: -1 };
    }
    let start: number = openIndex + 1;
    let depth: number = 1;
    let quote: string = '';
    let i: number = start;
    const maxEnd: number =
      source.length < openIndex + 131072 ? source.length : openIndex + 131072;
    while (i < maxEnd) {
      const ch: string = source.charAt(i);
      if (quote.length > 0) {
        if (ch === '\\') {
          i += 2;
          continue;
        }
        if (ch === quote) {
          quote = '';
        }
        i++;
        continue;
      }
      if (ch === '\'' || ch === '"' || ch === '`') {
        quote = ch;
        i++;
        continue;
      }
      if (ch === '/' && i + 1 < maxEnd) {
        const next: string = source.charAt(i + 1);
        if (next === '/') {
          i += 2;
          while (i < maxEnd && source.charAt(i) !== '\n') {
            i++;
          }
          continue;
        }
        if (next === '*') {
          i += 2;
          while (i + 1 < maxEnd &&
            !(source.charAt(i) === '*' && source.charAt(i + 1) === '/')) {
            i++;
          }
          i += 2;
          continue;
        }
      }
      if (ch === '(' || ch === '[' || ch === '{') {
        depth++;
        i++;
        continue;
      }
      if (ch === ')' || ch === ']' || ch === '}') {
        if (ch === ')' && depth === 1) {
          args.push(source.substring(start, i).trim());
          return { args: args, end: i + 1 };
        }
        depth--;
        i++;
        continue;
      }
      if (ch === ',' && depth === 1) {
        args.push(source.substring(start, i).trim());
        start = i + 1;
        i++;
        continue;
      }
      i++;
    }
    return { args: [], end: -1 };
  }

  private static readBalanced(source: string, start: number): string {
    if (start < 0 || start >= source.length) {
      return '';
    }
    const open: string = source.charAt(start);
    if (open !== '{' && open !== '[') {
      return '';
    }
    const close: string = open === '{' ? '}' : ']';
    let depth: number = 0;
    let quote: string = '';
    let i: number = start;
    const maxEnd: number =
      source.length < start + 262144 ? source.length : start + 262144;
    while (i < maxEnd) {
      const ch: string = source.charAt(i);
      if (quote.length > 0) {
        if (ch === '\\') {
          i += 2;
          continue;
        }
        if (ch === quote) {
          quote = '';
        }
        i++;
        continue;
      }
      if (ch === '\'' || ch === '"' || ch === '`') {
        quote = ch;
        i++;
        continue;
      }
      if (ch === '/' && i + 1 < maxEnd) {
        const next: string = source.charAt(i + 1);
        if (next === '/') {
          i += 2;
          while (i < maxEnd && source.charAt(i) !== '\n') {
            i++;
          }
          continue;
        }
        if (next === '*') {
          i += 2;
          while (i + 1 < maxEnd &&
            !(source.charAt(i) === '*' && source.charAt(i + 1) === '/')) {
            i++;
          }
          i += 2;
          continue;
        }
      }
      if (ch === open) {
        depth++;
      } else if (ch === close) {
        depth--;
        if (depth === 0) {
          return source.substring(start, i + 1);
        }
      }
      i++;
    }
    return '';
  }
}
