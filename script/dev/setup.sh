#!/usr/bin/env bash
# First-run setup: config file, database, schema.
#
# Roughly what dx/build plus the first dx/start did, minus the image. Safe to
# re-run: every step checks before it acts.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

here="$(dirname "${BASH_SOURCE[0]}")"

info "🚀 Setting up tudu (workspace: ${WORKSPACE_NAME})"
echo ""

# --- config.yml --------------------------------------------------------------
#
# The app hard-requires this file: cmd.loadConfig does viper.ReadInConfig and
# returns the error, so every command — including `migrate` — fails at startup
# without it. It is gitignored, so a fresh clone never has one.
#
# The connection string and port in it are overridden by mise's ENV_* exports,
# which is what makes the same file work at any port in any worktree. The JWT
# secret is not overridden, so it is generated here rather than left empty.
if [ -f config.yml ]; then
    ok "config.yml present"
else
    info "📝 Creating config.yml from config.example.yml..."
    cp config.example.yml config.yml

    secret="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    # Portable in-place edit: GNU sed wants -i, BSD sed wants -i ''.
    tmp="$(mktemp "${TMPDIR:-/tmp}/tudu-config.XXXXXX")"
    sed "s|^  secret: \"\"|  secret: \"${secret}\"|" config.yml > "$tmp" && mv "$tmp" config.yml

    ok "config.yml created with a generated dev JWT secret"
    info "   database.source and http_server.port are overridden by mise — see mise.toml"
fi

# --- MCP ---------------------------------------------------------------------
#
# Gives an MCP-capable assistant the pitchfork tools (status/start/stop/
# restart/logs), so it can manage the dev server rather than guess at it.
# Gitignored, because this is also where personal servers and tokens go.
if [ -f .mcp.json ]; then
    ok ".mcp.json present"
else
    cp .mcp.json.example .mcp.json
    ok ".mcp.json created from .mcp.json.example"
fi

# --- database ----------------------------------------------------------------
if postgres_running; then
    ok "PostgreSQL running on 127.0.0.1:${POSTGRES_PORT}"
    bash "$here/db.sh" migrate
else
    warn "PostgreSQL is not running — skipping migrations"
    warn "   Start it and finish setup with:  mise run up && mise run db:migrate"
fi

echo ""
ok "Setup complete"
info "   Start the app with:  mise run dev"
info "   Check health with:   mise run doctor"
