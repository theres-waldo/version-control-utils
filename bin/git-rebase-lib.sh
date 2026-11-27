# Shared helpers for git-review and git-rebase-branch. (git-maintainer-append
# uses only gr_die.)
#
# Both commands do the same core thing: take the commits that are unique to
# some source ref and replay them on top of a local baseline branch, without
# ever checking out the source ref itself. (Checking it out would drag in
# whatever upstream churn it happens to be based on, and rebuilding that is
# the expensive part.)
#
# Callers are expected to set:
#   GR_CMD      name of the command, for error messages
#   GR_SQUASH   auto | yes | no
#   GR_RERUN    the command line to suggest re-running with --squash

gr_die() {
  echo "$GR_CMD: $*" >&2
  exit 1
}

# gr_baseline [override]
#
# Echo the branch to use as baseline. With an argument, that ref is used, as
# long as it exists. Otherwise it's 'baseline' if such a branch exists, and
# 'main' if not. Returns non-zero rather than calling gr_die, since this runs
# in a subshell where exiting wouldn't stop the caller.
gr_baseline() {
  if [ -n "$1" ]; then
    if ! git rev-parse --verify --quiet "$1^{commit}" >/dev/null; then
      echo "$GR_CMD: no such baseline: $1" >&2
      return 1
    fi
    echo "$1"
  elif git show-ref --verify --quiet refs/heads/baseline; then
    echo baseline
  else
    echo main
  fi
}

# Echo the upstream ref to measure against, or nothing if there isn't one
# (which is the case in a repository with no origin, or before the first
# fetch).
gr_upstream() {
  git rev-parse --verify --quiet origin/main >/dev/null && echo origin/main
}

# Print "trivial" if re-merging the given merge commit's parents reproduces
# its tree exactly. Such a merge contributes nothing beyond the commits on
# either side of it, so we can drop it and replay those commits instead.
# Print "content" if it does not: the merge resolved conflicts by hand, or is
# an "evil merge" that edited files while merging. That work only exists in
# the merge commit itself, so replaying commits would silently lose it.
# Print "unknown" if we can't tell (--write-tree needs git 2.38 or newer).
gr_merge_kind() {
  local merge=$1
  local parents out rc

  parents=$(git rev-list --parents -n 1 "$merge" | cut -d' ' -f2-)
  set -- $parents
  # Octopus merges are rare enough not to be worth reasoning about.
  [ $# -eq 2 ] || { echo unknown; return; }

  out=$(git merge-tree --write-tree "$1" "$2" 2>/dev/null)
  rc=$?
  # Exit code 1 means the re-merge hit conflicts, so the merge commit
  # necessarily holds a hand-written resolution. Anything higher is git
  # refusing to answer the question.
  [ $rc -eq 1 ] && { echo content; return; }
  [ $rc -ne 0 ] && { echo unknown; return; }

  if [ "${out%%$'\n'*}" = "$(git rev-parse "$merge^{tree}")" ]; then
    echo trivial
  else
    echo content
  fi
}

# gr_plan <source> <baseline> <label>
#
# Work out what to replay. Sets GR_COMMITS, GR_NUM_COMMITS and GR_MERGES,
# reports any merge commits, and promotes GR_SQUASH from auto to yes if those
# merges mean the commits can't be replayed faithfully one at a time.
gr_plan() {
  local source=$1 baseline=$2 label=$3
  local upstream range merge kind

  # Everything reachable from the source ref that isn't already upstream or
  # in the baseline. Anything the branch picked up by merging origin/main
  # into itself is excluded by construction, so that churn is never replayed
  # onto the baseline.
  upstream=$(gr_upstream)
  range="$source ^$baseline"
  [ -n "$upstream" ] && range="$range ^$upstream"

  GR_COMMITS=$(git rev-list --reverse --topo-order --no-merges $range)
  GR_MERGES=$(git rev-list --merges $range)
  GR_NUM_COMMITS=$(echo -n "$GR_COMMITS" | grep -c '^')

  [ -n "$GR_MERGES" ] || return 0

  echo
  echo "$label contains merge commits:"
  for merge in $GR_MERGES; do
    kind=$(gr_merge_kind $merge)
    echo "  [$kind] $(git log -1 --format='%h %s' $merge)"
    if [ "$kind" != trivial ] && [ "$GR_SQUASH" = auto ]; then
      GR_SQUASH=yes
    fi
  done
  if [ "$GR_SQUASH" = yes ]; then
    echo "Applying the changes as a single squashed commit, since replaying"
    echo "the commits individually would not reproduce them faithfully."
  else
    echo "Dropping them and replaying the $GR_NUM_COMMITS commit(s) they merge."
  fi
  echo
}

# gr_nothing_to_do
#
# True when the source ref has no work of its own to replay.
gr_nothing_to_do() {
  [ -z "$GR_COMMITS$GR_MERGES" ]
}

# gr_diff_base <source> <baseline>
#
# Echo the commit the source ref's net change should be measured from: the
# most recent commit it has in common with either the upstream or the
# baseline. Diffing from there gives exactly the branch's own changes, with
# any upstream commits it merged in already factored out.
gr_diff_base() {
  local source=$1 baseline=$2
  local upstream mb_up mb_base

  upstream=$(gr_upstream)
  mb_base=$(git merge-base "$source" "$baseline" 2>/dev/null)
  [ -n "$upstream" ] || { echo "$mb_base"; return; }

  mb_up=$(git merge-base "$source" "$upstream" 2>/dev/null)
  [ -n "$mb_base" ] || { echo "$mb_up"; return; }
  [ -n "$mb_up" ] || { echo "$mb_base"; return; }

  if git merge-base --is-ancestor "$mb_up" "$mb_base"; then
    echo "$mb_base"
  else
    echo "$mb_up"
  fi
}

# gr_apply <source> <baseline> <squashed-commit-subject>
#
# Put the source ref's changes on top of whatever is currently checked out,
# either by replaying its commits or as one squashed commit. Returns non-zero
# and leaves the conflict in place for the user to resolve if it doesn't
# apply cleanly.
gr_apply() {
  local source=$1 baseline=$2 subject=$3
  local base

  if [ "$GR_SQUASH" = yes ]; then
    base=$(gr_diff_base "$source" "$baseline")
    [ -n "$base" ] || gr_die "$source and $baseline have no common ancestor"

    # A branch can have commits of its own and still come to nothing, for
    # instance if it reverts its own work.
    if git diff --binary --quiet "$base" "$source"; then
      echo "$GR_CMD: no net change to apply"
      return 0
    fi

    # Apply with --3way so that a diff that doesn't fit the baseline leaves
    # conflict markers to resolve rather than just failing.
    if git diff --binary "$base" "$source" | git apply --3way --index -; then
      git commit -m "$subject"
    else
      echo >&2
      echo "$GR_CMD: the changes do not apply cleanly to $baseline." >&2
      echo "Resolve the conflicts, then 'git commit'." >&2
      return 1
    fi
  else
    if ! git cherry-pick $GR_COMMITS; then
      echo >&2
      echo "$GR_CMD: cherry-pick stopped. Resolve the conflicts and run" >&2
      echo "'git cherry-pick --continue', or run 'git cherry-pick --abort'" >&2
      echo "and re-run '$GR_RERUN' to apply the changes as one commit." >&2
      return 1
    fi
  fi
}
