package service

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/model"
	"github.com/sseaan/GDUT-Helper/server/internal/store"
)

func baseUploadPayload() map[string]any {
	return map[string]any{
		"term":        "2025-2026-1",
		"term_label":  "2025-2026 第一学期",
		"start_date":  "2025-09-10", // 非周一也允许
		"total_weeks": 18,
		"lessons": []any{
			map[string]any{
				"id":           "L1",
				"name":         "高等数学",
				"room":         "教3-201",
				"weekday":      1,
				"start_period": 1,
				"end_period":   2,
				"weeks":        []any{1, 2, 3},
			},
		},
		"exams": []any{
			map[string]any{
				"id":     "E1",
				"course": "大学物理",
				"room":   "教2-101",
				"start":  "2026-01-12T09:00:00+08:00",
				"end":    "2026-01-12T11:00:00+08:00",
			},
		},
	}
}

func mustJSON(t *testing.T, value any) []byte {
	t.Helper()
	raw, err := json.Marshal(value)
	if err != nil {
		t.Fatalf("序列化 JSON: %v", err)
	}
	return raw
}

func payloadJSON(t *testing.T, mutate func(map[string]any)) []byte {
	t.Helper()
	payload := baseUploadPayload()
	if mutate != nil {
		mutate(payload)
	}
	return mustJSON(t, payload)
}

func firstLessonMap(t *testing.T, payload map[string]any) map[string]any {
	t.Helper()
	lessons, ok := payload["lessons"].([]any)
	if !ok || len(lessons) == 0 {
		t.Fatal("测试载荷缺少 lessons")
	}
	lesson, ok := lessons[0].(map[string]any)
	if !ok {
		t.Fatal("lessons[0] 不是对象")
	}
	return lesson
}

func firstExamMap(t *testing.T, payload map[string]any) map[string]any {
	t.Helper()
	exams, ok := payload["exams"].([]any)
	if !ok || len(exams) == 0 {
		t.Fatal("测试载荷缺少 exams")
	}
	exam, ok := exams[0].(map[string]any)
	if !ok {
		t.Fatal("exams[0] 不是对象")
	}
	return exam
}

func snapshotJSON(t *testing.T, snapshot *model.Snapshot) string {
	t.Helper()
	lessons := make([]any, 0, len(snapshot.Lessons))
	for _, lesson := range snapshot.Lessons {
		weeks := make([]any, 0, len(lesson.Weeks))
		for _, week := range lesson.Weeks {
			weeks = append(weeks, week)
		}
		lessons = append(lessons, map[string]any{
			"id":           lesson.ID,
			"name":         lesson.Name,
			"room":         lesson.Room,
			"weekday":      lesson.Weekday,
			"start_period": lesson.StartPeriod,
			"end_period":   lesson.EndPeriod,
			"weeks":        weeks,
		})
	}
	exams := make([]any, 0, len(snapshot.Exams))
	for _, exam := range snapshot.Exams {
		exams = append(exams, map[string]any{
			"id":     exam.ID,
			"course": exam.Course,
			"room":   exam.Room,
			"start":  exam.Start.Format(time.RFC3339),
			"end":    exam.End.Format(time.RFC3339),
		})
	}
	raw, err := json.Marshal(map[string]any{
		"term":        snapshot.Term,
		"term_label":  snapshot.TermLabel,
		"start_date":  snapshot.StartDate,
		"total_weeks": snapshot.TotalWeeks,
		"lessons":     lessons,
		"exams":       exams,
	})
	if err != nil {
		t.Fatalf("序列化快照: %v", err)
	}
	return string(raw)
}

type uploadRequest struct {
	method      string
	path        string
	contentType string
	auth        string
	body        []byte
}

func doUpload(handler http.Handler, req uploadRequest) *httptest.ResponseRecorder {
	if req.method == "" {
		req.method = http.MethodPut
	}
	if req.path == "" {
		req.path = "/v1/timetable"
	}
	if req.contentType == "" {
		req.contentType = "application/json"
	}
	request := httptest.NewRequest(req.method, req.path, bytes.NewReader(req.body))
	if req.contentType != "-" {
		request.Header.Set("Content-Type", req.contentType)
	}
	if req.auth != "" {
		request.Header.Set("Authorization", req.auth)
	}
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, request)
	return recorder
}

