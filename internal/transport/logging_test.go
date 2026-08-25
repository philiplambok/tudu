package transport

import (
	"bytes"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
)

// captureLogs swaps in a JSON handler writing to a buffer for the duration of
// the test, and returns the decoded records.
func captureLogs(t *testing.T, fn func()) []map[string]any {
	t.Helper()

	var buf bytes.Buffer
	previous := slog.Default()
	slog.SetDefault(slog.New(slog.NewJSONHandler(&buf, &slog.HandlerOptions{Level: slog.LevelDebug})))
	t.Cleanup(func() { slog.SetDefault(previous) })

	fn()

	var records []map[string]any
	for _, line := range bytes.Split(bytes.TrimSpace(buf.Bytes()), []byte("\n")) {
		if len(line) == 0 {
			continue
		}
		var rec map[string]any
		if err := json.Unmarshal(line, &rec); err != nil {
			t.Fatalf("log line is not JSON: %s (%v)", line, err)
		}
		records = append(records, rec)
	}
	return records
}

func routerWithLogger() *chi.Mux {
	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(requestLogger)
	r.Get("/ok", func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("hello"))
	})
	r.Get("/boom", func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "nope", http.StatusInternalServerError)
	})
	return r
}

// The case that motivated the middleware: a request matching no route must
// still produce a log line. chi resolves routes at the end of the middleware
// chain, so this only holds while the logger is registered with Use.
func TestRequestLoggerLogsUnmatchedRoutes(t *testing.T) {
	records := captureLogs(t, func() {
		req := httptest.NewRequest(http.MethodGet, "/definitely/not/a/route", nil)
		routerWithLogger().ServeHTTP(httptest.NewRecorder(), req)
	})

	if len(records) != 1 {
		t.Fatalf("expected exactly 1 log record, got %d: %v", len(records), records)
	}
	rec := records[0]
	if got := rec["status"]; got != float64(http.StatusNotFound) {
		t.Errorf("status = %v, want 404", got)
	}
	if got := rec["path"]; got != "/definitely/not/a/route" {
		t.Errorf("path = %v", got)
	}
	// 4xx is a warning, so `log.level: WARN` still surfaces it.
	if got := rec["level"]; got != "WARN" {
		t.Errorf("level = %v, want WARN", got)
	}
}

func TestRequestLoggerRecordsStatusAndBytes(t *testing.T) {
	records := captureLogs(t, func() {
		req := httptest.NewRequest(http.MethodGet, "/ok?status=pending", nil)
		routerWithLogger().ServeHTTP(httptest.NewRecorder(), req)
	})

	if len(records) != 1 {
		t.Fatalf("expected 1 log record, got %d", len(records))
	}
	rec := records[0]
	// The handler writes a body without calling WriteHeader — the client still
	// receives 200, and the log must say so rather than 0.
	if got := rec["status"]; got != float64(http.StatusOK) {
		t.Errorf("status = %v, want 200", got)
	}
	if got := rec["bytes"]; got != float64(len("hello")) {
		t.Errorf("bytes = %v, want 5", got)
	}
	if got := rec["query"]; got != "status=pending" {
		t.Errorf("query = %v", got)
	}
	if rec["request_id"] == "" || rec["request_id"] == nil {
		t.Error("request_id is missing")
	}
	if got := rec["level"]; got != "INFO" {
		t.Errorf("level = %v, want INFO", got)
	}
}

func TestRequestLoggerEscalatesServerErrors(t *testing.T) {
	records := captureLogs(t, func() {
		req := httptest.NewRequest(http.MethodGet, "/boom", nil)
		routerWithLogger().ServeHTTP(httptest.NewRecorder(), req)
	})

	if len(records) != 1 {
		t.Fatalf("expected 1 log record, got %d", len(records))
	}
	if got := records[0]["level"]; got != "ERROR" {
		t.Errorf("level = %v, want ERROR", got)
	}
}
