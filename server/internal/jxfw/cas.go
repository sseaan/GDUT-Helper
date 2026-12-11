// Package jxfw: CAS login.
//
// GDUT's authserver protects the password with a per-page salt: the form value
// is AES-128-CBC(key=salt, iv=16 random chars) of a 64-character random prefix
// plus the password, base64 encoded. The app implements this with the ArkTS
// crypto framework; here it is the same construction with crypto/aes.
package jxfw

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/netx"
)

const (
	// AuthBase is the unified authentication server.
	AuthBase = "https://authserver.gdut.edu.cn"
	// JxfwBase is the teaching affairs system.
	JxfwBase = "https://jxfw.gdut.edu.cn"
	// Service is the CAS service the app logs into.
	Service = JxfwBase + "/new/ssoLogin"

	casUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
		"(KHTML, like Gecko) Chrome/124.0 Safari/537.36"
	randomChars = "ABCDEFGHJKMNPQRSTWXYZabcdefhijkmnprstwxyz2345678"
	// The school's gateway occasionally stalls the first TLS handshake for
	// tens of seconds; 25s was not enough in practice.
	httpTimeout     = 45 * time.Second
	requestAttempts = 2
)

var (
	saltPattern      = regexp.MustCompile(`id="pwdEncryptSalt"\s+value="([^"]*)"`)
	executionPattern = regexp.MustCompile(`name="execution"\s+value="([^"]*)"`)
	errorTipPattern  = regexp.MustCompile(`(?s)id="showErrorTip"[^>]*>(.*?)</span>`)
	tagPattern       = regexp.MustCompile(`<[^>]+>`)
)

// Session is an authenticated CAS + jxfw HTTP session.
type Session struct {
	client    *http.Client
	username  string
	password  string
	loginAt   time.Time
	loggedIn  bool
	onRelogin func()
	trace     []string
}

// response is one hop with redirects disabled.
type response struct {
	Status   int
	Body     string
	Location string
	Cookies  []string // names only, for diagnostics
}

// Login authenticates and returns a session bound to a cookie jar.
//
// proxy is applied explicitly; an empty value means a direct connection even
// when HTTP(S)_PROXY is set in the environment.
func Login(ctx context.Context, username, password, proxy string) (*Session, error) {
	jar, err := cookiejar.New(nil)
	if err != nil {
		return nil, failf(KindProtocol, "初始化 Cookie 失败: %v", err)
	}
	session := &Session{
		client: &http.Client{
			Timeout:   httpTimeout,
			Transport: netx.Transport(proxy),
			Jar:       jar,
			CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
				// The ticket flow is followed by hand so every hop can be logged
				// and classified; auto-redirect would hide the failure page.
				return http.ErrUseLastResponse
			},
		},
		username: strings.TrimSpace(username),
		password: password,
	}
	if err := session.loginCAS(ctx); err != nil {
		return nil, err
	}
	return session, nil
}

// Relogin re-runs CAS when a jxfw page reports a lost session.
func (s *Session) Relogin(ctx context.Context) error {
	s.loggedIn = false
	if err := s.loginCAS(ctx); err != nil {
		return err
	}
	if s.onRelogin != nil {
		s.onRelogin()
	}
	return nil
}

func (s *Session) loginCAS(ctx context.Context) error {
	if s.username == "" || s.password == "" {
		return failf(KindCredentials, "缺少学号或密码")
	}
	loginURL := AuthBase + "/authserver/login?service=" + url.QueryEscape(Service)
	page, err := s.doRetry(ctx, http.MethodGet, loginURL, "", "", true)
	if err != nil {
		return err
	}
	if page.Status < 200 || page.Status >= 400 {
		return failf(KindNetwork, "统一认证页面返回 HTTP %d", page.Status)
	}
	salt := firstGroup(saltPattern, page.Body)
	execution := firstGroup(executionPattern, page.Body)
	if salt == "" || execution == "" {
		return failf(KindProtocol, "统一认证页面结构已变化（缺少加密参数）")
	}
	s.tracef("GET login page %d", page.Status)
	if err := s.checkCaptcha(ctx, loginURL); err != nil {
		return err
	}
	encrypted, err := encryptPassword(s.password, salt)
	if err != nil {
		return err
	}
	form := url.Values{
		"username":  {s.username},
		"password":  {encrypted},
		"captcha":   {""},
		"_eventId":  {"submit"},
		"lt":        {""},
		"cllt":      {"userNameLogin"},
		"dllt":      {"generalLogin"},
		"execution": {execution},
	}
	post, err := s.doRetry(ctx, http.MethodPost, loginURL, loginURL, form.Encode(), true)
	if err != nil {
		return err
	}
	s.tracef("POST login %d location=%v", post.Status, post.Location != "")
	switch {
	case post.Location != "":
		if err := s.followTicket(ctx, post.Location); err != nil {
			return err
		}
	case post.Status == http.StatusOK && !lostSession(post.Body):
		// Some CAS deployments answer 200 with the destination page inline.
	default:
		if post.Status == http.StatusOK {
			return loginFailure(post.Body)
		}
		return failf(KindProtocol, "统一认证登录失败（HTTP %d）", post.Status)
	}
	if !s.hasSession() {
		return failf(KindProtocol, "统一认证已通过，但教务会话未建立")
	}
	s.loggedIn = true
	s.loginAt = time.Now()
	return nil
}

