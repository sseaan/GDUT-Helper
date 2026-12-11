// Package engine answers the questions the e-paper card asks: which courses
// are on a day, which exam comes next, and how long the term still runs.
package engine

import (
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/model"
)

// PeriodTimes mirrors the app's DEFAULT_PERIOD_TIMES (12 slots).
var PeriodTimes = [][2]string{
	{"08:30", "09:15"},
	{"09:20", "10:05"},
	{"10:25", "11:10"},
	{"11:15", "12:00"},
	{"13:50", "14:35"},
	{"14:40", "15:25"},
	{"15:30", "16:15"},
	{"16:30", "17:15"},
	{"17:20", "18:05"},
	{"18:30", "19:15"},
	{"19:20", "20:05"},
	{"20:10", "20:55"},
}

// Occurrence is a lesson expanded onto one date.
type Occurrence struct {
	Lesson     model.Lesson
	StartClock string
	EndClock   string
}

// MondayOf returns the Monday of the week containing date, at midnight.
func MondayOf(date time.Time) time.Time {
	offset := (int(date.Weekday()) + 6) % 7
	return time.Date(date.Year(), date.Month(), date.Day()-offset, 0, 0, 0, 0, date.Location())
}

// ParseDate reads a yyyy-mm-dd string in loc.
func ParseDate(value string, loc *time.Location) (time.Time, bool) {
	if len(value) != 10 {
		return time.Time{}, false
	}
	parsed, err := time.ParseInLocation("2006-01-02", value, loc)
	if err != nil {
		return time.Time{}, false
	}
	return parsed, true
}

// WeekOf returns the 1-based semester week of date, or 0 when the start date is
// unknown.
func WeekOf(startDate string, date time.Time, loc *time.Location) int {
	start, ok := ParseDate(startDate, loc)
	if !ok {
		return 0
	}
	days := daysBetween(MondayOf(start), MondayOf(date))
	return days/7 + 1
}

// CoursesOn expands the lessons that actually meet on date.
func CoursesOn(snapshot *model.Snapshot, date time.Time, loc *time.Location) []Occurrence {
	if snapshot == nil {
		return nil
	}
	week := WeekOf(snapshot.StartDate, date, loc)
	if week < 1 || week > snapshot.TotalWeeks {
		return nil
	}
	weekday := ISOWeekday(date)
	out := make([]Occurrence, 0, 4)
	for _, lesson := range snapshot.Lessons {
		if lesson.Weekday != weekday || !containsInt(lesson.Weeks, week) {
			continue
		}
		out = append(out, Occurrence{
			Lesson:     lesson,
			StartClock: periodClock(lesson.StartPeriod, 0),
			EndClock:   periodClock(lesson.EndPeriod, 1),
		})
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Lesson.StartPeriod != out[j].Lesson.StartPeriod {
			return out[i].Lesson.StartPeriod < out[j].Lesson.StartPeriod
		}
		return out[i].Lesson.Name < out[j].Lesson.Name
	})
	return out
}

// NextExam returns the earliest exam that has not finished yet.
func NextExam(snapshot *model.Snapshot, now time.Time) *model.Exam {
	if snapshot == nil {
		return nil
	}
	var best *model.Exam
	for i := range snapshot.Exams {
		exam := snapshot.Exams[i]
		if exam.Start.IsZero() || !exam.End.After(now) {
			continue
		}
		if best == nil || exam.Start.Before(best.Start) {
			copied := exam
			best = &copied
		}
	}
	return best
}

// NextCourseDay finds the first course day after the given date, scanning up to
// maxDays days ahead. It is used for the "今日无课" hint.
func NextCourseDay(snapshot *model.Snapshot, from time.Time, loc *time.Location, maxDays int) (*Occurrence, time.Time, bool) {
	if snapshot == nil {
		return nil, time.Time{}, false
	}
	for offset := 1; offset <= maxDays; offset++ {
		date := time.Date(from.Year(), from.Month(), from.Day()+offset, 0, 0, 0, 0, loc)
		if courses := CoursesOn(snapshot, date, loc); len(courses) > 0 {
			first := courses[0]
			return &first, date, true
		}
	}
	return nil, time.Time{}, false
}

