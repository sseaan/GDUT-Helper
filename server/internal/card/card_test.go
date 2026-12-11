package card

import (
	"strings"
	"testing"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/holiday"
	"github.com/sseaan/GDUT-Helper/server/internal/model"
)

func mustLoc(t *testing.T) *time.Location {
	t.Helper()
	loc, err := time.LoadLocation("Asia/Shanghai")
	if err != nil {
		t.Fatalf("加载时区: %v", err)
	}
	return loc
}

func snapshot(t *testing.T) *model.Snapshot {
	t.Helper()
	examStart := time.Date(2026, 1, 12, 9, 0, 0, 0, mustLoc(t))
	return &model.Snapshot{
		Term:       "202501",
		StartDate:  "2025-09-08",
		TotalWeeks: 18,
		Lessons: []model.Lesson{
			{Name: "高等数学", Room: "教3-201", Weekday: 3, StartPeriod: 1, EndPeriod: 2, Weeks: []int{1}},
			{Name: "大学物理", Room: "教4-105", Weekday: 3, StartPeriod: 3, EndPeriod: 4, Weeks: []int{1}},
			{Name: "英语", Weekday: 3, StartPeriod: 5, EndPeriod: 6, Weeks: []int{1}},
			{Name: "毛概", Weekday: 3, StartPeriod: 7, EndPeriod: 8, Weeks: []int{1}},
			{Name: "英语", Room: "教1-302", Weekday: 5, StartPeriod: 5, EndPeriod: 6, Weeks: []int{1, 2, 3}},
		},
		Exams: []model.Exam{{
			Course: "大学物理", Start: examStart, End: examStart.Add(2 * time.Hour),
			Room: "教2-101", Week: 18,
		}},
	}
}

func TestBuildCard(t *testing.T) {
	loc := mustLoc(t)
	now := time.Date(2025, 9, 10, 7, 30, 0, 0, loc) // 第 1 周周三
	table := &holiday.Table{}
	view := Build(Input{
		Snapshot: snapshot(t), Holidays: table, Now: now, Loc: loc,
		MaxCourses: 3, ShowUpdate: true, DeriveVacation: true,
	})
	if view.Date != "9/10" || view.Weekday != "周三" || view.Week != "第1周" {
		t.Fatalf("表头错误: %+v", view)
	}
	if len(view.Courses) != 3 || view.Extra != 1 {
		t.Fatalf("课程截断错误: %d 条 / 另 %d", len(view.Courses), view.Extra)
	}
	if view.Courses[0].Time != "08:30" || view.Courses[0].Name != "高等数学" {
		t.Fatalf("首节课错误: %+v", view.Courses[0])
	}
	if view.Exam == nil || view.Exam.When != "1/12 09:00" || view.Exam.Room != "教2-101" {
		t.Fatalf("考试块错误: %+v", view.Exam)
	}
	// 寒假从最后一场考试结束日开始，而不是教学周名义结束日。
	if view.Holiday == nil || view.Holiday.Name != "寒假" || view.Holiday.When != "1/12 起" {
		t.Fatalf("假期起点推算错误: %+v", view.Holiday)
	}
	if view.UpdatedAt != "07:30" {
		t.Fatalf("更新时间错误: %q", view.UpdatedAt)
	}
}

func TestBuildEmptyDayHint(t *testing.T) {
	loc := mustLoc(t)
	now := time.Date(2025, 9, 11, 7, 30, 0, 0, loc) // 周四，无课
	view := Build(Input{
		Snapshot: snapshot(t), Now: now, Loc: loc,
		MaxCourses: 3, ShowUpdate: false, DeriveVacation: true,
	})
	if len(view.Courses) != 0 {
		t.Fatalf("周四不应有课: %+v", view.Courses)
	}
	if !strings.Contains(view.EmptyHint, "今日无课") || !strings.Contains(view.EmptyHint, "明天 13:50 英语") {
		t.Fatalf("空课提示错误: %q", view.EmptyHint)
	}
	if view.UpdatedAt != "" {
		t.Fatalf("关闭更新标记后不应出现时间: %q", view.UpdatedAt)
	}
}

func TestHolidayCountdown(t *testing.T) {
	loc := mustLoc(t)
	table := &holiday.Table{}
	// 直接构造一个已解析的表，避免测试依赖文件。
	start := time.Date(2026, 1, 19, 0, 0, 0, 0, loc)
	end := time.Date(2026, 2, 27, 0, 0, 0, 0, loc)
	*table = holiday.TableFromRanges([]holiday.Range{{Name: "寒假", Start: start, End: end}})
	now := time.Date(2026, 1, 11, 7, 0, 0, 0, loc)
	view := Build(Input{Snapshot: snapshot(t), Holidays: table, Now: now, Loc: loc, MaxCourses: 3})
	_ = view
	if view.Holiday == nil || view.Holiday.When != "1/19 起" || view.Holiday.Note != "8 天后" {
		t.Fatalf("假期倒计时错误: %+v", view.Holiday)
	}
}

func TestNoSnapshot(t *testing.T) {
	loc := mustLoc(t)
	view := Build(Input{Now: time.Now(), Loc: loc, MaxCourses: 3, DeriveVacation: false})
	if view.Week != "未同步" || view.EmptyHint != "尚未同步课表" {
		t.Fatalf("未同步状态错误: %+v", view)
	}
	if view.Exam != nil || view.Holiday != nil {
		t.Fatalf("未同步时不应有考试/假期: %+v %+v", view.Exam, view.Holiday)
	}
}
