// Command dotd syncs the GDUT teaching-affairs timetable and keeps a Dot.
// Quote/0 e-paper card up to date.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	// Embedded tzdata keeps Asia/Shanghai working in scratch/distroless images.
	_ "time/tzdata"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
	"github.com/sseaan/GDUT-Helper/server/internal/config"
	"github.com/sseaan/GDUT-Helper/server/internal/dot"
	"github.com/sseaan/GDUT-Helper/server/internal/jxfw"
	"github.com/sseaan/GDUT-Helper/server/internal/preview"
	"github.com/sseaan/GDUT-Helper/server/internal/service"
)

var version = "dev"

const usage = `dotd - GDUT Helper 墨水屏推送服务

用法:
  dotd [全局参数] <命令> [命令参数]

命令:
  run       常驻运行：按 schedule.times 推送卡片，并按 refresh_hours 同步教务
  sync      立即同步一次教务课表与考试
  push      渲染并推送一次卡片（默认会先按需同步）
  render    只渲染：输出 Canvas JSON，可生成 HTML 预览
  devices   列出 API 密钥可访问的设备
  check     检查配置、缓存与上次推送状态
  debug-login  诊断教务登录：逐步打印跳转与落地页判定（不打印凭据）
  version   打印版本

全局参数:
  -config <path>   配置文件路径（默认 $DOTD_CONFIG 或 ./config.yaml）
  -v               输出调试日志

示例:
  dotd -config config.yaml render --html card.html
  dotd -config config.yaml push --dry-run
  dotd -config config.yaml sync
`

