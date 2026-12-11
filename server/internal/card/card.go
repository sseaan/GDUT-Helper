// Package card turns a snapshot into the fixed Quote/0 view.
package card

import (
	"fmt"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
	"github.com/sseaan/GDUT-Helper/server/internal/engine"
	"github.com/sseaan/GDUT-Helper/server/internal/holiday"
	"github.com/sseaan/GDUT-Helper/server/internal/model"
)

// Input is one render request.
type Input struct {
	Snapshot       *model.Snapshot
	Holidays       *holiday.Table
	Now            time.Time
	Loc            *time.Location
	MaxCourses     int
	ShowUpdate     bool
	DeriveVacation bool
	Font           string
}

// Build assembles the view. It never returns nil.
func Build(in Input) canvas.View {
	loc := in.Loc
	if loc == nil {
		loc = time.Local
	}
	now := in.Now
	if now.IsZero() {
		now = time.Now()
	}
	now = now.In(loc)
	maxCourses := in.MaxCourses
	if maxCourses <= 0 {
		maxCourses = 3
	}

	view := canvas.View{
		Date:    engine.MonthDay(now),
		Weekday: engine.WeekdayCN(now),
		Week:    engine.WeekLabel(in.Snapshot, now, loc),
		Font:    in.Font,
	}
	if in.ShowUpdate {
		view.UpdatedAt = now.Format("15:04")
	}

	occurrences := engine.CoursesOn(in.Snapshot, now, loc)
	for index, occurrence := range occurrences {
		if index >= maxCourses {
			view.Extra = len(occurrences) - maxCourses
			break
		}
		view.Courses = append(view.Courses, canvas.CourseRow{
			Time: occurrence.StartClock,
			Name: occurrence.Lesson.Name,
			Room: occurrence.Lesson.Room,
		})
	}
	view.EmptyHint = emptyHint(in.Snapshot, now, loc)
	view.Exam = examRow(in.Snapshot, now, loc)
	view.Holiday = holidayRow(in, now, loc)
	return view
}

func emptyHint(snapshot *model.Snapshot, now time.Time, loc *time.Location) string {
	if snapshot == nil {
		return "尚未同步课表"
	}
	if snapshot.StartDate == "" {
		return "开学日期未知 · 请重新同步"
	}
	week := engine.WeekOf(snapshot.StartDate, now, loc)
	if week < 1 {
		if start, ok := engine.ParseDate(snapshot.StartDate, loc); ok {
			return fmt.Sprintf("学期未开始 · 开学 %s", engine.MonthDay(start))
		}
	}
	if week > snapshot.TotalWeeks {
		return "学期已结束 · 假期中"
	}
	next, date, ok := engine.NextCourseDay(snapshot, now, loc, 7)
	if !ok {
		return "今日无课 · 本周无课"
	}
	return fmt.Sprintf("今日无课 · %s %s %s", dayLabel(now, date, loc), next.StartClock, next.Lesson.Name)
}

func examRow(snapshot *model.Snapshot, now time.Time, loc *time.Location) *canvas.ExamRow {
	exam := engine.NextExam(snapshot, now)
	if exam == nil {
		return nil
	}
	start := exam.Start.In(loc)
	when := fmt.Sprintf("%s %s", engine.MonthDay(start), start.Format("15:04"))
	return &canvas.ExamRow{Title: exam.Course, When: when, Room: exam.Room}
}

// holidayRow picks the nearest holiday: a configured range from
// holidays.yaml, or the vacation that starts after the term's last commitment.
func holidayRow(in Input, now time.Time, loc *time.Location) *canvas.HolidayRow {
	type candidate struct {
		name   string
		start  time.Time
		end    time.Time
		hasEnd bool
		active bool
	}
	var best *candidate
	if upcoming := in.Holidays.Next(now, loc); upcoming != nil {
		best = &candidate{
			name: upcoming.Name, start: dayOf(upcoming.Start, loc), end: dayOf(upcoming.End, loc),
			hasEnd: true, active: upcoming.Active,
		}
	}
	if in.DeriveVacation {
		if last, ok := engine.LastActivity(in.Snapshot, loc); ok {
			start := dayOf(last, loc)
			active := !dayOf(now, loc).Before(start)
			if best == nil || (!best.active && start.Before(best.start)) {
				name := "假期"
				if in.Snapshot != nil {
					name = engine.VacationName(in.Snapshot.Term)
				}
				best = &candidate{name: name, start: start, active: active}
			}
		}
	}
	if best == nil {
		return nil
	}
	row := &canvas.HolidayRow{Name: best.name}
	switch {
	case best.active && best.hasEnd:
		row.When = "至 " + engine.MonthDay(best.end)
		row.Note = countdown(engine.DaysBetween(now, best.end), true)
	case best.active:
		row.When = engine.MonthDay(best.start) + " 起"
		if days := engine.DaysBetween(best.start, now); days > 0 {
			row.Note = fmt.Sprintf("已放假 %d 天", days)
		} else {
			row.Note = "今天开始"
		}
	default:
		row.When = engine.MonthDay(best.start) + " 起"
		row.Note = countdown(engine.DaysBetween(now, best.start), false)
	}
	return row
}

func dayOf(value time.Time, loc *time.Location) time.Time {
	local := value.In(loc)
	return time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, loc)
}

func countdown(days int, active bool) string {
	if active {
		switch days {
		case 0:
			return "今天最后一天"
		case 1:
			return "还剩 1 天"
		default:
			return fmt.Sprintf("还剩 %d 天", days)
		}
	}
	switch days {
	case 0:
		return "今天开始"
	case 1:
		return "明天开始"
	default:
		return fmt.Sprintf("%d 天后", days)
	}
}

func dayLabel(from, target time.Time, loc *time.Location) string {
	switch engine.DaysBetween(from, target) {
	case 0:
		return "今天"
	case 1:
		return "明天"
	case 2:
		return "后天"
	default:
		return engine.WeekdayCN(target.In(loc))
	}
}
