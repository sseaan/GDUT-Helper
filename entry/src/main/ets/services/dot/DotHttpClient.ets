import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';

const MAX_BODY_BYTES: number = 2 * 1024 * 1024;
const CONNECT_TIMEOUT: number = 10000;
const READ_TIMEOUT: number = 20000;

interface DotPushReply {
  changed?: boolean;
}

function parseIpv4Octets(host: string): number[] | null {
  const parts: string[] = host.split('.');
  if (parts.length !== 4) {
    return null;
  }
  const octets: number[] = [];
  for (let index: number = 0; index < parts.length; index++) {
    const part: string = parts[index];
    if (!/^(0|[1-9][0-9]{0,2})$/.test(part)) {
      return null;
    }
    const value: number = Number(part);
    if (value > 255) {
      return null;
    }
    octets.push(value);
  }
  return octets;
}

function isLocalIpv4(host: string): boolean {
  const octets: number[] | null = parseIpv4Octets(host);
  if (octets === null) {
    return false;
  }
  if (octets[0] === 10 || octets[0] === 127) {
    return true;
  }
  if (octets[0] === 172 && octets[1] >= 16 && octets[1] <= 31) {
    return true;
  }
  return octets[0] === 192 && octets[1] === 168;
}

function isLocalHttpHost(host: string, bracketed: boolean): boolean {
  if (bracketed) {
    const inner: string = host.substring(1, host.length - 1).toLowerCase();
    return inner === '::1' || inner === '0:0:0:0:0:0:0:1';
  }
  if (host.toLowerCase() === 'localhost') {
    return true;
  }
  return isLocalIpv4(host);
}

/**
 * Returns a canonical base URL without trailing slashes, or an empty string.
 * HTTPS is required for public hosts; cleartext HTTP is only accepted for
 * localhost, loopback (127/8, [::1]) and RFC1918 private IPv4 addresses.
 * Credentials, query strings, fragments and backslashes are always rejected.
 */
export function normalizeDotBaseUrl(value: string): string {
  if (typeof value !== 'string') {
    return '';
  }
  const raw: string = value.trim();
  if (raw.length === 0) {
    return '';
  }
  const lower: string = raw.toLowerCase();
  let scheme: string = '';
  let rest: string = '';
  if (lower.startsWith('https://')) {
    scheme = 'https';
    rest = raw.substring(8);
  } else if (lower.startsWith('http://')) {
    scheme = 'http';
    rest = raw.substring(7);
  } else {
    return '';
  }
  if (/[\s\u0000-\u001f\u007f]/.test(raw) || raw.includes('?') || raw.includes('#') ||
    raw.includes('\\')) {
    return '';
  }
  if (rest.length === 0) {
    return '';
  }
  const slashIndex: number = rest.indexOf('/');
  const authority: string = slashIndex >= 0 ? rest.substring(0, slashIndex) : rest;
  let path: string = slashIndex >= 0 ? rest.substring(slashIndex) : '';
  if (authority.length === 0 || authority.includes('@') || authority.includes('%')) {
    return '';
  }
  let host: string = '';
  let port: string = '';
  let bracketed: boolean = false;
  if (authority.startsWith('[')) {
    const closeIndex: number = authority.indexOf(']');
    if (closeIndex <= 1) {
      return '';
    }
    const inner: string = authority.substring(1, closeIndex);
    if (inner.length === 0 || !/^[0-9a-fA-F:.]+$/.test(inner) || inner.indexOf(':') < 0) {
      return '';
    }
    host = authority.substring(0, closeIndex + 1);
    bracketed = true;
    const after: string = authority.substring(closeIndex + 1);
    if (after.length > 0) {
      if (!after.startsWith(':')) {
        return '';
      }
      port = after.substring(1);
    }
  } else {
    if (authority.includes('[') || authority.includes(']')) {
      return '';
    }
    const colonIndex: number = authority.indexOf(':');
    if (colonIndex >= 0) {
      if (authority.indexOf(':', colonIndex + 1) >= 0) {
        return '';
      }
      host = authority.substring(0, colonIndex);
      port = authority.substring(colonIndex + 1);
    } else {
      host = authority;
    }
  }
  if (host.length === 0) {
    return '';
  }
  if (port.length > 0) {
    if (!/^\d+$/.test(port)) {
      return '';
    }
    const portNumber: number = Number.parseInt(port, 10);
    if (portNumber < 1 || portNumber > 65535) {
      return '';
    }
  } else if (authority.endsWith(':')) {
    return '';
  }
  if (scheme === 'http' && !isLocalHttpHost(host, bracketed)) {
    return '';
  }
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return `${scheme}://${authority}${path}`;
}