// DateForWeekDay resolves week + weekday to a calendar date.
func DateForWeekDay(startDate string, week, weekday int, loc *time.Location) (time.Time, bool) {
	start, ok := ParseDate(startDate, loc)
	if !ok || week < 1 || weekday < 1 || weekday > 7 {
		return time.Time{}, false
	}
	monday := MondayOf(start)
	return time.Date(monday.Year(), monday.Month(), monday.Day()+(week-1)*7+(weekday-1),
		0, 0, 0, 0, loc), true
}

// LastActivity is the end of the term's final commitment: the later of the last
// course occurrence and the last exam. The winter/summer holiday is what comes
// after it, not the nominal end of the teaching weeks.
func LastActivity(snapshot *model.Snapshot, loc *time.Location) (time.Time, bool) {
	if snapshot == nil {
		return time.Time{}, false
	}
	var last time.Time
	for _, exam := range snapshot.Exams {
		if end := exam.End.In(loc); end.After(last) {
			last = end
		}
	}
	for _, lesson := range snapshot.Lessons {
		week := 0
		for _, candidate := range lesson.Weeks {
			if candidate > week && candidate <= snapshot.TotalWeeks {
				week = candidate
			}
		}
		if week == 0 {
			continue
		}
		date, ok := DateForWeekDay(snapshot.StartDate, week, lesson.Weekday, loc)
		if !ok {
			continue
		}
		clock := periodClock(lesson.EndPeriod, 1)
		end, ok := atClock(date, clock, loc)
		if ok && end.After(last) {
			last = end
		}
	}
	return last, !last.IsZero()
}

// VacationName labels the holiday that follows the term.
func VacationName(term string) string {
	if len(term) == 6 && term[4:] == "02" {
		return "暑假"
	}
	return "寒假"
}

// WeekLabel renders the semester week for the card header.
func WeekLabel(snapshot *model.Snapshot, date time.Time, loc *time.Location) string {
	if snapshot == nil {
		return "未同步"
	}
	if snapshot.StartDate == "" {
		return "第 ? 周"
	}
	week := WeekOf(snapshot.StartDate, date, loc)
	switch {
	case week < 1:
		return "未开学"
	case week > snapshot.TotalWeeks:
		return "学期结束"
	default:
		return fmt.Sprintf("第%d周", week)
	}
}

// MonthDay renders 1/5.
func MonthDay(date time.Time) string {
	return fmt.Sprintf("%d/%d", int(date.Month()), date.Day())
}

// WeekdayCN renders 周一.
func WeekdayCN(date time.Time) string {
	names := [...]string{"周日", "周一", "周二", "周三", "周四", "周五", "周六"}
	return names[int(date.Weekday())]
}

// ISOWeekday maps Go's Sunday=0 to the app's Monday=1..Sunday=7.
func ISOWeekday(date time.Time) int {
	return (int(date.Weekday())+6)%7 + 1
}

// DaysBetween counts whole days from a to b, ignoring the clock.
func DaysBetween(a, b time.Time) int { return daysBetween(a, b) }

func daysBetween(a, b time.Time) int {
	ay, am, ad := a.Date()
	by, bm, bd := b.Date()
	start := time.Date(ay, am, ad, 0, 0, 0, 0, time.UTC)
	end := time.Date(by, bm, bd, 0, 0, 0, 0, time.UTC)
	return int(end.Sub(start).Hours() / 24)
}

func atClock(date time.Time, clock string, loc *time.Location) (time.Time, bool) {
	parts := strings.Split(clock, ":")
	if len(parts) != 2 {
		return time.Time{}, false
	}
	hour, err1 := strconv.Atoi(parts[0])
	minute, err2 := strconv.Atoi(parts[1])
	if err1 != nil || err2 != nil {
		return time.Time{}, false
	}
	return time.Date(date.Year(), date.Month(), date.Day(), hour, minute, 0, 0, loc), true
}

func periodClock(period, index int) string {
	if period < 1 || period > len(PeriodTimes) {
		return ""
	}
	return PeriodTimes[period-1][index]
}

func containsInt(values []int, target int) bool {
	for _, value := range values {
		if value == target {
			return true
		}
	}
	return false
}
