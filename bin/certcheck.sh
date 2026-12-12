#!/usr/bin/env bash
# certcheck.sh: warn before TLS certificates expire.
#
# Usage: certcheck.sh [options] TARGET...
#   TARGET   host, host:port (default port 443), or a path to a PEM certificate file
#   -w DAYS  warn when fewer than DAYS days are left (default 30)
#   -c DAYS  critical when fewer than DAYS days are left (default 7)
#   -t SECS  connection timeout (default 5)
#   -n NAME  SNI server name to send, when it differs from the host (e.g. checking by IP)
#   -j       one JSON object per target instead of a table
#   -h       help
#
# Critical also covers: expired, unreachable, no certificate, or the certificate does not cover
# the host name. Exit status follows the Nagios convention, so cron, systemd or a monitoring
# agent can act on it: 0 OK, 1 WARNING, 2 CRITICAL, 3 usage error.
set -euo pipefail

warn_days=30
crit_days=7
timeout_s=5
sni=""
json=0

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

while getopts ":w:c:t:n:jh" opt; do
  case $opt in
    w) warn_days=$OPTARG ;;
    c) crit_days=$OPTARG ;;
    t) timeout_s=$OPTARG ;;
    n) sni=$OPTARG ;;
    j) json=1 ;;
    h) usage; exit 0 ;;
    :) echo "certcheck: -$OPTARG needs a value" >&2; exit 3 ;;
    *) echo "certcheck: unknown option -$OPTARG" >&2; exit 3 ;;
  esac
done
shift $((OPTIND - 1))
(( $# > 0 )) || { usage >&2; exit 3; }
for n in "$warn_days" "$crit_days" "$timeout_s"; do
  [[ $n =~ ^[0-9]+$ ]] || { echo "certcheck: '$n' is not a whole number" >&2; exit 3; }
done
(( crit_days <= warn_days )) || { echo "certcheck: -c must not be larger than -w" >&2; exit 3; }

worst=0
now=$(date -u +%s)

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

report() { # status target days not_after subject issuer note
  local status=$1 code
  case $status in OK) code=0 ;; WARNING) code=1 ;; *) code=2 ;; esac
  (( code > worst )) && worst=$code
  if (( json )); then
    printf '{"status":"%s","target":"%s","days_left":%s,"not_after":"%s","subject":"%s","issuer":"%s","note":"%s"}\n' \
      "$1" "$(json_escape "$2")" "${3:-null}" "$4" "$(json_escape "$5")" "$(json_escape "$6")" "$(json_escape "$7")"
  else
    printf '%-8s  %-32s  %9s  %-20s  %-28s  %-24s  %s\n' "$1" "$2" "${3:--}" "${4:--}" "${5:--}" "${6:--}" "$7"
  fi
}

# Common name from "subject=CN=a,O=b" style output, or the whole thing if there is no CN.
cn_of() { sed -e 's/^[a-z]*=//' -e 's/.*CN=\([^,\/]*\).*/\1/'; }

# Epoch seconds from "YYYY-MM-DD HH:MM:SSZ". GNU date and BusyBox date both read this form.
epoch_of() { date -u -d "${1%Z}" +%s; }

if (( ! json )); then
  printf '%-8s  %-32s  %9s  %-20s  %-28s  %-24s  %s\n' STATUS TARGET DAYS_LEFT NOT_AFTER SUBJECT ISSUER NOTE
fi

for target in "$@"; do
  host="" pem=""
  if [[ -f $target ]]; then
    pem=$(openssl x509 -in "$target" 2>/dev/null) || { report CRITICAL "$target" "" "" "" "" "not a PEM certificate"; continue; }
  else
    host=${target%:*}
    port=443
    [[ $target == *:* ]] && port=${target##*:}
    [[ $port =~ ^[0-9]+$ ]] || { report CRITICAL "$target" "" "" "" "" "bad port"; continue; }
    servername=${sni:-$host}
    pem=$(timeout "$timeout_s" openssl s_client -connect "$host:$port" -servername "$servername" </dev/null 2>/dev/null \
          | openssl x509 2>/dev/null) || true
    if [[ -z $pem ]]; then
      report CRITICAL "$target" "" "" "" "" "unreachable or no certificate (timeout ${timeout_s}s)"
      continue
    fi
  fi

  not_after=$(openssl x509 -noout -enddate -dateopt iso_8601 <<<"$pem" | cut -d= -f2)
  subject=$(openssl x509 -noout -subject -nameopt RFC2253 <<<"$pem" | cn_of)
  issuer=$(openssl x509 -noout -issuer -nameopt RFC2253 <<<"$pem" | cn_of)
  end=$(epoch_of "$not_after")
  days=$(( (end - now) / 86400 ))
  (( end < now )) && days=$(( (end - now - 86399) / 86400 ))   # round toward the past once expired

  note=""
  status=OK
  if (( end <= now )); then
    status=CRITICAL; note="expired"
  elif (( days < crit_days )); then
    status=CRITICAL; note="expires in under $crit_days days"
  elif (( days < warn_days )); then
    status=WARNING; note="expires in under $warn_days days"
  fi
  # Name check only for hosts, not files or IP addresses.
  if [[ -n $host && ! $host =~ ^[0-9.]+$ ]]; then
    if ! openssl x509 -noout -checkhost "${sni:-$host}" <<<"$pem" | grep -q "does match"; then
      status=CRITICAL; note="${note:+$note; }certificate does not cover ${sni:-$host}"
    fi
  fi
  report "$status" "$target" "$days" "${not_after%Z}" "$subject" "$issuer" "$note"
done

exit "$worst"
