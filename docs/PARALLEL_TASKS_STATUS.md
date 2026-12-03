# Parallel tasks: how far the build is

This file says what of [the parallel-tasks plan](PARALLEL_TASKS_PLAN.md) is built, what
is checked, and what comes next. It is for whoever goes on with the work, a person or
an agent, on any computer: what is needed to go on is in this repository. Bring it up
to date when a part ends, and delete it when the feature is released.

## Where the work is

- **Branch:** `parallel-tasks`, which starts from `main` at release 0.8.1. `main` holds
  none of this work.
- **Release:** the branch reaches `main` in one merge that raises the version to 0.9.0
  and adds the changelog entry (`AGENTS.md`, "Branches"). Until then the commits here
  carry no version and no changelog entry.
- **Pull request:** the draft pull request #1, from `parallel-tasks` to `main`, makes
  the workflow run on Linux, macOS, and Windows for each push to the branch. It is not
  to be merged before phase 3.
- **For users nothing has changed:** no skill calls the new scripts, and the plugin
  still loads two skills and one agent.
- **The plan's phase 0** is done; its results are in section 7 of the plan.
- **The plan's phase 1** is built in four parts, each with its own acceptance criteria,
  tests, checks, and review:
  1. The foundation of `worktree.sh`: `preflight`, `create`, `copy-local`, `hash`,
     `switch`, and the workflow's pin of bash. **Done:** reviewed, and the workflow
     passes on it on Linux, macOS, and Windows.
  2. `commit`, `rebase`, `resolve-continue`, and `copied-files.sh`. **Reviewed;** a run
     of the workflow comes next.
  3. `merge`, with its lock, its journal, and its recovery. Not started.
  4. `retire` and `purge`. Not started.
- **The plan's phases 2 and 3** are not started.

## Part 1

### What exists

| File | What it is |
|---|---|
| `plugins/codex-review-loop/skills/task/worktree.sh` | The script, with the five commands below. |
| `tests/worktree.test.sh` | Its tests, run by `tests/run-all.sh`. `WORKTREE_SH=<script>` runs the same cases against another copy of the script. |
| `.github/workflows/tests.yml` | On macOS, `/bin` goes first on `PATH`, so that the tests run under the system's bash 3.2. |
| `AGENTS.md` | The rows for the new folder and the new test, and the section on branches. |
| `docs/PARALLEL_TASKS_PLAN.md`, section 7 | Says that the work is on this branch, in four parts. |

### The acceptance criteria

The maintainer approved these on 2026-12-01, with the words "go with your
recommendations" to the proposal that held them.

1. `plugins/codex-review-loop/skills/task/worktree.sh` has the commands `preflight`,
   `create`, `copy-local`, `hash`, and `switch`, with the prototype's exit codes: 0
   done, 2 usage, 3 refused with nothing changed, 5 unexpected failure.
2. `preflight` refuses in each of these cases: in a linked worktree; with a detached
   `HEAD`; with a rebase in progress; on a branch without a commit; where the main
   folder's path holds a line break.
3. On `main` or `master`, `preflight` reports that the base needs the user's
   confirmation.
4. `create` makes `../<repo>-<slug>` on `task/<slug>` from the base's commit, and
   refuses an existing folder, an existing branch, and a slug outside the rule.
5. `copy-local` lists every file it will copy before it copies any. On a second run a
   complete copy is left alone, a missing one is copied, one that differs stops the
   command and is named, and a name with a line break is named and nothing is copied.
6. `switch` moves the main folder to `dev` under the merge lock. It refuses, and
   changes nothing, when an ignored file sits at a path `dev` tracks, or when a tracked
   file that `dev` has another version of holds bytes git does not store.
7. `hash` reports a locked test that changed and one that went missing.
8. The workflow's macOS job runs every test under the system's bash 3.2. Only a run of
   the workflow can show this.
9. `tests/worktree.test.sh` holds one case for each scenario of the plan's section 8
   that names these commands, and `tests/run-all.sh` runs it.
10. Nothing changes for users: no skill calls the script, and the plugin still loads
    two skills and one agent.
11. `AGENTS.md` names the new script and test, and the documented checks pass.

Out of scope for part 1: the other three parts, the plan's phases 2 and 3, the version
and the changelog entry, a merge to `main`, and a push.

### What the script does, where the plan leaves it open

Every command prints `KEY=value` lines on standard output and explanations on standard
error.