func (s *Session) checkCaptcha(ctx context.Context, referer string) error {
	probe := AuthBase + "/authserver/checkNeedCaptcha.htl?username=" + url.QueryEscape(s.username)
	resp, err := s.do(ctx, http.MethodGet, probe, referer, "", false)
	if err != nil {
		// The probe is advisory; a hard failure here must not block login.
		return nil
	}
	if strings.Contains(strings.ReplaceAll(resp.Body, " ", ""), `"isNeed":true`) {
		return failf(KindCaptcha, "该账号需要滑块验证码：请先在浏览器完成一次教务登录，再重试")
	}
	return nil
}

// followTicket walks the CAS ticket redirect chain and verifies the landing
// page instead of trusting a JSESSIONID: jxfw hands a session cookie to
// anonymous visitors too, so cookie presence proves nothing.
func (s *Session) followTicket(ctx context.Context, location string) error {
	target := resolveURL(AuthBase+"/authserver/login", location)
	for hop := 0; hop < 12; hop++ {
		resp, err := s.do(ctx, http.MethodGet, target, AuthBase+"/authserver/login", "", true)
		if err != nil {
			return err
		}
		s.tracef("hop %d status=%d set-cookie=%v loginPage=%v",
			hop, resp.Status, resp.Cookies, lostSession(resp.Body))
		if resp.Location != "" {
			target = resolveURL(target, resp.Location)
			continue
		}
		if resp.Status != http.StatusOK {
			return failf(KindProtocol, "统一认证跳转异常（HTTP %d）", resp.Status)
		}
		if lostSession(resp.Body) {
			return failf(KindProtocol,
				"统一认证已通过，但教务未建立会话（可能是新设备/异地登录需要短信或验证码验证）")
		}
		return nil
	}
	return failf(KindProtocol, "统一认证跳转次数过多")
}

func (s *Session) hasSession() bool {
	target, err := url.Parse(JxfwBase + "/")
	if err != nil {
		return false
	}
	for _, cookie := range s.client.Jar.Cookies(target) {
		if cookie.Name == "JSESSIONID" && cookie.Value != "" {
			return true
		}
	}
	return false
}

// jxfwUserAgent is the UA used for the teaching-affairs pages.
const jxfwUserAgent = "Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36 " +
	"(KHTML, like Gecko) Chrome/124.0 Safari/537.36"

// do performs one CAS request with cookies from the jar and redirects disabled.
func (s *Session) do(ctx context.Context, method, target, referer, body string, ajax bool) (response, error) {
	return s.doUA(ctx, method, target, referer, body, ajax, casUserAgent)
}

// tracef records one login step. Secrets in query strings (ticket/jwt) are
// redacted before anything is kept; `dotd debug-login` prints the trace.
func (s *Session) tracef(format string, args ...any) {
	s.trace = append(s.trace, redactSecrets(fmt.Sprintf(format, args...)))
}

// LoginTrace returns the recorded login steps (diagnostics only).
func (s *Session) LoginTrace() []string { return s.trace }

func redactSecrets(value string) string {
	for _, key := range []string{"ticket", "jwt", "code", "password"} {
		marker := key + "="
		for {
			index := strings.Index(value, marker)
			if index < 0 {
				break
			}
			start := index + len(marker)
			end := strings.IndexAny(value[start:], "&\"' ")
			if end < 0 {
				value = value[:start] + "<redacted>"
				break
			}
			value = value[:start] + "<redacted>" + value[start+end:]
		}
	}
	return value
}

// DebugGet performs a raw authenticated GET and returns status and body.
// It exists for diagnostics (`cmd/probe`) and is not used by the sync path.
func (s *Session) DebugGet(ctx context.Context, target, referer string) (int, string, error) {
	resp, err := s.doUA(ctx, http.MethodGet, target, referer, "", false, jxfwUserAgent)
	if err != nil {
		return 0, "", err
	}
	return resp.Status, resp.Body, nil
}

