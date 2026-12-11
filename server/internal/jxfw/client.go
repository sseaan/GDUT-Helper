package jxfw

import (
	"context"
	"net/http"
	"net/url"
	"strings"
)

// Client talks to jxfw with session validation and one automatic re-login.
type Client struct {
	session *Session
}

// NewClient wraps an authenticated session.
func NewClient(session *Session) *Client { return &Client{session: session} }

// FetchAllLessons reads the whole-semester timetable.
func (c *Client) FetchAllLessons(ctx context.Context, term string) ([]LessonRaw, error) {
	body, err := c.get(ctx, JxfwBase+"/xsgrkbcx!xsAllKbList.action?xnxqdm="+url.QueryEscape(term),
		JxfwBase+"/xsgrkbcx!getXsgrbkList.action")
	if err != nil {
		return nil, err
	}
	lessons, err := ParseLessons(body)
	if err != nil {
		return nil, err
	}
	return lessons, nil
}

// FetchWeekDays reads one week's calendar days, used to learn the term start.
func (c *Client) FetchWeekDays(ctx context.Context, term string, week int) ([]WeekDay, error) {
	target := JxfwBase + "/xsgrkbcx!getKbRq.action?xnxqdm=" + url.QueryEscape(term) +
		"&zc=" + url.QueryEscape(itoa(week))
	body, err := c.get(ctx, target, JxfwBase+"/xsgrkbcx!xskbList.action")
	if err != nil {
		return nil, err
	}
	return ParseWeekDays(body)
}

// FetchExams reads the exam plan.
func (c *Client) FetchExams(ctx context.Context, term string) ([]ExamRaw, error) {
	form := url.Values{
		"xnxqdm": {term},
		"page":   {"1"},
		"rows":   {"60"},
		"sort":   {"zc,xq,jcdm2"},
		"order":  {"asc"},
	}
	body, err := c.postForm(ctx, JxfwBase+"/xsksap!getDataList.action",
		JxfwBase+"/xsksap!getDataList.action", form.Encode())
	if err != nil {
		return nil, err
	}
	return ParseExams(body)
}

// get fetches a page, retrying once after a fresh login when the session died.
func (c *Client) get(ctx context.Context, target, referer string) (string, error) {
	body, err := c.request(ctx, http.MethodGet, target, referer, "")
	if err != nil {
		return "", err
	}
	if !lostSession(body) {
		return body, nil
	}
	if err := c.session.Relogin(ctx); err != nil {
		return "", err
	}
	body, err = c.request(ctx, http.MethodGet, target, referer, "")
	if err != nil {
		return "", err
	}
	if lostSession(body) {
		return "", failf(KindSession, "教务会话失效，重新登录后仍无法访问")
	}
	return body, nil
}

func (c *Client) postForm(ctx context.Context, target, referer, form string) (string, error) {
	body, err := c.request(ctx, http.MethodPost, target, referer, form)
	if err != nil {
		return "", err
	}
	if !lostSession(body) {
		return body, nil
	}
	if err := c.session.Relogin(ctx); err != nil {
		return "", err
	}
	body, err = c.request(ctx, http.MethodPost, target, referer, form)
	if err != nil {
		return "", err
	}
	if lostSession(body) {
		return "", failf(KindSession, "教务会话失效，重新登录后仍无法访问")
	}
	return body, nil
}

func (c *Client) request(ctx context.Context, method, target, referer, body string) (string, error) {
	resp, err := c.session.doUA(ctx, method, target, referer, body, true, jxfwUserAgent)
	if err != nil {
		return "", err
	}
	if resp.Status >= 400 {
		return "", failf(KindNetwork, "教务接口返回 HTTP %d", resp.Status)
	}
	// The anonymous landing page carries the SMS prompt inside a hidden
	// template, so the login-page check must run first.
	if lostSession(resp.Body) {
		return resp.Body, nil
	}
	if strings.Contains(resp.Body, "请输入短信验证码") {
		return "", failf(KindSMS, "教务系统要求短信验证，请先在浏览器完成验证")
	}
	return resp.Body, nil
}

// IsLoginPage reports whether a body is jxfw's anonymous landing page.
func IsLoginPage(body string) bool { return lostSession(body) }

// lostSession detects the login redirect page jxfw serves instead of JSON.
func lostSession(body string) bool {
	if strings.Contains(body, "使用统一认证中心登录") || strings.Contains(body, "请输入学号或工号") {
		return true
	}
	trimmed := strings.TrimSpace(body)
	isHTML := strings.HasPrefix(trimmed, "<!DOCTYPE") || strings.HasPrefix(trimmed, "<html")
	return isHTML && !strings.Contains(body, "kbxx") && !strings.Contains(body, "教学管理系统")
}

func itoa(value int) string {
	if value == 0 {
		return "0"
	}
	digits := make([]byte, 0, 4)
	for value > 0 {
		digits = append([]byte{byte('0' + value%10)}, digits...)
		value /= 10
	}
	return string(digits)
}
