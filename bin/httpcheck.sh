#!/usr/bin/env bash
# httpcheck.sh: check that HTTP endpoints answer, with the right status, fast enough.
#
# Usage: httpcheck.sh [options] URL[=STATUS]...
#        httpcheck.sh [options] -f FILE        (one URL[=STATUS] per line; # comments allowed)
#   URL=STATUS   expected status code (default: any 2xx or 3xx)
#   -t SECS      timeout per attempt (default 5)
#   -r N         retries after a failed attempt, waiting 1 s, 2 s, 4 s... (default 2)
#   -m MS        WARNING when the answer takes longer than MS milliseconds (default 1000)
#   -f FILE      read targets from FILE
#   -h           help
#
# Exit status: 0 all OK, 1 something slow, 2 something down or wrong status, 3 usage error.
set -euo pipefail

timeout_s=5 retries=2 max_ms=1000
targets=()

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

while getopts ":t:r:m:f:h" opt; do
  case $opt in
    t) timeout_s=$OPTARG ;;
    r) retries=$OPTARG ;;
    m) max_ms=$OPTARG ;;
    f) [[ -r $OPTARG ]] || { echo "httpcheck: cannot read $OPTARG" >&2; exit 3; }
       while IFS= read -r line || [[ -n $line ]]; do
         line=${line%%#*}; line=${line//[[:space:]]/}
         [[ -n $line ]] && targets+=("$line")
       done < "$OPTARG" ;;
    h) usage; exit 0 ;;
    :) echo "httpcheck: -$OPTARG needs a value" >&2; exit 3 ;;
    *) echo "httpcheck: unknown option -$OPTARG" >&2; exit 3 ;;
  esac
done
shift $((OPTIND - 1))
targets+=("$@")
(( ${#targets[@]} > 0 )) || { usage >&2; exit 3; }
for n in "$timeout_s" "$retries" "$max_ms"; do
  [[ $n =~ ^[0-9]+$ ]] || { echo "httpcheck: '$n' is not a whole number" >&2; exit 3; }
done

worst=0
printf '%-8s  %-6s  %8s  %-8s  %s\n' STATUS HTTP TIME_MS ATTEMPTS URL
for target in "${targets[@]}"; do
  url=$target expect=""
  if [[ $target =~ ^(.+)=([1-5][0-9][0-9])$ ]]; then
    url=${BASH_REMATCH[1]}; expect=${BASH_REMATCH[2]}
  fi
  attempt=0 delay=1 code=000 ms=0 result=CRITICAL note=""
  while :; do
    attempt=$((attempt + 1))
    out=$(curl -sS -o /dev/null -w '%{http_code} %{time_total}' --max-time "$timeout_s" "$url" 2>&1) || true
    code=${out%% *}
    secs=${out##* }
    [[ $code =~ ^[0-9]{3}$ ]] || { note=$(printf '%s' "$out" | head -1 | cut -c1-60); code=000; secs=0; }
    ms=$(awk -v s="$secs" 'BEGIN { printf "%d", s * 1000 }')
    if [[ -n $expect && $code == "$expect" ]] || [[ -z $expect && $code =~ ^[23] ]]; then
      if (( ms > max_ms )); then result=WARNING; note="slower than ${max_ms} ms"; else result=OK; note=""; fi
      break
    fi
    [[ $code != 000 ]] && note="expected ${expect:-2xx/3xx}"
    (( attempt > retries )) && break
    sleep "$delay"; delay=$((delay * 2))
  done
  case $result in OK) c=0 ;; WARNING) c=1 ;; *) c=2 ;; esac
  (( c > worst )) && worst=$c
  printf '%-8s  %-6s  %8s  %-8s  %s%s\n' "$result" "$code" "$ms" "$attempt" "$url" "${note:+  ($note)}"
done
exit "$worst"
