// Package service wires the timetable upload endpoint, the card and the push
// scheduler together.
package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"sort"
	"sync"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
	"github.com/sseaan/GDUT-Helper/server/internal/card"
	"github.com/sseaan/GDUT-Helper/server/internal/config"
	"github.com/sseaan/GDUT-Helper/server/internal/dot"
	"github.com/sseaan/GDUT-Helper/server/internal/holiday"
	"github.com/sseaan/GDUT-Helper/server/internal/model"
	"github.com/sseaan/GDUT-Helper/server/internal/store"
)

const (
	minPushInterval     = 60 * time.Second
	schedulerTickPeriod = 30 * time.Second
)

// Service is the long-lived dotd runtime.
type Service struct {
	cfg      config.Config
	loc      *time.Location
	holidays *holiday.Table
	log      *slog.Logger

	lastAttempt      time.Time
	skipPassedBefore time.Time
	now              func() time.Time

	stateMu    sync.Mutex
	dirtyState *store.State

	uploadMu sync.Mutex
	wake     chan struct{}

	newPusher func() canvasPusher
}

type canvasPusher interface {
	PushCanvas(ctx context.Context, deviceID string, payload *canvas.Payload) (string, error)
}

// New builds the service and loads the timezone and holiday table.
func New(cfg config.Config, logger *slog.Logger) (*Service, error) {
	if logger == nil {
		logger = slog.Default()
	}
	loc, err := time.LoadLocation(cfg.Timezone)
	if err != nil {
		if cfg.Timezone == "Asia/Shanghai" {
			loc = time.FixedZone("CST", 8*3600)
		} else {
			return nil, fmt.Errorf("未知时区 %q: %w", cfg.Timezone, err)
		}
	}
	table, err := holiday.Load(cfg.Holidays.File, loc)
	if err != nil {
		return nil, err
	}
	return &Service{
		cfg: cfg, loc: loc, holidays: table, log: logger,
		wake: make(chan struct{}, 1),
	}, nil
}

// Config exposes the effective configuration.
func (s *Service) Config() config.Config { return s.cfg }

// Location is the school timezone.
func (s *Service) Location() *time.Location { return s.loc }

func (s *Service) currentTime() time.Time {
	if s.now != nil {
		return s.now()
	}
	return time.Now()
}

// Snapshot returns the cached timetable, or nil when nothing was uploaded yet.
func (s *Service) Snapshot() (*model.Snapshot, error) {
	return store.LoadSnapshot(s.cfg.State.Cache)
}

func snapshotHash(snapshot *model.Snapshot) string {
	if snapshot == nil {
		return ""
	}
	stable := *snapshot
	stable.FetchedAt = time.Time{}
	stable.Source = ""
	raw, err := json.Marshal(stable)
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:])
}

// BuildView renders the card content for a moment in time.
func (s *Service) BuildView(snapshot *model.Snapshot, at time.Time) canvas.View {
	return card.Build(card.Input{
		Snapshot:       snapshot,
		Holidays:       s.holidays,
		Now:            at,
		Loc:            s.loc,
		MaxCourses:     s.cfg.Card.MaxCourses,
		ShowUpdate:     s.cfg.Card.ShowUpdate,
		DeriveVacation: s.cfg.Holidays.Derive,
		Font:           s.cfg.Card.Font,
	})
}

// Payload converts a view into the Canvas body.
func (s *Service) Payload(view canvas.View) *canvas.Payload {
	return canvas.Build(view, canvas.Options{
		TaskType:   s.cfg.Dot.TaskType,
		RefreshNow: s.cfg.Dot.RefreshNow,
		TaskKey:    s.cfg.Dot.TaskKey,
		TaskAlias:  s.cfg.Dot.TaskAlias,
		Border:     s.cfg.Dot.Border,
		Font:       s.cfg.Card.Font,
	})
}

// PushOptions controls one push.
type PushOptions struct {
	Force  bool
	DryRun bool
}

// PushResult is the outcome of a push attempt.
type PushResult struct {
	View        canvas.View
	Payload     *canvas.Payload
	Fingerprint string
	Skipped     bool
	Pushed      bool
	Message     string
}

