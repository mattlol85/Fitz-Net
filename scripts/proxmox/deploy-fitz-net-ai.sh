#!/usr/bin/env bash
# Deploys the fitz-net-ai gateway (ai.fitznet.org, Fitz-Net#99).
#
# Usage: deploy-fitz-net-ai.sh [tag]     # tag defaults to latest, e.g. sha-1a2b3c4
#
# Recreating the container interrupts active streaming generations, so this
# prints the current active worker job count from the private management port
# before restarting and waits for /actuator/health to report healthy.
set -euo pipefail

SERVICE="fitz-net-ai"
IMAGE="mattlol85/fitz-net-ai"
COMPOSE_DIR="/opt/fitznet"
MGMT_PORT="8081"
TAG="${1:-latest}"

if ! grep -Eq '^FITZ_AI_SERVICE_TOKEN=.+' "${COMPOSE_DIR}/.env" 2>/dev/null; then
  echo "ERROR: FITZ_AI_SERVICE_TOKEN must be set (non-empty) in ${COMPOSE_DIR}/.env before deploying ${SERVICE}." >&2
  exit 1
fi

echo "Deploying ${SERVICE} with tag: ${TAG}"

docker pull "${IMAGE}:${TAG}"

if [ "${TAG}" != "latest" ]; then
  docker tag "${IMAGE}:${TAG}" "${IMAGE}:latest"
fi

# Best effort: management port 8081 is only reachable on private networks.
if docker ps --format '{{.Names}}' | grep -qx "${SERVICE}"; then
  active="$(docker exec "${SERVICE}" curl -fsS "http://127.0.0.1:${MGMT_PORT}/actuator/prometheus" 2>/dev/null \
    | awk '/^fitz_ai_worker_active_jobs[ {]/ { print $NF; exit }' || true)"
  echo "Active worker jobs before restart: ${active:-unknown}"
fi

cd "${COMPOSE_DIR}"
docker compose --profile ai up -d --no-deps "${SERVICE}"

# HEALTHCHECK probes :8081/actuator/health every 30s; wait up to 90s.
status="starting"
for _ in $(seq 1 45); do
  status="$(docker inspect --format '{{.State.Health.Status}}' "${SERVICE}" 2>/dev/null || echo missing)"
  if [ "${status}" = "healthy" ]; then
    break
  fi
  sleep 2
done

if [ "${status}" != "healthy" ]; then
  echo "ERROR: ${SERVICE} is ${status} after 90s. Last logs:" >&2
  docker logs --tail 50 "${SERVICE}" >&2 || true
  exit 1
fi

docker image prune -f

echo "Deploy of ${SERVICE} complete (tag: ${TAG})"
