#!/usr/bin/env bash
# Shared helpers for the script/dev/* entrypoints.
#
# The split this file assumes: PostgreSQL runs as a container from
# script/dev/compose.yml, and *everything else* — the app, air, migrations,
# tests, go vet, codegen — runs as an ordinary host process with a
# mise-managed toolchain. That keeps the edit-build-run loop container-free
# while leaving the database to the thing that is good at being a database.
#
# Sourced by every script in this directory. Not executable on its own.
#
# Note the deliberate absence of bash 4 features: macOS ships bash 3.2 and
# /usr/bin/env bash finds that one, so associative arrays, mapfile and
# ${var,,} are all off the table.

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

# mise exports all of these via [env] in mise.toml (and mise.local.toml in a
# worktree). The defaults repeated here keep the scripts usable when invoked
# directly — `bash script/dev/services.sh up` — rather than through `mise run`.
COMPOSE_FILE_PATH="${COMPOSE_FILE_PATH:-$REPO_ROOT/script/dev/compose.yml}"
COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-tudu-primary}"
WORKSPACE_NAME="${WORKSPACE_NAME:-primary}"

APP_PORT="${APP_PORT:-8080}"
POSTGRES_PORT="${POSTGRES_PORT:-5434}"
DBGATE_PORT="${DBGATE_PORT:-3011}"

POSTGRES_USER="${POSTGRES_USER:-postgres}"
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-postgres}"
POSTGRES_DB="${POSTGRES_DB:-tudu}"

# Every service in compose.yml that `services:up` waits on. dbgate is excluded
# on purpose: it lives behind a compose profile and is opt-in.
STACK_SERVICES="postgres"

info()  { echo -e "${BLUE}$*${NC}"; }
ok()    { echo -e "${GREEN}✅ $*${NC}"; }
warn()  { echo -e "${YELLOW}⚠️  $*${NC}"; }
fail()  { echo -e "${RED}❌ $*${NC}" >&2; }

die() { fail "$*"; exit 1; }

# --- Host platform -----------------------------------------------------------
#
# Two platforms are supported: macOS and Ubuntu/Debian. They differ in more than
# package names — a Docker daemon that is not answering means "launch Docker
# Desktop" on one and `systemctl start docker` on the other — so every hint that
# names a command routes through here rather than assuming one of them.

host_os() {
    case "$(uname -s)" in
        Darwin) echo "macos" ;;
        Linux)  echo "linux" ;;
        *)      uname -s ;;
    esac
}

# --- Docker ------------------------------------------------------------------
#
# Docker carries PostgreSQL, so it gates anything touching the database:
# services:*, setup, db:*, dev. It is NOT needed to build, vet, unit test or
# generate code, and those tasks deliberately do not call require_docker.

# Run a command with a wall-clock cap, returning 124 when it is killed.
#
# GNU coreutils' `timeout` is not on a stock macOS (nor is `gtimeout` unless
# coreutils is brewed), so the fallback backgrounds the command and polls.
# Without a cap, `docker info` against a stopped Docker Desktop sits for
# minutes before failing.
run_with_timeout() {
    local secs="$1"; shift

    if command -v timeout >/dev/null 2>&1; then
        timeout "$secs" "$@"
        return $?
    fi
    if command -v gtimeout >/dev/null 2>&1; then
        gtimeout "$secs" "$@"
        return $?
    fi

    "$@" &
    local pid=$! waited=0 limit=$((secs * 10))
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$waited" -ge "$limit" ]; then
            kill -TERM "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            return 124
        fi
        sleep 0.1
        waited=$((waited + 1))
    done
    wait "$pid"
}

# Returns 0 with no output when the daemon answers. Otherwise prints docker's
# own error on stdout and returns 1.
docker_daemon_error() {
    local out status=0
    out="$(run_with_timeout 20 docker info 2>&1 >/dev/null)" || status=$?
    [ "$status" -eq 0 ] && return 0

    if [ "$status" -eq 124 ]; then
        out="timed out waiting for the Docker daemon to respond"
    elif [ -z "${out//[[:space:]]/}" ]; then
        # docker exits non-zero with nothing on stderr often enough to matter,
        # and an empty diagnosis is worse than a generic one — the hint block
        # below matches on this string.
        out="Cannot connect to the Docker daemon (docker exited ${status} without a message)"
    fi

    printf '%s\n' "$out"
    return 1
}

docker_available() { docker_daemon_error >/dev/null 2>&1; }

