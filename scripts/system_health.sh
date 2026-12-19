#!/usr/bin/env bash
#
# Reports CPU, memory, disk, load and the top memory consumers, appends a
# timestamped entry to a rotating log, and exits with a Nagios-style code so a
# scheduler or monitoring agent can act on the result.

set -euo pipefail

readonly VERSION=1.0.0

cpu_warn=90
mem_warn=85
disk_warn=80
cpu_crit=95
mem_crit=95
disk_crit=90
interval=1
json=0
log_file="${HEALTH_LOG_FILE:-./health_log.txt}"
max_size_kb=1024
keep=5

# Nagios convention: 0 ok, 1 warning, 2 critical, 3 unknown. Unknown covers bad
# arguments, a missing /proc and anything unexpected, so a broken check is never
# mistaken for a healthy host.
readonly EXIT_OK=0
readonly EXIT_WARNING=1
readonly EXIT_CRITICAL=2
readonly EXIT_UNKNOWN=3

status=$EXIT_OK
breaches=()

usage() {
  cat <<EOF
system_health.sh $VERSION

usage: system_health.sh [options]

Collects CPU, memory, disk, load average and the top 5 processes by memory,
appends an entry to the log file and exits 0 healthy, 1 warning, 2 critical,
3 unknown.

thresholds (percent, 1-100):
  --cpu N          CPU warning threshold (default $cpu_warn)
  --mem N          memory warning threshold (default $mem_warn)
  --disk N         disk warning threshold (default $disk_warn)
  --cpu-crit N     CPU critical threshold (default $cpu_crit)
  --mem-crit N     memory critical threshold (default $mem_crit)
  --disk-crit N    disk critical threshold (default $disk_crit)

output:
  --json           write one JSON object per line instead of a text block
  --log-file PATH  log file (default \$HEALTH_LOG_FILE or ./health_log.txt)
  --max-size KB    rotate once the log passes this size (default $max_size_kb)
  --keep N         rotated files to retain (default $keep)
  --interval SEC   seconds between the two /proc/stat samples (default $interval)
  -h, --help       this text
EOF
}

die() {
  printf '%s\n' "$*" >&2
  exit $EXIT_UNKNOWN
}

# Any unhandled failure is "unknown", not "healthy".
trap 'die "unexpected error on line $LINENO"' ERR

require_percent() {
  local name=$1 value=$2
  case "$value" in
    '' | *[!0-9]*) die "$name must be an integer between 1 and 100, got '$value'" ;;
  esac
  if [ "$value" -lt 1 ] || [ "$value" -gt 100 ]; then
    die "$name must be between 1 and 100, got '$value'"
  fi
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --cpu) cpu_warn=${2:-} ;;
      --mem) mem_warn=${2:-} ;;
      --disk) disk_warn=${2:-} ;;
      --cpu-crit) cpu_crit=${2:-} ;;
      --mem-crit) mem_crit=${2:-} ;;
      --disk-crit) disk_crit=${2:-} ;;
      --log-file) log_file=${2:-} ;;
      --max-size) max_size_kb=${2:-} ;;
      --keep) keep=${2:-} ;;
      --interval) interval=${2:-} ;;
      --json)
        json=1
        shift
        continue
        ;;
      -h | --help)
        usage
        exit $EXIT_OK
        ;;
      *) die "unknown option '$1', try --help" ;;
    esac
    [ $# -ge 2 ] || die "$1 needs a value"
    shift 2
  done

  require_percent --cpu "$cpu_warn"
  require_percent --mem "$mem_warn"
  require_percent --disk "$disk_warn"
  require_percent --cpu-crit "$cpu_crit"
  require_percent --mem-crit "$mem_crit"
  require_percent --disk-crit "$disk_crit"

  [ "$cpu_warn" -le "$cpu_crit" ] || die "--cpu ($cpu_warn) must not exceed --cpu-crit ($cpu_crit)"
  [ "$mem_warn" -le "$mem_crit" ] || die "--mem ($mem_warn) must not exceed --mem-crit ($mem_crit)"
  [ "$disk_warn" -le "$disk_crit" ] || die "--disk ($disk_warn) must not exceed --disk-crit ($disk_crit)"

  case "$max_size_kb" in '' | *[!0-9]*) die "--max-size must be a positive integer, got '$max_size_kb'" ;; esac
  case "$keep" in '' | *[!0-9]*) die "--keep must be a positive integer, got '$keep'" ;; esac
  case "$interval" in '' | *[!0-9]*) die "--interval must be a positive integer, got '$interval'" ;; esac
  [ "$max_size_kb" -gt 0 ] || die "--max-size must be greater than 0"
  [ "$keep" -gt 0 ] || die "--keep must be greater than 0"
  [ "$interval" -gt 0 ] || die "--interval must be greater than 0"
}

