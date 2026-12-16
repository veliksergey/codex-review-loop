# Parallel tasks: how far the build is

**Shelved on 2026-12-16.** The maintainer decided not to add parallel tasks to the
plugin. The branch keeps the work as it stood, in case it is taken up again: part 3b
was built, and its review stopped after round 4 of 7. Each round had found new cases
of the recovery, all fixed. Round 4's fixes passed the cases of the restart, but the
full test suite was not run after them.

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
  2. `commit`, `rebase`, `resolve-continue`, and `copied-files.sh`. **Done:** reviewed,
     and the workflow passes on it on Linux, macOS, and Windows.
  3. `merge`, in two halves with a review each, by the maintainer's decision of
     2026-12-04:
     - 3a, the merge as it runs forward, with its lock and its journal. **Built and
       reviewed;** the workflow passed on Linux and Windows, and its macOS job, which
       GitHub cancelled twice for want of a machine, is still to run.
     - 3b, what puts the main folder back after a merge that stopped, and the restart
       (`merge-resume`). **Built;** its review comes next.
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
- **The workflow** passes on 8fd1626: on Linux, on macOS under bash 3.2.57, and on
  Windows. There the cases of mode 300 ran on Linux and macOS, the cases of links in
  `copied-files.sh` ran with real symbolic links, and the cases of a file system that
  ignores case ran on macOS and Windows.
- **Not checked anywhere:** the commands ran with git 2.56 only; `rebase` and
  `resolve-continue` refuse a git older than 2.38, which was not tried.

## Part 3a

### What exists

| File | What it is |
|---|---|
| `plugins/codex-review-loop/skills/task/worktree.sh` | The command `merge`, beside the others; what a command says about the merge lock; the lock's removal with a merge's journal; and in `rebase`, no replay when the base's tip holds the task's change. |
| `tests/worktree.test.sh` | The cases of `merge`, after part 2's, and part 1's case of a switch's lock left behind, which now expects the command to remove it. |
| `AGENTS.md` | The row of the task skill, and, among the safety guarantees, the move of a base branch by `merge` as a second exception to "nothing in this plugin commits". |
| `docs/PARALLEL_TASKS_PLAN.md`, section 7 | Says that `merge` is built in two halves. |

### The acceptance criteria

The maintainer approved these on 2026-12-04, with the words "go with your
recommendations" to the proposal that held them and its eight decisions (below).

| Command | Runs in | Arguments |
|---|---|---|
| `worktree.sh merge` | the main folder | `<task-folder> <base-branch> <task-commit> <accepted-base> <copied-list>` |

`<task-commit>` is the task's recorded tip, and `<copied-list>` the list that
`copy-local` wrote. Steps 6a to 6d are those of the plan's 4.7, step 6.

1. Exit codes 0 merged, 2 usage, 3 refused or stopped before the base moved with
   nothing of the merge left in the main folder, and 5 stopped with the merge lock and
   its journal kept, or an unexpected failure.
2. Before it takes the lock, `merge` refuses, changing nothing: outside the main folder;
   for a folder that is not a task's own or not on its branch; for a task folder with
   uncommitted changes or untracked files; when the task's branch is not at
   `<task-commit>` (rule 2); when `<task-commit>` does not descend from
   `<accepted-base>`, or equals it.
3. Before it takes the lock, it refuses a change that touches a submodule entry.
4. Before it takes the lock, it refuses when a commit of the range adds, changes, or
   deletes a file on the copied-files list, also when a later commit deletes it again
   (rule 8), and names the file and the commit.
5. It holds the merge lock that `switch` takes, which names the task's branch and the
   operation `merge`.
6. Under the lock it refuses a base that is not the accepted base (rule 3):
   `BASE_MOVED=forward` for a tip that descends from it, `BASE_MOVED=other` otherwise.
   Of two merges started at the same moment, the second waits, then refuses with
   `forward`.
