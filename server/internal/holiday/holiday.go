// Package holiday holds the term holiday table used for the "distance to
// holiday" side of the card.
//
// The timetable snapshot has no holiday data, and the app only knows "the week
// is out of range". A small hand-maintained YAML file is the honest source:
// school calendar dates are published once per term and never move silently.
package holiday

import (
	"errors"
	"fmt"
	"os"
	"time"

	"gopkg.in/yaml.v3"

	"github.com/sseaan/GDUT-Helper/server/internal/engine"
)

// Entry is one holiday range, end date inclusive.
type Entry struct {
	Name  string `yaml:"name"`
	Start string `yaml:"start"`
	End   string `yaml:"end"`
}

// Table is the parsed file.
type Table struct {
	Holidays []Entry `yaml:"holidays"`
	parsed   []Range
}

// Range is an Entry resolved to dates.
type Range struct {
	Name  string
	Start time.Time
	End   time.Time
}

// TableFromRanges builds a table from already-parsed ranges. It exists for
// tests and for callers that compute holidays instead of reading a file.
func TableFromRanges(ranges []Range) Table {
	return Table{parsed: append([]Range(nil), ranges...)}
}

// Upcoming is what the card needs.
type Upcoming struct {
	Name   string
	Start  time.Time
	End    time.Time
	Days   int
	Active bool
}

// Load reads the holiday file. A missing file is not an error: the card then
// only falls back to the term end date.
func Load(path string, loc *time.Location) (*Table, error) {
	table := &Table{}
	if path == "" {
		return table, nil
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return table, nil
		}
		return nil, fmt.Errorf("读取假期配置: %w", err)
	}
	if err := yaml.Unmarshal(raw, table); err != nil {
		return nil, fmt.Errorf("解析 %s: %w", path, err)
	}
	for index, entry := range table.Holidays {
		start, ok := engine.ParseDate(entry.Start, loc)
		if !ok {
			return nil, fmt.Errorf("假期第 %d 条的 start 应为 yyyy-mm-dd: %q", index+1, entry.Start)
		}
		end, ok := engine.ParseDate(entry.End, loc)
		if !ok {
			return nil, fmt.Errorf("假期第 %d 条的 end 应为 yyyy-mm-dd: %q", index+1, entry.End)
		}
		if end.Before(start) {
			return nil, fmt.Errorf("假期第 %d 条的结束日早于开始日", index+1)
		}
		table.parsed = append(table.parsed, Range{Name: entry.Name, Start: start, End: end})
	}
	return table, nil
}

// Next returns the holiday in progress or the next one to start.
func (t *Table) Next(now time.Time, loc *time.Location) *Upcoming {
	if t == nil {
		return nil
	}
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
	var active *Upcoming
	var upcoming *Upcoming
	for _, item := range t.parsed {
		switch {
		case !today.Before(item.Start) && !today.After(item.End):
			candidate := &Upcoming{
				Name:   item.Name,
				Start:  item.Start,
				End:    item.End,
				Days:   engine.DaysBetween(today, item.End),
				Active: true,
			}
			if active == nil || candidate.End.After(active.End) {
				active = candidate
			}
		case today.Before(item.Start):
			candidate := &Upcoming{
				Name:  item.Name,
				Start: item.Start,
				End:   item.End,
				Days:  engine.DaysBetween(today, item.Start),
			}
			if upcoming == nil || candidate.Start.Before(upcoming.Start) {
				upcoming = candidate
			}
		}
	}
	if active != nil {
		return active
	}
	return upcoming
}
