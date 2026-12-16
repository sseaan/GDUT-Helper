package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func clearConfigEnv(t *testing.T) {
	t.Helper()
	for _, key := range []string{
		"DOTD_UPLOAD_TOKEN",
		"DOTD_UPLOAD_LISTEN",
		"DOT_DEVICE_ID",
		"DOT_API_KEY",
		"DOT_BASE_URL",
		"DOTD_TZ",
		"DOTD_STATE_DIR",
	} {
		t.Setenv(key, "")
	}
}

func writeConfigFile(t *testing.T, dir, body string) string {
	t.Helper()
	path := filepath.Join(dir, "config.yaml")
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatalf("写配置文件: %v", err)
	}
	return path
}

func TestDefaultsAndListenFallback(t *testing.T) {
	clearConfigEnv(t)
	cfg := Default()
	if cfg.Upload.Listen != "127.0.0.1:8787" {
		t.Fatalf("默认 upload.listen 错误: %q", cfg.Upload.Listen)
	}

	dir := t.TempDir()
	path := writeConfigFile(t, dir, "upload:\n  listen: \"\"\n")
	loaded, err := Load(path)
	if err != nil {
		t.Fatalf("加载配置失败: %v", err)
	}
	if loaded.Upload.Listen != "127.0.0.1:8787" {
		t.Fatalf("显式空 upload.listen 应回落默认本机地址，得到 %q", loaded.Upload.Listen)
	}

	cfg = Default()
	cfg.Upload.Listen = "   "
	cfg.Upload.Token = "1234567890abcdef"
	if err := cfg.ValidateUpload(); err != nil {
		t.Fatalf("校验上传配置失败: %v", err)
	}
	if cfg.Upload.Listen != "127.0.0.1:8787" {
		t.Fatalf("ValidateUpload 应回落空监听地址，得到 %q", cfg.Upload.Listen)
	}
}

func TestLoadResolvesRelativePaths(t *testing.T) {
	clearConfigEnv(t)
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "secrets"), 0o700); err != nil {
		t.Fatalf("创建目录: %v", err)
	}
	const uploadToken = "upload-token-1234567890"
	if err := os.WriteFile(filepath.Join(dir, "secrets", "upload.token"), []byte(uploadToken+"\n"), 0o600); err != nil {
		t.Fatalf("写 upload token: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "secrets", "dot.key"), []byte("dot-key\n"), 0o600); err != nil {
		t.Fatalf("写 dot key: %v", err)
	}
	path := writeConfigFile(t, dir, `timezone: Asia/Shanghai
upload:
  token: ""
  token_file: "secrets/upload.token"
dot:
  api_key: ""
  api_key_file: "secrets/dot.key"
holidays:
  file: "holidays.yaml"
state:
  dir: "state"
  cache: "cache.json"
  file: "state.json"
`)
	cfg, err := Load(path)
	if err != nil {
		t.Fatalf("加载配置失败: %v", err)
	}
	want := map[string][2]string{
		"state.dir":        {cfg.State.Dir, filepath.Join(dir, "state")},
		"state.cache":      {cfg.State.Cache, filepath.Join(dir, "state", "cache.json")},
		"state.file":       {cfg.State.File, filepath.Join(dir, "state", "state.json")},
		"upload.tokenFile": {cfg.Upload.TokenFile, filepath.Join(dir, "secrets", "upload.token")},
		"dot.apiKeyFile":   {cfg.Dot.APIKeyFile, filepath.Join(dir, "secrets", "dot.key")},
		"holidays.file":    {cfg.Holidays.File, filepath.Join(dir, "holidays.yaml")},
	}
	for name, pair := range want {
		if pair[0] != pair[1] {
			t.Errorf("%s = %q，期望 %q", name, pair[0], pair[1])
		}
	}
	if cfg.Upload.Token != uploadToken {
		t.Fatalf("应从相对 token_file 读取并去掉末尾换行: %q", cfg.Upload.Token)
	}
	if err := cfg.ValidateUpload(); err != nil {
		t.Fatalf("读取 token 后应通过校验: %v", err)
	}
	if cfg.Dot.APIKey != "dot-key" {
		t.Fatalf("dot key 读取错误: %q", cfg.Dot.APIKey)
	}
}