7. Under the lock it refuses a main folder that is not on the base, one with a merge,
   cherry-pick, revert, rebase, `git am`, or bisect in progress (a pending
   `git merge --no-commit` among them), and one with an unmerged entry.
8. Before it writes, it refuses and names the path for a staged change, an unstaged
   change (an edit or a deletion), or bytes that differ from what git writes out while
   git status shows nothing, at a path the change touches.
9. Before it writes, it refuses and names the path for an untracked or ignored file at
   or below a path the change adds, or where the change needs a folder; for a link, a
   junction, a mount point, or another repository above a path the change touches; and
   for a sparse checkout.
10. Before each step runs, it records it in a journal in the lock's folder, with the
    task's branch, the base, and the two commits; at 6a it records the index there.
11. It updates the main folder with `git read-tree -m -u`, checks each path against the
    task's commit and that the main folder is still on the base, and only then moves
    the base with `git update-ref --no-deref`, from the accepted base.
12. It merges a file that becomes a folder, a folder that becomes a file, and, where
    `core.symlinks` is false, a link the task adds.
13. After the move it checks the base, the entries of the paths the change touches, and
    every other entry as 6a recorded it: the user's staged and unstaged changes to
    other files are kept, and count as kept.
14. A base that becomes a symbolic ref to another branch before the move is moved
    itself; the other branch stays.
15. An update that git refuses before it writes exits 3, once the index and the paths
    are found as 6a recorded them. At `index.lock` it retries once after a second, then
    names the file and the command to remove it, and never removes it.
16. When the compare-and-swap refuses and the base's new tip holds the task's version of
    every path, it leaves the files, releases the lock, and exits 3 with
    `CHANGE_IN_BASE=yes`; the task's rebase then finds nothing to merge.
17. Until 3b, every other stop after the update began keeps the lock and the journal,
    names what it found, and exits 5, putting nothing back; a signal too.
18. A command that finds the merge lock reports by the journal: a merge step from 6b on
    begun and not ended, no command to remove the lock; a holder that runs, a switch's
    among them, a wait and no command; a holder that has ended with no such step open,
    the lock left behind and the command; a holder that cannot be told to run or not,
    no command.
19. `tests/worktree.test.sh` holds one case for each case of the plan's section 8 that
    3a covers, and each case of a merge stopped after the update checks that what
    existed only in the main folder is still there.
20. The workflow passes on Linux, on macOS under bash 3.2, and on Windows.
21. Nothing changes for users.
22. `AGENTS.md` names the command and the second exception, and the documented checks
    pass.

