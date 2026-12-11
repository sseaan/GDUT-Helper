// Package canvas builds the Dot Canvas API payload for the Quote/0 panel.
//
// The panel is 296x152 monochrome, so the layout is a fixed two-column grid:
// today's courses on the left, exam and holiday on the right. Nothing here is a
// template engine on the device side: every document is rendered on the server,
// which keeps the payload predictable and diffable.
//
// Two font sets are supported. The device is 1-bit, and antialiased outline
// fonts at small sizes threshold into broken strokes, so the default preset is
// a native pixel font set with integer line heights.
package canvas

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
)

// LayoutVersion must be bumped whenever windowFor or the theme changes; it is
// part of the fingerprint so a layout fix reaches the device even when the data
// is the same.
const LayoutVersion = 6

// CourseRow is one lesson line.
type CourseRow struct {
	Time string
	Name string
	Room string
}

// ExamRow is the exam block.
type ExamRow struct {
	Title string
	When  string
	Room  string
}

// HolidayRow is the holiday block.
type HolidayRow struct {
	Name string
	When string
	Note string
}

// View is everything the card shows.
type View struct {
	Date      string
	Weekday   string
	Week      string
	UpdatedAt string
	Courses   []CourseRow
	Extra     int
	Exam      *ExamRow
	Holiday   *HolidayRow
	EmptyHint string
	// Font is part of the view so switching presets re-pushes once.
	Font string
}

// Options are the delivery settings, not the content.
type Options struct {
	TaskType   string
	RefreshNow bool
	TaskKey    string
	TaskAlias  string
	Border     int
	// Font is "pixel" (default) or "sans".
	Font string
}

// Payload is the POST body for /device/:deviceId/canvas.
type Payload struct {
	TaskType   string         `json:"taskType,omitempty"`
	RefreshNow *bool          `json:"refreshNow,omitempty"`
	TaskKey    string         `json:"taskKey,omitempty"`
	TaskAlias  string         `json:"taskAlias,omitempty"`
	Data       map[string]any `json:"data"`
	WindowData map[string]any `json:"windowData"`
	LayoutFull map[string]any `json:"layoutFull"`
	Border     int            `json:"border"`
}

// Build renders the view into a Canvas payload.
func Build(view View, opt Options) *Payload {
	font := opt.Font
	if font == "" {
		font = view.Font
	}
	payload := &Payload{
		TaskType:   opt.TaskType,
		TaskAlias:  opt.TaskAlias,
		TaskKey:    opt.TaskKey,
		Data:       dataFor(view),
		WindowData: windowFor(view, newTheme(font)),
		// Padding must live on the root element: layoutFull padding plus an
		// `h-full` child makes the content 10px taller than the panel.
		LayoutFull: map[string]any{"tw": "p-0 bg-white", "style": map[string]any{"padding": 0}},
		Border:     opt.Border,
	}
	if opt.TaskType == "loop" {
		refresh := opt.RefreshNow
		payload.RefreshNow = &refresh
	}
	return payload
}

// JSON renders the payload exactly as it is sent.
func (p *Payload) JSON() ([]byte, error) { return json.MarshalIndent(p, "", "  ") }

// Fingerprint hashes the content so an unchanged card is never re-pushed.
func (p *Payload) Fingerprint() (string, error) {
	raw, err := json.Marshal(struct {
		Data       map[string]any `json:"data"`
		WindowData map[string]any `json:"windowData"`
	}{p.Data, p.WindowData})
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:]), nil
}

// ViewFingerprint hashes the content that would be drawn, ignoring the update
// stamp so a repeated run inside one slot is idempotent.
func ViewFingerprint(view View) string {
	stable := view
	stable.UpdatedAt = ""
	raw, err := json.Marshal(struct {
		Layout int  `json:"layout"`
		View   View `json:"view"`
	}{LayoutVersion, stable})
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:])
}

