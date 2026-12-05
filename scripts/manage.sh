#!/usr/bin/env bash
set -euo pipefail

# FibroScape container lifecycle helper.
# Auto-detects Docker, Podman, or podman-docker, enables podman.socket when
# needed, resolves PG_UID/PG_GID, and applies docker-compose.podman.yml
# automatically on rootless Podman.
#
# Usage:
#   ./scripts/manage.sh up [--build] [--force-recreate]
#   ./scripts/manage.sh down
#   ./scripts/manage.sh restart
#   ./scripts/manage.sh status
#   ./scripts/manage.sh logs [service]
#   ./scripts/manage.sh validate
#   ./scripts/manage.sh sync [PORTALS_D_DIR] [MAINTENANCE_DIR]
#   ./scripts/manage.sh check
#   ./scripts/manage.sh add-user <username> [password]
#   ./scripts/manage.sh del-user <username>
#   ./scripts/manage.sh list-users

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_BASE="$ROOT_DIR/docker-compose.yml"
COMPOSE_PODMAN="$ROOT_DIR/docker-compose.podman.yml"
ENV_FILE="$ROOT_DIR/.env"
ENV_EXAMPLE="$ROOT_DIR/.env.example"

RUNTIME=""
CONTAINER_CLI=""
IS_ROOTLESS_PODMAN=false
COMPOSE_CMD=()
COMPOSE_ARGS=()

read_env_var() {
  local key="$1"
  local file="$2"
  [[ -f "$file" ]] || return 0
  awk -F= -v k="$key" '
    $0 ~ "^[[:space:]]*" k "=" {
      sub("^[[:space:]]*" k "=", "", $0)
      gsub(/^[[:space:]]*"?|"?[[:space:]]*$/, "", $0)
      val = $0
    }
    END { print val }
  ' "$file"
}

detect_runtime() {
  local env_src="$ENV_FILE"
  [[ -f "$env_src" ]] || env_src="$ENV_EXAMPLE"
  local forced="${CONTAINER_RUNTIME:-$(read_env_var CONTAINER_RUNTIME "$env_src")}"

  if [[ "$forced" == "podman" ]]; then
    if ! command -v podman >/dev/null 2>&1; then
      echo "Error: CONTAINER_RUNTIME=podman set, but 'podman' was not found in PATH." >&2
      exit 1
    fi
    RUNTIME="podman"
    CONTAINER_CLI="podman"
  elif [[ "$forced" == "docker" ]]; then
    if ! command -v docker >/dev/null 2>&1; then
      echo "Error: CONTAINER_RUNTIME=docker set, but 'docker' was not found in PATH." >&2
      exit 1
    fi
    RUNTIME="docker"
    CONTAINER_CLI="docker"
  elif [[ "${DOCKER_HOST:-}" == *podman* ]] && command -v podman >/dev/null 2>&1; then
    RUNTIME="podman"
    CONTAINER_CLI="podman"
  elif command -v docker >/dev/null 2>&1; then
    if docker --version 2>&1 | grep -qi "podman"; then
      RUNTIME="podman"
      CONTAINER_CLI="$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)"
    elif command -v podman >/dev/null 2>&1 && [[ ! -S /var/run/docker.sock ]]; then
      RUNTIME="podman"
      CONTAINER_CLI="podman"
    elif docker info 2>&1 | grep -qi "podman"; then
      RUNTIME="podman"
      CONTAINER_CLI="$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)"
    else
      RUNTIME="docker"
      CONTAINER_CLI="docker"
    fi
  elif command -v podman >/dev/null 2>&1; then
    RUNTIME="podman"
    CONTAINER_CLI="podman"
  else
    echo "Error: neither 'docker' nor 'podman' was found in PATH." >&2
    exit 1
  fi

  if [[ "$RUNTIME" == "podman" && "$(id -u)" -ne 0 ]]; then
    IS_ROOTLESS_PODMAN=true
  else
    IS_ROOTLESS_PODMAN=false
  fi
}

