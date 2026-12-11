package holiday

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func writeTable(t *testing.T, body string) *Table {
	t.Helper()
	dir := t.TempDir()
	path := filepath.Join(dir, "holidays.yaml")
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatalf("写测试文件: %v", err)
	}
	loc := mustLoc(t)
	table, err := Load(path, loc)
	if err != nil {
		t.Fatalf("加载假期表: %v", err)
	}
	return table
}

func mustLoc(t *testing.T) *time.Location {
	t.Helper()
	loc, err := time.LoadLocation("Asia/Shanghai")
	if err != nil {
		t.Fatalf("加载时区: %v", err)
	}
	return loc
}

func TestNextUpcomingAndActive(t *testing.T) {
	table := writeTable(t, `holidays:
  - name: 寒假
    start: 2026-01-19
    end: 2026-02-27
  - name: 国庆
    start: 2025-10-01
    end: 2025-10-07
`)
	loc := mustLoc(t)
	before, _ := time.ParseInLocation("2006-01-02", "2026-01-11", loc)
	next := table.Next(before, loc)
	if next == nil || next.Name != "寒假" || next.Days != 8 || next.Active {
		t.Fatalf("未返回寒假倒计时: %+v", next)
	}
	during, _ := time.ParseInLocation("2006-01-02", "2026-02-20", loc)
	active := table.Next(during, loc)
	if active == nil || !active.Active || active.Days != 7 {
		t.Fatalf("假期进行中状态错误: %+v", active)
	}
	after, _ := time.ParseInLocation("2006-01-02", "2026-03-05", loc)
	if table.Next(after, loc) != nil {
		t.Fatal("假期结束后不应再返回该假期")
	}
}

func TestMissingFileIsFine(t *testing.T) {
	loc := mustLoc(t)
	table, err := Load(filepath.Join(t.TempDir(), "absent.yaml"), loc)
	if err != nil {
		t.Fatalf("缺少文件不应报错: %v", err)
	}
	if table.Next(time.Now(), loc) != nil {
		t.Fatal("空表不应返回假期")
	}
}