func uploadViaHandler(t *testing.T, handler http.Handler, token string, body []byte) *httptest.ResponseRecorder {
	t.Helper()
	return doUpload(handler, uploadRequest{
		auth: "Bearer " + token,
		body: body,
	})
}

func changedFlag(t *testing.T, recorder *httptest.ResponseRecorder) bool {
	t.Helper()
	var response struct {
		Changed bool `json:"changed"`
	}
	if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
		t.Fatalf("解析 changed 响应失败: %v (%s)", err, recorder.Body.String())
	}
	return response.Changed
}

func TestUploadValidSetsServerTimestamp(t *testing.T) {
	svc := testService(t)
	now := time.Date(2026, 1, 5, 10, 20, 30, 0, time.FixedZone("CST", 8*3600))
	svc.now = func() time.Time { return now }
	handler := svc.uploadHandler()

	recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, payloadJSON(t, nil))
	if recorder.Code != http.StatusOK {
		t.Fatalf("上传应成功: %d %s", recorder.Code, recorder.Body.String())
	}
	if recorder.Header().Get("Content-Type") != "application/json" {
		t.Fatalf("响应类型错误: %q", recorder.Header().Get("Content-Type"))
	}
	if !changedFlag(t, recorder) {
		t.Fatal("首次上传应为 changed=true")
	}
	snapshot, err := svc.Snapshot()
	if err != nil || snapshot == nil {
		t.Fatalf("读取快照失败: %+v %v", snapshot, err)
	}
	if snapshot.Term != "2025-2026-1" || snapshot.TermLabel != "2025-2026 第一学期" {
		t.Fatalf("学期字段错误: %+v", snapshot)
	}
	if snapshot.StartDate != "2025-09-10" || snapshot.TotalWeeks != 18 {
		t.Fatalf("开学日期/周数错误: %+v", snapshot)
	}
	if !snapshot.FetchedAt.Equal(now) || snapshot.Source != "upload" {
		t.Fatalf("接收时间/来源应由服务端设置: %+v", snapshot)
	}
	if len(snapshot.Lessons) != 1 || snapshot.Lessons[0].ID != "L1" || len(snapshot.Lessons[0].Weeks) != 3 {
		t.Fatalf("课程解析错误: %+v", snapshot.Lessons)
	}
	if len(snapshot.Exams) != 1 || snapshot.Exams[0].ID != "E1" || !snapshot.Exams[0].End.After(snapshot.Exams[0].Start) {
		t.Fatalf("考试解析错误: %+v", snapshot.Exams)
	}
}

func TestUploadDuplicateReturnsChangedFalse(t *testing.T) {
	svc := testService(t)
	now := time.Date(2026, 1, 5, 10, 20, 30, 0, time.FixedZone("CST", 8*3600))
	svc.now = func() time.Time { return now }
	handler := svc.uploadHandler()
	body := payloadJSON(t, nil)
	if recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, body); recorder.Code != 200 || !changedFlag(t, recorder) {
		t.Fatalf("首次上传应成功且 changed=true: %d %s", recorder.Code, recorder.Body.String())
	}
	now = now.Add(5 * time.Minute)
	recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, body)
	if recorder.Code != 200 || changedFlag(t, recorder) {
		t.Fatalf("重复上传应成功且 changed=false: %d %s", recorder.Code, recorder.Body.String())
	}
	snapshot, err := svc.Snapshot()
	if err != nil || snapshot == nil || !snapshot.FetchedAt.Equal(now) {
		t.Fatalf("重复上传应刷新服务端接收时间: %+v %v", snapshot, err)
	}
}

func TestUploadEmptyArraysClearSnapshot(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	if recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, payloadJSON(t, nil)); recorder.Code != 200 {
		t.Fatalf("准备快照失败: %d", recorder.Code)
	}
	clearBody := payloadJSON(t, func(payload map[string]any) {
		payload["lessons"] = []any{}
		payload["exams"] = []any{}
	})
	recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, clearBody)
	if recorder.Code != 200 || !changedFlag(t, recorder) {
		t.Fatalf("显式空数组应可清空: %d %s", recorder.Code, recorder.Body.String())
	}
	snapshot, err := svc.Snapshot()
	if err != nil || snapshot == nil {
		t.Fatalf("读取快照失败: %v", err)
	}
	if snapshot.Lessons == nil || snapshot.Exams == nil || len(snapshot.Lessons) != 0 || len(snapshot.Exams) != 0 {
		t.Fatalf("空数组应保留为空切片: %+v", snapshot)
	}
	raw, err := os.ReadFile(svc.cfg.State.Cache)
	if err != nil {
		t.Fatalf("读取缓存文件: %v", err)
	}
	if !strings.Contains(string(raw), `"lessons": []`) || !strings.Contains(string(raw), `"exams": []`) {
		t.Fatalf("磁盘 JSON 应显式写出空数组: %s", raw)
	}
}

