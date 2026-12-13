#!/usr/bin/env bash
set -euo pipefail

# Only a disposable backend checkout may be cleaned.
[[ -n ${GITHUB_WORKSPACE:-} && $PWD == "$GITHUB_WORKSPACE/backend" && -f mix.exs ]]
[[ ! -L _build && ! -L _build/test ]] || exit 1
summary=${GITHUB_STEP_SUMMARY:-/dev/stdout}
timed() {
  local start=$SECONDS
  "$@" || return 1
  echo "$1 $2 took $((SECONDS-start))s" >> "$summary"
}
prepare() {
  timed mix deps.get --check-locked && timed mix deps.loadpaths
}
state=miss
if [[ ${CACHE_RESTORE_OUTCOME:-} == failure ]]; then
  state=restore-failed
elif [[ ${CACHE_RESTORE_OUTCOME:-} == success && ${CACHE_HIT:-} == true ]]; then
  if timed python3 ../tools/ci/cache_manifest.py check; then
    if prepare; then
      echo 'Cache verified and reused' >> "$summary"
      exit 0
    fi
    state=cached-preparation-failed
  else
    state=manifest-rejected
  fi
fi
echo "Cache $state. Building cleanly." >> "$summary"
rm -rf -- deps _build/test _build/ci-dependency-cache.json
prepare