export function isBlankDotToken(token: string): boolean {
  return typeof token !== 'string' || token.trim().length === 0;
}

export function isValidDotToken(token: string): boolean {
  if (typeof token !== 'string' || token.length < 16) {
    return false;
  }
  for (let index = 0; index < token.length; index++) {
    const code: number = token.charCodeAt(index);
    if (code < 0x21 || code > 0x7e) {
      return false;
    }
  }
  return true;
}

export function dotPayloadByteLength(body: string): number {
  return new util.TextEncoder().encodeInto(body).length;
}

function parseReply(response: http.HttpResponse): boolean {
  const raw: Object | string | ArrayBuffer = response.result;
  let parsed: Object | null = null;
  if (typeof raw === 'string') {
    try {
      parsed = JSON.parse(raw) as Object;
    } catch (error) {
      throw new Error('服务器响应不是有效 JSON');
    }
  } else if (raw instanceof ArrayBuffer) {
    try {
      const text: string = new util.TextDecoder('utf-8').decodeToString(new Uint8Array(raw));
      parsed = JSON.parse(text) as Object;
    } catch (error) {
      throw new Error('服务器响应不是有效 JSON');
    }
  } else if (raw !== null && raw !== undefined && typeof raw === 'object') {
    parsed = raw as Object;
  }
  if (parsed === null) {
    throw new Error('服务器响应格式无效');
  }
  const reply: DotPushReply = parsed as DotPushReply;
  if (typeof reply.changed !== 'boolean') {
    throw new Error('服务器响应缺少 changed 布尔字段');
  }
  return reply.changed;
}

/** PUTs one deterministic timetable document with redirects disabled. */
export async function putDotTimetable(
  baseUrl: string,
  token: string,
  body: string
): Promise<boolean> {
  const normalized: string = normalizeDotBaseUrl(baseUrl);
  if (normalized.length === 0) {
    throw new Error('服务地址必须是 HTTPS 地址，或仅限本机/局域网私有地址的 HTTP 地址，且不能包含账号、查询参数或片段');
  }
  if (!isValidDotToken(token)) {
    throw new Error('上传令牌至少需要 16 位可见 ASCII 字符，且不能包含空白');
  }
  if (dotPayloadByteLength(body) > MAX_BODY_BYTES) {
    throw new Error('课表数据超过 2 MiB 上传上限');
  }
  const url: string = `${normalized}/v1/timetable`;
  const client: http.HttpRequest = http.createHttp();
  let response: http.HttpResponse | null = null;
  try {
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.PUT,
      header: {
        'Authorization': `Bearer ${token}`,
        'Content-Type': 'application/json'
      },
      extraData: body,
      connectTimeout: CONNECT_TIMEOUT,
      readTimeout: READ_TIMEOUT,
      expectDataType: http.HttpDataType.STRING,
      maxRedirects: 0
    };
    response = await client.request(url, options);
  } catch (error) {
    throw new Error('无法连接上传服务器，请检查网络和服务地址');
  } finally {
    try {
      client.destroy();
    } catch (error) {
      // Destroying an already closed request is harmless.
    }
  }
  if (response === null) {
    throw new Error('无法连接上传服务器，请检查网络和服务地址');
  }
  const status: number = response.responseCode;
  if (status >= 300 && status < 400) {
    throw new Error('服务器返回重定向，已拒绝继续上传');
  }
  if (status === 401 || status === 403) {
    throw new Error('上传令牌无效或已过期，请更新令牌后重试');
  }
  if (status === 404) {
    throw new Error('上传接口不存在，请检查服务地址');
  }
  if (status === 413) {
    throw new Error('课表数据超过服务器大小限制');
  }
  if (status !== 200) {
    throw new Error(`服务器返回 HTTP ${status}`);
  }
  return parseReply(response);
}
