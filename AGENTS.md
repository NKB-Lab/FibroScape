# AGENTS.md

<!-- >>> projectmem bridge >>> -->
## projectmem (MANDATORY)

This project uses projectmem for persistent memory + workflow rules.

This project is registered with projectmem as **fibroscape**.
Pass `project="fibroscape"` on any projectmem tool call.

SESSION START — call `start_session()` once, BEFORE answering ANY
question about this project. It returns the project's mandatory
workflow rules, the memory summary and the current plan in one
response. Do NOT answer from conversation history or by re-reading
package.json / README / source files. Call `get_project_map()` only
when the file layout matters.

BEFORE modifying ANY file:
  - Call `precheck_file(file_path)` — check failure history first.

DURING work — use MCP write tools, NEVER edit `.projectmem/`
files directly via filesystem write:
  - On a bug discovery → `log_issue(summary, location)`.
  - After each fix attempt → `record_attempt(summary, outcome, issue_id)`.
  - After confirmation → `record_fix(summary, issue_id)`.
    Pass the id `log_issue` returned: while several issues are open,
    both calls are refused without it.
  - On a design choice → `add_decision(summary)`.
  - On a gotcha / setup detail → `add_note(summary)`.
  - When a new decision REPLACES an older one → pass
    `supersedes="<old event id>"` to `add_decision`. The log stays
    append-only; the old decision is tagged retired and drops out of
    summary.md, so the summary never shows two answers to the same
    question. add_decision replies with each decision's id;
    search_events(query) finds older ones.

Editing `.projectmem/summary.md` or `.projectmem/PROJECT_MAP.md`
directly bypasses event logging and breaks audit replay. The
summary file regenerates from `events.jsonl` automatically — write
via the MCP tools and the summary will follow.

Do not re-scan source files when MCP tools can give you the same
answer for a fraction of the tokens a re-scan costs. This is not optional.
<!-- <<< projectmem bridge <<< -->

## Project Overview

**FibroScape** is BRIC-NIBMG's interactive single-cell Cancer-Associated Fibroblast (CAF) atlas for head and neck cancers, serving nine CAF states across six studies and twelve spatial transcriptomics tissue samples under the `/fibroscape/` sub-path.

It runs behind the shared host Nginx proxy (`NIBMG_RESEARCH_PORTALS`) using the NIBMG Research Portal standard:

```text
Outer Host Nginx (portals.d/fibroscape.conf, maintenance/fibroscape.html + .flag)
  └─ proxy_pass http://127.0.0.1:${HTTP_PORT}          (default 8002, no prefix strip)
       └─ Anubis (127.0.0.1:${HTTP_PORT}:8923, BASE_PREFIX=/fibroscape, STRIP_BASE_PREFIX=false)
            └─ Internal Nginx (nginx:1.30-alpine, :8080 non-root on fibroscape-network)
                 ├─ /fibroscape/api/cache/clear  -> 403 (blocked externally)
                 ├─ /fibroscape/api/health       -> api:8002 (unthrottled)
                 ├─ /fibroscape/api/             -> api:8002 (FastAPI + ORJSON + TTL cache + Nginx proxy_cache)
                 ├─ /fibroscape/media/s*.webp    -> :ro mount of ./backend/spatial_images/
                 └─ /fibroscape/                 -> frontend:3002 (Nuxt 3 SSR)
                      └─ postgres:17.5-trixie (:5432 on fibroscape-network, 184 GB GeneEchelon cluster)
```

## Repository & Git Layout

`backend/` (`umap_plotter_backend`) and `frontend/` (`umap_plotter`) are **independent nested Git repositories**. Portal-level Docker, Nginx, scripts, and agent memory live at the `portals/fibroscape/` root without replacing their `.git` directories.

