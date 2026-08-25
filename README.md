# tudu

Dockerized Go REST API for multi-user task management, built to experiment with clean architecture in Go. Users register, authenticate via JWT, and manage personal tasks with full activity history tracking.

## Tech Stack

- **Language**: Go 1.26
- **Router**: chi v5
- **ORM**: GORM + PostgreSQL 16
- **Auth**: JWT (HS256) + bcrypt
- **Migrations**: goose (SQL files)
- **API Spec**: OpenAPI 3.0 (`api/openapi.yml`) + Swagger UI
- **Dev tools**: mise (tasks + toolchain), pitchfork (dev server daemon), air (live reload), oapi-codegen

## Getting Started

Development runs natively with a [mise](https://mise.jdx.dev)-managed
toolchain. The only thing in a container is PostgreSQL, so Docker and mise are
the two prerequisites — mise installs Go and everything else itself.

```bash
mise trust          # trust this checkout's config (once)
mise run bootstrap  # prerequisites → toolchain → database → schema
mise run dev        # server with live reload
```

`bootstrap` is safe to re-run and stops with a specific instruction whenever
something needs a human. `mise run doctor` reports what is broken and how to
fix it; `mise tasks` lists everything available.

| Service | URL |
|---|---|
| HTTP API | http://localhost:8080 |
| Swagger UI | http://localhost:8080/swagger/ |
| PostgreSQL | localhost:5434 |
| DBGate (optional) | http://localhost:3011 |

> Each parallel worktree gets its own ports. Run `mise run wt:status` to see the layout.

> **The dev server is a daemon.** `mise run dev` tails its logs; Ctrl-C detaches
> the tail but leaves the server running. Use `mise run dev:stop` to stop it, or
> `mise run dev:ui` for pitchfork's dashboard.

## Configuration

Config is loaded from `config.yml`. All keys can be overridden via environment variables prefixed with `ENV_` (e.g. `ENV_DATABASE_SOURCE`).

```yaml
env: local                 # local | production
log:
  level: INFO
http_server:
  port: "8080"
database:
  source: ""               # PostgreSQL DSN
jwt:
  secret: ""               # HMAC signing secret
```

## API

All protected endpoints require `Authorization: Bearer <token>`.

**Auth**

| Method | Path | Description |
|---|---|---|
| POST | `/v1/auth/register` | Register; returns JWT + user |
| POST | `/v1/auth/login` | Login; returns JWT + user |

**Users**

| Method | Path | Description |
|---|---|---|
| GET | `/v1/users/me` | Authenticated user profile |

**Tasks**

| Method | Path | Description |
|---|---|---|
| POST | `/v1/tasks` | Create task |
| GET | `/v1/tasks` | List tasks (`?status=pending\|completed`) |
| GET | `/v1/tasks/{id}` | Get task |
| PATCH | `/v1/tasks/{id}` | Update task |
| POST | `/v1/tasks/{id}/complete` | Mark as completed |
| DELETE | `/v1/tasks/{id}` | Delete task |
| GET | `/v1/tasks/{id}/activities` | Activity history (audit log) |

Full API spec available at `/swagger.json` and `/swagger/` when the server is running.

## Development

```bash
mise run test ./...          # run tests
mise run lint                # go vet
mise run check               # format + vet + tests, before pushing
mise run generate:openapi    # regenerate types from api/openapi.yml
mise run db:rollback         # roll back last migration
mise run db:status           # migration status
mise run dbgate              # optional DB web GUI
mise run clean               # stop + drop this workspace's data volume
```

### Multiple Worktrees

Each git worktree can run a fully isolated stack — its own PostgreSQL
container, its own volume, its own ports — so several branches can serve at
once and a migration on one cannot touch another's schema:

```bash
git worktree add ../tudu-my-feature -b my-feature
cd ../tudu-my-feature

mise trust
mise run wt:setup      # allocates a slot; here, ports 8081 / 5435 / 3012
mise run up
mise run db:migrate
mise run dev           # → http://localhost:8081
```

`mise run wt:status` shows every worktree and the ports it owns.
`mise run wt:teardown` releases them — run it before `git worktree remove`.

See [docs/development.md](docs/development.md) for the full guide, including
the `dx/` → `mise` command mapping.

## Project Structure

See [ARCHITECTURE.md](ARCHITECTURE.md) for a bird's-eye map of the codebase and request flow.

```
├── api/openapi.yml          # OpenAPI 3.0 spec (source of truth)
├── cmd/                     # CLI commands: serve, migrate
├── db/migrations/           # SQL migration files (goose)
├── internal/
│   ├── transport/           # chi router, REST wiring, and JWT middleware
│   ├── user/                # Register, login, profile domain
│   ├── task/                # Task CRUD + activity log domain
│   │   ├── endpoint.go      # route registration and dependency wiring
│   │   ├── handler.go       # HTTP/OpenAPI request and response mapping
│   │   ├── service.go       # application flow and DTO conversion
│   │   ├── domain.go        # task aggregate, rules, and activity generation
│   │   ├── repository.go    # PostgreSQL/GORM persistence
│   │   └── dto.go           # request, response, and record DTOs
│   ├── common/
│   │   ├── datamodel/       # database-representative structs for GORM scans
│   │   └── util/            # shared utilities such as pagination
│   ├── swagger/             # Swagger UI + spec endpoint
│   └── config.go
├── pkg/
│   └── openapi/v1/          # Generated types from OpenAPI spec
├── mise.toml                # toolchain, environment, and every dev task
├── pitchfork.toml           # the dev server daemon
└── script/dev/              # the scripts those tasks call
```

## CLI

```bash
./tudu serve    # Start HTTP server
./tudu migrate  # Run database migrations
```

## Action Items

- Add a mock notification service before implementing the real notification service integration.
- Add worker scheduler to send reminders to the notification service.
- Add testcontainers to test infrastructure-layer integrations such as database access and API calls.
- Add end-to-end whitebox API tests that exercise HTTP routes through the application stack.
- Add database seeding for local development and repeatable manual testing.
- Find and implement a real-world use case where one domain module depends on another domain module, to simulate cross-domain coordination in this clean architecture experiment.
- Add `docs/playbooks` with manual smoke-test guides: runnable curls, prerequisites, seeded data assumptions, and expected API/database results.