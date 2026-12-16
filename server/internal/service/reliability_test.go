package service

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
	"github.com/sseaan/GDUT-Helper/server/internal/config"
	"github.com/sseaan/GDUT-Helper/server/internal/model"
	"github.com/sseaan/GDUT-Helper/server/internal/store"
)

type fakePusher struct {
	mu        sync.Mutex
	attempts  int
	successes int
	fail      bool
	onPush    func(context.Context) error
}

func (p *fakePusher) PushCanvas(ctx context.Context, _ string, _ *canvas.Payload) (string, error) {
	p.mu.Lock()
	p.attempts++
	fail := p.fail
	hook := p.onPush
	p.mu.Unlock()
	if hook != nil {
		if err := hook(ctx); err != nil {
			return "", err
		}
	}
	if fail {
		return "", errors.New("network down")
	}
	p.mu.Lock()
	p.successes++
	p.mu.Unlock()
	return "ok", nil
}

func (p *fakePusher) setFail(value bool) {
	p.mu.Lock()
	p.fail = value
	p.mu.Unlock()
}

func (p *fakePusher) setHook(hook func(context.Context) error) {
	p.mu.Lock()
	p.onPush = hook
	p.mu.Unlock()
}

func (p *fakePusher) counts() (int, int) {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.attempts, p.successes
}

func reliabilityConfig(dir string) config.Config {
	cfg := config.Default()
	cfg.Timezone = "Asia/Shanghai"
	cfg.State.Dir = dir
	cfg.State.Cache = filepath.Join(dir, "cache.json")
	cfg.State.File = filepath.Join(dir, "state.json")
	cfg.Holidays.File = ""
	cfg.Upload.Listen = "127.0.0.1:0"
	cfg.Upload.Token = "test-upload-token-0123456789"
	cfg.Dot.DeviceID = "QT0-TEST"
	cfg.Dot.APIKey = "key"
	cfg.Dot.BaseURL = "http://127.0.0.1:1"
	cfg.Dot.MaxAttempts = 1
	cfg.Schedule.Times = []string{"21:00"}
	cfg.Schedule.CatchUp = true
	return cfg
}

func newReliabilityService(t *testing.T, cfg config.Config, clock func() time.Time, pusher canvasPusher) *Service {
	t.Helper()
	svc, err := New(cfg, testLogger())
	if err != nil {
		t.Fatalf("创建服务失败: %v", err)
	}
	svc.now = clock
	if pusher != nil {
		svc.newPusher = func() canvasPusher { return pusher }
	}
	return svc
}

func sampleLesson() model.Lesson {
	return model.Lesson{
		ID: "CR001-1-1-2", Name: "高等数学", Room: "教3-201",
		Weekday: 1, StartPeriod: 1, EndPeriod: 2, Weeks: []int{1, 2, 3},
	}
}

func sampleExam(at time.Time) model.Exam {
	return model.Exam{
		ID: "exam:E1", Course: "大学物理",
		Start: at.Add(48 * time.Hour), End: at.Add(50 * time.Hour),
	}
}

func testSnapshotAt(at time.Time) *model.Snapshot {
	return snapshotAt("202501", "2025-09-08", []model.Lesson{sampleLesson()}, []model.Exam{}, at)
}

func snapshotAt(term, startDate string, lessons []model.Lesson, exams []model.Exam, at time.Time) *model.Snapshot {
	return &model.Snapshot{
		Term: term, TermLabel: term, StartDate: startDate,
		TotalWeeks: 18, Lessons: lessons, Exams: exams, FetchedAt: at, Source: "test",
	}
}

func saveSnapshot(t *testing.T, cfg config.Config, snapshot *model.Snapshot) {
	t.Helper()
	if err := store.SaveSnapshot(cfg.State.Cache, snapshot); err != nil {
		t.Fatalf("写缓存: %v", err)
	}
}

func saveBaselineState(t *testing.T, cfg config.Config, snapshot *model.Snapshot) {
	t.Helper()
	state := &store.State{Slots: map[string]bool{}, LastSnapshotHash: snapshotHash(snapshot)}
	if err := store.SaveState(cfg.State.File, state); err != nil {
		t.Fatalf("写状态: %v", err)
	}
}

