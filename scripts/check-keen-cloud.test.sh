#!/usr/bin/env bash
# Tests check-keen-cloud.sh against a local web server that gives one prepared answer after another.
# Reaches nothing outside this computer. Usage: check-keen-cloud.test.sh
set -u

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d) || exit 2
server=""
cleanup() {
  [ -n "$server" ] && kill "$server" 2> /dev/null
  rm -rf "$work"
}
trap cleanup EXIT

# Each request takes the next file of answers/ (1, 2, …; the last one repeats): line 1 the HTTP
# status, the rest the body.
cat > "$work/server.py" << 'PY'
import http.server
import pathlib
import sys

work = pathlib.Path(sys.argv[1])


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        count = work / "count"
        n = int(count.read_text()) + 1
        count.write_text(str(n))
        answers = sorted((work / "answers").iterdir(), key=lambda p: int(p.name))
        status, _, body = answers[min(n, len(answers)) - 1].read_text().partition("\n")
        self.send_response(int(status))
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *args):
        pass


httpd = http.server.HTTPServer(("127.0.0.1", 0), Handler)
(work / "port.tmp").write_text(str(httpd.server_port))
(work / "port.tmp").rename(work / "port")
httpd.serve_forever()
PY
echo 0 > "$work/count"
mkdir "$work/answers"
python3 -I "$work/server.py" "$work" &
server=$!
for _ in $(seq 1 100); do
  [ -f "$work/port" ] && break
  sleep 0.1
done
[ -f "$work/port" ] || { echo "✗ the test server didn't start"; exit 2; }
address="http://127.0.0.1:$(cat "$work/port")/readyz"

failed=0
# check <name> <expected exit> <expected looks> <expected words> <address> <answer>...
check() {
  local name=$1 want_exit=$2 want_looks=$3 words=$4 url=$5 out got looks i=1
  shift 5
  rm -f "$work/answers"/*
  for answer in "$@"; do
    printf '%s' "$answer" > "$work/answers/$i"
    i=$((i + 1))
  done
  echo 0 > "$work/count"
  out=$(CHECK_TRIES=3 CHECK_WAIT=0 bash "$here/check-keen-cloud.sh" "$url")
  got=$?
  looks=$(cat "$work/count")
  if [ "$got" = "$want_exit" ] && [ "$looks" = "$want_looks" ] && [[ "$out" == *"$words"* && "$out" != *planted* ]]; then
    echo "✓ $name"
  else
    echo "✗ $name: exit $got (want $want_exit), $looks looks (want $want_looks), said:"
    echo "$out"
    failed=1
  fi
}

ready=$'200\n{"status":"ready"}'
stale=$'503\n{"status":"not_ready","code":"reconciliation_stale"}'
no_mail=$'503\n{"status":"not_ready","code":"mail_failing"}'
error=$'500\n{"error":"Internal server error"}'

check "ready passes at the first look" 0 1 "its five-minute check is current" "$address" "$ready"
for code in provisioning_paused policy_unconfigured inventory_incomplete blocking_drift; do
  check "$code is not an outage" 0 1 "($code), which is not an outage" "$address" \
    $'503\n{"status":"not_ready","code":"'"$code"'"}'
done
check "a stale check fails after every look" 1 3 \
  "::error title=Keen Cloud needs a look::Keen Cloud answers, but its five-minute check is out of date. Looked 3 times." \
  "$address" "$stale"
check "mail that isn't going out fails after every look" 1 3 \
  "::error title=Keen Cloud needs a look::Keen Cloud answers, but its own mail isn't going out. Looked 3 times." \
  "$address" "$no_mail"
check "mail that goes out again by the second look passes" 0 2 "its five-minute check is current" "$address" "$no_mail" "$ready"
check "an error fails" 1 3 "answered with an error (HTTP 500)" "$address" "$error"
check "an error that says ready fails" 1 3 "answered with an error (HTTP 500)" "$address" $'500\n{"status":"ready"}'
check "one bad answer and then a good one passes" 0 2 "its five-minute check is current" "$address" "$error" "$ready"
check "a page that isn't Keen's fails" 1 3 "answered with an error (HTTP 200)" "$address" $'200\n<html>parked</html>'
check "a 200 that says not ready fails" 1 3 "answered with an error (HTTP 200)" "$address" \
  $'200\n{"status":"not_ready","code":"provisioning_paused"}'
check "a 503 with no code fails" 1 3 "answered with an error (HTTP 503)" "$address" $'503\n{"status":"not_ready"}'
check "a 503 with no body fails" 1 3 "answered with an error (HTTP 503)" "$address" $'503\n'
check "a 503 that doesn't say not ready fails" 1 3 "answered with an error (HTTP 503)" "$address" \
  $'503\n{"status":"broken","code":"provisioning_paused"}'
check "a 503 whose code isn't text fails" 1 3 "answered with an error (HTTP 503)" "$address" \
  $'503\n{"status":"not_ready","code":{}}'
check "a code with a second line fails and isn't printed" 1 3 "answered with an error (HTTP 503)" "$address" \
  $'503\n{"status":"not_ready","code":"provisioning_paused\\n::notice::planted"}'
check "a ready answer with more JSON after it fails" 1 3 "answered with an error (HTTP 200)" "$address" \
  $'200\n{"status":"ready"}\n{}'
check "JSON that isn't an object fails" 1 3 "answered with an error (HTTP 200)" "$address" $'200\n["ready"]'
check "no answer fails" 1 0 "Keen Cloud didn't answer." "http://127.0.0.1:1/readyz" "$ready"

[ "$failed" = 0 ] && echo "all passed"
exit "$failed"
