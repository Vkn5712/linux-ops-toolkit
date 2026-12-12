#!/usr/bin/env bats
load helpers/common

# Certificates made once for the whole file: valid, 20 days, 3 days, expired, wrong host.
setup_file() {
  export MSYS_NO_PATHCONV=1
  cd "$BATS_FILE_TMPDIR"
  make() { # name days cn
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$1.key" -out "$1.pem" -days "$2" \
      -subj "/CN=$3" -addext "subjectAltName=DNS:$3" 2>/dev/null
  }
  make valid 90 localhost
  make warn 20 localhost
  make soon 3 localhost
  make other 90 other.example

  # Expired: a throwaway CA signs a certificate valid only in January 2020.
  mkdir -p ca && : > ca/index.txt && echo 01 > ca/serial
  cat > ca.cnf <<'CNF'
[ ca ]
default_ca = lab
[ lab ]
dir = ca
database = ca/index.txt
new_certs_dir = ca
serial = ca/serial
default_md = sha256
policy = any
copy_extensions = copy
[ any ]
commonName = supplied
CNF
  openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 30 -subj "/CN=Lab CA" 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -keyout expired.key -out expired.csr -subj "/CN=expired.example" 2>/dev/null
  openssl ca -batch -config ca.cnf -cert ca.pem -keyfile ca.key -in expired.csr -out expired.pem \
    -startdate 20200101000000Z -enddate 20200201000000Z -notext 2>/dev/null
  echo "not a certificate" > junk.pem
}

teardown() {
  [[ -n ${server_pid:-} ]] && kill "$server_pid" 2>/dev/null || true
}

serve() { # cert-name port
  openssl s_server -quiet -accept "$2" -cert "$BATS_FILE_TMPDIR/$1.pem" -key "$BATS_FILE_TMPDIR/$1.key" -www \
    >/dev/null 2>&1 &
  server_pid=$!
  wait_for_port "$2"
}

@test "a certificate with 90 days left is OK" {
  run "$BIN/certcheck.sh" "$BATS_FILE_TMPDIR/valid.pem"
  [ "$status" -eq 0 ]
  [[ $output == *"OK "* ]]
  [[ $output =~ (89|90) ]]
}

@test "20 days left is a WARNING with the default 30-day threshold" {
  run "$BIN/certcheck.sh" "$BATS_FILE_TMPDIR/warn.pem"
  [ "$status" -eq 1 ]
  [[ $output == *"WARNING"*"expires in under 30 days"* ]]
}

@test "thresholds are configurable" {
  run "$BIN/certcheck.sh" -w 10 -c 5 "$BATS_FILE_TMPDIR/warn.pem"
  [ "$status" -eq 0 ]
}

@test "3 days left is CRITICAL" {
  run "$BIN/certcheck.sh" "$BATS_FILE_TMPDIR/soon.pem"
  [ "$status" -eq 2 ]
  [[ $output == *"CRITICAL"*"expires in under 7 days"* ]]
}

@test "an expired certificate is CRITICAL with negative days" {
  run "$BIN/certcheck.sh" "$BATS_FILE_TMPDIR/expired.pem"
  [ "$status" -eq 2 ]
  [[ $output == *"expired"* ]]
  [[ $output =~ -[0-9]{3,} ]]
  [[ $output == *"2020-02-01"* ]]
}

@test "the worst result decides the exit status" {
  run "$BIN/certcheck.sh" "$BATS_FILE_TMPDIR/valid.pem" "$BATS_FILE_TMPDIR/warn.pem" "$BATS_FILE_TMPDIR/expired.pem"
  [ "$status" -eq 2 ]
  [ "${#lines[@]}" -eq 4 ]   # header + 3 targets
}

@test "a file that is not a certificate is CRITICAL" {
  run "$BIN/certcheck.sh" "$BATS_FILE_TMPDIR/junk.pem"
  [ "$status" -eq 2 ]
  [[ $output == *"not a PEM certificate"* ]]
}

@test "JSON output has one object per target" {
  run "$BIN/certcheck.sh" -j "$BATS_FILE_TMPDIR/valid.pem" "$BATS_FILE_TMPDIR/soon.pem"
  [ "$status" -eq 2 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ ${lines[0]} == '{"status":"OK"'* ]]
  [[ ${lines[1]} == *'"status":"CRITICAL"'*'"subject":"localhost"'* ]]
}

@test "checks a live TLS server" {
  port=$(free_port)
  serve valid "$port"
  run "$BIN/certcheck.sh" "localhost:$port"
  [ "$status" -eq 0 ]
  [[ $output == *"OK"*"localhost:$port"* ]]
}

@test "a server whose certificate does not cover the host name is CRITICAL" {
  port=$(free_port)
  serve other "$port"
  run "$BIN/certcheck.sh" "localhost:$port"
  [ "$status" -eq 2 ]
  [[ $output == *"certificate does not cover localhost"* ]]
}

@test "the SNI name can be set when checking by IP" {
  port=$(free_port)
  serve other "$port"
  run "$BIN/certcheck.sh" -n other.example "127.0.0.1:$port"
  [ "$status" -eq 0 ]
}

@test "a port with nothing listening is CRITICAL, not a hang" {
  run "$BIN/certcheck.sh" -t 2 "127.0.0.1:$(free_port)"
  [ "$status" -eq 2 ]
  [[ $output == *"unreachable"* ]]
}

@test "usage errors exit 3" {
  run "$BIN/certcheck.sh"
  [ "$status" -eq 3 ]
  run "$BIN/certcheck.sh" -w 5 -c 10 x.pem
  [ "$status" -eq 3 ]
  run "$BIN/certcheck.sh" -w soon x.pem
  [ "$status" -eq 3 ]
}
