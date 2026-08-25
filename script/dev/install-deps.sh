#!/usr/bin/env bash
# Download Go modules and warm the go.mod-managed tools.
#
# The old Docker path baked this into an image layer (dx/build ran go mod
# download during the build). Natively it runs against the host module cache,
# which is shared across every worktree for free.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

command -v go >/dev/null 2>&1 || die "go not found. Run: mise install"

info "🐹 $(go version)"

# CGO is on (the old compose file set CGO_ENABLED=1), so the race detector and
# any cgo dependency need a working C toolchain on the host too.
if [ "${CGO_ENABLED:-1}" != "0" ] && ! command -v gcc >/dev/null 2>&1; then
    warn "gcc not found — CGO builds and 'go test -race' will fail"
    warn "   $( [ "$(host_os)" = "macos" ] && echo "xcode-select --install" || echo "sudo apt-get install -y build-essential" )"
fi

info "📦 Downloading modules..."
go mod download || die "go mod download failed"

# Tools come from go.mod's `tool (...)` block, so downloading the module graph
# is enough to make `go tool <name>` work. Building them now means the first
# `mise run dev` is not stalled behind a compile.
info "🔧 Warming the go.mod tools (oapi-codegen)..."
go build -o /dev/null tool 2>/dev/null || true
if go tool oapi-codegen --version >/dev/null 2>&1; then
    ok "go tool oapi-codegen ready"
else
    warn "go tool oapi-codegen did not respond — it will be built on first use"
fi

# air comes from mise, not go.mod — see the note in mise.toml [tools].
command -v air >/dev/null 2>&1 || warn "air not found on PATH — run: mise install"

ok "Dependencies ready"