// Push renders and (unless skipped or dry-run) sends the card.
func (s *Service) Push(ctx context.Context, at time.Time, opts PushOptions) (*PushResult, error) {
	snapshot, err := s.Snapshot()
	if err != nil {
		return nil, err
	}
	view := s.BuildView(snapshot, at)
	payload := s.Payload(view)
	fingerprint := canvas.ViewFingerprint(view)
	result := &PushResult{View: view, Payload: payload, Fingerprint: fingerprint}
	if opts.DryRun {
		return result, nil
	}
	if snapshot == nil {
		result.Skipped = true
		result.Message = "尚无学期表，跳过推送"
		s.log.Info("无学期表，跳过推送")
		return result, nil
	}

	state, persistErr := s.loadState()
	if state == nil {
		return nil, fmt.Errorf("读取状态文件: %w", persistErr)
	}
	if err := s.cfg.ValidateDot(); err != nil {
		if persistErr != nil {
			return result, fmt.Errorf("%w（状态文件补写失败: %v）", err, persistErr)
		}
		return result, err
	}
	snapshotDigest := snapshotHash(snapshot)
	if !opts.Force && state.LastHash == fingerprint {
		result.Skipped = true
		s.log.Info("卡片内容未变化，跳过推送")
		changedState := state.PushPending || state.LastSnapshotHash != snapshotDigest
		state.PushPending = false
		state.LastSnapshotHash = snapshotDigest
		if changedState {
			if saveErr := s.commitState(state); saveErr != nil {
				return result, fmt.Errorf("保存状态文件: %w", saveErr)
			}
			return result, nil
		}
		if persistErr != nil {
			return result, fmt.Errorf("补写状态文件: %w", persistErr)
		}
		return result, nil
	}

	message, err := s.pushWithRetry(ctx, payload)
	if err != nil {
		state.LastError = err.Error()
		saveErr := s.commitState(state)
		if saveErr != nil {
			return result, fmt.Errorf("%w（同时保存状态失败: %v）", err, saveErr)
		}
		return result, err
	}
	result.Pushed = true
	result.Message = message
	state.LastError = ""
	state.LastHash = fingerprint
	state.LastPushAt = s.currentTime()
	state.PushPending = false
	state.LastSnapshotHash = snapshotDigest
	if saveErr := s.commitState(state); saveErr != nil {
		return result, fmt.Errorf("推送已成功，但保存状态文件失败: %w", saveErr)
	}
	return result, nil
}

func (s *Service) pushWithRetry(ctx context.Context, payload *canvas.Payload) (string, error) {
	client := s.pusher()
	attempts := s.cfg.Dot.MaxAttempts
	var lastErr error
	for attempt := 1; attempt <= attempts; attempt++ {
		message, err := client.PushCanvas(ctx, s.cfg.Dot.DeviceID, payload)
		if err == nil {
			s.log.Info("已推送", "attempt", attempt, "message", message)
			return message, nil
		}
		lastErr = err
		if errors.Is(err, dot.ErrUnauthorized) || errors.Is(err, dot.ErrNotFound) {
			return "", err
		}
		var limited *dot.RateLimitError
		if errors.As(err, &limited) {
			wait := limited.RetryAfter
			if wait > 30*time.Second {
				wait = 30 * time.Second
			}
			s.log.Warn("被限速，等待后重试", "wait", wait.String())
			if !sleepCtx(ctx, wait) {
				return "", ctx.Err()
			}
			continue
		}
		if attempt == attempts {
			break
		}
		wait := time.Duration(attempt*attempt) * 2 * time.Second
		s.log.Warn("推送失败，准备重试", "attempt", attempt, "err", err, "wait", wait.String())
		if !sleepCtx(ctx, wait) {
			return "", ctx.Err()
		}
	}
	return "", lastErr
}

func (s *Service) pusher() canvasPusher {
	if s.newPusher != nil {
		return s.newPusher()
	}
	return dot.New(s.cfg.Dot.BaseURL, s.cfg.Dot.APIKey, s.cfg.Network.Proxy)
}

func cloneState(in *store.State) *store.State {
	if in == nil {
		return nil
	}
	out := *in
	out.Slots = make(map[string]bool, len(in.Slots))
	for key, value := range in.Slots {
		out.Slots[key] = value
	}
	return &out
}

// loadState prefers the in-process confirmed state and retries writing a dirty
// state first. A non-nil state with an error means the file could not be
// updated yet, but the in-memory state is still authoritative.
func (s *Service) loadState() (*store.State, error) {
	s.stateMu.Lock()
	defer s.stateMu.Unlock()
	if s.dirtyState != nil {
		if err := store.SaveState(s.cfg.State.File, s.dirtyState); err == nil {
			state := cloneState(s.dirtyState)
			s.dirtyState = nil
			return state, nil
		} else {
			return cloneState(s.dirtyState), err
		}
	}
	state, err := store.LoadState(s.cfg.State.File)
	if err != nil {
		return nil, err
	}
	return state, nil
}

