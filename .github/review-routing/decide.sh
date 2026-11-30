#!/usr/bin/env bash
# Turns the model's verdict into what post.sh does: whether the App approves
# the head, the check run's summary, and the comment that tells the pull
# request's page why. It calls no API, and the post job runs it before it mints
# the App's token.
#
# Env:
#   VERDICT_FILE  the model's verdict; may be missing or empty
#   HEAD_SHA      the commit the model judged, for the summary
#   RUN_URL       this workflow run, for the summary
#   SUMMARY_FILE  where to write the summary, which also goes to
#                 GITHUB_STEP_SUMMARY
#   COMMENT_FILE  where to write the comment
# Writes approve=true or approve=false to GITHUB_OUTPUT, the summary to
# SUMMARY_FILE and the comment to COMMENT_FILE. Prints whichever it has nowhere
# to write. Needs jq.
#
# Anything short of a valid verdict means peer review required.
set -euo pipefail

outcome="peer review required"
why=""
problem=""
parsed=false  # whether the verdict is one JSON object
verdict="${VERDICT_FILE:-/nonexistent}"

# --- The verdict -------------------------------------------------------------
# jq reads a file of several JSON values as a stream and takes its exit status
# from the last, so the file must hold exactly one object before anything else
# reads it.
if [ ! -s "$verdict" ]; then
  problem="the model's run gave no verdict"
elif ! jq -s -e 'length == 1 and (.[0] | type == "object")' "$verdict" >/dev/null 2>&1; then
  problem="the verdict isn't a single JSON object"
else
  parsed=true
  claimed=$(jq -r '.outcome // ""' "$verdict")
  case "$claimed" in
    "peer review required") ;;
    "self review permitted")
      # Self review must follow from parts that match the prompt's schema. A
      # condition may be "not examined" only when the other is "no".
      if ! jq -e '
          def condition: IN("yes", "no", "unsettled", "not examined");
          (.parts | type == "array" and length > 0)
          and (.incomplete == null or .incomplete == "")
          and all(.parts[];
                type == "object"
                and (.relied_on | condition) and (.alters | condition)
                and (if .relied_on == "not examined" then .alters == "no"
                     elif .alters == "not examined" then .relied_on == "no"
                     else true end))' "$verdict" >/dev/null 2>&1; then
        problem="the verdict permits self review, but its parts or its incomplete field don't match the prompt's schema"
      elif ! jq -e 'all(.parts[];
                (.relied_on | IN("yes", "unsettled") | not)
                or (.alters | IN("yes", "unsettled") | not))' "$verdict" >/dev/null 2>&1; then
        problem="the verdict permits self review, but one of its parts needs peer review"
      fi ;;
    *) problem="the verdict's outcome isn't one of the two the prompt allows" ;;
  esac
  [ -z "$problem" ] && outcome="$claimed"
  why=$(jq -r '.summary // "" | tostring' "$verdict")
fi
[ -n "$problem" ] && why="The routing check failed: $problem."

# --- What post.sh does -------------------------------------------------------
approve=false
[ "$outcome" = "self review permitted" ] && approve=true

if $approve; then
  title="Self review permitted"
  next="The routing App approves this commit administratively, not as a code review. By merging, you affirm that you have reviewed the change and know of nobody it would surprise ([CONTRIBUTING.md](${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}/blob/main/CONTRIBUTING.md#how-a-pull-request-is-routed))."
else
  title="Peer review required"
  next="A colleague who didn't write any part of this pull request must approve it."
fi

summary=$(
  echo "$why"
  echo
  echo "$next"
  echo
  echo "- Verdict: **$outcome**${problem:+ ($problem)}"
  echo "- Commit: \`${HEAD_SHA:-?}\`, [run](${RUN_URL:-})"
  if $parsed && jq -e '.parts | type == "array"' "$verdict" >/dev/null 2>&1; then
    echo
    echo "| Component | Relied on | Alters | What it alters |"
    echo "|---|---|---|---|"
    jq -r 'def cell: tostring | gsub("\\|"; "/") | gsub("\n"; " ");
      .parts[] | objects
      | "| \(.component // "?" | cell) | \(.relied_on // "?" | cell) | \(.alters // "?" | cell) | \(.alteration // "" | cell) |"' "$verdict"
  fi
)

# The comment, unlike the check run, notifies whoever it mentions, and the
# model's summary may echo the pull request's description. A zero-width space
# after each @ keeps it from mentioning anyone.
zwsp=$(printf '\342\200\213')
comment=$(
  echo "### $title"
  echo
  echo "${why//@/@$zwsp}"
  echo
  echo "$next"
  echo
  echo "<sub>For commit \`${HEAD_SHA:-?}\`. The routing App updates this comment on each new commit, and [the run](${RUN_URL:-}) shows the full verdict.</sub>"
)
# A check run's summary and a comment each hold at most 65535 characters, so
# cut them at 60000 bytes. A here-string, unlike a pipe, can't fail when head
# stops reading early.
summary=$(head -c 60000 <<<"$summary")
comment=$(head -c 60000 <<<"$comment")

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "approve=$approve" >>"$GITHUB_OUTPUT"
else
  echo "approve=$approve"
fi
if [ -n "${SUMMARY_FILE:-}" ]; then
  printf '%s' "$summary" >"$SUMMARY_FILE"
  printf '%s\n' "$summary" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
else
  printf '\n%s\n' "$summary"
fi
if [ -n "${COMMENT_FILE:-}" ]; then
  printf '%s' "$comment" >"$COMMENT_FILE"
else
  printf '\n%s\n' "$comment"
fi