func TestUploadCrossTermReplacesWholeSnapshot(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	if recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, payloadJSON(t, nil)); recorder.Code != 200 {
		t.Fatalf("上传第一学期失败: %d", recorder.Code)
	}
	nextBody := payloadJSON(t, func(payload map[string]any) {
		payload["term"] = "manual-term-2"
		payload["term_label"] = "手工第二学期"
		payload["lessons"] = []any{
			map[string]any{
				"id": "L2", "name": "线性代数", "room": "",
				"weekday": 7, "start_period": 11, "end_period": 12, "weeks": []any{18},
			},
		}
		payload["exams"] = []any{}
	})
	recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, nextBody)
	if recorder.Code != 200 || !changedFlag(t, recorder) {
		t.Fatalf("跨学期上传应成功且 changed=true: %d %s", recorder.Code, recorder.Body.String())
	}
	snapshot, err := svc.Snapshot()
	if err != nil || snapshot == nil {
		t.Fatalf("读取快照失败: %v", err)
	}
	if snapshot.Term != "manual-term-2" || snapshot.TermLabel != "手工第二学期" {
		t.Fatalf("跨学期应整份替换: %+v", snapshot)
	}
	if len(snapshot.Lessons) != 1 || snapshot.Lessons[0].ID != "L2" || len(snapshot.Exams) != 0 {
		t.Fatalf("旧学期课程/考试不得混入: %+v", snapshot)
	}
}

func TestUploadAuthorization(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	body := payloadJSON(t, nil)
	token := svc.cfg.Upload.Token
	authCases := []string{
		"",
		"Bearer wrong-token-0123456789",
		"Basic " + token,
		"Bearer",
		"Bearer ",
		"bearer " + token,
		"Bearer  " + token,
	}
	for _, auth := range authCases {
		recorder := doUpload(handler, uploadRequest{auth: auth, body: body})
		if recorder.Code != http.StatusUnauthorized {
			t.Fatalf("鉴权失败应返回 401，auth=%q 得到 %d", auth, recorder.Code)
		}
	}
	if _, err := svc.Snapshot(); err == nil {
		if snapshot, _ := svc.Snapshot(); snapshot != nil {
			t.Fatal("鉴权失败不得写入快照")
		}
	}
	recorder := uploadViaHandler(t, handler, token, body)
	if recorder.Code != http.StatusOK {
		t.Fatalf("正确令牌应通过: %d", recorder.Code)
	}
}

func TestUploadMethodPathAndContentType(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	body := payloadJSON(t, nil)
	token := svc.cfg.Upload.Token

	for _, method := range []string{http.MethodGet, http.MethodPost, http.MethodDelete} {
		recorder := doUpload(handler, uploadRequest{method: method, auth: "Bearer " + token, body: body})
		if recorder.Code != http.StatusMethodNotAllowed {
			t.Fatalf("%s 应返回 405，得到 %d", method, recorder.Code)
		}
		if recorder.Header().Get("Allow") != http.MethodPut {
			t.Fatalf("405 应带 Allow: PUT，得到 %q", recorder.Header().Get("Allow"))
		}
	}
	if recorder := doUpload(handler, uploadRequest{path: "/v1/other", auth: "Bearer " + token, body: body}); recorder.Code != http.StatusNotFound {
		t.Fatalf("未知路径应返回 404，得到 %d", recorder.Code)
	}
	if recorder := doUpload(handler, uploadRequest{path: "/v1/timetable?x=1", auth: "Bearer " + token, body: body}); recorder.Code != http.StatusBadRequest {
		t.Fatalf("多余查询参数应返回 400，得到 %d", recorder.Code)
	}
	for _, contentType := range []string{"text/plain", "application/x-json", "-"} {
		recorder := doUpload(handler, uploadRequest{contentType: contentType, auth: "Bearer " + token, body: body})
		if recorder.Code != http.StatusUnsupportedMediaType {
			t.Fatalf("Content-Type=%q 应返回 415，得到 %d", contentType, recorder.Code)
		}
	}
	recorder := doUpload(handler, uploadRequest{contentType: "application/json; charset=utf-8", auth: "Bearer " + token, body: body})
	if recorder.Code != http.StatusOK {
		t.Fatalf("带 charset 的 application/json 应接受: %d %s", recorder.Code, recorder.Body.String())
	}
}

