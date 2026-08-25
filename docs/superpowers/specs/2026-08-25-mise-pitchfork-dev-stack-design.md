# Replacing the `dx/` Docker toolchain with mise + pitchfork

**Date:** 2026-08-25
**Status:** implemented

## Problem

`dx/` ran everything inside a container: the app, `go test`, `go vet`,
`oapi-codegen`, even `goose`. Every command was a `docker compose exec` away
from the developer's own source tree, a dependency change meant rebuilding an
image, and editor tooling on the host worked against a Go install that the
project did not manage.

The multi-worktree support added in `2026-05-10-multi-worktree-docker.md`
worked, but required each worktree to be told its own name and port offset by
hand (`./dx/workspace init feature-branch 1`), with nothing stopping two
worktrees from choosing the same offset.

## Approach

Adopt the pattern already proven in `kredigram-service`: mise as the single
entry point for the toolchain and every task, pitchfork supervising the dev
server, and Docker reduced to the one job it is genuinely best at.

**The split.** PostgreSQL stays a container — same pinned image for everyone,
no build toolchain to satisfy, and a corrupted cluster is deleted rather than
debugged. Everything else runs natively: the app, air, migrations, tests,
`go vet`, codegen. The edit-build-run loop has no container in it.

**Worktree isolation.** Each worktree gets a *full* stack — its own PostgreSQL
container, volume, ports and daemon — rather than kredigram's model of one
shared database with per-worktree app ports. tudu has no testcontainers yet, so
branches share the development database directly, and a migration on one branch
would otherwise change the schema every other worktree sees.

## Design

| Piece | Role |
|---|---|
| `mise.toml` | `[tools]` pins, `[env]` workspace values, ~30 tasks wrapping the scripts |
| `mise.local.toml` | Per-worktree overrides. Generated, gitignored |
| `pitchfork.toml` | One daemon, `serve`, which runs `mise run dev:serve` |
| `script/dev/compose.yml` | PostgreSQL, plus an opt-in DBGate profile |
| `script/dev/*.sh` | `_common.sh` and one script per task family |

Removed: all of `dx/`, `docker-compose.dev.yml`, `.dockerignore`.

### Slot allocation

`wt:setup` allocates a slot from a registry at `.git/tudu-worktrees`, keyed on
the worktree's absolute path. Slot *n* gets ports `8080+n` / `5434+n` /
`3011+n` and compose project `tudu-wt<n>`.

The slot is deliberately not a worktree's position in `git worktree list`: that
shifts when an earlier worktree is removed, which would move a surviving
worktree onto another's ports and database.

### Why `mise.local.toml` writes every leaf

mise re-renders `[env]` templates under `mise run`, but not under `mise exec`
or an activated shell. A `mise.local.toml` that set only `PORT_OFFSET` and let
`mise.toml` derive `ENV_DATABASE_SOURCE` from it would therefore keep a stale
connection string in exactly the contexts a developer's editor uses — silently
pointing a worktree at the primary checkout's database. Every derived value is
written out in full instead.

### Why the ports and project name are literals

`mise.toml` hardcodes `COMPOSE_PROJECT_NAME`, `APP_PORT`, `POSTGRES_PORT` and
`DBGATE_PORT` rather than using `{{ env.X | default(...) }}`.

This was found the hard way. The development machine had
`COMPOSE_PROJECT_NAME=kredigram-native` and `APP_PORT=3000` exported globally;
the first `mise run bootstrap` created tudu's PostgreSQL container and volume
inside the *kredigram* compose project. `docker compose` reads
`COMPOSE_PROJECT_NAME` from the environment itself, so deferring to an ambient
value is not a convenience — it is a way for one repo's stray export to
capture another repo's containers. `mise.local.toml` is the override path.

## Decisions worth recording

**No goose CLI.** `dx/db` shelled out to a `goose` binary. Adding it via
`go get -tool` pulls ClickHouse, MySQL, MSSQL, Vertica, YDB and Turso drivers
into a Postgres-only service. Instead `cmd/migrate.go` gained a `--status`
flag, using the goose library it already imports, and `db:migration` writes the
file directly. One migration code path, no version skew.

**air from mise, oapi-codegen from go.mod.** oapi-codegen generates code that is
committed and compiled, so it belongs in go.sum with the rest of the build.
air only watches files, and `go get -tool`-ing it would pull all of Hugo,
godartsass and libsass into the dependency graph for a binary that never ships.

**`go vet`, not golangci-lint.** `dx/lint` ran `go vet`. Changing what the
project considers a lint failure is a real change and belongs in its own PR.

**The dev server is now a daemon.** This is the one behavioural regression
risk: Ctrl-C on `mise run dev` detaches the log tail instead of stopping the
server. It is what makes parallel worktrees pleasant, and it is called out in
the README, in `docs/development.md`, in `AGENTS.md`, and in `dev`'s own
output.

## Out-of-scope fix

`20260503000005_drop_users_avatar_url.sql` could not replay on an empty
database: commit `5ea246e` edited the already-applied
`20260503000002_create_users.sql` to remove `avatar_url` from the `CREATE
TABLE`, but left the migration that drops the column in place. Since
`mise run bootstrap` promises "fresh clone → running stack", this blocked the
deliverable. Fixed minimally with `DROP COLUMN IF EXISTS` / `ADD COLUMN IF NOT
EXISTS`, so both old and new databases replay cleanly.

## Verification

Run end-to-end on macOS before merging:

- `mise run bootstrap` from an empty state — all six migrations apply
- `mise run dev` → `POST /v1/auth/register` returns 201, row lands in
  `tudu-primary`'s database
- `mise run check` (format + vet + tests) passes
- `mise run generate:openapi` produces no diff
- A second worktree at slot 1 serves on 8081 against its own database while the
  primary serves on 8080 — a user registered on one is absent from the other
- `mise run wt:teardown` removes the container, volume, config symlink and slot
