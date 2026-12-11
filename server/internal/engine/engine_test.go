package engine

import (
	"testing"
	"time"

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

func testSnapshot() *model.Snapshot {
	return &model.Snapshot{
		Term:       "202501",
		TermLabel:  "2025-2026 第一学期",
		StartDate:  "2025-09-08",
		TotalWeeks: 18,
		Lessons: []model.Lesson{
			{ID: "a", Name: "高等数学", Room: "教3-201", Weekday: 3, StartPeriod: 1, EndPeriod: 2, Weeks: []int{1, 3, 5}},
			{ID: "b", Name: "大学物理", Room: "教4-105", Weekday: 3, StartPeriod: 3, EndPeriod: 4, Weeks: []int{1, 2, 3}},
			{ID: "c", Name: "英语", Weekday: 5, StartPeriod: 5, EndPeriod: 6, Weeks: []int{1, 2, 3}},
		},
	}
}

func TestWeekOf(t *testing.T) {
	loc := mustLoc(t)
	cases := []struct {
		date string
		want int
	}{
		{"2025-09-08", 1},
		{"2025-09-14", 1},
		{"2025-09-15", 2},
		{"2026-01-11", 18},
		{"2026-01-12", 19},
	}
	for _, item := range cases {
		date, ok := ParseDate(item.date, loc)
		if !ok {
			t.Fatalf("解析日期失败: %s", item.date)
		}
		if got := WeekOf("2025-09-08", date, loc); got != item.want {
			t.Fatalf("%s 应为第 %d 周，实际 %d", item.date, item.want, got)
		}
	}
	if got := WeekOf("", time.Now(), loc); got != 0 {
		t.Fatalf("缺少开学日期时应返回 0，实际 %d", got)
	}
}

func TestCoursesOn(t *testing.T) {
	loc := mustLoc(t)
	snapshot := testSnapshot()
	cases := []struct {
		date  string
		names []string
	}{
		{"2025-09-10", []string{"高等数学", "大学物理"}}, // 第 1 周周三
		{"2025-09-17", []string{"大学物理"}},         // 第 2 周：高数不上
		{"2025-09-24", []string{"高等数学", "大学物理"}},
		{"2025-09-12", []string{"英语"}},
		{"2025-09-13", nil},
		{"2026-03-01", nil}, // 学期外
	}
	for _, item := range cases {
		date, _ := ParseDate(item.date, loc)
		got := CoursesOn(snapshot, date, loc)
		if len(got) != len(item.names) {
			t.Fatalf("%s 期望 %v，实际 %d 条", item.date, item.names, len(got))
		}
		for index, occurrence := range got {
			if occurrence.Lesson.Name != item.names[index] {
				t.Fatalf("%s 第 %d 条应为 %s，实际 %s", item.date, index, item.names[index], occurrence.Lesson.Name)
			}
			if occurrence.StartClock == "" {
				t.Fatalf("%s 缺少开始时间", item.date)
			}
		}
	}
}

func TestNextExam(t *testing.T) {
	loc := mustLoc(t)
	snapshot := testSnapshot()
	start := time.Date(2026, 1, 12, 9, 0, 0, 0, loc)
	snapshot.Exams = []model.Exam{
		{ID: "e1", Course: "大学物理", Start: start, End: start.Add(2 * time.Hour)},
	}
	if got := NextExam(snapshot, start.Add(-24*time.Hour)); got == nil || got.Course != "大学物理" {
		t.Fatalf("未返回最近的考试: %+v", got)
	}
	if got := NextExam(snapshot, start.Add(3*time.Hour)); got != nil {
		t.Fatalf("考试结束后不应再返回: %+v", got)
	}
	if got := NextExam(nil, start); got != nil {
		t.Fatal("空快照应返回 nil")
	}
}

func TestWeekLabels(t *testing.T) {
	loc := mustLoc(t)
	snapshot := testSnapshot()
	weekDay, _ := ParseDate("2025-09-10", loc)
	if got := WeekLabel(snapshot, weekDay, loc); got != "第1周" {
		t.Fatalf("周标签错误: %q", got)
	}
	after, _ := ParseDate("2026-03-01", loc)
	if got := WeekLabel(snapshot, after, loc); got != "学期结束" {
		t.Fatalf("学期结束后标签错误: %q", got)
	}
}

func TestLastActivityAndVacationName(t *testing.T) {
	loc := mustLoc(t)
	snapshot := testSnapshot()
	// 课表里最晚是第 3 周周三，考试在 2026-01-12，后者才是真正的收尾。
	start := time.Date(2026, 1, 12, 9, 0, 0, 0, loc)
	snapshot.Exams = []model.Exam{{ID: "e1", Course: "高等数学", Start: start, End: start.Add(2 * time.Hour)}}
	last, ok := LastActivity(snapshot, loc)
	if !ok || !last.Equal(start.Add(2*time.Hour)) {
		t.Fatalf("最后安排错误: %v %v", last, ok)
	}
	if got := VacationName("202501"); got != "寒假" {
		t.Fatalf("第一学期应为寒假，实际 %q", got)
	}
	if got := VacationName("202502"); got != "暑假" {
		t.Fatalf("第二学期应为暑假，实际 %q", got)
	}
}

func TestLastActivityFallsBackToCourses(t *testing.T) {
	loc := mustLoc(t)
	snapshot := testSnapshot()
	snapshot.Exams = nil
	last, ok := LastActivity(snapshot, loc)
	if !ok {
		t.Fatal("没有考试时应退回到最后一次课")
	}
	// 最晚的一门课是第 5 周周三（高等数学，第 1-2 节，10:05 结束）
	if last.Format("2006-01-02 15:04") != "2025-10-08 10:05" {
		t.Fatalf("最后一次课推算错误: %s", last.Format("2006-01-02 15:04"))
	}
}