func TestPushRemembersRemoteSuccessAfterStateWriteFailure(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	now := time.Date(2026, 1, 5, 10, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	saveSnapshot(t, cfg, testSnapshotAt(now))
	if err := store.SaveState(cfg.State.File, &store.State{Slots: map[string]bool{}}); err != nil {
		t.Fatalf("准备状态文件: %v", err)
	}
	tmpDir := cfg.State.File + ".tmp"
	if err := os.Mkdir(tmpDir, 0o755); err != nil {
		t.Fatalf("制造不可写临时路径: %v", err)
	}
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return now }, pusher)

	result, err := svc.Push(context.Background(), now, PushOptions{})
	if err == nil {
		t.Fatal("远端成功但状态落盘失败应返回错误")
	}
	if result == nil || !result.Pushed || result.Fingerprint == "" {
		t.Fatalf("应暴露远端成功结果: %+v", result)
	}
	attempts, successes := pusher.counts()
	if attempts != 1 || successes != 1 {
		t.Fatalf("第一次应只推送一次: %d/%d", attempts, successes)
	}

	result, err = svc.Push(context.Background(), now, PushOptions{})
	if err == nil {
		t.Fatal("未补写成功前仍应暴露状态错误")
	}
	if result == nil || !result.Skipped {
		t.Fatalf("同进程应记住成功指纹并跳过: %+v", result)
	}
	attempts, successes = pusher.counts()
	if attempts != 1 || successes != 1 {
		t.Fatalf("状态落盘失败后不得重复推送: %d/%d", attempts, successes)
	}
	status, err := svc.Status()
	if err != nil || status == nil || status.LastError == "" {
		t.Fatalf("状态应暴露落盘错误: status=%+v err=%v", status, err)
	}

	if err := os.Remove(tmpDir); err != nil {
		t.Fatalf("恢复可写路径: %v", err)
	}
	result, err = svc.Push(context.Background(), now, PushOptions{})
	if err != nil || result == nil || !result.Skipped {
		t.Fatalf("优先补写成功后应跳过推送: %+v err=%v", result, err)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || saved.LastHash != result.Fingerprint || saved.LastPushAt.IsZero() {
		t.Fatalf("补写状态内容错误: %+v %v", saved, err)
	}
	attempts, successes = pusher.counts()
	if attempts != 1 || successes != 1 {
		t.Fatalf("补写不应触发再次推送: %d/%d", attempts, successes)
	}

	restartPusher := &fakePusher{}
	restarted := newReliabilityService(t, cfg, func() time.Time { return now }, restartPusher)
	result, err = restarted.Push(context.Background(), now, PushOptions{})
	if err != nil || result == nil || !result.Skipped {
		t.Fatalf("重启后应读取已确认指纹去重: %+v err=%v", result, err)
	}
	if attempts, successes := restartPusher.counts(); attempts != 0 || successes != 0 {
		t.Fatalf("重启后不应重复推送: %d/%d", attempts, successes)
	}
}

func TestTickDoesNotRepushAfterRemoteSuccessStateFailure(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 7, 0, 5, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"07:00"}
	saveSnapshot(t, cfg, testSnapshotAt(current))
	if err := store.SaveState(cfg.State.File, &store.State{Slots: map[string]bool{}}); err != nil {
		t.Fatalf("准备状态: %v", err)
	}
	tmpDir := cfg.State.File + ".tmp"
	if err := os.Mkdir(tmpDir, 0o755); err != nil {
		t.Fatalf("制造不可写临时路径: %v", err)
	}
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("启动定时推送应成功一次: %d/%d", attempts, successes)
	}
	if err := os.Remove(tmpDir); err != nil {
		t.Fatalf("恢复可写路径: %v", err)
	}
	current = current.Add(70 * time.Second)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("已确认的指纹和时段不得导致重复推送: %d/%d", attempts, successes)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || !saved.Slots["2026-01-05#07:00"] || saved.LastHash == "" {
		t.Fatalf("指纹与时段应在补写后落盘: %+v %v", saved, err)
	}
}

func TestChangePushFailureCompensatesOnCacheHitAndThrottles(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 10, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"21:00"}
	saveSnapshot(t, cfg, testSnapshotAt(current))
	pusher := &fakePusher{fail: true}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 0 {
		t.Fatalf("首次变化推送应失败: %d/%d", attempts, successes)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || !saved.PushPending {
		t.Fatalf("待发送状态应持久化: %+v %v", saved, err)
	}

	pusher.setFail(false)
	current = current.Add(30 * time.Second)
	svc.tick(context.Background(), false)
	if attempts, _ := pusher.counts(); attempts != 1 {
		t.Fatalf("重试节流期间不应立即再次推送: %d", attempts)
	}
	current = current.Add(11 * time.Minute)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 1 {
		t.Fatalf("缓存命中后应补偿推送一次: %d/%d", attempts, successes)
	}
	saved, err = store.LoadState(cfg.State.File)
	if err != nil || saved.PushPending || saved.LastHash == "" {
		t.Fatalf("成功推送后应确认并清除待发送状态: %+v %v", saved, err)
	}
	current = current.Add(2 * time.Minute)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 1 {
		t.Fatalf("最终只应成功推送一次: %d/%d", attempts, successes)
	}
}

