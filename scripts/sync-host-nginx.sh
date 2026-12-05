#!/usr/bin/env bash
set -euo pipefail

PORTAL="fibroscape"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

PORTALS_D_DIR="${1:-${PORTALS_D_DIR:-${PROJECT_ROOT}/../../nginx/portals.d}}"
MAINTENANCE_DIR="${2:-${MAINTENANCE_DIR:-${PROJECT_ROOT}/../../nginx/maintenance}}"

ENV_FILE="${PROJECT_ROOT}/.env"
SNIPPET_TEMPLATE="${PROJECT_ROOT}/docker/nginx/host-nginx-snippet.conf"
MAINTENANCE_SRC="${PROJECT_ROOT}/docker/nginx/maintenance.html"

if ! command -v envsubst >/dev/null 2>&1; then
    echo "ERROR: envsubst is required (install gettext-base / gettext)." >&2
    exit 1
fi

if [[ -f "${ENV_FILE}" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
    set +a
else
    echo "WARN: ${ENV_FILE} not found; using HTTP_PORT=${HTTP_PORT:-8002} default." >&2
fi

HTTP_PORT="${HTTP_PORT:-8002}"
if ! [[ "${HTTP_PORT}" =~ ^[0-9]+$ ]] || (( HTTP_PORT < 1 || HTTP_PORT > 65535 )); then
    echo "ERROR: Invalid HTTP_PORT='${HTTP_PORT}'." >&2
    exit 1
fi
export HTTP_PORT

[[ -f "${SNIPPET_TEMPLATE}" ]] || { echo "ERROR: Missing ${SNIPPET_TEMPLATE}" >&2; exit 1; }
[[ -f "${MAINTENANCE_SRC}" ]]  || { echo "ERROR: Missing ${MAINTENANCE_SRC}" >&2; exit 1; }

mkdir -p "${PORTALS_D_DIR}" "${MAINTENANCE_DIR}"

CONF_DEST="${PORTALS_D_DIR}/${PORTAL}.conf"
MAINT_DEST="${MAINTENANCE_DIR}/${PORTAL}.html"

# Always write regular files (never symlinks or hard links)
TMP_CONF="$(mktemp "${PORTALS_D_DIR}/.${PORTAL}.conf.XXXXXX")"
TMP_MAINT="$(mktemp "${MAINTENANCE_DIR}/.${PORTAL}.html.XXXXXX")"
trap 'rm -f "${TMP_CONF}" "${TMP_MAINT}"' EXIT

envsubst '${HTTP_PORT}' < "${SNIPPET_TEMPLATE}" > "${TMP_CONF}"
chmod 0644 "${TMP_CONF}"
rm -f "${CONF_DEST}"
mv "${TMP_CONF}" "${CONF_DEST}"

cp "${MAINTENANCE_SRC}" "${TMP_MAINT}"
chmod 0644 "${TMP_MAINT}"
rm -f "${MAINT_DEST}"
mv "${TMP_MAINT}" "${MAINT_DEST}"

echo "Synced ${PORTAL} outer-Nginx config:"
echo "  snippet     -> ${CONF_DEST} (proxy_pass http://127.0.0.1:${HTTP_PORT})"
echo "  maintenance -> ${MAINT_DEST}"