func TestUploadRejectsOversizedBody(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	token := svc.cfg.Upload.Token

	oversized := append(append([]byte{}, payloadJSON(t, nil)...), bytes.Repeat([]byte(" "), maxUploadBytes+1)...)
	if recorder := uploadViaHandler(t, handler, token, oversized); recorder.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("超过 2 MiB 应返回 413，得到 %d", recorder.Code)
	}

	// 精确 2 MiB（合法 JSON + 尾部空白）应接受，覆盖 MaxBytesReader 边界。
	valid := payloadJSON(t, nil)
	padded := append(append([]byte{}, valid...), bytes.Repeat([]byte(" "), maxUploadBytes-len(valid))...)
	recorder := uploadViaHandler(t, handler, token, padded)
	if recorder.Code != http.StatusOK {
		t.Fatalf("恰好 2 MiB 应接受: %d %s", recorder.Code, recorder.Body.String())
	}

	// 未知 Content-Length 的分块请求也应受 MaxBytesReader 限制。
	request := httptest.NewRequest(http.MethodPut, "/v1/timetable", io.NopCloser(bytes.NewReader(oversized)))
	request.ContentLength = -1
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Authorization", "Bearer "+token)
	recorder = httptest.NewRecorder()
	handler.ServeHTTP(recorder, request)
	if recorder.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("分块超限应返回 413，得到 %d", recorder.Code)
	}
}