func TestLoadStateFilesWhenStateDirEmpty(t *testing.T) {
	clearConfigEnv(t)
	dir := t.TempDir()
	path := writeConfigFile(t, dir, `state:
  dir: ""
  cache: "cache.json"
  file: "state.json"
`)
	cfg, err := Load(path)
	if err != nil {
		t.Fatalf("加载配置失败: %v", err)
	}
	if cfg.State.Cache != filepath.Join(dir, "cache.json") {
		t.Fatalf("state.cache 应相对配置文件目录解析: %q", cfg.State.Cache)
	}
	if cfg.State.File != filepath.Join(dir, "state.json") {
		t.Fatalf("state.file 应相对配置文件目录解析: %q", cfg.State.File)
	}
}

func TestLoadAbsoluteStatePathsUnchanged(t *testing.T) {
	clearConfigEnv(t)
	dir := t.TempDir()
	stateDir := filepath.Join(dir, "abs-state")
	cachePath := filepath.Join(dir, "elsewhere", "cache.json")
	statePath := filepath.Join(dir, "elsewhere", "state.json")
	path := writeConfigFile(t, dir, `state:
  dir: "`+stateDir+`"
  cache: "`+cachePath+`"
  file: "`+statePath+`"
`)
	cfg, err := Load(path)
	if err != nil {
		t.Fatalf("加载配置失败: %v", err)
	}
	if cfg.State.Dir != stateDir || cfg.State.Cache != cachePath || cfg.State.File != statePath {
		t.Fatalf("绝对路径不应被改写: dir=%q cache=%q file=%q", cfg.State.Dir, cfg.State.Cache, cfg.State.File)
	}
}

func TestUploadTokenAndListenEnvOverrides(t *testing.T) {
	clearConfigEnv(t)
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "secrets"), 0o700); err != nil {
		t.Fatalf("创建目录: %v", err)
	}
	const fileToken = "file-token-1234567890"
	if err := os.WriteFile(filepath.Join(dir, "secrets", "upload.token"), []byte(fileToken+"\n"), 0o600); err != nil {
		t.Fatalf("写 token 文件: %v", err)
	}
	path := writeConfigFile(t, dir, `upload:
  listen: "127.0.0.1:9000"
  token: ""
  token_file: "secrets/upload.token"
`)

	t.Run("文件作为默认来源", func(t *testing.T) {
		clearConfigEnv(t)
		cfg, err := Load(path)
		if err != nil {
			t.Fatalf("加载配置失败: %v", err)
		}
		if cfg.Upload.Token != fileToken {
			t.Fatalf("应从文件读取 token: %q", cfg.Upload.Token)
		}
		if cfg.Upload.Listen != "127.0.0.1:9000" {
			t.Fatalf("应保留 YAML 监听地址: %q", cfg.Upload.Listen)
		}
	})

	t.Run("环境变量优先于文件", func(t *testing.T) {
		clearConfigEnv(t)
		const envToken = "env-token-abcdefghij"
		t.Setenv("DOTD_UPLOAD_TOKEN", envToken)
		t.Setenv("DOTD_UPLOAD_LISTEN", "127.0.0.1:9100")
		cfg, err := Load(path)
		if err != nil {
			t.Fatalf("加载配置失败: %v", err)
		}
		if cfg.Upload.Token != envToken {
			t.Fatalf("DOTD_UPLOAD_TOKEN 应覆盖文件: %q", cfg.Upload.Token)
		}
		if cfg.Upload.TokenFile != "" {
			t.Fatalf("环境变量覆盖后不应继续保留 token_file: %q", cfg.Upload.TokenFile)
		}
		if cfg.Upload.Listen != "127.0.0.1:9100" {
			t.Fatalf("DOTD_UPLOAD_LISTEN 应覆盖配置: %q", cfg.Upload.Listen)
		}
		if err := cfg.ValidateUpload(); err != nil {
			t.Fatalf("环境变量 token 应通过校验: %v", err)
		}
	})

	t.Run("环境变量覆盖缺失文件", func(t *testing.T) {
		clearConfigEnv(t)
		missingPath := writeConfigFile(t, t.TempDir(), `upload:
  token: ""
  token_file: "secrets/missing.token"
`)
		const envToken = "env-token-missing1234"
		t.Setenv("DOTD_UPLOAD_TOKEN", envToken)
		cfg, err := Load(missingPath)
		if err != nil {
			t.Fatalf("缺失 token 文件不应阻断加载: %v", err)
		}
		if cfg.Upload.Token != envToken {
			t.Fatalf("应使用环境变量 token: %q", cfg.Upload.Token)
		}
		if err := cfg.ValidateUpload(); err != nil {
			t.Fatalf("环境变量覆盖后不应报文件错误: %v", err)
		}
	})
}

