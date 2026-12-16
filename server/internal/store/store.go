// Package store persists the last good snapshot and the push state.
//
// No database: two small JSON files with atomic replacement are enough for a
// single-user service, and they stay readable when something goes wrong.
package store

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/model"
)

// State is the scheduler / dedupe bookkeeping.
type State struct {
	// Slots records pushed schedule slots, keyed by "yyyy-mm-dd#HH:MM".
	Slots map[string]bool `json:"slots"`
	// LastPushAt is the last successful push.
	LastPushAt time.Time `json:"last_push_at"`
	// LastHash is the payload fingerprint of the last successful push.
	LastHash string `json:"last_hash"`
	// LastSnapshotHash follows the timetable content that has been reflected in
	// the card (pushed or confirmed unchanged), so a re-upload can trigger an
	// out-of-schedule push and a restart does not lose or repeat changes.
	LastSnapshotHash string `json:"last_snapshot_hash"`
	// PushPending records a change-triggered push that has not reached the
	// device yet. It is cleared after a successful or unchanged skip push.
	PushPending bool `json:"push_pending,omitempty"`
	// LastError keeps the latest failure for `dotd check`.
	LastError string `json:"last_error,omitempty"`
}

// LoadState returns a zero state when the file does not exist yet.
func LoadState(path string) (*State, error) {
	state := &State{Slots: map[string]bool{}}
	raw, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return state, nil
		}
		return nil, err
	}
	if err := json.Unmarshal(raw, state); err != nil {
		return nil, err
	}
	if state.Slots == nil {
		state.Slots = map[string]bool{}
	}
	return state, nil
}

// SaveState writes the state atomically.
func SaveState(path string, state *State) error {
	return writeJSON(path, state)
}

// LoadSnapshot reads the cached timetable. Extra fields from older cache files
// are ignored by encoding/json; a missing file yields (nil, nil).
func LoadSnapshot(path string) (*model.Snapshot, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var snapshot model.Snapshot
	if err := json.Unmarshal(raw, &snapshot); err != nil {
		return nil, err
	}
	return &snapshot, nil
}

// SaveSnapshot writes the timetable atomically.
func SaveSnapshot(path string, snapshot *model.Snapshot) error {
	return writeJSON(path, snapshot)
}

var writeMu sync.Mutex

func writeJSON(path string, value any) error {
	raw, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	writeMu.Lock()
	defer writeMu.Unlock()
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, append(raw, '\n'), 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}