- **`preflight`** prints `REPO_ROOT`, `REPO`, `BRANCH`, `HEAD_SHA`, `DIRTY`, and
  `CONFIRM_BASE`, which is `yes` on `main` and `master`.
- **`create <slug> [<base-commit>]`** takes no base branch: the base is the branch
  checked out. The second argument is the commit that the task's record names; it must
  be part of the base, and without it the base's tip is used.
- **`copy-local <task-folder> <list-file> [--keep <path>]...`**
  - The list file is the caller's to name. It must lie outside the repository's git
    folder and outside every worktree git registers.
  - The task folder must be a task's own: beside the main folder, named
    `<repo>-<slug>`, on the branch `task/<slug>`, and registered by git at that place.
  - A run holds the lock `<list-file>.lock` from before it reads the list to its last
    copy. A second run for the same list stops at once.
  - The list is the plan. A later run looks at every file it names: one that the task
    folder lacks is copied when it still can be, one that is there is compared, and
    one that differs, or that can no longer be copied, stops the run. `--keep <path>`
    goes on with that path as it is.
  - A copy makes its file itself, only where nothing is, for its owner alone, and
    writes through the file it opened. It never replaces a file and removes none. A
    copy that fails leaves what it wrote, which the next run names as different.
  - Output lines: `INCLUDE`, `LIST`, `COPIED`, `COMPLETE`, `KEPT`, `WITHOUT`,
    `COPIED_COUNT`, and, for a path that is not copied, `REFUSED`, `TRACKED`,
    `NOT_IGNORED`, `DIFFERENT`, `UNAVAILABLE`, `APPEARED`, or `LINE_BREAK`.
- **`switch`** takes no argument: the target is `dev`.
  - It holds the merge lock, the folder `codex-review-loop-merge-lock` in the
    repository's git folder, and waits 180 seconds for it; `WORKTREE_LOCK_WAIT` sets
    another number of seconds, which the tests use.
  - It refuses `dev` while another worktree uses it: checked out there, in a rebase
    or a bisect there, or in the list of branches that a rebase there will update.
    These are the branches that git itself counts as in use by a worktree.
  - It refuses a main folder with a sparse checkout: a switch applies the sparse
    rules to every path, beyond the paths it checks. The user switches such a folder
    by hand.
  - For every path that differs between the branch checked out and `dev` it compares
    the file on disk with what git writes out, and looks at each folder above the
    path. It stops, and names the path, for `LOCAL_BYTES`, `IN_THE_WAY`,
    `THROUGH_LINK`, `MOUNT_POINT`, `SUBMODULE`, and `LINE_BREAK`; since part 2 also for
    `OTHER_REPOSITORY`, a folder above the path that holds `.git`, where git lists no
    file and would write all the same.
  - It gives git the commit whose paths it checked, by its id, and puts `HEAD` on `dev`
    afterwards, while `dev` still names that commit.
  - When `git switch` fails, it says that nothing switched (exit 3) only when the
    branch, `HEAD`, the index, and every path that differs are as its checks found
    them; otherwise it exits 5. Git can write some paths before it stops, as when a
    filter that must run fails.
  - When `git switch` succeeds but leaves a file that `dev` deletes, as git does on
    Windows while a program holds the file open, it prints `NOT_DELETED` for each such
    path and exits 5, with the main folder on `dev`.
- **`hash <file>...`** prints `HASH=<hash> <file>` for the bytes on disk, or
  `HASH=missing <file>`. It refuses a name with a line break, and anything that is not
  a plain file.
- **A lock** is a folder with a file `holder` of four lines: the holder, the operation,
  the time, and the script's process id. It is never removed for another holder. A
  held lock is reported with `LOCK`, `LOCK_HOLDER`, `LOCK_OPERATION`, `LOCK_TIME`,
  `LOCK_PID`, and `LOCK_HOLDER_RUNS`, and with no command to remove it.
- **git:** `copy-local` and `switch` need git 2.36 or newer, for
  `git worktree list --porcelain -z`. The other commands need git 2.31 or newer.

### What is checked, and what is not

- **The workflow** ran on the draft pull request. For df772f7, `tests/run-all.sh`
  passes on Linux, on Windows, and on macOS under the system's bash 3.2.57, which the
  job's step "Tools on this system" names, so criterion 8 holds. The first run, for
  a7a8b9c, failed one case on macOS: the `readlink` of macOS adds no line break after
  a link's target that ends in one. df772f7 reads the target with `readlink -n`.
