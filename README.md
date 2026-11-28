# Version control utilities

## Git custom commands: git-review / git-rebase-branch / git-maintainer-append

Two git subcommands for looking at someone else's changes — a pull request, or
any branch — **on top of your own baseline**, instead of on top of whatever
upstream commit they happen to be based on. A third,
[`git maintainer-append`](#git-maintainer-append), takes a commit you made on
top of such a review and pushes it to the pull request.

### Why

In a repository that is both high-traffic and expensive to build, checking out
a PR branch is costly. The PR itself usually touches a handful of files that
rebuild in seconds, but the branch is based on some upstream commit that may be
hours or days of everybody else's commits away from the tree you already have
built. Checking it out throws that build away.

Both commands avoid this. They **never check out the source branch**. They
work out which commits belong to the branch, check out your baseline (which you
have already built), and replay just those commits on top of it. The only files
that change in your working tree are the ones the branch actually touches.

### Install

Put all four files in one directory on your `PATH`:

    git-review              # invoked as 'git review'
    git-rebase-branch       # invoked as 'git rebase-branch'
    git-maintainer-append   # invoked as 'git maintainer-append'
    git-rebase-lib.sh       # shared helpers, sourced by all three

Git turns any `git-foo` on your `PATH` into `git foo`. The scripts locate the
library next to themselves, resolving symlinks, so symlinking them into
`~/bin` works.

Requires bash and git. Git 2.38 or newer is recommended — see
[Merge commits](#merge-commits). `git maintainer-append` requires git 2.38,
plus `curl` and `jq`.

### The baseline

Both commands apply changes on top of a *baseline* branch, chosen in this
order:

1. whatever `--baseline <branch>` says, if given;
2. a branch named `baseline`, if one exists;
3. `main`.

`--baseline` accepts anything that resolves to a commit, so `--baseline
origin/main` or a tag works too. An unknown name is an error, and nothing is
touched.

### git review

    git review [--squash | --no-squash] [--baseline <branch>] <pr-id>

Fetches pull request `<pr-id>` and applies its changes on top of the baseline:

    git review 12345

It fetches the PR into a branch `pr-12345`, then builds `pr-12345-local` from
the baseline and puts the PR's changes there. `pr-12345-local` is where you end
up; `pr-12345` is only ever fetched, never checked out. Both branches are
deleted and recreated if they are left over from an earlier review of the same
PR, so re-running the command picks up new pushes to the PR.

This relies on the host publishing PRs under `refs/pull/<id>/head`, as GitHub
does.

### git rebase-branch

    git rebase-branch [--squash | --no-squash] [--baseline <branch>]
                      [--no-fetch] <branch>

Rebases an arbitrary branch onto the baseline:

    git rebase-branch feature/thing

Unlike `git review`, this **moves the branch**: `feature/thing` ends up
pointing at the rebased result, and you end up on it. This is what `git rebase
main feature/thing` would give you, without ever materialising the branch's
original tree in your working directory.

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
also skipped automatically if there is no `origin` remote.) `git review` has no
such option, since it has to reach the remote to fetch the PR anyway.

If the branch has no commits of its own relative to the baseline and upstream,
it is left alone rather than being reset to the baseline.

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

- `git review` and `git rebase-branch` rewrite history onto a different base,
  so the result is for building, testing and reading — not for pushing back
  to the PR or branch. To push a commit you made on top of it, use
  `git maintainer-append`.
- A branch whose commits are already in `origin/main` but not in your baseline
  has nothing of its own to replay, and is reported as empty. That is
  deliberate: those commits are upstream churn.
- `--no-squash` on a branch containing a `content` merge will produce a tree
  that does not match the source. It is there for when you know the merge is
  irrelevant to what you are reviewing.
- Merge classification is conservative. A merge made with a non-default
  strategy may re-merge to a slightly different tree and be called `content`,
  which costs you per-commit granularity but never correctness.
