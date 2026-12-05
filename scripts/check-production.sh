#!/usr/bin/env bash
set -euo pipefail

PORTAL="fibroscape"
ROUTE="/fibroscape"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_ROOT}"

FAILURES=0
WARNINGS=0

pass() { echo "[PASS] $*"; }
warn() { echo "[WARN] $*"; WARNINGS=$((WARNINGS + 1)); }
fail() { echo "[FAIL] $*"; FAILURES=$((FAILURES + 1)); }

echo "=== FibroScape Production Readiness Check ==="

# 1. Environment file checks
ENV_FILE="${PROJECT_ROOT}/.env"
if [[ -f "${ENV_FILE}" ]]; then
    pass ".env file exists"
    set -a
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
    set +a

    if grep -qE 'CHANGE_ME|REPLACE_ME|example' "${ENV_FILE}"; then
        fail ".env still contains placeholder values (CHANGE_ME / REPLACE_ME / example)"
    else
        pass ".env has no placeholder values"
    fi

    if [[ "${ANUBIS_COOKIE_SECURE:-}" == "true" ]]; then
        pass "ANUBIS_COOKIE_SECURE=true"
    else
        fail "ANUBIS_COOKIE_SECURE must be 'true' in production (got '${ANUBIS_COOKIE_SECURE:-unset}')"
    fi

    if [[ "${ANUBIS_COOKIE_PARTITIONED:-}" == "true" ]]; then
        pass "ANUBIS_COOKIE_PARTITIONED=true"
    else
        fail "ANUBIS_COOKIE_PARTITIONED must be 'true' in production (got '${ANUBIS_COOKIE_PARTITIONED:-unset}')"
    fi

    if [[ "${ANUBIS_ED25519_PRIVATE_KEY_HEX:-}" =~ ^[0-9a-fA-F]{64}$ ]]; then
        pass "ANUBIS_ED25519_PRIVATE_KEY_HEX is a valid 64-hex-char key"
    else
        fail "ANUBIS_ED25519_PRIVATE_KEY_HEX must be 64 hex chars (generate with: openssl rand -hex 32)"
    fi
else
    fail ".env file is missing (copy .env.example to .env and configure secrets)"
fi

HTTP_PORT="${HTTP_PORT:-8002}"
echo "[INFO] Active HTTP_PORT=${HTTP_PORT} — sync outer Nginx after any port change:"
echo "       ./scripts/sync-host-nginx.sh  (or 'pixi run infra-sync-portals' from NIBMG_RESEARCH_PORTALS)"

# 2. Data directory permissions (must be 0755, never 777)
for dir in data data/nginx-cache data/nginx-logs data/postgres-logs; do
    if [[ -d "${PROJECT_ROOT}/${dir}" ]]; then
        PERM="$(stat -c '%a' "${PROJECT_ROOT}/${dir}")"
        if [[ "${PERM}" == "777" ]]; then
            fail "${dir} has insecure 777 permissions (run: chmod 0755 ${dir})"
        elif [[ "${PERM}" == "755" ]]; then
            pass "${dir} permissions are 0755"
        else
            warn "${dir} permissions are ${PERM} (expected 755)"
        fi
    else
        fail "${dir} directory is missing (run: mkdir -p ${dir} && chmod 0755 ${dir})"
    fi
done

# 3. PostgreSQL cluster check (184 GB PG 17.5 glibc cluster)
PGDATA_PATH="${PGDATA_HOST_PATH:-./backend/database}"
if [[ -f "${PGDATA_PATH}/PG_VERSION" ]]; then
    PG_VER="$(tr -d '[:space:]' < "${PGDATA_PATH}/PG_VERSION")"
    pass "PostgreSQL data directory found (${PGDATA_PATH}, PG_VERSION=${PG_VER})"
    if [[ -f "${PGDATA_PATH}/postmaster.pid" ]]; then
        PID_PATH="$(sed -n '2p' "${PGDATA_PATH}/postmaster.pid" 2>/dev/null || true)"
        if [[ "${PID_PATH}" != "/var/lib/postgresql/data" ]]; then
            warn "Stale postmaster.pid detected in ${PGDATA_PATH} (points to '${PID_PATH}'); verify no host postgres is running and remove before starting Docker Postgres"
        fi
    fi
else
    fail "PostgreSQL data directory missing or uninitialized at ${PGDATA_PATH}"
fi

