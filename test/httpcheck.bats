#!/usr/bin/env bats
load helpers/common

setup() {
  PY=$(command -v python3 || command -v python)
  PORT=$(free_port)
  "$PY" "$BATS_TEST_DIRNAME/helpers/server.py" "$PORT" &
  server_pid=$!
  wait_for_port "$PORT"
  BASE="http://127.0.0.1:$PORT"
}

teardown() {
  kill "$server_pid" 2>/dev/null || true
}

@test "a healthy endpoint is OK" {
  run "$BIN/httpcheck.sh" "$BASE/ok"
  [ "$status" -eq 0 ]
  [[ $output =~ OK\ +200 ]]
}

@test "an unexpected 404 is CRITICAL, after the retries" {
  run "$BIN/httpcheck.sh" -r 1 "$BASE/missing"
  [ "$status" -eq 2 ]
  [[ $output =~ CRITICAL\ +404\ +[0-9]+\ +2\  ]]   # 2 attempts
  [[ $output == *"expected 2xx/3xx"* ]]
}

@test "an expected status can be given per URL" {
  run "$BIN/httpcheck.sh" "$BASE/missing=404"
  [ "$status" -eq 0 ]
}

@test "retries ride out a short blip" {
  run "$BIN/httpcheck.sh" -r 3 "$BASE/flaky"
  [ "$status" -eq 0 ]
  [[ $output =~ OK\ +200\ +[0-9]+\ +3\  ]]          # failed twice, third attempt worked
}

@test "slow answers are a WARNING" {
  run "$BIN/httpcheck.sh" -m 100 "$BASE/slow"
  [ "$status" -eq 1 ]
  [[ $output == *"slower than 100 ms"* ]]
}

@test "nothing listening is CRITICAL" {
  run "$BIN/httpcheck.sh" -r 0 -t 2 "http://127.0.0.1:$(free_port)/"
  [ "$status" -eq 2 ]
  [[ $output =~ CRITICAL\ +000 ]]
}

@test "targets can come from a file with comments" {
  printf '# production checks\n%s/ok\n\n%s/missing=404   # deliberately gone\n' "$BASE" "$BASE" > "$BATS_TEST_TMPDIR/targets"
  run "$BIN/httpcheck.sh" -f "$BATS_TEST_TMPDIR/targets"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
}

@test "usage errors exit 3" {
  run "$BIN/httpcheck.sh"
  [ "$status" -eq 3 ]
  run "$BIN/httpcheck.sh" -t fast "$BASE/ok"
  [ "$status" -eq 3 ]
}
