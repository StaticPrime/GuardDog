#!/bin/bash
# Shows GuardDog's log messages: the app's, the helper's and the network filter's, and what macOS's system extension
# and network extension services say about GuardDog. Control-C stops.
#
#   Tools/logs.sh               new messages, as they happen
#   Tools/logs.sh --last 10m    the messages of the last 10 minutes (or 30s, 2h, …) instead
set -euo pipefail

PREDICATE='subsystem BEGINSWITH "com.pugglesoft.GuardDog"
    OR (process IN {"sysextd", "nesessionmanager"} AND eventMessage CONTAINS[c] "com.pugglesoft.GuardDog")'
case "${1:-}" in
    "") exec log stream --level debug --style compact --predicate "$PREDICATE" ;;
    --last) exec log show --last "${2:-10m}" --info --debug --style compact --predicate "$PREDICATE" ;;
    *) echo "logs: unknown argument \"$1\". Use --last 10m, or nothing." >&2; exit 1 ;;
esac