| Path | Purpose |
| :--- | :--- |
| `backend/` | FastAPI + SQLAlchemy 2.0 + psycopg2 API (`app/` package: `routers/`, `services/`, `db/`, `config.py`, `cache.py`), `tests/`, `sql/`, Dockerfile, `pyproject.toml`, `uv.lock` |
| `backend/database/` | **184 GB PostgreSQL 17.5 glibc `en_US.UTF-8` cluster (`GeneEchelon`)** — gitignored, never copy into build context |
| `backend/spatial_images/` | 12 H&E tissue slide images (`s1.webp`..`s12.webp`, `.png`) mounted `:ro` into internal Nginx at `/srv/spatial_images` |
| `frontend/` | Nuxt 3.17 + Vue 3.5 + Pinia + PrimeVue 4 + Tailwind 4 + ECharts/ECharts-GL SSR app (Bun build, Node 22 runtime) |
| `docker-compose.yml` | Hardened 5-service stack (`postgres`, `api`, `frontend`, `nginx`, `anubis`) on isolated `fibroscape-network` |
| `docker-compose.podman.yml` | Rootless Podman overlay adding `userns_mode: keep-id` for `postgres` and `nginx` (do not apply on Docker Engine) |
| `scripts/manage.sh` | Runtime-aware lifecycle helper (auto-detects Docker vs rootless Podman and applies `docker-compose.podman.yml`) |
| `docker/nginx/default.conf` | Internal Nginx config (rate limiting, CSP/security headers, API `proxy_cache`, spatial image alias, cache-clear deny) |
| `docker/nginx/host-nginx-snippet.conf` | Outer-Nginx `portals.d/fibroscape.conf` template (`${HTTP_PORT}`, HSTS, 503 maintenance fallback) |
| `docker/nginx/maintenance.html` | Self-contained HTTP 503 maintenance page (zero external URLs) |
| `docker/postgres/pg_hba.conf` | Read-only HBA config for internal `fibroscape-network` access |
| `scripts/sync-host-nginx.sh` | Renders `.env` `HTTP_PORT` into outer Nginx `portals.d/fibroscape.conf` and copies `maintenance.html` (regular files only) |
| `scripts/check-production.sh` | Pre-flight & runtime verification (`.env`, Anubis key/cookies, `data/` `0755` perms, stale `postmaster.pid`, Compose, health) |
| `.env.example` | Documented environment variables (copy to `.env`; never commit `.env`) |
| `data/nginx-cache/`, `data/nginx-logs/`, `data/postgres-logs/` | Persistent Nginx cache/logs and 7-day rolling PostgreSQL logs (`0755`, never `777`) |
| `.projectmem/` | Persistent agent memory (`events.jsonl` tracked; `watch.pid`/`watch.log`/`structure.json` gitignored) |

## Port Map

Only `anubis` publishes a port to the host (`127.0.0.1:${HTTP_PORT}:8923`). Never publish any container on `0.0.0.0`.

| Service | Scope | Port | Notes |
| :--- | :--- | :--- | :--- |
| `anubis` | Host loopback (`127.0.0.1`) | `${HTTP_PORT:-8002}` -> `8923` | Single entry point; sync outer Nginx after changing `HTTP_PORT` |
| `nginx` | Internal (`fibroscape-network`) | `8080` | Non-root `${PG_UID:-1000}:${PG_GID:-1000}`; routes `/fibroscape/api/`, `/fibroscape/media/s*.webp`, `/fibroscape/` |
| `api` | Internal / local dev | `8002` | Native prefix `/fibroscape/api/`; health at `/fibroscape/api/health` |
| `frontend` | Internal / local dev | `3002` | Native `baseURL: /fibroscape/`; `NUXT_PUBLIC_API_BASE_URL=/fibroscape/api` |
| `postgres` | Internal (`fibroscape-network`) | `5432` | Never exposed to host |

## Key Technical Architecture & Gotchas