func TestChangePushFailureRecoversAfterRestart(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 10, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"21:00"}
	saveSnapshot(t, cfg, testSnapshotAt(current))
	firstPusher := &fakePusher{fail: true}
	first := newReliabilityService(t, cfg, func() time.Time { return current }, firstPusher)
	first.tick(context.Background(), true)
	if saved, err := store.LoadState(cfg.State.File); err != nil || !saved.PushPending {
		t.Fatalf("失败后应持久化待发送标记: %+v %v", saved, err)
	}

	restartPusher := &fakePusher{}
	current = current.Add(30 * time.Second)
	restarted := newReliabilityService(t, cfg, func() time.Time { return current }, restartPusher)
	restarted.tick(context.Background(), true)
	if attempts, successes := restartPusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("重启后应补偿推送一次: %d/%d", attempts, successes)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || saved.PushPending || saved.LastHash == "" {
		t.Fatalf("重启补偿成功后应确认状态: %+v %v", saved, err)
	}

	secondRestartPusher := &fakePusher{}
	secondRestart := newReliabilityService(t, cfg, func() time.Time { return current }, secondRestartPusher)
	secondRestart.tick(context.Background(), true)
	if attempts, successes := secondRestartPusher.counts(); attempts != 0 || successes != 0 {
		t.Fatalf("已确认后再次重启不应重复推送: %d/%d", attempts, successes)
	}
}

func TestPushDryRunLeavesPendingStateUntouched(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	now := time.Date(2026, 1, 5, 10, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	saveSnapshot(t, cfg, testSnapshotAt(now))
	if err := store.SaveState(cfg.State.File, &store.State{Slots: map[string]bool{}, PushPending: true}); err != nil {
		t.Fatalf("准备状态: %v", err)
	}
	before, err := os.ReadFile(cfg.State.File)
	if err != nil {
		t.Fatalf("读取状态: %v", err)
	}
	if err := os.Mkdir(cfg.State.File+".tmp", 0o755); err != nil {
		t.Fatalf("制造不可写路径: %v", err)
	}
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return now }, pusher)
	result, err := svc.Push(context.Background(), now, PushOptions{DryRun: true})
	if err != nil || result == nil || result.Pushed {
		t.Fatalf("DryRun 不应推送或报错: %+v %v", result, err)
	}
	if attempts, successes := pusher.counts(); attempts != 0 || successes != 0 {
		t.Fatalf("DryRun 不应请求远端: %d/%d", attempts, successes)
	}
	after, err := os.ReadFile(cfg.State.File)
	if err != nil || string(before) != string(after) {
		t.Fatalf("DryRun 不应修改状态文件: %v", err)
	}
}

func TestTickOverlappingChangeAndSlotPushesAtMostOnce(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 17, 0, 5, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"17:00"}
	saveSnapshot(t, cfg, testSnapshotAt(current))
	pusher := &fakePusher{fail: true}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 0 {
		t.Fatalf("变化与时段重叠失败时本 tick 至多推一次: %d/%d", attempts, successes)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || !saved.PushPending || saved.Slots["2026-01-05#17:00"] {
		t.Fatalf("失败后应保留待推送且不确认时段: %+v %v", saved, err)
	}

	pusher.setFail(false)
	current = current.Add(30 * time.Second)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 0 {
		t.Fatalf("下一个 30s tick 应被共享节流拦下: %d/%d", attempts, successes)
	}
	saved, err = store.LoadState(cfg.State.File)
	if err != nil || !saved.PushPending || saved.Slots["2026-01-05#17:00"] {
		t.Fatalf("节流不得丢失变化状态或提前确认时段: %+v %v", saved, err)
	}

	current = current.Add(31 * time.Second)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 1 {
		t.Fatalf("恢复后应只再成功推送一次: %d/%d", attempts, successes)
	}
	saved, err = store.LoadState(cfg.State.File)
	if err != nil || saved.PushPending || !saved.Slots["2026-01-05#17:00"] || saved.LastHash == "" {
		t.Fatalf("成功后才清除待推送并确认时段: %+v %v", saved, err)
	}
}

