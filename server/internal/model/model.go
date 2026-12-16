// Package model holds the server-side timetable snapshot.
//
// The app stores everything in RDB and derives presence per week at render
// time. The server keeps a flatter shape: courses keep their week sets, exams
// keep absolute times. It is written to disk as JSON so a failed upload never
// destroys the last good data.
package model

import "time"

// Snapshot is one semester timetable as last uploaded.
type Snapshot struct {
	Term       string    `json:"term"`
	TermLabel  string    `json:"term_label"`
	StartDate  string    `json:"start_date"` // yyyy-mm-dd, week 1 anchor
	TotalWeeks int       `json:"total_weeks"`
	Lessons    []Lesson  `json:"lessons"`
	Exams      []Exam    `json:"exams"`
	FetchedAt  time.Time `json:"fetched_at"`
	Source     string    `json:"source,omitempty"`
}

// Lesson is one timetable entry with its week set.
type Lesson struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Teacher     string `json:"teacher"`
	Room        string `json:"room"`
	Weekday     int    `json:"weekday"` // 1=Mon .. 7=Sun
	StartPeriod int    `json:"start_period"`
	EndPeriod   int    `json:"end_period"`
	Weeks       []int  `json:"weeks"`
	Content     string `json:"content,omitempty"`
	Note        string `json:"note,omitempty"`
}

// Exam is one exam arrangement.
type Exam struct {
	ID     string    `json:"id"`
	Course string    `json:"course"`
	Start  time.Time `json:"start"`
	End    time.Time `json:"end"`
	Room   string    `json:"room"`
	Note   string    `json:"note,omitempty"`
	Week   int       `json:"week,omitempty"`
}

// Empty reports whether the snapshot carries nothing renderable.
func (s *Snapshot) Empty() bool {
	return s == nil || len(s.Lessons) == 0
}
