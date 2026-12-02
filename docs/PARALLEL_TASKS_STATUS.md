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
- **For users nothing has changed:** no skill calls the new script, and the plugin
  still loads two skills and one agent.
- **The plan's phase 0** is done; its results are in section 7 of the plan.
- **The plan's phase 1** is built in four parts, each with its own acceptance criteria,
  tests, checks, and review:
  1. The foundation of `worktree.sh`: `preflight`, `create`, `copy-local`, `hash`,
     `switch`, and the workflow's pin of bash. **Reviewed.** The workflow has yet to
     run on the fixes of its review.
  2. `commit`, `rebase`, `resolve-continue`, and `copied-files.sh`. Not started.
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
    `THROUGH_LINK`, `MOUNT_POINT`, `SUBMODULE`, and `LINE_BREAK`.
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
- **The fixes of the review** pass `tests/run-all.sh` on Windows, and both
  `claude plugin validate --strict` commands exit 0. The workflow has not run on them
  yet. Each system skips the cases it cannot build, and names them.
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

## What comes next, in this order

1. **Get a run of the workflow for the fixes of the review.** Push `parallel-tasks`;
   the draft pull request runs the workflow on the three systems. Fix what fails,
   above all under bash 3.2 and with the real links of Linux and macOS.
2. **Part 2:** `commit`, `rebase`, `resolve-continue`, and `copied-files.sh`, as the
   plan's sections 4.6 and 4.7 describe them (rules 2, 3, 4, 6, 7, and 8; steps 3 and
   5), with the cases of section 8 under "The task's branch and the base", "Rebase",
   and "Commit, copied files, and locked tests" that name these commands. Show the
   maintainer the acceptance criteria before any code.
3. **Part 3:** `merge`, as step 6 and step 7 of the plan's 4.7 describe it, with the
   cases of section 8 under "Merge".
4. **Part 4:** `retire` and `purge`, as step 8 describes them, with the cases under
   "Retire" and "Purge".
5. **The plan's phase 2**, then **phase 3**, which ends with the merge to `main` as
   release 0.9.0.

## Open items for later parts

- **Part 2:** `commit` will be the first command of this plugin that commits. The
  sentence of `AGENTS.md` that nothing in this plugin commits then needs the wording
  that the plan's section 5 gives it. The prototype's exit code 4, a conflict, comes
  back with `rebase`.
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
- **The plan itself** does not yet name what part 1 added beyond it: the lock of
  `copy-local`, the outputs listed above, `--keep`, the detached switch, the refusal
  of a `dev` that another worktree uses and of a sparse checkout, and what `switch`
  checks after `git switch`.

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
