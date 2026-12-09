#!/bin/bash
# Downloads the offline data GuardDog is built with, and turns it into the forms GuardDog reads. Git keeps none of it:
# the Release workflow runs this before building, so every release ships with fresh data.
#
#   Tools/fetch-data.sh
#
# Data/App/ goes into the app; Data/Common/ into the app and its network filter.
#
#   geo.dat                  where addresses are: the countries in DB-IP's "IP to City Lite" (CC BY 4.0, "IP geolocation
#                            by DB-IP", https://db-ip.com) and IPtoASN's networks (PDDL, https://iptoasn.com)
#   places.dat               the towns and cities addresses are in, and where in them: DB-IP's "IP to City Lite" again
#   public_suffix_list.dat   the Public Suffix List (MPL-2.0, https://publicsuffix.org)
#
# Without them GuardDog still works; it shows no countries or towns, and works out domains from a short built-in list.
# (The map itself is Apple Maps'.)
set -euo pipefail

cd "$(dirname "$0")/.."
root=$(pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p Data/App Data/Common

fetch() { # url file
  echo "fetch-data: $1"
  curl --fail --silent --show-error --location --retry 3 --max-time 300 -o "$2" "$1"
}

# DB-IP publishes a file each month (the city list is about 85 MB, 650 MB unpacked); early in a month this month's may
# not be out yet.
month=$(date -u +%Y-%m)
previous=$(date -u -v-1m +%Y-%m 2>/dev/null || date -u -d "-1 month" +%Y-%m)
if ! fetch "https://download.db-ip.com/free/dbip-city-lite-$month.csv.gz" "$work/dbip.csv.gz"; then
  fetch "https://download.db-ip.com/free/dbip-city-lite-$previous.csv.gz" "$work/dbip.csv.gz"
fi
fetch "https://iptoasn.com/data/ip2asn-combined.tsv.gz" "$work/ip2asn.tsv.gz"
fetch "https://publicsuffix.org/list/public_suffix_list.dat" "$work/public_suffix_list.dat"

gunzip "$work/dbip.csv.gz" "$work/ip2asn.tsv.gz"
grep -q "^com$" "$work/public_suffix_list.dat" || { echo "fetch-data: the Public Suffix List looks wrong" >&2; exit 1; }

swift build --package-path "$root/Packages/GuardDogKit" -c release --product guarddog-data >/dev/null
tool="$(swift build --package-path "$root/Packages/GuardDogKit" -c release --show-bin-path)/guarddog-data"
"$tool" geo "$work/dbip.csv" "$work/ip2asn.tsv" "$root/Data/App/geo.dat"
"$tool" places "$work/dbip.csv" "$root/Data/App/places.dat"
cp "$work/public_suffix_list.dat" "$root/Data/Common/public_suffix_list.dat"
echo "fetch-data: done"
