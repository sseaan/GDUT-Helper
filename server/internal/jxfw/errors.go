// Package jxfw ports the app's native jxfw integration to Go.
//
// The goal is deliberately narrow: log in through the CAS server, read the
// semester timetable and the exam plan. Grades, selection and the empty
// classroom module stay in the app.
package jxfw

import (
	"errors"
	"fmt"
)

// Kind classifies a failure so the CLI can print an actionable message.
type Kind string

// Error kinds mirror the app's JxfwErrorKind.
const (
	KindNetwork     Kind = "NETWORK"
	KindCredentials Kind = "CREDENTIALS"
	KindCaptcha     Kind = "CAPTCHA"
	KindSMS         Kind = "SMS"
	KindSession     Kind = "SESSION"
	KindProtocol    Kind = "PROTOCOL"
)

// Error is a classified jxfw failure.
type Error struct {
	Kind Kind
	Msg  string
}

func (e *Error) Error() string { return e.Msg }

func failf(kind Kind, format string, args ...any) error {
	return &Error{Kind: kind, Msg: fmt.Sprintf(format, args...)}
}

// KindOf reports the kind of err, defaulting to KindProtocol.
func KindOf(err error) Kind {
	var target *Error
	if errors.As(err, &target) {
		return target.Kind
	}
	return KindProtocol
}