func TestUploadValidationRejectsInvalidPayloads(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	token := svc.cfg.Upload.Token
	if recorder := uploadViaHandler(t, handler, token, payloadJSON(t, nil)); recorder.Code != 200 {
		t.Fatalf("准备合法快照失败: %d", recorder.Code)
	}
	before, err := os.ReadFile(svc.cfg.State.Cache)
	if err != nil {
		t.Fatalf("读取缓存: %v", err)
	}

	type validationCase struct {
		name string
		body []byte
	}
	rawPayload := payloadJSON(t, nil)
	cases := []validationCase{
		{"非法 JSON", []byte("{")},
		{"空请求体", nil},
		{"非法 UTF-8", []byte{0xff, 0xfe}},
		{"末尾多余内容", append(append([]byte{}, rawPayload...), []byte(`{"extra":1}`)...)},
		{"客户端自定时间戳", payloadJSON(t, func(p map[string]any) { p["fetched_at"] = "2020-01-01T00:00:00Z" })},
		{"未知顶层字段", payloadJSON(t, func(p map[string]any) { p["source"] = "jxfw" })},
		{"未知嵌套字段", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["teacher"] = "x" })},
		{"缺少 term", payloadJSON(t, func(p map[string]any) { delete(p, "term") })},
		{"空 term", payloadJSON(t, func(p map[string]any) { p["term"] = "" })},
		{"空白 term", payloadJSON(t, func(p map[string]any) { p["term"] = " \t\n" })},
		{"缺少 term_label", payloadJSON(t, func(p map[string]any) { delete(p, "term_label") })},
		{"缺少 start_date", payloadJSON(t, func(p map[string]any) { delete(p, "start_date") })},
		{"非法日期格式", payloadJSON(t, func(p map[string]any) { p["start_date"] = "2025-9-8" })},
		{"不存在日期", payloadJSON(t, func(p map[string]any) { p["start_date"] = "2025-02-30" })},
		{"total_weeks 过小", payloadJSON(t, func(p map[string]any) { p["total_weeks"] = 0 })},
		{"total_weeks 过大", payloadJSON(t, func(p map[string]any) { p["total_weeks"] = 54 })},
		{"total_weeks 非整数", payloadJSON(t, func(p map[string]any) { p["total_weeks"] = 1.5 })},
		{"缺少 lessons", payloadJSON(t, func(p map[string]any) { delete(p, "lessons") })},
		{"lessons 为 null", payloadJSON(t, func(p map[string]any) { p["lessons"] = nil })},
		{"缺少 exams", payloadJSON(t, func(p map[string]any) { delete(p, "exams") })},
		{"exams 为 null", payloadJSON(t, func(p map[string]any) { p["exams"] = nil })},
		{"课程缺少字段", payloadJSON(t, func(p map[string]any) { delete(firstLessonMap(t, p), "room") })},
		{"课程 id 为空", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["id"] = " " })},
		{"课程 name 为空", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["name"] = "" })},
		{"课程 id 重复", payloadJSON(t, func(p map[string]any) {
			lessons := p["lessons"].([]any)
			p["lessons"] = append(lessons, map[string]any{
				"id": "L1", "name": "重复", "room": "", "weekday": 2,
				"start_period": 1, "end_period": 1, "weeks": []any{1},
			})
		})},
		{"weekday 非法", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["weekday"] = 8 })},
		{"start_period 非法", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["start_period"] = 13 })},
		{"end_period 非法", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["end_period"] = 0 })},
		{"end_period 小于 start_period", payloadJSON(t, func(p map[string]any) {
			lesson := firstLessonMap(t, p)
			lesson["start_period"] = 5
			lesson["end_period"] = 4
		})},
		{"weeks 为空", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["weeks"] = []any{} })},
		{"weeks 含 0", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["weeks"] = []any{0} })},
		{"weeks 超出总周数", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["weeks"] = []any{19} })},
		{"weeks 重复", payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["weeks"] = []any{1, 1} })},
		{"考试缺少字段", payloadJSON(t, func(p map[string]any) { delete(firstExamMap(t, p), "start") })},
		{"考试 id 为空", payloadJSON(t, func(p map[string]any) { firstExamMap(t, p)["id"] = "" })},
		{"考试 course 为空", payloadJSON(t, func(p map[string]any) { firstExamMap(t, p)["course"] = " " })},
		{"考试 id 重复", payloadJSON(t, func(p map[string]any) {
			exams := p["exams"].([]any)
			p["exams"] = append(exams, map[string]any{
				"id": "E1", "course": "重复", "room": "",
				"start": "2026-01-13T09:00:00Z", "end": "2026-01-13T10:00:00Z",
			})
		})},
		{"考试 start 非 RFC3339", payloadJSON(t, func(p map[string]any) { firstExamMap(t, p)["start"] = "2026-01-12 09:00:00" })},
		{"考试 end 非 RFC3339", payloadJSON(t, func(p map[string]any) { firstExamMap(t, p)["end"] = "2026-01-12" })},
		{"考试 end 等于 start", payloadJSON(t, func(p map[string]any) {
			exam := firstExamMap(t, p)
			exam["end"] = exam["start"]
		})},
		{"考试 end 早于 start", payloadJSON(t, func(p map[string]any) {
			exam := firstExamMap(t, p)
			exam["end"] = "2026-01-12T08:00:00+08:00"
		})},
	}

	for _, item := range cases {
		t.Run(item.name, func(t *testing.T) {
			recorder := uploadViaHandler(t, handler, token, item.body)
			if recorder.Code != http.StatusBadRequest {
				t.Fatalf("应返回 400，得到 %d: %s", recorder.Code, recorder.Body.String())
			}
			after, err := os.ReadFile(svc.cfg.State.Cache)
			if err != nil || !bytes.Equal(before, after) {
				t.Fatalf("非法上传不得覆盖最后有效快照: %v", err)
			}
		})
	}
}

func TestUploadValidationDoesNotEchoRequestValues(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	secret := "SECRET-LESSON-ID-987654"
	body := payloadJSON(t, func(p map[string]any) {
		lessons := p["lessons"].([]any)
		p["lessons"] = append(lessons, map[string]any{
			"id": secret, "name": "x", "room": "", "weekday": 2,
			"start_period": 1, "end_period": 1, "weeks": []any{1},
		})
		firstLessonMap(t, p)["id"] = secret
	})
	recorder := uploadViaHandler(t, handler, svc.cfg.Upload.Token, body)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("应拒绝重复 ID: %d", recorder.Code)
	}
	if strings.Contains(recorder.Body.String(), secret) {
		t.Fatalf("错误响应不得回显请求字段值: %s", recorder.Body.String())
	}

	timestamp := "SECRET-TIMESTAMP-VALUE"
	body = payloadJSON(t, func(p map[string]any) {
		firstExamMap(t, p)["start"] = timestamp
	})
	recorder = uploadViaHandler(t, handler, svc.cfg.Upload.Token, body)
	if recorder.Code != http.StatusBadRequest {
		t.Fatalf("应拒绝非法时间: %d", recorder.Code)
	}
	if strings.Contains(recorder.Body.String(), timestamp) {
		t.Fatalf("错误响应不得回显请求时间戳: %s", recorder.Body.String())
	}
}

