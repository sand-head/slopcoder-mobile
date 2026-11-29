#!/bin/bash
# Make xcodebuild's output readable in a CI log, and keep all of it.
#
#     xcodebuild … 2>&1 | format-xcodebuild.sh build/logs/test.log
#
# The whole output goes to the file named, which CI keeps as an artifact. What is
# shown is xcbeautify's summary — with errors and failed tests as annotations on
# the run — when the runner has xcbeautify, and the raw output when it does not.
# The caller's pipefail carries xcodebuild's exit status past this.
set -uo pipefail
log="${1:?usage: format-xcodebuild.sh LOG}"
mkdir -p "$(dirname "$log")"
if command -v xcbeautify > /dev/null; then
  tee "$log" | xcbeautify --renderer github-actions --disable-logging
else
  tee "$log"
fi
