# FibroScape

Interactive single-cell Cancer-Associated Fibroblast (CAF) atlas for head and neck cancers developed at **BRIC-NIBMG**. FibroScape serves nine CAF states across six studies and twelve spatial transcriptomics tissue samples under the `/fibroscape/` sub-path.

## Architecture

```text
Outer Host Nginx (portals.d/fibroscape.conf, maintenance/fibroscape.html + .flag)
  └─ proxy_pass http://127.0.0.1:${HTTP_PORT}          (default 8002, prefix preserved)
       └─ Anubis (127.0.0.1:${HTTP_PORT}:8923, BASE_PREFIX=/fibroscape, STRIP_BASE_PREFIX=false)
            └─ Internal Nginx (nginx:1.30-alpine, :8080 non-root on fibroscape-network)
                 ├─ /fibroscape/api/cache/clear  -> 403 (blocked externally)
                 ├─ /fibroscape/api/health       -> api:8002 (unthrottled)
                 ├─ /fibroscape/api/             -> api:8002 (FastAPI + ORJSON + TTL cache + Nginx proxy_cache)
                 ├─ /fibroscape/media/s*.webp    -> :ro mount of ./backend/spatial_images/
                 └─ /fibroscape/                 -> frontend:3002 (Nuxt 3 SSR)
                      └─ postgres:17.5-trixie (:5432 on fibroscape-network, GeneEchelon cluster)
```

- **Frontend (`frontend/`)**: Nuxt 3.17, Vue 3.5, Pinia, PrimeVue 4, Tailwind CSS 4, ECharts / ECharts-GL (Bun build, Node 22 SSR runtime on internal port `3002`).
- **Backend (`backend/`)**: FastAPI, SQLAlchemy 2, psycopg2, ORJSON, Uvicorn (internal port `8002`, native `/fibroscape/api/` prefix, in-memory `TTLCache`).
- **Database (`backend/database/`)**: 184 GB PostgreSQL 17.5 cluster (`GeneEchelon`, glibc `en_US.UTF-8`).
- **Edge & Protection**: Anubis Proof-of-Work gateway (`127.0.0.1:${HTTP_PORT}:8923`) in front of internal `nginx:1.30-alpine` on an isolated `fibroscape-network`.

## Repository Layout

`backend/` (`umap_plotter_backend`) and `frontend/` (`umap_plotter`) are maintained as Git submodules pointing to their respective repositories. Portal operations live at this root:

| Path | Purpose |
| :--- | :--- |
| `docker-compose.yml` | Hardened 5-service stack (`postgres`, `api`, `frontend`, `nginx`, `anubis`) |
| `.env.example` | Environment template (copy to `.env`; never commit `.env`) |
| `docker/nginx/default.conf` | Internal Nginx config (rate limits, security headers, API cache, spatial media) |
| `docker/nginx/host-nginx-snippet.conf` | Outer host Nginx template (`${HTTP_PORT}`, HSTS, 503 maintenance fallback) |
| `docker/nginx/maintenance.html` | Self-contained HTTP 503 maintenance page (zero external assets) |
| `docker/postgres/pg_hba.conf` | Read-only internal network HBA config for PostgreSQL |
| `scripts/sync-host-nginx.sh` | Renders `.env` `HTTP_PORT` into outer Nginx `portals.d/fibroscape.conf` & copies `maintenance.html` |
| `scripts/check-production.sh` | Pre-flight & runtime verification script |
| `data/nginx-cache/`, `data/nginx-logs/`, `data/postgres-logs/` | Persistent Nginx cache/logs and 7-day rolling PostgreSQL logs (`0755`, mounted at `/var/log/postgresql`) |
| `AGENTS.md`, `CLAUDE.md`, `.projectmem/` | Agent instructions and persistent project memory (`fibroscape`) |

## Prerequisites

- Docker Engine + Docker Compose v2
- `envsubst` (`gettext-base`) and `openssl`
- Initialized PostgreSQL 17.5 cluster at `backend/database/` (owned by `PG_UID:PG_GID`, default `1000:1000`)
- Spatial slide images (`s1.webp`..`s12.webp`) in `backend/spatial_images/`

## Production Setup & Deployment