func dataFor(view View) map[string]any {
	data := map[string]any{
		"date":       view.Date,
		"weekday":    view.Weekday,
		"week":       view.Week,
		"updated_at": view.UpdatedAt,
	}
	courses := make([]map[string]string, 0, len(view.Courses))
	for _, course := range view.Courses {
		courses = append(courses, map[string]string{
			"time": course.Time, "name": course.Name, "room": course.Room,
		})
	}
	data["courses"] = courses
	if view.Extra > 0 {
		data["extra"] = view.Extra
	}
	if view.Exam != nil {
		data["exam"] = map[string]string{
			"title": view.Exam.Title, "when": view.Exam.When, "room": view.Exam.Room,
		}
	}
	if view.Holiday != nil {
		data["holiday"] = map[string]string{
			"name": view.Holiday.Name, "when": view.Holiday.When, "note": view.Holiday.Note,
		}
	}
	return data
}

// roleStyle is one font class plus its integer line box.
type roleStyle struct {
	class string
	size  int
}

// theme maps a role to a font class. Three presets are supported:
//   - pixel:  native bitmap fonts, crisp at 1-bit but thin strokes;
//   - sans:   outlined bold fonts, highest contrast, antialiased edges;
//   - hybrid: outlined bold for the primary values, bitmap for small text.
type theme struct{ name string }

func newTheme(name string) theme {
	switch name {
	case "sans", "hybrid":
		return theme{name: name}
	default:
		return theme{name: "pixel"}
	}
}

var sansRoles = map[string]roleStyle{
	"header":      {"text-12-chillduansans", 14},
	"name":        {"text-16-chillduansans font-bold", 18},
	"sub":         {"text-[11px]-chillduansans", 13},
	"meta":        {"text-10-chillduansans", 12},
	"label":       {"text-10-chillduansans", 12},
	"examTitle":   {"text-12-chillduansans font-bold", 14},
	"value":       {"text-12-chillduansans", 14},
	"holidayName": {"text-14-chillduansans font-bold", 16},
}

var pixelRoles = map[string]roleStyle{
	"header":      {"text-pixel-12", 12},
	"name":        {"text-pixel-16-unifont", 16},
	"sub":         {"text-pixel-12-zpix", 12},
	"meta":        {"text-pixel-10", 10},
	"label":       {"text-pixel-10", 10},
	"examTitle":   {"text-pixel-12-zpix", 12},
	"value":       {"text-pixel-12-zpix", 12},
	"holidayName": {"text-pixel-16-unifont", 16},
}

var hybridRoles = map[string]roleStyle{
	// The course name keeps the heavier outlined face so the eye lands there
	// first; everything else uses bitmap fonts, which stay sharp at 1-bit.
	"header":      {"text-pixel-12", 12},
	"name":        {"text-16-chillduansans font-bold", 18},
	"sub":         {"text-pixel-12-zpix", 12},
	"meta":        {"text-pixel-10", 10},
	"label":       {"text-pixel-10", 10},
	"examTitle":   {"text-pixel-12-zpix", 12},
	"value":       {"text-pixel-12-zpix", 12},
	"holidayName": {"text-pixel-16-unifont", 16},
}

func (t theme) role(name string) roleStyle {
	switch t.name {
	case "sans":
		return sansRoles[name]
	case "hybrid":
		return hybridRoles[name]
	default:
		return pixelRoles[name]
	}
}

func windowFor(view View, t theme) map[string]any {
	left := el("div", "flex flex-col flex-1 min-w-0", nil, []any{
		headerRow(view, t),
		courseList(view, t),
		metaLine(view, t),
	})
	right := el("div",
		"flex flex-col w-[100px] shrink-0 pl-[7px] gap-[6px]",
		map[string]any{"borderLeft": "1px solid #000"},
		[]any{examBlock(view, t), divider(), holidayBlock(view, t)})
	return map[string]any{
		"default": []any{
			el("div", "flex flex-row w-full h-full p-[10px] bg-white text-black gap-[8px]", nil,
				[]any{left, right}),
		},
	}
}

// txt renders one text node with an explicit line box; the renderer's default
// leading is larger than this compact layout allows.
func txt(t theme, role string, value string, extraStyle map[string]any) map[string]any {
	style := map[string]any{"lineHeight": fmt.Sprintf("%dpx", t.role(role).size)}
	for key, value := range extraStyle {
		style[key] = value
	}
	return el("div", t.role(role).class+" min-w-0", style, value)
}