func TestValidateUpload(t *testing.T) {
	clearConfigEnv(t)
	cases := []struct {
		name    string
		token   string
		wantErr bool
	}{
		{"空 token", "", true},
		{"过短", "123456789012345", true},
		{"正好 16 位", "1234567890123456", false},
		{"可见符号", "!\"#$%&'()*+,-./:", false},
		{"波浪号边界", "~~~~~~~~~~~~~~~~", false},
		{"包含空格", "123456789012345 ", true},
		{"包含制表符", "1234567890\t123456", true},
		{"包含换行", "1234567890\n123456", true},
		{"包含 DEL", "123456789012345\x7f", true},
		{"包含非 ASCII", "12345678901234é", true},
	}
	for _, item := range cases {
		t.Run(item.name, func(t *testing.T) {
			cfg := Default()
			cfg.Upload.Token = item.token
			err := cfg.ValidateUpload()
			if item.wantErr && err == nil {
				t.Fatalf("token %q 应被拒绝", item.token)
			}
			if !item.wantErr && err != nil {
				t.Fatalf("token %q 应通过: %v", item.token, err)
			}
		})
	}

	dir := t.TempDir()
	path := writeConfigFile(t, dir, `upload:
  token: ""
  token_file: "secrets/missing.token"
`)
	cfg, err := Load(path)
	if err != nil {
		t.Fatalf("缺失 token 文件不应影响离线加载: %v", err)
	}
	if err := cfg.ValidateUpload(); err == nil || !strings.Contains(err.Error(), "读取 upload.token_file") {
		t.Fatalf("应报告 token 文件读取失败: %v", err)
	}

	badPath := writeConfigFile(t, t.TempDir(), "upload:\n  token: \"too-short\"\n")
	cfg, err = Load(badPath)
	if err != nil {
		t.Fatalf("不安全 token 不应影响离线加载: %v", err)
	}
	if err := cfg.ValidateUpload(); err == nil {
		t.Fatal("不安全 token 应被 ValidateUpload 拒绝")
	}
}

func TestLoadMissingFileUsesDefaultsAndOfflineLoad(t *testing.T) {
	clearConfigEnv(t)
	cfg, err := Load(filepath.Join(t.TempDir(), "missing.yaml"))
	if err != nil {
		t.Fatalf("缺失配置文件应使用默认值: %v", err)
	}
	if cfg.Upload.Listen != "127.0.0.1:8787" {
		t.Fatalf("默认 upload.listen 错误: %q", cfg.Upload.Listen)
	}
	if err := cfg.ValidateUpload(); err == nil {
		t.Fatal("缺少 token 时 ValidateUpload 应报错")
	}
}
