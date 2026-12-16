// Package config loads the dotd configuration file.
//
// Secrets may live in the YAML, but the documented path is a 0600 file or an
// environment variable.
package config

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"gopkg.in/yaml.v3"
)

// Config is the whole dotd configuration.
type Config struct {
	Timezone string         `yaml:"timezone"`
	Upload   UploadConfig   `yaml:"upload"`
	Dot      DotConfig      `yaml:"dot"`
	Card     CardConfig     `yaml:"card"`
	Schedule ScheduleConfig `yaml:"schedule"`
	Holidays HolidaysConfig `yaml:"holidays"`
	State    StateConfig    `yaml:"state"`
	Network  NetworkConfig  `yaml:"network"`
}

// NetworkConfig controls outbound HTTP.
type NetworkConfig struct {
	// Proxy is an explicit proxy URL. Empty means a direct connection,
	// ignoring HTTP(S)_PROXY from the environment.
	Proxy string `yaml:"proxy"`
}

// UploadConfig controls the semester timetable upload endpoint.
type UploadConfig struct {
	Listen    string `yaml:"listen"`
	Token     string `yaml:"token"`
	TokenFile string `yaml:"token_file"`

	tokenFileErr string
}

// DotConfig controls the device push.
type DotConfig struct {
	BaseURL     string `yaml:"base_url"`
	DeviceID    string `yaml:"device_id"`
	APIKey      string `yaml:"api_key"`
	APIKeyFile  string `yaml:"api_key_file"`
	TaskType    string `yaml:"task_type"` // loop | fixed
	TaskKey     string `yaml:"task_key"`
	TaskAlias   string `yaml:"task_alias"`
	RefreshNow  bool   `yaml:"refresh_now"`
	Border      int    `yaml:"border"`
	MaxAttempts int    `yaml:"max_attempts"`

	apiKeyFileErr string
}

// CardConfig controls what fits on the 296x152 panel.
type CardConfig struct {
	MaxCourses int    `yaml:"max_courses"`
	ShowUpdate bool   `yaml:"show_update"`
	Font       string `yaml:"font"` // pixel | sans
}

// ScheduleConfig controls when the card is pushed.
type ScheduleConfig struct {
	Times   []string `yaml:"times"`    // local HH:MM
	CatchUp bool     `yaml:"catch_up"` // push on startup when today's slot already passed
}

// HolidaysConfig points at the term holiday table.
type HolidaysConfig struct {
	File string `yaml:"file"`
	// Derive takes the winter/summer holiday from the term's last commitment
	// (last exam, or the last class) instead of the nominal teaching weeks.
	Derive bool `yaml:"derive"`
}

// StateConfig points at the cache and state files.
type StateConfig struct {
	Dir   string `yaml:"dir"`
	Cache string `yaml:"cache"`
	File  string `yaml:"file"`
}

// Default returns the documented defaults.
func Default() Config {
	return Config{
		Timezone: "Asia/Shanghai",
		Upload: UploadConfig{
			Listen: "127.0.0.1:8787",
		},
		Dot: DotConfig{
			BaseURL:     "https://dot.mindreset.tech",
			TaskType:    "loop",
			TaskAlias:   "GDUT Helper",
			RefreshNow:  true,
			MaxAttempts: 3,
		},
		Card: CardConfig{
			MaxCourses: 3,
			ShowUpdate: true,
			Font:       "hybrid",
		},
		Schedule: ScheduleConfig{
			Times:   []string{"07:00", "17:00"},
			CatchUp: true,
		},
		Holidays: HolidaysConfig{
			File:   "holidays.yaml",
			Derive: true,
		},
		State: StateConfig{
			Dir:   "state",
			Cache: "cache.json",
			File:  "state.json",
		},
	}
}

// Load reads the file (missing file means defaults), applies env overrides and
// resolves relative paths against the config directory.
func Load(path string) (Config, error) {
	cfg := Default()
	dir := "."
	if path != "" {
		raw, err := os.ReadFile(path)
		switch {
		case err == nil:
			if err := yaml.Unmarshal(raw, &cfg); err != nil {
				return cfg, fmt.Errorf("解析 %s: %w", path, err)
			}
			dir = filepath.Dir(path)
		case errors.Is(err, os.ErrNotExist):
			// Running with env only is a valid setup.
		default:
			return cfg, fmt.Errorf("读取 %s: %w", path, err)
		}
	}
	applyEnv(&cfg)
	cfg.resolvePaths(dir)
	if err := cfg.finalize(); err != nil {
		return cfg, err
	}
	return cfg, nil
}

func applyEnv(cfg *Config) {
	env := func(key string) string { return strings.TrimSpace(os.Getenv(key)) }
	if v := os.Getenv("DOTD_UPLOAD_TOKEN"); v != "" {
		cfg.Upload.Token = v
		cfg.Upload.TokenFile = ""
	}
	if v := env("DOTD_UPLOAD_LISTEN"); v != "" {
		cfg.Upload.Listen = v
	}
	if v := env("DOT_DEVICE_ID"); v != "" {
		cfg.Dot.DeviceID = v
	}
	if v := env("DOT_API_KEY"); v != "" {
		cfg.Dot.APIKey = v
		cfg.Dot.APIKeyFile = ""
	}
	if v := env("DOT_BASE_URL"); v != "" {
		cfg.Dot.BaseURL = v
	}
	if v := env("DOTD_TZ"); v != "" {
		cfg.Timezone = v
	}
	if v := env("DOTD_STATE_DIR"); v != "" {
		cfg.State.Dir = v
	}
}