# The advice half, split out so preflight, doctor and services all give the
# same diagnosis for the same failure.
docker_failure_hint() {
    local err="$1"
    case "$err" in
        *"permission denied"*)
            if [ "$(host_os)" = "macos" ]; then
                info "   On macOS this is usually Docker Desktop still starting, or a"
                info "   stale socket symlink. Restart it and re-check:"
                echo ""
                echo "       killall Docker && open -a Docker"
            else
                info "   Add yourself to the 'docker' group. A session never picks up new"
                info "   groups, so log out and back in afterwards — or, for this shell only:"
                echo ""
                echo "       sudo usermod -aG docker ${USER:-$(id -un)}"
                echo "       newgrp docker"
            fi
            ;;
        *"Cannot connect to the Docker daemon"*|*"Is the docker daemon running"*|*"timed out"*)
            if [ "$(host_os)" = "macos" ]; then
                # There is no service manager to talk to: the daemon lives inside
                # Docker Desktop's VM, so "start it" means launching the app.
                info "   The daemon is not running. Launch Docker Desktop and wait for it"
                info "   to report 'Engine running':"
                echo ""
                echo "       open -a Docker"
                echo ""
                info "   (colima users: colima start)"
            else
                info "   The daemon is not running. Start it, and enable it at boot:"
                echo ""
                echo "       sudo systemctl start docker"
                echo "       sudo systemctl enable docker"
            fi
            ;;
    esac
}

require_docker() {
    command -v docker >/dev/null 2>&1 || die \
        "docker not found. PostgreSQL runs as a container on this path — install Docker, then: mise run preflight"

    local err
    if ! err="$(docker_daemon_error)"; then
        fail "Docker is not available:"
        echo "   $err"
        docker_failure_hint "$err"
        exit 1
    fi

    # The v2 CLI plugin, not the old docker-compose script: compose.yml uses
    # `up --wait`, which v1 does not understand.
    docker compose version >/dev/null 2>&1 || die \
        "the Docker Compose v2 plugin is missing (Debian/Ubuntu: sudo apt-get install docker-compose-plugin)"
}

# --- The stack ---------------------------------------------------------------

compose() {
    docker compose --project-name "$COMPOSE_PROJECT_NAME" --file "$COMPOSE_FILE_PATH" "$@"
}

# Container id for a compose service, empty when it has never been created.
service_cid() {
    compose ps --all --quiet "$1" 2>/dev/null | head -1
}

service_running() {
    local cid
    cid="$(service_cid "$1")"
    [ -n "$cid" ] || return 1
    [ "$(docker inspect --format '{{.State.Running}}' "$cid" 2>/dev/null)" = "true" ]
}

# Healthy, or running with no healthcheck defined. Anything else — starting,
# unhealthy, exited, absent — is false, so callers can wait on it.
service_healthy() {
    local cid health
    cid="$(service_cid "$1")"
    [ -n "$cid" ] || return 1
    health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid" 2>/dev/null)"
    case "$health" in
        healthy) return 0 ;;
        none)    service_running "$1" ;;
        *)       return 1 ;;
    esac
}

postgres_running() { service_running postgres; }
stack_running()    { service_running postgres; }

require_postgres_running() {
    postgres_running || die "PostgreSQL is not running. Run: mise run up"
}

# --- Ports -------------------------------------------------------------------

# True when something is already listening on a port. Worth checking before
# starting a service rather than after: a collision otherwise surfaces as a
# container that exits with a bind error, several steps removed from the cause.
port_in_use() {
    local port="$1"
    if command -v lsof >/dev/null 2>&1; then
        lsof -nP -iTCP:"${port}" -sTCP:LISTEN >/dev/null 2>&1
    elif command -v ss >/dev/null 2>&1; then
        ss -tlnH "sport = :${port}" 2>/dev/null | grep -q .
    else
        return 1
    fi
}

# Print who holds a port, when we can work it out, to save a round of digging.
port_holder() {
    local port="$1"
    if command -v lsof >/dev/null 2>&1; then
        lsof -nP -iTCP:"${port}" -sTCP:LISTEN -F cp 2>/dev/null |
            awk '/^p/{pid=substr($0,2)} /^c/{print substr($0,2) " (pid " pid ")"; exit}'
    elif command -v ss >/dev/null 2>&1; then
        ss -tlnpH "sport = :${port}" 2>/dev/null |
            sed -n 's/.*users:((\"\([^"]*\)\",pid=\([0-9]*\).*/\1 (pid \2)/p' | head -1
    fi
}

# Guard before starting anything that binds a port. Skipped when *our own*
# container already holds it, which is what keeps `services:up` idempotent.
require_free_port() {
    local port="$1" service="$2" var="$3"
    port_in_use "$port" || return 0
    service_running "$service" && return 0
    fail "Port ${port} is already in use — cannot start ${service}"
    local holder; holder="$(port_holder "$port")"
    [ -n "$holder" ] && info "   Held by: ${holder}"
    echo ""
    warn "Another worktree's stack is the usual culprit. Either stop it, or give"
    warn "this checkout its own ports:"
    echo ""
    echo "    mise run wt:setup          # in a worktree: allocates a free slot"
    echo "    ${var}=<port> mise run up  # one-off override"
    echo ""
    exit 1
}

# --- psql --------------------------------------------------------------------

# psql inside the postgres container, as the superuser. Running the client in
# the container is the point: no libpq and no version-matched psql on the host.
psql_super() {
    compose exec -T postgres psql \
        --username="$POSTGRES_USER" \
        --no-psqlrc \
        "$@"
}