func main() {
	configPath := os.Getenv("DOTD_CONFIG")
	if configPath == "" {
		configPath = "config.yaml"
	}
	command, rest, err := splitCommand(os.Args[1:], &configPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	logger := newLogger(false)
	if err := dispatch(command, rest, configPath, logger); err != nil {
		if errors.Is(err, errHelp) {
			return
		}
		logger.Error("执行失败", "command", command, "err", err.Error())
		if hint := hintFor(err); hint != "" {
			fmt.Fprintln(os.Stderr, "提示:", hint)
		}
		os.Exit(1)
	}
}

var errHelp = errors.New("help")

// splitCommand peels the global -config / -v flags off before the command.
func splitCommand(args []string, configPath *string) (string, []string, error) {
	command := ""
	rest := make([]string, 0, len(args))
	for index := 0; index < len(args); index++ {
		arg := args[index]
		switch {
		case command == "" && (arg == "-h" || arg == "--help" || arg == "help"):
			fmt.Print(usage)
			return "", nil, errHelp
		case command == "" && (arg == "-config" || arg == "--config"):
			if index+1 >= len(args) {
				return "", nil, errors.New("-config 需要一个路径")
			}
			*configPath = args[index+1]
			index++
		case command == "" && strings.HasPrefix(arg, "-config="):
			*configPath = strings.TrimPrefix(arg, "-config=")
		case command == "" && (arg == "-v" || arg == "--verbose"):
			// handled in newLogger through the env
			os.Setenv("DOTD_DEBUG", "1")
		case command == "":
			command = arg
		default:
			rest = append(rest, arg)
		}
	}
	if command == "" {
		command = "run"
	}
	return command, rest, nil
}

func dispatch(command string, args []string, configPath string, logger *slog.Logger) error {
	switch command {
	case "version":
		fmt.Printf("dotd %s\n", version)
		return nil
	case "run":
		return runCommand(args, configPath, logger)
	case "sync":
		return syncCommand(args, configPath, logger)
	case "push":
		return pushCommand(args, configPath, logger)
	case "render":
		return renderCommand(args, configPath, logger)
	case "devices":
		return devicesCommand(args, configPath, logger)
	case "check":
		return checkCommand(args, configPath, logger)
	case "debug-login":
		return debugLoginCommand(args, configPath, logger)
	default:
		fmt.Print(usage)
		return fmt.Errorf("未知命令 %q", command)
	}
}

func runCommand(args []string, configPath string, logger *slog.Logger) error {
	flags := flag.NewFlagSet("run", flag.ContinueOnError)
	if err := flags.Parse(args); err != nil {
		return err
	}
	svc, err := newService(configPath, logger)
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	return svc.Run(ctx)
}

func syncCommand(args []string, configPath string, logger *slog.Logger) error {
	flags := flag.NewFlagSet("sync", flag.ContinueOnError)
	if err := flags.Parse(args); err != nil {
		return err
	}
	svc, err := newService(configPath, logger)
	if err != nil {
		return err
	}
	snapshot, changed, err := svc.EnsureSnapshot(context.Background(), true)
	if err != nil {
		if snapshot != nil {
			fmt.Println("同步失败，仍保留上次缓存:", snapshot.FetchedAt.In(svc.Location()).Format("2006-01-02 15:04"))
		}
		return err
	}
	fmt.Printf("学期: %s (%s)\n", snapshot.TermLabel, snapshot.Term)
	fmt.Printf("开学: %s  总周数: %d\n", snapshot.StartDate, snapshot.TotalWeeks)
	fmt.Printf("课程: %d 条  考试: %d 场  有变化: %v\n", len(snapshot.Lessons), len(snapshot.Exams), changed)
	return nil
}

func pushCommand(args []string, configPath string, logger *slog.Logger) error {
	flags := flag.NewFlagSet("push", flag.ContinueOnError)
	force := flags.Bool("force", false, "内容未变化也推送")
	dryRun := flags.Bool("dry-run", false, "只渲染，不请求 Dot")
	noSync := flags.Bool("no-sync", false, "跳过教务同步，直接用缓存")
	html := flags.String("html", "", "同时输出 HTML 预览路径")
	at := flags.String("at", "", "模拟时间，格式 2006-01-02T15:04")
	if err := flags.Parse(args); err != nil {
		return err
	}
	svc, err := newService(configPath, logger)
	if err != nil {
		return err
	}
	when, err := parseAt(*at, svc.Location())
	if err != nil {
		return err
	}
	result, err := svc.Push(context.Background(), when, service.PushOptions{
		Force:  *force,
		DryRun: *dryRun,
		Sync:   !*noSync,
	})
	if result != nil {
		printView(result.View)
		if *html != "" {
			if writeErr := preview.WriteFile(*html, result.View); writeErr != nil {
				logger.Warn("写预览失败", "err", writeErr)
			} else {
				fmt.Println("预览:", *html)
			}
		}
		if *dryRun {
			raw, _ := result.Payload.JSON()
			fmt.Println(string(raw))
			fmt.Println("指纹:", result.Fingerprint)
		} else if result.Skipped {
			fmt.Println("内容未变化，已跳过推送（-force 可强制）")
		}
	}
	return err
}

func renderCommand(args []string, configPath string, logger *slog.Logger) error {
	flags := flag.NewFlagSet("render", flag.ContinueOnError)
	html := flags.String("html", "", "输出 HTML 预览到文件")
	out := flags.String("out", "", "输出 Canvas JSON 到文件（默认打印）")
	at := flags.String("at", "", "模拟时间，格式 2006-01-02T15:04")
	if err := flags.Parse(args); err != nil {
		return err
	}
	svc, err := newService(configPath, logger)
	if err != nil {
		return err
	}
	snapshot, err := svc.Snapshot()
	if err != nil {
		return err
	}
	when, err := parseAt(*at, svc.Location())
	if err != nil {
		return err
	}
	view := svc.BuildView(snapshot, when)
	payload := svc.Payload(view)
	printView(view)
	if *html != "" {
		if err := preview.WriteFile(*html, view); err != nil {
			return err
		}
		fmt.Println("预览:", *html)
	}
	raw, err := payload.JSON()
	if err != nil {
		return err
	}
	if *out != "" {
		if err := os.WriteFile(*out, append(raw, '\n'), 0o644); err != nil {
			return err
		}
		fmt.Println("JSON:", *out)
	} else {
		fmt.Println(string(raw))
	}
	fmt.Println("指纹:", canvas.ViewFingerprint(view))
	return nil
}

func devicesCommand(args []string, configPath string, logger *slog.Logger) error {
	flags := flag.NewFlagSet("devices", flag.ContinueOnError)
	if err := flags.Parse(args); err != nil {
		return err
	}
	cfg, err := config.Load(configPath)
	if err != nil {
		return err
	}
	if cfg.Dot.APIKey == "" {
		return errors.New("缺少 Dot API 密钥（dot.api_key / dot.api_key_file / DOT_API_KEY）")
	}
	client := dot.New(cfg.Dot.BaseURL, cfg.Dot.APIKey, cfg.Network.Proxy)
	devices, err := client.Devices(context.Background())
	if err != nil {
		return err
	}
	if len(devices) == 0 {
		fmt.Println("未解析到设备：确认密钥属于当前账号，或直接在 Dot App 的设备详情里抄序列号")
		return nil
	}
	for _, device := range devices {
		fmt.Printf("%-24s  %-16s  %s\n", device.ID, device.Alias, device.Model)
	}
	return nil
}

func checkCommand(args []string, configPath string, logger *slog.Logger) error {
	flags := flag.NewFlagSet("check", flag.ContinueOnError)
	if err := flags.Parse(args); err != nil {
		return err
	}
	svc, err := newService(configPath, logger)
	if err != nil {
		return err
	}
	cfg := svc.Config()
	status, err := svc.Status()
	if err != nil {
		return err
	}
	fmt.Printf("时区: %s\n", cfg.Timezone)
	fmt.Printf("设备: %s  列表: %s\n", orDash(cfg.Dot.DeviceID), cfg.Dot.TaskType)
	fmt.Printf("推送时间: %s  同步周期: %dh\n", strings.Join(cfg.Schedule.Times, ", "), cfg.Jxfw.RefreshHours)
	fmt.Println()
	if status.SnapshotEmpty {
		fmt.Println("课表缓存: 尚未同步（先运行 dotd sync）")
	} else {
		fmt.Printf("课表缓存: %s\n", status.SnapshotAt.In(svc.Location()).Format("2006-01-02 15:04"))
		fmt.Printf("学期: %s  开学: %s  总周数: %d\n", status.TermLabel, status.StartDate, status.TotalWeeks)
		fmt.Printf("课程: %d 条  考试: %d 场\n", status.Lessons, status.Exams)
		if status.NextExam != "" {
			fmt.Printf("下一场考试: %s\n", status.NextExam)
		}
	}
	if status.LastPushAt.IsZero() {
		fmt.Println("上次推送: 无")
	} else {
		fmt.Printf("上次推送: %s\n", status.LastPushAt.In(svc.Location()).Format("2006-01-02 15:04"))
	}
	if status.LastError != "" {
		fmt.Printf("上次错误: %s\n", status.LastError)
	}
	fmt.Println()
	printView(status.View)
	return nil
}

// debugLoginCommand walks the CAS login once and prints the hop trace, which is
// what "学校改了登录页" usually needs. Credentials never appear in the output.
func debugLoginCommand(args []string, configPath string, logger *slog.Logger) error {
	flags := flag.NewFlagSet("debug-login", flag.ContinueOnError)
	if err := flags.Parse(args); err != nil {
		return err
	}
	cfg, err := config.Load(configPath)
	if err != nil {
		return err
	}
	if err := cfg.ValidateJxfw(); err != nil {
		return err
	}
	ctx := context.Background()
	session, loginErr := jxfw.Login(ctx, cfg.Jxfw.Username, cfg.Jxfw.Password, cfg.Network.Proxy)
	if session != nil {
		for _, step := range session.LoginTrace() {
			fmt.Println(" ", step)
		}
	}
	if loginErr != nil {
		return loginErr
	}
	status, body, err := session.DebugGet(ctx, jxfw.JxfwBase+"/login!welcome.action",
		jxfw.JxfwBase+"/default!index.action")
	if err != nil {
		return err
	}
	fmt.Printf("欢迎页: HTTP %d  %d 字节  登录页=%v\n", status, len(body), jxfw.IsLoginPage(body))
	if jxfw.IsLoginPage(body) {
		return errors.New("统一认证通过但教务未建立会话")
	}
	fmt.Println("会话正常，可以运行 dotd sync")
	return nil
}

func newLogger(debug bool) *slog.Logger {
	level := slog.LevelInfo
	if debug || os.Getenv("DOTD_DEBUG") == "1" {
		level = slog.LevelDebug
	}
	return slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: level}))
}

