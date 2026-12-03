#!/usr/bin/env bash
# Back up the persistent Liso sync SQLite / Durable Object state volume.
# Usage:
#   ./selfhost/docker/backup.sh [output_dir]
#   CONTAINER_NAME=liso-sync ./selfhost/docker/backup.sh ./backups

set -euo pipefail

CONTAINER_NAME="${CONTAINER_NAME:-liso-sync}"
VOLUME_NAME="${VOLUME_NAME:-docker_liso_data}"
OUT_DIR="${1:-./backups}"
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
ARCHIVE="${OUT_DIR}/liso-sync-backup-${TIMESTAMP}.tar.gz"

mkdir -p "${OUT_DIR}"

if docker ps --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
  echo "[backup] Stopping ${CONTAINER_NAME} briefly for a consistent SQLite snapshot..."
  WAS_RUNNING=1
  docker stop "${CONTAINER_NAME}" >/dev/null
else
  WAS_RUNNING=0
fi

cleanup() {
  if [ "${WAS_RUNNING}" -eq 1 ]; then
    echo "[backup] Restarting ${CONTAINER_NAME}..."
    docker start "${CONTAINER_NAME}" >/dev/null
  fi
}
trap cleanup EXIT

# Resolve the volume mounted at /data if the container exists.
if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
  MOUNTED_VOL="$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Name}}{{end}}{{end}}' "${CONTAINER_NAME}")"
  if [ -n "${MOUNTED_VOL}" ]; then
    VOLUME_NAME="${MOUNTED_VOL}"
  fi
fi

echo "[backup] Archiving volume '${VOLUME_NAME}' to ${ARCHIVE}..."
docker run --rm \
  -v "${VOLUME_NAME}:/data:ro" \
  -v "$(cd "${OUT_DIR}" && pwd):/backup" \
  alpine:3.21 \
  sh -c 'tar -czf "/backup/$1" -C /data .' -- "$(basename "${ARCHIVE}")"

echo "[backup] Complete: ${ARCHIVE}"
