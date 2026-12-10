# Version control utilities

## Git custom commands: git-rebase-branch / git-review / git-maintainer-append

Git subcommands for putting a branch **on top of your own baseline**, instead
of on top of whatever upstream commit it happens to be based on, without
churning your working tree on the way:

- [`git rebase-branch`](#git-rebase-branch) rebases any branch, your own or
  someone else's, onto the baseline. It's the most widely useful of the three.
- [`git review`](#git-review) does the same for a pull request, given just its
  number, leaving the PR's own branch untouched.
- [`git maintainer-append`](#git-maintainer-append) takes a commit you made on
  top of such a review and pushes it to the pull request.

### Why

In a repository that is both high-traffic and expensive to build, switching
your working tree between distant commits is costly. A branch usually touches a
handful of files that rebuild in seconds, but it is based on some upstream
commit that may be hours or days of everybody else's commits away from the tree
you already have built. Checking it out throws that build away, and checking
out your baseline again afterwards throws away another.

This comes up in two ways:

- **Looking at someone else's changes.** Checking out a PR branch to build and
  test it drags in all the upstream churn it's based on.
- **Keeping your own work current.** If you have several patch series on the
  go, each based on an older upstream, moving them onto a newer one with
  `git rebase` checks out each branch's old tree before replaying it, so
  the working tree swings between the old and new baselines once per branch.
  Instead, update your baseline once, build it once, and run
  `git rebase-branch` on each branch in turn. Each one only touches the files
  that branch changes.

`git rebase-branch` and `git review` **never check out the source branch**.
They work out which commits belong to the branch, check out your baseline
(which you have already built), and replay just those commits on top of it.
The only files that change in your working tree are the ones the branch
actually touches.

### Install

Add the bin/ directory of this repository to your `PATH`.

Git turns any `git-foo` on your `PATH` into `git foo`, so e.g. `git-review`
can be invoked as `git review`. 

Requires bash and git. Git 2.38 or newer is recommended — see
[Merge commits](#merge-commits). `git maintainer-append` requires git 2.38,
plus `curl` and `jq`.

### The baseline

`git rebase-branch` and `git review` apply changes on top of a *baseline* branch, chosen in this
order:

1. whatever `--baseline <branch>` says, if given;
2. a branch named `baseline`, if one exists;
3. `main`.

`--baseline` accepts anything that resolves to a commit, so `--baseline
origin/main` or a tag works too. An unknown name is an error, and nothing is
touched.

### git rebase-branch

    git rebase-branch [--squash | --no-squash] [--baseline <branch>]
                      [--no-fetch] <branch>

Rebases an arbitrary branch onto the baseline:

    git rebase-branch feature/thing

This **moves the branch**: `feature/thing` ends up pointing at the rebased
result, and you end up on it. This is what `git rebase main feature/thing`
would give you, without ever materialising the branch's original tree in your
working directory.

To move several branches of your own onto a newer upstream, update the
baseline first, then rebase each branch in turn:

    # ...move the baseline to the newer upstream, and build it, once...
    git rebase-branch series-a
    git rebase-branch series-b

Each `git rebase-branch` starts from the new baseline, so between branches
only the files that the branches change are rewritten.

The previous tip is printed and saved in `ORIG_HEAD`, so:

    git reset --hard ORIG_HEAD

undoes the rebase, exactly as it would after a normal one. It is also in the
branch's reflog.

Naming a remote-tracking branch, which cannot be moved, rebases it into a local
branch of the same name without the remote — `git rebase-branch origin/foo`
resets local `foo` to the result.

`--no-fetch` skips the `git fetch origin` this command normally starts with.
The fetch is what keeps `origin/main` current enough for the commit range below
to be right; skip it when you are offline or the branch is purely local. (It is
also skipped automatically if there is no `origin` remote.)

If the branch has no commits of its own relative to the baseline and upstream,
it is left alone rather than being reset to the baseline.

### git review

    git review [--squash | --no-squash] [--baseline <branch>] <pr-id>

Fetches pull request `<pr-id>` and applies its changes on top of the baseline:

    git review 12345

Unlike `git rebase-branch`, this leaves the PR's own branch where it is. It
fetches the PR into a branch `pr-12345`, then builds `pr-12345-local` from the
baseline and puts the PR's changes there. `pr-12345-local` is where you end
up; `pr-12345` is only ever fetched, never checked out. Both branches are
deleted and recreated if they are left over from an earlier review of the same
PR, so re-running the command picks up new pushes to the PR.

This relies on the host publishing PRs under `refs/pull/<id>/head`, as GitHub
does. There is no `--no-fetch` option, since the command has to reach the
remote to fetch the PR anyway.

### git maintainer-append

    git maintainer-append [--dry-run] <pr-id> <commit>

Pushes `<commit>` to pull request `<pr-id>`, as a maintainer, on top of the
contributor's branch:

    git review 12345
    # ...hack, then commit a fix on top of pr-12345-local...
    git maintainer-append 12345 HEAD

The commit is typically made on top of `pr-12345-local`, which is based on your
baseline rather than on the contributor's branch, so it can't be pushed as is.
This command rebases it onto the PR's real branch first, **without touching
your working tree** — you stay where you are, and nothing needs rebuilding.
`<commit>` itself is left alone; the rebased copy keeps its author, date and
message.

Step by step, it:

1. looks the PR up with GitHub's API (unauthenticated, so this assumes a public
   repository) to find the contributor's fork and branch, and checks that the
   PR is open and allows edits by maintainers;
2. fetches `refs/pull/<pr-id>/head` from `origin` into `pr-<pr-id>`, the same
   branch `git review` uses, so it picks up anything the contributor has pushed
   since;
3. stops if `<commit>` is already in the PR — either the commit itself, or a
   rebased copy of it with the same patch, as pushed by an earlier run;
4. rebases `<commit>` onto the PR's tip, unless it is already there;
5. shows the result and where it would go, and asks for confirmation;
6. pushes it to the contributor's branch, and moves `pr-<pr-id>` to it.

`--dry-run` does everything except steps 5 and 6, and leaves `pr-<pr-id>`
where it was.

The push always goes over SSH, using the same host and user as `origin`'s push
URL (its `pushurl` if it has one, otherwise its `url`). So if you use an SSH
alias for GitHub, such as `git@work.github.com:org/proj.git`, the fork is
pushed to as `git@work.github.com:contributor/proj.git`, with the same key.
If `origin` isn't an SSH URL, the fork's plain `git@github.com:` URL is used.
For a PR made from a branch in `origin` itself, the push goes to `origin`.
Only the push uses the push URL. Fetching uses `origin`'s `url`, and reading
the fork's branch tip goes over anonymous HTTPS, so if `origin`'s `url` is
HTTPS you are asked for your SSH key's passphrase just once.
It is a plain push, so it only ever fast-forwards: if the contributor pushes
in the meantime it fails, and re-running rebases onto their new commits.

Some situations make it stop rather than guess:

- **`pull/<pr-id>/head` is behind the PR's branch.** GitHub updates it
  asynchronously, so this happens for a little while after any push, including
  one made by this command. Try again a minute later.
- **`pr-<pr-id>` has commits that aren't in the PR.** If the contributor
  force-pushed, that's expected and the branch is moved. But if you committed
  to `pr-<pr-id>` yourself, moving it would leave those commits behind, so
  you're asked to rename it out of the way first. The two are told apart by
  the branch's reflog: if it was last moved by a fetch or by this command, it's
  treated as a force-push.
- **`pr-<pr-id>` is checked out**, in this or any other worktree.
- **The commit conflicts with the PR's branch.** Resolving a conflict needs a
  working tree, and this command never touches yours, so it lists the
  conflicted files and leaves the rest to you: in whichever worktree suits,
  check out the PR's tip detached (not `pr-<pr-id>` itself, see above),
  cherry-pick the commit, resolve, `git cherry-pick --continue`, and run
  `git maintainer-append 12345 HEAD` from there. The exact commands are
  printed.

### Which commits get replayed

Everything reachable from the source that is not already in the baseline or in
`origin/main`:

    git rev-list --reverse --topo-order --no-merges <source> ^<baseline> ^origin/main

The `^origin/main` matters. A long-lived branch has usually had `main` merged
into it a few times, and those upstream commits are reachable from it. Without
the exclusion they would be replayed onto your baseline — dragging in exactly
the expensive churn these commands exist to avoid. With it, only the branch's
own work is applied.

### Merge commits

`git cherry-pick` refuses merge commits outright, so they need handling. A
merge commit is only a problem if it contains work that exists nowhere else,
and git can answer that: re-merge its two parents with `git merge-tree
--write-tree` and compare the result to the merge's actual tree. Each merge is
reported as one of:

| | |
|---|---|
| `trivial` | The trees match. The merge adds nothing beyond the commits on either side, so it is dropped and those commits are replayed. This is the ordinary "merge main into my branch" case. |
| `content` | The trees differ, or the re-merge conflicts. The merge holds a hand-written conflict resolution or an "evil merge" that edited files while merging. Replaying commits would silently lose that work. |
| `unknown` | An octopus merge, or git older than 2.38, where `merge-tree --write-tree` is unavailable. Treated as `content`. |

By default (`auto`), a PR or branch is replayed commit by commit, but a single
`content` merge switches the whole thing to a **squashed** apply: one commit
holding the net diff from the merge base, which is faithful no matter what the
history looks like. The report says which happened:

    Branch feature/thing contains merge commits:
      [trivial] 1bf3f78 Merge branch 'main' into feature/thing
    Dropping them and replaying the 2 commit(s) they merge.

Override with `--squash` (always one commit) or `--no-squash` (always replay,
accepting that a `content` merge's work will be missing).

### Conflicts

The branch's changes can still conflict with your baseline — that is a genuine
conflict, not a failure of these commands.

When replaying commits, the cherry-pick stops as usual: resolve, then `git
cherry-pick --continue`, or `git cherry-pick --abort`. The suggested re-run
command with `--squash` is printed, which often applies more cleanly since it
resolves everything in one step.

When squashing, the diff is applied with `git apply --3way`, so conflicts land
in the working tree with markers rather than failing outright. Resolve them and
`git commit`.

After a failed `git rebase-branch` the branch has already been moved to the
baseline, with the replay partly applied. The previous tip is printed;
`git reset --hard ORIG_HEAD` gets you back.

### Notes and limitations

- `git review` rewrites the PR onto a different base, so the result is for
  building, testing and reading — not for pushing back to the PR. To push a
  commit you made on top of it, use `git maintainer-append`. The same goes for
  `git rebase-branch` on someone else's branch. On your own branch, the result
  is an ordinary rebase, and you can push it as you would after `git rebase`,
  as long as your baseline contains nothing that shouldn't go upstream.
- A branch whose commits are already in `origin/main` but not in your baseline
  has nothing of its own to replay, and is reported as empty. That is
  deliberate: those commits are upstream churn.
- `--no-squash` on a branch containing a `content` merge will produce a tree
  that does not match the source. It is there for when you know the merge is
  irrelevant to what you are reviewing.
- Merge classification is conservative. A merge made with a non-default
  strategy may re-merge to a slightly different tree and be called `content`,
  which costs you per-commit granularity but never correctness.

## Jujutsu custom commands: jj review

Ports of the git commands above to [jj](https://jj-vcs.dev/). So far only
`jj review` has been ported. It does the same job as `git review`, and the
sections above on [the baseline](#the-baseline),
[which commits get replayed](#which-commits-get-replayed) and
[merge commits](#merge-commits) apply to it too, apart from the differences
described here.

### Install

jj has no automatic `jj-foo` → `jj foo` mapping like git's, so each command
needs an alias in your jj config (`jj config edit --user`):

```toml
[aliases]
review = ["util", "exec", "--", "jj-review"]
```

Keep the repository's layout: `bin/jj-review` sources
`../lib/jj-rebase-lib.sh` relative to its own location (after resolving
symlinks), so either put `bin/` on your `PATH` or symlink `bin/jj-review` into
a directory that is.

Requires bash, git and jj (tested with jj 0.37). The repository must be backed
by git, colocated or not.

### jj review

    jj review [--squash | --no-squash] [--baseline <revset>] <pr-id>

Fetches pull request `<pr-id>` and applies its changes on top of the baseline:

    jj review 12345

The result is a copy of the PR's commits on top of the baseline, with the
bookmark `pr-12345-local` at its tip and a new, empty working-copy commit on
top of that. Only the files the PR touches change on disk. The PR's own
commits are left untouched, so the command never needs to check them out.

**Where the PR goes.** jj can only fetch branches, and GitHub publishes PRs as
`refs/pull/<id>/head`, so the PR is fetched with git, into
`refs/remotes/pr/12345` in the git repository behind jj. jj sees that as the
bookmark `12345@pr`, on a remote called `pr` that doesn't really exist. Like
any untracked remote bookmark it's immutable by default, so jj refuses to
rewrite the PR's commits by accident. (`git review` uses a branch `pr-12345`
for this instead.)

**The baseline** is chosen as for `git review`, except that `--baseline` takes
a revset, which must resolve to exactly one commit. It's resolved *before*
fetching. That matters because a fetch moves any local bookmark that tracks a
remote one, and a jj clone's local `main` does that. So with no `baseline`
bookmark, the PR goes on top of the `main` you had, not the `main` that was
just fetched.

**`pr-12345-local` doesn't move when you commit.** In git, committing on top of
a branch you have checked out moves the branch. In jj the bookmark stays where
it is, so `pr-12345-local` keeps marking the end of the PR's changes and your
own commits sit above it. Move it yourself if you want, but a re-review
assumes it still marks the end of the previous review (see below).

**Re-running** picks up new pushes to the PR, including force-pushes. Unlike
`git review`, which deletes and recreates its branches, it keeps your work:

1. the PR is replayed onto the baseline afresh;
2. any commits you built on the previous review are rebased onto the new one,
   as are commits built on the middle of it. If the working copy was among
   them, it moves too, and you stay on it;
3. the previous review's copies of the PR's commits are abandoned;
4. `pr-12345-local` is moved to the new tip.

To tell the previous review's commits apart from the baseline's, the command
records the baseline it used in the git ref `refs/jj-review/12345/base`. If
that's missing, only commits on top of `pr-12345-local` are carried forward,
and the old copies are left in place for you to abandon.

**Undo** is through the operation log. The command prints the operation to
restore, which is the one right after fetching:

    jj op restore 5f93c98bf996

**Merge commits** are classified using jj's own idea of an empty commit: a
merge is `trivial` if jj considers it empty, meaning its tree is just the
merge of its parents, and `content` otherwise. Unlike git's, this works for
octopus merges and doesn't depend on the git version, so there is no `unknown`.
The rest is as for `git review`, with one difference: `--no-squash` does not
throw a `content` merge's work away. jj replays the merge as an ordinary
commit holding whatever the merge itself changed. An evil merge's edits come
through intact. A hand-written conflict resolution usually comes out
conflicted, since it was written against upstream changes the baseline
doesn't have. That's why `auto` still squashes as soon as it sees a `content`
merge. Commits that end up empty, such as trivial merges or changes the
baseline already has, are dropped.

**Conflicts don't stop anything.** jj records them in the commits, so the
command always finishes, and lists any conflicted commits. To resolve one,
`jj new` on top of it, fix the files, and `jj squash` the fix into it, or use
`jj resolve`. Any commits above a resolved one are rebased automatically.

**Cleaning up** is manual for now. `jj abandon` the review and
`jj bookmark delete pr-12345-local`, then remove the refs from git and
re-import:

    git --git-dir="$(jj git root)" update-ref -d refs/remotes/pr/12345
    git --git-dir="$(jj git root)" update-ref -d refs/jj-review/12345/base
    jj git import

As with `git review`, the result is for building, testing and reading, not for
pushing back to the PR.
