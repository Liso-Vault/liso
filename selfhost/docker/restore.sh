#!/usr/bin/env bash
# Restore a Liso sync backup archive into the persistent /data volume.
# Usage:
#   ./selfhost/docker/restore.sh ./backups/liso-sync-backup-YYYYMMDDTHHMMSSZ.tar.gz

set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <backup-archive.tar.gz>" >&2
  exit 1
fi

ARCHIVE="$1"
if [ ! -f "${ARCHIVE}" ]; then
  echo "[restore] Archive not found: ${ARCHIVE}" >&2
  exit 1
fi

CONTAINER_NAME="${CONTAINER_NAME:-liso-sync}"
VOLUME_NAME="${VOLUME_NAME:-docker_liso_data}"

if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
  MOUNTED_VOL="$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Name}}{{end}}{{end}}' "${CONTAINER_NAME}")"
  if [ -n "${MOUNTED_VOL}" ]; then
    VOLUME_NAME="${MOUNTED_VOL}"
  fi
fi

if docker ps --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
  echo "[restore] Stopping ${CONTAINER_NAME}..."
  WAS_RUNNING=1
  docker stop "${CONTAINER_NAME}" >/dev/null
else
  WAS_RUNNING=0
fi

cleanup() {
  if [ "${WAS_RUNNING}" -eq 1 ]; then
    echo "[restore] Starting ${CONTAINER_NAME}..."
    docker start "${CONTAINER_NAME}" >/dev/null
  fi
}
trap cleanup EXIT

ARCHIVE_DIR="$(cd "$(dirname "${ARCHIVE}")" && pwd)"
ARCHIVE_FILE="$(basename "${ARCHIVE}")"

echo "[restore] Restoring ${ARCHIVE} into volume '${VOLUME_NAME}'..."
docker run --rm \
  -v "${VOLUME_NAME}:/data" \
  -v "${ARCHIVE_DIR}:/backup:ro" \
  alpine:3.21 \
  sh -c 'rm -rf /data/* /data/.[!.]* /data/..?* 2>/dev/null || true; tar -xzf "/backup/$1" -C /data && chown -R 10001:10001 /data' -- "${ARCHIVE_FILE}"

echo "[restore] Complete."
