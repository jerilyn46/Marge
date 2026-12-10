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

echo "Step 2/3: wait for indexes to be READY"
if [[ $DO_IT == 1 ]]; then
  for _ in $(seq 1 60); do
    out="$("$FIREBASE" firestore:indexes --project "$PROJECT" 2>/dev/null || true)"
    if ! echo "$out" | grep -q "CREATING"; then echo "indexes ready"; break; fi
    echo "still creating…"; sleep 30
  done
else
  echo "+ (poll) $FIREBASE firestore:indexes --project $PROJECT   until no index is CREATING"
fi

echo "Step 3/3: deploy rules + functions"
run "$FIREBASE" deploy --project "$PROJECT" --only firestore:rules,functions

[[ $DO_IT == 1 ]] || echo "(dry run — nothing deployed; re-run with --yes after approval)"
