#!/usr/bin/env bash
# Opens Keen Cloud's public status page and fails when something is wrong with it.
# Usage: check-keen-cloud.sh [address]
#
# .github/workflows/keen-cloud-check.yml runs it every half hour, from outside Keen Cloud, and
# GitHub emails the owner when the run fails. Keen Cloud mails by itself when its five-minute check
# stops, but it can't mail when its service or its database is down, so this looks from outside.
#
# It fails when the page doesn't answer, answers anything but its own JSON, or says that the
# five-minute check is out of date (`reconciliation_stale`). The page can also say that new servers
# are not on offer (503, "not_ready", another code): the service and its database answered, so
# that passes. Some of those codes hide a stale check; Keen Cloud's own mail covers that case.
#
# It looks up to CHECK_TRIES times (4), CHECK_WAIT seconds apart (60), and stops at the first good
# answer, so a restart or a deploy that takes a minute sends no mail.
set -u

url=${1:-https://provisioning-api.thekeen.app/readyz}
tries=${CHECK_TRIES:-4}
wait_s=${CHECK_WAIT:-60}

body=$(mktemp) || exit 2
trap 'rm -f "$body"' EXIT

# Prints one line on what the page said; returns 0 when Keen Cloud is fine.
look() {
  local http status code
  : > "$body"
  if ! http=$(curl -sS --max-time 20 -o "$body" -w '%{http_code}' "$url" 2> /dev/null); then
    echo "Keen Cloud didn't answer."
    return 1
  fi
  status=$(jq -r 'if type == "object" then (.status // "") else "" end' "$body" 2> /dev/null) || status=""
  code=$(jq -r 'if type == "object" then (.code // "") else "" end' "$body" 2> /dev/null) || code=""
  if [ "$http" = 200 ] && [ "$status" = ready ]; then
    echo "Keen Cloud answers, and its five-minute check is current."
    return 0
  fi
  if [ "$http" = 503 ] && [ "$status" = not_ready ] && [ -n "$code" ]; then
    if [ "$code" = reconciliation_stale ]; then
      echo "Keen Cloud answers, but its five-minute check is out of date."
      return 1
    fi
    echo "Keen Cloud answers. New servers are not on offer right now ($code), which is not an outage."
    return 0
  fi
  echo "Keen Cloud answered with an error (HTTP $http). Its database may be down."
  return 1
}

n=1
while :; do
  if said=$(look); then
    echo "$said"
    exit 0
  fi
  echo "Look $n of $tries: $said"
  [ "$n" -ge "$tries" ] && break
  n=$((n + 1))
  sleep "$wait_s"
done

echo "::error title=Keen Cloud needs a look::$said Looked $tries times."
exit 1
