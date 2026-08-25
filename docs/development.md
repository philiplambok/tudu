# Development

Everything here runs through [mise](https://mise.jdx.dev). `mise.toml` is the
entry point: it pins the toolchain, sets the environment, and defines every
task. `mise tasks` lists them all.

The split worth understanding up front:

- **PostgreSQL runs in Docker**, from `script/dev/compose.yml`. It is the one
  thing a container is genuinely better at — same pinned image for everyone, no
  build toolchain to satisfy, and a broken cluster is thrown away rather than
  debugged.
- **Everything else runs natively**: the app, air, migrations, tests, `go vet`,
  codegen. The edit-build-run loop has no container in it, so there is no image
  to rebuild when a dependency changes and no volume mount between you and your
  own source tree.

## First run

```bash
mise trust          # once per checkout
mise run bootstrap  # prerequisites → toolchain → database → schema
mise run dev        # server on http://localhost:8080
```

`bootstrap` is safe to re-run at any point. It stops with a specific
instruction whenever something needs a human — a missing compiler, a stopped
Docker daemon — rather than failing several steps later with something cryptic.
To drive the steps yourself instead: `preflight`, `install`, `up`, `setup`.

If something is wrong and you would rather be told what:

```bash
mise run doctor
```

## The dev server is a daemon

This is the one behavioural difference from the old `./dx/dev`, and it is worth
knowing before it surprises you.

`mise run dev` starts the server under
[pitchfork](https://github.com/jdx/pitchfork) and then tails its logs.
**Ctrl-C only detaches the log tail — the server keeps running.**

```bash
mise run dev          # start it, follow the logs
mise run dev:logs     # re-attach to the logs
mise run dev:status   # is it running?
mise run dev:ui       # terminal dashboard
mise run dev:web      # browser dashboard
mise run dev:restart
mise run dev:stop     # actually stop it
```

`mise run dev:ui` opens pitchfork's TUI dashboard: live status, log viewing,
start/stop, fuzzy search. It is scoped to this checkout, so a worktree's
dashboard shows that worktree's server and not every other one on the machine.

`mise run dev:web` opens the browser dashboard at http://127.0.0.1:3120. The
web UI is owned by the *supervisor*, which is one per machine rather than one
per project, so it lists every pitchfork daemon you have running — across every
repo — not just tudu's. Its settings are also read once at supervisor startup
and do not hot-reload, which is why `dev:web` restarts the supervisor. That
bounces other projects' daemons, so it is a deliberate command rather than
something `mise run dev` does for you.

The upside of daemons is the next section: several branches can serve at once,
each from a terminal you are free to close.

## Command reference

### Services

| Command | Description |
|---|---|
| `mise run up` | Start PostgreSQL (initialises the cluster on first run) |
| `mise run down` | Stop it, keeping the data |
| `mise run status` | Is it running, and on which ports |
| `mise run logs` | Tail the PostgreSQL logs |
| `mise run clean` | Remove this workspace's containers **and its data volume** |
| `mise run dbgate` | Start DBGate, the opt-in web GUI |

### The server

| Command | Description |
|---|---|
| `mise run dev` | Start with live reload, follow the logs |
| `mise run dev:stop` | Stop the daemon |
| `mise run dev:ui` | pitchfork's terminal dashboard (this checkout only) |
| `mise run dev:web` | pitchfork's browser dashboard, port 3120 (all projects) |
| `mise run dev:status` | List this checkout's daemons |
| `mise run dev:logs` | Follow the logs |

### Database

| Command | Description |
|---|---|
| `mise run db:migrate` | Apply pending migrations |
| `mise run db:rollback` | Roll back the most recent migration |
| `mise run db:status` | Which migrations have been applied |
| `mise run db:migration <name>` | Create a new migration file |
| `mise run db:reset` | Drop, recreate and migrate (**destructive**) |
| `mise run db:psql` | psql shell on the development database |

`db:migration` normalises the name, so `mise run db:migration "Add Tasks
Priority"` and `mise run db:migration add-tasks-priority` both produce
`db/migrations/<utc-timestamp>_add_tasks_priority.sql`.

### Tests, lint, codegen

| Command | Description |
|---|---|
| `mise run test` | `go test ./...` |
| `mise run test ./internal/task -run TestName -v` | Arguments pass straight through |
| `mise run lint` | `go vet ./...` |
| `mise run fmt` | `gofmt -s -w .` |
| `mise run check` | Format check + vet + tests. Run before pushing |
| `mise run generate:openapi` | Regenerate `pkg/openapi/v1/openapi.gen.go` |

### Worktrees

| Command | Description |
|---|---|
| `mise run wt:setup` | Give this worktree its own stack |
| `mise run wt:status` | Every registered worktree and the ports it owns |
| `mise run wt:teardown` | Remove this worktree's stack, release its slot |

## Parallel worktrees

Several branches can run at once, each fully isolated — its own PostgreSQL
container, its own volume, its own ports, its own server daemon. A migration
on one branch cannot touch another branch's schema.

```bash
git worktree add ../tudu-my-feature -b my-feature
cd ../tudu-my-feature

mise trust
mise run wt:setup     # allocates a slot, writes mise.local.toml
mise run up
mise run db:migrate
mise run dev          # → http://localhost:8081
```

`wt:status` shows the layout from anywhere:

```
  SLOT APP    PG     DBGATE PATH
  0    8080   5434   3011   /Users/you/tudu  (primary)
  1    8081   5435   3012   /Users/you/tudu-my-feature
```

### How the isolation works

**Slots.** `wt:setup` allocates a slot number from a registry kept beside the
shared git directory (`.git/tudu-worktrees`). Every port is that slot's base
port plus the slot number, and the compose project is `tudu-wt<slot>`.

The slot is deliberately *not* the worktree's position in `git worktree list`:
that shifts when an earlier worktree is removed, which would silently move a
surviving worktree onto another one's ports — and, here, onto another one's
database. The registry keys on the absolute path instead, so a worktree keeps
its slot for life and a removed one frees exactly its own.

**`mise.local.toml`.** `wt:setup` generates it, `wt:teardown` removes it, and
it is gitignored. It overrides `mise.toml`'s `[env]` with this worktree's
values — and it writes out *every* value, including the ones that look derived
like `ENV_DATABASE_SOURCE`. That is on purpose: mise only re-renders `[env]`
templates under `mise run`, so a derived value would keep a stale port under
`mise exec` or an activated shell, and quietly point the app at the primary
checkout's database.

**Daemons.** pitchfork namespaces daemons by directory, so `serve` in one
worktree is a different daemon from `serve` in another. `dev:stop` cannot
reach across.

### Tearing down

```bash
mise run wt:teardown     # containers, volume, config link, slot
git worktree remove ../tudu-my-feature
```

Run `wt:teardown` **before** removing the worktree. The server is a daemon:
deleting the directory does not stop it, and a survivor keeps holding that
slot's ports, so the next worktree given that slot fails to bind. If it does
happen, `wt:setup` notices the busy port and tells you how to find the
leftovers — or `pitchfork list` shows every daemon on the machine, namespaced
by directory.

## MCP (AI assistants)

pitchfork ships an MCP server, so an assistant can manage the dev server
directly instead of guessing at its state. `.mcp.json.example` is the committed
baseline; `mise run setup` copies it to `.mcp.json`, which is gitignored
because that is also where personal servers and tokens go.

```json
{
  "mcpServers": {
    "pitchfork": { "type": "stdio", "command": "pitchfork", "args": ["mcp"] }
  }
}
```

Five tools: `pitchfork_status`, `pitchfork_start`, `pitchfork_stop`,
`pitchfork_restart`, `pitchfork_logs`. Worth having — the server being a daemon
is exactly the thing an assistant otherwise gets wrong, assuming it stopped
when a command returned.

`wt:setup` symlinks `.mcp.json` into a worktree along with `config.yml`.

## Configuration

The app reads `config.yml`, which is gitignored — `mise run setup` creates it
from `config.example.yml` and generates a dev JWT secret.

Any key can be overridden by an environment variable with an `ENV_` prefix and
`.` replaced by `_`, so `database.source` becomes `ENV_DATABASE_SOURCE`.
`mise.toml` sets exactly two:

```
ENV_DATABASE_SOURCE    the workspace's PostgreSQL, on its own port
ENV_HTTP_SERVER_PORT   the workspace's app port
```

That is what lets one `config.yml` work unchanged in every worktree — and it is
why `wt:setup` symlinks the primary's `config.yml` into a new worktree instead
of making you set one up per branch.

Note that `mise.toml` hardcodes the ports and `COMPOSE_PROJECT_NAME` rather
than reading them from the environment. Deferring to ambient values is a
footgun: `docker compose` reads `COMPOSE_PROJECT_NAME` from the environment
itself, so a stray export for another repo silently puts tudu's containers and
volumes inside that project — and `APP_PORT` is a name plenty of other tools
export. To use different ports, edit `mise.local.toml`.

## Ports

| Service | Primary | Slot *n* |
|---|---|---|
| HTTP API | http://localhost:8080 | 8080 + *n* |
| Swagger UI | http://localhost:8080/swagger/ | — |
| PostgreSQL | localhost:5434 | 5434 + *n* |
| DBGate | http://localhost:3011 | 3011 + *n* |

## Toolchain notes

**air** and **pitchfork** come from mise (`[tools]` in `mise.toml`).
**oapi-codegen** comes from go.mod's `tool` block, because it generates code
that is committed and compiled — that belongs in go.sum with the rest of the
build. air only watches files, and `go get -tool`-ing it would pull all of Hugo
into the dependency graph for a binary that never ships.

There is **no goose CLI**. Migrations run through the app's own `migrate`
command, which imports the goose library directly, so there is one migration
code path and no way for a CLI and a library to disagree on a version. The
standalone binary would add ClickHouse, MySQL, MSSQL, Vertica, YDB and Turso
drivers to a Postgres-only service.

## Migrating from `dx/`

| Old | New |
|---|---|
| `./dx/build` | *gone* — no image to build; `mise install` |
| `./dx/start` | `mise run up` |
| `./dx/stop` | `mise run down` |
| `./dx/stop --remove` | `mise run clean` |
| `./dx/dev` | `mise run dev` |
| `./dx/shell`, `./dx/exec <cmd>` | *gone* — you are already on the host |
| `./dx/status` | `mise run status` |
| `./dx/logs` | `mise run logs` |
| `./dx/clean` | `mise run clean` |
| `./dx/test ./...` | `mise run test ./...` |
| `./dx/lint` | `mise run lint` |
| `./dx/db migrate` | `mise run db:migrate` |
| `./dx/db migrate:rollback` | `mise run db:rollback` |
| `./dx/db status` | `mise run db:status` |
| `./dx/db migration <name>` | `mise run db:migration <name>` |
| `./dx/generate openapi` | `mise run generate:openapi` |
| `./dx/dbgate start` | `mise run dbgate` |
| `./dx/workspace init <name> <offset>` | `mise run wt:setup` (slot allocated for you) |
| `./dx/workspace show` | `mise run wt:status` |
| `./dx/help` | `mise tasks` |
