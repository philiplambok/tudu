#!/usr/bin/env bash
# Vet and format.
#
# Deliberately still `go vet`, exactly what dx/lint ran — swapping in
# golangci-lint is a real change to what the project considers a lint failure,
# and belongs in its own change, not in a dev-tooling migration.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

case "${1:-}" in
    "")
        info "🔍 go vet ./..."
        go vet ./... || die "go vet found problems"
        ok "Vet passed"
        ;;
    --fmt)
        info "🖊️  gofmt -s -w ."
        # -l lists what changed so the effect is visible; gofmt walks the tree
        # itself and already skips dot-directories.
        changed="$(gofmt -s -l -w . 2>/dev/null || true)"
        if [ -n "$changed" ]; then
            info "   Reformatted:"
            printf '%s\n' "$changed" | sed 's|^|     |'
        else
            info "   Already formatted"
        fi
        ok "Formatting complete"
        ;;
    --fmt-check)
        unformatted="$(gofmt -s -l . 2>/dev/null || true)"
        if [ -n "$unformatted" ]; then
            fail "These files are not gofmt-clean:"
            printf '%s\n' "$unformatted" | sed 's|^|     |'
            warn "Fix with: mise run fmt"
            exit 1
        fi
        ok "gofmt clean"
        ;;
    *)
        die "Usage: lint.sh [--fmt|--fmt-check]"
        ;;
esac