record() {
  local level=$1 message=$2
  breaches+=("$level: $message")
  printf '[%s] %s\n' "$level" "$message" >&2
  if [ "$level" = CRITICAL ]; then
    status=$EXIT_CRITICAL
  elif [ "$status" -eq $EXIT_OK ]; then
    status=$EXIT_WARNING
  fi
}

evaluate() {
  local name=$1 value=$2 warn=$3 crit=$4 detail=${5:-}
  local whole=${value%.*}
  if [ "$whole" -ge "$crit" ]; then
    record CRITICAL "$name at ${value}% (threshold ${crit}%)${detail}"
  elif [ "$whole" -ge "$warn" ]; then
    record WARNING "$name at ${value}% (threshold ${warn}%)${detail}"
  fi
}

# Two samples of the aggregate line, because /proc/stat holds counters since
# boot: a single read reports the average since boot, not what is happening now.
cpu_percent() {
  local a_idle a_total b_idle b_total
  read -r a_idle a_total < <(cpu_sample)
  sleep "$interval"
  read -r b_idle b_total < <(cpu_sample)

  local d_idle=$((b_idle - a_idle)) d_total=$((b_total - a_total))
  if [ "$d_total" -le 0 ]; then
    printf '0.0'
    return
  fi
  awk -v idle="$d_idle" -v total="$d_total" 'BEGIN { printf "%.1f", (total - idle) * 100 / total }'
}

cpu_sample() {
  awk '/^cpu / {
    idle = $5 + $6
    total = 0
    for (i = 2; i <= NF; i++) total += $i
    print idle, total
    exit
  }' /proc/stat
}

memory_percent() {
  awk '/^MemTotal:/ { total = $2 }
       /^MemAvailable:/ { avail = $2 }
       END {
         if (total > 0) printf "%.1f", (total - avail) * 100 / total
         else printf "0.0"
       }' /proc/meminfo
}

# df -P keeps each mount on one line. Two things are filtered out: pseudo
# filesystems, which are not real storage, and read-only mounts, which sit at
# 100% by design and cannot be acted on. 9p and drvfs are how a VM passes the
# host's own disks through, and those belong to the host's monitoring.
disk_usage() {
  local read_only
  read_only=$(awk '{ split($4, opts, ","); if (opts[1] == "ro") print $2 }' /proc/self/mounts)

  df -P -T 2>/dev/null | awk -v ro="$read_only" '
    BEGIN {
      n = split(ro, mounts, "\n")
      for (i = 1; i <= n; i++) skip[mounts[i]] = 1
    }
    NR > 1 &&
    $2 !~ /^(tmpfs|devtmpfs|overlay|squashfs|iso9660|ramfs|rootfs|autofs|nsfs|9p|drvfs|fuse\..*)$/ &&
    !($7 in skip) {
      gsub(/%/, "", $6)
      print $7, $6
    }'
}

load_averages() {
  awk '{ print $1, $2, $3 }' /proc/loadavg
}

top_memory_processes() {
  ps -eo pid,user,comm,%mem,rss --sort=-%mem 2>/dev/null | awk 'NR > 1 && NR <= 6'
}