func TestUploadAtomicWritePreservesLastGoodSnapshot(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	token := svc.cfg.Upload.Token
	if recorder := uploadViaHandler(t, handler, token, payloadJSON(t, nil)); recorder.Code != 200 {
		t.Fatalf("准备快照失败: %d", recorder.Code)
	}
	before, err := os.ReadFile(svc.cfg.State.Cache)
	if err != nil {
		t.Fatalf("读取缓存: %v", err)
	}
	if err := os.Mkdir(svc.cfg.State.Cache+".tmp", 0o755); err != nil {
		t.Fatalf("制造不可写临时路径: %v", err)
	}
	changed := payloadJSON(t, func(p map[string]any) { firstLessonMap(t, p)["name"] = "新课程" })
	recorder := uploadViaHandler(t, handler, token, changed)
	if recorder.Code != http.StatusInternalServerError {
		t.Fatalf("落盘失败应返回 500，得到 %d", recorder.Code)
	}
	after, err := os.ReadFile(svc.cfg.State.Cache)
	if err != nil || !bytes.Equal(before, after) {
		t.Fatalf("落盘失败必须保留最后有效快照: %v", err)
	}
	if err := os.Remove(svc.cfg.State.Cache + ".tmp"); err != nil {
		t.Fatalf("恢复可写路径: %v", err)
	}
	recorder = uploadViaHandler(t, handler, token, changed)
	if recorder.Code != 200 || !changedFlag(t, recorder) {
		t.Fatalf("恢复后上传应成功: %d %s", recorder.Code, recorder.Body.String())
	}
}

func TestUploadReplacesCorruptOldCache(t *testing.T) {
	svc := testService(t)
	if err := os.WriteFile(svc.cfg.State.Cache, []byte("{broken"), 0o600); err != nil {
		t.Fatalf("写坏缓存: %v", err)
	}
	recorder := uploadViaHandler(t, svc.uploadHandler(), svc.cfg.Upload.Token, payloadJSON(t, nil))
	if recorder.Code != http.StatusOK || !changedFlag(t, recorder) {
		t.Fatalf("坏缓存应可被有效上传替换: %d %s", recorder.Code, recorder.Body.String())
	}
	snapshot, err := svc.Snapshot()
	if err != nil || snapshot == nil || len(snapshot.Lessons) != 1 {
		t.Fatalf("替换后的快照无效: %+v %v", snapshot, err)
	}
}

