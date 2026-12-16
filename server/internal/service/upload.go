package service

import (
	"bytes"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/sseaan/GDUT-Helper/server/internal/model"
	"github.com/sseaan/GDUT-Helper/server/internal/store"
)

const (
	maxUploadBytes      = 2 << 20 // 2 MiB
	uploadReadTimeout   = 15 * time.Second
	uploadWriteTimeout  = 15 * time.Second
	uploadHeaderTimeout = 5 * time.Second
	uploadIdleTimeout   = 60 * time.Second
	uploadShutdownWait  = 5 * time.Second
)

// uploadPayload uses pointers so missing and null fields are distinguishable
// from explicit empty strings, zeroes and empty arrays.
type uploadPayload struct {
	Term       *string         `json:"term"`
	TermLabel  *string         `json:"term_label"`
	StartDate  *string         `json:"start_date"`
	TotalWeeks *int            `json:"total_weeks"`
	Lessons    *[]uploadLesson `json:"lessons"`
	Exams      *[]uploadExam   `json:"exams"`
}

type uploadLesson struct {
	ID          *string `json:"id"`
	Name        *string `json:"name"`
	Room        *string `json:"room"`
	Weekday     *int    `json:"weekday"`
	StartPeriod *int    `json:"start_period"`
	EndPeriod   *int    `json:"end_period"`
	Weeks       *[]int  `json:"weeks"`
}

type uploadExam struct {
	ID     *string `json:"id"`
	Course *string `json:"course"`
	Room   *string `json:"room"`
	Start  *string `json:"start"`
	End    *string `json:"end"`
}

func validStartDate(value string) bool {
	if len(value) != 10 {
		return false
	}
	parsed, err := time.Parse("2006-01-02", value)
	if err != nil {
		return false
	}
	return parsed.Format("2006-01-02") == value
}

func parseUploadSnapshot(body []byte, received time.Time) (*model.Snapshot, error) {
	if len(body) == 0 {
		return nil, errors.New("请求体为空")
	}
	if !utf8.Valid(body) {
		return nil, errors.New("请求体不是有效的 UTF-8")
	}
	decoder := json.NewDecoder(bytes.NewReader(body))
	decoder.DisallowUnknownFields()
	var payload uploadPayload
	if err := decoder.Decode(&payload); err != nil {
		return nil, errors.New("JSON 语法或字段非法")
	}
	var extra any
	if err := decoder.Decode(&extra); !errors.Is(err, io.EOF) {
		return nil, errors.New("JSON 末尾存在多余内容")
	}

	if payload.Term == nil || isBlank(*payload.Term) {
		return nil, errors.New("term 必须是非空字符串")
	}
	if payload.TermLabel == nil {
		return nil, errors.New("缺少 term_label")
	}
	if payload.StartDate == nil || !validStartDate(*payload.StartDate) {
		return nil, errors.New("start_date 必须是有效的 YYYY-MM-DD")
	}
	if payload.TotalWeeks == nil || *payload.TotalWeeks < 1 || *payload.TotalWeeks > 53 {
		return nil, errors.New("total_weeks 必须在 1..53 之间")
	}
	if payload.Lessons == nil {
		return nil, errors.New("lessons 必须显式存在")
	}
	if payload.Exams == nil {
		return nil, errors.New("exams 必须显式存在")
	}

	totalWeeks := *payload.TotalWeeks
	lessons := make([]model.Lesson, 0, len(*payload.Lessons))
	lessonIDs := map[string]bool{}
	for index, raw := range *payload.Lessons {
		if raw.ID == nil || raw.Name == nil || raw.Room == nil || raw.Weekday == nil ||
			raw.StartPeriod == nil || raw.EndPeriod == nil || raw.Weeks == nil {
			return nil, fmt.Errorf("lessons[%d] 缺少必填字段", index)
		}
		if isBlank(*raw.ID) {
			return nil, fmt.Errorf("lessons[%d].id 不能为空", index)
		}
		if isBlank(*raw.Name) {
			return nil, fmt.Errorf("lessons[%d].name 不能为空", index)
		}
		if lessonIDs[*raw.ID] {
			return nil, fmt.Errorf("lessons[%d].id 重复", index)
		}
		lessonIDs[*raw.ID] = true
		if *raw.Weekday < 1 || *raw.Weekday > 7 {
			return nil, fmt.Errorf("lessons[%d].weekday 必须在 1..7 之间", index)
		}
		if *raw.StartPeriod < 1 || *raw.StartPeriod > 12 {
			return nil, fmt.Errorf("lessons[%d].start_period 必须在 1..12 之间", index)
		}
		if *raw.EndPeriod < 1 || *raw.EndPeriod > 12 || *raw.EndPeriod < *raw.StartPeriod {
			return nil, fmt.Errorf("lessons[%d].end_period 必须在 1..12 且不小于 start_period", index)
		}
		if len(*raw.Weeks) == 0 {
			return nil, fmt.Errorf("lessons[%d].weeks 不能为空", index)
		}
		weeks := make([]int, 0, len(*raw.Weeks))
		seenWeeks := map[int]bool{}
		for _, week := range *raw.Weeks {
			if week < 1 || week > totalWeeks {
				return nil, fmt.Errorf("lessons[%d].weeks 包含非法周次", index)
			}
			if seenWeeks[week] {
				return nil, fmt.Errorf("lessons[%d].weeks 包含重复周次", index)
			}
			seenWeeks[week] = true
			weeks = append(weeks, week)
		}
		lessons = append(lessons, model.Lesson{
			ID:          *raw.ID,
			Name:        *raw.Name,
			Room:        *raw.Room,
			Weekday:     *raw.Weekday,
			StartPeriod: *raw.StartPeriod,
			EndPeriod:   *raw.EndPeriod,
			Weeks:       weeks,
		})
	}

	exams := make([]model.Exam, 0, len(*payload.Exams))
	examIDs := map[string]bool{}
	for index, raw := range *payload.Exams {
		if raw.ID == nil || raw.Course == nil || raw.Room == nil || raw.Start == nil || raw.End == nil {
			return nil, fmt.Errorf("exams[%d] 缺少必填字段", index)
		}
		if isBlank(*raw.ID) {
			return nil, fmt.Errorf("exams[%d].id 不能为空", index)
		}
		if isBlank(*raw.Course) {
			return nil, fmt.Errorf("exams[%d].course 不能为空", index)
		}
		if examIDs[*raw.ID] {
			return nil, fmt.Errorf("exams[%d].id 重复", index)
		}
		examIDs[*raw.ID] = true
		start, err := time.Parse(time.RFC3339, *raw.Start)
		if err != nil {
			return nil, fmt.Errorf("exams[%d].start 必须是 RFC3339", index)
		}
		end, err := time.Parse(time.RFC3339, *raw.End)
		if err != nil {
			return nil, fmt.Errorf("exams[%d].end 必须是 RFC3339", index)
		}
		if !end.After(start) {
			return nil, fmt.Errorf("exams[%d].end 必须晚于 start", index)
		}
		exams = append(exams, model.Exam{
			ID:     *raw.ID,
			Course: *raw.Course,
			Room:   *raw.Room,
			Start:  start,
			End:    end,
		})
	}

	return &model.Snapshot{
		Term:       *payload.Term,
		TermLabel:  *payload.TermLabel,
		StartDate:  *payload.StartDate,
		TotalWeeks: totalWeeks,
		Lessons:    lessons,
		Exams:      exams,
		FetchedAt:  received,
		Source:     "upload",
	}, nil
}