ensure_podman_socket() {
  local sock
  if [[ "$IS_ROOTLESS_PODMAN" == true ]]; then
    sock="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/podman/podman.sock"
    if [[ ! -S "$sock" ]] && command -v systemctl >/dev/null 2>&1; then
      echo "Enabling rootless Podman socket (podman.socket)..."
      systemctl --user enable --now podman.socket >/dev/null 2>&1 || true
    fi
  else
    sock="/run/podman/podman.sock"
    if [[ ! -S "$sock" ]] && command -v systemctl >/dev/null 2>&1; then
      echo "Enabling system Podman socket (podman.socket)..."
      systemctl enable --now podman.socket >/dev/null 2>&1 || true
    fi
  fi

  if [[ ! -S "$sock" ]]; then
    echo "Error: Podman socket not found at $sock." >&2
    if [[ "$IS_ROOTLESS_PODMAN" == true ]]; then
      echo "Run: systemctl --user enable --now podman.socket" >&2
    else
      echo "Run: sudo systemctl enable --now podman.socket" >&2
    fi
    exit 1
  fi

  export DOCKER_HOST="unix://${sock}"
}

find_docker_compose_v2() {
  local candidate
  for candidate in \
    /usr/libexec/docker/cli-plugins/docker-compose \
    /usr/local/lib/docker/cli-plugins/docker-compose \
    /usr/lib/docker/cli-plugins/docker-compose \
    "$(command -v docker-compose 2>/dev/null || true)"; do
    [[ -n "$candidate" && -x "$candidate" ]] || continue
    if "$candidate" version 2>&1 | grep -qiE "Docker Compose version v?2\."; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

detect_compose() {
  if [[ "$RUNTIME" == "docker" ]]; then
    if docker compose version >/dev/null 2>&1; then
      COMPOSE_CMD=(docker compose)
      return 0
    fi
    local dc_v2
    if dc_v2="$(find_docker_compose_v2)"; then
      COMPOSE_CMD=("$dc_v2")
      return 0
    fi
    echo "Error: Docker Compose v2 is required." >&2
    exit 1
  fi

  local dc_v2
  if dc_v2="$(find_docker_compose_v2)"; then
    ensure_podman_socket
    COMPOSE_CMD=("$dc_v2")
    return 0
  fi

  if podman compose version 2>&1 | grep -qiE "Docker Compose version v?2\."; then
    ensure_podman_socket
    COMPOSE_CMD=(podman compose)
    return 0
  fi

  echo "Error: Docker Compose v2 is required when running on Podman." >&2
  echo "Install it with: sudo apt update && sudo apt install -y docker-compose-v2" >&2
  exit 1
}

init_compose_args() {
  local env_src="$ENV_FILE"
  [[ -f "$env_src" ]] || env_src="$ENV_EXAMPLE"

  COMPOSE_ARGS=(--env-file "$env_src" -f "$COMPOSE_BASE")
  if [[ "$IS_ROOTLESS_PODMAN" == true && -f "$COMPOSE_PODMAN" ]]; then
    COMPOSE_ARGS+=(-f "$COMPOSE_PODMAN")
  fi

  local uid gid
  uid="${PG_UID:-$(read_env_var PG_UID "$env_src")}"
  gid="${PG_GID:-$(read_env_var PG_GID "$env_src")}"
  if [[ -z "$uid" || "$uid" == "0" ]]; then
    uid="$(id -u)"
  fi
  if [[ -z "$gid" || "$gid" == "0" ]]; then
    gid="$(id -g)"
  fi
  export PG_UID="$uid"
  export PG_GID="$gid"
}

run_compose() {
  "${COMPOSE_CMD[@]}" "${COMPOSE_ARGS[@]}" "$@"
}

ensure_dirs() {
  mkdir -p "$ROOT_DIR/data/nginx-cache" "$ROOT_DIR/data/nginx-logs" "$ROOT_DIR/data/postgres-logs"
  chmod 755 "$ROOT_DIR/data" "$ROOT_DIR/data/nginx-cache" "$ROOT_DIR/data/nginx-logs" "$ROOT_DIR/data/postgres-logs" 2>/dev/null || true
}

cmd="${1:-help}"
shift || true

case "$cmd" in
  up)
    detect_runtime
    detect_compose
    init_compose_args
    ensure_dirs
    echo "Runtime: $RUNTIME (rootless_podman=$IS_ROOTLESS_PODMAN, PG_UID=$PG_UID, PG_GID=$PG_GID)"
    run_compose up -d "$@"
    ;;
  down)
    detect_runtime
    detect_compose
    init_compose_args
    run_compose down "$@"
    ;;
  restart)
    detect_runtime
    detect_compose
    init_compose_args
    ensure_dirs
    echo "Runtime: $RUNTIME (rootless_podman=$IS_ROOTLESS_PODMAN, PG_UID=$PG_UID, PG_GID=$PG_GID)"
    run_compose up -d --force-recreate "$@"
    ;;
  status)
    detect_runtime
    detect_compose
    init_compose_args
    echo "Runtime: $RUNTIME (rootless_podman=$IS_ROOTLESS_PODMAN)"
    run_compose ps -a
    ;;
  logs)
    detect_runtime
    detect_compose
    init_compose_args
    run_compose logs -f --tail 100 "$@"
    ;;
  validate)
    detect_runtime
    detect_compose
    init_compose_args
    run_compose config -q
    echo "Compose config valid (runtime=$RUNTIME, rootless_podman=$IS_ROOTLESS_PODMAN)."
    ;;
  sync)
    exec "$ROOT_DIR/scripts/sync-host-nginx.sh" "$@"
    ;;
  check)
    exec "$ROOT_DIR/scripts/check-production.sh" "$@"
    ;;
  add-user)
    user="${1:-}"
    pass="${2:-}"
    if [[ -z "$user" || ! "$user" =~ ^[a-zA-Z0-9._-]+$ ]]; then
      echo "Usage: ./scripts/manage.sh add-user <username> [password]" >&2
      exit 1
    fi
    if [[ -z "$pass" ]]; then
      read -r -s -p "Password for ${user}: " pass
      echo ""
      if [[ -z "$pass" ]]; then
        echo "Error: password cannot be empty." >&2
        exit 1
      fi
    fi
    HTPASSWD_FILE="$ROOT_DIR/data/.htpasswd"
    mkdir -p "$ROOT_DIR/data"
    touch "$HTPASSWD_FILE"
    chmod 0640 "$HTPASSWD_FILE"
    HASH="$(openssl passwd -6 -- "$pass")"
    TMP_FILE="$(mktemp "$ROOT_DIR/data/.htpasswd.XXXXXX")"
    grep -v "^${user}:" "$HTPASSWD_FILE" > "$TMP_FILE" || true
    printf '%s:%s\n' "$user" "$HASH" >> "$TMP_FILE"
    cp "$TMP_FILE" "$HTPASSWD_FILE"
    rm -f "$TMP_FILE"
    chmod 0640 "$HTPASSWD_FILE"
    echo "Updated user '${user}' in data/.htpasswd (takes effect immediately)."
    ;;
  del-user)
    user="${1:-}"
    HTPASSWD_FILE="$ROOT_DIR/data/.htpasswd"
    if [[ -z "$user" ]]; then
      echo "Usage: ./scripts/manage.sh del-user <username>" >&2
      exit 1
    fi
    if [[ ! -f "$HTPASSWD_FILE" ]]; then
      echo "Error: $HTPASSWD_FILE does not exist." >&2
      exit 1
    fi
    TMP_FILE="$(mktemp "$ROOT_DIR/data/.htpasswd.XXXXXX")"
    grep -v "^${user}:" "$HTPASSWD_FILE" > "$TMP_FILE" || true
    cp "$TMP_FILE" "$HTPASSWD_FILE"
    rm -f "$TMP_FILE"
    chmod 0640 "$HTPASSWD_FILE"
    echo "Removed user '${user}' from data/.htpasswd (takes effect immediately)."
    ;;
  list-users)
    HTPASSWD_FILE="$ROOT_DIR/data/.htpasswd"
    if [[ -f "$HTPASSWD_FILE" ]]; then
      cut -d: -f1 "$HTPASSWD_FILE"
    else
      echo "(no data/.htpasswd file)"
    fi
    ;;
  help|-h|--help)
    sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    ;;
  *)
    echo "Unknown command: $cmd" >&2
    echo "Run: ./scripts/manage.sh help" >&2
    exit 1
    ;;
esac
