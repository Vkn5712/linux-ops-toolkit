#!/usr/bin/env bats
load helpers/common

LOG="$BATS_TEST_DIRNAME/fixtures/access.log"

@test "counts requests and reports the line it cannot parse" {
  run "$BIN/logscan.sh" "$LOG"
  [ "$status" -eq 0 ]
  [[ $output == *"Requests:       13"* ]]
  [[ $output == *"Unparsed lines: 1"* ]]
  [[ $output == *"Time range:     2026-10-10 13:55 to 2026-10-10 13:58"* ]]
}

@test "splits status classes and computes the 5xx rate" {
  run "$BIN/logscan.sh" "$LOG"
  [[ $output =~ 2xx\ +7\ +53\.8% ]]
  [[ $output =~ 5xx\ +3\ +23\.1% ]]
  [[ $output == *"5xx rate:       23.1%"* ]]
}

@test "finds the busiest minute" {
  run "$BIN/logscan.sh" "$LOG"
  [[ $output == *"Busiest minute: 2026-10-10 13:55 (7 requests)"* ]]
}

@test "latency percentiles use the request time field" {
  run "$BIN/logscan.sh" "$LOG"
  [[ $output == *"13 timed requests"* ]]
  [[ $output =~ p50\ +0\.020 ]]
  [[ $output =~ p95\ +2\.010 ]]
  [[ $output == *"slower than 0.5s: 4 (30.8%)"* ]]
  run "$BIN/logscan.sh" -l 1 "$LOG"
  [[ $output == *"slower than 1s: 2 (15.4%)"* ]]
}

@test "groups paths without query strings and lists 5xx paths" {
  run "$BIN/logscan.sh" "$LOG"
  [[ $output =~ 4\ +/api/transfers ]]
  run "$BIN/logscan.sh" -n 1 "$LOG"
  [[ $output == *"Top paths returning 5xx:"*"3  /api/transfers"* ]]
}

@test "keeps a request line with no path readable" {
  run "$BIN/logscan.sh" -n 10 "$LOG"
  [[ $output == *"(malformed request)"* ]]
}

@test "filters by time window" {
  run "$BIN/logscan.sh" -s '2026-10-10 13:56' -u '2026-10-10 13:58' "$LOG"
  [ "$status" -eq 0 ]
  [[ $output == *"Requests:       5"* ]]
  [[ $output == *"5xx rate:       20.0%"* ]]
}

@test "reads gzip files and stdin" {
  gzip -c "$LOG" > "$BATS_TEST_TMPDIR/access.log.gz"
  run "$BIN/logscan.sh" "$BATS_TEST_TMPDIR/access.log.gz"
  [[ $output == *"Requests:       13"* ]]
  run bash -c "cat '$LOG' | '$BIN/logscan.sh'"
  [[ $output == *"Requests:       13"* ]]
}

@test "logs without request times still work" {
  sed 's/ [0-9.]*$//' "$LOG" > "$BATS_TEST_TMPDIR/untimed.log"
  run "$BIN/logscan.sh" "$BATS_TEST_TMPDIR/untimed.log"
  [ "$status" -eq 0 ]
  [[ $output == *"Requests:       13"* ]]
  [[ $output != *"Latency"* ]]
}

@test "an empty window says so" {
  run "$BIN/logscan.sh" -s '2030-01-01 00:00' "$LOG"
  [ "$status" -eq 0 ]
  [[ $output == *"No requests in range."* ]]
}

@test "bad options exit 3" {
  run "$BIN/logscan.sh" -s 'yesterday' "$LOG"
  [ "$status" -eq 3 ]
  run "$BIN/logscan.sh" -n many "$LOG"
  [ "$status" -eq 3 ]
}
