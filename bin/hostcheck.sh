#!/usr/bin/env bash
# hostcheck.sh: quick health of a Linux host, the first thing to run after logging in to a box.
#
# Usage: hostcheck.sh [options]
#   -d PCT    disk or inode use above PCT% is WARNING (default 85); above 95% CRITICAL
#   -m PCT    available memory below PCT% is WARNING (default 10); below 5% CRITICAL
#   -l RATIO  1-minute load per CPU above RATIO is WARNING (default 2.0)
#   -p PORTS  comma-separated TCP ports that must be listening, e.g. 22,443
#   -h        help
#
# Checks: disk space and inodes per mounted filesystem, available memory, load per CPU,
# failed systemd units (when systemd runs), listening ports. Reads /proc directly, so it works on
# minimal images without procps. Exit status: 0 OK, 1 WARNING, 2 CRITICAL, 3 usage error.
#
# For tests: HOSTCHECK_PROC points at a fake /proc; HOSTCHECK_DF and HOSTCHECK_DFI at files with
# `df -P` and `df -Pi` output.
set -euo pipefail

disk_warn=85 mem_warn=10 load_warn=2.0 ports=""
PROC=${HOSTCHECK_PROC:-/proc}

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

while getopts ":d:m:l:p:h" opt; do
  case $opt in
    d) disk_warn=$OPTARG ;;
    m) mem_warn=$OPTARG ;;
    l) load_warn=$OPTARG ;;
    p) ports=$OPTARG ;;
    h) usage; exit 0 ;;
    :) echo "hostcheck: -$OPTARG needs a value" >&2; exit 3 ;;
    *) echo "hostcheck: unknown option -$OPTARG" >&2; exit 3 ;;
  esac
done
[[ $disk_warn =~ ^[0-9]+$ && $mem_warn =~ ^[0-9]+$ ]] || { echo "hostcheck: -d and -m take whole percentages" >&2; exit 3; }
[[ $load_warn =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "hostcheck: -l takes a number" >&2; exit 3; }
[[ -z $ports || $ports =~ ^[0-9]+(,[0-9]+)*$ ]] || { echo "hostcheck: -p takes ports like 22,443" >&2; exit 3; }

worst=0
line() { # status check detail
  local c
  case $1 in OK) c=0 ;; WARNING) c=1 ;; *) c=2 ;; esac
  (( c > worst )) && worst=$c
  printf '%-8s  %-22s  %s\n' "$1" "$2" "$3"
}
level() { # value warn crit -> OK/WARNING/CRITICAL, higher is worse
  awk -v v="$1" -v w="$2" -v c="$3" 'BEGIN { print (v + 0 > c + 0) ? "CRITICAL" : (v + 0 > w + 0) ? "WARNING" : "OK" }'
}

printf '%-8s  %-22s  %s\n' STATUS CHECK DETAIL

# Disk space and inodes. Pseudo filesystems (tmpfs, overlay's lower layers, ...) are skipped.
df_space() { if [[ -n ${HOSTCHECK_DF:-} ]]; then cat "$HOSTCHECK_DF"; else df -P 2>/dev/null; fi; }
df_inodes() { if [[ -n ${HOSTCHECK_DFI:-} ]]; then cat "$HOSTCHECK_DFI"; else df -Pi 2>/dev/null || true; fi; }
skip_fs='^(tmpfs|devtmpfs|udev|proc|sysfs|cgroup2?|shm|none|efivarfs|squashfs)$'
while read -r fs _ _ _ use mount; do
  [[ $fs =~ $skip_fs || $mount == /proc* || $mount == /sys* || $mount == /dev* || $mount == /run* ]] && continue
  pct=${use%\%}; [[ $pct =~ ^[0-9]+$ ]] || continue
  line "$(level "$pct" "$disk_warn" 95)" "disk $mount" "${pct}% used ($fs)"
done < <(df_space | tail -n +2)
while read -r fs _ _ _ use mount; do
  [[ $fs =~ $skip_fs || $mount == /proc* || $mount == /sys* || $mount == /dev* || $mount == /run* ]] && continue
  pct=${use%\%}; [[ $pct =~ ^[0-9]+$ ]] || continue          # "-" on filesystems without inodes
  lvl=$(level "$pct" "$disk_warn" 95)
  [[ $lvl != OK ]] && line "$lvl" "inodes $mount" "${pct}% of inodes used: many small files (logs? sessions? cache?)"
done < <(df_inodes | tail -n +2)

# Memory: MemAvailable is what can be used without swapping; MemFree alone undercounts page cache.
if [[ -r $PROC/meminfo ]]; then
  read -r total avail < <(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { print t, a }' "$PROC/meminfo")
  if [[ -n ${avail:-} && ${total:-0} -gt 0 ]]; then
    free_pct=$(( avail * 100 / total ))
    lvl=OK
    (( free_pct < mem_warn )) && lvl=WARNING
    (( free_pct < 5 )) && lvl=CRITICAL
    line "$lvl" "memory" "${free_pct}% available ($(( avail / 1024 )) of $(( total / 1024 )) MiB)"
  fi
fi

# Load: compare with the number of CPUs, not an absolute number.
if [[ -r $PROC/loadavg ]]; then
  read -r l1 l5 l15 _ < "$PROC/loadavg"
  cpus=$(grep -c '^processor' "$PROC/cpuinfo" 2>/dev/null || echo 1)
  (( cpus > 0 )) || cpus=1
  per_cpu=$(awk -v l="$l1" -v c="$cpus" 'BEGIN { printf "%.2f", l / c }')
  line "$(level "$per_cpu" "$load_warn" "$(awk -v w="$load_warn" 'BEGIN { print w * 2 }')")" "load" \
    "$l1 $l5 $l15 on $cpus CPUs ($per_cpu per CPU over 1 min)"
fi

# systemd: any failed unit is worth knowing about.
if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
  failed=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{ print $1 }' | paste -sd, - || true)
  if [[ -n $failed ]]; then line WARNING "systemd" "failed units: $failed"; else line OK "systemd" "no failed units"; fi
fi

# Listening TCP ports, from /proc/net/tcp{,6} (state 0A = LISTEN, port in hex).
if [[ -n $ports ]]; then
  listening=$(cat "$PROC/net/tcp" "$PROC/net/tcp6" 2>/dev/null \
    | awk 'NR > 1 && $4 == "0A" { split($2, a, ":"); print a[2] }' | sort -u \
    | while read -r hex; do printf '%d\n' "0x$hex"; done)
  IFS=, read -ra want <<<"$ports"
  for p in "${want[@]}"; do
    if grep -qx "$p" <<<"$listening"; then line OK "port $p" "listening"; else line CRITICAL "port $p" "nothing listening"; fi
  done
fi

exit "$worst"
