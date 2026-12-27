#!/bin/bash
# Starts a new iPhone simulator, waits until it is ready and prints its ID. Used by CI. Delete the simulator afterwards.
# It runs the iOS version the app was built with, if that version has this phone, or else the newest one that has it.
#
# The first start of a phone keeps a CI machine busy for about three minutes after the phone calls itself ready, and
# everything beside it crawls. So CI keeps the files of a phone that has been through it:
#   start-simulator.sh --name            names the phone, its system and this script
#   start-simulator.sh --prepare <file>  starts a new phone, waits until it is quiet, and packs its files
#   start-simulator.sh [<file>]          starts a new phone, with these files if they are there
set -euo pipefail
model='iPhone 17'
sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
runtime=$(xcrun simctl list runtimes -j | jq -r --arg sdk "$sdk" --arg phone "$model" '
  [.runtimes[] | select(.isAvailable and .platform == "iOS" and any(.supportedDeviceTypes[]; .name == $phone))]
  | sort_by(.version | split(".") | map(tonumber))
  | (map(select(.version == $sdk or (.version | startswith($sdk + ".")))) + [last])[0] | select(.) | "\(.identifier) \(.buildversion)"')
if [ -z "$runtime" ]; then
  echo "No installed iOS simulator system has the $model." >&2
  exit 1
fi
read -r system build <<< "$runtime"
if [ "${1-}" = --name ]; then
  echo "${model// /-}-$build-$(shasum -a 256 "$0" | cut -c 1-12)"
  exit
fi
echo "Built with the iOS $sdk SDK, running on ${system##*.}" >&2
phone=$(xcrun simctl create ci "$model" "$system")
files=$(dirname "$(xcrun simctl list devices -j | jq -r --arg id "$phone" '.devices[][] | select(.udid == $id).dataPath')")

# The processor seconds that the running processes of the phone have used.
used() {
  ps -axo pid=,ppid=,time= | awk -v root="$(pgrep -f "launchd_sim .*$phone")" '
    $1 == root || $2 == root { n = split($3, part, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + part[i]; sum += s }
    END { print int(sum) }'
}

if [ "${1-}" = --prepare ]; then
  xcrun simctl bootstatus "$phone" -b >&2
  # Quiet: for a minute less than one processor is busy with the phone. What isn't done after eight minutes is left out.
  before=$(used) quiet=0
  for _ in {1..48}; do
    sleep 10
    now=$(used)
    echo "The phone used $((now - before)) processor seconds in ten" >&2
    if [ $((now - before)) -lt 10 ]; then quiet=$((quiet + 1)); else quiet=0; fi
    if [ "$quiet" -eq 6 ]; then break; fi
    before=$now
  done
  xcrun simctl shutdown "$phone"
  # The system's own tar keeps the extended attributes.
  /usr/bin/tar -cf "$2" -C "$files" data
  xcrun simctl delete "$phone"
  exit
fi

if [ -f "${1-}" ]; then
  rm -rf "$files/data"
  /usr/bin/tar -xf "$1" -C "$files"
fi
xcrun simctl bootstatus "$phone" -b >&2
echo "$phone"