func isBlank(value string) bool {
	return strings.TrimSpace(value) == ""
}

func (s *Service) authorized(r *http.Request) bool {
	header := r.Header.Get("Authorization")
	const prefix = "Bearer "
	if len(header) <= len(prefix) || header[:len(prefix)] != prefix {
		return false
	}
	token := header[len(prefix):]
	expected := s.cfg.Upload.Token
	if expected == "" || token == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(token), []byte(expected)) == 1
}

func (s *Service) uploadHandler() http.Handler {
	return http.HandlerFunc(s.handleUpload)
}

func (s *Service) handleUpload(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/v1/timetable" {
		http.NotFound(w, r)
		return
	}
	if r.URL.RawQuery != "" {
		http.Error(w, "不支持的查询参数", http.StatusBadRequest)
		return
	}
	if r.Method != http.MethodPut {
		w.Header().Set("Allow", http.MethodPut)
		http.Error(w, "仅支持 PUT", http.StatusMethodNotAllowed)
		return
	}
	if !s.authorized(r) {
		w.Header().Set("WWW-Authenticate", "Bearer")
		http.Error(w, "未授权", http.StatusUnauthorized)
		return
	}
	mediaType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || mediaType != "application/json" {
		http.Error(w, "Content-Type 必须是 application/json", http.StatusUnsupportedMediaType)
		return
	}
	if r.ContentLength > maxUploadBytes {
		http.Error(w, "请求体超过 2 MiB", http.StatusRequestEntityTooLarge)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadBytes)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			http.Error(w, "请求体超过 2 MiB", http.StatusRequestEntityTooLarge)
			return
		}
		var netErr net.Error
		if errors.As(err, &netErr) && netErr.Timeout() {
			http.Error(w, "读取请求超时", http.StatusRequestTimeout)
			return
		}
		http.Error(w, "读取请求失败", http.StatusBadRequest)
		return
	}
	incoming, err := parseUploadSnapshot(body, s.currentTime())
	if err != nil {
		http.Error(w, "学期表无效: "+err.Error(), http.StatusBadRequest)
		return
	}

	s.uploadMu.Lock()
	defer s.uploadMu.Unlock()
	current, loadErr := store.LoadSnapshot(s.cfg.State.Cache)
	if loadErr != nil {
		s.log.Warn("读取旧学期表失败，将用新上传替换", "err", loadErr)
		current = nil
	}
	changed := current == nil || snapshotHash(current) != snapshotHash(incoming)
	// Every accepted upload refreshes the server-side received timestamp, but
	// only a content change wakes the scheduler.
	if err := store.SaveSnapshot(s.cfg.State.Cache, incoming); err != nil {
		s.log.Warn("保存学期表失败", "err", err)
		http.Error(w, "保存学期表失败", http.StatusInternalServerError)
		return
	}
	if changed {
		s.log.Info("已接收学期表", "lessons", len(incoming.Lessons), "exams", len(incoming.Exams))
		s.signalWake()
	}
	raw, _ := json.Marshal(struct {
		Changed bool `json:"changed"`
	}{Changed: changed})
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(raw)
}

func (s *Service) signalWake() {
	if s.wake == nil {
		return
	}
	select {
	case s.wake <- struct{}{}:
	default:
	}
}
