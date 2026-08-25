#!/usr/bin/env bash
# Start, stop and inspect PostgreSQL.
#
# This is `docker compose` with the parts a developer should not have to
# remember: the project name, the file path, a health wait that fails with a
# reason instead of a timeout, and a port check that names the process holding
# the port rather than letting a container exit with a bind error.

source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

require_docker

# `up --wait` returns only once every service with a healthcheck is healthy, so
# the next task can assume a working database. Without it, `db:migrate` races
# the cluster's own startup and fails with "the database system is starting up".
start_stack() {
    require_free_port "$POSTGRES_PORT" postgres "POSTGRES_PORT"
    info "🐳 Starting PostgreSQL (workspace: ${WORKSPACE_NAME}, project: ${COMPOSE_PROJECT_NAME})..."
    if ! compose up --detach --wait --wait-timeout 120 postgres; then
        echo ""
        fail "PostgreSQL did not come up healthy."
        info "   What the container did:"
        compose ps --all
        echo ""
        info "   Logs from the last minute:"
        compose logs --since 1m --tail 30
        exit 1
    fi
}

case "${1:-up}" in
    # Pull ahead of time, so a first run shows download progress without a
    # health wait ticking in parallel.
    init)
        info "⬇️  Pulling the PostgreSQL image..."
        compose pull --quiet postgres
        ok "Image ready"
        ;;

    up)
        start_stack
        echo ""
        ok "PostgreSQL ready on 127.0.0.1:${POSTGRES_PORT}  (db: ${POSTGRES_DB}, user: ${POSTGRES_USER})"
        ;;

    # Auto-start for `mise run dev`: a silent no-op when it is already running,
    # the full `up` path otherwise.
    ensure)
        stack_running && exit 0
        info "PostgreSQL is not running — starting it first."
        exec bash "$0" up
        ;;

    # Fail fast with one clear line. Used inside the pitchfork daemon, where a
    # process that boots anyway buries the real problem under connection retries.
    check)
        stack_running || die "PostgreSQL is not running. Run: mise run up (or just: mise run dev)"
        ;;

    down)
        info "🛑 Stopping PostgreSQL (data is kept)..."
        compose --profile dbgate stop
        ok "Stopped. Start again with: mise run up"
        ;;

    restart)
        info "🔄 Restarting PostgreSQL..."
        compose restart postgres
        compose up --detach --wait --wait-timeout 120 postgres >/dev/null
        ok "Restarted"
        ;;

    # Everything: containers, network, and the volume holding the data. The next
    # `up` starts from an empty database, which is the point.
    clean)
        info "🧹 Removing containers and data volumes for ${COMPOSE_PROJECT_NAME}..."
        compose --profile dbgate down --volumes --remove-orphans
        ok "Gone. The next 'mise run up' starts from an empty database."
        ;;

    status)
        echo "Workspace ${WORKSPACE_NAME}  (project: ${COMPOSE_PROJECT_NAME})"
        if postgres_running; then
            echo -e "  ${GREEN}●${NC} PostgreSQL  127.0.0.1:${POSTGRES_PORT}  db ${POSTGRES_DB}"
        else
            echo -e "  ${RED}○${NC} PostgreSQL  ${YELLOW}stopped${NC}"
        fi
        echo ""
        compose --profile dbgate ps --all --format "table {{.Service}}\t{{.Status}}\t{{.Ports}}" 2>/dev/null || true
        ;;

    logs)
        stack_running || die "Nothing is running. Start it with: mise run up"
        shift || true
        exec compose logs --follow --tail 50 "$@"
        ;;

    # DBGate, the opt-in web GUI. Kept here rather than in its own script
    # because it is the same compose project with a profile flag.
    dbgate)
        case "${2:-start}" in
            start)
                require_free_port "$DBGATE_PORT" dbgate "DBGATE_PORT"
                info "🚀 Starting DBGate..."
                compose --profile dbgate up --detach --wait --wait-timeout 120 dbgate
                ok "DBGate ready at http://localhost:${DBGATE_PORT}"
                ;;
            stop)
                compose --profile dbgate rm --stop --force dbgate
                ok "DBGate stopped"
                ;;
            open)
                local_url="http://localhost:${DBGATE_PORT}"
                open "$local_url" 2>/dev/null || xdg-open "$local_url" 2>/dev/null || echo "Open: $local_url"
                ;;
            *) die "Usage: services.sh dbgate [start|stop|open]" ;;
        esac
        ;;

    *)
        die "Usage: services.sh [init|up|ensure|check|down|restart|clean|status|logs|dbgate]"
        ;;
esac
