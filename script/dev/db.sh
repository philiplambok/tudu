#!/usr/bin/env bash
# Database tasks.
#
# Migrations run through the application's own runner (`go run main.go
# migrate`), which is also what production uses, so there is exactly one
# migration code path. That is why there is no separate goose CLI here: the
# goose *binary* pulls in ClickHouse, MySQL, MSSQL, Vertica, YDB and Turso
# drivers as transitive dependencies, and this is a Postgres-only service. The
# library the app already imports does the same job on the versions go.mod
# pins, with no chance of the CLI and the library disagreeing.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

MIGRATIONS_DIR="db/migrations"

db_exists() {
    psql_super -tAc "SELECT 1 FROM pg_database WHERE datname = '$POSTGRES_DB'" postgres 2>/dev/null | grep -q 1
}

create_db() {
    require_postgres_running
    if db_exists; then
        return 0
    fi
    info "   Creating database '$POSTGRES_DB'..."
    psql_super -c "CREATE DATABASE \"$POSTGRES_DB\"" postgres >/dev/null \
        || die "Could not create database '$POSTGRES_DB'"
    ok "Database '$POSTGRES_DB' created"
}

case "${1:-migrate}" in
    create)
        create_db
        ok "Database '$POSTGRES_DB' ready"
        ;;

    migrate)
        require_postgres_running
        create_db
        info "🔄 Applying migrations..."
        go run main.go migrate || die "Migration failed"
        ok "Migrations applied"
        ;;

    rollback)
        require_postgres_running
        info "⏪ Rolling back the latest migration..."
        go run main.go migrate --rollback || die "Rollback failed"
        ok "Rolled back"
        ;;

    status)
        require_postgres_running
        go run main.go migrate --status
        ;;

    # Create a new migration file. Deliberately does NOT need the database or
    # Docker — writing a file should work on a plane.
    #
    # The name format is goose's own: a UTC timestamp, an underscore, the
    # snake_cased name. goose orders migrations by that numeric prefix, so it
    # matters that this matches; the body is the two annotations goose looks for.
    migration)
        name="${2:-}"
        [ -n "$name" ] || die "Usage: mise run db:migration <name>   (e.g. add_tasks_priority)"

        # Normalise to snake_case so the filename cannot depend on how the
        # developer typed it: "Add Tasks Priority" and "add-tasks-priority"
        # both land on add_tasks_priority.
        slug="$(printf '%s' "$name" \
            | tr '[:upper:]' '[:lower:]' \
            | tr -cs 'a-z0-9' '_' \
            | sed 's/^_*//; s/_*$//')"
        [ -n "$slug" ] || die "Migration name '$name' has no usable characters"

        file="${MIGRATIONS_DIR}/$(date -u +%Y%m%d%H%M%S)_${slug}.sql"
        mkdir -p "$MIGRATIONS_DIR"
        cat > "$file" <<'SQL'
-- +goose Up

-- +goose Down
SQL
        ok "Created $file"
        ;;

    reset)
        require_postgres_running
        warn "Dropping and recreating '$POSTGRES_DB'..."
        # Terminate open sessions first, otherwise DROP DATABASE is refused —
        # a running `mise run dev` holds a pool open.
        psql_super -c \
            "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$POSTGRES_DB' AND pid <> pg_backend_pid()" \
            postgres >/dev/null 2>&1 || true
        psql_super -c "DROP DATABASE IF EXISTS \"$POSTGRES_DB\"" postgres >/dev/null \
            || die "Could not drop '$POSTGRES_DB'"
        create_db
        info "🔄 Applying migrations..."
        go run main.go migrate || die "Migration failed"
        ok "Database reset"
        ;;

    psql)
        require_postgres_running
        # In the container, so no psql on the host is needed. No -T: unlike
        # psql_super's scripted calls, this one is interactive.
        exec compose exec postgres psql --username="$POSTGRES_USER" "$POSTGRES_DB"
        ;;

    *)
        die "Usage: db.sh [create|migrate|rollback|status|migration <name>|reset|psql]"
        ;;
esac
