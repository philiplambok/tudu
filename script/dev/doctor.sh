#!/usr/bin/env bash
# What is broken, and how to fix it.
#
# Reports rather than fixes, and never exits non-zero for a warning, so it is
# safe to run at any point — including halfway through a setup that failed.

# Deliberately not `set -e`: every check should run even when an earlier one
# fails. _common.sh sets it, so it is turned back off immediately after.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh" 2>/dev/null || true
set +e

problems=0

check() {
    local label="$1" cmd="$2" hint="${3:-}"
    if eval "$cmd" >/dev/null 2>&1; then
        echo -e "  ${GREEN}●${NC} $label"
    else
        echo -e "  ${RED}○${NC} $label"
        [ -n "$hint" ] && echo -e "      ${YELLOW}→ $hint${NC}"
        problems=$((problems + 1))
    fi
}

echo ""
info "Workspace"
echo "  name        ${WORKSPACE_NAME}"
echo "  project     ${COMPOSE_PROJECT_NAME}"
echo "  app         http://localhost:${APP_PORT}"
echo "  postgres    127.0.0.1:${POSTGRES_PORT}"
if [ -f "$REPO_ROOT/mise.local.toml" ]; then
    echo "  config      mise.local.toml (worktree slot ${PORT_OFFSET:-?})"
else
    echo "  config      mise.toml defaults (primary checkout, slot 0)"
fi

echo ""
info "Toolchain"
check "mise"        "command -v mise"        "https://mise.jdx.dev/getting-started.html"
check "go"          "command -v go"          "mise install"
check "pitchfork"   "command -v pitchfork"   "mise install"
check "air"         "command -v air"         "mise install"
check "docker"      "command -v docker"      "PostgreSQL runs as a container — https://docs.docker.com/engine/install/"
check "docker compose (v2)" "docker compose version" "sudo apt-get install -y docker-compose-plugin"
check "gcc (CGO)"   "command -v gcc"         "$( [ "$(host_os)" = macos ] && echo 'xcode-select --install' || echo 'sudo apt-get install -y build-essential' )"
check "curl"        "command -v curl"        "install curl with your package manager"

echo ""
info "Go tools (go.mod tool directive)"
check "oapi-codegen" "go tool oapi-codegen --version" "mise run install"

echo ""
info "Configuration"
check "config.yml"  "test -f config.yml"     "mise run setup"
check ".mcp.json"   "test -f .mcp.json"      "cp .mcp.json.example .mcp.json"

echo ""
info "Services"
if ! command -v docker >/dev/null 2>&1; then
    echo -e "  ${RED}○${NC} docker CLI not installed"
    problems=$((problems + 1))
elif docker_err="$(docker_daemon_error)"; then
    echo -e "  ${GREEN}●${NC} Docker daemon responds"
    check "PostgreSQL container healthy" "service_healthy postgres" "mise run up"
    # Through the container's own client, so this says nothing about what is
    # installed on the host — which is the point of keeping the DB in Docker.
    check "PostgreSQL accepts connections" \
          "psql_super -d postgres -tAc 'SELECT 1'" \
          "mise run up   (then: mise run logs)"
    check "database '${POSTGRES_DB}' exists" \
          "psql_super -d '$POSTGRES_DB' -tAc 'SELECT 1'" \
          "mise run db:create"
    check "schema_migrations table exists" \
          "psql_super -d '$POSTGRES_DB' -tAc \"SELECT to_regclass('schema_migrations')\" | grep -q schema_migrations" \
          "mise run db:migrate"
else
    echo -e "  ${RED}○${NC} Docker not reachable: ${docker_err}"
    docker_failure_hint "$docker_err" | sed 's|^|    |'
    problems=$((problems + 1))
fi

echo ""
info "Dev server"
if command -v pitchfork >/dev/null 2>&1; then
    pitchfork list --project 2>/dev/null || pitchfork list 2>/dev/null || true
else
    echo -e "  ${RED}○${NC} pitchfork not installed — mise install"
    problems=$((problems + 1))
fi

echo ""
if [ "$problems" -eq 0 ]; then
    ok "Everything looks healthy"
else
    warn "$problems check(s) need attention — see the hints above"
fi
echo ""
exit 0
