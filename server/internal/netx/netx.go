// Package netx builds HTTP transports with an explicit proxy policy.
//
// Go's default transport reads HTTP(S)_PROXY from the environment. On a home
// server that is often a Clash/Surge proxy, which silently routes school
// traffic abroad and gets 403 from the campus firewall. This package never
// consults the environment: no configured proxy means a direct connection.
package netx

import (
	"net/http"
	"net/url"
)

// Transport returns a cloned default transport with the proxy policy applied.
func Transport(proxy string) *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	if proxy == "" {
		transport.Proxy = nil
		return transport
	}
	parsed, err := url.Parse(proxy)
	if err != nil {
		transport.Proxy = nil
		return transport
	}
	transport.Proxy = http.ProxyURL(parsed)
	return transport
}