1. **PostgreSQL 17.5 glibc 2.41 requirement**: `backend/database/` is 184 GB and initialized with glibc `2.41` (`en_US.UTF-8` collation). **Always use `postgres:17.5-trixie` (Debian 13 Trixie = glibc `2.41`), never `postgres:17.5-bookworm` (glibc `2.36`) or `postgres:alpine` (musl)**, to avoid collation version mismatch warnings and text B-tree index corruption.
2. **Never `chown` `backend/database/`**: The `postgres` service runs as `user: "${PG_UID:-1000}:${PG_GID:-1000}"` matching host ownership of the 184 GB cluster.
3. **Stale `postmaster.pid`**: If `backend/database/postmaster.pid` references an old host path and no host Postgres is running, remove it before `docker compose up -d`.
4. **PostgreSQL memory overrides**: `backend/database/postgresql.auto.conf` sets `shared_buffers = '8GB'`. `docker-compose.yml` overrides this via CLI `-c` flags (`POSTGRES_SHARED_BUFFERS`, `POSTGRES_SHM_SIZE`, `POSTGRES_MEM_LIMIT` in `.env`) so it runs safely on both 32 GB dev hosts and larger production servers.
5. **Columnar API + in-memory cache**: `backend/app/services/` returns index-aligned columnar arrays (`cell_id`, `x`, `y`, `z`, `cluster`, `source`) cached in `TTLCache` (6h TTL, single-flight locking, pre-serialized JSON bytes). After DB imports, clear the cache internally (`docker compose exec api ...` with `X-Cache-Token` configured, or restart `api`). Do **not** expose `POST /fibroscape/api/cache/clear` publicly.
6. **Frontend performance invariants**: `frontend/stores/embeddings.js` keeps ~100k-cell arrays **outside Vue deep reactivity** (plain `Map` + plain arrays + `shallowRef` + `dataVersion` counter). Never add deep watchers over `scatterData` or spread 100k+ items into `Math.min(...arr)`.
7. **API URL configuration**: `frontend/api/geneAPI.js` reads `useRuntimeConfig().public.API_BASE_URL` (default `/fibroscape/api`). Never hardcode LAN IPs (`10.10.6.80`, etc.).
8. **Spatial media split**: `/fibroscape/media/s1.webp`..`s12.webp` come from `backend/spatial_images/` via internal Nginx regex location; `/fibroscape/media/tutorial_poster.jpg` comes from `frontend/public/media/` via Nuxt.
9. **Rootless Podman userns mapping**: In rootless Podman, `user: "${PG_UID:-1000}:${PG_GID:-1000}"` maps to a host subuid unless `userns_mode: keep-id` is set, causing `postgres` to lose access to `0700` `backend/database` (`chmod: Operation not permitted` + false `Database is uninitialized / POSTGRES_PASSWORD` error) and `nginx` to lose write access to `data/nginx-*`. Always use `./scripts/manage.sh up --build` (or pass `-f docker-compose.yml -f docker-compose.podman.yml`) on rootless Podman; do **not** apply `docker-compose.podman.yml` on Docker Engine.

## Common Commands

```bash
# 1. Configure environment
cp .env.example .env
# Edit .env: set ANUBIS_ED25519_PRIVATE_KEY_HEX=$(openssl rand -hex 32) and optional CACHE_CLEAR_TOKEN

# 2. Validate Compose config (auto-detects Docker vs rootless Podman)
./scripts/manage.sh validate
docker compose --env-file .env.example config -q

# 3. Sync outer host Nginx snippet & 503 maintenance page (test dry-run or live)
./scripts/sync-host-nginx.sh /tmp/test-sync/portals.d /tmp/test-sync/maintenance
./scripts/sync-host-nginx.sh

# 4. Run production readiness checks
./scripts/check-production.sh

# 5. Build and start stack (only when explicitly requested by user)
./scripts/manage.sh up --build
# Or explicitly on rootless Podman:
# docker compose -f docker-compose.yml -f docker-compose.podman.yml up -d --build

# 6. Local development (outside Docker)
# Backend:
cd backend && uv run uvicorn app.main:app --host 127.0.0.1 --port 8002 --reload
# Frontend:
cd frontend && PORT=3002 NUXT_PUBLIC_API_BASE_URL=http://127.0.0.1:8002/fibroscape/api bun run dev
```

## Guardrails for Agents

1. **Do not start, stop, or restart live Docker containers or PostgreSQL** unless the user explicitly asks.
2. **Never commit `.env` or real secrets**; update `.env.example` instead.
3. **Never modify `backend/database/` files directly** (184 GB live data cluster) without explicit user confirmation.
4. **Always pin Docker image tags** (no `:latest`), bind published ports to `127.0.0.1:` only, and keep `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, `mem_limit`, and `pids_limit` on every service.
5. **Keep `data/nginx-cache`, `data/nginx-logs`, and `data/postgres-logs` at `0755`** (never `777`).
6. **Keep `projectmem` updated**: record architectural decisions (`pjm decision`), gotchas (`pjm note`), and bug fixes (`pjm log` / `pjm attempt` / `pjm fix`), then run `pjm export --claude-md` after major changes.

