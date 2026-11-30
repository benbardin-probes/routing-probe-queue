#!/usr/bin/env bash
# Posts the routing check's decision on a pull request's head, as the routing
# App: dismisses the App's earlier approvals, posts the check run, updates its
# comment on the pull request and, when decide.sh says so, approves the head.
#
# Env:
#   GH_TOKEN      the App's installation token
#   REPO, PR      the repository (OWNER/REPO) and the pull request's number
#   HEAD_SHA      the commit the model judged
#   APP_SLUG      the App's slug, which names its approvals
#   CHECK_NAME    the check run's name, which the ruleset requires
#   RUN_URL       this workflow run, for the check run's details link
#   APPROVE       decide.sh's decision: true approves, anything else doesn't
#   SUMMARY_FILE  the check run's summary, which decide.sh wrote
#   COMMENT_FILE  the comment that says why, which decide.sh wrote
# Needs gh and jq.
set -euo pipefail
: "${REPO:?}" "${PR:?}" "${HEAD_SHA:?}" "${APP_SLUG:?}" "${CHECK_NAME:?}" "${SUMMARY_FILE:?}" "${COMMENT_FILE:?}"
export BOT="${APP_SLUG}[bot]"
# The App keeps one comment on each pull request, and finds it by this marker.
export MARKER="<!-- review-routing -->"

if [ "${APPROVE:-}" = true ]; then
  title="Self review permitted"
else
  title="Peer review required"
fi
approval="**Administrative approval, not a code review.** The routing check permits self review for this commit only, and the routing App's comment on this pull request says why."

# fail MESSAGE: reports what failed and what state it left, then stops.
fail() {
  echo "::error::$1"
  echo "**Routing failed:** $1" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 1
}

# Dismiss first: until the check run is posted, a new head can't merge, and once
# it is, only an approval of this head may remain. If listing or dismissing the
# App's approvals fails, the script stops before posting, since an undismissed
# approval would satisfy the ruleset.
# shellcheck disable=SC2016 # jq expands $ENV.BOT.
ids=$(gh api --paginate "repos/$REPO/pulls/$PR/reviews" \
        --jq '.[] | select(.user.login == $ENV.BOT and .state == "APPROVED") | .id') \
  || fail "Couldn't list the App's approvals, so no check run was posted on $HEAD_SHA. The pull request stays blocked until it's routed again."
for id in $ids; do
  gh api -X PUT "repos/$REPO/pulls/$PR/reviews/$id/dismissals" \
    -f message="The routing check judges each new head anew." -f event=DISMISS >/dev/null \
    || fail "Couldn't dismiss the App's approval $id, so no check run was posted on $HEAD_SHA. The pull request stays blocked until it's routed again."
  echo "Dismissed the App's approval $id"
done

jq -n --arg name "$CHECK_NAME" --arg head "$HEAD_SHA" --arg url "${RUN_URL:-}" \
      --arg title "$title" --rawfile summary "$SUMMARY_FILE" \
  '{name: $name, head_sha: $head, status: "completed", conclusion: "success",
    details_url: $url, output: {title: $title, summary: $summary}}' \
  | gh api -X POST "repos/$REPO/check-runs" --input - >/dev/null \
  || fail "Couldn't post \"$CHECK_NAME\" on $HEAD_SHA. The pull request stays blocked until it's routed again."
echo "Posted \"$CHECK_NAME\" on $HEAD_SHA: $title"

# The comment only informs, so a failure to update it warns and goes on. It
# names the commit it judged, so a stale comment doesn't pass for a new one.
# shellcheck disable=SC2016 # jq expands $ENV.BOT and $ENV.MARKER.
if ids=$(gh api --paginate "repos/$REPO/issues/$PR/comments" \
           --jq '.[] | select(.user.login == $ENV.BOT and (.body | startswith($ENV.MARKER))) | .id'); then
  read -r id <<<"$ids" || :
  body=$(jq -n --arg marker "$MARKER" --rawfile comment "$COMMENT_FILE" '{body: ($marker + "\n" + $comment)}')
  if [ -n "$id" ]; then
    gh api -X PATCH "repos/$REPO/issues/comments/$id" --input - <<<"$body" >/dev/null \
      && echo "Updated the comment $id" \
      || echo "::warning::Couldn't update the routing comment $id. The check run says why."
  else
    gh api -X POST "repos/$REPO/issues/$PR/comments" --input - <<<"$body" >/dev/null \
      && echo "Commented on the pull request" \
      || echo "::warning::Couldn't comment on the pull request. The check run says why."
  fi
else
  echo "::warning::Couldn't list the pull request's comments, so the routing comment wasn't updated. The check run says why."
fi

# Approving with commit_id fails if the head has moved since the model judged it.
if [ "${APPROVE:-}" = true ]; then
  jq -n --arg head "$HEAD_SHA" --arg body "$approval" \
    '{commit_id: $head, event: "APPROVE", body: $body}' \
    | gh api -X POST "repos/$REPO/pulls/$PR/reviews" --input - >/dev/null \
    || fail "Posted \"Self review permitted\" on $HEAD_SHA, but couldn't approve it. The pull request stays blocked until it's routed again."
  echo "Approved $HEAD_SHA"
fi
