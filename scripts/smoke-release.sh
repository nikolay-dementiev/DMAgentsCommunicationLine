#!/bin/bash
# Unpacks the archive of a release, runs its service on a new store and sends one message.
# Nothing outside a temporary folder is written. Usage: smoke-release.sh <archive>
# COMMLINE_RUN_WITH runs each program through a command, for example "arch -x86_64".
set -euo pipefail

[ "$#" -eq 1 ] || { echo "usage: $0 <archive>" >&2; exit 2; }
# A short path: the path of a socket has a limit.
work=$(mktemp -d /tmp/cl-smoke.XXXXXX)
service=""
finish() {
  if [ -n "$service" ]; then
    kill "$service" 2>/dev/null || true
    wait "$service" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap finish EXIT

tar -xzf "$1" -C "$work"
folder=$(echo "$work"/commline-*-macos)
read -r -a through <<<"${COMMLINE_RUN_WITH:-}"
run() {
  local program=$1
  shift
  ${through[@]+"${through[@]}"} "$folder/$program" "$@"
}

# Without the exec the process to stop would be a shell around the service.
(exec ${through[@]+"${through[@]}"} "$folder/commline-service" "$work/store") &
service=$!
for _ in $(seq 1 200); do
  [ -S "$work/store/commline.sock" ] && break
  kill -0 "$service" 2>/dev/null || { echo "the service ended" >&2; exit 1; }
  sleep 0.1
done

umask 077
as() {
  local token=$1
  shift
  run commline --store "$work/store" --token-file "$token" "$@"
}
run commline --store "$work/store" owner init --token-out "$work/owner" >/dev/null
for agent in writer reader; do
  as "$work/owner" principal create --family smoke --role agent --name "$agent" |
    cut -f1 >"$work/$agent.id"
  as "$work/owner" credential issue "$(cat "$work/$agent.id")" --token-out "$work/$agent" >/dev/null
done
as "$work/writer" send --to "$(cat "$work/reader.id")" --subject smoke --body "it works" >"$work/sent"
message=$(as "$work/reader" inbox | head -1 | cut -f1)
as "$work/reader" read "$message" | grep -qF "it works" ||
  { echo "the message was not read back" >&2; exit 1; }
run agent-mail --version
echo "smoke test passed"
