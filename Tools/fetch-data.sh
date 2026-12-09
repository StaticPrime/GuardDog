#!/bin/bash
# Downloads the offline data GuardDog is built with into Data/, which Git ignores, as each source's license asks it to
# be kept apart. The Release workflow runs it before building, so every release ships with fresh data.
#
#   Tools/fetch-data.sh
#
# GuardDog doesn't use any offline data yet, so for now it only makes the folder.
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p Data
echo "fetch-data: GuardDog uses no offline data yet; Data/ is ready for it."
