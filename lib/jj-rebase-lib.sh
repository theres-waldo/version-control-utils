# Shared helpers for the jj ports of the git-rebase-lib.sh commands.
#
# Same core idea as the git version: take the commits that are unique to some
# source revision and replay them on top of a local baseline, without ever
# checking out the source itself. jj makes the "without checking out" part
# easy, since it rewrites commits in the repository rather than in the working
# copy; every step here except the very last leaves the working copy alone.
#
# Callers are expected to set:
#   JR_CMD      name of the command, for error messages
#   JR_SQUASH   auto | yes | no
#   JR_RERUN    the command line to suggest re-running with --squash

jr_die() {
  echo "$JR_CMD: $*" >&2
  exit 1
}

# Run jj with output that's safe to parse, whatever the user's config says.
jr_jj() {
  jj --no-pager --color=never "$@"
}

# Same, but without snapshotting or updating the working copy. Used for the
# steps that only create or rewrite commits nobody has checked out, so that
# they neither touch files on disk nor record snapshot operations in between.
jr_jj_bg() {
  jr_jj --ignore-working-copy "$@"
}

# jr_ids <revset>
#
# Print the commit ids of the given revset, one per line, oldest first.
jr_ids() {
  jr_jj_bg log --no-graph --reversed -r "$1" -T 'commit_id ++ "\n"'
}

# jr_change_ids_revset <revset>
#
# Print a revset naming the given commits by change id. Unlike commit ids,
# change ids survive the commits being rewritten, so this keeps referring to
# the same commits after a rebase. Each one is wrapped in present(), so that
# the revset stays valid once some of them have been abandoned. Prints none()
# for an empty set.
jr_change_ids_revset() {
  local ids
  ids=$(jr_jj_bg log --no-graph -r "$1" -T '"present(" ++ change_id ++ ")|"')
  if [ -n "$ids" ]; then echo "${ids%|}"; else echo 'none()'; fi
}

# Print the id of the current operation.
jr_op_id() {
  jr_jj_bg op log --no-graph -n 1 -T 'id ++ "\n"'
}

# jr_new_since <op-id>
#
# Print a revset naming the commits that are visible now but weren't at the
# given operation, by change id.
jr_new_since() {
  jr_change_ids_revset "all() ~ at_operation($1, all())"
}

# Print the location of the git repository backing this jj repository, or
# fail if there isn't one. This is .git in a colocated repository, and inside
# .jj otherwise.
jr_git_dir() {
  jr_jj_bg git root 2>/dev/null
}

# jr_git <args>...
#
# Run git against the repository backing this jj repository.
jr_git() {
  git --git-dir="$JR_GIT_DIR" "$@"
}

# jr_resolve_baseline [override]
#
# Work out the baseline. Sets JR_BASELINE, the name to show the user, and
# JR_BASE, the commit id it currently resolves to. With an argument, that
# revset is used, as long as it names exactly one commit. Otherwise it's the
# 'baseline' bookmark if there is one, and the 'main' bookmark if not.
#
# Call this before fetching. A fetch moves any local bookmark that tracks a
# remote one, and 'main' usually does; the baseline is meant to be the tree
# you already have built, not whatever upstream has moved on to.
jr_resolve_baseline() {
  local revset
  if [ -n "$1" ]; then
    JR_BASELINE=$1
    revset=$1
  elif [ -n "$(jr_jj log --no-graph -r 'present(bookmarks(exact:"baseline"))' -T 'commit_id')" ]; then
    JR_BASELINE=baseline
    revset='bookmarks(exact:"baseline")'
  else
    JR_BASELINE=main
    revset='bookmarks(exact:"main")'
  fi
  JR_BASE=$(jr_jj log --no-graph -r "exactly($revset, 1)" -T 'commit_id' 2>/dev/null) ||
    jr_die "baseline '$JR_BASELINE' does not name exactly one commit"
  [ -n "$JR_BASE" ] || jr_die "no such baseline: $JR_BASELINE"
}

# The upstream to measure against, as a revset. present() makes it the empty
# set in a repository with no origin, or before the first fetch.
JR_UPSTREAM='present(main@origin)'

# jr_plan <source> <baseline> <label>
#
# Work out what to replay. Sets JR_SET (a revset), JR_NUM_COMMITS and
# JR_NUM_MERGES, reports any merge commits, and promotes JR_SQUASH from auto to
# yes if those merges mean the commits can't be replayed faithfully one at a
# time.
jr_plan() {
  local source=$1 baseline=$2 label=$3
  local num_content

  # Everything reachable from the source that isn't already upstream or in
  # the baseline. Anything the source picked up by merging upstream into
  # itself is excluded by construction, so that churn is never replayed onto
  # the baseline.
  JR_SET="::$source ~ ::$baseline ~ ::$JR_UPSTREAM"

  JR_NUM_COMMITS=$(jr_ids "($JR_SET) ~ merges()" | grep -c '^')
  JR_NUM_MERGES=$(jr_ids "($JR_SET) & merges()" | grep -c '^')

  [ "$JR_NUM_MERGES" -gt 0 ] || return 0

  # jj calls a merge commit empty if its tree is exactly what merging its
  # parents gives. Such a merge contributes nothing beyond the commits on
  # either side of it, so it can be dropped. One that isn't empty resolved
  # conflicts by hand, or is an "evil merge" that edited files while merging.
  # jj does carry those changes across when it replays the merge, but a
  # conflict resolution was written against upstream content that the
  # baseline doesn't have, and comes out conflicted.
  echo
  echo "$label contains merge commits:"
  jr_jj_bg log --no-graph --reversed -r "($JR_SET) & merges()" \
    -T '"  [" ++ if(empty, "trivial", "content") ++ "] " ++ commit_id.short() ++ " " ++ description.first_line() ++ "\n"'

  num_content=$(jr_ids "($JR_SET) & merges() & ~empty()" | grep -c '^')
  if [ "$num_content" -gt 0 ] && [ "$JR_SQUASH" = auto ]; then
    JR_SQUASH=yes
  fi

  if [ "$JR_SQUASH" = yes ]; then
    echo "Applying the changes as a single squashed commit, since replaying"
    echo "the commits individually would not reproduce them faithfully."
  elif [ "$num_content" -eq 0 ]; then
    echo "Dropping them and replaying the $JR_NUM_COMMITS commit(s) they merge."
  else
    echo "Replaying the $JR_NUM_COMMITS commit(s) they merge, plus the changes"
    echo "of the [content] merges, which may come out conflicted. The trivial"
    echo "merges are dropped."
  fi
  echo
}

