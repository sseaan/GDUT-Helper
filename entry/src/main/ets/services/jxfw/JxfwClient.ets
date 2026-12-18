import { http } from '@kit.NetworkKit';
import { JxfwError, JxfwErrorKind } from './JxfwModels';
import { JxfwSession } from './JxfwSession';
import { JxfwParser } from './JxfwParser';
import { recoverJxfwSession } from './JxfwRecovery';
import { headerText, isCasRedirect } from './AuthResponse';
import { JxfwExam, JxfwLesson, JxfwWeek } from './JxfwModels';

const JXFW_BASE: string = 'https://jxfw.gdut.edu.cn';
const USER_AGENT: string = 'Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36';

export class JxfwClient {
  private async request(
    method: http.RequestMethod,
    url: string,
    body: string = '',
    referer: string = '',
    readOnly: boolean = true,
    allowLogin: boolean = true
  ): Promise<string> {
    const epoch: number = JxfwSession.epoch();
    const cookie: string = JxfwSession.getCookie();
    if (cookie.length === 0) {
      if (allowLogin && readOnly && await recoverJxfwSession(epoch, cookie, true)) {
        return this.request(method, url, body, referer, readOnly, false);
      }
      throw new JxfwError('教务会话已失效，请重新登录', JxfwErrorKind.SESSION);
    }
    const client = http.createHttp();
    let receivedHeaders: Object | null = null;
    try {
      if (typeof client.on === 'function') {
        client.on('headersReceive', (headers: Object) => {
          receivedHeaders = headers;
        });
      }
      const headers: Record<string, string> = {
        'User-Agent': USER_AGENT,
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'Accept': 'application/json, text/javascript, */*; q=0.01'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (body.length > 0) {
        headers['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
        headers['X-Requested-With'] = 'XMLHttpRequest';
      }
      headers['Cookie'] = cookie;
      let responseCode: number = 0;
      let text: string = '';
      let responseHeaders: Object | null = null;
      try {
        const response = await client.request(url, {
          method: method,
          header: headers,
          connectTimeout: 15000,
          readTimeout: 25000,
          expectDataType: http.HttpDataType.STRING,
          maxRedirects: 0,
          usingCache: false,
          extraData: body.length > 0 ? body : undefined
        });
        responseCode = response.responseCode;
        text = typeof response.result === 'string' ? response.result : '';
        responseHeaders = response.header;
      } catch (requestError) {
        const redirectLocation: string = headerText(receivedHeaders, 'location');
        if (redirectLocation.length > 0) {
          responseCode = 302;
          responseHeaders = receivedHeaders;
        } else {
          throw new JxfwError('无法连接教务系统，请检查网络', JxfwErrorKind.NETWORK);
        }
      }
      const location: string = headerText(responseHeaders, 'location') || headerText(receivedHeaders, 'location');
      const isLoginRedirect: boolean = responseCode >= 300 && responseCode < 400 && isCasRedirect(location);
      if (epoch !== JxfwSession.epoch()) {
        throw new JxfwError('登录账号已变化，请重新操作', JxfwErrorKind.SESSION);
      }
      const success: boolean = responseCode >= 200 && responseCode < 300;
      // The ordinary login HTML also contains a hidden SMS input. Only treat
      // it as a challenge if the response is not a full sign-in page.
      if (responseCode === 401 || isLoginRedirect || (success && JxfwClient.isSessionPage(text))) {
        if (await recoverJxfwSession(epoch, cookie, allowLogin) && readOnly) {
          return this.request(method, url, body, referer, readOnly, false);
        }
        throw new JxfwError('教务会话已失效，请重新登录', JxfwErrorKind.SESSION);
      }
      if (!success) {
        throw new JxfwError(`HTTP ${responseCode}`, JxfwErrorKind.NETWORK);
      }
      if (text.includes('请输入短信验证码')) {
        throw new JxfwError('教务系统要求短信验证，请先完成验证', JxfwErrorKind.SMS);
      }
      return text;
    } catch (error) {
      if (error instanceof Error) {
        throw error;
      }
      throw new JxfwError('无法连接教务系统，请检查网络', JxfwErrorKind.NETWORK);
    } finally {
      client.destroy();
    }
  }

  private static isSessionPage(text: string): boolean {
    return text.includes('使用统一认证中心登录') || text.includes('请输入学号或工号') ||
      text.includes('pwdEncryptSalt') || text.includes('统一身份认证平台') ||
      /(?:location(?:\.href)?\s*=|action\s*=)\s*['"](?:https:\/\/authserver\.gdut\.edu\.cn)?\/authserver\/login\b/i.test(text);
  }

  async fetchAllKb(term: string): Promise<string> {
    const url: string = `${JXFW_BASE}/xsgrkbcx!xsAllKbList.action?xnxqdm=${encodeURIComponent(term)}`;
    return this.request(http.RequestMethod.GET, url,
      '', `${JXFW_BASE}/xsgrkbcx!getXsgrbkList.action`);
  }

  async fetchWeek(term: string, week: number): Promise<string> {
    const url: string = `${JXFW_BASE}/xsgrkbcx!getKbRq.action?xnxqdm=${encodeURIComponent(term)}&zc=${week}`;
    return this.request(http.RequestMethod.GET, url,
      '', `${JXFW_BASE}/xsgrkbcx!xskbList.action`);
  }

  /** Loads an authenticated jxfw HTML page without treating normal pages as session loss. */
  private async fetchPage(path: string): Promise<string> {
    return this.request(http.RequestMethod.GET, `${JXFW_BASE}${path}`, '',
      `${JXFW_BASE}/default!index.action`);
  }

  /**
   * The timetable/profile pages carry the student's display name. Try the
   * student-card page first, then the login welcome page and timetable list page.
   */
  async fetchStudentName(): Promise<string> {
    const paths: string[] = [
      '/xjkpxx!xjkpxx.action',
      '/login!welcome.action',
      '/xsgrkbcx!getXsgrbkList.action'
    ];
    for (const path of paths) {
      try {
        const name: string = JxfwParser.studentName(await this.fetchPage(path));
        if (name.length > 0) {
          return name;
        }
      } catch (error) {
        if (error instanceof JxfwError && (error.kind === JxfwErrorKind.SESSION ||
          error.kind === JxfwErrorKind.SMS || error.kind === JxfwErrorKind.CAPTCHA)) {
          return '';
        }
        // Try the next page; name discovery must never block login or sync.
      }
    }
    return '';
  }

  async fetchExams(term: string): Promise<string> {
    const body: string = `xnxqdm=${encodeURIComponent(term)}&page=1&rows=60&sort=${encodeURIComponent('zc,xq,jcdm2')}&order=asc`;
    return this.request(http.RequestMethod.POST, `${JXFW_BASE}/xsksap!getDataList.action`,
      body, `${JXFW_BASE}/xsksap!ksapList.action`);
  }

  async fetchGradePage(term: string, page: number, rows: number): Promise<string> {
    const body: string =
      `xnxqdm=${encodeURIComponent(term)}&jhlxdm=&page=${page}&rows=${rows}&sort=xnxqdm&order=asc`;
    return this.request(http.RequestMethod.POST, `${JXFW_BASE}/xskccjxx!getDataList.action`,
      body, `${JXFW_BASE}/xskccjxx!xskccjList.action?firstquery=1`);
  }

  /** 选课列表（`xsxklist` 模块，开放选课时段才会有数据）。 */
  async fetchSelectionCourses(page: number, rows: number, keyword: string): Promise<string> {
    const body: string[] = [
      'sort=kcrwdm',
      'order=asc',
      `page=${page}`,
      `rows=${rows}`
    ];
    if (keyword.length > 0) {
      body.push('searchKey=kcmc');
      body.push(`searchValue=${encodeURIComponent(keyword)}`);
    }
    return this.request(http.RequestMethod.POST, `${JXFW_BASE}/xsxklist!getDataList.action`,
      body.join('&'), `${JXFW_BASE}/xsxklist!xsmhxsxk.action`);
  }

  /** 单门课程的排课明细（周次 / 星期 / 节次 / 地点 / 教师）。 */
  async fetchSelectionLessons(kcrwdm: string): Promise<string> {
    const code: string = encodeURIComponent(kcrwdm);
    return this.request(http.RequestMethod.GET,
      `${JXFW_BASE}/xsxklist!getJxrlDataList.action?kcrwdm=${code}`, '',
      `${JXFW_BASE}/xsxklist!viewJxrl.action?kcrwdm=${code}`);
  }

  /** 提交选课。成功返回 `1`，失败返回中文原因；未登录时返回登录页触发自动重登。 */
  async submitSelection(kcrwdm: string, kcmc: string): Promise<string> {
    const body: string =
      `kcrwdm=${encodeURIComponent(kcrwdm)}&kcmc=${encodeURIComponent(kcmc)}`;
    return this.request(http.RequestMethod.POST, `${JXFW_BASE}/xsxklist!getAdd.action`,
      body, `${JXFW_BASE}/xsxklist!xsmhxsxk.action`, false);
  }

  async fetchAllLessons(term: string): Promise<JxfwLesson[]> {
    return JxfwParser.parseLessons(await this.fetchAllKb(term));
  }

  async fetchExamList(term: string): Promise<JxfwExam[]> {
    return JxfwParser.parseExams(await this.fetchExams(term));
  }

  async fetchWeekData(term: string, week: number): Promise<JxfwWeek> {
    return JxfwParser.parseWeek(await this.fetchWeek(term, week));
  }
}
