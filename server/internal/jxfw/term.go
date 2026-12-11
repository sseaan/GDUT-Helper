package jxfw

import (
	"fmt"
	"strconv"
	"strings"
	"time"
)

// IsValidTermCode reports whether code looks like `YYYY01` / `YYYY02`.
func IsValidTermCode(code string) bool {
	if len(code) != 6 {
		return false
	}
	if code[4:] != "01" && code[4:] != "02" {
		return false
	}
	_, err := strconv.Atoi(code[:4])
	return err == nil
}

// CurrentTermCode derives the term from the local date, matching the app:
// August and later belongs to the new academic year's first term.
func CurrentTermCode(now time.Time) string {
	switch month := now.Month(); {
	case month >= time.August:
		return fmt.Sprintf("%d01", now.Year())
	case month == time.January:
		return fmt.Sprintf("%d01", now.Year()-1)
	default:
		return fmt.Sprintf("%d02", now.Year()-1)
	}
}

// TermLabel renders `2025-2026 第一学期`.
func TermLabel(code string) string {
	if !IsValidTermCode(code) {
		return code
	}
	year, _ := strconv.Atoi(code[:4])
	half := "第一学期"
	if code[4:] == "02" {
		half = "第二学期"
	}
	return fmt.Sprintf("%d-%d %s", year, year+1, half)
}

// SurroundingTerms returns previous, current and next term codes.
func SurroundingTerms(now time.Time) []string {
	current := CurrentTermCode(now)
	return []string{shiftTerm(current, -1), current, shiftTerm(current, 1)}
}

func shiftTerm(code string, delta int) string {
	if !IsValidTermCode(code) {
		return code
	}
	year, _ := strconv.Atoi(code[:4])
	half := 0
	if code[4:] == "02" {
		half = 1
	}
	index := year*2 + half + delta
	return fmt.Sprintf("%d%02d", index/2, index%2+1)
}

// ResolveTerm picks the term to sync: explicit config wins, otherwise the
// current academic term.
func ResolveTerm(configured string, now time.Time) (string, error) {
	configured = strings.TrimSpace(configured)
	if configured == "" {
		return CurrentTermCode(now), nil
	}
	if !IsValidTermCode(configured) {
		return "", failf(KindProtocol, "学期代码应为 YYYY01 / YYYY02，当前为 %q", configured)
	}
	return configured, nil
}