func (s *Service) commitState(state *store.State) error {
	s.stateMu.Lock()
	defer s.stateMu.Unlock()
	next := cloneState(state)
	if err := store.SaveState(s.cfg.State.File, next); err != nil {
		s.dirtyState = next
		return err
	}
	s.dirtyState = nil
	return nil
}

// Run serves the protected upload endpoint and runs the push scheduler until
// ctx is cancelled, then shuts the HTTP server down gracefully.
func (s *Service) Run(ctx context.Context) error {
	if err := s.cfg.ValidateUpload(); err != nil {
		return err
	}
	if s.wake == nil {
		s.wake = make(chan struct{}, 1)
	}
	listener, err := net.Listen("tcp", s.cfg.Upload.Listen)
	if err != nil {
		return fmt.Errorf("监听上传接口 %s: %w", s.cfg.Upload.Listen, err)
	}
	server := &http.Server{
		Handler:           s.uploadHandler(),
		ReadHeaderTimeout: uploadHeaderTimeout,
		ReadTimeout:       uploadReadTimeout,
		WriteTimeout:      uploadWriteTimeout,
		IdleTimeout:       uploadIdleTimeout,
		MaxHeaderBytes:    1 << 20,
	}
	serveCh := make(chan error, 1)
	go func() {
		err := server.Serve(listener)
		if errors.Is(err, http.ErrServerClosed) {
			err = nil
		}
		serveCh <- err
	}()

	s.log.Info("dotd 启动",
		"upload", listener.Addr().String(),
		"device", s.cfg.Dot.DeviceID,
		"task_type", s.cfg.Dot.TaskType,
		"times", s.cfg.Schedule.Times,
		"timezone", s.cfg.Timezone,
	)

	runCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	s.tick(runCtx, true)
	ticker := time.NewTicker(schedulerTickPeriod)
	defer ticker.Stop()

	var runErr error
	serveStopped := false
loop:
	for {
		select {
		case <-runCtx.Done():
			break loop
		case serveErr := <-serveCh:
			serveStopped = true
			if serveErr != nil {
				runErr = fmt.Errorf("上传接口异常: %w", serveErr)
			}
			break loop
		case <-ticker.C:
			s.tick(runCtx, false)
		case <-s.wake:
			s.tick(runCtx, false)
		}
	}
	cancel()

	shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), uploadShutdownWait)
	defer shutdownCancel()
	if err := server.Shutdown(shutdownCtx); err != nil {
		_ = server.Close()
		if runErr == nil {
			runErr = fmt.Errorf("关闭上传接口: %w", err)
		}
	}
	if !serveStopped {
		select {
		case serveErr := <-serveCh:
			if runErr == nil && serveErr != nil {
				runErr = serveErr
			}
		case <-shutdownCtx.Done():
			if runErr == nil {
				runErr = errors.New("等待上传接口退出超时")
			}
		}
	}
	if runErr != nil {
		return runErr
	}
	s.log.Info("dotd 退出")
	return nil
}

func (s *Service) tick(ctx context.Context, startup bool) {
	snapshot, snapshotErr := s.Snapshot()
	if snapshotErr != nil {
		s.log.Warn("读取学期表失败", "err", snapshotErr)
		return
	}
	if snapshot == nil {
		return
	}
	now := s.currentTime().In(s.loc)
	if startup {
		if !s.cfg.Schedule.CatchUp {
			s.skipPassedBefore = now
		} else {
			s.skipPassedBefore = time.Time{}
		}
	}
	snapshotDigest := snapshotHash(snapshot)

	state, stateErr := s.loadState()
	if state == nil {
		s.log.Warn("读取状态失败", "err", stateErr)
		return
	}
	if stateErr != nil {
		s.log.Warn("补写状态失败", "err", stateErr)
	}

	if state.LastSnapshotHash != snapshotDigest {
		s.log.Info("学期表有变化，立即检查卡片")
		if !state.PushPending {
			state.PushPending = true
			if err := s.commitState(state); err != nil {
				s.log.Warn("记录待推送状态失败", "err", err)
			}
		}
	}

	slot, due := dueSlot(s.cfg.Schedule.Times, now, state.Slots, s.cfg.Schedule.CatchUp, startup)
	if due && !startup && !s.skipPassedBefore.IsZero() {
		if at, ok := slotTime(slot, now.Location()); !ok || !at.After(s.skipPassedBefore) {
			due = false
		}
	}
	if !state.PushPending && !due {
		return
	}
	if !s.lastAttempt.IsZero() && now.Sub(s.lastAttempt) < minPushInterval {
		// Keep both the pending change and the due slot for a later tick.
		return
	}
	s.lastAttempt = now
	result, err := s.Push(ctx, now, PushOptions{})
	confirmed := result != nil && (result.Pushed || result.Skipped)
	if err != nil {
		s.log.Warn("定时推送失败", "slot", slot, "pending", state.PushPending, "err", err)
		if !confirmed {
			return
		}
	}
	if !due || !confirmed {
		return
	}
	state, stateErr = s.loadState()
	if state == nil {
		s.log.Warn("读取状态失败", "err", stateErr)
		return
	}
	if stateErr != nil {
		s.log.Warn("补写状态失败", "err", stateErr)
	}
	for _, passed := range passedSlots(s.cfg.Schedule.Times, now) {
		state.Slots[passed] = true
	}
	pruneSlots(state.Slots, now.Format("2006-01-02"))
	if err := s.commitState(state); err != nil {
		s.log.Warn("定时推送已成功，但保存状态失败", "slot", slot, "err", err)
		return
	}
	s.log.Info("定时推送完成", "slot", slot)
}

