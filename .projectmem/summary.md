# projectmem - fibroscape

_Last updated: 2026-12-03_

## Project purpose
Replace this placeholder with a concise description of what this project does, who it serves, and the main technologies or runtime assumptions.

## Recent issues
- No issues logged yet.

## Decisions
- Serve FibroScape natively under /fibroscape/ behind Anubis PoW (127.0.0.1:${HTTP_PORT:-8002}:8923, BASE_PREFIX=/fibroscape, STRIP_BASE_PREFIX=false) -> Internal Nginx (nginx:1.30-alpine) -> FastAPI API (:8002) and Nuxt 3 SSR frontend (:3002) on isolated fibroscape-network.
- Run PostgreSQL 17.5 in Docker using glibc-based postgres:17.5-bookworm (NOT alpine/musl) mounted as PG_UID:PG_GID (1000:1000) over the 184 GB en_US.UTF-8 GeneEchelon cluster in ./backend/database, with read-only ./docker/postgres/pg_hba.conf and CLI -c overrides for shared_buffers/work_mem.
- Keep backend/ (umap_plotter_backend) and frontend/ (umap_plotter) as independent nested Git repos while managing portal Docker, Nginx, scripts, AGENTS.md, CLAUDE.md, and .projectmem/ at portals/fibroscape/.
- Use relative /fibroscape/api default via Nuxt runtimeConfig.public.API_BASE_URL in frontend/api/geneAPI.js so browser requests stay same-origin through Anubis and outer Nginx without hardcoded LAN IPs.
- Restructured backend/ into a modular FastAPI app/ package (config.py with pydantic-settings, logging_config.py with RequestTimingMiddleware, cache.py with per-key single-flight locking, db/ with SQLAlchemy 2.0 DeclarativeBase models & session, schemas.py, dependencies.py, pure services/...
- Removed backend/requirements.docker.txt and 10 unused legacy dependencies from backend/pyproject.toml; regenerated uv.lock and switched backend/Dockerfile to install frozen runtime dependencies with ghcr.io/astral-sh/uv:0.6.14 (uv sync --frozen --no-dev --no-install-project).
- Switched postgres service image from postgres:17.5-bookworm (glibc 2.36) to postgres:17.5-trixie (glibc 2.41) to match GeneEchelon datcollversion 2.41 without needing a 64 GB REINDEX, and enabled 7-day rolling PostgreSQL logs in data/postgres-logs/ (0755, mounted at /var/log/postgresql...
- Configured internal nginx (fibroscape-nginx) to run rootless as PG_UID:PG_GID (1000:1000) on port 8080 with custom docker/nginx/nginx.conf (pid /tmp/nginx.pid, zero cap_add, cap_drop ALL) and updated anubis TARGET to http://nginx:8080 so all data/nginx-cache and data/nginx-logs files are owned...
- Hardened FibroScape stack: (1) provisioned read-only PostgreSQL role fibroscape_ro with scram-sha-256 auth in pg_hba.conf and default_transaction_read_only=on + 30s statement_timeout; (2) isolated embedding_cache from general cache churn, added 30s negative-cache TTL for unknown genes, escaped...

## Notes
- CRITICAL: backend/database is a 184 GB PostgreSQL 17.5 glibc en_US.UTF-8 cluster. Never switch to postgres:alpine (musl collation mismatch risks index corruption), never run chown -R on backend/database, and never include backend/database in Docker build context (.dockerignore excludes it).
- Stale backend/database/postmaster.pid from an earlier host path (/home/animesh/Desktop/Development_Work/fibrostuffs/Optimized/backend/database) must be removed (after confirming no host postgres is running) before starting the Docker postgres container.
- Spatial H&E images (s1.webp..s12.webp, 70 MB) live in backend/spatial_images/ and are served by internal Nginx at /fibroscape/media/s*.webp from a :ro mount, while /fibroscape/media/tutorial_poster.jpg is served by Nuxt from frontend/public/media/.
- POST /fibroscape/api/cache/clear is blocked externally (HTTP 403) in docker/nginx/default.conf and optionally guarded by X-Cache-Token (CACHE_CLEAR_TOKEN). Clear cache after data imports via docker compose exec api or container restart.
- backend/pyproject.toml still lists legacy/unused packages (django, agno, ollama, fireducks); backend/Dockerfile uses backend/requirements.docker.txt with only the 7 pinned runtime packages from uv.lock.
- Removed database*/ from backend/.dockerignore (kept database/): Docker strips trailing slashes in .dockerignore pattern matching, so database*/ was excluding database.py from the build context.
- Added 'unsafe-eval' to CSP script-src in docker/nginx/default.conf: echarts-gl (claygl) uses new Function() for WebGL framebuffer expr(...) sizing inside ViewGL; without it, ScatterGLView.init() threw 'Error: Invalid expression.' and left InsideZoomView unrendered, causing cascading...

## Key files
- `docker/nginx/default.conf`
- `backend/requirements.docker.txt`
- `uv.lock`
- `backend/pyproject.toml`
- `./docker/postgres/pg_hba.conf`
- `AGENTS.md`
- `CLAUDE.md`
- `frontend/api/geneAPI.js`
- `backend/database/postmaster.pid`
- `/fibroscape/media/tutorial_poster.jpg`
- `database.py`
- `backend/.dockerignore`
- `cache.py`
- `dependencies.py`
- `schemas.py`
- `logging_config.py`
- `config.py`
- `docker/nginx/nginx.conf`
- `/tmp/nginx.pid`
- `pg_hba.conf`

## Open questions
- None logged yet.
