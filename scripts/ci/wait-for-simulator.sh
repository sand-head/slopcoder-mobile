#!/bin/bash
# Wait until a simulated device has finished booting, booting it if need be.
#
#     wait-for-simulator.sh UDID
#
# Exits 0 once it is up. A hosted runner's simulator service is not always
# steady: a boot can hang or the device can die under it. So this gives it three
# goes, each capped at three minutes, shutting it down between them, and exits 1
# if it never came up. That is the simulator's failure, not the app's; the caller
# decides what to make of it.
set -uo pipefail
udid="${1:?usage: wait-for-simulator.sh UDID}"

# macOS has no timeout(1); perl's alarm does the same, and perl is always there.
within() { local seconds="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"; }

for try in 1 2 3; do
  # bootstatus -b boots the device if it is not booted, then waits.
  if within 180 xcrun simctl bootstatus "$udid" -b; then
    exit 0
  fi
  echo "The simulator did not boot (go $try of 3); starting it over."
  xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true
  sleep 10
done
exit 1
