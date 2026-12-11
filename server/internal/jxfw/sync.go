package jxfw

import (
	"context"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/model"
)

// SyncOptions controls one timetable sync.
type SyncOptions struct {
	// Term is the jxfw term code; empty means derive it from Now.
	Term string
	// StartDate overrides the detected term start (yyyy-mm-dd).
	StartDate string
	// Now is the reference time; zero means time.Now.
	Now time.Time
	// Location is the school timezone.
	Location *time.Location
}

// Result is a synced snapshot plus non-fatal problems.
type Result struct {
	Snapshot *model.Snapshot
	Warnings []string
}

// Sync logs in, reads the timetable and the exam plan, and builds a snapshot.
func Sync(ctx context.Context, session *Session, opt SyncOptions) (*Result, error) {
	now := opt.Now
	if now.IsZero() {
		now = time.Now()
	}
	loc := opt.Location
	if loc == nil {
		loc = time.Local
	}
	term, err := ResolveTerm(opt.Term, now.In(loc))
	if err != nil {
		return nil, err
	}
	client := NewClient(session)
	rawLessons, err := client.FetchAllLessons(ctx, term)
	if err != nil {
		return nil, err
	}
	if len(rawLessons) == 0 {
		return nil, failf(KindProtocol, "教务系统未返回 %s 的课表，可能尚未发布", term)
	}

	lessons := buildLessons(term, rawLessons)
	if len(lessons) == 0 {
		return nil, failf(KindProtocol, "课表数据为空或格式无法解析")
	}

	warnings := make([]string, 0, 2)
	startDate := strings.TrimSpace(opt.StartDate)
	if startDate == "" {
		if days, err := client.FetchWeekDays(ctx, term, 1); err == nil {
			startDate = FirstMonday(days)
		} else {
			warnings = append(warnings, "读取第 1 周日期失败: "+err.Error())
		}
	}

	exams := make([]model.Exam, 0, 8)
	if rawExams, err := client.FetchExams(ctx, term); err != nil {
		warnings = append(warnings, "考试同步失败: "+err.Error())
	} else {
		for _, raw := range rawExams {
			if exam, ok := buildExam(term, raw, loc); ok {
				exams = append(exams, exam)
			}
		}
	}

	if startDate == "" {
		startDate = inferStartDate(exams, loc)
		if startDate != "" {
			warnings = append(warnings, "第 1 周日期缺失，已按考试周次推算学期开始日期")
		}
	}

	totalWeeks := 0
	for _, lesson := range lessons {
		for _, week := range lesson.Weeks {
			if week > totalWeeks && week <= 30 {
				totalWeeks = week
			}
		}
	}
	if totalWeeks == 0 {
		totalWeeks = 20
	}

	sort.Slice(lessons, func(i, j int) bool {
		if lessons[i].Weekday != lessons[j].Weekday {
			return lessons[i].Weekday < lessons[j].Weekday
		}
		if lessons[i].StartPeriod != lessons[j].StartPeriod {
			return lessons[i].StartPeriod < lessons[j].StartPeriod
		}
		return lessons[i].Name < lessons[j].Name
	})
	sort.Slice(exams, func(i, j int) bool { return exams[i].Start.Before(exams[j].Start) })

	return &Result{
		Snapshot: &model.Snapshot{
			Term:       term,
			TermLabel:  TermLabel(term),
			StartDate:  startDate,
			TotalWeeks: totalWeeks,
			Lessons:    lessons,
			Exams:      exams,
			FetchedAt:  now,
			Source:     "jxfw",
		},
		Warnings: warnings,
	}, nil
}

func buildLessons(term string, rawLessons []LessonRaw) []model.Lesson {
	seen := map[string]bool{}
	out := make([]model.Lesson, 0, len(rawLessons))
	for _, raw := range rawLessons {
		name := NormalizeCourseName(raw.Kcmc)
		if name == "" {
			continue
		}
		periods := Periods(raw.Jcdm2)
		weeks := Weeks(raw.Zcs)
		weekday, err := strconv.Atoi(strings.TrimSpace(raw.Xq))
		if err != nil || weekday < 1 || weekday > 7 || len(periods) == 0 || len(weeks) == 0 {
			continue
		}
		slot := strings.Join([]string{
			strconv.Itoa(weekday),
			strconv.Itoa(periods[0]),
			strconv.Itoa(periods[len(periods)-1]),
		}, "-")
		key := strings.TrimSpace(raw.Kcrwdm)
		if key == "" {
			key = name
		}
		id := "jxfw:" + term + ":" + key + "-" + slot
		if seen[id] {
			continue
		}
		seen[id] = true
		out = append(out, model.Lesson{
			ID:          id,
			Name:        name,
			Teacher:     cleanTeacherList(raw.Teaxms),
			Room:        NormalizeRoom(raw.Jxcdmcs),
			Weekday:     weekday,
			StartPeriod: periods[0],
			EndPeriod:   periods[len(periods)-1],
			Weeks:       weeks,
			Content:     CleanContent(raw.Sknrjj),
			Note:        strings.TrimSpace(raw.Jxbmc),
		})
	}
	return out
}

