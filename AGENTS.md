# AGENTS.md

Guidance for coding agents working in this repository.

## Development Environment

Everything runs through [mise](https://mise.jdx.dev). `mise.toml` pins the
toolchain, sets the environment, and defines every task; `script/dev/*.sh`
holds the implementations. Run `mise tasks` to list them.

PostgreSQL runs as a container (`script/dev/compose.yml`). Everything else —
the app, air, migrations, tests, `go vet`, codegen — runs natively on the host.
There is no dev image and no app container, so commands are run directly, not
through a `docker compose exec` wrapper.

```bash
mise trust             # once per checkout
mise run bootstrap     # fresh clone → running stack; safe to re-run
mise run doctor        # what is broken and how to fix it
```

### Common commands

```bash
mise run up                                          # start PostgreSQL
mise run down                                        # stop it, keep the data
mise run dev                                         # server, live reload (a daemon — see below)
mise run test ./...                                  # run all tests
mise run test ./internal/task -run TestList -v       # run one test
mise run lint                                        # go vet
mise run check                                       # format + vet + tests, before pushing
mise run generate:openapi                            # regenerate pkg/openapi/v1 from api/openapi.yml
mise run db:migrate                                  # apply pending migrations
mise run db:rollback                                 # roll back the last migration
mise run db:status                                   # migration status
mise run db:migration <name>                         # create a migration file
```

Outside mise (no database needed):

```bash
go test ./...
go build ./...
```

### The dev server is a daemon

`mise run dev` starts the server under pitchfork and tails its logs. **Ctrl-C
detaches the tail; the server keeps running.** Use `mise run dev:stop` to stop
it, `mise run dev:status` to check, `mise run dev:ui` for the terminal
dashboard and `mise run dev:web` for the browser one.

This matters when working autonomously: after `mise run dev`, do not assume the
server stopped when the command returned. Stop it explicitly, or reuse it.

pitchfork also exposes an MCP server (`.mcp.json`, created by `mise run
setup`), with `pitchfork_status`, `pitchfork_start`, `pitchfork_stop`,
`pitchfork_restart` and `pitchfork_logs`. Prefer those over shelling out when
they are available — they report the daemon's real state.

### Multiple worktrees

Each worktree gets a fully isolated stack — its own PostgreSQL container,
volume, ports and server daemon — so parallel branches cannot corrupt each
other's schema.

```bash
mise run wt:setup      # in a worktree: allocate a slot, write mise.local.toml
mise run wt:status     # every worktree and the ports it owns
mise run wt:teardown   # release everything; run BEFORE git worktree remove
```

Slot *n* uses ports `8080+n` (app), `5434+n` (postgres), `3011+n` (dbgate), and
compose project `tudu-wt<n>`. `mise.local.toml` is generated and gitignored —
never hand-edit it, and never commit it.

See `docs/development.md` for the full guide.

## Configuration

`config.yml` is gitignored and created by `mise run setup`. Keys are
overridable by environment variables with an `ENV_` prefix and `.` → `_`, e.g.
`database.source` → `ENV_DATABASE_SOURCE`. `mise.toml` sets
`ENV_DATABASE_SOURCE` and `ENV_HTTP_SERVER_PORT` so one `config.yml` works in
every worktree.

Ports and `COMPOSE_PROJECT_NAME` are hardcoded in `mise.toml` rather than read
from the environment — `docker compose` reads `COMPOSE_PROJECT_NAME` from the
environment itself, so an ambient value from another repo silently places
tudu's containers in that project. Do not "helpfully" convert them back to
`{{ env.X | default(...) }}`.

## OpenAPI Workflow

`api/openapi.yml` is the source of truth. Generated types live in
`pkg/openapi/v1/openapi.gen.go` and are committed. After editing the spec:

```bash
mise run generate:openapi
```

Config lives in `oapi_codegen.yml` (models only, no server stubs).

## Migrations

Migrations run through the app's own runner (`go run main.go migrate`), which
imports the goose library. There is deliberately **no goose CLI** — the
standalone binary pulls ClickHouse, MySQL, MSSQL, Vertica, YDB and Turso
drivers into a Postgres-only service.

Never edit a migration that has already been applied. `20260503000005` is
defensive (`DROP COLUMN IF EXISTS`) precisely because migration 2 was edited
after the fact, which left the chain unable to replay on an empty database.

## Architecture

See `ARCHITECTURE.md` for a detailed walkthrough of code structure and data
flow.

**DTO boundary naming conventions:**
- `*RequestDTO` — handler → service input
- `*ResponseDTO` — service → handler output
- `*RecordDTO` — service ↔ repository records
- `internal/common/datamodel` — DB-representative structs scanned by GORM;
  repositories map these to `*RecordDTO` before returning

**Domain aggregates:** `internal/task/domain.go` owns domain constants and
aggregate behaviour. The `Task` aggregate carries pending `Activities`;
`repository.go` persists both atomically in a single transaction. Business
logic (e.g. activity diff generation) belongs in the domain layer, not the
repository.

**Pagination:** shared utility lives in `internal/common/util/pagination.go`.
Default page=1, limit=20, max limit=100. Invalid params normalise silently.
Repository returns `([]RecordDTO, int64, error)`; service wraps in
`util.PagingResponse[T]`.

**API responses:** metadata fields (pagination, etc.) use `snake_case`.
