package jxfw

import (
	"encoding/json"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// LessonRaw is one row of the all-semester timetable payload (`var kbxx`).
type LessonRaw struct {
	Kcmc    string `json:"kcmc"`
	Kcbh    string `json:"kcbh"`
	Jxbmc   string `json:"jxbmc"`
	Jcdm2   string `json:"jcdm2"`
	Zcs     string `json:"zcs"`
	Xq      string `json:"xq"`
	Jxcdmcs string `json:"jxcdmcs"`
	Teaxms  string `json:"teaxms"`
	Kcrwdm  string `json:"kcrwdm"`
	Sknrjj  string `json:"sknrjj"`
}

// ExamRaw is one row of the exam plan payload.
type ExamRaw struct {
	Ksrcdm   string `json:"ksrcdm"`
	Kcmc     string `json:"kcmc"`
	Kcbh     string `json:"kcbh"`
	Ksrq     string `json:"ksrq"`
	Kssj     string `json:"kssj"`
	Zc       string `json:"zc"`
	Xq       string `json:"xq"`
	Jcdm2    string `json:"jcdm2"`
	Kscdmc   string `json:"kscdmc"`
	Xqmc     string `json:"xqmc"`
	Ksaplxmc string `json:"ksaplxmc"`
	Jkteaxms string `json:"jkteaxms"`
}

// WeekDay is one calendar day of a weekly timetable payload.
type WeekDay struct {
	Rq   string `json:"rq"`
	Xq   string `json:"xq"`
	Xqmc string `json:"xqmc"`
}

var (
	datePattern  = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)
	htmlTag      = regexp.MustCompile(`<[^>]*>`)
	bracket      = regexp.MustCompile(`\[[^\]]*\]`)
	peName       = regexp.MustCompile(`^体育[（(]\d+[)）]$`)
	whitespace   = regexp.MustCompile(`\s+`)
	entityNumber = regexp.MustCompile(`&#(\d+);`)
)

// ParseLessons extracts the `var kbxx = [...]` array from the timetable page.
//
// A JSON decoder is used instead of a regex so nested arrays and trailing HTML
// cannot truncate the payload.
func ParseLessons(page string) ([]LessonRaw, error) {
	index := strings.Index(page, "var kbxx")
	if index < 0 {
		return nil, nil
	}
	rest := page[index:]
	equals := strings.Index(rest, "=")
	if equals < 0 {
		return nil, nil
	}
	decoder := json.NewDecoder(strings.NewReader(rest[equals+1:]))
	var raw []LessonRaw
	if err := decoder.Decode(&raw); err != nil {
		return nil, failf(KindProtocol, "课表数据解析失败: %v", err)
	}
	return raw, nil
}

// ParseExams decodes the exam plan envelope.
func ParseExams(body string) ([]ExamRaw, error) {
	var envelope struct {
		Rows []ExamRaw `json:"rows"`
	}
	if err := json.Unmarshal([]byte(body), &envelope); err != nil {
		return nil, failf(KindProtocol, "考试数据解析失败: %v", err)
	}
	return envelope.Rows, nil
}

// ParseWeekDays decodes the day list of a weekly timetable payload.
//
// jxfw answers `[[lessons...],[days...]]` or `{"data":[[...],[...]]}`
// depending on the endpoint version.
func ParseWeekDays(body string) ([]WeekDay, error) {
	trimmed := strings.TrimSpace(body)
	var layers []json.RawMessage
	if strings.HasPrefix(trimmed, "{") {
		var envelope struct {
			Data []json.RawMessage `json:"data"`
		}
		if err := json.Unmarshal([]byte(trimmed), &envelope); err != nil {
			return nil, failf(KindProtocol, "周课表数据解析失败: %v", err)
		}
		layers = envelope.Data
	} else {
		if err := json.Unmarshal([]byte(trimmed), &layers); err != nil {
			return nil, failf(KindProtocol, "周课表数据解析失败: %v", err)
		}
	}
	if len(layers) < 2 {
		return nil, nil
	}
	var days []WeekDay
	if err := json.Unmarshal(layers[1], &days); err != nil {
		return nil, nil
	}
	return days, nil
}

