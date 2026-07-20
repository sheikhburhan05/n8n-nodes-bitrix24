#!/usr/bin/env bash
#
# Build n8n-nodes-bitrix24 and deploy into a running n8n Docker container.
#
# Usage (from repo root):
#   ./scripts/deploy-docker.sh
#   npm run deploy:docker
#
# Optional flags:
#   --no-install   Skip npm install
#   --no-restart   Do not restart the n8n container after deploy
#   --install-deps Run npm install --omit=dev inside the container (after package.json changes)
#
# Configuration (first match wins):
#   1. Environment variables
#   2. .n8n-deploy.env in the repo root
#
# See .n8n-deploy.env.example for all options.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SKIP_NPM_INSTALL=false
SKIP_RESTART=false
INSTALL_CONTAINER_DEPS=false

for arg in "$@"; do
  case "${arg}" in
    --no-install) SKIP_NPM_INSTALL=true ;;
    --no-restart) SKIP_RESTART=true ;;
    --install-deps) INSTALL_CONTAINER_DEPS=true ;;
    -h | --help)
      sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown argument: ${arg}" >&2
      exit 1
      ;;
  esac
done

if [[ -f "${REPO_ROOT}/.n8n-deploy.env" ]]; then
  # shellcheck disable=SC1091
  set -a
  source "${REPO_ROOT}/.n8n-deploy.env"
  set +a
fi

N8N_CONTAINER="${N8N_CONTAINER:-}"
N8N_PACKAGE_PATH="${N8N_PACKAGE_PATH:-/home/node/.n8n/nodes/node_modules/@tuanltntu/n8n-nodes-bitrix24}"
N8N_RESTART="${N8N_RESTART:-true}"

detect_n8n_container() {
  local name
  name="$(docker ps --format '{{.Names}}' --filter 'ancestor=n8nio/n8n' 2>/dev/null | head -1 || true)"
  if [[ -n "${name}" ]]; then
    echo "${name}"
    return
  fi
  name="$(docker ps --format '{{.Names}}' --filter 'ancestor=n8nio/n8n:latest' 2>/dev/null | head -1 || true)"
  if [[ -n "${name}" ]]; then
    echo "${name}"
    return
  fi
  docker ps --format '{{.Names}}' 2>/dev/null | grep -E '^n8n$|n8n' | head -1 || true
}

if [[ -z "${N8N_CONTAINER}" ]]; then
  N8N_CONTAINER="$(detect_n8n_container)"
fi

if [[ -z "${N8N_CONTAINER}" ]]; then
  echo "Error: No running n8n container found. Set N8N_CONTAINER in .n8n-deploy.env" >&2
  exit 1
fi

if ! docker inspect "${N8N_CONTAINER}" >/dev/null 2>&1; then
  echo "Error: Container '${N8N_CONTAINER}' does not exist or is not reachable." >&2
  exit 1
fi

container_state="$(docker inspect -f '{{.State.Running}}' "${N8N_CONTAINER}")"
if [[ "${container_state}" != "true" ]]; then
  echo "Error: Container '${N8N_CONTAINER}' is not running." >&2
  exit 1
fi

echo "==> Building @tuanltntu/n8n-nodes-bitrix24"
cd "${REPO_ROOT}"

if [[ "${SKIP_NPM_INSTALL}" == "false" ]]; then
  npm install
fi

npm run build

if [[ ! -d "${REPO_ROOT}/dist" ]]; then
  echo "Error: dist/ was not created. Build failed?" >&2
  exit 1
fi

deploy_via_host_volume() {
  local host_root="${1}"
  local package_dir="${host_root}/nodes/node_modules/@tuanltntu/n8n-nodes-bitrix24"

  if [[ -n "${N8N_PACKAGE_PATH##*/}" && "${N8N_PACKAGE_PATH}" != *"@tuanltntu/n8n-nodes-bitrix24" ]]; then
    package_dir="${host_root}/${N8N_PACKAGE_PATH#*/home/node/.n8n/}"
  fi

  mkdir -p "${package_dir}/dist"
  rm -rf "${package_dir}/dist"
  mkdir -p "${package_dir}/dist"
  cp -R "${REPO_ROOT}/dist/." "${package_dir}/dist/"
  cp "${REPO_ROOT}/package.json" "${package_dir}/package.json"
  if [[ -f "${REPO_ROOT}/README.md" ]]; then
    cp "${REPO_ROOT}/README.md" "${package_dir}/README.md"
  fi

  echo "    Copied build to host volume: ${package_dir}"
}

docker_exec_root() {
  # n8n image runs as user "node"; docker cp writes root-owned files.
  # Use root for cleanup/copy fixup so deploy does not fail with "Permission denied".
  docker exec -u 0 "${N8N_CONTAINER}" "$@"
}

deploy_via_docker_cp() {
  echo "==> Deploying to container '${N8N_CONTAINER}' at ${N8N_PACKAGE_PATH}"

  docker_exec_root mkdir -p "${N8N_PACKAGE_PATH}"
  docker_exec_root rm -rf "${N8N_PACKAGE_PATH}/dist"
  docker_exec_root mkdir -p "${N8N_PACKAGE_PATH}/dist"

  docker cp "${REPO_ROOT}/dist/." "${N8N_CONTAINER}:${N8N_PACKAGE_PATH}/dist/"
  docker cp "${REPO_ROOT}/package.json" "${N8N_CONTAINER}:${N8N_PACKAGE_PATH}/package.json"

  local chown_paths=("${N8N_PACKAGE_PATH}/dist" "${N8N_PACKAGE_PATH}/package.json")
  if [[ -f "${REPO_ROOT}/README.md" ]]; then
    docker cp "${REPO_ROOT}/README.md" "${N8N_CONTAINER}:${N8N_PACKAGE_PATH}/README.md" 2>/dev/null || true
    chown_paths+=("${N8N_PACKAGE_PATH}/README.md")
  fi

  # n8n process runs as node; ensure it can read the deployed package.
  docker_exec_root chown -R node:node "${chown_paths[@]}"

  if [[ "${INSTALL_CONTAINER_DEPS}" == "true" ]]; then
    echo "==> Installing production dependencies inside container"
    docker exec -u node -w "${N8N_PACKAGE_PATH}" "${N8N_CONTAINER}" \
      npm install --omit=dev --no-audit --no-fund
  fi
}

if [[ -n "${N8N_HOST_DATA_DIR:-}" ]]; then
  if [[ ! -d "${N8N_HOST_DATA_DIR}" ]]; then
    echo "Error: N8N_HOST_DATA_DIR is not a directory: ${N8N_HOST_DATA_DIR}" >&2
    exit 1
  fi
  echo "==> Deploying via host volume (${N8N_HOST_DATA_DIR})"
  deploy_via_host_volume "${N8N_HOST_DATA_DIR}"
else
  deploy_via_docker_cp
fi

should_restart="${N8N_RESTART}"
if [[ "${SKIP_RESTART}" == "true" ]]; then
  should_restart="false"
fi

if [[ "${should_restart}" == "true" ]]; then
  echo "==> Restarting '${N8N_CONTAINER}' so n8n reloads community nodes"
  docker restart "${N8N_CONTAINER}" >/dev/null
  echo "    Container restarted. Wait a few seconds, then refresh the n8n UI."
else
  echo "==> Deploy complete (container not restarted)."
  echo "    Restart n8n manually if the node does not appear updated."
fi

echo "==> Done"
