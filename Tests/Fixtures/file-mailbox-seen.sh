#!/bin/bash
#
# Reference script of the file mailbox, kept as a test fixture: marks the mail of a role as read
# by storing the line of the newest header addressed to it.
#
#   mail-seen.sh <ALPHA|BETA>

set -u

MAILBOX="${REFERENCE_MAILBOX:?}" # FIXTURE: the path comes from the environment
STATE_DIR="${REFERENCE_STATE_DIR:?}" # FIXTURE: the path comes from the environment

ROLE="${1:-}"
case "$ROLE" in
    ALPHA | BETA) ;;
    *)
        echo "usage: mail-seen.sh <ALPHA|BETA>" >&2
        exit 2
        ;;
esac

mkdir -p "$STATE_DIR" || exit 2
LINE="$(grep -nE "^## .*-> ${ROLE}:" "$MAILBOX" 2>/dev/null | tail -1 | cut -d: -f1)"
echo "${LINE:-0}" > "$STATE_DIR/$ROLE.seen"
echo "mail-seen: ${ROLE} has read up to line ${LINE:-0} of MAILBOX.md."