func slotTime(slot string, loc *time.Location) (time.Time, bool) {
	at, err := time.ParseInLocation("2006-01-02#15:04", slot, loc)
	if err != nil {
		return time.Time{}, false
	}
	return at, true
}

// passedSlots lists today's slot keys whose time already passed.
func passedSlots(times []string, now time.Time) []string {
	today := now.Format("2006-01-02")
	ordered := append([]string(nil), times...)
	sort.Strings(ordered)
	out := make([]string, 0, len(ordered))
	for _, slot := range ordered {
		hour, minute, err := config.ParseClock(slot)
		if err != nil {
			continue
		}
		at := time.Date(now.Year(), now.Month(), now.Day(), hour, minute, 0, 0, now.Location())
		if now.Before(at) {
			continue
		}
		out = append(out, today+"#"+slot)
	}
	return out
}

// dueSlot returns the latest slot that passed today and was not pushed yet.
//
// Earlier slots of the same day are deliberately ignored: a service that wakes
// up at 18:00 pushes the evening card once, not the morning card as well.
func dueSlot(times []string, now time.Time, slots map[string]bool, catchUp, startup bool) (string, bool) {
	passed := passedSlots(times, now)
	if len(passed) == 0 {
		return "", false
	}
	latest := passed[len(passed)-1]
	if slots[latest] {
		return "", false
	}
	if startup && !catchUp {
		return "", false
	}
	return latest, true
}

func pruneSlots(slots map[string]bool, today string) {
	for key := range slots {
		if len(key) > 10 && key[:10] < today {
			delete(slots, key)
		}
	}
}

// Status summarises the service for `dotd check`.
type Status struct {
	SnapshotAt    time.Time
	Term          string
	TermLabel     string
	Lessons       int
	Exams         int
	StartDate     string
	TotalWeeks    int
	LastPushAt    time.Time
	LastError     string
	NextExam      string
	View          canvas.View
	Fingerprint   string
	SnapshotEmpty bool
}

// Status reads the cache and state without touching the network.
func (s *Service) Status() (*Status, error) {
	snapshot, err := s.Snapshot()
	if err != nil {
		return nil, err
	}
	state, stateErr := s.loadState()
	if state == nil {
		return nil, stateErr
	}
	view := s.BuildView(snapshot, time.Now())
	status := &Status{
		LastPushAt:    state.LastPushAt,
		LastError:     state.LastError,
		View:          view,
		Fingerprint:   canvas.ViewFingerprint(view),
		SnapshotEmpty: snapshot == nil,
	}
	if stateErr != nil && stateErr.Error() != "" {
		if status.LastError != "" {
			status.LastError += "；补写状态文件失败: " + stateErr.Error()
		} else {
			status.LastError = "补写状态文件失败: " + stateErr.Error()
		}
	}
	if snapshot != nil {
		status.SnapshotAt = snapshot.FetchedAt
		status.Term = snapshot.Term
		status.TermLabel = snapshot.TermLabel
		status.Lessons = len(snapshot.Lessons)
		status.Exams = len(snapshot.Exams)
		status.StartDate = snapshot.StartDate
		status.TotalWeeks = snapshot.TotalWeeks
		if next := nextExam(snapshot, time.Now(), s.loc); next != "" {
			status.NextExam = next
		}
	}
	return status, nil
}

func nextExam(snapshot *model.Snapshot, now time.Time, loc *time.Location) string {
	for _, exam := range snapshot.Exams {
		if exam.End.After(now) {
			return exam.Course + " " + exam.Start.In(loc).Format("01-02 15:04")
		}
	}
	return ""
}

func sleepCtx(ctx context.Context, wait time.Duration) bool {
	timer := time.NewTimer(wait)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}
