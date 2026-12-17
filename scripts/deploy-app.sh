#!/usr/bin/env bash
#
# Installed on the instance as /usr/local/bin/deploy-app by user data.
# Replaces the running container with a given image tag and rolls back if the
# new one does not come up healthy.

set -euo pipefail

# shellcheck disable=SC1091
. /etc/app.env

: "${AWS_REGION:?not set in /etc/app.env}"
: "${ECR_REPO_URL:?not set in /etc/app.env}"
: "${APP_ENV:?not set in /etc/app.env}"
: "${LOG_GROUP:?not set in /etc/app.env}"
LOG_LEVEL="${LOG_LEVEL:-info}"

readonly CONTAINER=app
readonly STATE_DIR=/var/lib/app
readonly CURRENT_FILE="$STATE_DIR/current"
readonly PREVIOUS_FILE="$STATE_DIR/previous"
readonly HEALTH_TIMEOUT=30

usage() {
  cat <<'EOF'
usage: deploy-app <image-tag>
       deploy-app --rollback

Pulls the image before touching the running container, swaps it, then waits for
/health. A deploy that does not come up healthy rolls back to the previous tag.
EOF
}

log() {
  printf '%s deploy-app: %s\n' "$(date -Iseconds)" "$*"
}

die() {
  log "$*" >&2
  exit 1
}

ecr_login() {
  aws ecr get-login-password --region "$AWS_REGION" |
    docker login --username AWS --password-stdin "${ECR_REPO_URL%%/*}" >/dev/null
}

# Pulling first means a bad tag or a registry outage fails here, while the
# current container is still serving.
pull_image() {
  log "pulling $ECR_REPO_URL:$1"
  docker pull --quiet "$ECR_REPO_URL:$1" >/dev/null
}

start_container() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker run -d \
    --name "$CONTAINER" \
    --restart unless-stopped \
    --publish 80:8080 \
    --read-only \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    --memory 256m \
    --env APP_ENV="$APP_ENV" \
    --env LOG_LEVEL="$LOG_LEVEL" \
    --env PORT=8080 \
    --log-driver awslogs \
    --log-opt awslogs-region="$AWS_REGION" \
    --log-opt awslogs-group="$LOG_GROUP" \
    --log-opt awslogs-stream="$APP_ENV" \
    "$ECR_REPO_URL:$1" >/dev/null
}

wait_healthy() {
  local deadline=$((SECONDS + HEALTH_TIMEOUT))
  while ((SECONDS < deadline)); do
    if curl -fsS --max-time 2 -o /dev/null http://127.0.0.1/health; then
      return 0
    fi
    sleep 2
  done
  return 1
}

read_state() {
  if [ -f "$1" ]; then
    cat "$1"
  fi
}

deploy() {
  local tag="$1" previous
  previous="$(read_state "$CURRENT_FILE")"

  ecr_login
  pull_image "$tag"
  start_container "$tag"

  if wait_healthy; then
    if [ -n "$previous" ]; then
      printf '%s\n' "$previous" >"$PREVIOUS_FILE"
    fi
    printf '%s\n' "$tag" >"$CURRENT_FILE"
    log "deployed $tag"
    return 0
  fi

  log "$tag did not pass /health within ${HEALTH_TIMEOUT}s" >&2

  if [ -z "$previous" ]; then
    die "nothing to roll back to, the service is down"
  fi

  log "rolling back to $previous" >&2
  start_container "$previous"
  if wait_healthy; then
    printf '%s\n' "$previous" >"$CURRENT_FILE"
    die "deploy of $tag failed, rolled back to $previous"
  fi
  die "deploy of $tag failed and the rollback to $previous also failed"
}

rollback() {
  local tag
  tag="$(read_state "$PREVIOUS_FILE")"
  [ -n "$tag" ] || die "no previous tag recorded in $PREVIOUS_FILE"

  ecr_login
  pull_image "$tag"
  start_container "$tag"

  if wait_healthy; then
    printf '%s\n' "$tag" >"$CURRENT_FILE"
    log "rolled back to $tag"
    return 0
  fi
  die "rollback to $tag did not pass /health"
}

mkdir -p "$STATE_DIR"

case "${1:-}" in
  --rollback)
    rollback
    ;;
  -h | --help)
    usage
    ;;
  "" | -*)
    usage >&2
    exit 1
    ;;
  *)
    deploy "$1"
    ;;
esac