func clampStyle(lines int) map[string]any {
	return map[string]any{
		"lineClamp":    lines,
		"overflow":     "hidden",
		"textOverflow": "ellipsis",
	}
}

func headerRow(view View, t theme) map[string]any {
	return el("div", "flex flex-row items-center justify-between shrink-0",
		map[string]any{"lineHeight": fmt.Sprintf("%dpx", t.role("header").size)}, []any{
			txt(t, "header", fmt.Sprintf("%s %s", view.Date, view.Weekday), nil),
			txt(t, "header", view.Week, nil),
		})
}

func courseList(view View, t theme) map[string]any {
	rows := make([]any, 0, len(view.Courses))
	for _, course := range view.Courses {
		rows = append(rows, courseRow(course, t))
	}
	if len(rows) == 0 {
		rows = append(rows, el("div", "flex flex-col flex-1", nil, []any{
			txt(t, "value", view.EmptyHint, nil),
		}))
	}
	return el("div", "flex flex-col flex-1 min-h-0 gap-[4px] mt-[4px]", nil, rows)
}

func courseRow(course CourseRow, t theme) map[string]any {
	// A middle dot collapses into a black square at 1-bit, so the time and the
	// room are separated by spaces instead.
	sub := course.Time
	if course.Room != "" {
		sub = fmt.Sprintf("%s  %s", course.Time, course.Room)
	}
	return el("div", "flex flex-col shrink-0", nil, []any{
		txt(t, "name", course.Name, clampStyle(1)),
		txt(t, "sub", sub, map[string]any{
			"overflow": "hidden", "textOverflow": "ellipsis", "whiteSpace": "nowrap",
		}),
	})
}

func metaLine(view View, t theme) map[string]any {
	meta := ""
	if view.UpdatedAt != "" {
		meta = "更新 " + view.UpdatedAt
	}
	if view.Extra > 0 {
		if meta != "" {
			meta += " · "
		}
		meta += fmt.Sprintf("另 %d 门", view.Extra)
	}
	if meta == "" {
		meta = " "
	}
	return el("div", "shrink-0 mt-[2px]", nil, []any{txt(t, "meta", meta, nil)})
}

func examBlock(view View, t theme) map[string]any {
	children := []any{txt(t, "label", "考试", nil)}
	if view.Exam == nil {
		children = append(children, txt(t, "value", "暂无安排", nil))
		return el("div", "flex flex-col gap-[1px]", nil, children)
	}
	children = append(children,
		txt(t, "examTitle", view.Exam.Title, clampStyle(1)),
		txt(t, "value", view.Exam.When, map[string]any{
			"overflow": "hidden", "textOverflow": "ellipsis", "whiteSpace": "nowrap",
		}),
	)
	if view.Exam.Room != "" {
		children = append(children, txt(t, "meta", view.Exam.Room, map[string]any{
			"overflow": "hidden", "textOverflow": "ellipsis", "whiteSpace": "nowrap",
		}))
	}
	return el("div", "flex flex-col gap-[1px]", nil, children)
}

func holidayBlock(view View, t theme) map[string]any {
	children := []any{txt(t, "label", "假期", nil)}
	if view.Holiday == nil {
		children = append(children, txt(t, "value", "学期间", nil))
		return el("div", "flex flex-col gap-[1px]", nil, children)
	}
	children = append(children,
		txt(t, "holidayName", view.Holiday.Name, clampStyle(1)),
		txt(t, "value", view.Holiday.When, nil),
	)
	if view.Holiday.Note != "" {
		children = append(children, txt(t, "meta", view.Holiday.Note, clampStyle(1)))
	}
	return el("div", "flex flex-col gap-[1px]", nil, children)
}

func divider() map[string]any {
	return el("div", "w-full bg-black shrink-0", map[string]any{"height": "1px"}, "")
}

func el(kind, tw string, style map[string]any, children any) map[string]any {
	props := map[string]any{"tw": tw}
	if style != nil {
		props["style"] = style
	}
	if children != nil {
		props["children"] = children
	}
	return map[string]any{"type": kind, "props": props}
}
