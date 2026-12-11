// Package service wires the sync, the card and the push together.
package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"sort"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
	"github.com/sseaan/GDUT-Helper/server/internal/card"
	"github.com/sseaan/GDUT-Helper/server/internal/config"
	"github.com/sseaan/GDUT-Helper/server/internal/dot"
	"github.com/sseaan/GDUT-Helper/server/internal/holiday"
	"github.com/sseaan/GDUT-Helper/server/internal/jxfw"
	"github.com/sseaan/GDUT-Helper/server/internal/model"
	"github.com/sseaan/GDUT-Helper/server/internal/store"
)

// Service is the long-lived dotd runtime.
type Service struct {
	cfg      config.Config
	loc      *time.Location
	holidays *holiday.Table
	log      *slog.Logger

	lastAttempt time.Time
	lastCheck   time.Time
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
	return &Service{cfg: cfg, loc: loc, holidays: table, log: logger}, nil
}

// Config exposes the effective configuration.
func (s *Service) Config() config.Config { return s.cfg }

// Location is the school timezone.
func (s *Service) Location() *time.Location { return s.loc }

// Snapshot returns the cached timetable, or nil when nothing was synced yet.
func (s *Service) Snapshot() (*model.Snapshot, error) {
	return store.LoadSnapshot(s.cfg.State.Cache)
}

// EnsureSnapshot returns a usable snapshot, syncing when the cache is stale.
// A failed sync never invalidates the previous data.
func (s *Service) EnsureSnapshot(ctx context.Context, force bool) (*model.Snapshot, bool, error) {
	cached, err := s.Snapshot()
	if err != nil {
		s.log.Warn("读取课表缓存失败，将重新同步", "err", err)
		cached = nil
	}
	if !force && cached != nil && time.Since(cached.FetchedAt) < time.Duration(s.cfg.Jxfw.RefreshHours)*time.Hour {
		return cached, false, nil
	}
	if err := s.cfg.ValidateJxfw(); err != nil {
		return cached, false, err
	}
	s.log.Info("开始同步教务数据", "user", s.cfg.Jxfw.Username)
	session, err := jxfw.Login(ctx, s.cfg.Jxfw.Username, s.cfg.Jxfw.Password, s.cfg.Network.Proxy)
	if err != nil {
		return cached, false, err
	}
	result, err := jxfw.Sync(ctx, session, jxfw.SyncOptions{
		Term:      s.cfg.Jxfw.Term,
		StartDate: s.cfg.Jxfw.StartDate,
		Now:       time.Now(),
		Location:  s.loc,
	})
	if err != nil {
		return cached, false, err
	}
	if err := store.SaveSnapshot(s.cfg.State.Cache, result.Snapshot); err != nil {
		return cached, false, fmt.Errorf("保存课表缓存: %w", err)
	}
	for _, warning := range result.Warnings {
		s.log.Warn("同步警告", "detail", warning)
	}
	changed := snapshotHash(cached) != snapshotHash(result.Snapshot)
	s.log.Info("同步完成",
		"term", result.Snapshot.Term,
		"lessons", len(result.Snapshot.Lessons),
		"exams", len(result.Snapshot.Exams),
		"start", result.Snapshot.StartDate,
		"weeks", result.Snapshot.TotalWeeks,
		"changed", changed,
	)
	return result.Snapshot, changed, nil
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
	Sync   bool
}

// PushResult is the outcome of a push attempt.
type PushResult struct {
	View        canvas.View
	Payload     *canvas.Payload
	Fingerprint string
	Skipped     bool
	Message     string
}

