#!/usr/bin/env bash
# Deploy the friends backend to marge-online IN THE REQUIRED ORDER: indexes first,
# wait until no index is CREATING, then rules + functions.
#
# Why indexes first: deleteOnlineData on this branch no longer *depends* on the
# blocks.uid collection-group index (it uses the users/{uid}/blockedBy reverse
# index), but the invite/tombstone/IP-bucket sweeps use timestamp-range queries
# backed by the TTL field overrides. Indexes first means nothing runs against a
# missing index.
#
# Dry run by default (prints the plan). Pass --yes to actually deploy.
# Do NOT run with --yes until Jerilyn approves the backend deploy.
set -euo pipefail
cd "$(dirname "$0")/../.."
PROJECT="${PROJECT:-marge-online}"
FIREBASE="${FIREBASE:-$HOME/.local/bin/firebase}"
DO_IT=0
[[ "${1:-}" == "--yes" ]] && DO_IT=1

run() {
  echo "+ $*"
  if [[ $DO_IT == 1 ]]; then "$@"; fi
}

echo "== Friends backend deploy plan for $PROJECT ($(git rev-parse --short HEAD)) =="
echo "Step 1/3: deploy Firestore indexes (composite + field overrides incl. TTL)"
run "$FIREBASE" deploy --project "$PROJECT" --only firestore:indexes

echo "Step 2/3: wait until EVERY index is built (composite, field overrides incl. collection-group, TTL)"
# The old check grepped the CLI's plain output for CREATING, but that output has
# no state at all, and even --pretty omits field-override index state, so a
# still-building collection-group index (blocks.uid) passed as ready.
# firestore-index-status.mjs reads the raw Admin API responses from the CLI's
# --debug log and also requires every index in firestore.indexes.json to be
# listed. Times out (and does NOT deploy rules/functions) after WAIT_MIN minutes.
WAIT_MIN="${WAIT_MIN:-30}"
check_indexes() {
  "$FIREBASE" --debug firestore:indexes --project "$PROJECT" 2>&1 \
    | node functions/scripts/firestore-index-status.mjs firestore.indexes.json
}
if [[ $DO_IT == 1 ]]; then
  deadline=$(( $(date +%s) + WAIT_MIN * 60 ))
  sleep 10 # let the index deploy show up in the list
  while :; do
    set +e; check_indexes; rc=$?; set -e
    if [[ $rc == 0 ]]; then break; fi
    if [[ $rc == 1 ]]; then echo "ERROR: couldn't read index state; not deploying rules/functions" >&2; exit 1; fi
    if (( $(date +%s) >= deadline )); then
      echo "ERROR: indexes still building after ${WAIT_MIN} min; not deploying rules/functions. Re-run later." >&2
      exit 1
    fi
    echo "still building; next check in 30 s"; sleep 30
  done
else
  echo "+ (poll every 30 s, up to ${WAIT_MIN} min) $FIREBASE --debug firestore:indexes --project $PROJECT | node functions/scripts/firestore-index-status.mjs"
  set +e; check_indexes; set -e   # read-only: show the current state in the dry run too
fi

echo "Step 3/3: deploy rules + functions"
run "$FIREBASE" deploy --project "$PROJECT" --only firestore:rules,functions

[[ $DO_IT == 1 ]] || echo "(dry run — nothing deployed; re-run with --yes after approval)"