# jr_nothing_to_do
#
# True when the source has no work of its own to replay.
jr_nothing_to_do() {
  [ "$JR_NUM_COMMITS" -eq 0 ] && [ "$JR_NUM_MERGES" -eq 0 ]
}

# jr_apply <source> <baseline> <squashed-commit-subject>
#
# Put the source's changes on top of the baseline, either by replaying its
# commits or as one squashed commit, without touching the working copy.
# Sets JR_TIP to the commit id of the result, which is the baseline itself if
# nothing ended up being applied, and JR_APPLIED to a revset naming the new
# commits. Conflicts don't stop anything: jj records them in the commits.
jr_apply() {
  local source=$1 baseline=$2 subject=$3
  local op out heads commit

  op=$(jr_op_id)

  if [ "$JR_SQUASH" = yes ]; then
    # The source's net change is measured from the most recent commits it
    # has in common with the upstream and the baseline. There may be two of
    # those, if the source merged upstream in after branching off something
    # the baseline has; using both as parents of a merge commit factors out
    # everything either of them contributed.
    heads=$(jr_ids "heads(::$source & ::($baseline | $JR_UPSTREAM))")
    [ -n "$heads" ] || jr_die "$source and $baseline have no common ancestor"

    # Make a commit on that base with exactly the source's tree. Its diff is
    # the source's net change, which a rebase then carries onto the baseline.
    out=$(jr_jj_bg new --no-edit -m "$subject" $heads 2>&1) || jr_die "$out"
    JR_APPLIED=$(jr_new_since "$op")
    out=$(jr_jj_bg restore --from "$source" --into "$JR_APPLIED" 2>&1) || jr_die "$out"

    # A source can have commits of its own and still come to nothing, for
    # instance if it reverts its own work.
    if [ -n "$(jr_ids "($JR_APPLIED) & empty()")" ]; then
      jr_jj_bg abandon "$JR_APPLIED" >/dev/null 2>&1
      echo "$JR_CMD: no net change to apply"
      JR_APPLIED='none()'
      JR_TIP=$baseline
      return 0
    fi

    out=$(jr_jj_bg rebase -r "$JR_APPLIED" -o "$baseline" 2>&1) || jr_die "$out"
  else
    # 'jj duplicate --onto' keeps the commits' shape among themselves, and
    # drops parents outside the set: a merge with upstream becomes an
    # ordinary commit holding just whatever the merge itself changed.
    out=$(jr_jj_bg duplicate -r "$JR_SET" --onto "$baseline" 2>&1) || jr_die "$out"
    JR_APPLIED=$(jr_new_since "$op")

    # Drop commits that end up empty: trivial merges, and any commit whose
    # change the baseline already has.
    if [ -n "$(jr_ids "($JR_APPLIED) & empty()")" ]; then
      out=$(jr_jj_bg abandon "($JR_APPLIED) & empty()" 2>&1) || jr_die "$out"
    fi
  fi

  commit=$(jr_ids "heads($JR_APPLIED)")
  case "$commit" in
    "")    JR_TIP=$baseline ;;
    *$'\n'*) jr_die "replaying produced more than one head; see 'jj log'" ;;
    *)     JR_TIP=$commit ;;
  esac
}

# jr_report_conflicts
#
# Tell the user about any conflicts in the commits jr_apply made. Returns
# non-zero if there were some.
jr_report_conflicts() {
  local conflicted
  conflicted=$(jr_jj_bg log --no-graph --reversed -r "($JR_APPLIED) & conflicts()" \
    -T '"  " ++ change_id.short() ++ " " ++ description.first_line() ++ "\n"')
  [ -n "$conflicted" ] || return 0

  echo >&2
  echo "$JR_CMD: these commits have conflicts with the baseline:" >&2
  echo "$conflicted" >&2
  echo "Resolve them in a new commit on top ('jj new <commit>', then" >&2
  echo "'jj squash' when done), or with 'jj resolve'." >&2
  if [ "$JR_SQUASH" != yes ]; then
    echo "Re-running '$JR_RERUN' may apply more cleanly, since it resolves" >&2
    echo "everything in one step." >&2
  fi
  return 1
}