func newService(configPath string, logger *slog.Logger) (*service.Service, error) {
	cfg, err := config.Load(configPath)
	if err != nil {
		return nil, err
	}
	if configPath != "" {
		if abs, absErr := filepath.Abs(configPath); absErr == nil {
			logger.Debug("使用配置", "path", abs)
		}
	}
	return service.New(cfg, logger)
}

func printView(view canvas.View) {
	fmt.Printf("卡片: %s %s · %s\n", view.Date, view.Weekday, view.Week)
	if len(view.Courses) == 0 {
		fmt.Printf("  %s\n", view.EmptyHint)
	}
	for _, course := range view.Courses {
		line := fmt.Sprintf("  %s  %s", course.Time, course.Name)
		if course.Room != "" {
			line += "  " + course.Room
		}
		fmt.Println(line)
	}
	if view.Extra > 0 {
		fmt.Printf("  （另 %d 门）\n", view.Extra)
	}
	if view.Exam != nil {
		fmt.Printf("  考试: %s %s %s\n", view.Exam.Title, view.Exam.When, view.Exam.Room)
	} else {
		fmt.Println("  考试: 暂无安排")
	}
	if view.Holiday != nil {
		fmt.Printf("  假期: %s %s %s\n", view.Holiday.Name, view.Holiday.When, view.Holiday.Note)
	} else {
		fmt.Println("  假期: 学期间")
	}
	if view.UpdatedAt != "" {
		fmt.Printf("  更新: %s\n", view.UpdatedAt)
	}
}

