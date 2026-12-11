package jxfw

import (
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"strings"
	"testing"
)

const lessonPage = `<!DOCTYPE html><html><head><title>课表</title></head><body>
<script>
// 全学期课表
var kbxx = [{"kcmc":"高等数学","kcbh":"B001","jxbmc":"1班","jcdm2":"01,02","zcs":"1-16",
"xq":"1","jxcdmcs":"教3-201","teaxms":"张三[主]","kcrwdm":"CR001","sknrjj":"&lt;p&gt;极限&lt;/p&gt;"},
{"kcmc":"体育（1）","kcbh":"B002","jxbmc":"","jcdm2":"03-04","zcs":"1,3,5,7",
"xq":"3","jxcdmcs":"体育馆,体育馆","teaxms":"李四","kcrwdm":"","sknrjj":null}];
</script></body></html>`

func TestParseLessons(t *testing.T) {
	lessons, err := ParseLessons(lessonPage)
	if err != nil {
		t.Fatalf("解析失败: %v", err)
	}
	if len(lessons) != 2 {
		t.Fatalf("期望 2 条课程，实际 %d", len(lessons))
	}
	if lessons[0].Kcmc != "高等数学" || lessons[0].Xq != "1" {
		t.Fatalf("字段解析错误: %+v", lessons[0])
	}
	if got := CleanContent(lessons[0].Sknrjj); got != "极限" {
		t.Fatalf("授课内容清洗错误: %q", got)
	}
	if got := NormalizeCourseName(lessons[1].Kcmc); got != "体育" {
		t.Fatalf("体育课名归一化错误: %q", got)
	}
	if got := NormalizeRoom(lessons[1].Jxcdmcs); got != "体育馆" {
		t.Fatalf("教室去重错误: %q", got)
	}
	if got := CleanTeacher(lessons[0].Teaxms); got != "张三" {
		t.Fatalf("教师清洗错误: %q", got)
	}
}

func TestParseLessonsWithoutPayload(t *testing.T) {
	lessons, err := ParseLessons("<html><body>请先登录</body></html>")
	if err != nil || lessons != nil {
		t.Fatalf("无课表数据时不应报错: %v %v", lessons, err)
	}
}

func TestNumberList(t *testing.T) {
	cases := []struct {
		text string
		want []int
	}{
		{"1-4", []int{1, 2, 3, 4}},
		{"01,02", []int{1, 2}},
		{"3-1", []int{1, 2, 3}},
		{"1,3,5-7", []int{1, 3, 5, 6, 7}},
		{" , ", nil},
		{"31", nil},
	}
	for _, item := range cases {
		got := NumberList(item.text, 1, 30)
		if len(got) != len(item.want) {
			t.Fatalf("%q => %v, 期望 %v", item.text, got, item.want)
		}
		for index := range got {
			if got[index] != item.want[index] {
				t.Fatalf("%q => %v, 期望 %v", item.text, got, item.want)
			}
		}
	}
}

func TestParseExams(t *testing.T) {
	body := `{"total":1,"rows":[{"ksrcdm":"E1","kcmc":"大学物理","ksrq":"2026-01-12",
"kssj":"09:00--11:00","zc":"18","kscdmc":"教2-101","ksaplxmc":"期末考试","xqmc":"大学城"}]}`
	exams, err := ParseExams(body)
	if err != nil {
		t.Fatalf("解析考试失败: %v", err)
	}
	if len(exams) != 1 || exams[0].Ksrcdm != "E1" || exams[0].Kssj != "09:00--11:00" {
		t.Fatalf("考试字段错误: %+v", exams)
	}
}

func TestParseWeekDays(t *testing.T) {
	array := `[[{"kcmc":"x"}], [{"rq":"2025-09-08","xq":"1","xqmc":"1"}]]`
	days, err := ParseWeekDays(array)
	if err != nil || len(days) != 1 {
		t.Fatalf("数组形式解析失败: %v %v", days, err)
	}
	if got := FirstMonday(days); got != "2025-09-08" {
		t.Fatalf("首个周一错误: %q", got)
	}
	wrapped := `{"data": [[], [{"rq":"2026-02-23","xq":"1"}]]}`
	days, err = ParseWeekDays(wrapped)
	if err != nil || FirstMonday(days) != "2026-02-23" {
		t.Fatalf("对象形式解析失败: %v %v", days, err)
	}
}

func TestExamTimes(t *testing.T) {
	cases := []struct{ span, start, end string }{
		{"09:00--11:00", "09:00", "11:00"},
		{"09:00-11:00", "09:00", "11:00"},
		{"14:30", "14:30", "14:30"},
	}
	for _, item := range cases {
		start, end, ok := ExamTimes("2026-01-12", item.span)
		if !ok || start != item.start || end != item.end {
			t.Fatalf("%q => %q %q %v", item.span, start, end, ok)
		}
	}
	if _, _, ok := ExamTimes("2026/01/12", "09:00"); ok {
		t.Fatal("非法日期应返回 false")
	}
}

func TestEncryptPasswordRoundTrip(t *testing.T) {
	const salt = "abcdefgh12345678"
	const password = "p@ssw0rd"
	encoded, err := encryptPassword(password, salt)
	if err != nil {
		t.Fatalf("加密失败: %v", err)
	}
	raw, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		t.Fatalf("base64 解码失败: %v", err)
	}
	if len(raw)%16 != 0 {
		t.Fatalf("密文长度应是 16 的倍数: %d", len(raw))
	}
	// The IV is random and not transmitted, so only the first block is opaque.
	// Every following block still proves the key, the CBC mode and PKCS7.
	block, err := aes.NewCipher([]byte(salt))
	if err != nil {
		t.Fatalf("初始化 AES 失败: %v", err)
	}
	plain := make([]byte, len(raw))
	cipher.NewCBCDecrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(plain, raw)
	payload := unpadForTest(t, plain)
	if len(payload) != 64+len(password) {
		t.Fatalf("明文长度应为 64+密码，实际 %d", len(payload))
	}
	if !strings.HasSuffix(string(payload), password) {
		t.Fatalf("明文尾部不是密码: %q", payload[len(payload)-len(password):])
	}
	for _, char := range payload[16:64] {
		if strings.IndexByte(randomChars, char) < 0 {
			t.Fatalf("随机前缀出现非法字符 %q", char)
		}
	}
}

func unpadForTest(t *testing.T, data []byte) []byte {
	t.Helper()
	if len(data) == 0 {
		t.Fatal("空明文")
	}
	padding := int(data[len(data)-1])
	if padding <= 0 || padding > aes.BlockSize || padding > len(data) {
		t.Fatalf("PKCS7 填充非法: %d", padding)
	}
	return data[:len(data)-padding]
}

func TestLostSession(t *testing.T) {
	if !lostSession(`<html>使用统一认证中心登录</html>`) {
		t.Fatal("登录页应判定为会话失效")
	}
	if lostSession(`<script>var kbxx = [];</script>`) {
		t.Fatal("课表页不应判定为会话失效")
	}
	if lostSession(`{"rows":[]}`) {
		t.Fatal("JSON 不应判定为会话失效")
	}
}