- **The fixes of the review** pass `tests/run-all.sh` in the workflow too: for
  bc423d5 on Linux, on macOS under bash 3.2.57, and on Windows. The case of a folder
  that `dev` makes a link ran with real links on Linux and macOS, and the case of
  `rebase --update-refs` ran on both. Both `claude plugin validate --strict` commands
  exit 0. Each system skips the cases it cannot build, and names them. The Windows job
  took most of the 30 minutes that the workflow then allowed; with part 2 its limit
  rose to 45 minutes, and each new case adds to its time.
- **Not checked anywhere:** how `switch` and `copy-local` read mount points on macOS,
  which is written from what `mount` prints there and has never run. On Windows a
  folder with a volume mounted on it is not told from a plain folder, which the plan
  calls unverified too. The patterns for a slug no longer use a range of letters; no
  bash that was used could tell that pattern from the one before it. A file that git
  cannot delete, as on Windows while a program holds it open, is shown in the tests by
  a stand-in git, not by a program that holds a file open.
- **The review:** the review loop ran on the branch against `main` on 2026-12-01 until
  a round found nothing to fix, so the fixes made after the earlier rounds are now
  reviewed too. What it found was all in `switch`: a `dev` that another worktree uses
  in a rebase or a bisect; what a `git switch` that failed had written already; a file
  that a switch reported as done had not deleted; such a file reported by mistake
  behind a link of `dev`'s; and the rules of a sparse checkout. Each fix has a case of
  the test file that fails without it. The link case shows that only with real links,
  as on Linux and macOS, and the case of `rebase --update-refs` is skipped on a git
  older than 2.38. No finding was rejected.

## Part 2

### What exists

| File | What it is |
|---|---|
| `plugins/codex-review-loop/skills/task/worktree.sh` | The commands `commit`, `rebase`, and `resolve-continue`, beside part 1's. |
| `plugins/codex-review-loop/skills/codex-loop/copied-files.sh` | The loop's look for copied files in what a review would read. The loop does not call it yet. |
| `tests/worktree.test.sh` | The cases of the three commands, after part 1's. |
| `tests/copied-files.test.sh` | The tests of `copied-files.sh`, run by `tests/run-all.sh`. |
| `AGENTS.md` | The rows for the new script and test, and, among the safety guarantees, the exception for the commits that `worktree.sh` makes. |

### The acceptance criteria

The maintainer approved these on 2026-12-03, with the words "go with your
recommendations" to the proposal that held them and its five decisions (below). A
task's status file comes only with phase 2, so the commands take what they check as
arguments:

| Command | Runs in | Arguments |
|---|---|---|
| `worktree.sh commit` | the task folder | `<message-file> <expected-tip> <accepted-base> <approved-tree> <copied-list>` |
| `worktree.sh rebase` | the task folder | `<base-branch> <expected-tip> <accepted-base>` |
| `worktree.sh resolve-continue` | the task folder, with a rebase stopped | `<onto-commit>` |
| `copied-files.sh` | the review's repository | `<log-dir> [--base <commit> \| <path>...]` |

