#!/usr/bin/env bash
# Give a git worktree its own isolated stack, so several branches can run at
# once without fighting over ports or over each other's schema.
#
# What each worktree gets:
#
#   - its own compose project  → its own PostgreSQL container and volume, so a
#                                migration on one branch cannot touch another's
#                                database
#   - its own ports            → app, postgres and dbgate, all shifted by the
#                                worktree's slot number
#   - its own pitchfork daemon → namespaced by directory, so `dev:stop` in one
#                                worktree cannot stop another's server
#
# Everything this writes is gitignored and reversible with `mise run wt:teardown`.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

LOCAL_TOML="$REPO_ROOT/mise.local.toml"
MAX_WORKTREES=9

# Base ports, kept identical to what the old dx/ scripts published so nothing a
# developer has memorised changes. Slot N shifts each by N.
BASE_APP_PORT=8080
BASE_POSTGRES_PORT=5434
BASE_DBGATE_PORT=3011

git_common_dir() {
    local d; d="$(git rev-parse --git-common-dir 2>/dev/null)" || return 1
    case "$d" in
        /*) echo "$d" ;;
        *)  echo "$REPO_ROOT/$d" ;;
    esac
}

is_primary_checkout() {
    [ "$(git rev-parse --git-dir)" = "$(git rev-parse --git-common-dir)" ]
}

primary_root()  { dirname "$(git_common_dir)"; }
registry_file() { echo "$(git_common_dir)/tudu-worktrees"; }

# Allocate a stable slot, remembered in a registry beside the shared git dir.
#
# Position in `git worktree list` is NOT usable for this: it shifts when an
# earlier worktree is removed, which would silently move a surviving worktree
# onto another one's ports — and, worse here, onto another one's database.
worktree_index() {
    local reg; reg="$(registry_file)"
    touch "$reg"

    local existing
    existing="$(awk -F'\t' -v p="$REPO_ROOT" '$2 == p { print $1 }' "$reg" | head -1)"
    if [ -n "$existing" ]; then echo "$existing"; return 0; fi

    # Drop registry lines whose directory no longer exists, so a worktree
    # deleted without teardown eventually frees its slot.
    local tmp; tmp="$(mktemp "${TMPDIR:-/tmp}/tudu-wt.XXXXXX")"
    while IFS="$(printf '\t')" read -r idx path; do
        [ -n "${path:-}" ] && [ -d "$path" ] && printf '%s\t%s\n' "$idx" "$path"
    done < "$reg" > "$tmp"
    mv "$tmp" "$reg"

    local n
    for n in $(seq 1 "$MAX_WORKTREES"); do
        if ! awk -F'\t' -v i="$n" '$1 == i { found = 1 } END { exit !found }' "$reg"; then
            printf '%s\t%s\n' "$n" "$REPO_ROOT" >> "$reg"
            echo "$n"
            return 0
        fi
    done

    die "All $MAX_WORKTREES worktree slots are in use.
   Free one with 'mise run wt:teardown' in a worktree you are done with,
   or remove its line from $(registry_file)"
}

# A display name for the workspace, from the branch, falling back to the
# directory. Only ever cosmetic — the slot drives the ports and the project
# name, so a rename cannot move a worktree onto another's stack.
workspace_label() {
    local b
    b="$(git -C "$REPO_ROOT" branch --show-current 2>/dev/null || true)"
    [ -n "$b" ] || b="$(basename "$REPO_ROOT")"
    printf '%s' "$b" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9_' '-' | sed 's/-*$//'
}

# Link an untracked file from the primary checkout.
#
# config.yml is the one that matters: viper does a hard ReadInConfig and the
# file is gitignored, so a fresh worktree has none and every command fails at
# startup. Linking beats making each worktree re-run setup.
link_from_primary() {
    local primary="$1" rel="$2"
    local target="$primary/$rel" link="$REPO_ROOT/$rel"

    if [ -e "$link" ] && [ ! -L "$link" ]; then
        info "   $rel already exists here (not a symlink) — leaving it alone"
        return 0
    fi
    if [ ! -e "$target" ]; then
        warn "   $rel is missing from the primary checkout — skipping"
        return 0
    fi
    mkdir -p "$(dirname "$link")"
    ln -sfn "$target" "$link"
    info "   linked $rel → $target"
}

cmd_setup() {
    if is_primary_checkout; then
        fail "This is the primary checkout, not a worktree."
        warn "   It keeps the default ports (slot 0) — which is exactly what the"
        warn "   worktrees offset from. Nothing to set up here."
        warn ""
        warn "   Make a worktree first:"
        warn "     git worktree add ../$(basename "$REPO_ROOT")-my-feature -b my-feature"
        warn "     cd ../$(basename "$REPO_ROOT")-my-feature"
        warn "     mise trust && mise run wt:setup"
        exit 1
    fi

    local idx primary label
    idx="$(worktree_index)"
    primary="$(primary_root)"
    label="$(workspace_label)"

    local app_port=$((BASE_APP_PORT + idx))
    local pg_port=$((BASE_POSTGRES_PORT + idx))
    local dbgate_port=$((BASE_DBGATE_PORT + idx))

    # A worktree that held this slot and was deleted without `wt:teardown` can
    # leave its daemon running — and holding this slot's ports. Say so now,
    # with the fix, rather than letting `mise run dev` die later on a bare
    # "address already in use".
    local p
    for p in "$app_port" "$pg_port"; do
        if port_in_use "$p"; then
            warn "Port $p (slot ${idx}) is already in use — likely leftovers from a"
            warn "   worktree that was deleted without 'mise run wt:teardown'. Find them:"
            warn "     pitchfork list                 # daemons are namespaced by directory"
            warn "     lsof -nP -iTCP:$p -sTCP:LISTEN"
            echo ""
            break
        fi
    done

    info "🌳 Worktree $(basename "$REPO_ROOT") → slot ${idx}"
    info "   primary checkout: $primary"

    # Every *leaf* is written, never just the slot it is derived from.
    #
    # mise.toml could compute the ports from PORT_OFFSET with a template, but
    # templates in [env] are only re-rendered by `mise run <task>` — under
    # `mise exec` or an activated shell they keep the value they were rendered
    # with, so a derived ENV_DATABASE_SOURCE would silently point at the
    # primary's database. Writing every value explicitly removes the question.
    {
        echo "# Generated by 'mise run wt:setup' — do not hand-edit, it is regenerated."
        echo "# Remove with 'mise run wt:teardown'. Gitignored."
        echo ""
        echo "[env]"
        echo "# Worktree slot ${idx}: its own containers, its own volume, its own ports."
        echo "WORKSPACE_NAME = \"${label}\""
        echo "PORT_OFFSET = \"${idx}\""
        echo ""
        echo "# Scopes every container, volume and network to this worktree. Named after"
        echo "# the slot rather than the branch so renaming a branch cannot point this"
        echo "# checkout at another worktree's database."
        echo "COMPOSE_PROJECT_NAME = \"tudu-wt${idx}\""
        echo ""
        echo "APP_PORT = \"${app_port}\""
        echo "POSTGRES_PORT = \"${pg_port}\""
        echo "DBGATE_PORT = \"${dbgate_port}\""
        echo ""
        echo "# Derived values, written out in full — see the note in worktree.sh."
        echo "ENV_HTTP_SERVER_PORT = \"${app_port}\""
        echo "ENV_DATABASE_SOURCE = \"postgresql://postgres:postgres@127.0.0.1:${pg_port}/tudu?sslmode=disable\""
    } > "$LOCAL_TOML"
    ok "Wrote mise.local.toml"

    info "🔗 Linking untracked state from the primary checkout..."
    link_from_primary "$primary" "config.yml"
    # Gitignored too, and a worktree with no MCP config silently loses the
    # pitchfork tools in whichever assistant is being used here.
    link_from_primary "$primary" ".mcp.json"

    echo ""
    ok "Worktree ready (slot ${idx})"
    info "   workspace     ${label}  (project tudu-wt${idx})"
    info "   app           http://localhost:${app_port}"
    info "   postgres      127.0.0.1:${pg_port}   (its own container and volume)"
    info "   dbgate        http://localhost:${dbgate_port}"
    echo ""
    info "   Next:  mise run up && mise run db:migrate && mise run dev"
}

cmd_teardown() {
    if is_primary_checkout; then
        die "This is the primary checkout — there is nothing to tear down."
    fi

    # Stop this worktree's daemon FIRST. It is a daemon: removing the directory
    # does not stop it, and a survivor keeps holding this slot's ports, so the
    # next worktree to be given this slot dies on "address already in use".
    if command -v pitchfork >/dev/null 2>&1; then
        local ns; ns="$(basename "$REPO_ROOT")"
        pitchfork stop "${ns}/serve" >/dev/null 2>&1 && info "   stopped daemon ${ns}/serve"
        pitchfork stop serve >/dev/null 2>&1 || true
    fi

    # Then the containers and the volume. Read the project name back out of the
    # generated file rather than recomputing it, so this removes what wt:setup
    # actually created even if the slot bookkeeping has since drifted.
    local project
    project="$(sed -n 's/^COMPOSE_PROJECT_NAME = "\(.*\)"$/\1/p' "$LOCAL_TOML" 2>/dev/null | head -1)"
    if [ -n "$project" ] && command -v docker >/dev/null 2>&1 && docker_available; then
        info "   removing containers and volumes for ${project}..."
        COMPOSE_PROJECT_NAME="$project" compose --profile dbgate down --volumes --remove-orphans >/dev/null 2>&1 || true
    fi

    local rel
    for rel in "config.yml" ".mcp.json"; do
        if [ -L "$REPO_ROOT/$rel" ]; then rm -f "$REPO_ROOT/$rel"; info "   unlinked $rel"; fi
    done

    rm -f "$LOCAL_TOML"

    local reg idx
    reg="$(registry_file)"
    idx="$(awk -F'\t' -v p="$REPO_ROOT" '$2 == p { print $1 }' "$reg" 2>/dev/null | head -1)"
    if [ -n "$idx" ] && [ -f "$reg" ]; then
        local tmp; tmp="$(mktemp "${TMPDIR:-/tmp}/tudu-wt.XXXXXX")"
        awk -F'\t' -v p="$REPO_ROOT" '$2 != p' "$reg" > "$tmp" && mv "$tmp" "$reg"
        info "   released slot ${idx}"
    fi

    echo ""
    ok "Worktree state removed. The worktree itself is untouched:"
    info "   git worktree remove $REPO_ROOT"
}

cmd_status() {
    if is_primary_checkout; then
        echo "This checkout: primary (slot 0) — $REPO_ROOT"
    else
        echo "This checkout: worktree of $(primary_root) — $REPO_ROOT"
    fi
    echo ""
    printf "  %-4s %-6s %-6s %-6s %s\n" "SLOT" "APP" "PG" "DBGATE" "PATH"
    printf "  %-4s %-6s %-6s %-6s %s\n" "0" \
        "$BASE_APP_PORT" "$BASE_POSTGRES_PORT" "$BASE_DBGATE_PORT" "$(primary_root)  (primary)"

    local reg; reg="$(registry_file)"
    if [ -s "$reg" ]; then
        while IFS="$(printf '\t')" read -r idx path; do
            [ -n "${idx:-}" ] || continue
            local mark=""; [ "$path" = "$REPO_ROOT" ] && mark="  ← you are here"
            printf "  %-4s %-6s %-6s %-6s %s\n" "$idx" \
                "$((BASE_APP_PORT + idx))" "$((BASE_POSTGRES_PORT + idx))" \
                "$((BASE_DBGATE_PORT + idx))" "${path}${mark}"
        done < "$reg"
    fi
    echo ""
    echo "  Registry: $(registry_file)"
}

case "${1:-status}" in
    setup)    cmd_setup ;;
    teardown) cmd_teardown ;;
    status)   cmd_status ;;
    *)        die "Usage: worktree.sh [setup|teardown|status]" ;;
esac