func TestLegacyDiskJSONCompatibility(t *testing.T) {
	svc := testService(t)
	legacy := map[string]any{
		"term":        "202501",
		"term_label":  "2025-2026 第一学期",
		"start_date":  "2025-09-08",
		"total_weeks": 18,
		"lessons": []any{map[string]any{
			"id": "L1", "name": "高等数学", "teacher": "", "room": "教3-201",
			"weekday": 1, "start_period": 1, "end_period": 2, "weeks": []any{1, 2},
		}},
		"exams": []any{map[string]any{
			"id": "E1", "course": "大学物理", "room": "教2-101",
			"start": "2026-01-12T09:00:00+08:00", "end": "2026-01-12T11:00:00+08:00",
		}},
		"fetched_at":            "2025-09-08T08:00:00+08:00",
		"source":                "jxfw",
		"lessons_fetched_at":    "2025-09-08T08:00:00+08:00",
		"exams_fetched_at":      "2025-09-08T08:00:00+08:00",
		"start_date_fetched_at": "2025-09-08T08:00:00+08:00",
	}
	raw, err := json.Marshal(legacy)
	if err != nil {
		t.Fatalf("序列化旧缓存: %v", err)
	}
	if err := os.WriteFile(svc.cfg.State.Cache, raw, 0o600); err != nil {
		t.Fatalf("写旧缓存: %v", err)
	}
	snapshot, err := svc.Snapshot()
	if err != nil || snapshot == nil || snapshot.Term != "202501" || len(snapshot.Lessons) != 1 || len(snapshot.Exams) != 1 {
		t.Fatalf("应兼容旧磁盘 JSON: %+v %v", snapshot, err)
	}
	if _, err := svc.Status(); err != nil {
		t.Fatalf("旧缓存应可用于状态查询: %v", err)
	}
	body := payloadJSON(t, func(p map[string]any) {
		p["term"] = "202501"
		p["term_label"] = "2025-2026 第一学期"
		p["start_date"] = "2025-09-08"
		p["total_weeks"] = 18
		p["lessons"] = []any{map[string]any{
			"id": "L1", "name": "高等数学", "room": "教3-201",
			"weekday": 1, "start_period": 1, "end_period": 2, "weeks": []any{1, 2},
		}}
		p["exams"] = []any{map[string]any{
			"id": "E1", "course": "大学物理", "room": "教2-101",
			"start": "2026-01-12T09:00:00+08:00", "end": "2026-01-12T11:00:00+08:00",
		}}
	})
	recorder := uploadViaHandler(t, svc.uploadHandler(), svc.cfg.Upload.Token, body)
	if recorder.Code != http.StatusOK || changedFlag(t, recorder) {
		t.Fatalf("旧缓存同内容上传不应视为变化: %d %s", recorder.Code, recorder.Body.String())
	}
}

func TestUploadConcurrentSerializationAndDedup(t *testing.T) {
	svc := testService(t)
	handler := svc.uploadHandler()
	token := svc.cfg.Upload.Token
	body := payloadJSON(t, nil)

	const concurrency = 8
	codes := make([]int, concurrency)
	changed := make([]bool, concurrency)
	var wg sync.WaitGroup
	for index := 0; index < concurrency; index++ {
		wg.Add(1)
		go func(index int) {
			defer wg.Done()
			recorder := uploadViaHandler(t, handler, token, body)
			codes[index] = recorder.Code
			if recorder.Code == http.StatusOK {
				changed[index] = changedFlag(t, recorder)
			}
		}(index)
	}
	wg.Wait()
	trueCount := 0
	for index := 0; index < concurrency; index++ {
		if codes[index] != http.StatusOK {
			t.Fatalf("并发上传状态码错误: %v", codes)
		}
		if changed[index] {
			trueCount++
		}
	}
	if trueCount != 1 {
		t.Fatalf("并发重复上传应只有一次 changed=true: %v", changed)
	}

	// 并发不同内容也必须保持整个文件原子、有效，不能出现半写入混合状态。
	bodies := make([][]byte, concurrency)
	for index := 0; index < concurrency; index++ {
		i := index
		bodies[index] = payloadJSON(t, func(p map[string]any) {
			p["term"] = "term-" + string(rune('A'+i))
			firstLessonMap(t, p)["id"] = "L" + string(rune('A'+i))
		})
	}
	for index := 0; index < concurrency; index++ {
		wg.Add(1)
		go func(index int) {
			defer wg.Done()
			recorder := uploadViaHandler(t, handler, token, bodies[index])
			if recorder.Code != http.StatusOK {
				t.Errorf("并发上传失败: %d %s", recorder.Code, recorder.Body.String())
			}
		}(index)
	}
	wg.Wait()
	snapshot, err := svc.Snapshot()
	if err != nil || snapshot == nil {
		t.Fatalf("并发上传后快照损坏: %+v %v", snapshot, err)
	}
	validTerm := false
	for index := 0; index < concurrency; index++ {
		if snapshot.Term == "term-"+string(rune('A'+index)) &&
			len(snapshot.Lessons) == 1 && snapshot.Lessons[0].ID == "L"+string(rune('A'+index)) {
			validTerm = true
		}
	}
	if !validTerm || len(snapshot.Exams) != 1 {
		t.Fatalf("并发写入出现了混合/丢失数据: %+v", snapshot)
	}
}

