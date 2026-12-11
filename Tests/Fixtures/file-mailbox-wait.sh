#!/bin/bash
#
# Reference script of the file mailbox, kept as a test fixture: waits for mail of a role and ends
# when there is some.
#
#   mail-wait.sh <ROLE>                  wait until an entry addressed to ROLE is newer than the
#                                        last one ROLE marked as read; then print its header, exit 0
#   mail-wait.sh --running <ROLE>        exit 0 if a waiter for ROLE is running, 1 if not
#
# One waiter per role: a second one started while the first runs ends at once with status 3.

set -u

MAILBOX="${REFERENCE_MAILBOX:?}" # FIXTURE: the path comes from the environment
STATE_DIR="${REFERENCE_STATE_DIR:?}" # FIXTURE: the path comes from the environment

usage() {
    echo "usage: mail-wait.sh [--running] <ALPHA|BETA>" >&2
    exit 2
}

valid_role() {
    case "$1" in
        ALPHA | BETA) return 0 ;;
    esac
    return 1
}

RUNNING_ONLY=0
if [ "${1:-}" = "--running" ]; then
    RUNNING_ONLY=1
    shift
fi
ROLE="${1:-}"
valid_role "$ROLE" || usage

LOCK="$STATE_DIR/$ROLE.waiter.pid"

waiter_alive() {
    [ -f "$LOCK" ] || return 1
    local pid
    pid="$(cat "$LOCK" 2>/dev/null)"
    case "$pid" in
        '' | *[!0-9]*) return 1 ;;
    esac
    kill -0 "$pid" 2>/dev/null
}

if [ "$RUNNING_ONLY" -eq 1 ]; then
    waiter_alive
    exit $?
fi

mkdir -p "$STATE_DIR" || exit 2
if waiter_alive; then
    exit 3
fi
echo "$$" > "$LOCK"
trap 'rm -f "$LOCK"' EXIT

# The line of the newest header addressed to ROLE, or 0 when there is none.
newest() {
    local line
    line="$(grep -nE "^## .*-> ${ROLE}:" "$MAILBOX" 2>/dev/null | tail -1 | cut -d: -f1)"
    echo "${line:-0}"
}

while true; do
    SEEN="$(cat "$STATE_DIR/$ROLE.seen" 2>/dev/null)"
    case "$SEEN" in
        '' | *[!0-9]*) SEEN=0 ;;
    esac
    LINE="$(newest)"
    if [ "$LINE" -gt "$SEEN" ]; then
        echo "MAIL for ${ROLE}: $(sed -n "${LINE}p" "$MAILBOX" | sed 's/^## //'). Read your mail."
        exit 0
    fi
    sleep "${REFERENCE_POLL:-10}" # FIXTURE: the polling interval is adjustable
done