# 4. Spatial images check
if [[ -f "${PROJECT_ROOT}/backend/spatial_images/s1.webp" ]]; then
    pass "Spatial H&E images present in backend/spatial_images/"
else
    fail "backend/spatial_images/s1.webp missing"
fi

# 5. Container Compose validation (supports Docker Engine and rootless Podman)
COMPOSE_CMD=()
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD=(docker compose)
elif command -v podman >/dev/null 2>&1 && podman compose version >/dev/null 2>&1; then
    COMPOSE_CMD=(podman compose)
fi

IS_ROOTLESS_PODMAN=false
if [[ "$(id -u)" -ne 0 ]]; then
    if [[ "${DOCKER_HOST:-}" == *podman* ]] \
        || (command -v docker >/dev/null 2>&1 && docker info 2>&1 | grep -qi "podman") \
        || (command -v podman >/dev/null 2>&1 && [[ ! -S /var/run/docker.sock ]]); then
        IS_ROOTLESS_PODMAN=true
    fi
fi

if [[ "${#COMPOSE_CMD[@]}" -gt 0 ]]; then
    COMPOSE_ENV_ARGS=(-f "${PROJECT_ROOT}/docker-compose.yml")
    if [[ "${IS_ROOTLESS_PODMAN}" == true && -f "${PROJECT_ROOT}/docker-compose.podman.yml" ]]; then
        COMPOSE_ENV_ARGS+=(-f "${PROJECT_ROOT}/docker-compose.podman.yml")
    fi
    if [[ ! -f "${ENV_FILE}" ]]; then
        COMPOSE_ENV_ARGS=(--env-file "${PROJECT_ROOT}/.env.example" "${COMPOSE_ENV_ARGS[@]}")
    fi
    if "${COMPOSE_CMD[@]}" "${COMPOSE_ENV_ARGS[@]}" config -q >/dev/null 2>&1; then
        pass "compose config valid (rootless_podman=${IS_ROOTLESS_PODMAN})"
    else
        fail "compose config failed"
    fi

    # 6. Running container state & health probe
    RUNNING_CONTAINERS="$("${COMPOSE_CMD[@]}" "${COMPOSE_ENV_ARGS[@]}" ps --status running --services 2>/dev/null || true)"
    if [[ -n "${RUNNING_CONTAINERS}" ]]; then
        for svc in postgres api frontend nginx anubis; do
            if grep -qx "${svc}" <<< "${RUNNING_CONTAINERS}"; then
                pass "container '${svc}' is running"
            else
                fail "container '${svc}' is NOT running"
            fi
        done

        HEALTH_URL="http://127.0.0.1:${HTTP_PORT}${ROUTE}/api/health"
        if command -v curl >/dev/null 2>&1; then
            HEALTH_BODY="$(curl -sS -w '\n%{http_code}' --max-time 5 -H 'X-Real-IP: 127.0.0.1' "${HEALTH_URL}" 2>/dev/null || printf '\n000')"
            HTTP_CODE="$(tail -n1 <<< "${HEALTH_BODY}")"
            if [[ "${HTTP_CODE}" == "200" ]] && grep -q '"status":"ok"' <<< "${HEALTH_BODY}"; then
                pass "Health probe ${HEALTH_URL} returned HTTP 200 with status=ok"
            elif [[ "${HTTP_CODE}" == "200" ]]; then
                warn "Health probe ${HEALTH_URL} returned HTTP 200 (possibly Anubis PoW challenge); checking internal nginx -> api health"
                if "${COMPOSE_CMD[@]}" "${COMPOSE_ENV_ARGS[@]}" exec -T nginx wget -qO- "http://127.0.0.1:8080${ROUTE}/api/health" 2>/dev/null | grep -q '"status":"ok"'; then
                    pass "Internal nginx -> api health returned status=ok"
                else
                    fail "Internal nginx -> api health failed"
                fi
            else
                fail "Health probe ${HEALTH_URL} returned HTTP ${HTTP_CODE}"
            fi
        else
            warn "curl not installed; skipped HTTP health probe"
        fi
    else
        fail "Stack is not running (start with: ./scripts/manage.sh up --build)"
    fi
else
    fail "Neither 'docker compose' nor 'podman compose' found"
fi

echo "=== Summary: ${FAILURES} failure(s), ${WARNINGS} warning(s) ==="
exit $(( FAILURES > 0 ? 1 : 0 ))
