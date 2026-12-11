// Package dot is a minimal client for the Dot. device OpenAPI.
//
// Only the endpoints this service needs: list devices (for `dotd devices`) and
// write Canvas content. Rate-limit, auth and not-found failures stay typed so
// the scheduler can decide between retrying and stopping.
package dot

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/sseaan/GDUT-Helper/server/internal/canvas"
	"github.com/sseaan/GDUT-Helper/server/internal/netx"
)

// Errors returned by the client.
var (
	// ErrUnauthorized means the API key was rejected; retrying cannot help.
	ErrUnauthorized = fmt.Errorf("Dot API 密钥无效或已被删除")
	// ErrNotFound means the device serial or task key is wrong.
	ErrNotFound = fmt.Errorf("设备序列号或任务不存在")
)

// RateLimitError carries the Retry-After hint.
type RateLimitError struct {
	RetryAfter time.Duration
}

func (e *RateLimitError) Error() string {
	return fmt.Sprintf("Dot 接口限速，需等待 %s", e.RetryAfter)
}

// APIError is any other non-2xx answer.
type APIError struct {
	Status  int
	Message string
}

func (e *APIError) Error() string {
	if e.Message == "" {
		return fmt.Sprintf("Dot 接口返回 HTTP %d", e.Status)
	}
	return fmt.Sprintf("Dot 接口返回 HTTP %d: %s", e.Status, e.Message)
}

// Client calls the Dot OpenAPI.
type Client struct {
	baseURL string
	apiKey  string
	http    *http.Client
}

// New builds a client against baseURL (defaults to the public service).
// proxy is explicit; empty means direct, ignoring HTTP(S)_PROXY.
func New(baseURL, apiKey, proxy string) *Client {
	if strings.TrimRight(baseURL, "/") == "" {
		baseURL = "https://dot.mindreset.tech"
	}
	return &Client{
		baseURL: strings.TrimRight(baseURL, "/"),
		apiKey:  strings.TrimSpace(apiKey),
		http: &http.Client{
			Timeout:   20 * time.Second,
			Transport: netx.Transport(proxy),
		},
	}
}

// Device is one bound device.
type Device struct {
	ID    string `json:"id"`
	Alias string `json:"alias"`
	Model string `json:"model"`
}

// Devices lists the devices the key can access.
//
// The live endpoint answers a bare array (`[{"id":...,"model":"quote_0"}]`)
// while some proxies wrap it in `result`/`data`; both shapes are accepted.
func (c *Client) Devices(ctx context.Context) ([]Device, error) {
	body, err := c.do(ctx, http.MethodGet, "/api/authV2/open/devices", nil)
	if err != nil {
		return nil, err
	}
	devices, err := parseDevices(body)
	if err != nil {
		return nil, err
	}
	return devices, nil
}

type deviceDTO struct {
	ID       string `json:"id"`
	DeviceID string `json:"deviceId"`
	Alias    string `json:"alias"`
	Model    string `json:"model"`
	Series   string `json:"series"`
	Edition  int    `json:"edition"`
}

func parseDevices(raw []byte) ([]Device, error) {
	var flat []deviceDTO
	if err := json.Unmarshal(raw, &flat); err == nil {
		return toDevices(flat), nil
	}
	var envelope struct {
		Result []deviceDTO `json:"result"`
		Data   []deviceDTO `json:"data"`
	}
	if err := json.Unmarshal(raw, &envelope); err != nil {
		return nil, fmt.Errorf("解析设备列表失败: %w", err)
	}
	return toDevices(append(envelope.Result, envelope.Data...)), nil
}

func toDevices(items []deviceDTO) []Device {
	out := make([]Device, 0, len(items))
	for _, item := range items {
		id := firstNonEmpty(item.ID, item.DeviceID)
		if id == "" {
			continue
		}
		out = append(out, Device{ID: id, Alias: item.Alias, Model: item.Model})
	}
	return out
}

// PushCanvas writes Canvas content and returns the server message.
func (c *Client) PushCanvas(ctx context.Context, deviceID string, payload *canvas.Payload) (string, error) {
	raw, err := json.Marshal(payload)
	if err != nil {
		return "", fmt.Errorf("序列化画板内容失败: %w", err)
	}
	path := "/api/authV2/open/device/" + encodePath(deviceID) + "/canvas"
	body, err := c.do(ctx, http.MethodPost, path, raw)
	if err != nil {
		return "", err
	}
	var result struct {
		Message string `json:"message"`
	}
	_ = json.Unmarshal(body, &result)
	return result.Message, nil
}

func (c *Client) do(ctx context.Context, method, path string, payload []byte) ([]byte, error) {
	if c.apiKey == "" {
		return nil, ErrUnauthorized
	}
	var reader io.Reader
	if payload != nil {
		reader = bytes.NewReader(payload)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.baseURL+path, reader)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+c.apiKey)
	req.Header.Set("Accept", "application/json")
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, fmt.Errorf("请求 Dot 服务失败: %w", err)
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, fmt.Errorf("读取 Dot 响应失败: %w", err)
	}
	switch {
	case resp.StatusCode >= 200 && resp.StatusCode < 300:
		return raw, nil
	case resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden:
		return nil, ErrUnauthorized
	case resp.StatusCode == http.StatusNotFound:
		return nil, ErrNotFound
	case resp.StatusCode == http.StatusTooManyRequests:
		return nil, &RateLimitError{RetryAfter: retryAfter(resp.Header.Get("Retry-After"))}
	default:
		return nil, &APIError{Status: resp.StatusCode, Message: messageOf(raw)}
	}
}

func retryAfter(value string) time.Duration {
	if seconds, err := strconv.Atoi(strings.TrimSpace(value)); err == nil && seconds >= 0 {
		return time.Duration(seconds) * time.Second
	}
	return 3 * time.Second
}

func messageOf(raw []byte) string {
	var payload struct {
		Message string `json:"message"`
		Code    string `json:"code"`
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return ""
	}
	return firstNonEmpty(payload.Message, payload.Code)
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return value
		}
	}
	return ""
}

func encodePath(value string) string {
	replacer := strings.NewReplacer("/", "%2F", " ", "%20")
	return replacer.Replace(strings.TrimSpace(value))
}