// Push renders and (unless skipped or dry-run) sends the card.
func (s *Service) Push(ctx context.Context, at time.Time, opts PushOptions) (*PushResult, error) {
	var snapshot *model.Snapshot
	var err error
	if opts.Sync {
		snapshot, _, err = s.EnsureSnapshot(ctx, false)
		if err != nil {
			s.log.Warn("同步失败，使用缓存渲染", "err", err)
		}
	}
	if snapshot == nil {
		snapshot, err = s.Snapshot()
		if err != nil {
			return nil, err
		}
	}
	view := s.BuildView(snapshot, at)
	payload := s.Payload(view)
	fingerprint := canvas.ViewFingerprint(view)

	state, err := store.LoadState(s.cfg.State.File)
	if err != nil {
		return nil, fmt.Errorf("读取状态文件: %w", err)
	}
	result := &PushResult{View: view, Payload: payload, Fingerprint: fingerprint}
	if opts.DryRun {
		return result, nil
	}
	if err := s.cfg.ValidateDot(); err != nil {
		return result, err
	}
	if !opts.Force && state.LastHash == fingerprint {
		result.Skipped = true
		s.log.Info("卡片内容未变化，跳过推送")
		return result, nil
	}
	message, err := s.pushWithRetry(ctx, payload)
	state.LastPushAt = time.Now()
	if err != nil {
		state.LastError = err.Error()
		_ = store.SaveState(s.cfg.State.File, state)
		return result, err
	}
	state.LastError = ""
	state.LastHash = fingerprint
	_ = store.SaveState(s.cfg.State.File, state)
	result.Message = message
	return result, nil
}

func (s *Service) pushWithRetry(ctx context.Context, payload *canvas.Payload) (string, error) {
	client := dot.New(s.cfg.Dot.BaseURL, s.cfg.Dot.APIKey, s.cfg.Network.Proxy)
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

// Run is the scheduler loop: keep the snapshot fresh, then push at each slot.
func (s *Service) Run(ctx context.Context) error {
	s.log.Info("dotd 启动",
		"device", s.cfg.Dot.DeviceID,
		"task_type", s.cfg.Dot.TaskType,
		"times", s.cfg.Schedule.Times,
		"timezone", s.cfg.Timezone,
	)
	s.tick(ctx, true)
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			s.log.Info("dotd 退出")
			return nil
		case <-ticker.C:
			s.tick(ctx, false)
		}
	}
}

const minPushInterval = 60 * time.Second

func (s *Service) tick(ctx context.Context, startup bool) {
	now := time.Now().In(s.loc)
	// Keep the data fresh even when no slot is due; a changed timetable updates
	// the card right away instead of waiting for the next slot. The gate keeps
	// a 30s ticker from re-reading the cache file on every tick.
	if s.lastCheck.IsZero() || now.Sub(s.lastCheck) > 10*time.Minute {
		s.lastCheck = now
		_, changed, err := s.EnsureSnapshot(ctx, false)
		if err != nil {
			s.log.Warn("定时同步失败", "err", err)
		}
		if changed {
			s.log.Info("课表有变化，立即检查卡片")
			// Not forced: when the change does not touch today's card, the
			// fingerprint stays the same and the e-paper is left alone.
			if _, err := s.Push(ctx, now, PushOptions{}); err != nil {
				s.log.Warn("课表变化后推送失败", "err", err)
			}
		}
	}

	state, err := store.LoadState(s.cfg.State.File)
	if err != nil {
		s.log.Warn("读取状态失败", "err", err)
		return
	}
	slot, due := dueSlot(s.cfg.Schedule.Times, now, state.Slots, s.cfg.Schedule.CatchUp, startup)
	if !due {
		return
	}
	if !s.lastAttempt.IsZero() && now.Sub(s.lastAttempt) < minPushInterval {
		return
	}
	s.lastAttempt = now
	if _, err := s.Push(ctx, now, PushOptions{}); err != nil {
		s.log.Warn("定时推送失败", "slot", slot, "err", err)
		// The slot stays unmarked so the next tick retries.
		return
	}
	state, err = store.LoadState(s.cfg.State.File)
	if err != nil {
		return
	}
	for _, passed := range passedSlots(s.cfg.Schedule.Times, now) {
		state.Slots[passed] = true
	}
	pruneSlots(state.Slots, now.Format("2006-01-02"))
	_ = store.SaveState(s.cfg.State.File, state)
	s.log.Info("定时推送完成", "slot", slot)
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
	state, err := store.LoadState(s.cfg.State.File)
	if err != nil {
		return nil, err
	}
	view := s.BuildView(snapshot, time.Now())
	status := &Status{
		LastPushAt:    state.LastPushAt,
		LastError:     state.LastError,
		View:          view,
		Fingerprint:   canvas.ViewFingerprint(view),
		SnapshotEmpty: snapshot == nil,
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

func snapshotHash(snapshot *model.Snapshot) string {
	if snapshot == nil {
		return ""
	}
	stable := *snapshot
	stable.FetchedAt = time.Time{}
	raw, err := json.Marshal(stable)
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:])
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