// FirstMonday returns the yyyy-mm-dd of the first Monday in the week payload.
func FirstMonday(days []WeekDay) string {
	for _, day := range days {
		weekday := day.Xq
		if weekday == "" {
			weekday = day.Xqmc
		}
		if weekday == "1" && datePattern.MatchString(day.Rq) {
			return day.Rq
		}
	}
	return ""
}

// Periods parses `jcdm2` (节次) into 1..12.
func Periods(text string) []int { return NumberList(text, 1, 12) }

// Weeks parses `zcs` (周次) into 1..30.
func Weeks(text string) []int { return NumberList(text, 1, 30) }

// NumberList accepts "01,02" and "01-04" forms, returning sorted unique values.
func NumberList(text string, min, max int) []int {
	seen := map[int]bool{}
	for _, part := range strings.Split(text, ",") {
		token := strings.TrimSpace(part)
		if token == "" {
			continue
		}
		startText, endText := token, token
		if dash := strings.Index(token, "-"); dash > 0 {
			startText = token[:dash]
			endText = token[dash+1:]
		}
		start, err1 := strconv.Atoi(strings.TrimSpace(startText))
		end, err2 := strconv.Atoi(strings.TrimSpace(endText))
		if err1 != nil || err2 != nil {
			continue
		}
		if start > end {
			start, end = end, start
		}
		for value := start; value <= end; value++ {
			if value >= min && value <= max {
				seen[value] = true
			}
		}
	}
	out := make([]int, 0, len(seen))
	for value := range seen {
		out = append(out, value)
	}
	sort.Ints(out)
	return out
}

// CleanTeacher drops the `[主]` style markers jxfw adds to names.
func CleanTeacher(text string) string {
	return strings.TrimSpace(bracket.ReplaceAllString(text, ""))
}

// NormalizeRoom dedupes and sorts a comma separated room list.
func NormalizeRoom(text string) string {
	seen := map[string]bool{}
	rooms := make([]string, 0, 2)
	for _, part := range strings.Split(text, ",") {
		room := strings.TrimSpace(part)
		if room == "" || seen[room] {
			continue
		}
		seen[room] = true
		rooms = append(rooms, room)
	}
	sort.Strings(rooms)
	return strings.Join(rooms, " / ")
}

// NormalizeCourseName removes the PE class sequence: 体育（1）→ 体育.
func NormalizeCourseName(name string) string {
	trimmed := strings.TrimSpace(name)
	if peName.MatchString(trimmed) {
		return "体育"
	}
	return trimmed
}

// CleanContent strips HTML and decodes the entities jxfw emits in 授课内容.
func CleanContent(value string) string {
	// jxfw mixes literal tags and escaped ones depending on the page, so the
	// strip/unescape pair runs twice before entities are decoded.
	text := htmlTag.ReplaceAllString(value, " ")
	text = htmlUnescape(text)
	text = htmlTag.ReplaceAllString(text, " ")
	text = htmlUnescape(text)
	text = entityNumber.ReplaceAllStringFunc(text, func(match string) string {
		digits := strings.TrimSuffix(strings.TrimPrefix(match, "&#"), ";")
		code, err := strconv.Atoi(digits)
		if err != nil {
			return match
		}
		return string(rune(code))
	})
	return strings.TrimSpace(whitespace.ReplaceAllString(text, " "))
}

// ExamTimes splits `kssj` ("09:00--11:00") into start and end wall clocks.
func ExamTimes(date, span string) (string, string, bool) {
	if !datePattern.MatchString(date) {
		return "", "", false
	}
	parts := strings.Split(span, "--")
	if len(parts) == 1 {
		parts = strings.Split(span, "-")
	}
	if len(parts) == 0 {
		return "", "", false
	}
	start := strings.TrimSpace(parts[0])
	if start == "" {
		return "", "", false
	}
	end := start
	for _, candidate := range parts[1:] {
		if trimmed := strings.TrimSpace(candidate); trimmed != "" {
			end = trimmed
			break
		}
	}
	return start, end, true
}