func TestRunStartsProtectedServerPushesAndShutsDownGracefully(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("找空闲端口: %v", err)
	}
	addr := listener.Addr().String()
	_ = listener.Close()

	loc := time.FixedZone("CST", 8*3600)
	now := time.Date(2026, 1, 5, 10, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Upload.Listen = addr
	cfg.Schedule.Times = []string{"21:00"}
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return now }, pusher)

	ctx, cancel := context.WithCancel(context.Background())
	runDone := make(chan error, 1)
	go func() {
		runDone <- svc.Run(ctx)
	}()

	client := &http.Client{Timeout: 500 * time.Millisecond}
	baseURL := "http://" + addr
	deadline := time.Now().Add(2 * time.Second)
	ready := false
	for time.Now().Before(deadline) {
		request, _ := http.NewRequest(http.MethodGet, baseURL+"/v1/timetable", nil)
		response, err := client.Do(request)
		if err == nil {
			_ = response.Body.Close()
			if response.StatusCode == http.StatusMethodNotAllowed {
				ready = true
				break
			}
		}
		time.Sleep(20 * time.Millisecond)
	}
	if !ready {
		cancel()
		<-runDone
		t.Fatal("上传 HTTP 服务未启动")
	}

	put := func(body []byte, token string) (*http.Response, []byte) {
		t.Helper()
		request, err := http.NewRequest(http.MethodPut, baseURL+"/v1/timetable", bytes.NewReader(body))
		if err != nil {
			t.Fatalf("构造请求: %v", err)
		}
		request.Header.Set("Content-Type", "application/json")
		if token != "" {
			request.Header.Set("Authorization", "Bearer "+token)
		}
		response, err := client.Do(request)
		if err != nil {
			t.Fatalf("请求失败: %v", err)
		}
		defer response.Body.Close()
		raw, _ := io.ReadAll(response.Body)
		return response, raw
	}

	unauthorized, _ := put(payloadJSON(t, nil), "wrong-token-0123456789")
	if unauthorized.StatusCode != http.StatusUnauthorized {
		t.Fatalf("Run 接口应鉴权: %d", unauthorized.StatusCode)
	}
	response, raw := put(payloadJSON(t, nil), cfg.Upload.Token)
	if response.StatusCode != http.StatusOK || !strings.Contains(string(raw), `"changed":true`) {
		t.Fatalf("上传应成功: %d %s", response.StatusCode, raw)
	}

	pushDeadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(pushDeadline) {
		if attempts, successes := pusher.counts(); attempts == 1 && successes == 1 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("上传变化应尽快触发一次推送: %d/%d", attempts, successes)
	}

	response, raw = put(payloadJSON(t, nil), cfg.Upload.Token)
	if response.StatusCode != http.StatusOK || !strings.Contains(string(raw), `"changed":false`) {
		t.Fatalf("重复上传应返回 changed=false: %d %s", response.StatusCode, raw)
	}
	time.Sleep(150 * time.Millisecond)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("重复上传不得触发重复推送: %d/%d", attempts, successes)
	}

	cancel()
	select {
	case err := <-runDone:
		if err != nil {
			t.Fatalf("优雅退出应返回 nil: %v", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Run 未优雅退出")
	}
	if _, err := client.Get(baseURL + "/v1/timetable"); err == nil {
		t.Fatal("退出后 HTTP 服务应关闭")
	}
}

func TestRunRejectsMissingUploadToken(t *testing.T) {
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Upload.Token = ""
	svc, err := New(cfg, testLogger())
	if err != nil {
		t.Fatalf("创建服务失败: %v", err)
	}
	if err := svc.Run(context.Background()); err == nil {
		t.Fatal("缺少 upload token 时 Run 应返回错误")
	}
}

func TestPushWithoutSnapshotSkipsRemote(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	now := time.Date(2026, 1, 5, 10, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return now }, pusher)
	result, err := svc.Push(context.Background(), now, PushOptions{})
	if err != nil || result == nil || result.Pushed || !result.Skipped {
		t.Fatalf("无学期表应跳过而不是推送空卡: %+v %v", result, err)
	}
	if attempts, successes := pusher.counts(); attempts != 0 || successes != 0 {
		t.Fatalf("无学期表不得请求远端: %d/%d", attempts, successes)
	}
	if _, err := os.Stat(filepath.Join(dir, "state.json")); !os.IsNotExist(err) {
		t.Fatalf("无学期表跳过不应写状态: %v", err)
	}
	if _, err := store.LoadSnapshot(cfg.State.Cache); err != nil {
		t.Fatalf("读取空缓存: %v", err)
	}
}