func buildExam(term string, raw ExamRaw, loc *time.Location) (model.Exam, bool) {
	course := strings.TrimSpace(raw.Kcmc)
	if course == "" || strings.TrimSpace(raw.Ksrcdm) == "" {
		return model.Exam{}, false
	}
	startClock, endClock, ok := ExamTimes(strings.TrimSpace(raw.Ksrq), strings.TrimSpace(raw.Kssj))
	if !ok {
		return model.Exam{}, false
	}
	start, ok := atClock(strings.TrimSpace(raw.Ksrq), startClock, loc)
	if !ok {
		return model.Exam{}, false
	}
	end, ok := atClock(strings.TrimSpace(raw.Ksrq), endClock, loc)
	if !ok || !end.After(start) {
		end = start.Add(2 * time.Hour)
	}
	note := strings.TrimSpace(raw.Ksaplxmc)
	if campus := strings.TrimSpace(raw.Xqmc); campus != "" {
		if note != "" {
			note += " · " + campus
		} else {
			note = campus
		}
	}
	week, _ := strconv.Atoi(strings.TrimSpace(raw.Zc))
	return model.Exam{
		ID:     "jxfw-exam:" + term + ":" + strings.TrimSpace(raw.Ksrcdm),
		Course: course,
		Start:  start,
		End:    end,
		Room:   strings.TrimSpace(raw.Kscdmc),
		Note:   note,
		Week:   week,
	}, true
}

func atClock(date, clock string, loc *time.Location) (time.Time, bool) {
	day, ok := parseDateParts(date, loc)
	if !ok {
		return time.Time{}, false
	}
	parts := strings.Split(clock, ":")
	if len(parts) != 2 {
		return time.Time{}, false
	}
	hour, err1 := strconv.Atoi(parts[0])
	minute, err2 := strconv.Atoi(parts[1])
	if err1 != nil || err2 != nil || hour < 0 || hour > 23 || minute < 0 || minute > 59 {
		return time.Time{}, false
	}
	return time.Date(day.Year(), day.Month(), day.Day(), hour, minute, 0, 0, loc), true
}

func parseDateParts(value string, loc *time.Location) (time.Time, bool) {
	if !datePattern.MatchString(value) {
		return time.Time{}, false
	}
	parsed, err := time.ParseInLocation("2006-01-02", value, loc)
	if err != nil {
		return time.Time{}, false
	}
	return parsed, true
}

// inferStartDate derives the term Monday from exams that carry a week number.
//
// jxfw's `getKbRq` page is not always available; an exam in week 18 dated
// Monday 2026-01-12 pins week 1 to 2025-09-08 just as well.
func inferStartDate(exams []model.Exam, loc *time.Location) string {
	counts := map[string]int{}
	for _, exam := range exams {
		if exam.Week < 1 || exam.Week > 30 || exam.Start.IsZero() {
			continue
		}
		monday := mondayOf(exam.Start.In(loc))
		start := monday.AddDate(0, 0, -7*(exam.Week-1))
		counts[start.Format("2006-01-02")]++
	}
	best, bestCount := "", 0
	for date, count := range counts {
		if count > bestCount || (count == bestCount && (best == "" || date < best)) {
			best, bestCount = date, count
		}
	}
	return best
}

func mondayOf(date time.Time) time.Time {
	offset := (int(date.Weekday()) + 6) % 7
	return time.Date(date.Year(), date.Month(), date.Day()-offset, 0, 0, 0, 0, date.Location())
}

// cleanTeacherList turns jxfw's comma separated teacher names into `A / B`.
func cleanTeacherList(value string) string {
	cleaned := CleanTeacher(value)
	cleaned = strings.NewReplacer("，", ",", "、", ",").Replace(cleaned)
	parts := make([]string, 0, 2)
	for _, part := range strings.Split(cleaned, ",") {
		if trimmed := strings.TrimSpace(part); trimmed != "" {
			parts = append(parts, trimmed)
		}
	}
	return strings.Join(parts, " / ")
}
