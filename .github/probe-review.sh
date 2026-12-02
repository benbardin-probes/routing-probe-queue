#!/usr/bin/env bash
# Probe only. Env: GH_TOKEN, BOT, REPO, PR, ACTION. Reports every API response
# as a notice annotation, so the result shows without downloading logs.
set -uo pipefail
note() { echo "::notice title=$1::$(printf '%s' "$2" | tr '\n' ' ' | cut -c1-900)"; }

head=$(gh api "repos/$REPO/pulls/$PR" --jq .head.sha)
note "head" "$head as $BOT"

if [ "$ACTION" = DISMISS ]; then
  id=$(gh api --paginate "repos/$REPO/pulls/$PR/reviews" \
         --jq '[.[] | select(.user.login == env.BOT and (.state == "CHANGES_REQUESTED" or .state == "APPROVED"))] | last | .id // empty')
  note "review to dismiss" "${id:-none}"
  [ -n "$id" ] || exit 1
  out=$(gh api -X PUT "repos/$REPO/pulls/$PR/reviews/$id/dismissals" \
          -f message="Probe: $BOT dismisses its own review." -f event=DISMISS 2>&1)
  rc=$?
  note "dismiss rc=$rc" "$(jq -c '{id, state, user: .user.login} ' <<<"$out" 2>/dev/null || echo "$out")"
  exit $rc
fi

out=$(jq -n --arg head "$head" --arg event "$ACTION" --arg body "Probe: $BOT posts $ACTION on $head." \
        '{commit_id: $head, event: $event, body: $body}' \
      | gh api -X POST "repos/$REPO/pulls/$PR/reviews" --input - 2>&1)
rc=$?
note "review rc=$rc" "$(jq -c '{id, state, user: .user.login, commit_id}' <<<"$out" 2>/dev/null || echo "$out")"
exit $rc
