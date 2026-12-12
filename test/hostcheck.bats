#!/usr/bin/env bats
load helpers/common

# A fake /proc and fake df output, so the results do not depend on the machine running the tests.
setup() {
  export HOSTCHECK_PROC="$BATS_TEST_TMPDIR/proc"
  mkdir -p "$HOSTCHECK_PROC/net"
  printf 'processor\t: 0\nprocessor\t: 1\nprocessor\t: 2\nprocessor\t: 3\n' > "$HOSTCHECK_PROC/cpuinfo"
  meminfo 8000000 4000000
  echo "1.00 0.80 0.50 2/300 4242" > "$HOSTCHECK_PROC/loadavg"
  # Listening on 22 (0x0016) and 8080 (0x1F90); one established connection on 443 (state 01).
  cat > "$HOSTCHECK_PROC/net/tcp" <<'TCP'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1 1 0 0 0
   1: 00000000:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 2 1 0 0 0
   2: 0100007F:01BB 0100007F:9C40 01 00000000:00000000 00:00000000 00000000  1000        0 3 1 0 0 0
TCP
  : > "$HOSTCHECK_PROC/net/tcp6"
  disks 40 50
  export HOSTCHECK_DF="$BATS_TEST_TMPDIR/df" HOSTCHECK_DFI="$BATS_TEST_TMPDIR/dfi"
}

meminfo() { printf 'MemTotal:       %s kB\nMemFree:          100000 kB\nMemAvailable:   %s kB\n' "$1" "$2" > "$HOSTCHECK_PROC/meminfo"; }

disks() { # root% data% [root-inodes%]
  cat > "$BATS_TEST_TMPDIR/df" <<DF
Filesystem     1024-blocks     Used Available Capacity Mounted on
/dev/sda1         51474912 20000000  31474912      $1% /
tmpfs              4000000  3990000     10000      99% /run
/dev/sdb1        103081248 50000000  53081248      $2% /data
DF
  cat > "$BATS_TEST_TMPDIR/dfi" <<DFI
Filesystem      Inodes  IUsed   IFree IUse% Mounted on
/dev/sda1      3276800 100000 3176800    ${3:-3}% /
/dev/sdb1      6553600  10000 6543600       1% /data
DFI
}

@test "a healthy host is OK" {
  run "$BIN/hostcheck.sh"
  [ "$status" -eq 0 ]
  [[ $output =~ OK\ +disk\ /\ +40% ]]
  [[ $output =~ OK\ +memory\ +50%\ available ]]
  [[ $output == *"on 4 CPUs (0.25 per CPU"* ]]
}

@test "tmpfs and /run are ignored even when full" {
  run "$BIN/hostcheck.sh"
  [[ $output != *"/run"* ]]
}

@test "a disk over the threshold warns, over 95% is critical" {
  disks 90 50
  run "$BIN/hostcheck.sh"
  [ "$status" -eq 1 ]
  [[ $output =~ WARNING\ +disk\ / ]]
  disks 40 97
  run "$BIN/hostcheck.sh"
  [ "$status" -eq 2 ]
  [[ $output =~ CRITICAL\ +disk\ /data ]]
}

@test "running out of inodes is reported even with free space" {
  disks 40 50 96
  run "$BIN/hostcheck.sh"
  [ "$status" -eq 2 ]
  [[ $output == *"inodes /"*"many small files"* ]]
}

@test "low available memory warns, very low is critical" {
  meminfo 8000000 600000
  run "$BIN/hostcheck.sh"
  [ "$status" -eq 1 ]
  [[ $output =~ WARNING\ +memory\ +7% ]]
  meminfo 8000000 200000
  run "$BIN/hostcheck.sh"
  [ "$status" -eq 2 ]
}

@test "load is judged per CPU" {
  echo "12.00 9.00 4.00 9/300 4242" > "$HOSTCHECK_PROC/loadavg"   # 3.0 per CPU on 4 CPUs
  run "$BIN/hostcheck.sh"
  [ "$status" -eq 1 ]
  [[ $output =~ WARNING\ +load ]]
  run "$BIN/hostcheck.sh" -l 4
  [ "$status" -eq 0 ]
}

@test "required ports are checked against listening sockets only" {
  run "$BIN/hostcheck.sh" -p 22,8080,443
  [ "$status" -eq 2 ]
  [[ $output =~ OK\ +port\ 22 ]]
  [[ $output =~ OK\ +port\ 8080 ]]
  [[ $output =~ CRITICAL\ +port\ 443\ +nothing\ listening ]]   # 443 is only an outgoing connection
}

@test "runs against the real machine" {
  unset HOSTCHECK_PROC HOSTCHECK_DF HOSTCHECK_DFI
  run "$BIN/hostcheck.sh" -d 99 -m 1 -l 100
  [[ $output == *"memory"* ]]
  [[ $output == *"disk /"* ]]
}

@test "bad options exit 3" {
  run "$BIN/hostcheck.sh" -d lots
  [ "$status" -eq 3 ]
  run "$BIN/hostcheck.sh" -p ssh
  [ "$status" -eq 3 ]
}
