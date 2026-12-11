// Package config loads the dotd configuration file.
//
// Secrets may live in the YAML, but the documented path is a 0600 file or an
// environment variable: this service holds the school password on a machine
// that is always on, which is a different risk profile from the phone app.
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
	Jxfw     JxfwConfig     `yaml:"jxfw"`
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

// JxfwConfig controls the jxfw login and sync.
type JxfwConfig struct {
	Username     string `yaml:"username"`
	Password     string `yaml:"password"`
	PasswordFile string `yaml:"password_file"`
	Term         string `yaml:"term"`          // e.g. 202501; empty means derive from today
	StartDate    string `yaml:"start_date"`    // optional override when week 1 cannot be fetched
	RefreshHours int    `yaml:"refresh_hours"` // cache lifetime before a re-sync

	passwordFileErr string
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
		Jxfw: JxfwConfig{
			RefreshHours: 6,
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
	if v := env("GDUT_USERNAME"); v != "" {
		cfg.Jxfw.Username = v
	}
	if v := os.Getenv("GDUT_PASSWORD"); v != "" {
		cfg.Jxfw.Password = v
		cfg.Jxfw.PasswordFile = ""
	}
	if v := env("GDUT_TERM"); v != "" {
		cfg.Jxfw.Term = v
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
	c.Jxfw.PasswordFile = resolve(c.Jxfw.PasswordFile)
	c.Dot.APIKeyFile = resolve(c.Dot.APIKeyFile)
	c.Holidays.File = resolve(c.Holidays.File)
	if c.State.Cache != "" && !filepath.IsAbs(c.State.Cache) {
		c.State.Cache = filepath.Join(c.State.Dir, c.State.Cache)
	}
	if c.State.File != "" && !filepath.IsAbs(c.State.File) {
		c.State.File = filepath.Join(c.State.Dir, c.State.File)
	}
	if c.State.Dir != "" && !filepath.IsAbs(c.State.Dir) {
		c.State.Dir = filepath.Join(dir, c.State.Dir)
	}
}

func (c *Config) finalize() error {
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
	// A missing secrets file must not stop `render` or `push --dry-run`; the
	// error surfaces only when the value is actually needed.
	if c.Jxfw.Password == "" && c.Jxfw.PasswordFile != "" {
		if raw, err := os.ReadFile(c.Jxfw.PasswordFile); err != nil {
			c.Jxfw.passwordFileErr = err.Error()
		} else {
			c.Jxfw.Password = strings.TrimRight(string(raw), "\r\n")
		}
	}
	if c.Dot.APIKey == "" && c.Dot.APIKeyFile != "" {
		if raw, err := os.ReadFile(c.Dot.APIKeyFile); err != nil {
			c.Dot.apiKeyFileErr = err.Error()
		} else {
			c.Dot.APIKey = strings.TrimSpace(string(raw))
		}
	}
	if c.Jxfw.RefreshHours <= 0 {
		c.Jxfw.RefreshHours = 6
	}
	return nil
}

// ValidateJxfw checks the fields needed for a sync.
func (c *Config) ValidateJxfw() error {
	if strings.TrimSpace(c.Jxfw.Username) == "" {
		return errors.New("缺少 jxfw.username（或 GDUT_USERNAME）")
	}
	if c.Jxfw.Password == "" {
		if c.Jxfw.passwordFileErr != "" {
			return fmt.Errorf("读取 jxfw.password_file 失败: %s", c.Jxfw.passwordFileErr)
		}
		return errors.New("缺少教务密码（jxfw.password / jxfw.password_file / GDUT_PASSWORD）")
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
