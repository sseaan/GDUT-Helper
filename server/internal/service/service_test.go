package service

import (
	"context"
	"io"
	"log/slog"
	"path/filepath"
	"testing"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
	"github.com/sseaan/GDUT-Helper/server/internal/config"
	"github.com/sseaan/GDUT-Helper/server/internal/model"
	"github.com/sseaan/GDUT-Helper/server/internal/store"
)

func testLogger() *slog.Logger {
	return slog.New(slog.NewTextHandler(io.Discard, nil))
}

func testService(t *testing.T) *Service {
	t.Helper()
	dir := t.TempDir()
	cfg := config.Default()
	cfg.Timezone = "Asia/Shanghai"
	cfg.State.Dir = dir
	cfg.State.Cache = filepath.Join(dir, "cache.json")
	cfg.State.File = filepath.Join(dir, "state.json")
	cfg.Holidays.File = ""
	cfg.Upload.Token = "test-upload-token-0123456789"
	svc, err := New(cfg, testLogger())
	if err != nil {
		t.Fatalf("创建服务失败: %v", err)
	}
	return svc
}

func TestDueSlot(t *testing.T) {
	loc, err := time.LoadLocation("Asia/Shanghai")
	if err != nil {
		t.Fatalf("时区: %v", err)
	}
	times := []string{"07:00", "17:00"}
	at := func(hour, minute int) time.Time {
		return time.Date(2026, 1, 5, hour, minute, 0, 0, loc)
	}
	cases := []struct {
		name    string
		now     time.Time
		slots   map[string]bool
		catchUp bool
		startup bool
		want    string
		due     bool
	}{
		{"早于首个时间点", at(6, 59), map[string]bool{}, true, false, "", false},
		{"早上", at(7, 30), map[string]bool{}, true, false, "2026-01-05#07:00", true},
		{"傍晚取最晚时段", at(18, 0), map[string]bool{}, true, false, "2026-01-05#17:00", true},
		{"已推送最晚时段", at(18, 0), map[string]bool{"2026-01-05#17:00": true}, true, false, "", false},
		{"只有早上推过", at(18, 0), map[string]bool{"2026-01-05#07:00": true}, true, false, "2026-01-05#17:00", true},
		{"启动不补推", at(18, 0), map[string]bool{}, false, true, "", false},
		{"启动补推", at(18, 0), map[string]bool{}, true, true, "2026-01-05#17:00", true},
	}
	for _, item := range cases {
		got, due := dueSlot(times, item.now, item.slots, item.catchUp, item.startup)
		if got != item.want || due != item.due {
			t.Fatalf("%s: 得到 (%q,%v)，期望 (%q,%v)", item.name, got, due, item.want, item.due)
		}
	}
}

func TestPruneSlots(t *testing.T) {
	slots := map[string]bool{
		"2026-01-04#17:00": true,
		"2026-01-05#07:00": true,
	}
	pruneSlots(slots, "2026-01-05")
	if len(slots) != 1 || !slots["2026-01-05#07:00"] {
		t.Fatalf("过期时段未清理: %v", slots)
	}
}

func TestSnapshotHashIgnoresFetchedAt(t *testing.T) {
	first := &model.Snapshot{Term: "202501", TotalWeeks: 18}
	second := &model.Snapshot{Term: "202501", TotalWeeks: 18}
	second.FetchedAt = time.Now()
	second.Source = "upload"
	if snapshotHash(first) != snapshotHash(second) {
		t.Fatal("抓取时间与来源不应影响快照指纹")
	}
	second.TotalWeeks = 19
	if snapshotHash(first) == snapshotHash(second) {
		t.Fatal("内容变化应改变指纹")
	}
	if snapshotHash(nil) != "" {
		t.Fatal("空快照指纹应为空")
	}
}

func TestPushDryRunWithoutSnapshot(t *testing.T) {
	svc := testService(t)
	result, err := svc.Push(context.Background(), time.Now(), PushOptions{DryRun: true})
	if err != nil {
		t.Fatalf("试运行失败: %v", err)
	}
	if result.View.EmptyHint != "尚未同步课表" {
		t.Fatalf("缺课表时提示错误: %q", result.View.EmptyHint)
	}
	if result.Payload == nil || result.Fingerprint == "" {
		t.Fatal("试运行应返回载荷与指纹")
	}
}

func TestPushSkipsUnchangedCard(t *testing.T) {
	svc := testService(t)
	cfg := svc.Config()
	cfg.Dot.DeviceID = "QT0-TEST"
	cfg.Dot.APIKey = "key"
	svc.cfg = cfg

	now := time.Now()
	snapshot := testSnapshotAt(now)
	if err := store.SaveSnapshot(cfg.State.Cache, snapshot); err != nil {
		t.Fatalf("写缓存: %v", err)
	}
	view := svc.BuildView(snapshot, now)
	state := &store.State{
		Slots:            map[string]bool{},
		LastHash:         canvas.ViewFingerprint(view),
		LastSnapshotHash: snapshotHash(snapshot),
	}
	if err := store.SaveState(cfg.State.File, state); err != nil {
		t.Fatalf("写状态: %v", err)
	}
	result, err := svc.Push(context.Background(), now, PushOptions{})
	if err != nil {
		t.Fatalf("推送失败: %v", err)
	}
	if !result.Skipped {
		t.Fatal("相同指纹应跳过推送")
	}
}
