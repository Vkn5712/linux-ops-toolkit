# Shared by the .bats files.
BIN="$BATS_TEST_DIRNAME/../bin"
FIXTURES="$BATS_TEST_DIRNAME/fixtures"
export MSYS_NO_PATHCONV=1   # Git Bash on Windows would rewrite -subj "/CN=..." into a path

# wait_for_port PORT: up to 5 s for something to listen on 127.0.0.1:PORT.
wait_for_port() {
  local i
  for i in $(seq 1 50); do
    (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}

# A port nothing listens on (best effort).
free_port() { echo $(( 20000 + RANDOM % 20000 )); }