0. **Clone or pull with submodules**:
   ```bash
   # Fresh clone (pulls outer repo + backend & frontend submodules)
   git clone --recurse-submodules git@github.com:NKB-Lab/FibroScape.git
   cd FibroScape

   # Updating an existing clone
   git pull --recurse-submodules
   # Or, if already cloned without --recurse-submodules:
   git submodule update --init --recursive
   ```

1. **Create `.env` from `.env.example`**:
   ```bash
   cp .env.example .env
   openssl rand -hex 32   # set ANUBIS_ED25519_PRIVATE_KEY_HEX in .env
   openssl rand -hex 24   # optional: set CACHE_CLEAR_TOKEN in .env
   ```
   Verify `PG_UID` / `PG_GID` match `stat -c '%u:%g' backend/database`, and tune `POSTGRES_SHARED_BUFFERS`, `POSTGRES_SHM_SIZE`, and `POSTGRES_MEM_LIMIT` to match host RAM.

2. **Clear any stale `postmaster.pid`** (only after verifying no host PostgreSQL process is running):
   ```bash
   rm -f backend/database/postmaster.pid
   ```

3. **Ensure data directories have `0755` permissions** (never `777`):
   ```bash
   mkdir -p data/nginx-cache data/nginx-logs data/postgres-logs
   chmod 0755 data data/nginx-cache data/nginx-logs data/postgres-logs
   ```

4. **Build and start the stack**:
   ```bash
   docker compose up -d --build
   ```

5. **Sync outer host Nginx config & maintenance page** (re-run whenever `HTTP_PORT` changes):
   ```bash
   ./scripts/sync-host-nginx.sh
   # or from NIBMG_RESEARCH_PORTALS root:
   # pixi run infra-sync-portals
   ```
   Then reload host Nginx (`sudo nginx -t && sudo systemctl reload nginx`).

6. **Run production readiness checks**:
   ```bash
   ./scripts/check-production.sh
   ```

## Operations

### Planned Maintenance Mode (HTTP 503)

Toggle maintenance mode on the host without stopping containers:

```bash
# Enable maintenance page
sudo touch /var/www/maintenance/fibroscape.flag

# Disable maintenance page
sudo rm -f /var/www/maintenance/fibroscape.flag
```

### Clearing the API Cache After Data Imports

`POST /fibroscape/api/cache/clear` is blocked externally (`403`) by internal Nginx. Clear it internally after re-importing database tables:

```bash
# Option A: internal request inside the api container
docker compose exec api python -c "import os, urllib.request; req = urllib.request.Request('http://127.0.0.1:8002/fibroscape/api/cache/clear', method='POST', headers={'X-Cache-Token': os.getenv('CACHE_CLEAR_TOKEN', '')}); print(urllib.request.urlopen(req).read().decode())"

# Option B: restart the API container
docker compose restart api
```

### PostgreSQL Notes

- **Always use `postgres:17.5-trixie` (glibc 2.41)** — never `postgres:17.5-bookworm` (glibc 2.36) or `postgres:alpine` (musl). The 184 GB `GeneEchelon` cluster was initialized with glibc `2.41` (`en_US.UTF-8` collation); matching glibc `2.41` avoids collation mismatch warnings and text B-tree index corruption.
- **PostgreSQL logs**: Persistent 7-day rolling logs (`postgresql-%a.log`, including slow queries >= 1000 ms) are written to `data/postgres-logs/` (`0755`).
- **Do not `chown` `backend/database/`** — the container runs as `PG_UID:PG_GID` to match existing host ownership.
- **Database indexes**: After fresh data loads, run `backend/sql/add_indexes.sql` against `GeneEchelon` so cold embedding/spatial queries use index scans.

## Local Development (Outside Docker)

Start PostgreSQL locally on port `5432`, then run the API (`:8002`) and frontend (`:3002`) in separate terminals:

```bash
# Backend (FastAPI on 127.0.0.1:8002)
cd backend
CORS_ORIGINS=http://localhost:3002 uv run uvicorn app.main:app --host 127.0.0.1 --port 8002 --reload

# Frontend (Nuxt 3 on 127.0.0.1:3002)
cd frontend
PORT=3002 NUXT_PUBLIC_API_BASE_URL=http://127.0.0.1:8002/fibroscape/api bun run dev
```

Open `http://localhost:3002/fibroscape/`.