Out of scope for 3a, and 3b's: the copies of the files' bytes at 6a; the way back
after a compare-and-swap that refuses; putting back what a failed update or a failed
way back wrote (the plan's decision D16); and the restart, after a crash inside the
update or between the update and the move, after a file that git could not delete,
and at an `index.lock`. Phase 2's: the merge policy read again from the base's
instruction files, the count of returns to the rebase, the status file's record, the
merge question, and the report's note that no `post-merge` hook runs.

### What the command does, where the plan leaves it open

- **The eight decisions approved with the criteria.**
  - Part 3 in two halves, each with its own review: putting files back is where a
    mistake loses the user's files.
  - `merge` runs in the main folder and takes what it checks as arguments, as part 2's
    commands do.
  - The journal lives in the merge lock's folder, beside `holder`, and `merge` writes it.
    The plan's 4.8 has the task's status file record steps 6a to 6d. In the lock's
    folder, the status file keeps one writer, a command that finds the lock reads the
    journal beside its holder, and the lock and its journal are kept and removed
    together, as step 7 asks.
  - Until 3b, a stop after the update began keeps the lock and puts nothing back.
  - The check that the main folder is on the base reads `HEAD` as git shows it,
    following every symbolic ref, so a base that is a symbolic ref when the merge
    starts is refused. Reading one level only needs `git symbolic-ref --no-recurse`,
    which came with git 2.39. The move keeps `--no-deref`, for a base that becomes a
    symbolic ref later.
  - The command to remove a lock is named only when its holder is known to have ended
    and no merge step from 6b on is open. Part 1's case of a switch's lock left behind
    changed with it.
  - The tests make interruptions with a stand-in git around `read-tree`, `update-ref`,
    and `status`; on Linux and macOS an update also fails halfway for real, at a folder
    made read-only.
  - The safety sentence of `AGENTS.md` names the move of a base branch by `merge`; the
    wording of the plan's section 5 waits for phase 3.
- **The journal** is a file `journal` in the lock's folder: lines `branch:`, `base:`,
  `accepted:`, and `commit:`, then `step: 6a` to `step: 6d`, each written before its
  step, and `end: exit <code>` when the lock is removed. A step from 6b on with no end
  line after it is open. Step 6a also writes `index-6a`, the main folder's index as
  `git ls-files --stage -z` lists it; a check of the index that fails after the update
  leaves `index-found` beside it. The lock is removed with these, the end line first.
- **What `merge` prints.** Refusals before the update: `UNCOMMITTED`, `UNTRACKED`, and
  `TIP` for the task folder; `SUBMODULE`; `COPIED_IN_COMMIT=<commit> <path>`;
  `BASE_MOVED` and `BASE_SHA`; for the paths, `STAGED` (also an entry at a path the
  change adds, as `git add -N` makes), `UNSTAGED` (also an edit that the
  assume-unchanged flag hides), `LOCAL_BYTES`, `IN_THE_WAY`, `THROUGH_LINK`,
  `MOUNT_POINT`, `OTHER_REPOSITORY`, and `LINE_BREAK`; and `INDEX_LOCK`. Stops after the
  update began: `NOT_AS_BEFORE` and `INDEX_CHANGED` after a failed update; `NOT_UPDATED`,
  `NOT_DELETED`, `INDEX_DIFFERS`, and `BRANCH` before the move; `BASE_SHA` and
  `CHANGE_IN_BASE` after a refused move; and `LOCK`, the lock that stays. Done:
  `MERGED`, `BASE`, `FROM`, `HEAD_SHA`, and a `KEPT` line for each of the user's own
  changes that git status shows afterwards.
- **What it checks beyond the plan's words.** The task folder has no operation in
  progress. A tracked `.gitattributes` with an unstaged change stops the merge at step
  6a (`UNSTAGED`), also one the change does not touch: git writes the files with the
  attributes of the index, and the checks read the ones on disk, so such a merge would
  otherwise stop after the update and keep the lock (observed with git 2.56 for a file
  the task adds). Step 6a records what stands at a path the change adds, so that the
  look after a refused update finds it as it was: where the file system ignores case, a
  path the task renames by case alone already names the file it renames. A deleted path
  counts as gone when a folder with files the task tracks
  stands there, or, where the file system ignores case, the file under the name the
  task gives it; a path behind a link of the task's is not looked at. The index is
  compared with what step 6b makes before the move too, not only after it. A path that
  the skip-worktree flag left out of the main folder counts as nothing to lose, as in
  `switch`. A task whose commit changes no path merges as the move of the base alone.
- **`rebase`, after a merge that found its change in the base:** when the base's tip
  holds the task's version of every path the task changed since its accepted base, the
  comparison that the plan's step 5 makes before it calls a change already in the base,
  `rebase` replays nothing: it runs `git rebase --onto <base tip> <task tip>`, which
  moves the branch to the base's tip, and reports `NOTHING_TO_MERGE=yes`. Replaying
  each commit of a task whose two commits change one line conflicted there, where
  criterion 16 asks for nothing to merge. Rule 4's checks then cover what that move
  writes, the paths that differ between the two tips; the paths of the task's own
  commits are checked only for a rebase that replays them, so that a file an earlier
  commit tracked, and a later one ignores, does not stop a rebase that never writes it.
  A task that changes no path in all, as one whose second commit undoes its first, has
  nothing to merge: its rebase replays nothing either, as the merge's own comparison
  counts it.
- **What a lock's report prints**, beside part 1's keys: `LOCK_STEP` (the last step of
  the journal, `ended`, or empty), `LOCK_OPEN`, and `LOCK_LEFT_BEHIND` (`yes`, `no`, or
  `unknown`). The lock that `copy-local` holds beside its list has no journal, so its
  report names the command once its holder has ended, too.
- **git:** `merge` needs git 2.36, as `copy-local` does.

### What is checked, and what is not

- **The review:** the review loop ran on the uncommitted changes on 2026-12-04, six
  rounds, until a round found nothing to fix. What it found: the merge's list of the
  paths it changes, which the look for untracked files wrote over, so that the check
  for a change in the base compared only the added paths; a path that the task renames
  by case alone where the file system ignores case, which made a refused update look
  like a change; a case of a stop after the update that did not check the user's own
  files; and three cases where the task's rebase after a change found in the base did
  not report nothing to merge: a task of two commits that change one line, a task
  whose earlier commit tracked a file that a later one ignores, and a task whose second
  commit undoes its first. Each fix has a case of the test file that fails without it.
  No finding was rejected.
- **The tests** hold 78 cases of `merge`. On Windows 76 pass, and two skip: the folder
  made read-only and the mount point, which run on Linux and macOS. A merge with a
  real symbolic link above a changed path ran here too, by hand. Copies of the script
  with a guard taken out failed the cases that cover it, for five guards: the staged
  check, `--no-deref`, the check for a change in the base, the look after a failed
  update, and the refusal of a `.gitattributes` with an unstaged change.
- **The workflow** passed on part 3a on Linux and Windows. Its macOS job did not run:
  GitHub cancelled it twice for want of a machine. Bash 3.2 on macOS and the real
  symbolic links of macOS are not checked on part 3a yet; Linux ran its read-only
  folder and its mount point.

## Part 3b

### What exists

| File | What it is |
|---|---|
| `plugins/codex-review-loop/skills/task/worktree.sh` | In `merge`: the copies that step 6a keeps, the way back after a compare-and-swap that refuses, and the recovery that puts back what a failed update or a failed way back wrote. The new command `merge-resume`. What a stop and the lock's report say of it. |
| `tests/worktree.test.sh` | The cases of the way back, the recovery, and `merge-resume`, after 3a's; 3a's cases of a stop after the update, which now expect the files put back, or the restart. |
| `AGENTS.md` | The row of the task skill, and the move of a base branch by `merge-resume` among the safety guarantees. |
| `docs/PARALLEL_TASKS_PLAN.md`, section 7 | Names `merge-resume`. |

### The acceptance criteria

The maintainer approved these on 2026-12-10, with the words "go with your
recommendations" to the proposal that held them and its nine decisions (below).

| Command | Runs in | Arguments |
|---|---|---|
| `worktree.sh merge` | the main folder | as in 3a |
| `worktree.sh merge-resume` | the main folder | `[finish\|back] [--holder-ended]`; the rest comes from the journal |

1. Exit codes keep their meaning: 0 merged; 2 usage; 3 refused, or stopped before the
   base moved with nothing of the merge left in the main folder (now also after the
   files were put back and the lock released); 5 lock and journal kept, with each path
   or entry left named, or an unexpected failure.
2. At step 6a, `merge` keeps in the lock's folder a copy of the bytes of each path the
   change touches that exists in the accepted base, with its type, its mode, and the
   hash of its bytes (`hash-object --no-filters`); the copies go when the lock does.
3. When the compare-and-swap refuses and the base's new tip does not hold the task's
   change, `merge` makes the two checks (each touched path still as step 6b left it; no
   untracked or ignored file at or below a path the way back writes), records
   `step: back`, and runs `git read-tree -m -u <task> <accepted>`.
4. After it, also when git reports success, it checks the files, the deletions, and the
   index entries against step 6a's record. All back: it releases the lock and exits 3
   with `PUT_BACK=yes`. A check of criterion 3 that fails: it puts nothing back, names
   the path, keeps the lock, and exits 5. It never moves the base.
5. Before the way back and before any recovery writes, it checks again that no link,
   junction, or mount point stands above a path it writes.
6. Recovery (D16), after a failed update, a failed way back, or one that git reports
   done but is not: each touched path is compared by type, mode, and bytes on disk with
   the accepted base's version and the task's. The accepted base's version stays; the
   task's version, or nothing where the task deletes, is written back from the copy
   after its hash is checked, or removed where the task added it; anything else is left
   untouched and named (`LEFT_PATH=`).
7. Where the change also touches a `.gitattributes` file, a path counts as the task's
   version only when that can be told with the attributes on disk; otherwise it is left
   and named.
8. A file that became a folder, and a folder that became a file, are undone in the order
   that works; a folder that holds anything else by then is not removed, and is named.
9. Index entries are put back one by one: the task's entry becomes step 6a's; one that
   is step 6a's stays; one that is neither is left and named (`LEFT_ENTRY=`); no other
   entry is touched.
10. At the end it compares the index and the paths with step 6a's record: anything left
    keeps the lock and the journal and exits 5; all accounted for releases the lock and
    exits 3 with `PUT_BACK=yes`.
11. Recovery writes only over a file that is exactly the task's version, or where nothing
    is: nothing that existed only in the main folder is overwritten.
12. `merge-resume` refuses, changing nothing (exit 3), with no merge lock, with no step
    open in its journal, while its holder runs, or when that cannot be told and
    `--holder-ended` was not given. Otherwise it takes the lock over; a second
    `merge-resume` at the same moment refuses.
13. A leftover `index.lock` stops it before any recovery: it reports git's message, what
    the commands that only read show, and the command to remove it; it never removes
    it; exit 5.
14. A crash inside the update (the index is still step 6a's) is put back by the recovery.
15. A crash between the update and the move (the index holds the task's entries, the base
    is the accepted base): without a choice it changes nothing and exits 5 with
    `ASK=finish-or-back`; with `back` it runs the way back; with `finish` it makes the
    two checks, then step 6c's checks, the move, and step 6d.
16. A file git could not delete (`NOT_DELETED`): with `finish`, `merge-resume` deletes it
    when its bytes are still step 6a's, checks again, and goes on.
17. Other open steps: a base already at the task's commit gets step 6d's checks and exits
    0 with `MERGED`; a base elsewhere is handled as in criterion 3 (or
    `CHANGE_IN_BASE`); an open `step: back` is recovered with the two versions the other
    way round, from the trees, not the index.
18. A file the user edited after a crash, or bytes a filter maps to the task's version
    though someone else saved them, is left untouched and named.
19. A stop now says what was put back and what was left; a command that finds the lock
    with a journal step open names `merge-resume` as the way on, and still gives no
    command to remove the lock.
20. `tests/worktree.test.sh` holds one case for each remaining section-8 "Merge" case,
    and each interrupted case checks that what existed only in the main folder is there.
21. The workflow passes on Linux, on macOS under bash 3.2, and on Windows.
22. Nothing changes for users; `AGENTS.md` names `merge-resume`; the status file and the
    plan are updated; the documented checks pass.

Out of scope for 3b, and phase 2's: the status file's record of steps 6a to 6d, the
merge question, the board, `task resume` calling `merge-resume`, and the report's note
that no `post-merge` hook runs. Part 4's: `retire` and `purge`.

### What the commands do, where the plan leaves it open

- **The nine decisions approved with the criteria.**
  - The restart is a command of its own, `merge-resume`, that reads the journal, as
    `resolve-continue` goes on with a rebase.
  - Where the plan has the restart ask the user, `merge-resume` exits 5 with
    `ASK=finish-or-back` and changes nothing; the caller asks, and runs it again with
    the answer. The four exit codes stay.
  - It does not take a lock over while its holder runs; where that cannot be told,
    `--holder-ended` is the user's word that it ended (the plan's step 7). A folder that
    `mkdir` makes inside the lock's folder keeps two restarts from both going on.
  - The copies are one file per path under `copies/` in the lock's folder, named by the
    path's place in the list of changed paths; a link's copy is its text. No size limit.
  - A plain file is written back by copying, then its mode set, then its bytes checked;
    a link by git from an index of its own, since a link has no filters.
  - The index entries are put back with one `git update-index --index-info` of those
    entries only.
  - `.gitattributes`: the accepted base's side is judged by step 6a's hash of the bytes,
    so attributes never matter there; the task's side by what git writes out under the
    attributes on disk.
  - The tests cut a run short with a stand-in git that kills the script inside a step;
    on Windows a PowerShell process holds a file open, and those cases skip where there
    is none.
  - Part 3b is reviewed as a whole, with the same loop; it is not split further.
- **What git does, observed with git 2.56 on 2026-12-10.** `git read-tree -m -u` writes
  the files with the attributes of the index it builds, so step 6b writes with the
  task's `.gitattributes`: a task that set `eol=crlf` got CRLF. So a path counts as the
  task's version only when each `.gitattributes` the change touches is on disk the
  task's version, or gone where the task deletes it. The recovery judges every path
  before it writes any, and writes a `.gitattributes` last, so that a recovery cut short
  does not change how the rest is judged the next time. On Windows, with a file held
  open by a process that allows reading only: for a file the change edits, `git
  read-tree -m -u` printed "unable to unlink old", exited 128 at once, had written the
  other files, and left the index as it was; for a file the change deletes, it printed
  a warning, exited 0, left the file, and wrote the index. No prompt, and no wait.
- **The record of step 6a** in the lock's folder: `differs`, the changed paths as
  `git diff-tree --raw -z` lists them; `kinds`, one line for each, what step 6a found
  there (`compared file <hash>` or `compared link <hash>` for a path in both trees);
  `absent`, the folders that were not there; `index-6a`; `attrs-6a`, below; and
  `copies/<n>`. A restart needs each of them; they go with the lock.
- **The rest of what decides how git writes files**, recorded in `attrs-6a`: the
  `.gitattributes` of each folder above each path the merge changes, ignored or not,
  `info/attributes`, and the global attributes file, by the hash of their bytes, and
  of a link both its text and the bytes it leads to, which git reads; what the
  system's attributes file sets for each of those paths, as `git check-attr -a` reads
  it in an empty repository of the run's own, since only `git var GIT_ATTR_SYSTEM`,
  from git 2.42, gives that file's place; and the settings `core.autocrlf`, `core.eol`,
  `core.attributesFile`, `core.checkRoundtripEncoding`, `filter.*`, and `attr.*`. A
  recovery that finds any of it changed counts no path as the task's version, and the
  way back does not start (`ATTRIBUTES_CHANGED=yes`, exit 5): git's way back writes
  over a file that its clean filter maps to the index's version. A `.gitattributes`
  that the task deletes, gone from the folder while the index still holds it, is not
  read from the index (observed with git 2.56).
- **The claim of a restart:** a file `resume-of-<pid>` in the lock's folder, named by
  the holder's process, that holds the restart's own process from the moment it exists:
  a hard link that `ln` makes to a file the restart wrote, which fails when the name
  exists. A restart that finds a claim is refused while that restart runs, also with
  `--holder-ended`; refused without `--holder-ended` when that cannot be told; and
  otherwise tries the next name. After its claim and before it writes the holder file,
  the holder and the journal must still be as it read them; otherwise it lets go of its
  claim and refuses, so that it never takes over the lock of a merge that started since.
- **A rename by case alone**, where the file system ignores case: the old and the new
  name are one file. `finish` does not delete it as a leftover of the old name, and the
  recovery writes the old name back from its copy when the file holds the task's
  version under the new name.
- **An entry in the way.** Git drops an index entry that stands in the way of one it
  adds: a file in place of a folder above it, or an entry below it. The recovery does
  not put back an entry that such an entry staying in the index is in the way of; it
  names both (`LEFT_ENTRY`), and keeps the lock.
- **A folder the task made a link of.** The recovery removes the task's link first, and
  writes back the accepted base's paths below it from their copies, rather than judging
  them through the link.
- **A sparse checkout** stops `merge-resume` as it stops `merge` (exit 3, nothing
  changed, the lock kept): git's way back would apply its rules to every path.
- **A base that took the change by hand.** Before the index tells whether an update was
  cut short, a base that moved to a commit holding the task's change ends the restart
  with `CHANGE_IN_BASE=yes`, the files as they are, and the lock gone, also when an edit
  was staged since.
- **The index after a crash.** The recovery's last check, and the steps 6c and 6d of
  `merge-resume`, compare the entries of the paths the change touches only, since the
  user may stage other files between a crash and a restart. `merge` itself keeps 3a's
  check of the whole index.
- **Where `merge-resume` finds the merge**, from the journal, the base, and the index:
  an open way back is recovered; a base at the task's commit gets step 6d; an index
  without the task's entries is a crash inside the update, and is recovered; a base
  elsewhere gets the way back, or `CHANGE_IN_BASE=yes`; otherwise the merge stopped
  between the update and the move, and it asks.
- **What the commands print**, beside 3a's keys: `PUT_BACK=yes`; `LEFT_PATH` and
  `LEFT_ENTRY` for what the recovery left; `ENTRY_CHANGED` for an entry that is not the
  one step 6b made; `ATTRIBUTES_CHANGED=yes`; `RESUMED_AT`, the journal's open step;
  and `ASK=finish-or-back`.
  `NOT_UPDATED`, `NOT_DELETED`, `IN_THE_WAY`, and `INDEX_LOCK` keep their meaning.

### What is checked, and what is not

- **The review:** four rounds of seven, stopped when the work was shelved. They found
  fourteen findings, all valid and fixed, each with a case that failed before its fix.
  No round came back without findings.
- **The tests** hold 137 cases of `merge` and `merge-resume` on Windows, 59 more than
  3a's. In the last full run, before round 4 added three, 130 passed on Windows and
  four skipped; the three passed in a run of the restart's cases alone. The skips: the mount point and three cases of a
  read-only folder, which run on Linux and macOS; there, the five cases of a file held
  open skip instead. The case of the system's attributes file runs only where
  `git var GIT_ATTR_SYSTEM` names a file that sets something for a kind of file, as on
  Windows. Copies of the script with a guard taken out failed the cases that
  cover it, for four guards: the check that a file is the task's version, the
  attributes on disk in that check, the look for a link above a path before the way
  back, and the same look before the recovery writes. Without the last, the recovery
  wrote through a junction into the folder it led to.
- **Not checked yet:** the workflow on part 3b.

## What comes next, in this order

1. **Part 3b:** its review, then a run of the workflow on the three systems, which also
   runs part 3a's macOS job.
2. **Part 4:** `retire` and `purge`, as step 8 describes them, with the cases under
   "Retire" and "Purge".
3. **The plan's phase 2**, then **phase 3**, which ends with the merge to `main` as
   release 0.9.0.

## Open items for later parts

- **Phase 2, the restart:** `task resume` calls `merge-resume`, asks the user when it
  prints `ASK=finish-or-back`, and asks before it passes `--holder-ended`.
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
  pick, which rule 4's wording misses where the base renamed a file or a folder. Nor
  what part 3a added: the journal in the lock's folder in place of the status file's
  record of steps 6a to 6d (4.8), the arguments and outputs of `merge`, the refusal of
  a `.gitattributes` with an unstaged change, the check of the index before the move,
  the command to remove a lock left behind, and the rebase that replays nothing when
  the base already holds the task's change, which step 5 assumes of every rebase. Nor
  what part 3b added: the command `merge-resume`, its arguments and outputs, the exit
  that asks the caller to choose, the record of step 6a in the lock's folder, and the
  comparison of the touched paths' entries alone at a restart.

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
