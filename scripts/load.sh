#!/usr/bin/env bash
#
# Generates traffic so the dashboards have something to show. Mixes real routes
# with paths nothing serves, which is what puts the "other" bucket on the
# requests-by-route panel.

set -euo pipefail

url="http://127.0.0.1:8080"
duration=60
rate=5

usage() {
  cat <<'EOF'
usage: load.sh [--url URL] [--duration SECONDS] [--rate PER_SECOND]

  --url       base URL of the app (default http://127.0.0.1:8080)
  --duration  how long to run, in seconds (default 60)
  --rate      requests per second, approximate (default 5)

Run the app with ERROR_RATE=0.2 to produce an error spike.
EOF
}

is_positive_int() {
  case "$1" in
    '' | *[!0-9]*) return 1 ;;
    *) [ "$1" -gt 0 ] ;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --url)
      url="${2:-}"
      shift 2
      ;;
    --duration)
      duration="${2:-}"
      shift 2
      ;;
    --rate)
      rate="${2:-}"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 1
      ;;
  esac
done

is_positive_int "$duration" || {
  echo "--duration must be a positive integer, got '$duration'" >&2
  exit 1
}
is_positive_int "$rate" || {
  echo "--rate must be a positive integer, got '$rate'" >&2
  exit 1
}

# Weighted by repetition: most traffic hits /, with a few probes and a few
# paths a scanner would try.
paths=("/" "/" "/" "/" "/" "/health" "/admin" "/wp-login.php" "/.env")

deadline=$((SECONDS + duration))
sent=0
failed=0

printf 'load: %s for %ss at ~%s req/s\n' "$url" "$duration" "$rate"

while ((SECONDS < deadline)); do
  for ((i = 0; i < rate; i++)); do
    path="${paths[RANDOM % ${#paths[@]}]}"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${url}${path}" || echo 000)"
    sent=$((sent + 1))
    case "$code" in
      5* | 000) failed=$((failed + 1)) ;;
    esac
  done
  sleep 1
done

printf 'sent %d requests, %d returned 5xx or failed to connect\n' "$sent" "$failed"
