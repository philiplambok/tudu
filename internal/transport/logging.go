package transport

import (
	"log/slog"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5/middleware"
	"github.com/philiplambok/tudu/internal"
)

// requestLogger logs one line per HTTP request, whatever the outcome.
//
// "Whatever the outcome" is the point, and it is why this is registered with
// r.Use before any route is declared: chi runs the whole middleware chain and
// only then resolves the route, so requests that match nothing still pass
// through here and a 404 gets logged like everything else. A logger attached
// per-route, or chi's NotFound handler alone, would leave exactly the requests
// you most want to see — typos, probes, wrong-version paths — invisible.
//
// slog is used rather than chi's own middleware.Logger because the app already
// configures slog's level from config.yml (log.level). chi's logger writes
// through the standard log package in its own format and would ignore that.
func requestLogger(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// WrapResponseWriter records the status and byte count that the
		// handler eventually writes. Without it there is nothing to read back
		// out: ServeHTTP returns no value, and a handler that never calls
		// WriteHeader has still implicitly sent a 200.
		ww := middleware.NewWrapResponseWriter(w, r.ProtoMajor)
		start := time.Now()

		defer func() {
			status := ww.Status()
			// A handler that writes a body without calling WriteHeader has
			// sent 200, but the wrapper's status stays 0 until something is
			// written — and a handler that writes nothing at all leaves it 0
			// forever. Report what the client actually received.
			if status == 0 {
				status = http.StatusOK
			}

			attrs := []any{
				"method", r.Method,
				"path", r.URL.Path,
				"status", status,
				"duration_ms", float64(time.Since(start).Microseconds()) / 1000.0,
				"bytes", ww.BytesWritten(),
				"remote_ip", r.RemoteAddr,
				"request_id", middleware.GetReqID(r.Context()),
			}
			if q := r.URL.RawQuery; q != "" {
				attrs = append(attrs, "query", q)
			}
			// Populated by jwtMiddleware, so it is absent on the auth routes
			// and on anything rejected before the token was parsed.
			if uid := internal.UserIDFromContext(r.Context()); uid != 0 {
				attrs = append(attrs, "user_id", uid)
			}

			// Severity follows the status class, so `log.level: WARN` in
			// config.yml gives a feed of just the failures without having to
			// filter the stream by hand.
			switch {
			case status >= http.StatusInternalServerError:
				slog.Error("http request", attrs...)
			case status >= http.StatusBadRequest:
				slog.Warn("http request", attrs...)
			default:
				slog.Info("http request", attrs...)
			}
		}()

		next.ServeHTTP(ww, r)
	})
}
