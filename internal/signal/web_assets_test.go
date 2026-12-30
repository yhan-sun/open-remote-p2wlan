// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEmbeddedWebBundleAndAuthorizationPage(t *testing.T) {
	server := httptest.NewServer(NewServer(ServerConfig{}))
	defer server.Close()
	get := func(path string) (string, http.Header) {
		t.Helper()
		response, err := http.Get(server.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		if response.StatusCode != http.StatusOK {
			t.Fatalf("%s: HTTP %d", path, response.StatusCode)
		}
		data, err := io.ReadAll(response.Body)
		if err != nil {
			t.Fatal(err)
		}
		return string(data), response.Header
	}
	index, headers := get("/")
	if !strings.Contains(index, "flutter-web-dir") || headers.Get("Cache-Control") != "no-store" {
		t.Fatal("missing placeholder page or cache policy")
	}
	get("/icon-192.png")
	authorize, _ := get("/authorize")
	if !strings.Contains(authorize, "authorize.js") {
		t.Fatal("standalone authorization page changed")
	}
	get("/authorize.js")
	get("/authorize.css")
}

func TestFlutterWebIsServedAtRoot(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "index.html"), []byte("flutter-fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "main.dart.js"), []byte("fixture-script"), 0600); err != nil {
		t.Fatal(err)
	}
	broker := NewServer(ServerConfig{FlutterWebDirectory: dir})
	get := func(path string) *httptest.ResponseRecorder {
		t.Helper()
		rec := httptest.NewRecorder()
		broker.ServeHTTP(rec, httptest.NewRequest("GET", path, nil))
		return rec
	}
	root := get("/")
	if root.Code != 200 || root.Body.String() != "flutter-fixture" ||
		!strings.Contains(root.Header().Get("Content-Security-Policy"), "'wasm-unsafe-eval'") ||
		!strings.Contains(root.Header().Get("Content-Security-Policy"), "connect-src 'self' ws: wss:") ||
		!strings.Contains(root.Header().Get("Content-Security-Policy"), "base-uri 'self'") {
		t.Fatal("Flutter app or policy missing at /")
	}
	if asset := get("/main.dart.js"); asset.Code != 200 || asset.Body.String() != "fixture-script" {
		t.Fatal("Flutter script unavailable")
	}
	authorize := get("/authorize")
	if !strings.Contains(authorize.Body.String(), "authorize.js") ||
		strings.Contains(authorize.Header().Get("Content-Security-Policy"), "'wasm-unsafe-eval'") ||
		!strings.Contains(authorize.Header().Get("Content-Security-Policy"), "base-uri 'none'") {
		t.Fatal("QR approval page or its strict policy changed")
	}
	if css := get("/authorize.css"); css.Code != 200 {
		t.Fatal("QR approval styles unavailable")
	}
	for _, old := range []string{"/app", "/app/"} {
		if redir := get(old); redir.Code != http.StatusPermanentRedirect || redir.Header().Get("Location") != "/" {
			t.Fatalf("%s does not redirect to /", old)
		}
	}
	off := httptest.NewRecorder()
	NewServer(ServerConfig{}).ServeHTTP(off, httptest.NewRequest("GET", "/app/", nil))
	if off.Code != http.StatusNotFound {
		t.Fatal("app route unexpectedly enabled")
	}
}
