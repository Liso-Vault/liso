# syntax=docker/dockerfile:1.7
# Multi-stage Node 24 / workerd container for the Liso zero-knowledge sync server.
# Build from the repository root:
#   docker build -f selfhost/docker/Dockerfile -t liso-sync:latest .

FROM node:24-bookworm-slim AS builder

ENV PNPM_HOME="/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
RUN corepack enable

WORKDIR /app

# Write a focused workspace manifest containing only the open packages needed for server/sync,
# so builds succeed from any checkout layout without requiring sibling workspace packages.
RUN printf 'packages:\n  - "packages/contracts"\n  - "server/sync"\n' > pnpm-workspace.yaml

COPY package.json tsconfig.base.json ./
COPY packages/contracts/package.json packages/contracts/tsconfig.json ./packages/contracts/
COPY server/sync/package.json server/sync/tsconfig.json server/sync/wrangler.jsonc ./server/sync/

RUN pnpm install --no-frozen-lockfile --filter @liso/sync-server...

# Copy only source and migration files (never copy host node_modules, .wrangler, or .dev.vars).
COPY packages/contracts/src ./packages/contracts/src
COPY server/sync/src ./server/sync/src
COPY server/sync/migrations ./server/sync/migrations

FROM node:24-bookworm-slim AS runtime

ENV NODE_ENV=production
ENV PNPM_HOME="/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
ENV LISO_DATA_DIR=/data
ENV LISO_PORT=8787
ENV TMPDIR=/tmp/wrangler

RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates curl sqlite3 tini \
  && rm -rf /var/lib/apt/lists/* \
  && corepack enable \
  && groupadd --system --gid 10001 liso \
  && useradd --system --uid 10001 --gid 10001 --create-home --shell /usr/sbin/nologin liso \
  && mkdir -p /data /tmp/wrangler /app/server/sync/.wrangler/tmp \
  && chown -R liso:liso /data /tmp/wrangler /app

WORKDIR /app

COPY --from=builder --chown=liso:liso /app/node_modules ./node_modules
COPY --from=builder --chown=liso:liso /app/package.json ./package.json
COPY --from=builder --chown=liso:liso /app/pnpm-workspace.yaml ./pnpm-workspace.yaml
COPY --from=builder --chown=liso:liso /app/tsconfig.base.json ./tsconfig.base.json
COPY --from=builder --chown=liso:liso /app/packages/contracts ./packages/contracts
COPY --from=builder --chown=liso:liso /app/server/sync ./server/sync

RUN mkdir -p /app/server/sync/.wrangler/tmp \
  && chown -R liso:liso /app/server/sync/.wrangler

# Entrypoint applies D1 migrations to the persistent /data volume, then launches workerd.
RUN cat <<'EOF' > /usr/local/bin/liso-sync-entrypoint.sh
#!/usr/bin/env sh
set -eu

DATA_DIR="${LISO_DATA_DIR:-/data}"
PORT="${LISO_PORT:-8787}"
export HOME="/tmp/wrangler"
export XDG_CONFIG_HOME="/tmp/wrangler"
export TMPDIR="/tmp/wrangler"
export WRANGLER_SEND_METRICS="false"
export WRANGLER_WRITE_LOGS="false"

mkdir -p "${DATA_DIR}" "${HOME}" "/app/server/sync/.wrangler/tmp"

# Write runtime bindings from environment variables into an ephemeral vars file.
# Values are double-quoted with \ and " escaped so characters like # are not treated as comments.
VARS_FILE="/tmp/wrangler/runtime.vars"
: > "${VARS_FILE}"
chmod 600 "${VARS_FILE}"

write_var() {
  name="$1"
  eval "val=\${${name}:-}"
  if [ -z "${val}" ]; then
    return 0
  fi
  case "${val}" in
    *"$(printf '\n')"*|*"$(printf '\r')"*)
      echo "[liso-sync] Refusing multiline value for ${name}" >&2
      exit 1
      ;;
  esac
  escaped="$(printf '%s' "${val}" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  printf '%s="%s"\n' "${name}" "${escaped}" >> "${VARS_FILE}"
}

for var in TOKEN_SECRET SETUP_CODE REGISTRATION_MODE MIN_CLIENT_VERSION CORS_ORIGINS RATE_LIMITS STALE_UPLOAD_SECONDS PUSH_RELAY_URL PUSH_RELAY_KEY PUSH_RELAY_PROVIDERS; do
  write_var "${var}"
done

cd /app/server/sync

echo "[liso-sync] Applying D1 migrations to ${DATA_DIR}..."
./node_modules/.bin/wrangler d1 migrations apply DB --local --persist-to "${DATA_DIR}" --force

echo "[liso-sync] Starting workerd on 0.0.0.0:${PORT}..."
exec ./node_modules/.bin/wrangler dev \
  --local \
  --ip 0.0.0.0 \
  --port "${PORT}" \
  --persist-to "${DATA_DIR}" \
  --env-file "${VARS_FILE}" \
  --show-interactive-dev-session=false
EOF
RUN chmod +x /usr/local/bin/liso-sync-entrypoint.sh

USER liso

VOLUME ["/data"]
EXPOSE 8787

# Probe /v1/meta (or /health when fronted by a proxy).
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD curl -fsS "http://127.0.0.1:${LISO_PORT}/v1/meta" > /dev/null || curl -fsS "http://127.0.0.1:${LISO_PORT}/health" > /dev/null || exit 1

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/liso-sync-entrypoint.sh"]