func TestTickChangeFailureThrottlesNextDueSlot(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 10, 0, 10, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"10:01"}
	saveSnapshot(t, cfg, testSnapshotAt(current))
	pusher := &fakePusher{fail: true}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 0 {
		t.Fatalf("变化推送应失败一次: %d/%d", attempts, successes)
	}

	pusher.setFail(false)
	current = current.Add(50 * time.Second) // 10:01:00 到点，但距上次尝试不足 60s
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 0 {
		t.Fatalf("到点分支不得绕过共享节流: %d/%d", attempts, successes)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || !saved.PushPending || saved.Slots["2026-01-05#10:01"] {
		t.Fatalf("节流期间应保留待推送且不确认时段: %+v %v", saved, err)
	}

	current = current.Add(11 * time.Second)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 1 {
		t.Fatalf("节流后应一次成功并同时完成变化与时段: %d/%d", attempts, successes)
	}
	saved, err = store.LoadState(cfg.State.File)
	if err != nil || saved.PushPending || !saved.Slots["2026-01-05#10:01"] || saved.LastHash == "" {
		t.Fatalf("成功后才确认时段并清除待推送: %+v %v", saved, err)
	}
}

func TestCatchUpFalseSkipsPassedThenFutureAndNextDaySlots(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 18, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"07:00", "17:00", "19:00"}
	cfg.Schedule.CatchUp = false
	snapshot := testSnapshotAt(current)
	saveSnapshot(t, cfg, snapshot)
	saveBaselineState(t, cfg, snapshot)
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)
	current = current.Add(30 * time.Second)
	svc.tick(context.Background(), false)
	if attempts, _ := pusher.counts(); attempts != 0 {
		t.Fatalf("catch_up=false 启动跳过时段后第二轮不应补推: %d", attempts)
	}

	current = current.Add(time.Hour) // 19:00:10
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("启动后的未来时段应照常推送: %d/%d", attempts, successes)
	}

	current = time.Date(2026, 1, 6, 7, 0, 10, 0, loc)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 2 {
		t.Fatalf("次日首轮应按新一天时段推送: %d/%d", attempts, successes)
	}
}

func TestCatchUpFalseRuntimeFailureRetriesAfterThrottle(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 18, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"07:00", "17:00", "19:00"}
	cfg.Schedule.CatchUp = false
	snapshot := testSnapshotAt(current)
	saveSnapshot(t, cfg, snapshot)
	saveBaselineState(t, cfg, snapshot)
	pusher := &fakePusher{fail: true}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)

	current = current.Add(time.Hour + 5*time.Second) // 19:00:05
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 0 {
		t.Fatalf("运行时到点推送应尝试一次并失败: %d/%d", attempts, successes)
	}
	pusher.setFail(false)
	current = time.Date(2026, 1, 5, 19, 0, 20, 0, loc)
	svc.tick(context.Background(), false)
	if attempts, _ := pusher.counts(); attempts != 1 {
		t.Fatalf("失败重试应遵守最小间隔: %d", attempts)
	}
	current = time.Date(2026, 1, 5, 19, 1, 10, 0, loc)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 1 {
		t.Fatalf("运行时失败时段应在节流后重试成功: %d/%d", attempts, successes)
	}
}

func TestTickWithoutSnapshotDoesNotConsumeThrottleOrSlot(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 7, 0, 5, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"07:00"}
	// 即使磁盘上残留待推送状态，没有学期表时也不能清掉或确认时段。
	if err := store.SaveState(cfg.State.File, &store.State{
		Slots: map[string]bool{}, PushPending: true,
	}); err != nil {
		t.Fatalf("准备状态: %v", err)
	}
	before, err := os.ReadFile(cfg.State.File)
	if err != nil {
		t.Fatalf("读取状态: %v", err)
	}
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)
	if attempts, _ := pusher.counts(); attempts != 0 {
		t.Fatalf("无学期表不得实际推送空卡: %d", attempts)
	}
	after, err := os.ReadFile(cfg.State.File)
	if err != nil || string(before) != string(after) {
		t.Fatalf("无学期表不得修改状态文件: %v", err)
	}
	if !svc.lastAttempt.IsZero() {
		t.Fatalf("无学期表不得消耗推送节流: %v", svc.lastAttempt)
	}

	saveSnapshot(t, cfg, testSnapshotAt(current))
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("首次上传后应立即推送而非被空表 tick 节流: %d/%d", attempts, successes)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || !saved.Slots["2026-01-05#07:00"] || saved.PushPending || saved.LastHash == "" {
		t.Fatalf("首次上传推送后状态错误: %+v %v", saved, err)
	}
}