func parseAt(value string, loc *time.Location) (time.Time, error) {
	if strings.TrimSpace(value) == "" {
		return time.Now().In(loc), nil
	}
	parsed, err := time.ParseInLocation("2006-01-02T15:04", value, loc)
	if err != nil {
		return time.Time{}, fmt.Errorf("时间格式应为 2006-01-02T15:04: %w", err)
	}
	return parsed, nil
}

func hintFor(err error) string {
	switch jxfw.KindOf(err) {
	case jxfw.KindCaptcha:
		return "在浏览器登录一次 jxfw 通过滑块，再重试；服务器不能自动过验证码。"
	case jxfw.KindCredentials:
		return "检查 jxfw.username / 密码是否为教务账号（不是统一认证外的其它账号）。"
	case jxfw.KindSession:
		return "会话反复失效通常是密码改动或教务维护，稍后重试。"
	}
	if errors.Is(err, dot.ErrUnauthorized) {
		return "在 Dot App 的「更多 → API 密钥」重新生成，并更新 dot.api_key_file。"
	}
	if errors.Is(err, dot.ErrNotFound) {
		return "用 dotd devices 确认设备序列号，并确认设备列表里已有「画板 API」内容。"
	}
	if engineHint := strings.Contains(err.Error(), "未知时区"); engineHint {
		return "镜像里通常缺少 tzdata：设置 timezone: Asia/Shanghai 或安装 tzdata。"
	}
	return ""
}

func orDash(value string) string {
	if strings.TrimSpace(value) == "" {
		return "-"
	}
	return value
}