`<accepted-base>` is the base commit the task sits on: the one it started from, or the
one it was last rebased onto. `<approved-tree>` is the tree object that the gate
records (the plan's 4.7, rule 7).

1. `worktree.sh` has `commit`, `rebase`, and `resolve-continue`, run inside a task
   folder, with part 1's exit codes plus 4: a rebase stopped at a conflict, left as git
   left it.
2. Each of the three refuses, changing nothing, in the main folder, in a folder that
   isn't a task's own, and in a task folder with a sparse checkout.
3. `resolve-continue` refuses unless the rebase in progress started from the folder's
   `task/<slug>` and is onto the commit it is given.
4. `commit` and `rebase` refuse when the branch doesn't point at the commit they're
   given, as after someone else's commit.
5. `rebase` reads the base's tip once. It refuses when that tip doesn't descend from
   the accepted base, as after a reset of the base to an older commit.
6. Before starting, `rebase` refuses and names the path when a path it would write, or
   a folder above or below it, is untracked or ignored in the task folder. This covers
   both a base that starts tracking a path and a task that stopped tracking a file it
   keeps ignored.
7. Before starting, `rebase` refuses and names the file when a tracked file it would
   rewrite differs from what git writes out for it. That covers bytes git doesn't
   store, and an edit hidden by the assume-unchanged or skip-worktree flag.
8. `rebase` keeps a task commit whose change the base cherry-picked and then reverted.
9. `rebase` moves no other branch, even with `rebase.updateRefs` set and another branch
   at the task's commit.
10. `rebase` says when the base hasn't moved, and then changes nothing. It also says
    when the rebased tip equals the base's tip, which leaves nothing to merge.
11. A conflicting rebase exits 4, names the files, and stays stopped where git stopped
    it. A file a hook wrote when the rebase checked out the base is still there. No
    command aborts a rebase.
12. `resolve-continue` finishes a rebase whose conflict was resolved and staged in
    place, while `HEAD` is detached, and ends with `task/<slug>` checked out. At a
    second conflict it exits 4 and names the files. It refuses while a path is unmerged
    or a change isn't staged.
13. `resolve-continue` repeats the checks of criteria 6 and 7 for the paths the rest of
    the replay writes, against the folder as it is then. When one fails, it doesn't
    continue, and the resolution stays.
14. `commit` refuses while a file marked assume-unchanged or skip-worktree differs from
    the index. It goes on when a tracked file holds bytes git doesn't store.
15. `commit` refuses, changing nothing, when what it would stage isn't the approved
    tree, as after an edit saved after approval. After committing, it reports whether
    the committed tree differs from the approved one, as after a hook changed it.
16. `commit` refuses when a file on the copied-files list would be committed. When a
    hook put one into the commit anyway, it names the file and the commit and exits 5.
17. `commit` runs the repository's hooks, never amends, and refuses a third commit
    after the accepted base.
18. `copied-files.sh` prints `none` when there's no `copied-files.txt` or no listed
    path is in what the review reads. Otherwise it names each path it finds there and
    exits non-zero: in the index; in git's untracked list; in branch mode, in any commit
    of `<base>..HEAD`, even one a later commit deleted; in paths mode, as a target or a
    file under a target folder.
19. `tests/worktree.test.sh` and a new `tests/copied-files.test.sh` hold one case for
    each case of the plan's section 8 that these commands and this script can show.
    `tests/run-all.sh` runs both.
20. The workflow passes on Linux, on macOS under bash 3.2, and on Windows.
21. Nothing changes for users: no skill calls the new code, and the plugin still loads
    two skills and one agent.
22. `AGENTS.md` names the new script, test, and commands, and the documented checks
    pass.

Out of scope for part 2: the task session's own stops and records, which are phase 2's
(someone else's commit before a review, the user's own `git rebase --abort`, checks
that run only after a rebase has ended, a new install of dependencies, a restart that
finds a commit with another message, and the loop's call of `copied-files.sh`); a base
reset before a merge, which is part 3's; a purge that lists hidden edits, which is part
4's; and the version, the changelog, and a merge to `main`.

### What the commands do, where the plan leaves it open

Every command prints `KEY=value` lines on standard output and explanations on standard
error, as in part 1.

- **The five decisions approved with the criteria.**
  - The sentence of `AGENTS.md` that nothing in this plugin commits names the one
    exception, the commits of `worktree.sh` on a task's own branch. The wording of the
    plan's section 5 waits for phase 3.
  - A copied file that a hook puts into the commit: the commit exists by then, and no
    command amends or resets, so `commit` names the file and the commit and exits 5.
  - A task folder with a sparse checkout is refused by all three commands.
  - `resolve-continue` stages nothing itself: the replayed commit holds what was staged.
  - `rebase` passes `-c rebase.updateRefs=false`, which works with every git, in place
    of the plan's `--no-update-refs`, which needs git 2.38; and `--merge`, so that the
    user's `rebase.backend` does not choose how it runs.
- **`commit`** computes what it would stage in a copy of the index, so that a refusal
  leaves the index as it is. The copy keeps the time of the index file (`cp -p`):
  otherwise git takes a same-size edit made in the second of the index's last write as
  no change, which a test of this part found. It requires the list of copied files to
  be a file, empty when nothing was copied, as `copy-local` writes it. It refuses with
  `HIDDEN_EDIT` for a file marked assume-unchanged or skip-worktree whose content as git
  would store it differs from the index, and for such a submodule, whose checkout it
  cannot compare; with `COPIED_FILE` for a copied file in what it would stage; with
  `TREE_STAGED` and `TREE_APPROVED` when that is not the approved tree; and for a third
  commit, a merge or a cherry-pick in progress, and unmerged paths. A commit that git
  or a hook refuses exits 3, with the changes left staged. Done, it prints `COMMIT`,
  `PARENT`, `TREE_APPROVED`, `TREE_COMMITTED`, and `HOOK_CHANGED`.
- **`rebase`** refuses uncommitted changes and files that git neither tracks nor
  ignores, and names each (`UNCOMMITTED`, `UNTRACKED`). It prints `BASE_MOVED=no` when
  the base is still the accepted base. The paths it checks are those rule 4 names:
  tracked in the base's tip or in a commit it replays and not in the task's tip; the
  tracked files it rewrites; and each path that a pick writes as git's merge works it
  out with `git merge-tree --write-tree`, writing nothing. The last holds where the
  merge takes a change because the base renamed a file or a folder, which the others
  miss; for it, each pick gets a commit of the tree so far on the pick's own parent,
  which no branch holds. Where that merge moves a file aside in a conflict, as
  `<path>~<label>`, any file named `<path>~` and more counts, or inside a folder so
  named, since a rebase labels the sides otherwise than merge-tree does. At, above, or below such a path, a file
  that git does not track stops the rebase (`IN_THE_WAY`, `THROUGH_LINK`,
  `MOUNT_POINT`, `LINE_BREAK`), and so does a folder above it that is another
  repository (`OTHER_REPOSITORY`), in which git lists no file; a tracked file there
  must be what git writes out (`LOCAL_BYTES`). A submodule among them stops it too
  (`SUBMODULE`). An untracked or ignored folder above a path does not: git writes into
  it and loses nothing there. A listing from which git passed over a folder it could
  not open stops it (exit 3), since git warns and goes on.
  Where git records that the file system ignores case, a file is found in any case of
  its letters, since without that git did not find an ignored `config.json` where the
  base tracks `Config.json`. Besides the decided flags it passes
  `--reapply-cherry-picks`, `--no-autostash`, and `--no-rerere-autoupdate`. Done, it
  prints `BASE_MOVED=yes`, `BASE_SHA`, `OLD_TIP`, `TIP`, and `NOTHING_TO_MERGE`, which
  is `yes` when the new tip is the base's tip; at a conflict, `ONTO`, `STOPPED_AT`, and
  a `CONFLICT` line for each file.
- **`resolve-continue`** takes a rebase of git's merge backend whose steps still to run
  are picks, as `rebase` starts it, and refuses with `UNMERGED`, `UNSTAGED`, or
  `UNTRACKED` while the resolution is not all staged. Its look at the paths covers what
  the picks still to run change, and what git's merge writes for them onto the staged
  resolution. Done, it prints `ONTO`, `TIP`, and `NOTHING_TO_MERGE`. A `pre-rebase`
  hook that refuses makes `rebase` exit 3; the message says that the branch and what
  git status shows are as before, and that the hook may have changed other files.
- **`copied-files.sh`** exits 0 with `none`, 1 with a line for each file it finds
  (`index:`, `staged deletion:`, `untracked:`, `commit <id>:`, or `target:`, then the
  path), and 2 for
  wrong arguments or a look that could not be made. In branch mode it asks
  `git rev-list --full-history <base>..HEAD` for each listed file. It compares targets
  by name, and follows a target that is on disk through links with `find -L`,
  comparing each file it reaches with each copied file as the same file on disk; a
  target from the root of the disk or with `..` is refused, and on Windows a
  backslash counts as a slash.
- **Shared with `switch`:** the look at the folders above a path. Part 1's cases pass
  unchanged.
- **git:** `commit` needs git 2.36 or newer, as `copy-local` and `switch` do, since it
  checks that git registers the task folder. `rebase` and `resolve-continue` need git
  2.38, for `git merge-tree --write-tree`, and refuse an older git.

### What is checked, and what is not

- **The review:** the review loop ran on the branch against `main` on 2026-12-03 until a
  round found nothing to fix. What it found was in the look at the paths a rebase
  writes, and in `copied-files.sh`: a file or a folder that the base renamed, to which
  git's merge takes a change; a file that git moves aside in a conflict, and a folder
  of that name; another repository above a path; a folder that git may enter and not
  list; an untracked file that `rebase` refused without naming it; the message of a
  refusing `pre-rebase` hook; a copied file whose deletion is staged; and a target that
  reaches a copied file through a link. Each fix has a case of the test files that fails
  without it. No finding was rejected.
- **The tests** pass `tests/run-all.sh` on Windows. Both `claude plugin validate
  --strict` commands exit 0, and the plugin still loads two skills and one agent. The
  cases of a folder that git may enter and not list need a folder of mode 300, which
  Windows does not give, so they are skipped there; a stand-in git that gives git's
  warning runs the same check on every system.
- **Not checked yet:** the workflow has not run on part 2, so bash 3.2 on macOS, the
  real symbolic links of Linux and macOS (the cases of `copied-files.sh` ran with
  junctions here), and the cases of mode 300 have not run. The commands were run with
  git 2.56 only; `rebase` and `resolve-continue` refuse a git older than 2.38, which was
  not tried.

## What comes next, in this order

1. **Finish part 2:** a run of the workflow on the three systems, above all for bash
   3.2, the real links of Linux and macOS, and the cases of mode 300. The Windows job
   may now take 45 minutes, the others 30: note how long it takes with part 2's cases.
2. **Part 3:** `merge`, as step 6 and step 7 of the plan's 4.7 describe it, with the
   cases of section 8 under "Merge".
3. **Part 4:** `retire` and `purge`, as step 8 describes them, with the cases under
   "Retire" and "Purge".
4. **The plan's phase 2**, then **phase 3**, which ends with the merge to `main` as
   release 0.9.0.

## Open items for later parts

- **Part 3:** `merge` refuses a range of which any commit holds a copied file (rule 8);
  `copied-files.sh` shows how to look for one in every commit of a range.
- **Part 3:** the merge takes the same lock as `switch`, and the same look at the
  folders above a path, for links and mount points. What a command says about a lock
  that was left behind needs the journal of a merge; part 1 names no command to
  remove a lock. What the review of part 1 found in `switch` applies to the merge's
  update of the main folder's files as well: a filter that must run and fails after
  git wrote some paths, a file that git could not delete, and a sparse checkout.
- **`switch` and sparse checkouts:** `switch` refuses a main folder with a sparse
  checkout. To refuse only rules that changed and are not applied yet, it would need
  `git sparse-checkout check-rules`, which came with git 2.41, over every entry of the
  index.
- **Phase 2:** `task new` passes `copy-local` the list file in the task's log folder,
  and the commit that the task's line records as the second argument of `create`. The
  plan's 4.2 says that two `task new` for one task do the same steps with the same
  result; for the copy that holds only because of the lock beside the list, which the
  plan does not name yet.
- **Phase 2, the gate:** it takes the approved tree from a copy of the index (rule 7).
  That copy must keep the time of the index file, as `commit`'s does (`cp -p`), or the
  gate can approve a tree without an edit that `commit` then stages, and `commit`
  refuses it.
- **Phase 2, the arguments:** `commit` takes the list that `copy-local` wrote, which
  the loop reads as `copied-files.txt` in the task's log folder; the task session keeps
  the tip, the accepted base, and the approved tree in the status file, and passes
  them. `task-run` reads the output keys listed under part 2.
- **The plan itself** does not yet name what part 1 added beyond it: the lock of
  `copy-local`, the outputs listed above, `--keep`, the detached switch, the refusal
  of a `dev` that another worktree uses and of a sparse checkout, and what `switch`
  checks after `git switch`. Nor what part 2 added: the arguments and outputs of its
  commands, exit code 4, the flags of the rebase in place of `--no-update-refs`, the
  copy of the index that keeps its time, and the paths that git's merge writes for each
  pick, which rule 4's wording misses where the base renamed a file or a folder.

## Open items outside this feature

These came up while 0.8.0 and 0.8.1 were made, and are not decided.

- `codex-config-changes.sh` does not follow a link out of a `.codex` folder, and it
  checks git's warning about a folder it could not open in a run of its own, apart
  from the listings whose paths it uses.
- The other test files that make repositories keep only `GIT_CEILING_DIRECTORIES`
  between themselves and a caller's git: a caller that exports `GIT_INDEX_FILE`, as a
  git hook does, reaches their fixtures. `tests/codex-config-changes.test.sh` and
  `tests/worktree.test.sh` clear git's repository-local variables first; clearing them
  once in `tests/run-all.sh` would cover every file.
- What `codex login status` prints reaches the conversation as the command's result,
  whatever the skill tells Claude not to repeat from it.
- Nothing checks a shell file for what bash 3.2 cannot read, apart from the macOS job
  of the workflow. Release 0.8.0 broke on a comment with an apostrophe inside a
  command substitution that spans lines.

## What is not in this repository

- **The review's records and the task file.** By this repository's rules they live in
  the loop's log folder, outside the repository, on the computer where the review ran.
  A review on another computer starts new ones; this file holds what such a review
  needs to know.
- **The maintainer's own rules for agents,** such as how many review rounds a task
  gets. They are in the maintainer's own configuration, not here.