func TestTickWithCorruptSnapshotDoesNotTouchState(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 7, 0, 5, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"07:00"}
	if err := os.WriteFile(cfg.State.Cache, []byte("{broken"), 0o600); err != nil {
		t.Fatalf("写坏缓存: %v", err)
	}
	if err := store.SaveState(cfg.State.File, &store.State{
		Slots: map[string]bool{}, PushPending: true,
	}); err != nil {
		t.Fatalf("准备状态: %v", err)
	}
	before, err := os.ReadFile(cfg.State.File)
	if err != nil {
		t.Fatalf("读取状态: %v", err)
	}
	pusher := &fakePusher{}
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)
	svc.tick(context.Background(), true)
	if attempts, _ := pusher.counts(); attempts != 0 {
		t.Fatalf("缓存异常不得推送空卡: %d", attempts)
	}
	after, err := os.ReadFile(cfg.State.File)
	if err != nil || string(before) != string(after) {
		t.Fatalf("缓存读取失败不得修改状态: %v", err)
	}
	if !svc.lastAttempt.IsZero() {
		t.Fatalf("缓存读取失败不得消耗推送节流: %v", svc.lastAttempt)
	}
}

func TestSlowPushAndConcurrentUploadDoesNotLoseOrDuplicateChange(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	current := time.Date(2026, 1, 5, 10, 0, 0, 0, loc)
	dir := t.TempDir()
	cfg := reliabilityConfig(dir)
	cfg.Schedule.Times = []string{"21:00"}
	first := snapshotAt("202501", "2025-09-08",
		[]model.Lesson{sampleLesson()}, []model.Exam{}, current)
	saveSnapshot(t, cfg, first)
	saveBaselineState(t, cfg, first)

	entered := make(chan struct{})
	release := make(chan struct{})
	pusher := &fakePusher{}
	pusher.setHook(func(ctx context.Context) error {
		select {
		case <-entered:
		default:
			close(entered)
		}
		select {
		case <-release:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	})
	svc := newReliabilityService(t, cfg, func() time.Time { return current }, pusher)

	second := snapshotAt("202501", "2025-09-08",
		[]model.Lesson{{ID: "new", Name: "线性代数", Room: "教1-101", Weekday: 2, StartPeriod: 1, EndPeriod: 2, Weeks: []int{1, 2}}},
		[]model.Exam{}, current.Add(time.Minute))
	// 通过真实上传处理器写盘，模拟慢推送期间收到新表。
	handler := svc.uploadHandler()
	// 先写入 first 的一个不同内容以触发 tick 推送，再在推送阻塞中上传 second。
	trigger := snapshotAt("202501", "2025-09-08",
		[]model.Lesson{sampleLesson()}, []model.Exam{sampleExam(current)}, current)
	saveSnapshot(t, cfg, trigger)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	tickDone := make(chan struct{})
	go func() {
		svc.tick(ctx, false)
		close(tickDone)
	}()
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("推送未开始")
	}

	uploadResp := uploadViaHandler(t, handler, cfg.Upload.Token, []byte(snapshotJSON(t, second)))
	if uploadResp.Code != 200 {
		t.Fatalf("慢推送期间上传失败: %d %s", uploadResp.Code, uploadResp.Body.String())
	}
	close(release)
	select {
	case <-tickDone:
	case <-time.After(2 * time.Second):
		t.Fatal("推送未结束")
	}
	if attempts, successes := pusher.counts(); attempts != 1 || successes != 1 {
		t.Fatalf("慢推送应完成一次: %d/%d", attempts, successes)
	}

	pusher.setHook(nil)
	current = current.Add(2 * time.Minute)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 2 {
		t.Fatalf("慢推送期间的上传应在下一 tick 补推: %d/%d", attempts, successes)
	}
	onDisk, err := store.LoadSnapshot(cfg.State.Cache)
	if err != nil || onDisk == nil || len(onDisk.Lessons) != 1 || onDisk.Lessons[0].ID != "new" {
		t.Fatalf("最新上传不得丢失: %+v %v", onDisk, err)
	}
	saved, err := store.LoadState(cfg.State.File)
	if err != nil || saved.LastSnapshotHash != snapshotHash(second) || saved.PushPending {
		t.Fatalf("应确认最新快照且不重复: %+v %v", saved, err)
	}

	current = current.Add(2 * time.Minute)
	svc.tick(context.Background(), false)
	if attempts, successes := pusher.counts(); attempts != 2 || successes != 2 {
		t.Fatalf("确认后不得重复推送: %d/%d", attempts, successes)
	}
}