func (c *Config) resolvePaths(dir string) {
	resolve := func(p string) string {
		if p == "" || filepath.IsAbs(p) {
			return p
		}
		return filepath.Join(dir, p)
	}
	c.Dot.APIKeyFile = resolve(c.Dot.APIKeyFile)
	c.Upload.TokenFile = resolve(c.Upload.TokenFile)
	c.Holidays.File = resolve(c.Holidays.File)
	c.State.Dir = resolve(c.State.Dir)
	stateDir := c.State.Dir
	if stateDir == "" {
		stateDir = dir
	}
	if c.State.Cache != "" && !filepath.IsAbs(c.State.Cache) {
		c.State.Cache = filepath.Join(stateDir, c.State.Cache)
	}
	if c.State.File != "" && !filepath.IsAbs(c.State.File) {
		c.State.File = filepath.Join(stateDir, c.State.File)
	}
}

func (c *Config) finalize() error {
	c.Upload.Listen = strings.TrimSpace(c.Upload.Listen)
	if c.Upload.Listen == "" {
		c.Upload.Listen = "127.0.0.1:8787"
	}
	if c.Dot.TaskType == "" {
		c.Dot.TaskType = "loop"
	}
	if c.Dot.TaskType != "loop" && c.Dot.TaskType != "fixed" {
		return fmt.Errorf("dot.task_type 只能是 loop 或 fixed，当前为 %q", c.Dot.TaskType)
	}
	if c.Dot.MaxAttempts <= 0 {
		c.Dot.MaxAttempts = 3
	}
	if c.Card.MaxCourses <= 0 {
		c.Card.MaxCourses = 3
	}
	if c.Card.Font == "" {
		c.Card.Font = "hybrid"
	}
	switch c.Card.Font {
	case "pixel", "sans", "hybrid":
	default:
		return fmt.Errorf("card.font 只能是 pixel、sans 或 hybrid，当前为 %q", c.Card.Font)
	}
	if len(c.Schedule.Times) == 0 {
		c.Schedule.Times = []string{"07:00"}
	}
	for _, slot := range c.Schedule.Times {
		if _, _, err := ParseClock(slot); err != nil {
			return err
		}
	}
	// A missing secrets file must not stop `render` or `check`; the error
	// surfaces only when the value is actually needed.
	if c.Upload.Token == "" && c.Upload.TokenFile != "" {
		if raw, err := os.ReadFile(c.Upload.TokenFile); err != nil {
			c.Upload.tokenFileErr = err.Error()
		} else {
			c.Upload.Token = strings.TrimRight(string(raw), "\r\n")
		}
	}
	if c.Dot.APIKey == "" && c.Dot.APIKeyFile != "" {
		if raw, err := os.ReadFile(c.Dot.APIKeyFile); err != nil {
			c.Dot.apiKeyFileErr = err.Error()
		} else {
			c.Dot.APIKey = strings.TrimSpace(string(raw))
		}
	}
	return nil
}

// ValidateUpload checks the fields needed to serve timetable uploads.
func (c *Config) ValidateUpload() error {
	c.Upload.Listen = strings.TrimSpace(c.Upload.Listen)
	if c.Upload.Listen == "" {
		c.Upload.Listen = "127.0.0.1:8787"
	}
	token := c.Upload.Token
	if token == "" {
		if c.Upload.tokenFileErr != "" {
			return fmt.Errorf("读取 upload.token_file 失败: %s", c.Upload.tokenFileErr)
		}
		return errors.New("缺少 upload token（upload.token / upload.token_file / DOTD_UPLOAD_TOKEN）")
	}
	if len(token) < 16 {
		return fmt.Errorf("upload token 至少需要 16 个可见 ASCII 字符，当前长度 %d", len(token))
	}
	for index := 0; index < len(token); index++ {
		char := token[index]
		if char < 0x21 || char > 0x7e {
			return fmt.Errorf("upload token 只能包含可见 ASCII 字符且不能有空白（第 %d 个字符无效）", index+1)
		}
	}
	return nil
}

// ValidateDot checks the fields needed for a push.
func (c *Config) ValidateDot() error {
	if strings.TrimSpace(c.Dot.DeviceID) == "" {
		return errors.New("缺少 dot.device_id（或 DOT_DEVICE_ID）")
	}
	if c.Dot.APIKey == "" {
		if c.Dot.apiKeyFileErr != "" {
			return fmt.Errorf("读取 dot.api_key_file 失败: %s", c.Dot.apiKeyFileErr)
		}
		return errors.New("缺少 Dot API 密钥（dot.api_key / dot.api_key_file / DOT_API_KEY）")
	}
	return nil
}

// ParseClock parses "HH:MM" into hour and minute.
func ParseClock(value string) (int, int, error) {
	value = strings.TrimSpace(value)
	parts := strings.Split(value, ":")
	if len(parts) != 2 {
		return 0, 0, fmt.Errorf("时间格式应为 HH:MM，当前为 %q", value)
	}
	hour, err := strconv.Atoi(parts[0])
	if err != nil {
		return 0, 0, fmt.Errorf("时间格式应为 HH:MM，当前为 %q", value)
	}
	minute, err := strconv.Atoi(parts[1])
	if err != nil || hour < 0 || hour > 23 || minute < 0 || minute > 59 {
		return 0, 0, fmt.Errorf("时间格式应为 HH:MM，当前为 %q", value)
	}
	return hour, minute, nil
}