// doRetry retries once on a transport timeout. Only idempotent or
// login-form requests use it: a stuck handshake must not burn a login attempt.
func (s *Session) doRetry(ctx context.Context, method, target, referer, body string,
	ajax bool) (response, error) {
	var lastErr error
	for attempt := 1; attempt <= requestAttempts; attempt++ {
		resp, err := s.do(ctx, method, target, referer, body, ajax)
		if err == nil {
			return resp, nil
		}
		lastErr = err
		var netErr interface{ Timeout() bool }
		if !errors.As(err, &netErr) || !netErr.Timeout() {
			return response{}, err
		}
		if attempt < requestAttempts {
			time.Sleep(2 * time.Second)
		}
	}
	return response{}, lastErr
}

// doUA performs one request with an explicit User-Agent.
func (s *Session) doUA(ctx context.Context, method, target, referer, body string, ajax bool,
	ua string) (response, error) {
	var reader io.Reader
	if body != "" {
		reader = strings.NewReader(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, target, reader)
	if err != nil {
		return response{}, failf(KindProtocol, "构造请求失败: %v", err)
	}
	req.Header.Set("User-Agent", ua)
	req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	req.Header.Set("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
	if referer != "" {
		req.Header.Set("Referer", referer)
	}
	if method == http.MethodPost {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
		if ajax {
			req.Header.Set("X-Requested-With", "XMLHttpRequest")
		}
	}
	resp, err := s.client.Do(req)
	if err != nil {
		return response{}, failf(KindNetwork, "无法连接学校系统: %v", err)
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return response{}, failf(KindNetwork, "读取响应失败: %v", err)
	}
	cookies := resp.Cookies()
	names := make([]string, 0, len(cookies))
	for _, cookie := range cookies {
		names = append(names, cookie.Name)
	}
	return response{
		Status:   resp.StatusCode,
		Body:     string(raw),
		Location: resp.Header.Get("Location"),
		Cookies:  names,
	}, nil
}

func loginFailure(body string) error {
	message := ""
	if match := errorTipPattern.FindStringSubmatch(body); match != nil {
		message = strings.TrimSpace(htmlUnescape(tagPattern.ReplaceAllString(match[1], "")))
	}
	switch {
	case strings.Contains(message, "验证码"):
		return failf(KindCaptcha, "教务登录需要验证码，请先在浏览器完成一次登录")
	case strings.Contains(message, "短信"):
		return failf(KindSMS, "教务登录需要短信验证，请先在浏览器完成一次登录")
	case message != "":
		return failf(KindCredentials, "%s", message)
	}
	return failf(KindProtocol, "统一认证登录失败，请检查账号或稍后重试")
}

// encryptPassword mirrors the browser-side encryption used by the CAS page.
func encryptPassword(password, salt string) (string, error) {
	if len(salt) != 16 {
		return "", failf(KindProtocol, "统一认证加密参数长度异常（%d）", len(salt))
	}
	block, err := aes.NewCipher([]byte(salt))
	if err != nil {
		return "", failf(KindProtocol, "初始化 AES 失败: %v", err)
	}
	iv, err := randomString(16)
	if err != nil {
		return "", err
	}
	prefix, err := randomString(64)
	if err != nil {
		return "", err
	}
	plain := []byte(prefix + password)
	padded := pkcs7Pad(plain, aes.BlockSize)
	out := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, []byte(iv)).CryptBlocks(out, padded)
	return base64.StdEncoding.EncodeToString(out), nil
}

func pkcs7Pad(data []byte, size int) []byte {
	padding := size - len(data)%size
	out := make([]byte, len(data)+padding)
	copy(out, data)
	for i := len(data); i < len(out); i++ {
		out[i] = byte(padding)
	}
	return out
}

func randomString(length int) (string, error) {
	out := make([]byte, 0, length)
	max := big.NewInt(int64(len(randomChars)))
	for i := 0; i < length; i++ {
		pick, err := rand.Int(rand.Reader, max)
		if err != nil {
			return "", failf(KindProtocol, "生成随机数失败: %v", err)
		}
		out = append(out, randomChars[pick.Int64()])
	}
	return string(out), nil
}

// summarizeURL keeps scheme, host and path so logs stay useful without tickets.
func summarizeURL(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil {
		return "<invalid url>"
	}
	return parsed.Scheme + "://" + parsed.Host + parsed.Path
}

func firstGroup(pattern *regexp.Regexp, value string) string {
	match := pattern.FindStringSubmatch(value)
	if match == nil {
		return ""
	}
	return match[1]
}

func resolveURL(base, location string) string {
	ref, err := url.Parse(location)
	if err != nil {
		return location
	}
	root, err := url.Parse(base)
	if err != nil {
		return location
	}
	return root.ResolveReference(ref).String()
}

func htmlUnescape(value string) string {
	replacer := strings.NewReplacer(
		"&nbsp;", " ", "&amp;", "&", "&lt;", "<", "&gt;", ">",
		"&quot;", `"`, "&#39;", "'", "&#x27;", "'", "&apos;", "'",
	)
	return replacer.Replace(value)
}
