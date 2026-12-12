#!/usr/bin/env bash
# logscan.sh: summarise web access logs during an incident.
#
# Usage: logscan.sh [options] [FILE...]     (no FILE, or "-", reads stdin; .gz files are read with gzip -dc)
#   -s 'YYYY-MM-DD HH:MM'   only lines at or after this time (log time zone)
#   -u 'YYYY-MM-DD HH:MM'   only lines before this time
#   -n N                     rows in each top list (default 5)
#   -l SECONDS               count requests slower than this (default 0.5)
#   -h                       help
#
# Reads the nginx/Apache "combined" format, optionally with the request time in seconds as the
# last field (nginx: log_format timed '$remote_addr - $remote_user [$time_local] "$request" '
# '$status $body_bytes_sent "$http_referer" "$http_user_agent" $request_time').
# Prints: totals, status classes, 5xx rate, busiest minute, latency percentiles (when timed),
# top paths, top paths by 5xx, top clients. Lines it cannot parse are counted, not dropped silently.
#
# Plain POSIX awk + sort: works with gawk, mawk (Debian, Ubuntu) and BusyBox awk (Alpine).
set -euo pipefail

since="" until="" top=5 slow=0.5

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

to_key() { # "2026-10-10 13:55" -> 202610101355
  [[ $1 =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})[\ T]([0-9]{2}):([0-9]{2})$ ]] \
    || { echo "logscan: time must look like 2026-10-10 13:55, got '$1'" >&2; exit 3; }
  printf '%s%s%s%s%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}"
}

while getopts ":s:u:n:l:h" opt; do
  case $opt in
    s) since=$(to_key "$OPTARG") ;;
    u) until=$(to_key "$OPTARG") ;;
    n) top=$OPTARG ;;
    l) slow=$OPTARG ;;
    h) usage; exit 0 ;;
    :) echo "logscan: -$OPTARG needs a value" >&2; exit 3 ;;
    *) echo "logscan: unknown option -$OPTARG" >&2; exit 3 ;;
  esac
done
shift $((OPTIND - 1))
[[ $top =~ ^[0-9]+$ ]] || { echo "logscan: -n must be a whole number" >&2; exit 3; }
[[ $slow =~ ^[0-9]*\.?[0-9]+$ ]] || { echo "logscan: -l must be a number of seconds" >&2; exit 3; }

read_all() {
  if (( $# == 0 )); then cat; return; fi
  local f
  for f in "$@"; do
    if [[ $f == - ]]; then cat
    elif [[ $f == *.gz ]]; then gzip -dc -- "$f"
    else cat -- "$f"
    fi
  done
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Pass 1: parse every line once. Splitting on double quotes keeps user agents with spaces intact:
#   $1 = ip - user [time]   $2 = request   $3 = status bytes   $4 = referer   $6 = agent   $7 = request time
read_all "$@" | awk -F'"' -v since="$since" -v until="$until" -v dir="$tmp" '
BEGIN {
  split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", m, " ")
  for (i = 1; i <= 12; i++) mon[m[i]] = sprintf("%02d", i)
}
{
  n = split($1, head, " ")
  if (n < 4 || NF < 3) { bad++; next }
  ip = head[1]
  t = head[4]; sub(/^\[/, "", t)                    # 10/Oct/2026:13:55:36
  if (length(t) < 17 || !(substr(t, 4, 3) in mon)) { bad++; next }
  key = substr(t, 8, 4) mon[substr(t, 4, 3)] substr(t, 1, 2) substr(t, 13, 2) substr(t, 16, 2)
  if (since != "" && key < since) next
  if (until != "" && key >= until) next
  split($3, sb, " "); status = sb[1]
  if (status !~ /^[1-5][0-9][0-9]$/) { bad++; next }
  split($2, req, " "); path = req[2]; if (path == "") path = "(malformed request)"
  sub(/\?.*/, "", path)                             # drop query strings: fewer, bigger buckets
  total++
  class[substr(status, 1, 1) "xx"]++
  minute[substr(key, 1, 4) "-" substr(key, 5, 2) "-" substr(key, 7, 2) " " substr(key, 9, 2) ":" substr(key, 11, 2)]++
  print path > (dir "/paths")
  print ip > (dir "/ips")
  if (status ~ /^5/) print path > (dir "/errpaths")
  rt = $NF; gsub(/ /, "", rt)
  if (NF >= 7 && rt ~ /^[0-9]+(\.[0-9]+)?$/) print rt > (dir "/times")
  if (first == "" || key < first) first = key
  if (key > last) last = key
}
END {
  printf "total=%d\nbad=%d\nfirst=%s\nlast=%s\n", total, bad, first, last > (dir "/totals")
  for (c in class) printf "%s %d\n", c, class[c] > (dir "/classes")
  for (k in minute) printf "%d %s\n", minute[k], k > (dir "/minutes")
}'

total=0 bad=0 first="" last=""
# shellcheck disable=SC1091
source "$tmp/totals"
fmt_key() { [[ -n $1 ]] && printf '%s-%s-%s %s:%s' "${1:0:4}" "${1:4:2}" "${1:6:2}" "${1:8:2}" "${1:10:2}"; }
pct() { awk -v a="$1" -v b="$2" 'BEGIN { if (b == 0) print "0.0"; else printf "%.1f", 100 * a / b }'; }

echo "Requests:       $total"
(( bad > 0 )) && echo "Unparsed lines: $bad"
if (( total == 0 )); then
  echo "No requests in range."
  exit 0
fi
echo "Time range:     $(fmt_key "$first") to $(fmt_key "$last")"

echo
echo "Status classes:"
for c in 1xx 2xx 3xx 4xx 5xx; do
  count=$(awk -v c="$c" '$1 == c { print $2 }' "$tmp/classes" 2>/dev/null)
  [[ -n $count ]] && printf '  %-4s %8d  %5s%%\n' "$c" "$count" "$(pct "$count" "$total")"
done
errors=$(awk '$1 == "5xx" { print $2 }' "$tmp/classes")
echo "5xx rate:       $(pct "${errors:-0}" "$total")%"
read -r busiest_count busiest_day busiest_time < <(sort -k1,1nr -k2,3 "$tmp/minutes" | head -1)
echo "Busiest minute: $busiest_day $busiest_time ($busiest_count requests)"

if [[ -s $tmp/times ]]; then
  sort -n "$tmp/times" > "$tmp/times.sorted"
  echo
  echo "Latency (seconds, $(wc -l < "$tmp/times.sorted" | tr -d ' ') timed requests):"
  awk -v slow="$slow" '
    { v[NR] = $1; if ($1 + 0 > slow + 0) over++ }
    END {
      # nearest-rank percentiles
      split("50 95 99", ps, " ")
      for (i = 1; i <= 3; i++) {
        r = int((ps[i] / 100) * NR + 0.999999); if (r < 1) r = 1
        printf "  p%-3s %s\n", ps[i], v[r]
      }
      printf "  max  %s\n", v[NR]
      printf "  slower than %ss: %d (%.1f%%)\n", slow, over, 100 * over / NR
    }' "$tmp/times.sorted"
fi

top_list() { # title file
  [[ -s $2 ]] || return 0
  echo
  echo "$1:"
  sort "$2" | uniq -c | sort -k1,1nr -k2 | head -n "$top" | awk '{ n = $1; sub(/^ *[0-9]+ /, ""); printf "  %8d  %s\n", n, $0 }'
}
top_list "Top paths" "$tmp/paths"
top_list "Top paths returning 5xx" "$tmp/errpaths"
top_list "Top clients" "$tmp/ips"
