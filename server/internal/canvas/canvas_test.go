package canvas

import (
	"bytes"
	"encoding/json"
	"testing"
)

func sampleView() View {
	return View{
		Date: "1/5", Weekday: "周一", Week: "第18周", UpdatedAt: "07:32",
		Courses: []CourseRow{
			{Time: "08:30", Name: "高等数学", Room: "教3-201"},
			{Time: "10:15", Name: "大学物理", Room: "教4-105"},
		},
		Extra: 1,
		Exam:  &ExamRow{Title: "大学物理", When: "1/12 09:00", Room: "教2-101"},
		Holiday: &HolidayRow{
			Name: "寒假", When: "1/19 起", Note: "14 天后",
		},
	}
}

func TestPayloadShape(t *testing.T) {
	payload := Build(sampleView(), Options{TaskType: "loop", RefreshNow: true, TaskAlias: "GDUT Helper"})
	raw, err := payload.JSON()
	if err != nil {
		t.Fatalf("序列化失败: %v", err)
	}
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatalf("反序列化失败: %v", err)
	}
	if payload.RefreshNow == nil || !*payload.RefreshNow {
		t.Fatal("loop 内容应带 refreshNow")
	}
	if _, ok := decoded["windowData"].(map[string]any); !ok {
		t.Fatal("缺少 windowData")
	}
	layers, ok := decoded["windowData"].(map[string]any)["default"].([]any)
	if !ok || len(layers) != 1 {
		t.Fatalf("windowData.default 结构错误: %v", decoded["windowData"])
	}
	validateNode(t, layers[0], 0)
	if len(raw) > 16<<10 {
		t.Fatalf("画板请求体过大: %d 字节", len(raw))
	}
	data, ok := decoded["data"].(map[string]any)
	if !ok {
		t.Fatal("缺少 data")
	}
	for _, key := range []string{"type", "key", "windowData", "layoutFull", "taskAlias", "link", "border"} {
		if _, exists := data[key]; exists {
			t.Fatalf("data 中出现保留字段 %q", key)
		}
	}
}

func validateNode(t *testing.T, node any, depth int) {
	t.Helper()
	if depth > 12 {
		t.Fatalf("元素嵌套过深: %d", depth)
	}
	switch value := node.(type) {
	case string:
		return
	case []any:
		for _, item := range value {
			validateNode(t, item, depth+1)
		}
	case map[string]any:
		kind, _ := value["type"].(string)
		switch kind {
		case "div", "span", "img":
		case "":
			t.Fatalf("元素缺少 type: %v", value)
		default:
			t.Fatalf("不支持的元素类型 %q", kind)
		}
		props, ok := value["props"].(map[string]any)
		if !ok {
			t.Fatalf("元素缺少 props: %v", value)
		}
		if _, ok := props["tw"].(string); !ok {
			t.Fatalf("元素缺少 tw: %v", value)
		}
		for key, child := range props {
			if key == "tw" || key == "style" {
				continue
			}
			validateNode(t, child, depth+1)
		}
	default:
		t.Fatalf("未知节点类型 %T", node)
	}
}

func TestFixedTaskOmitsRefreshNow(t *testing.T) {
	payload := Build(sampleView(), Options{TaskType: "fixed"})
	if payload.RefreshNow != nil {
		t.Fatal("fixed 内容不应带 refreshNow")
	}
}

func TestFingerprintIgnoresUpdatedAt(t *testing.T) {
	first := sampleView()
	second := sampleView()
	second.UpdatedAt = "18:05"
	if ViewFingerprint(first) != ViewFingerprint(second) {
		t.Fatal("更新时间不应影响指纹")
	}
	second.Courses[0].Name = "线性代数"
	if ViewFingerprint(first) == ViewFingerprint(second) {
		t.Fatal("课程变化应改变指纹")
	}
}

func TestEmptyViewStillRenders(t *testing.T) {
	payload := Build(View{Date: "1/5", Weekday: "周一", Week: "假期中", EmptyHint: "今日无课"}, Options{TaskType: "loop"})
	raw, err := payload.JSON()
	if err != nil || len(raw) == 0 {
		t.Fatalf("空视图序列化失败: %v", err)
	}
}

func TestHybridPreset(t *testing.T) {
	raw, err := Build(sampleView(), Options{TaskType: "loop", Font: "hybrid"}).JSON()
	if err != nil {
		t.Fatalf("hybrid 序列化失败: %v", err)
	}
	if !bytes.Contains(raw, []byte("text-16-chillduansans font-bold")) {
		t.Fatal("hybrid 的课程名应保留粗黑字体")
	}
	if !bytes.Contains(raw, []byte("text-pixel-12-zpix")) {
		t.Fatal("hybrid 的次要文字应使用点阵字体")
	}
}

func TestFontPresets(t *testing.T) {
	pixelRaw, err := Build(sampleView(), Options{TaskType: "loop", Font: "pixel"}).JSON()
	if err != nil {
		t.Fatalf("pixel 序列化失败: %v", err)
	}
	if !bytes.Contains(pixelRaw, []byte("text-pixel-16")) {
		t.Fatal("pixel 预设应使用点阵字体")
	}
	sansRaw, err := Build(sampleView(), Options{TaskType: "loop", Font: "sans"}).JSON()
	if err != nil {
		t.Fatalf("sans 序列化失败: %v", err)
	}
	if !bytes.Contains(sansRaw, []byte("chillduansans")) {
		t.Fatal("sans 预设应使用描边字体")
	}
	if bytes.Contains(sansRaw, []byte("text-pixel")) {
		t.Fatal("sans 预设不应混入点阵字体")
	}
}
