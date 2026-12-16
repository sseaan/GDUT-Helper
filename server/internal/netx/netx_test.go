package netx

import (
	"net/http"
	"net/url"
	"testing"
)

func TestTransportIgnoresEnvironment(t *testing.T) {
	t.Setenv("HTTPS_PROXY", "http://127.0.0.1:7890")
	if transport := Transport(""); transport.Proxy != nil {
		t.Fatal("空代理配置应直连（Proxy 为 nil）")
	}
}

func TestTransportUsesExplicitProxy(t *testing.T) {
	transport := Transport("http://127.0.0.1:7890")
	req := &http.Request{URL: &url.URL{Scheme: "https", Host: "dot.mindreset.tech"}}
	proxy, err := transport.Proxy(req)
	if err != nil || proxy == nil || proxy.Host != "127.0.0.1:7890" {
		t.Fatalf("未使用显式代理: %v %v", proxy, err)
	}
}

func TestTransportInvalidProxyFallsBackToDirect(t *testing.T) {
	if transport := Transport("::not a url::"); transport.Proxy != nil {
		t.Fatal("非法代理应回退直连")
	}
}
