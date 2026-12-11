// Package preview writes a 296x152 HTML mock of the card.
//
// It is a debugging aid, not a renderer: the browser uses its own fonts, so
// spacing is approximate. It still answers the two questions that matter while
// iterating - does the content fit, and is the hierarchy readable.
package preview

import (
	"fmt"
	"html"
	"os"
	"strings"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
)

// HTML renders the view as a standalone page.
func HTML(view canvas.View) string {
	var b strings.Builder
	b.WriteString(`<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">`)
	b.WriteString(`<title>Quote/0 预览</title><style>`)
	b.WriteString(`html,body{margin:0;background:#e9e9e9;font-family:-apple-system,"PingFang SC",sans-serif}`)
	b.WriteString(`.card{width:296px;height:152px;box-sizing:border-box;padding:10px;background:#fff;color:#000;`)
	b.WriteString(`display:flex;gap:8px;overflow:hidden;border:1px solid #ccc}`)
	b.WriteString(`.left{display:flex;flex-direction:column;flex:1;min-width:0}`)
	b.WriteString(`.right{width:92px;flex:none;border-left:1px solid #000;padding-left:7px;`)
	b.WriteString(`display:flex;flex-direction:column;gap:6px}`)
	b.WriteString(`.head{display:flex;justify-content:space-between;font-size:10px;line-height:1}`)
	b.WriteString(`.rows{display:flex;flex-direction:column;gap:6px;margin-top:5px;flex:1;min-height:0}`)
	b.WriteString(`.row{display:flex;flex-direction:column;gap:1px}`)
	b.WriteString(`.name{font-size:16px;font-weight:700;line-height:18px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}`)
	b.WriteString(`.sub{font-size:10px;line-height:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}`)
	b.WriteString(`.meta{font-size:10px;line-height:1;margin-top:4px}`)
	b.WriteString(`.label{font-size:10px;line-height:1}`)
	b.WriteString(`.value{font-size:14px;font-weight:700;line-height:1;white-space:nowrap;`)
	b.WriteString(`overflow:hidden;text-overflow:ellipsis}`)
	b.WriteString(`.value-sm{font-size:12px;font-weight:700;line-height:1;white-space:nowrap;`)
	b.WriteString(`overflow:hidden;text-overflow:ellipsis}`)
	b.WriteString(`.when{font-size:12px;line-height:1}`)
	b.WriteString(`.note{font-size:10px;line-height:1}`)
	b.WriteString(`.block{display:flex;flex-direction:column;gap:2px}`)
	b.WriteString(`.split{height:1px;background:#000}`)
	b.WriteString(`.empty{font-size:14px;line-height:1.2}`)
	b.WriteString(`</style></head><body><div class="card">`)

	b.WriteString(`<div class="left"><div class="head"><span>`)
	b.WriteString(html.EscapeString(view.Date + " " + view.Weekday))
	b.WriteString(`</span><span>`)
	b.WriteString(html.EscapeString(view.Week))
	b.WriteString(`</span></div><div class="rows">`)
	if len(view.Courses) == 0 {
		fmt.Fprintf(&b, `<div class="empty">%s</div>`, html.EscapeString(view.EmptyHint))
	}
	for _, course := range view.Courses {
		sub := course.Time
		if course.Room != "" {
			sub = course.Time + " · " + course.Room
		}
		fmt.Fprintf(&b, `<div class="row"><div class="name">%s</div><div class="sub">%s</div></div>`,
			html.EscapeString(course.Name), html.EscapeString(sub))
	}
	b.WriteString(`</div><div class="meta">`)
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
	b.WriteString(html.EscapeString(meta))
	b.WriteString(`</div></div>`)

	b.WriteString(`<div class="right">`)
	b.WriteString(block("考试", examLines(view), "value-sm"))
	b.WriteString(`<div class="split"></div>`)
	b.WriteString(block("假期", holidayLines(view), "value"))
	b.WriteString(`</div></div></body></html>`)
	return b.String()
}

// WriteFile writes the preview to path.
func WriteFile(path string, view canvas.View) error {
	return os.WriteFile(path, []byte(HTML(view)), 0o644)
}

func block(label string, lines []string, valueClass string) string {
	var b strings.Builder
	b.WriteString(`<div class="block"><div class="label">`)
	b.WriteString(html.EscapeString(label))
	b.WriteString(`</div>`)
	for index, line := range lines {
		class := "note"
		switch index {
		case 0:
			class = valueClass
		case 1:
			class = "when"
		}
		fmt.Fprintf(&b, `<div class="%s">%s</div>`, class, html.EscapeString(line))
	}
	b.WriteString(`</div>`)
	return b.String()
}

func examLines(view canvas.View) []string {
	if view.Exam == nil {
		return []string{"暂无安排"}
	}
	lines := []string{view.Exam.Title, view.Exam.When}
	if view.Exam.Room != "" {
		lines = append(lines, view.Exam.Room)
	}
	return lines
}

func holidayLines(view canvas.View) []string {
	if view.Holiday == nil {
		return []string{"学期间"}
	}
	lines := []string{view.Holiday.Name, view.Holiday.When}
	if view.Holiday.Note != "" {
		lines = append(lines, view.Holiday.Note)
	}
	return lines
}