json_escape() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\t'/\\t}
  s=${s//$'\r'/\\r}
  s=${s//$'\n'/\\n}
  printf '%s' "$s"
}

rotate_log() {
  [ -f "$log_file" ] || return 0

  local size_kb
  size_kb=$(du -k "$log_file" | awk '{ print $1 }')
  [ "$size_kb" -ge "$max_size_kb" ] || return 0

  rm -f "${log_file}.${keep}"
  local i
  for ((i = keep - 1; i >= 1; i--)); do
    [ -f "${log_file}.${i}" ] && mv -f "${log_file}.${i}" "${log_file}.$((i + 1))"
  done
  mv -f "$log_file" "${log_file}.1"
}

main() {
  parse_args "$@"

  [ -r /proc/stat ] && [ -r /proc/meminfo ] && [ -r /proc/loadavg ] ||
    die "this script reads /proc and only runs on Linux"

  local timestamp cpu mem load1 load5 load15
  timestamp=$(date -Iseconds)
  cpu=$(cpu_percent)
  mem=$(memory_percent)
  read -r load1 load5 load15 < <(load_averages)

  evaluate "cpu" "$cpu" "$cpu_warn" "$cpu_crit"
  evaluate "memory" "$mem" "$mem_warn" "$mem_crit"

  local disks_json="" mount used first=1
  while read -r mount used; do
    [ -n "$mount" ] || continue
    evaluate "disk" "$used" "$disk_warn" "$disk_crit" " on $mount"
    [ $first -eq 1 ] || disks_json+=","
    first=0
    disks_json+=$(printf '{"mount":"%s","used_percent":%s}' "$(json_escape "$mount")" "$used")
  done < <(disk_usage)

  local procs
  procs=$(top_memory_processes)

  local dir
  dir=$(dirname "$log_file")
  [ -d "$dir" ] || mkdir -p "$dir"

  # flock serialises overlapping runs so a five minute timer that overruns does
  # not interleave two entries. Without it the writes still happen, unordered.
  local lock_fd=
  if command -v flock >/dev/null 2>&1; then
    exec {lock_fd}>"${log_file}.lock"
    flock -w 10 "$lock_fd" || die "another run holds the lock on $log_file"
  fi

  rotate_log
  if [ "$json" -eq 1 ]; then
    write_json_entry "$timestamp" "$cpu" "$mem" "$load1" "$load5" "$load15" "$disks_json" "$procs"
  else
    write_text_entry "$timestamp" "$cpu" "$mem" "$load1" "$load5" "$load15" "$procs"
  fi

  exit "$status"
}

write_json_entry() {
  local timestamp=$1 cpu=$2 mem=$3 load1=$4 load5=$5 load15=$6 disks=$7 procs=$8

  local procs_json="" first=1 pid user comm pmem rss
  while read -r pid user comm pmem rss; do
    [ -n "${pid:-}" ] || continue
    [ $first -eq 1 ] || procs_json+=","
    first=0
    procs_json+=$(printf '{"pid":%s,"user":"%s","command":"%s","mem_percent":%s,"rss_kb":%s}' \
      "$pid" "$(json_escape "$user")" "$(json_escape "$comm")" "$pmem" "$rss")
  done <<<"$procs"

  local breaches_json="" b
  first=1
  for b in ${breaches+"${breaches[@]}"}; do
    [ $first -eq 1 ] || breaches_json+=","
    first=0
    breaches_json+=$(printf '"%s"' "$(json_escape "$b")")
  done

  printf '{"timestamp":"%s","status":%s,"cpu_percent":%s,"memory_percent":%s,"load":{"1m":%s,"5m":%s,"15m":%s},"disks":[%s],"top_memory":[%s],"breaches":[%s]}\n' \
    "$timestamp" "$status" "$cpu" "$mem" "$load1" "$load5" "$load15" \
    "$disks" "$procs_json" "$breaches_json" >>"$log_file"
}

write_text_entry() {
  local timestamp=$1 cpu=$2 mem=$3 load1=$4 load5=$5 load15=$6 procs=$7

  {
    printf '=== %s status=%s\n' "$timestamp" "$status"
    printf 'cpu %s%%  memory %s%%  load %s %s %s\n' "$cpu" "$mem" "$load1" "$load5" "$load15"
    local mount used
    while read -r mount used; do
      [ -n "$mount" ] || continue
      printf 'disk %s%% %s\n' "$used" "$mount"
    done < <(disk_usage)
    printf 'top memory:\n'
    printf '%s\n' "$procs" | sed 's/^/  /'
    local b
    for b in ${breaches+"${breaches[@]}"}; do
      printf '%s\n' "$b"
    done
  } >>"$log_file"
}

main "$@"
