#!/bin/bash
# Runs a build for GitHub Actions: its errors become annotations on the lines they're about.
set -o pipefail
"$@" 2>&1 | tee "$RUNNER_TEMP/log.txt" | grep -vE '^    |^$' | tail -n 400
code=${PIPESTATUS[0]}
[ "$code" = 0 ] && exit 0
grep -E '^(.+:[0-9]+:[0-9]+: error: |.*error: |FAILED)' "$RUNNER_TEMP/log.txt" | awk '!seen[$0]++' \
  | sed -E -e "s|^$GITHUB_WORKSPACE/||" -e 's|^(.+):([0-9]+):([0-9]+): error: (.*)|::error file=\1,line=\2,col=\3::\4|' -e '/^::error/!s|^|::error::|' > "$RUNNER_TEMP/errors.txt"
[ -s "$RUNNER_TEMP/errors.txt" ] || tail -n 5 "$RUNNER_TEMP/log.txt" | sed 's|^|::error::|' > "$RUNNER_TEMP/errors.txt"
head -n 10 "$RUNNER_TEMP/errors.txt"
exit "$code"
