# Parallel tasks: plan

Prepared on 2026-11-24 against plugin 0.7.0, `main` at `2a99609`, and updated on
2026-11-25 with the maintainer's decisions and then, until 2026-11-27, with what
readings of the whole plan for gaps found. It plans a feature that is not built yet:
several tasks in one repository at the same time, each in its own folder and branch,
each reviewed by the loop, each merged back into a base branch, automatically when the
task ends clean and the user allowed it, otherwise after the user's OK. Section 10
records the decisions, and section 7 starts with the experiments that must pass
before any code is written.

Terms used throughout:

- **Main folder**: the repository's own checkout, where the user normally works.
- **Task**: one request, taken from the user's words to a merge.
- **Task folder**: a git worktree beside the main folder that holds one task's branch.
- **Base**: the branch a task starts from and merges into.
- **Accepted base**: the commit of the base that a task last built on: the commit it
  started from, or the base's tip at its last rebase (4.7, rule 3).
- **Control session**: the user's ordinary Claude Code session in the main folder.
- **Task session**: a Claude Code session whose working directory is a task folder.
- **Agent view**: Claude Code's screen for background sessions, opened with
  `claude agents`.
- **The loop**: this plugin's review loop as it is today,
  `/codex-review-loop:codex-loop`.
- **The board**: the table of every task of a repository that
  `/codex-review-loop:task status` prints (4.5).
- **Retire** and **purge**: the two stages of cleanup. Retiring moves a task's folder
  aside and deletes nothing of it; a purge deletes a retired folder later (4.7,
  step 8).
- **The prototype**: `worktree-task` 0.3.0, a separate plugin by this repository's
  owner, at commit `3a7a44b`. It runs one task per terminal in a worktree beside the
  main folder, reviews it, and merges it after the user's OK.

## Summary

**The design (decision D1): one terminal for the user, one background session per
task, and the review state in text files that one command turns into a table.**

- **Not everything in one conversation.** Running every task inside one session, as
  subagents, keeps each task's work in its own context, but every exchange with the
  user has to pass through that one session: Claude Code removes `AskUserQuestion`
  from every subagent, and background subagents raise every permission prompt in the
  main session. With several tasks, that session becomes a switchboard for all their
  questions and approvals, which is the request's worry, "too much text in one place",
  in another form.
- **The user keeps one terminal: the control session in the main folder, on `dev`.**
  From there, one command creates a task: its folder and branch, its task file, and a
  background Claude Code session that works in that folder. Claude Code's agent view
  already shows one row per background session, grouped as needs input, working, and
  completed, with a one-line summary, a peek panel to answer without leaving the list,
  and a full conversation one key away. It opens from the control session with `←` on
  an empty prompt. Claude Code's own comparison of its parallel features recommends
  agent view when "you hand off independent tasks and check back later", and
  worktrees when the tasks touch the same files.
- **The plugin adds what agent view cannot know: where each review stands.** Each
  task keeps its record outside the repository, in the loop's log folder for that
  task folder: the task file, a status file, every review round, and the final
  report. `/codex-review-loop:task status` prints one table of every task of the
  repository, in progress and done: its phase, its review round and verdict, its open
  findings, what it waits for, and the user's next step.
- **Folders, branches, base.** A task folder is `../<repo>-<slug>` on the new branch
  `task/<slug>`, started from the base. The base is the branch checked out in the main
  folder when the task starts, which the user chooses before giving tasks, usually
  `dev`. A task for `main` or `master` asks the user to confirm first, and offers to
  switch to `dev` (decision D3).
- **Approvals.** One is planned for every task: the OK that starts it, after the user
  has seen the acceptance criteria, which also shows whether the task merges on its
  own when it ends clean. A second OK, to commit and merge, comes when the task does
  not end clean, when the user set it to ask, or when its base is `main` or `master`.
  Two more come in the control session: one retires the folders of finished tasks,
  moving them aside and deleting nothing of them, only the task's session, and one
  purges retired folders later, deleting only what it listed. Everything else asks
  only when it must: a question the request leaves open, a permission prompt, a
  finding the loop escalates, a conflict, or the user giving a task up. In between,
  the work runs on its own: folder, branch, local files, dependencies, tests written
  first when they help, implementation, checks, review rounds with their fixes,
  report, commit, rebase, checks again after a rebase and a review again when it is
  needed, and a fast-forward merge.
- **A clean task merges on its own (decision D5).** It merges without asking only
  when every condition of 4.7, step 2 holds: the latest review found nothing at all,
  P3 included; no finding was rejected or overridden; nothing is left for the user to
  answer or decide; the reviewer confirmed every acceptance criterion; no locked test
  changed; and the checks pass on the commit that lands. It never merges on its own
  into `main` or `master`, and it gets a new review after any rebase onto a moved base
  (decision D13). The board shows every automatic merge with its time and commit.
- **Reuse the prototype's git steps.** Its `worktree.sh` creates, commits, rebases,
  merges, and removes task folders, with guards that its 973-line test file checks. The
  prototype's workflow runs that file on Linux, macOS, and Windows, and its run at
  `3a7a44b` passed. This plan ports them and adds what they lack for tasks that run at
  the same time: one merge at a time, from the exact base commit to the exact commit
  that was checked; a guarded way to resolve a conflict and to give a task up; guards
  for files git does not show, which a rebase or a removal would otherwise overwrite
  or delete without asking; and a cleanup that moves folders aside and deletes only in
  a later purge. The prototype's tests-first stage comes too: for a bug fix or
  behavior a test can check, a separate test-author agent writes the tests from the
  request before the code exists, and they are locked. Its Claude review stage stays
  out of the first release (decision D7).
- **Experiments first.** Several facts the design needs are undocumented, such as
  whether a session can start a background session from its shell. Phase 0 checks
  them before any plugin code exists, those that could overturn the most first, and
  stops at the first failure (decision D10).

## 1. The request and where this plan answers it

| The request asks | Short answer | Section |
|---|---|---|
| Work on several tasks with Codex reviews in one repository at the same time | One task folder, branch, and task session per task. The loop runs inside each task folder with that folder's own task file and logs. | 3, 4.2, 4.6 |
| A new folder and branch per task, merged back into `dev` by default, or `main` | `../<repo>-<slug>` on `task/<slug>`. The base is the branch checked out in the main folder, usually `dev`; `main` needs the user's confirmation first, and a repository without `dev` uses the branch checked out. One commit per task, rebased and fast-forwarded into the base: on its own when the task ends clean and the user allowed it, never into `main`; otherwise after the user's OK. A fix after that commit is a second commit, only after the user's OK. | 4.1, 4.7 |
| Everything in one terminal, or one terminal on `dev` that creates folders and branches and keeps the work, the review results, and the status in text files | The second, with Claude Code's agent view in that same terminal for the sessions, and the record in text files outside the repository. | 2, 3, 4.4 |
| Easy to use, and clear what happens in every task, in progress or done | Agent view for what each session is doing now; the board for review state and next steps; the task's files for the full record. | 4.5 |
| Automate as much as possible, with the user's approval when needed | Eleven approval points: three come with every task, its start, the retirement of its folder, and its purge; the merge approval comes unless the task ends clean and merges on its own, or the base already holds the change; the others only when something needs the user or the user gives a task up. | 4.3, 4.7 |

## 2. Ways to watch and steer several tasks

Read on 2026-11-24: Claude Code's pages on running agents in parallel, agent view,
worktrees, subagents, agent teams, cross-session messaging, and permissions, and the
help of Claude Code 2.1.331; the prototype's code; and current third-party tools
(section 12).

| Option | What the user watches | Who can ask the user | Verdict |
|---|---|---|---|
| A. Every task in one conversation: the control session starts one subagent per task, each in its own worktree | The control session: each subagent works in its own context and returns a summary | Only the main conversation. `AskUserQuestion` is removed from every subagent, and background subagents raise every permission prompt in the main session, so the control session relays every question and approval of every task. | Rejected |
| B. One interactive terminal per task, as in the prototype | One terminal per task, with no overview | Each terminal | Not built: the design only if spike S1 or S2 fails (decision D1) |
| C. One control session; every task a background session in its own task folder; agent view for sessions, a board for reviews | Agent view: one row per task with its state and a summary. The board: review state and next steps. The files: the full record. | Each task session, reached from agent view by peek or attach | **Chosen** (decision D1) |
| D. An agent team: the control session leads, each task is a teammate | Split panes, or an in-process panel | The lead and the teammates | Rejected: experimental and off by default, and agent teams "don't isolate teammates in worktrees" |
| E. A third-party manager of sessions and worktrees | Its own screen | Its own screen | Not chosen; see below |
| F. Claude Code on the web: each task a cloud session | A browser | A browser | Not chosen: the loop runs the user's local Codex CLI against a local checkout, and a cloud session has neither |
| G. Projects: one conversation at claude.ai/code or in the desktop app that starts parallel threads, in the cloud or, through Remote Control, on the user's computer, and shows which need the user | That conversation | The project's conversation | Not chosen for the first release: a public beta on some plans, outside the terminal this plugin runs in; whether a thread on the user's computer loads this plugin and runs the loop is not verified |
| H. A dynamic workflow: a script that runs many subagents, with their progress in `/workflows` | `/workflows` in one session | Only the main conversation: its workers are subagents | Rejected for option A's reasons: it suits one job split into many parts, not separate tasks with their own questions and approvals |

Why C over B: B works, and the prototype proves its git steps, but the user has to
open, arrange, and remember one terminal per task, and nothing shows all tasks at
once. C keeps one terminal and adds two overviews, agent view for sessions and the
board for reviews. Each task still has its full conversation, one key away. B is not
built alongside C: it becomes the design only if phase 0 shows that C cannot work,
because spike S1 or S2 fails (decision D1). Until then, a user whose organization
turns agent view off cannot run parallel tasks, and the review loop works for that
user as before.

Why C over E: a survey of current tools (section 12) found that the purpose-built ones
converge on the shape agent view has: one list with a state per task, a way to peek at
or attach to one task, and a notification when a task needs input. Several of them are
built on tmux, which does not run natively on Windows; several changed status in 2026,
such as Crystal, deprecated for its successor, Vibe Kanban, which announced its sunset,
and git-worktree-runner, archived; the desktop apps are separate products; and none of
them runs this plugin's review loop or knows its review state. Agent view comes with
Claude Code, runs on Windows, and needs nothing else installed.

The request's two options are closer than they look. The tools converge on one view
that lists every task in one line and opens one task at a time. That is the request's
second option, one terminal on `dev`, without a terminal for each task.

What C relies on, from Claude Code's documentation (agent view page, read
2026-11-24):

- `claude --bg --name "<name>" "<prompt>"` starts a background session in the current
  directory and prints its short id. `claude agents --json` is "the supported way to
  read session state from outside Claude Code": for each session its `cwd`, `kind`,
  `id`, `name`, `state` (`working`, `blocked`, `done`, `failed`, `stopped`), and while
  its process runs, `status` (`busy`, `waiting`, `idle`) and `waitingFor`
  (`permission prompt`, `input needed`, and others).
- Agent view groups sessions as pinned, ready for review, needs input, working, and
  completed. A row shows the name, a one-line summary written by a small model, and
  the age. `Space` opens a peek panel to read the latest output or question and to
  reply; `Enter` attaches for the full conversation; `←` detaches. While agent view
  is open, Claude Code notifies the terminal when a session starts needing input,
  finishes, or fails. In a regular session the footer counts the background
  sessions waiting for input, such as `← 2 agents`.
- Background sessions keep running when agent view or the terminal closes: a
  supervisor process hosts them. They stop when the computer shuts down, and
  `claude respawn <id>` restarts one.
- Limits: agent view is a research preview, so its screen and keys may change; every
  background session uses the subscription's quota on its own; the `--cwd` filter and
  the `@<repo>` picker leave out worktrees created outside the repository, such as
  `../feature`, although their sessions are listed in the default view.

## 3. The design in one picture

```text
main folder, on dev                        task folder ../<repo>-<slug>, on task/<slug>
control session                            task session (background)
─────────────────────────────────────      ─────────────────────────────────────────────
/codex-review-loop:task new "<request>"
  questions, criteria, slug, base,
  merge: automatic when clean, or ask
  user's OK ──▶ folder + branch from dev,
               listed local files copied,
               task file + status file,
               session started  ─────────▶ install dependencies, baseline checks
                                          tests first when they help: written by
                                            the test-author agent, failing, locked
                                          implement until the checks pass
                                          review loop: Codex rounds, fixes, report
                                          clean: no question; otherwise
                                          "Commit and merge into dev?" ◀── user's OK
                                          one commit, rebase onto dev
                                          checks again when dev moved; review again
                                            before an automatic merge, or when dev
                                            changed the same files
  dev fast-forwarded  ◀───────────────── merge (fast-forward only, guarded)
/codex-review-loop:task status   the board: every task, any time
/codex-review-loop:task clean    ends finished tasks' sessions, moves their folders aside
/codex-review-loop:task purge    later: deletes retired folders, only what it listed
/codex-review-loop:task stop, resume, abandon
                                 pauses a task, starts a lost session again, gives a task up
← or claude agents               agent view: what each session does, what needs you
```

## 4. Design

Each rule of the design is specified in one place. Where another passage needs it,
that passage says only what the reader needs there and names the place, so a change
to a rule is made where the rule is specified:

| What | Specified in |
|---|---|
| The task folder, the branch, the slug, the task id, the base, and the offered switch to `dev` | 4.1 |
| The commands of the control session, what the task session does, tests first, and how a session starts | 4.2 |
| The approvals, what a permission answer covers, and the merge setting | 4.3 |
| The record files, and the states of a task's line in `tasks.md` | 4.4 |
| The phases, the fields of the status file, and the board | 4.5 |
| The loop in a task folder: its three new scripts, the rounds, trust, reviews at the same time, and cost | 4.6 |
| The rules every git step keeps: identity, exact commits, the base, what a rebase may write, cleanup, edits git hides, the approved tree, copied files, and one writer at a time, with the pause request and the locks | 4.7, rules 1 to 9 |
| The gate, the automatic merge and its conditions, the commit, the review after it, the rebase with its conflicts, the merge with its recovery, the merge lock, and retiring and purging | 4.7, steps 1 to 8 |
| Stops, failures, and what a restart reads | 4.8 |
| The limits of parallel work, and when a task counts as active | 4.9 |
| What the guards are for, and what the steps assume | 4.10 |
| The new wording of the safety rules | 5 |
| The experiments, and what follows from each | 7 |
### 4.1 Folders, branches, and the base

- **Task folder:** `../<repo>-<slug>`, beside the main folder, created with
  `git worktree add --no-track -b task/<slug> <folder> <base commit>`, as the
  prototype's `create` does.
- **Why beside the main folder, not under `.claude/worktrees/`** where
  `claude --worktree` puts its worktrees:
  1. The loop names its log folder after the folder name of the repository root
     (`log-dir.sh`), and the task-file rule that setup installs in
     `~/.claude/CLAUDE.md` says the same. Beside the main folder that name is
     `<repo>-<slug>`, so each task gets its own task file and logs with no change to
     the loop or to the installed rules. Under `.claude/worktrees/<slug>` it would be
     `<slug>` alone, and two repositories with a task of the same name would claim one
     log folder, which `log-dir.sh` refuses.
  2. A folder inside the main folder is seen by tools that scan it, such as test
     runners, type checkers, and an IDE's index, unless each repository ignores it.
     Claude Code's own page advises adding `.claude/worktrees/` to `.gitignore`.
  3. `claude --worktree` cannot start from a named branch: `worktree.baseRef` takes
     only `fresh` or `head`, and the page says to create the worktree with git to
     start from a specific branch.
- **Branch:** `task/<slug>`. The slug is `--name`, or a short name derived from the
  request: lowercase letters, digits, and inner hyphens, at most 40 characters.
  `task new` refuses a slug whose folder or branch exists, and one whose log folder
  `~/.claude/codex-reviews/<repo>-<slug>/` names another repository in its
  `repository-root.txt`, before it creates anything.
- **Task id:** each task also gets an id, its start time and slug as
  `<yyyymmdd-hhmmss>-<slug>`, so that a slug used again after a cleanup names a new
  task, not the old one. `task new` allocates it under the lock of `tasks.md`
  (4.7, rule 9) and refuses an id that `tasks.md` already holds, so two tasks started
  in the same second get different ids, and the second of two with the same slug
  stops. Under the same lock it also refuses a slug that a line of `tasks.md` holds
  for a task in any state but `purged` or `cancelled` (4.4), whatever its id, so that
  two control sessions that approve the same slug a second apart cannot both reach
  that slug's folder, branch, and log folder: the second stops before it creates
  anything. The one exception is a task still at `starting`, whose own folder and
  branch `task new` for that slug offers to continue (4.2). The id is in `tasks.md`
  and in the status file. When the log folder holds
  an earlier task with the same slug, `task new` first moves everything of that task
  into a subfolder named after its id, so that nothing is overwritten and nothing of
  the earlier task is taken for the new one's: its task file, status file, report,
  `copied-files.txt`, `locked-tests.txt`, `launches.md`, the `runner` claim, and pause
  request (4.4). That task is purged by then, so nothing writes there any more. The
  loop's run files stay where they are, at the top of the log folder, where the
  repository's statistics tool reads them: each run has an id no other run shares,
  and each run that a task started carries an owner file with the task's id, so the
  board reads each task's review from the runs that name it (4.5, 4.6).
- **Base:** the branch checked out in the main folder when `task new` runs (decision
  D3). The user chooses it as any branch is chosen, with `git switch`, before giving
  tasks; every merge lands in the main folder, so the base has to be checked out
  there anyway. `task new` reads it with `git symbolic-ref HEAD`, shows it with its
  commit in the start approval, such as `base: dev at a1b2c3d`, and records it for
  the task. There is no `--base` option and no lookup in `AGENTS.md`.
  - **`dev`**, the usual base, needs no extra question.
  - **`main` and `master`** are for production, which gets only what the user
    promotes from `dev`. `task new` first asks the user to confirm that the task
    really goes there, and the task's merge question names the branch again; such a
    task never merges on its own (4.7, step 2). It also offers `dev` instead: when
    `dev` exists and the main folder has no uncommitted change, it switches the main
    folder there on the user's word, with `worktree.sh switch`, a guarded
    `git switch --no-overwrite-ignore dev`; otherwise it stops, so that the user
    switches. A clean `git status` does not make a switch safe, in two ways. Git
    treats ignored files as expendable here too. Observed with git 2.56 on
    2026-11-25: with an ignored file at a path that `dev` tracks, a plain
    `git switch dev` replaced that only copy and exited 0; with the flag it refused,
    exit 1, and left the file. And a tracked file can hold bytes git does not store
    (4.7, rule 6), which a switch replaces when `dev` has another version of the file.
    So `switch` first looks at every path whose version differs between the branch
    checked out and `dev`: the file on disk must be, byte for byte, what git writes
    out for the version checked out, as step 6a of the merge requires (4.7). When a
    file is not, or when git refuses, nothing is switched: `task new` stops and names
    the file, and the switch stays the user's own. `switch` holds the repository's
    merge lock (4.7, step 7) from its first check to the end of the switch, and makes
    its checks under it: a merge of a task into the branch checked out works on the
    main folder's files between its own checks and its move of the base, and a
    switch in that time would put that task's change into the checkout of `dev`.
    Promoting `dev` to `main` stays the user's own step, which no task command takes.
  - **Any other branch** is the base as it is, shown in the start approval. In a
    repository without `dev`, that is the branch checked out, `main` after the
    confirmation, unless the user creates `dev` first.
  - **No branch checked out,** because `HEAD` is detached or a rebase is in progress
    there: `task new` refuses and asks the user to check one out. It refuses as well
    when the branch checked out has no commit yet, as right after `git init`: a task
    starts from a commit, and the first commit is the user's to make.
  - **Not the main folder:** `task new` runs only in the repository's own checkout.
    In a linked worktree, a task folder included, `preflight` refuses, as the
    prototype's `require_main` does, so no task starts from another task's folder or
    branch.
  - **Open tasks on another base:** a task keeps the base it started with. When the
    user switched the main folder to another branch since, `task new` says so before
    it starts a task on the new one, and the earlier tasks' merges wait until the
    main folder is back on their base; the board says so.

  A branch name is always resolved as `refs/heads/<name>`, so a tag of the same name
  never wins (prototype). When the base's instruction files forbid a local merge
  into it, the task still runs and ends as a kept branch, and the start approval
  says so (4.3, the merge setting).
- **The main folder** stays on the base while tasks run, because every merge lands
  there. The user can keep using the control session for questions and small edits,
  but a merge refuses to overwrite uncommitted changes in the main folder (4.7), and
  the board says so.

### 4.2 Who does what

**The control session** runs `/codex-review-loop:task`, which only the user can start
(`disable-model-invocation: true`):

- `new "<request>" [--name <slug>] [--from <file>] [--rounds N]
  [--tests-first auto|on|off] [--permission-mode <mode>]`: reads the request. With
  `--from`, as in the prototype, it reads a file in the main folder: when the request
  names one item of that file, such as `F13`, the item's whole section is the
  request, quoted verbatim, and otherwise the whole file is. It asks about anything
  that would change the result; drafts the acceptance criteria; and shows the slug,
  the base (4.1), folder, criteria, the dependency install command it expects, the
  permission mode the task session will run in, whether tests come first, and how
  the task merges: `merge: automatic when clean`, which the user can switch to
  `ask me`; `ask me` alone when the base is `main` or `master` (4.7, step 2) or a
  rule asks for the user's word; or `keep the branch only` when a rule leaves the
  decision to CI or to pull requests (4.3). The
  install command is the one the repository's `AGENTS.md` or `CLAUDE.md` documents,
  else the one its lockfile calls for, as in the prototype; without a lockfile there
  is none, and the task installs nothing. A base of `main` or `master` is confirmed
  before this approval (4.1).

  On the user's OK it takes the lock of `tasks.md` and writes two things in this
  order. First the approval record: the approved task file in the main folder's log
  folder, `tasks/<task id>/task.md` (4.4), whole and in one step, as a temporary file
  that is then renamed. Only then the task's line in `tasks.md`, with the state
  `starting`. So a line never names a task whose approved request is missing: the
  board knows of the task, and a `task new` that continues it, or a cancellation, has
  its approved request, criteria, and install command, before anything else exists on
  disk. A record that no line names, left when `task new` ended between the two
  writes, is not a task: the board leaves it out, nothing reads it, and `task new`
  refuses an id whose folder under `tasks` exists, as it refuses one that `tasks.md`
  holds.

  Then it creates the folder and branch and claims the task's log folder. Before it
  copies anything, it writes the list of the files it will copy, the gitignored files
  that the main folder's `.worktreeinclude` lists, to `copied-files.txt` there; then
  it copies them and writes the task file and the status file. As the last thing
  before the launch it moves the task's line to `started` and records the launch in
  the task's launch record (4.4); then it starts the task session, and adds the short id
  that `claude --bg` printed to that record. From that moment the status file is the
  task session's alone (4.7, rule 9). The line says `started` before the session exists,
  so that no session ever works on a task its record still calls `starting`. When the
  launch fails, or the listing does not show the session (below), the task is a started
  one without a session, and `task resume` gives it one.

  Two `task new` can continue the same `starting` task at the same moment, from two
  control sessions. The move of the line settles which of them starts the session:
  it is made under the lock of `tasks.md` and only from `starting`, so the second
  finds the line at `started`, stops, and starts nothing. Before that, the two do
  the same steps with the same result, and neither can replace a status file that
  a task session already writes: `task new` creates the first status file only when
  none exists, with a write that fails when one does.

  The prototype copies a file before it lists it, and skips a destination that
  already exists without listing it (`cmd_copy_local` in its `worktree.sh`), so a
  copy cut short there can leave a copied file unlisted, which the check of rule 8
  would then miss. Here a copy cut short leaves every planned file listed, copied or
  not. A `task new` that continues the task compares each listed destination with its
  source in the main folder, byte for byte. One that is equal is complete, and one
  that is missing is copied. One that differs, because the copy was cut short inside
  the file or because someone changed it since, is not written over: `task new`
  stops and names it, and goes on once the user has removed it or said to keep it as
  it is. When a step fails, the line stays at `starting`, and `task new`
  for the same slug then shows what exists and offers to continue from there, or to
  give the task up with `task abandon`.

  What exists of a `starting` task is told from the main folder's records alone, the
  task's line in `tasks.md` and the approval record, because the task's own status
  file may not exist yet. The line holds the folder, the branch, and the base commit.
  A folder or a branch is the task's own only when it is as `task new` would have
  left it: the branch points at that base commit, so that it holds no commit, and
  git lists the folder as a worktree of this repository on that branch. Anything else
  at those names is not taken for the task's: `task new` and `task abandon` stop and
  name it. For what is the task's own, `task new` goes on from the first step that is
  missing. `task abandon` shows the request and what exists, and on the user's OK
  does one of three things. A folder with its branch is retired as any other is
  (4.7, step 8), identified by the line in place of a status file. A branch without
  a folder, which git can leave when it creates the branch and then fails on the
  folder, is deleted with the guarded `update-ref` of step 8e, and only while it
  still points at the recorded base commit, since it then holds nothing. With
  neither, the line becomes `cancelled`, as it also does after the branch was
  deleted.

  The permission mode is one of `manual`, `acceptEdits`, and `auto`, three of the
  choices that `claude --help` lists in Claude Code 2.1.331: `--permission-mode` when
  given, else the one the user picks in the start approval, where `auto`, the
  built-in default of a new terminal session (permission-modes page), is offered
  first (decision D12). In `acceptEdits` or `manual`, a command that the user's
  permission rules do not allow raises a prompt, which the user answers after
  attaching (4.3), so a task there can wait for the user where one in `auto` would
  not. A prompt the user answered does not stand in the way of an automatic merge.
  The task
  session is started with the mode passed as `--permission-mode`,
  which takes precedence over `permissions.defaultMode` in any settings file, so a
  configured default such as `bypassPermissions` never applies to a task session.
  `task new` refuses the other three choices before it creates anything: `dontAsk`,
  which denies anything that would ask, `AskUserQuestion` included, so the task could
  not ask for its merge; `plan`, in which the task cannot edit; and
  `bypassPermissions`, for a session nobody watches.
- `status`, also when no argument is given: the board (4.5).
- `clean [<slug>...]`: retires each finished task, one that is merged, kept, or
  already in the base (4.5), after one OK for the list: it deletes the task's session
  and moves its folder aside, deleting nothing else (4.7, step 8). It also offers to
  purge the tasks retired more than seven days ago. It does not touch a task that is
  not finished.
- `abandon <slug>`: the one way to give up a task that is not finished. After an
  explicit OK, it retires the task as `clean` retires a merged one: its session is
  deleted, and its folder and branch, with every commit and change, move aside,
  deleting nothing else. Like `stop`, it waits for the task session to pause at a step
  boundary first (4.7, rule 9).

  During a rebase stopped at a conflict, `abandon` retires the folder as it is
  (decision D15): the rebase stays stopped, and the conflict, the resolution so far,
  and every other file move aside with the folder, untouched. Why no task command
  aborts a rebase, and what the user's own `git rebase --abort` discards, is in 4.7,
  step 5; how such a folder is retired, shown on the board, and purged is in 4.7,
  step 8. A task that never got a folder or a branch, because `task new` stopped
  first, is cancelled instead: after `abandon` has shown the request it held and the
  user's OK, its line in `tasks.md` becomes `cancelled`, which frees its slug (4.1).
  What `abandon` does with a task that stopped later in `task new`, with a branch or
  a folder but before its session started, is said with `new`, above.
- `purge [<id>...]`: deletes retired folders and their branches: only what the user
  approves by name, and only when it is still as it was listed (4.7, step 8).
- `stop <slug>`: stops a task's session and keeps everything, to go on later. It
  waits for the session to pause at a step boundary first, so that no git step is
  cut in half (4.7, rule 9), and then stops it with `claude stop <id>`. The task goes
  on when the user replies to that session asking it to continue, from the peek
  panel or after `claude attach <short id>` (4.8); the session then finds the pause
  request marked as done and does not pause for it again (4.7, rule 9).
- `resume <slug>`: starts a new task session for a task that has lost its own, as
  when the user deleted the session in agent view. It applies only to a task that
  still needs a session: its line in `tasks.md` says `started`, and its phase is not
  a finished one (4.5). For every other task it starts nothing and says where the
  task stands: `starting`, which `task new` continues; finished, which `task clean`
  retires; `retiring`, which `task clean` or `task abandon` finishes or takes back;
  retired, purged, or cancelled. A task that is being retired or is retired has no
  session because `task clean` or `task abandon` deleted it, and nothing may run in
  its folder again.

  For a task it applies to, `resume` looks the recorded session up first, as
  described below; a launch whose short id was never recorded, because the launch
  failed or `task new` ended there, is looked up by the task's folder and name. When
  the listing shows exactly one such session, `resume` adds its short id, the
  listing's `id`, to the launch record, so that the board can name it; when it shows
  more than one, it adds none and names them all. While
  the listing shows that session, `resume` starts nothing and
  says how to go on with it: a reply asking it to continue (4.8), or, when Claude
  Code reports that its saved conversation is no longer on disk,
  `claude respawn <id>`, which "runs its original prompt again" (agent view page),
  and with it `task-run`, which reads the status file first. When the listing is
  unavailable, `resume` starts nothing either. Only when the listing works and the
  session is missing from it does `resume` start one, as `task new` does: in the
  task folder, under the task's name, and in the permission mode the status file
  records. A pause request that is marked done it removes, since the user who runs
  `resume` wants the task to go on. One that is still open belongs to a `task stop`
  or `task abandon` that may be waiting for the very session that is gone: `resume`
  then starts nothing and names that command, and goes on only after the user has
  confirmed that it no longer runs (4.7, rule 9). It records the launch and the new
  session's short id in the launch record, and does not write the status file. The
  new session takes the runner claim over only as rule 9 allows. From its lookup to its
  record of the launch, `resume` holds the lock of `tasks.md`, so that two of them
  cannot both start a session for one task: the second finds the first's launch in the
  launch record and starts nothing while that launch is a few minutes old at most or the
  listing shows its session.

Every subcommand that reads `tasks.md` first checks that the main folder's log folder
belongs to this repository (4.4). Before it stops, deletes, or replaces a session, it
looks the session up with `claude agents --json --all`, which also lists background
sessions that finished, and matches both the recorded session id and the task's
recorded folder, so that it never acts on a session of another repository. The
session a command acts on is the one that runs the task: the one whose id the runner
claim holds (4.4). The launch record can name more than one session for a task, as
after a `task resume`; a session there that does not hold the claim has stopped
itself (4.7, rule 9), and is reported, not taken for the runner. A session
that has already stopped is not stopped again, and a session missing from the list is
reported as missing, never taken for another; for a task that still needs a session,
the board then names `task resume` as the next step (4.5).

**The task session** runs `/codex-review-loop:task-run`, its first prompt, also
user-invoked only. It reads the task's status file first, compares it with the
repository (4.8), and continues from there, so a restarted session resumes where it
stopped. It installs the dependencies, runs the baseline checks, writes the tests
first when they help, implements, runs the checks, runs the loop, writes the report,
asks for the merge unless the task merges on its own (4.7, step 2), commits,
rebases, merges, and then waits for the control session to clean up. It installs
with the command the user approved in `task new`, and asks before any other (4.7,
step 5); a failed install stops the task (4.8). The baseline checks are the
repository's documented checks, run once before the task changes anything. One that
fails there comes from the base: as in the prototype, the task session tells the user
and asks whether to go on, because a failing check blocks the gate (4.7, step 1)
unless the task fixes it. It edits only its task folder and its log folder; it
changes the main folder only through the guarded merge (4.7), apart from a lasting
permission answer of the user's, which Claude Code itself saves there (4.3). The task
file exists before the session starts, with the criteria the user approved in
`task new`, so the session does not write a new one, as the global rule for a new
task would have it: it adds its decisions and fills in the handoff.

A task can find that the base already holds what was asked, in two ways: before it
has changed anything, when the base meets every criterion as it is, or after a rebase
that left nothing of its change (4.7, step 5). Either way there is nothing to review,
to commit, or to merge, and the loop would stop with nothing to review. The task
session runs the checks on the base's tree, records for each criterion what in the
base meets it, writes the report, which says that no merge ran and, for a task that
changed nothing, that no review ran, and asks the user to confirm (approval 11). What it
found holds for one commit of the base, so the report and the question name that commit.
Before it asks, and again before it records the phase, it reads the base's tip. When the
base has moved, as when another task merged meanwhile, what it found says nothing about
the new tip: it brings the task's branch, which holds no commit, up to that tip with
`worktree.sh rebase`, runs the checks and looks at the criteria again there, and asks
anew. On the confirmation its phase is `already in the base` (4.5), which `task clean`
retires like a merged task. When the user does not agree, the task goes on: one that had
changed nothing like any other task, and one whose change a rebase left nothing of as
step 5 says. **Tests first** (decision D7), as the prototype's start skill and its
`test-author` agent do them at `3a7a44b`. With `--tests-first auto`, the default, they
come first for a bug fix and for criteria that describe behavior a test can check, and
not for a change of documentation, configuration, or UI styling alone, or exploratory
work whose interface is not known yet; `on` and `off` force the choice, and the start
approval shows it. Then:

1. The task session writes only the interface: types, signatures, and stubs that
   throw "not implemented". A bug fix has none.
2. The `test-author` agent, a new agent of this plugin taken from the prototype,
   writes tests from the task file and that interface, at least one per criterion,
   plus the edge cases each implies; for a bug fix, a test that reproduces the bug. It
   creates and edits test files only, and gets no idea of the implementation. The
   task session records the other changed files before and compares them after, and
   stops when the agent changed one.
3. Each new test must fail, on an assertion or on the stub's error. A bug fix's test
   that already passes does not reproduce the bug, and goes back to the agent.
4. The tests are locked: `worktree.sh hash` records their hashes in the task's log
   folder. A locked test changes only when it misread the request, after a decision
   that quotes the criterion and gives the reason, and never to get a passing run.
   Before every run of the loop the task session compares the hashes again and names
   the locked tests, and those of them that changed, in the run's `--focus` (4.6), so
   that the reviewer checks that each change is justified and that the test still
   proves what it proved; an unjustified or weakening change is a P1, as in the
   prototype. It compares again after the run: a locked test that a fix changed
   during the run gets one more run whose `--focus` names it, within the rounds the
   task has left (4.6). A task whose locked test changed never merges on its own
   (4.7, step 2).

The prototype's README gives the reason: tests written after the code tend to confirm
what the code does, bugs included, and agents sometimes edit a failing test instead
of fixing the code. With automatic merges, tests written first and locked are the
main guard between a wrong change and the base.

**How the task session starts.** `task new`, and `task resume` for a task that lost
its session, run this with the task folder as the working directory:

```bash
claude --bg --name "<repo>/<slug>" --permission-mode <mode> "/codex-review-loop:task-run"
```

with the mode chosen in `task new`. Facts behind it, from Claude Code's pages read on
2026-11-24:

- In a worktree, Claude Code keys workspace trust on the main checkout's root
  (permissions page). A task folder of a repository the user has trusted therefore
  passes the trust check that `claude --bg` makes; from a script, an untrusted folder
  fails with `Workspace not trusted`.
- A background session that starts inside a linked worktree, "whether Claude created
  it under `.claude/worktrees/` or you created it with `git worktree add` somewhere
  else", is not moved into a worktree of its own (agent view page). Claude Code's
  isolation checks, which block git commands aimed at the main checkout, apply to a
  session started with `--worktree` or moved with `EnterWorktree` (worktrees page),
  so not to a task session. Such a session "still asks before committing or
  switching branches".
- Without the flag, the session would start in the mode a new session in that folder
  gets, which a settings file can set (agent view page); the flag comes first in the
  order that decides it (permission-modes page, "Which mode a session starts in").
  When `auto` is not available to a session, Claude Code starts it in Manual mode
  instead (same page).
- **Checked by spike S1:** starting `claude --bg` from the Bash tool of another
  session. Claude Code sets `CLAUDE_CODE_CHILD_SESSION` in the processes it starts,
  and an interactive session that inherits it saves no transcript; the errors page
  names `CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1` to keep them. Whether this applies to
  a background session, and whether the first prompt runs the plugin's skill, is what
  S1 checked, with the command above. Observed on 2026-11-30 with Claude Code 2.1.332
  on Windows: the session started, ran the plugin's skill as its first prompt, and
  kept its transcript without that variable (section 7). Other systems were not
  tried.

**No second way to start.** The first release has no one-terminal fallback
(decision D1). Background sessions are not available where the `disableAgentView`
setting or managed settings turn agent view off, and how `claude --bg` behaves there
is not verified. So `task new` reports a task as running only when
`claude agents --json` lists the session it started, in the task folder and under the
task's name (spike S1). Otherwise it shows what Claude Code printed and says that the
task is started but has no session it could confirm, which the board shows too.
`task resume` starts one once the listing works and shows no session for the task; a
session that did start in the meantime holds the runner claim, so that no second one
works on the task (4.7, rule 9). The review loop works there as before.

### 4.3 Approvals, and what runs between them

| # | When | What the user approves or answers | Where | What then runs without asking |
|---|---|---|---|---|
| 1 | `task new` | The criteria, slug, base, folder, expected install command, permission mode, whether tests come first, and how the task merges: automatically when it ends clean, or after the user's OK, in one OK. A base of `main` or `master` is confirmed first, and always merges after the user's OK (4.1) | Control session | Folder, branch, listed local files, task and status files, the task session's start |
| 2 | A command the user's permission settings do not allow, such as the first install | Claude Code's permission prompt | Task session, attached: `→` in agent view, or `claude attach` | Install, baseline checks |
| 3 | A choice the request leaves open | A question asked with `AskUserQuestion` | Task session | Implementation and checks |
| 4 | The loop escalates a finding, or one is disputed twice | The user decides the finding | Task session | The review rounds with their fixes |
| 5 | Checks and review done, unless the task merges on its own (4.7, step 2) | "Commit and merge into `<base>`?", with the report. When the base moved since the task's accepted base, the question says so, such as `dev +1`, because the merge rebases first. The question says that the merge is local and that no CI has run on its result, and it offers a second ending: keep the reviewed branch, committed but not merged, for the user to push and merge through the repository's own process, such as a pull request whose CI decides. That ending is the only one offered, with the reason, when a rule forbids a local merge (the merge setting, below; 4.7, step 6). A task ended this way is `kept` (4.5): `task clean` retires it like a merged one, and its purge removes the folder and keeps the branch unless the user names the branch for deletion | Task session | One commit and the checks on it, then the rebase, the checks again, a review again when needed, and the fast-forward merge. What a kept branch goes through instead is in 4.7, step 3. A finding of a review after the commit, or a failed check, asks again |
| 6 | A fix after the commit: a hook changed the content, or a review after the rebase needs a code change | A second commit | Task session | Its checks and review, then row 5's steps |
| 7 | The rebase conflicts, or would replace an ignored file | Resolve the conflict, or decide about the file, in the task session; or give the task up with `task abandon`, which retires the folder with the conflict as it is (decision D15) | Task session | The resolution (4.7, step 5), then the checks, the review, and approval 5 again |
| 8 | `task clean` | Retiring the folders of finished tasks, those merged, kept, or already in the base: moving them aside, deleting nothing of the tasks'. Deleting each task's session also removes that session's scratch folder; its transcript stays | Control session | Deleting their sessions, moving their folders |
| 9 | `task abandon` | Retiring a task that is not finished: its folder and branch move aside with every commit and change. Deleting its session also removes the session's scratch folder; its transcript stays | Control session | Deleting its session, moving its folder |
| 10 | `task purge`, or its offer in `task clean` for tasks retired more than seven days ago | Deleting retired folders and branches, with everything git cannot restore listed by name: untracked, ignored, and hidden files, and for an abandoned task its commits not on the base and its uncommitted changes | Control session | Deleting what was approved, if it is still as listed, and nothing else |
| 11 | A task finds that the base already holds what was asked: before it changed anything, or after a rebase that left nothing of its change (4.2; 4.7, step 5) | That the commit of the base the question names meets the request. After a no the task goes on with what is missing, or the user gives it up. The question is asked anew when the base moves before the answer is recorded | Task session | After a yes, the phase `already in the base`: nothing is committed and nothing is merged |

Rows 1 and 10 come with every task, from its start to the purge of its folder, and
between them row 8, or row 9 for a task the user gives up. Row 5 comes with every
task that does not merge on its own (4.7, step 2), unless the base already holds
its change: such a task gets row 11 in its place. Rows 2, 3, 4, 6, and 7 appear only
when something needs the user. Row 2 depends on the user's permission mode and rules:
a mode that allows the commands removes most of those prompts, and that choice stays
the user's. Every stop in 4.7 and 4.8 also asks the user in the task session, for
example when the base moved backwards or a commit holds a copied file, and so does a
baseline check that fails before the task changed anything (4.2).

The task session asks rows 3 to 7 and row 11 with `AskUserQuestion`. Agent view then
lists the
session under needs input, its row shows the question, the terminal is notified, and
the peek panel answers it. A permission prompt, row 2, shows the same way, but a reply
in the peek panel does not answer it: the user attaches to the session to answer it
(agent view page, "Peek and reply"). The board's next-step line says which of the two
a task needs, and it names the peek panel only when it knows that the wait is a
question of the task's own: the status file records what the task waits for before
it asks. `waitingFor` alone does not tell: its `input needed` stands for "a question
from Claude or an MCP server's input request", and the second is answered only after
attaching, like `sandbox request`, `worker request`, and `dialog open` (agent view
page). For every wait that the status file does not account for, the board says to
attach.

What a permission answer covers depends on the prompt (permissions page, read
2026-11-24). Some prompts offer only a one-time answer. An approval of a file edit
lasts until the session ends and is not saved. "Yes, and don't ask again" for a Bash
command or a web domain saves a rule in `.claude/settings.local.json` at the root of
the repository, which Claude Code resolves through a worktree to the main checkout,
so the rule applies to the main folder and to every other worktree of the repository
and outlives the task. On Windows, outside a git repository, and in the other cases
the settings page lists, Claude Code saves that rule elsewhere, such as with the
worktree (worktrees page, "What worktrees share with the main checkout"). The board
cannot see what a permission prompt asks: `claude agents --json` reports only that
the session waits on one (`waitingFor`: `permission prompt`), and the waiting
session cannot write to its status file. So the board's next-step line says
"permission requested: attach to see it", and adds that a lasting answer to a command
or a web domain can apply to the whole repository, so that the one-time answer fits
an approval meant for this task only.

A question written as plain text ends the turn. How agent view then shows the row is
Claude Code's own reading of the conversation (4.5): in phase 0 such a row showed as
needing input, and another wording could show as completed. So the task session asks
in plain text only when `AskUserQuestion` is denied, for example by a permission rule:
it first records in its status file what it waits for, then asks and ends its turn. The
board shows that the task waits for the user, and a reply in the peek panel continues
it.

Row 5 is the authorization that the user's global rules require before a commit and
a merge. The answer is copied into the task file's decisions, marked `[user, <date>]`
with the user's words. Rejected findings and P3 items are listed in that question, so
the OK covers them knowingly. A task that merges on its own skips row 5 (decision
D5): its authorization is the user's OK in row 1, which showed
`merge: automatic when clean`, and the task session copies that line into the task
file's decisions in the same way. It merges on its own only under every condition of
4.7, step 2, and a task with a rejected finding or a P3 item never does, so row 5
still covers those knowingly. If the user's own global rules make the task session
ask anyway, the merge waits for the user's answer, which is the safe direction; the
guide shows how to state in `~/.claude/CLAUDE.md` that the start approval authorizes
one commit on the task branch and the fast-forward, never a push, as the prototype's
README does for its `--auto`.

**The merge setting.** What the user approves at the start is one of three settings:
`automatic when clean`, `ask me`, or `keep the branch only`. Rules decide which of
them `task new` offers. They come from two places: the control session's context,
which holds the user's own rules, and the base's own instruction files, its
`AGENTS.md`, `AGENTS.override.md`, and `CLAUDE.md`. `task new` tells two kinds of
rule apart. A rule that asks for the user's word before a merge is met by
approval 5: `task new` then shows `ask me` alone, as it does for a base of `main` or
`master` (4.7, step 2). A rule that leaves the decision to CI, sends changes to the
base only through pull requests, or forbids merging into it is not met by the user's
answer, because no CI ran on a local merge. The task then ends as a kept branch and
nothing else (approval 5), and the start approval says so and quotes the rule. The
setting is written into the approval record and the status file, so that a session
that takes a task over knows it. It can only get stricter afterwards: the merge
reads the base's instruction files again when it starts, and applies the stricter of
what they say then and of this setting (4.7, step 6).

One rule of the second kind comes from this plugin's own setup: the sentence on CI
in the block it installs in `~/.claude/CLAUDE.md`. Release 0.9.0 changes that
sentence in the template, so that it permits a task's local merge as the user said in
its start approval or in its merge approval (section 5 has the wording; section 6),
and with the new block `task new` offers both ways to merge. With the block of an
earlier release a task ends as a kept branch, and `task new` names the setup skill
as the way to update the block.
### 4.4 Where the record lives

For each task, in the loop's log folder for the task folder,
`~/.claude/codex-reviews/<repo>-<slug>/`:

| File | Written by | Contents |
|---|---|---|
| `task.md` | `task new`, then the task session | The loop's task file: the request verbatim, acceptance criteria, out of scope, decisions, handoff. One more line names the task folder, as in the prototype. |
| `status.md` | Both sessions, through one script | The task's current state (4.5) and a timeline of its phases. Each write replaces the file in one step: a temporary file, then a rename. |
| The loop's files | The loop, as today | Per round: prompt, Codex's review, Codex's log, triage. Per run: the archived task file and `<run>-summary.json`. New, for every run: the folder `<run>.run`, which reserves the run's id. New, for a run that `task-run` started: `<run>.run/owner`, the task's id on one line, written before the run's first prompt (4.6). |
| `report.md` | The task session | The final report, in the shape of the prototype's report template: criteria and results, how the change works, files, tests, checks, review rounds, items for the user, the commit, and, when the task merged on its own, each condition of 4.7, step 2 with its result. |
| `locked-tests.txt` | The task session | When tests came first, the hashes of the locked tests, as the prototype keeps them (4.2). |
| `copied-files.txt` | `task new` | The gitignored local files that `task new` planned to copy into the task folder, written before the first copy (4.2): one path on each line, from the folder's root, with `/` between its parts. A path that holds a line break cannot be written that way, so `task new` copies nothing and names the file when `.worktreeinclude` matches one. The loop and `commit` check every review's scope and every commit against the list (4.7, rule 8). |
| `launches.md`, the launch record | `task new` and `task resume` | One line per start of a task session, added at the end: the time and the command, written before the session starts, and the short id that `claude --bg` printed, added after. A line without a short id is a launch that was never confirmed. Why only these two commands write the file is in 4.7, rule 9. |
| `runner/`, the runner claim | The task session | A folder that `mkdir` creates or refuses in one step, with one file in it, `session`, that holds on one line the id of the one session that runs the task (4.7, rule 9). A claim without that file, left when its owner ended between the two writes, is held by a session nobody can name: a second session treats it as a holder the listing does not show, and asks the user. |
| `purging/`, the purge claim | `task purge` | A folder that `mkdir` creates or refuses in one step, with the process id of the script that holds it, from a purge's first look at the folder to its last record (4.7, step 8). |
| `pause-request`, a pause request | The control session | Written by `task stop` and `task abandon`, under the lock of `tasks.md`, as four `key: value` lines: `id`, `command`, `time`, and `state`, which is `open` until the command that wrote the request is done and `done` after. It is written whole, as a temporary file that is then renamed, so that no reader sees half of one. Who reads it, and when it is marked done, replaced, and removed, is in 4.7, rule 9. |

For the repository, in the main folder's log folder `~/.claude/codex-reviews/<repo>/`:

| File | Written by | Contents |
|---|---|---|
| `tasks.md` | `task new`, `task clean`, `task abandon`, and `task purge`, each under the lock of 4.7, rule 9 | One line for every task created: id, slug, folder, branch, base and the base commit the task starts from, log folder, state, and, once the slug is used again, where the task's archived status file and report are. The state is the coarse one these commands leave: `starting`, from the start approval until `task new` is about to start the task session; `started`, from then on, whether or not a session runs; `retiring`, from the user's OK for a retirement until the folder is moved aside or locked in place (4.7, step 8); `retired`; `purged`; or `cancelled`, for a task given up before it had a folder or a branch (4.2). What a started task is doing is its phase, in its status file (4.5). The board reads `tasks.md` to list tasks whose folders are retired or gone. |
| `tasks/<task id>/task.md` | `task new` | The task file as the user approved it, written before the folder and the branch exist, for a `task new` that continues a task still at `starting`, or for its cancellation (4.2). |

That log folder is named after the main folder's name alone, so before any `task`
subcommand reads or writes `tasks.md`, it runs the loop's `log-dir.sh` in the main
folder. The script claims the folder for this repository, or stops when another
repository with the same folder name owns it, and then the command stops too, before
it reads a line or acts on one.

Retired task folders wait for their purge in `../<repo>.retired/`, beside the main
folder (4.7, step 8). They hold the task's files only; its record stays in the log
folders above.

Why not a file inside the task folder, as the request suggested: a file there belongs
to the uncommitted change, so the loop would review it, every status update would
change the fingerprint that the loop compares before and after a review, and the
commit would take it in unless it were ignored. It would also disappear with the
folder after the merge. The loop's rule that logs live outside the repository applies
here too.

### 4.5 What the user sees

**Phases**, one at a time in the status file's `phase:` line: `starting`, `setting up`,
`implementing`, `checking`, `reviewing`, `waiting for you`, `ready to merge`,
`merging`, `merged`, `kept`, `already in the base`, `paused`, `stopped`, `retired`,
and `purged`. A task is finished in three of them, and those are the tasks
`task clean` retires: `merged`; `kept`, a reviewed branch left for the user's pull
request (approval 5); and `already in the base`, when nothing was left to merge and
the user confirmed it (4.2; 4.7, step 5). `paused` is a pause the control session asked
for, with `task stop` or `task abandon` (4.7, rule 9); `stopped` is a stop the task
made itself, at a guard or a failure, with the step and the reason (4.8). Beside
`retired` and `purged`, the status file records how the task ended: `merged`, `kept`,
`already in the base`, or `abandoned`. The board shows a retired folder's size and
age. A task cancelled before it had a folder has no status file: its line in
`tasks.md` says `cancelled` (4.4).

**The status file** starts with one `key: value` line per field, so both a person and a
script can read it, and ends with the timeline. A value takes one line, here, in
`tasks.md`, and in the board's facts: the script that writes them turns a line break
in free text, such as the detail, into a space, and refuses a path that holds one,
which `preflight` checks for the main folder before a task starts. Its fields:

- **The task:** task id, task, title, main folder, folder, branch, base and its commit
  at the start, and accepted base.
- **Its session:** the session's id and name, which the task session records itself
  when it takes the runner claim, and the permission mode the user approved, in which
  `task new` and `task resume` start a session. The short id that `claude --bg`
  printed is not here but in the launch record (4.4).
- **Where it stands:** phase, detail, waiting for (`nothing`, `question`, `decision`,
  `merge approval`, `conflict`, `main folder on <base>`), next step, the id of the
  pause request it last paused for (4.7, rule 9), and the time of the last update.
- **What else the user approved at the start:** the merge setting (`automatic when
  clean`, `ask me`, or `keep the branch only`; 4.3), the hash of the approved request
  and criteria (4.7, step 1), tests first (on or off, with the reason), the install
  command, and the round limit (4.6).
- **The review:** the ids of the task's review runs, the rounds spent across them,
  verdict, open P0-P2 findings, P3 items, rejected or overridden findings, checks,
  and the result of each condition of an automatic merge (4.7, step 2).
- **The git steps:** the approved tree (4.7, step 1), commit, commit to merge, the git
  step in progress with the state it expects before and after (4.8), merged commit,
  whether it merged on its own or after approval 5, and, once the task is retired,
  how it ended.

A session waiting on a permission prompt cannot write while it waits, so the board
learns of that wait from `claude agents --json`, not from this file.

**The board**, from `/codex-review-loop:task status`:

```text
Tasks of <repo>, base dev                                                         14:05
Task         Phase            Review              Session       Waits for        Changes
csv-export   ready to merge   3 rounds, verified  needs input   merge approval   6 files, dev +1
fix-login    reviewing        round 2 of 7        working       nothing          3 files
dark-mode    waiting for you  not started         needs input   permission       none yet
Next:
  csv-export  answer its merge question: peek in agent view, or claude attach 7c5dcf5d
  dark-mode   permission requested: attach to see it, with → in agent view, or claude attach 3b91e2a0
Done: 2 merged, last rename-api automatically at 11:20 as a1b2c3d. 0 abandoned.
```

`dev +1` says that the base gained one commit since the task's accepted base, so its
merge will rebase first, with a second review before it merges on its own, or, when
the user approves the merge, when the base changed a file the task changes (4.7,
step 4). A task whose merge waits because the main folder is on another branch says
`main folder on dev` (4.1), and a folder retired during a conflict reads
`retired during a conflict` (4.2, `abandon`). The commands name a session by
the short id its launch record holds, not by its name: `claude attach` also takes
part of a name, so one task's name could select another, and a name works only
while the session's process runs (agent view page). The name stays as the label.

It combines five sources, read each time it runs:

1. the status files and `tasks.md`;
2. the review's progress, from the task's own runs, those whose owner file names the
   task's id (4.6), never from another run in the same log folder, such as one the
   user started by hand: the newest
   of them, its highest round with a prompt, and its rounds with a review; and the
   verdict from `<run>-summary.json` once the run has ended. A task with no run shows
   `not started`. A finished task shows the verdict its own status file recorded, also
   after its files were archived because its slug was used again;
3. the folder itself and `git worktree list --porcelain`, each looked at on its own:
   whether the recorded path still holds a folder, and whether git still lists a
   worktree there and on which branch. The two can disagree: git goes on listing a
   worktree whose folder was deleted without it, as `prunable` (git-worktree manual),
   and the board then says that the folder is gone while git's record of it
   remains;
4. git, for each task folder: the files that differ from the base, counting the
   branch's commits, the staged and unstaged changes, and the untracked files that
   are not ignored, each file once, so that a task shows its work before its first
   commit, which comes only at approval 5; and how many commits the base gained since
   the task's accepted base (4.7, rule 3);
5. `claude agents --json --all`: each session's `state`, `status`, and `waitingFor`.

These are the fields the survey found in the tools that track parallel tasks well:
the state, what a task waits for, its last activity, the size of its change, how far
it is behind the base, and whether it is ready to merge. Agent view adds the question a
session waits on and how long it has waited.

When they disagree, the board says so. For example, a status file that says
`reviewing` beside a session that `failed` reads "session ended: reply 'continue' to
it in agent view, or run `claude attach <short id>` and ask it to continue", because
a restart alone does not pick the work back up (4.8). A task whose session the
listing no longer shows reads "session missing: `/codex-review-loop:task resume
<slug>` starts a new one" (4.2). Agent view lists the same tasks under the same
names, `<repo>/<slug>`, so the two views match.

Of the listing's fields, `state` is Claude Code's own reading of the conversation, not
a fact of the process. Observed in phase 0 (2026-11-30, Claude Code 2.1.332): of four
sessions whose last turn had ended, three were listed as `working` and one as `done`,
all with `status` `idle`. So the board takes `working` and `done` as hints only.
Whether a turn runs it reads from `status`, and where a task stands from the task's
own status file. `blocked` with its `waitingFor`, `failed`, and `stopped` it shows as
the listing gives them.

A script prints the facts as `key=value` lines and the skill turns them into the
table, so the board's facts are tested and only its layout is written by Claude.

### 4.6 The Codex review in a task folder

- In a task session the loop runs as it does today. Its repository root is the task
  folder, so its log folder is `~/.claude/codex-reviews/<repo>-<slug>/`, its task file
  is that folder's `task.md`, and its scope is the task folder's changes. Each task's
  review therefore gets its own prompt, scope, task file, and output files, and is
  judged against its own request. That is separation of inputs, not of what the
  reviewer can read: the read-only sandbox blocks writing, not reading, as the guide's
  known limits say for every review, so a reviewer could still read a sibling task
  folder or another log folder if it chose to.
- The loop changes in three places, each a new script of its own (section 6). Two of
  them, `copied-files.sh` and `pause-request.sh`, find nothing outside a task's log
  folder, so a review elsewhere runs as before. The third, `run-id.sh`, gives every
  run its id (Rounds, below).

  A task folder can hold copies of the user's local files, and a fix made between two
  rounds, such as one to an ignore rule, can bring a copy into what the next round
  reads in full. So before every Codex run, each round and each rebuttal, the loop
  runs `copied-files.sh`. The script reads `copied-files.txt` in the loop's log
  folder when that file exists, as `task new` writes it in a task's log folder. The
  loop stops, before it builds or sends a prompt, when the script finds one of the
  paths it lists in what that review would read: in the index; among the untracked
  files `git status` shows; in branch mode, in any commit of the range the review
  reads, `<base>..HEAD`, whose diff the review's prompt asks for; and in paths mode,
  among the review's targets, as a target itself or as a file below a target folder,
  because a paths-mode review reads its targets as they are on disk, ignored files
  included. Without `copied-files.txt` the script finds nothing, and the loop runs as
  before.

  A task can run the loop once with several rounds left, and between those rounds the
  loop's own steps decide what comes next, not `task-run`. So before each round the
  loop also runs `pause-request.sh`. The script prints the id of a pause request in
  the loop's log folder that is still open and that the status file there does not
  record as one the session has paused for (4.7, rule 9), and nothing when there is
  no such request, as in every log folder
  that is not a task's. When it prints one, the loop starts no further round, and the
  task session then pauses. A run that ends this way never takes the task through
  the gate. When no round of it completed, it ends as a run that did not start, with
  no verdict and no final report. When a round completed and fixes followed it, the
  loop writes its final report as it does when the user interrupts it, and the
  verdict is `fixes not re-reviewed`. Either way the task runs the loop again after
  the pause, before the gate (4.7, step 1). A run whose last round was clean and
  changed nothing had ended by itself before the request could stop it, and keeps its
  verdict. The rounds that ran count as spent whatever the verdict, and the run that
  follows the pause gets what is left (below).
- `log-dir.sh` already stops when another repository owns a log folder. `task new`
  checks the same marker before it creates anything (4.1).
- **Rounds.** The user's rule limits review rounds per task, and `--rounds` limits one
  run of the loop. A task can run the loop more than once: after the gate's extra
  round, after a pause, after a hook changed its commit, after a rebase. So the
  task counts the rounds it has spent, across all its runs, and each run gets
  `--rounds <rounds left>`. A round is spent from the moment the loop writes its
  prompt, which it does before it calls Codex, whether or not an answer came back.
  The count is therefore the number of round prompts in the log folder that belong
  to the task's runs, not a number the task session keeps; a rebuttal's prompt is not
  one of them. Which runs are the task's is told by a record that the loop itself
  writes, and the record rests on a run id that no other run can share. Today the
  loop takes its run id from the clock, to the second, so two runs that start in one
  log folder in the same second would write the same files. From 0.9.0 every run of
  the loop, whoever started it, takes its id from a new script, `run-id.sh`
  (section 6): the script takes the time, reserves it by creating the folder
  `<RUN>.run` in the log folder, which `mkdir` creates or refuses in one step, and
  takes a later time when the folder is there already, or when any file of the log
  folder already begins with that id, as the files of a run made before 0.9.0 do,
  which has no such folder. `task-run` starts the loop
  with a new argument, `--task <task id>`, which the loop hands to that script: the
  script then writes the run's owner file, `<RUN>.run/owner` with the task's id on
  one line, before it prints the id, so before the loop writes any prompt; when it
  cannot, the loop stops. A run is the task's when its
  owner file names the task's id. A run without one is not: the user can run the
  loop by hand in a task folder, for an audit of some path, and that review is
  neither shown as the task's nor counted among its rounds. What such a run changes
  in the folder is an edit from elsewhere, like one the user makes in an editor.
  While a round of the task's own run is out, the loop's fingerprint stops that
  round; at any other time the gate's comparison sends the change to one more round
  before anything is committed (4.7, step 1). With `--report-only` such a run
  changes nothing. Because the owner file
  is there before the first prompt, a session that takes over after a crash finds
  every round that was sent, also one whose review never arrived, and cannot spend
  it a second time. When none are left, the task session
  asks the user before any further review, and stops when the user says no. The limit is
  `--rounds` when `task new` was given one, else the number in the user's own rule for
  review rounds, else the loop's default of 3. No other option is passed unless the user
  gave it, apart from `--task`, and from the note on locked tests, which tests first
  adds to the `--focus` of every run (4.2).
- **Trust.** Codex treats a linked worktree of a trusted repository as trusted: its
  `resolve_root_git_project_for_trust` follows the worktree's `.git` file back to the
  main repository (source of Codex 0.171.0, `codex-rs/git-utils/src/trust.rs`), and
  OpenAI's configuration reference says that `trust_level` marks "a project or
  worktree as trusted or untrusted". A trusted worktree's own `.codex/config.toml` is
  read, so a `review_model` set there applies: a reading of the source of 0.172.0 said
  so, and S3 showed it with 0.171.0, where a made-up model name in an untracked file of
  the task folder made the review fail (section 7). So a change under review can set the
  model that reviews it, in a task folder as in any trusted repository the loop runs in.
  Since 0.8.0 the loop
  starts no review of a change that edits a file under a `.codex` folder, unless the
  user passes `--allow-codex-config`; a task whose change does so stops there and
  asks the user (4.8). A worktree moved by hand still finds the repository through its
  `.git` file, which holds an absolute path by default, but the repository's record of
  it still names the old path: the git-worktree manual says the main worktree then
  cannot find it, and Codex 0.171.0 checks that record too, so it does not apply the
  main repository's trust to the moved folder (`resolve_root_git_project_for_trust` in
  `codex-rs/git-utils/src/trust.rs` compares the recorded folder with the current one).
  `git worktree repair` fixes both, and a task folder is never moved by hand while its
  task runs. Retiring moves a folder with `git worktree move`, which updates the link,
  as the git-worktree manual says of that command.
- **The reviewer reads the main repository's `.git`.** A task folder's git data lives
  in the main folder's `.git/worktrees/<name>`. The loop's guide recorded on
  2026-11-12 that the read-only sandbox grants read access from the root of the file
  system. On Windows, a reading of Codex's source says this depends on the sandbox
  mode, and that the elevated mode grants a repository under the user's profile
  folder. S3 showed it for the one layout it ran in: the reviewer's git commands
  worked in a task folder beside its main folder, both under the user's profile
  folder (section 7).
- **Reviews at the same time.** Each Codex run writes its own session file, and the
  state databases in the Codex home are shared. Open issues in Codex's repository,
  read on 2026-11-24, report trouble when runs overlap: rows lost when concurrent
  first runs share a fresh Codex home (#42447); Windows sandbox instances racing to
  write one file (#33741); sandboxed commands that hang in one worktree on Windows
  with 0.172.0 (#63631); and HTTP 429 or "reached concurrency limit" errors with about
  three sessions at once (#43402, #54010, #54017). Spike S5 ran two reviews at once
  on Windows, and neither disturbed the other (section 7), so the first release has
  no queue for reviews. The loop already stops a round whose Codex run exits with an
  error, and the task then waits for the user. Had they interfered, the plan would have
  gained a queue for Codex reviews, and that stays the remedy if more reviews at once
  than S5 tried do interfere: a shared lock, like the merge lock, that lets only as many
  reviews run at once as S5 found to work, while the tasks' other steps go on, and the
  board shows a task that waits for its turn (decision D8).
- **Cost.** Each Codex review is one run that counts toward the user's ChatGPT
  allowance: OpenAI's pricing page says that "local messages and cloud chats share
  your plan's usage allowance" and that reviews run locally count toward the general
  usage limits. A task spends one review run per round, plus at most one rebuttal in
  a round where Claude rejects a finding that Codex labeled P0 or P1 (the loop's
  step 6), plus the extra round the gate can add and the review after a rebase, which
  every automatic merge after a rebase onto a moved base needs (4.7, step 4).
  These are counts of runs, not of usage: the same page says that what a message
  uses depends on the model and on the size and complexity of the task, and calls
  its message counts estimates (read 2026-11-24). Task sessions review at the same
  time, so three tasks in review use the allowance roughly three times as fast as
  one, for reviews of similar size, as an illustration and not a rate. The Claude
  side is alike: agent view's page says ten background sessions use quota "roughly
  ten times as fast" as one.

### 4.7 Commit, update, merge, clean up

The steps follow the prototype, which tests each git step, with the changes this
section names. First the rules every git step keeps, then the steps.

**Rules every git step keeps.** Each rule is a test in phase 1.

1. **Identity.** A step acts only on the task folder recorded in the status file, a
   linked worktree of this repository, on the branch `task/<slug>`, which it reads
   with `git symbolic-ref HEAD`: the loop's fingerprint records the commit and the
   files, not the branch. While a rebase is stopped at a conflict, git has detached
   `HEAD`, so `resolve-continue`, and `retire` and `purge` of a task given up during
   the conflict (4.2, `abandon`), check the rebase in progress instead, the branch it
   started from and the commit it rebases onto, which git keeps in the rebase's
   state, against the status file. After `resolve-continue` ends, and after the user's
   own `git rebase --abort` (step 5), the branch is checked again.
2. **Exact commits.** The task's branch holds only commits the task made. Before each
   review and at the gate, its tip must be the commit the task started from or the
   task's last recorded commit: a commit that anyone else made there stops the task
   and asks the user, because a review of uncommitted changes would not see it.
   `commit`, `rebase`, and `merge` each take the commit they expect to start from and
   refuse when the branch points anywhere else. After a rebase, the task's new tip is
   recorded before the checks run, and the checks, any review, and the merge use that
   tip.
3. **The base moves only forward.** Each time a step reads the base's tip, the tip
   must descend from the last base the task accepted: the commit it started from, or
   the base of its last rebase. A base that moved any other way, such as one the user
   reset to an older commit, stops the task and asks the user, so that no merge brings
   back commits the user removed.
4. **A rebase writes over nothing git does not track.** Git treats ignored files as
   expendable. Observed on 2026-11-24 with git 2.56: a rebase replaced an ignored file
   at a path the base had started to track, and exited 0. So before a rebase, the
   script lists the paths the rebase will write: every path
   tracked in the base's tip or in a commit it replays, and not tracked in the task's
   tip. It stops when one of them, or a folder above or below one of them, is an
   untracked or ignored file or folder in the task folder. That covers a base that
   starts to track a path, and a task that stops tracking one, since a rebase first
   checks out the base's tip, where the path is still tracked. It stops as well when
   a tracked file that the rebase would rewrite, one whose version differs between
   the task's tip and the base's tip or that a replayed commit changes, holds bytes
   git does not store (rule 6). `resolve-continue` makes both checks again, for the
   paths that the rest of the replay writes, against the folder as it is by then: a
   resolution can take long, and a build or the user can have put a file there
   since. When a path is taken, it does not go on, and the resolution so far stays
   as it is.
5. **Nothing is deleted at cleanup.** Cleanup moves a task's folder aside, whole. Only
   a purge deletes anything: the whole retired folder, after the user has seen
   everything in it that git cannot restore, has confirmed that no program still
   writes there, and the folder is still as it was listed (step 8). Git would
   otherwise delete without asking. Observed the same day: `git worktree remove`
   deleted an ignored file that was the only copy, and an edit to a file marked
   `assume-unchanged`, both with exit code 0.
6. **Edits git hides.** Git's status leaves out two kinds of edit to a tracked file.
   The first is an edit to a file marked `assume-unchanged` or `skip-worktree`.
   `commit` refuses while such a file differs from its version in the index, because
   `git add -A` would leave the edit out of a commit whose checks ran with it. The
   second is bytes git does not store: a file whose bytes on disk are not what git
   writes out for its version in the index, while git calls it unchanged, because a
   clean filter or a line-ending setting maps both to the same content (observed;
   step 6a). `commit` does not refuse for these, since the repository's own filter
   keeps them out of every commit. But they exist nowhere else. So every step that
   would replace or delete such a file treats it as a local change: the switch to
   `dev` that `task new` offers (4.1), a rebase (rule 4), and the merge (step 6) stop,
   and a purge lists the files of both kinds among what it would delete (step 8). A
   file is compared by its type, its mode, and its bytes on disk with what git writes
   out in this repository (`git cat-file --filters`); a link by where it points,
   never followed. Where `core.symlinks` is false, as it can be on Windows, git
   writes a link out as a small plain file that holds the link's text (git-config
   manual), and that file is what is expected there; where `core.fileMode` is false,
   the executable bit is not compared.
7. **The approved tree is the committed tree.** When the gate passes, the task
   session records, besides the folder's fingerprint, the tree object of the approved
   state, which git computes from a temporary copy of the index with `git add -A` and
   `git write-tree`, leaving the real index alone. `commit` compares the tree it
   staged, and then the tree it committed, with that object. An edit saved after the
   gate makes the staged tree differ and sends the change back to the gate; a hook's
   change makes the committed tree differ, goes through the review of step 4, and
   asks approval 5 again, unless the task merges on its own and that review is clean
   (step 3).
8. **Copied files go no further.** The list of copied local files is checked against
   the index, the untracked files a review reads in full, and the targets of a
   paths-mode review before every Codex run, by the loop itself, each round and each
   rebuttal (4.6), and against the committed tree after every commit, by `commit`. A
   copied file in any of them stops the task at once and asks the user, before a
   review would send it to Codex or a merge would take it into the base. A commit
   that holds a copied file, as one that a hook
   changed can, stays out of every review and every merge even after a later commit
   deletes the file, because the file would stay in the history a merge brings into
   the base: the loop's check covers every commit of a branch-mode review's range,
   and `merge` refuses a range in which any commit holds one. Such a task stays
   stopped; `task abandon` ends it, and its purge lists that commit, unless the user
   rebuilds the branch by hand.
9. **One writer at a time.** One task session runs a task. It takes the task's runner
   claim before it does anything: a folder in the task's log folder, created in one
   step, that holds its session id. A second session that finds the claim held stops
   at once, unless `claude agents --json --all` shows that the holder has ended. When
   that listing is unavailable, or does not show the holder, the second session never
   takes the claim over on its own: it asks the user to confirm that the first
   session has ended. It takes over only after that, and after the checks of 4.8.
   `task new` and `task resume` look for a live session in the task folder before
   they launch one, and record each launch in the task's launch record (4.4), a file
   only they write: before they start a session, that they are about to, and after,
   the short id that `claude --bg` printed. The session records its own id itself,
   in the claim and in the status file, when it takes the claim; it reads the id from
   `CLAUDE_CODE_SESSION_ID`, which S1 checks. So the launcher and the session it
   started never write the same file. Merges into the main folder hold the
   repository's merge lock (step 7).
   Changes to `tasks.md` hold a lock in the main folder's log folder, a folder that
   `mkdir` creates or refuses in one step, so that two control sessions starting
   tasks at the same moment cannot lose a line. Under the lock, each change replaces
   the whole file in one step, as a temporary file that is then renamed, like a
   status file: a command that ends in the middle of a change leaves the file as it
   was, and the board reads either all of the old file or all of the new one. Like the
   merge lock, it is removed on every exit of the command that took it; a command that
   finds it held waits a short time and then stops, and a lock whose owner is gone is
   reported with the command to remove it, never removed on its own. A status file has
   one writer at a time: `task new` until it starts the task session, the task session
   from then on, and the control session's `clean`, `abandon`, and `purge` after the
   session was deleted. `task resume` does not write it.

   The control session never stops or deletes a task session in the middle of a git
   step. `task stop` and `task abandon` first write a pause request in the task's log
   folder: a file that only the control session's commands write, under the lock of
   `tasks.md`, with an id of its own, the command, and the time. The task session
   looks for it at every step boundary: between git steps, between runs of the loop,
   and, through the loop's own check, before each review round (4.6). An open request
   whose id the status file does not record yet makes it pause: it ends the background
   commands it started (step 8), and records `paused` and that id. The control session
   goes on once the session has paused, or waits on the user with no git step open in
   its journal (4.8) and the merge lock not held by it; it tells the user when that
   takes more than a few minutes, and does nothing meanwhile. Then it reads the journal
   and the branches again: a task that merged in the meantime is offered to `task
   clean`, not abandoned.

   A request holds the task until the command that wrote it is done, and no longer.
   `task stop` and `task abandon` mark their own request as done when they end:
   `task stop` once the session is stopped, and either of them when the user gives
   the command up while it waits. A paused session that the user tells to continue
   reads the request again. When it is marked done, the session goes on and does not
   pause for that id again. When it is not, the command may be about to stop or
   delete the session, so the session starts no step: it tells the user which
   command asked for the pause and when, and goes on only after the user has
   confirmed that this command no longer runs, as when its terminal closed or the
   computer shut down. So a reply cannot let a session begin a git step that the
   control session then cuts in half, and a request whose command never finished
   cannot hold a task back for good: the board shows the task as paused with the
   request's command and time. A session that the control session stopped while it
   waited on the user, at its merge question for example, never saw the request; it
   finds it marked done when it goes on, and does not pause. A task has one open
   request at most. A `task stop` or `task abandon` that finds a request still open
   does not write over it: another command is at work on the task, so it stops and
   names that command and its time, and goes on only after the user has confirmed
   that that command no longer runs. A request that is marked done is replaced by
   one of a new id. `task resume` removes a request that is marked done before it
   starts a replacement session, and only the one it read, so that it cannot remove
   a newer one; while a request is open it starts nothing (4.2).

   A task whose session has already ended, because `task stop` stopped it, or it
   failed, has no one left to pause. When `claude agents --json --all` shows that,
   the control session does not wait: it checks the repository itself, as a restart
   does (4.8): the journal, the branches, whether a rebase or a merge is in progress,
   and who holds the merge lock. It goes on only when no git step is open. When the
   listing cannot tell whether the session ended, it asks the user, as for a runner
   claim.

**The steps.**

1. **Gate.** The checks pass on the final tree, and the loop's final verdict is
   `verified` or `clean with unverified items`. `fixes not re-reviewed` gets one more
   round first, as the next paragraph says. `open findings` and `review failed` stop
   the task and ask the user.

   The gate also compares the folder's fingerprint with the one the loop's last
   completed round ended with, which `<run>-summary.json` records. When they differ,
   something changed after the last review: the loop's own fixes, rows it wrote in
   `docs/reviews/decisions.md`, or an edit from elsewhere. The task session then runs
   one more round, within the rounds the task has left (4.6); when none is left, it
   stops and asks the user, and says that the final tree was not reviewed.

   A row written in the last round is the usual case. The loop asks the reviewer to
   check each new row once. It finds new rows by comparing with `HEAD` in the default
   mode and with the merge base in branch mode, so a later round of either mode checks
   a row while the task is not merged; once the task merges, the row is part of the
   base, and no later review checks it.

   The gate also holds the task to what the user approved. It compares the request
   and the acceptance criteria of the task file with the approval record that
   `task new` wrote before the task had a folder (4.4), by the hash that
   `task-state.sh` takes of those two sections as they are, byte for byte. The loop's
   own `task-hash.sh` does not serve here: it leaves out blank lines and spaces at
   line ends on purpose, so a changed blank line inside an expected output would pass
   it, and it reads only the `task.md` of the log folder it is run for. `task new`
   takes the exact hash of the approval record when it writes the record, and keeps
   it in the task's line of `tasks.md` and in the status file; after a crash it is
   read from the line, or taken again from the record. The gate takes the same hash
   of the task file and compares the two. The loop watches the two sections only from
   the start of each of its runs, so a change made before a run began would pass it, and
   the reviewer would confirm criteria the user never saw. When the two differ, the task
   stops, shows both texts, and asks the user. Either the approved text goes back into
   the task file, or the user approves the new one: the task session then records the
   answer with the user's words and the new hash, with which the gate compares from then
   on. Either way the loop runs again before the gate can pass, within the rounds the
   task has left.

   When the gate passes, and the branch's tip is still as rule 2 requires, the task
   session records the approved tree: the folder, the branch, that fingerprint, which
   is the reviewed tree, and its tree object (rule 7).
2. **Merge on its own, or ask** (decision D5). The task merges without asking only
   when its start approval said `merge: automatic when clean` and every condition
   below holds. The task session checks them twice, and records the result of each
   in the status file and the report. When the gate passes, they decide whether the
   task makes its commit without asking: every condition must hold, with condition 6
   met by the gate's own run of the checks on the final tree, since no commit exists
   yet. Right before the merge, they decide whether the base moves without asking:
   every condition must hold again, against the latest review then (step 4), and
   condition 6 only by a run of the checks on the commit to merge. A task that
   passed the first time and fails the second stays committed and unmerged, and asks
   approval 5.
   1. **The base is neither `main` nor `master`** (4.1).
   2. **The latest review is clean, and it read what would land:** the loop's last
      round returned no finding at all, P0 to P3. Before the commit, the gate's
      comparison of fingerprints shows that nothing changed after that round. After
      the commit a fingerprint cannot show it: it also hashes the commit and the file
      status, and a commit changes both, whatever it holds. There the committed tree
      must be the approved tree object (rule 7) and the branch's tip the recorded
      commit (rule 2); and when a review ran after the commit (step 4), the folder's
      fingerprint must be the one that review ended with.
   3. **No finding was overruled:** no finding of the task, in any round of any run,
      was rejected or overridden. A rejected finding is recorded in
      `docs/reviews/decisions.md` so that it is not raised again, so a clean last
      round does not show that Claude and Codex agreed.
   4. **Nothing needs the user:** nothing waits for an answer, and the report lists
      no open question, no assumption about what the user meant, and no suggestion or
      follow-up. The task session also reads the latest review's whole text: a
      suggestion or a question anywhere in it counts, labeled or not. When it is
      unsure, it asks.
   5. **No gap:** the verdict is `verified`, the reviewer confirmed every acceptance
      criterion in the last round, as the user approved them (step 1), and the change
      stayed within the request.
   6. **The checks pass** on what would be merged: at the gate, on the final tree;
      right before the merge, on the commit itself, in the run after the commit
      (step 3) or after the last rebase (step 5).
   7. **No locked test changed** (tests first, 4.2).
   8. **No conflict:** a task whose rebase conflicted asks, because the user has not
      seen the resolved result (step 5).

   A question the user answered during the task does not block an automatic merge,
   nor do the decisions the task session recorded while implementing, which the
   reviewer checks against the request. With every condition met, the task commits,
   rebases, and merges as the steps below say, and the board shows that it merged on
   its own, with the time and the commit; a task merged this way is one commit, which
   one `git revert` undoes. A task with a second commit (step 4) never merges this
   way. Otherwise it asks approval 5, with the verdict, the
   criteria and their results, the files, the checks, the rejected findings with
   their evidence and their rows in `docs/reviews/decisions.md`, the P3 items, the
   conditions of an automatic merge that failed, and `git diff --stat` against the
   base.
3. **Commit.** The folder, the branch, and a new fingerprint must equal the approved
   tree, or the change goes back to step 1. The message follows the repository's
   style. `worktree.sh commit` takes the branch's tip as the commit it expects
   (rule 2), refuses while a file whose flag hides its edit differs from the index,
   and not for bytes git does not store (rule 6), stages everything, and
   compares the staged tree with the approved tree object (rule 7). It runs the
   repository's hooks, never amends, refuses when a copied local file would be
   committed, checks the committed tree for copied files (rule 8), and compares the
   committed tree with the approved one. When a hook changed it, the committed tree is
   not the one the gate approved, so the review of step 4 runs on it. A task that
   merges on its own goes on only when that review is clean (step 2); otherwise the
   task session shows the user the hook's changes and asks approval 5 again for the
   commit as it is, whatever that review found. The task session records the commit.

   After every commit, and before any review of it, the task session runs the checks
   once more, on the commit, also when no hook changed anything and the base has not
   moved: a check can read `HEAD`, the commit's message, or whether the folder is
   clean, and so pass before a commit and fail on it. It records the result with the
   commit's id. Condition 6 of step 2 and the merge of step 6 take only a tip that
   the checks passed on; a check that fails here asks the user, as a failed check
   after a rebase does (step 4). The run shows something about the commit only when
   the folder holds what the commit holds, from the start of the run to its end. So
   before the checks and again after them, the task session makes sure that the
   index is the commit's tree and that no tracked file differs from the commit: no
   staged or unstaged change, such as one a `post-commit` hook left, and no edit git
   hides, of either kind (rule 6). A run that began or ended otherwise is not a run
   on the commit. For an ordinary change the task session shows it and asks the
   user; it does not put the file back by itself. While a tracked file carries bytes
   git does not store, the checks read what a checkout of the commit would not give
   them, and the run does not meet condition 6: the task does not merge on its own,
   and its merge question names those files.

   A kept branch (approval 5's second ending) goes through this step like any other:
   the commit, the checks on it, and the review of step 4 when a hook changed its
   tree, with approval 5 again then. Only after that is its phase `kept`. What it
   leaves out is the rebase of step 5 and the merge of step 6.
4. **Review after the commit.** Every review from here on runs the loop in branch mode
   against the base (`--base refs/heads/<base>`): the folder has nothing uncommitted,
   so the default mode would stop with nothing to review. Such a review runs when a
   hook changed the content in step 3, and after a rebase onto a moved base (step 5):
   always when the task is to merge on its own, and otherwise when the base changed a
   file the task changes, or an instruction file: `AGENTS.md`, `AGENTS.override.md`,
   or `CLAUDE.md` in any folder, anything under a `.codex` folder, or
   `docs/reviews/decisions.md`, the files `instruction-changes.sh` lists (decision
   D13). Its verdict must pass the gate of step 1, and a review that fails does not
   pass; before an automatic merge, it must also meet the conditions of step 2. Any
   change it leads to, a fix or a new row in `docs/reviews/decisions.md`, needs a
   second commit (approval 6) and then the gate again. The task commands never amend
   and never squash, so such a task lands as two commits, and only after the user's
   OK for the merge: it never merges on its own. A task makes at most two commits.
   When a check or a review after the second commit calls for another change, as it
   can after a later rebase or after a hook changed that commit too, `commit` refuses
   a third. The task then stays `stopped`, with its branch as it is, and its report
   says that the branch is not finished and what failed. It is not a kept branch,
   which is a reviewed one whose checks passed. The user finishes the work by hand,
   in the task folder or from the branch elsewhere, and ends the task with
   `task abandon`, which deletes nothing of it. The user's OK in step 2,
   when there was one, covered the change as the user saw it, so a finding of such a
   review, or a failed check, asks the user again before the merge, also for a task
   that was to merge on its own.

   For a merge the user approves, a rebase that brought in only other files gets the
   checks but no new review: the merge question showed how far the base had moved
   when the user answered, such as `dev +1`, and the user is the second look. The
   reviewed tree and the merged commit then differ, and the status file and the report
   record both: the tree the reviewer saw, and the commit that was checked and merged.
   An automatic merge never lands a commit that no review saw.
5. **Update.** `worktree.sh rebase <base>` takes the task's commit from step 3, or
   from a second commit, and the last accepted base (rules 2 and 3). It reads the
   base's tip once, so that its checks and the rebase use the same commit, and stops
   before rebasing when that tip does not descend from the last accepted base
   (rule 3), or when the rebase would write over an untracked or ignored path
   (rule 4); the user then decides (approval 7). It rebases with
   `--reapply-cherry-picks`, so that git drops a commit only when replaying it
   changes nothing, not because a commit with the same patch is in the base's
   history. Observed with git 2.56: after the base had cherry-picked the task's
   change and then reverted it, a plain rebase dropped the task's commit and left the
   change out, while the flag replayed it. It also rebases with `--no-update-refs`,
   so that a `rebase.updateRefs` setting of the user's cannot move another branch
   that points at the task's commit, such as a backup branch the user made. Observed
   with git 2.56 on 2026-11-25: with that setting on, a rebase moved such a branch
   along, and with the flag the branch stayed where it was.

   A rebase that conflicts stays stopped where git stopped it, and the files are
   named (approval 7). No task command aborts a rebase, at any point (decision D15,
   which said so from the start of the resolution, and which this step applies from
   the conflict itself), because `git rebase --abort` does more than undo the
   conflict. Observed with git 2.56: it exited 0 after returning a file the user had
   edited outside the conflict to its version before the rebase, after replacing an
   ignored file at a path the task's tip tracks with that tip's version, and after
   deleting an ignored only copy inside a folder where the task's tip tracks a file;
   an untracked file that is not ignored, at such a path, made it refuse, exit 128,
   with the rebase still in progress. It resets the working tree hard (`ACTION_ABORT`
   in `builtin/rebase.c` at the tag `v2.56.0` uses `RESET_WORKING_TREE_HARD`), so it
   can also discard an edit git hides (rule 6). A rebase left stopped loses none of
   that. The prototype aborts a conflicting rebase at once and starts it again for
   the resolution, on the ground that nobody has worked in the folder yet. That
   ground does not hold: a hook that git runs when the rebase checks out the base,
   or a program that watches the folder, can have written there by then.

   The task session resolves the conflict in the task folder with the user, then
   `worktree.sh resolve-continue` goes on with the rebase (rule 1 says what it
   checks while `HEAD` is detached). A task with a second commit replays two, and
   the rebase can stop again at the second one: `resolve-continue` then says so and
   names the files, the status file records the new conflict, and it is resolved
   with the user as the first was. Only when the rebase has ended and the task's
   branch is checked out again does the resolved result go through the checks, the
   review of step 4, and approval 5 again, because the user has not seen it; such a
   task never merges on its own.

   Two ways lead out of a conflict without resolving it. To give the task up,
   `task abandon` retires the folder with the rebase still stopped (step 8). To drop
   the resolution and keep the task, the user runs `git rebase --abort` in the task
   folder. Before that, the task session shows `git status` there and says what the
   abort also discards: an edit to a file outside the conflict, an ignored file at
   or below a path the task's tip tracks, and an edit git hides (rule 6), so that
   the user copies what they want first. Afterwards it checks that no rebase is in
   progress and that the branch is at the task's recorded tip (rules 1 and 2), and
   asks the user again: resolve again, keep the reviewed branch (approval 5's second
   ending), or give the task up.
   When the base moved, the task session records the rebased tip at once (rule 2).
   Then, before any check, on either path below: if a lockfile or manifest changed,
   it reinstalls the dependencies with the install command the user approved in
   `task new`, which the status file records; when the repository now asks for
   another command, such as after a change of package manager, it asks the user
   before running it.

   When the rebased tip is the base's own tip, replaying the task's commit there
   changed nothing (observed with git 2.56: with `--reapply-cherry-picks` and the
   change already in `dev`, the tip ended equal to `dev`). The task session looks for
   this right after the rebase, before any check or review of the rebased tip, and
   then runs no review: nothing of the task is left for one to read. Before it calls the
   change already in the base, it compares each path the task's commit changed, in
   the base's tip and in the task's tip from before the rebase, which the status file
   keeps; a path that differs stops the task and asks the user. There is then nothing
   to merge, and `merge` is not run. The task session records in the status file and
   the report that the change was already in the base, and asks the user to confirm
   it, also for a task that was to merge on its own, as 4.2 says for every task that
   finds the base already holding what was asked: with the checks on that tree, the
   criteria looked at again, a question that names the base's commit, and the same
   again on the new tip when the base moves before the answer is recorded.

   The user can also say no: the base does not hold what was asked. The task is then
   not finished. Its branch stands at the base with no commit of its own, and the
   commit it had before the rebase is named in the status file and the report.
   Nothing of that commit's content is lost with it: the comparison above found
   every path it changed the same in the base. Git itself keeps the commit only
   while the branch's reflog names it, by default 30 days for a commit that the
   branch's tip no longer reaches (git-reflog manual), and not at all where reflogs
   are turned off;
   the report says so. The task session records `stopped` and asks what is missing. When
   the user says so, the task goes on from the base as it stands, and what it adds goes
   through the checks, the loop, the gate, and a commit like any first change, within
   the rounds the task has left. Otherwise the user gives the task up with `task
   abandon`.

   Otherwise it reruns the checks, runs the review of step 4 when it applies, and
   records the base the task now sits on as its accepted base.
6. **Merge.** The task folder must be clean and on its branch, with the recorded tip.
   `worktree.sh merge` takes that commit and the accepted base. It refuses when the
   task branch points anywhere else (rule 2). It also refuses when the base's tip is
   not the accepted base: a tip that descends from it, as when another task merged
   first, sends the task back to step 5, at most twice, then the task stops; any other
   tip stops the task and asks the user (rule 3). It refuses when the main folder is
   not on the base. The task then waits and says what to do.

   Right before `merge` starts, the task session reads the merge policy again from
   the accepted base's own instruction files, `AGENTS.md`, `AGENTS.override.md`, and
   `CLAUDE.md` at the root, each with `git show <accepted base>:<file>`, because a
   task merged meanwhile can have changed any of them. The strictest of what they
   say and of the setting of the start approval applies, whichever says it (4.3, the
   merge setting). A task that may no longer merge locally asks the user again and
   is offered only the kept branch (approval 5). One that now needs the user's word
   asks approval 5 first. A task started as `keep the branch only` never merges,
   whatever the files say by then. Otherwise the task merges as it was set to. The
   task session reads these files at the accepted base, and `merge` moves the base
   only from that commit (step 6c). So no other task's merge can change them between
   the reading and the move of the base: a base that moved sends the task back to
   step 5, and the files are read again.
   `merge` also refuses a change that touches a submodule entry: a path that is a
   gitlink in the accepted base or in the task's commit. The steps below compare
   files, and a submodule's checkout is a folder with a repository of its own, whose
   state they cannot vouch for. Such a task is not merged by the task commands: it
   asks the user and offers the kept branch (approval 5's second ending), so that the
   user merges it.

   The fast-forward itself is not `git merge --ff-only`, which compares with the base
   as it reads it when it starts, not with the accepted base. A user's own git
   command, in the main folder or in any worktree, since all worktrees share the
   repository's branches, could reset the base between the check and the merge,
   which would then bring back the commits the user removed. So `merge`, run with the
   main folder as its working directory, updates the main folder's files first and
   moves the base last, and only from the accepted base, in four steps, 6a to 6d:

   - **6a.** It checks the main folder, under the merge lock of step 7. No merge,
      cherry-pick, revert, rebase, `git am`, or bisect is in progress there, which git
      marks with files such as `MERGE_HEAD` that `git rev-parse --git-path` locates:
      moving the base would change the parent of a merge the user commits later.
      Observed with git 2.56: with a clean `git merge --no-commit` pending,
      `MERGE_HEAD` was there, no index entry was in conflict, and `git read-tree`
      did not refuse. No index entry is in conflict. No path the change touches has
      a staged or unstaged change there: git keeps such a change in some cases, as
      when the user staged the task's version and then edited the file again
      (git-read-tree manual, two-tree merge, cases 18 and 19, read 2026-11-24), and
      the recovery below could not tell it from what step 6b wrote; the user commits
      it or sets it aside first. No path the change adds, tracked in the task's
      commit and not in the accepted base, nor a folder above or below one, is an
      untracked or ignored file there, which step 6b would replace without
      asking (observed: `git read-tree -m -u` replaced an ignored file in its way and
      exited 0). No folder on the way from the main folder's root to a path the
      change touches is a link, a junction, or a mount point: the bytes behind it
      can be the right ones, and git would still write through it, into a folder
      that is not the main folder's. The merge makes this check again before the way
      back and before a recovery writes anything. Every file the change touches
      holds, byte for byte, what git writes
      out for the accepted base's version (`git cat-file --filters`), with that
      version's type and mode. Git's own check does not ensure this, because git
      compares a file as it would store it, after a clean filter or a line-ending
      setting has done its work. Observed with git 2.56 on 2026-11-25: a file whose
      bytes a clean filter mapped to the committed content showed no change in
      `git status`, and `git read-tree -m -u` replaced those bytes and exited 0. The
      user restores such a file, or sets it aside, first. Then it records the index's
      entries, `git ls-files --stage`, and for each file the change touches its type,
      its mode, and the hash of its bytes on disk, taken without filters
      (`git hash-object --no-filters`). It also keeps a copy of those bytes for the
      way back, in the folder of the merge lock, outside the main folder; the copies
      go when the lock does.
   - **6b.** It brings the main folder's index and files from the accepted base to
      the task's commit with `git read-tree -m -u <accepted base> <task commit>`, while
      the base still points to the accepted base. Git checks every path before it
      writes a file: a local change it would overwrite stops it with "Entry 'a' not
      uptodate. Cannot merge.", exit 128, and nothing changed (observed). Changes to
      other files stay: a staged one keeps its index entry, an unstaged one its file
      (observed).
   - **6c.** Before the base moves, it checks the files themselves, each path against
      what the task's commit holds there. A path the change deletes holds no file; a
      folder may stand there when the task's commit has files below it, as when a
      file became a folder. A path the change adds or changes holds a file of the
      task's version: its type, its mode, and byte for byte what git writes out for
      it. Git counts a file it could not delete as no error: `check_updates` ignores
      what `unlink_entry` returns (`unpack-trees.c` at the tag `v2.56.0`), so a file
      held open on Windows can stay while the index drops it. When a path fails, the
      merge stops before the base moves, keeps the lock, and names the path; once the
      user has closed what held it, the merge deletes it, when its bytes are still
      those step 6a recorded, and checks again. It also checks that the main folder
      is still on the base, and stops like this when it is not. Then it moves the
      base with `git update-ref --no-deref -m <message> refs/heads/<base>
      <task commit> <accepted base>`, which git does only while the base is exactly
      the accepted base, in one step under git's lock of the branch. Observed with
      git 2.56: with any other value it refused and changed nothing. `--no-deref`
      keeps the move on that name: without it, git follows a base that has become a
      symbolic ref and moves the branch it points to (observed on 2026-11-27).
   - **6d.** It checks the result: the base at the task's commit; for each path the
      change touches, the index entry of the task's commit; and for every other
      path, the entry step 6a recorded, so that staged work of the user counts as
      kept, not as a difference. Observed: after steps 6b and 6c, `git status` showed
      only the user's own staged and unstaged changes.

   When the compare-and-swap of step 6c refuses, the base moved during the merge, by a
   command in another worktree or, against the precondition below, in the main
   folder. When the base's new tip holds the task's version of every path the change
   touches, a commit made in the main folder took in the change that step 6b staged:
   the files then already match the base, so the merge leaves them as they are, stops,
   and tells the user, and the task goes back to step 5, whose rebase finds the change
   already in the base (step 5). Otherwise the merge puts the files back, after it
   has made two checks. The first is the check of step 6c once more: every path the
   change touches must still be exactly as step 6b left it. The second is the check
   of step 6a for the way back: no path that the way back writes, one tracked in the
   accepted base and not in the task's commit, nor a folder above or below one, holds
   an untracked or ignored file. A program can have written one since, for example
   into a folder that the task made of a file, and the way back would delete it
   without asking. Then it runs `git read-tree -m -u <task commit> <accepted base>`,
   which restored exactly the index that step 6a recorded, with the user's work, in a
   run with git 2.56, and it stops and asks the user. When either check fails,
   someone wrote there in between, and the reverse `read-tree` could replace bytes
   git does not store (rule 6) or delete a file git does not track: the merge then
   puts nothing back, keeps the lock and the journal entry, names the path, and asks
   the user. It never moves the base from any other value.

   The way back can fail halfway as step 6b can, when a file is held open, the disk
   is full, or the process ends. So it is a step of its own in the journal, recorded
   with its direction before it starts. The index then still holds the task's
   versions, because `git read-tree` writes the index only when it succeeds, so the
   recovery works with the two versions the other way round, and from the trees, not
   from the index. A path that is exactly the accepted base's version has been put
   back, and stays. A path that is exactly the task's version is still to be put
   back, and is written from the copy that step 6a kept, or removed when the task
   added it. A path that is neither was written by someone else, and is left
   untouched and named. The index is put right entry by entry, and each entry is
   looked at on its own, whatever its file holds: an entry that is the task's, as
   step 6b left it, is set back to what step 6a recorded; an entry that already is
   what step 6a recorded stays; an entry that is neither was staged by someone else
   since, and is left untouched and named, because resetting it would drop the only
   reference to what was staged. Every other entry, the user's staged work among
   them, stays as it is. Until every path and every entry is accounted for, the merge
   keeps the lock and the journal entry.

   A way back that `git read-tree` reports as done is checked like one that failed.
   Git can leave a file it could not delete and still exit 0 (step 6c), so before the
   merge closes its journal entry and removes the lock, it checks the files, the
   deletions, and the index entries of the paths the change touches against what
   step 6a recorded, and treats a path that is not back as the paragraph above
   says.

   Step 6b can also fail after its checks, while it writes files: git writes them one
   at a time and gathers the errors (`check_updates` in `unpack-trees.c` at the tag
   `v2.56.0`), and `git read-tree` then exits 128 without writing the index
   (`builtin/read-tree.c`, same tag). Some files can then be the task's while the
   index and the base are not, as when a file is held open on Windows or the disk is
   full. The merge then puts back, at once and by itself, only what it can tell that
   step 6b wrote (decision D16). It compares each path the change touches, by its
   type, its mode, and its bytes on disk, with what git writes out for the path's
   version in the accepted base and in the task's commit. It does not compare the
   file as git would store it, with `git hash-object --path`: bytes that a filter
   maps to the task's version would then pass for step 6b's work, though someone
   else saved them. Observed with git 2.56 on 2026-11-25: for a file with a clean
   filter, `git hash-object --path` gave the committed blob although the bytes on
   disk differed, and `--no-filters` gave another hash. A path that is exactly the
   task's version, or missing where the task deletes it, is written back from the
   copy that step 6a kept of its bytes, whose hash is checked against the one step 6a
   recorded, or removed when the task adds it. The copy is used, not a new checkout
   of the accepted base's version, because `git cat-file --filters` converts with the
   filters "configured in the current working tree" (git-cat-file manual): when the
   task also changes a `.gitattributes` file and that file is already the task's, git
   would write other bytes than were there before. For the same reason a path counts
   as exactly the task's version only when that can be told with the attributes as
   they are on disk; when it cannot, the path is left untouched and named. A path that
   is exactly the accepted base's version stays as it is. A path that is neither was
   written by someone else after step 6a, such as the user, and is left untouched and
   named to the user. Step 6a found every path the change touches at exactly the
   accepted base's version and the added paths free, so a path at exactly the task's
   version was written by step 6b. Where the change turns a file into a folder, or a
   folder into a file, the recovery works in the order that undoes it: it removes the
   files the task adds below a path before it writes the file back at that path, and it
   removes the task's file at a path before it writes back the files below it. A folder
   that holds anything else by then, such as a file a program wrote into it since, is
   not removed: it and its path are left to the user. It then compares the index and
   those paths with what step 6a recorded; a path left for the user, or one it cannot
   restore, keeps the merge lock and the journal entry, and the user is told which.

   The recovery thus writes only over a file that is exactly the task's version, a
   copy of what the task's commit holds, or at a path where nothing is: nothing that
   exists only in the main folder is overwritten, and phase 1 tests exactly that in
   each case of an interrupted merge. It runs by itself rather than leaving a
   half-updated main folder for the user to repair, because a merge can run while nobody
   watches (D5), and a repair by hand, such as `git checkout .` or `git reset --hard`,
   can discard the user's own work. Showing the files first and waiting for the user
   would need the same comparison of each file, and would leave part of the task's
   change in the main folder, under a dev server or a build, until the user answered.

   It never squashes and never stashes the user's work. Unlike `git merge`, it runs no
   `post-merge` hook of the repository; the report says so.

   The status file records each of the steps 6a to 6d before it runs (4.8). A crash
   between steps 6b and 6c leaves the main folder at the task's commit while the base
   is still at the accepted base: `git status` there shows the task's change as
   staged, and a commit there would include it, not undo it. A restart recognizes
   that state, keeps the merge lock, and asks the user whether to finish step 6c or to
   put the files back as above; either way it first makes the two checks of the way
   back, and a path that fails one of them is named and left alone. A file that a
   program other than git creates at a
   path that step 6a checked, in the seconds before step 6b, is not protected, as for
   the purge.

   The precondition: while a task merges, which takes seconds, the user runs no git
   command in the main folder, and no program creates a file at a path the task
   adds. Git replaces an ignored file it finds at such a path, as it does at every
   checkout, and step 6a can refuse only a file that is there when it looks:
   `git read-tree` has no option that makes it refuse one (its help in git 2.56),
   and writing the files without git would give up the checks git makes. The merge
   question says both; for a task that may
   merge on its own, the start approval says both; and the board shows a merge in
   progress. A user whose main folder runs a program that creates ignored files
   where a task may add tracked ones sets such a task to `ask me`.
   The base itself needs no such promise: step 6c moves it only from the accepted
   base, whoever else writes to it. An automatic merge can come while the user works
   in the main folder, which makes a git command of the user's in those seconds
   likelier; a commit there between steps 6b and 6c is the case the compare-and-swap
   paragraph above describes. Phase 1 tests each case of this step (section 8).
7. **One merge at a time.** A merge updates the main folder's files and then moves
   the base, so two merges that overlap in time could interleave those steps and leave
   the main folder half updated. `worktree.sh merge` therefore holds a lock for the
   repository from its first check to the check of its result: a folder in the
   repository's git folder (`git rev-parse --git-common-dir`), which `mkdir` either
   creates or refuses in one step. It removes the lock on every exit, except when a
   merge stops with files of the main folder not yet put back (step 6), which keeps
   the lock and its journal entry until they are. The lock names its holder and what
   the holder is doing: the task, or `task new` for the switch of 4.1, the operation,
   the time, and the process id of the script that took it. A command that finds the
   lock waits a few minutes, then stops and asks the user, after it has read the
   holder's journal (4.8). While that journal shows a step of a merge open, the main
   folder may be half updated, and the lock must stay until the holder's own recovery
   has put it right: the waiting command names that task, says to go on with it, by a
   reply to its session or with `task resume`, and gives no command to remove the
   lock. A lock counts as left behind only when its holder has ended and nothing is
   left to recover: the script's process no longer runs, and, for a merge, the
   holder's journal shows no step of a merge open. An empty journal alone shows
   neither, because a switch has no journal and a merge takes the lock before its
   first entry. When the waiting command cannot tell whether that process still
   runs, it asks the user to confirm that no task command runs in the repository
   before it names the command to remove the lock. The lock is never removed on its
   own. The second of two merges
   thus starts after the first ended, finds that the base moved, and goes back to
   step 5. A merge also retries once when git reports `index.lock`, as the prototype
   does. When the file is still there after the retry, it may be stale: a git process
   killed in the middle of a write, such as step 6b's `read-tree`, leaves it behind,
   and every git command in the main folder that has to write the index, the user's
   too, then fails until it is removed. Commands that only read still work, and the
   merge and a restart use them to report what they find. Observed with git 2.56 on
   2026-11-25: with an `index.lock` present, `git rev-parse`, `git log`,
   `git status`, and `git diff` exited 0, and `git add` and `git read-tree` failed,
   exit 128. Git's own message says "Another git process seems to be running in this
   repository, or the lock file may be stale" (`unable_to_lock_message` in
   `lockfile.c` at the tag `v2.56.0`). The merge then stops before step 6b, or, when
   step 6b had started, keeps the merge lock and its journal entry; either way it shows
   git's message and the command to remove the file once no git process runs there.
   It never removes `index.lock` itself, since a git process of the user's or of an
   editor may still hold it, as it never removes its own merge lock (decision D16).
   Phase 1 tests two merges started at the same moment, and a leftover `index.lock`.
8. **Clean up: retire, then purge.** The task session records `merged` and ends its
   turn. It cannot move or remove its own folder: the folder is its process's working
   directory, and on Windows "the current directory for a process is locked while the
   process is executing. That prevents the directory from being deleted, moved, or
   renamed" (Microsoft's `SetCurrentDirectory` page). Cleanup therefore runs in the
   control session, in two stages.

   **Retire:** `task clean` for a finished task, `task abandon` for one that is not
   finished. Before it ends anything, `worktree.sh retire --check` makes sure that the
   move can happen: the destination is free, the worktree is not locked, and it has
   none of what `git worktree move` takes for submodules. Git 2.56's
   `validate_no_submodules`, which `move_worktree` runs before it renames, refuses a
   worktree whose own record in the repository holds a `modules` folder, even an
   empty one, which its comment accepts as a false positive, and one with a populated
   submodule (`builtin/worktree.c` at the tag `v2.56.0`). `retire --check` looks for
   both. A task folder with either is retired in place: locked where it is, with its
   branch, and shown on the board as retired in place, for the user to clean up by
   hand.

   A purge cannot move such a folder either, and it does not delete it: a submodule
   keeps a repository of its own under the worktree's record, which no list of the
   purge shows. So for a task retired in place `task purge <id>` deletes nothing.
   While `git worktree list` still shows the folder, it shows the purge's list and
   makes the checks of steps 8b to 8d that only read: the programs with a file open
   in the folder, where it can tell; each folder inside that is a mount point; and
   each link inside, which it names and does not unlink. Removing the folder is then
   the user's own step, and the purge says what makes it safe: a mounted folder is
   unmounted first, and a link removed first, because `git worktree remove` descends
   into the one and, on Windows, follows the other (step 8d). While it finds a mount
   point or a link, it names each of them and no command, and the worktree stays
   locked. It also names the repository of each submodule of the folder, wherever
   git keeps it: under the worktree's record, or inside the submodule's own folder,
   as an old-form submodule with an embedded `.git` directory has it (gitsubmodules
   manual). It finds them in two ways, because neither finds all: it asks git for the
   git directory of each submodule of the checkout, and it lists every repository
   under the `modules` folder of the worktree's record, where the repository of a
   submodule stays after the submodule itself was deleted from the checkout (same
   manual, "Deleted submodule"). The removal deletes every one of them, and no list of
   the purge shows which of their commits exist nowhere else, so the user says for each
   whether what it holds is pushed or copied. Only when it finds no mount point and no
   link, and the user has said so for each such repository, does it name the commands
   the git-worktree manual gives for the removal: `git worktree unlock`, then `git
   worktree remove --force`, which removes a worktree with submodules. When the folder
   is gone and git still lists the worktree, because the folder was deleted without git,
   the purge says so. The record that is left can still hold what exists nowhere else,
   so the purge shows its list for the record, as for any retired task: the commits that
   only its `HEAD`, its reflog, or its own refs reach, a `config.worktree` file, and
   what was staged in its index. Then it names the one command that takes this record
   away and no other, `git worktree remove --force --force <path>`, and does not run it.
   It never names `git worktree prune`, which takes no path and prunes every record in
   the repository whose folder is missing, also that of another worktree on a drive that
   is not attached. Observed with git 2.56 on 2026-11-27: with a locked and an unlocked
   worktree both gone from disk, `git worktree prune -n -v` listed the unlocked one for
   removal, and `git worktree remove --force --force` on the locked one's path removed
   that record alone. Once the folder is gone and git no longer lists the worktree,
   `task purge <id>` checks exactly that, records that the user removed the folder,
   offers the branch as step 8e does, deleted only at the tip it lists or kept, and
   moves the task's line to `purged`. Until then the line stays `retired` and holds the
   slug; a branch the user keeps holds the slug afterwards, as any existing branch
   `task/<slug>` does (4.1).

   After the user's OK, and before it ends anything, the control session moves the
   task's line in `tasks.md` to `retiring`. A retirement that is cut short, between
   the end of the session and the move of the folder for example, is thus known as
   one: `task resume` starts nothing for such a task (4.2), and `task clean` or
   `task abandon`, run again, shows what is done and goes on from there, or, on the
   user's word, takes the retirement back. The line keeps the state it had before,
   `starting` for a task whose `task new` never finished and `started` otherwise, and
   taking the retirement back returns it to that state. It can be taken back only
   while the folder is still where that state expects it; once the folder has moved,
   the retirement is finished, not taken back. Then
   the control session deletes the task's session with `claude rm <id>`. That does not
   end what the session left running. The agent view page says that the background
   shell commands a session started carry over when its process stops, and that
   "if you delete the session, everything it carried over stops" ("The supervisor
   process"). Phase 0 showed otherwise for the deletion (section 7; observed on
   2026-11-30 with Claude Code 2.1.332 on Windows, in two runs): a background command
   that a session had started went on running after `claude stop` and after
   `claude rm`, with the session gone from the listing, and its shell kept its working
   directory in the task folder. So the task session ends what it started itself.
   Before it pauses for a `task stop` or a `task abandon` (rule 9), and before it
   records a finished phase, it stops every background command and every background
   subagent it started, and checks that none is left; one it cannot end it names in
   the status file, and the retirement shows that name. `claude rm` also deletes the
   session's own scratch folder,
   `~/.claude/jobs/<id>/tmp/` (agent view page, "Where state is stored"), so the task
   session keeps nothing the task needs there: its work stays in the task folder and its
   record in its log folder, and approvals 8 and 9 say what deleting the session
   removes. `claude rm` keeps the transcript, and leaves on disk a worktree the user
   created and started the session in (agent view page), so it never touches the folder.
   Then `worktree.sh retire` moves the folder with `git worktree move` to
   `../<repo>.retired/<repo>-<task id>`, and locks it there with `git worktree lock
   --reason "retired task <task id>"`. It writes nothing into the folder: the task's id
   is in the lock's reason, which `git worktree list --porcelain` shows, and in the
   status file. Observed with git 2.56: the listing printed `locked retired task <id>`,
   and a locked worktree refused `git worktree move` until it was unlocked.

   A task given up during a conflict is retired with its rebase still stopped;
   `retire --check` and `retire` then identify the folder by the rebase in progress
   (rule 1), and the board shows it as retired during a conflict. Git allows all of
   it. Observed with git 2.56 on 2026-11-25, on Windows; phase 1's tests repeat the
   runs on Linux and macOS:
   - `git worktree move` and `git worktree lock` succeed while a rebase is stopped at
     a conflict, and the moved folder still shows the rebase, the partly resolved
     file, and an edit outside the conflict;
   - while the rebase is stopped, the task's branch still points at the task's
     commit, `HEAD` is detached, and `git worktree list --porcelain` shows that
     worktree as `detached`, not on the branch; the rebase's own state names the
     branch;
   - git refuses to delete the branch while that rebase is in progress, with
     `cannot delete branch ... used by worktree`;
   - `git worktree remove --force` removes such a folder, after which the branch can
     be deleted.

   Retiring deletes nothing of the task's folder, branch, or review record; it deletes
   only the task's session, with its scratch folder, after approval 8 or 9. The move
   is one rename, and git makes it before it records the folder's new place: git
   2.56's `move_worktree` stops when `rename` fails, before it changes anything
   (`builtin/worktree.c` at the tag `v2.56.0`, read 2026-11-24). On Windows the
   rename fails while a program has its working directory in the folder, as
   Microsoft's page quoted above says of a process's current directory; such a folder
   stays where it was, and the user is told. The rename is refused as well while a
   program only holds a file open somewhere below the folder. Observed on 2026-11-30
   on Windows 11, for two programs: a shell that redirected its output into such a
   file, and a program that held one open for writing and shared it with no one.
   Other ways of opening a file were not tried, so a move that succeeded still shows
   on no system that nothing writes into the folder. A move that is refused after the
   session was deleted most often means that a command the session started still runs
   in the folder, as when the session ended without a pause: retiring says so, says
   how to find it, by the processes whose command line or working directory names the
   folder, and ends no process itself. On macOS and
   Linux the rename succeeds in any case: a program that writes to an open file goes
   on writing into the retired folder, and one that writes by the old path finds
   nothing there. When something creates the old path again, the board reports it,
   and nothing touches it. The task's branch stays, with every commit, until the
   purge.

   **Purge:** `task purge [<id>...]`; `task clean` also offers it for tasks retired
   more than seven days ago (decision D14). For each retired folder it shows the size
   and everything git cannot restore, measured against the base as it is now, for
   every task, however it ended: the branch's commits that are not on the base;
   the staged and unstaged changes; the untracked and ignored files, with an ignored
   folder such as a dependency folder shown once, but with every folder among them
   that holds a git repository of its own, a `.git` folder or file, on a line of its
   own that says so, since its commits may exist nowhere else; copies of
   `.worktreeinclude` files,
   marked unchanged or changed against the originals in the main folder; the edits
   git hides, of both kinds, also in a merged task whose status is clean: the files
   with a flag that hides their edit, and the tracked files whose bytes on disk git
   would not write out itself (rule 6); the commits that only this worktree's `HEAD`
   or its own reflog still reach, which are on no branch: those of a detached `HEAD`,
   as a rebase leaves them that resolved one conflict and stopped at a second, and
   those that only the reflog names; what else git keeps for this worktree alone, in
   the worktree's own record in the repository, which a removal deletes with the
   folder: a `config.worktree` file of settings, and the refs under `refs/worktree`,
   `refs/bisect`, and `refs/rewritten`, with the commits that only they reach
   (git-worktree manual); and, for a task retired during a conflict, that its rebase
   is still stopped, with the resolution so far among the changes. Behind that list
   sits a manifest of the whole folder and of that record: the branch's tip; the
   base's name and tip, against which the commits were counted; the hashes of the
   staged and unstaged diffs; and every file, also each one inside a folder shown
   once, with its path from the folder's root, size, modification time, and the hash
   of its bytes, and every link with its destination, never followed. Each entry's
   kind is told first, without opening it, and only a regular file is opened and
   hashed: a named pipe, a socket, or a device is recorded and listed by its kind and
   path alone, because reading one can block for good in a folder that is as quiet
   as the purge asks. The manifest also holds every file
   of the record in the same way, but for the two that the purge itself changes:
   `gitdir`, which names the folder and changes with the move, and `locked`, which
   holds the lock's reason and goes with the unlock of step 8a (gitrepository-layout
   manual). The lock is checked by itself: before the purge unlocks, its reason must
   be the task's, `retired task <task id>`, and afterwards the file must be gone. One
   file of the folder is left out: the folder's root
   `.git` file, which points to the worktree's record in the repository and which git
   rewrites when it moves the worktree, as step 8a below does. The purge checks it
   instead by what it points to, before and after the move: the worktree's own record,
   the one `git worktree list` shows for this task. Hashing a large dependency folder
   takes a while, and the purge says so.

   A purge deletes the whole folder, so it is only as safe as the folder is quiet. Its
   precondition, which the user confirms with the OK: no program still writes into
   the folder. Where it can check, the purge does, in the steps 8a to 8e, each of
   which records its intent in the status file first (4.8):

   - **8a.** It unlocks the worktree and moves it with `git worktree move` to a
      purging path beside it, which keeps git's record of the folder right. On
      Windows the move fails while a program has its working directory in the folder,
      as retiring does; the purge then locks the worktree again where it is and
      stops. A move that succeeds does not show that the folder is quiet, which is
      why the next steps and the user's confirmation are still needed.
   - **8b.** Where `lsof` exists, it lists the programs with a file open in the
      folder, and stops on any.
   - **8c.** It takes the manifest again, and goes on only when it is as the user
      approved it, with the task's branch at its approved tip and the base at its
      approved tip or at one that descends from it: a base that only moved forward,
      as when another task merged meanwhile, still holds every commit the list showed
      as on the base.
      Otherwise it locks the worktree again at the purging path, where the next purge
      finds it, and shows the new list.
   - **8d.** It refuses while a folder inside is a mount point, because git descends
      into every folder it removes without asking where its files live
      (`remove_dir_recurse` in `dir.c` at the tag `v2.56.0`), so it would delete the
      files of a folder mounted there from elsewhere. On Linux it reads
      `/proc/self/mountinfo`, which lists bind mounts of the same file system too,
      and on macOS the output of `mount`; on Windows, which command tells a folder
      that a volume is mounted on from an ordinary folder and from a junction is
      still unverified: S4 told a junction from an ordinary folder, and did not try a
      mounted volume, which needs an elevated shell (section 7). The user is asked to
      unmount it first. Then it unlinks every link, because on Windows `git worktree
      remove` follows junctions, such as those a package manager creates, and deletes
      what they point to; refuses populated submodules; and removes the folder with `git
      worktree remove --force`, which the approval covers.
   - **8e.** The purge's list offers two choices for each task, which the purge reads
      before step 8a and the manifest records: the folder alone, or the folder with
      its branch. A branch alone is not a choice while its folder exists, because the
      folder has the branch checked out; it is one only for a task whose folder is
      already gone (below). A kept task's branch is not chosen unless the user names
      it; when the folder alone was chosen, the purge ends after step 8d and records
      the branch as kept. Otherwise it deletes the branch, and
      checks the base, in one transaction that git applies whole or not at all:
      `git update-ref --stdin` with the lines
      `verify refs/heads/<base> <base tip>`, `option no-deref`, and
      `delete refs/heads/task/<slug> <approved tip>`, in that order: the option
      changes "the next command naming a <ref>" (git-update-ref manual), so it
      stands right before the deletion. The option, and a refusal
      beforehand when `refs/heads/task/<slug>` is a symbolic ref, are needed because
      the deletion would otherwise follow such a ref and delete the branch it points
      to (observed with git 2.56 on 2026-11-27: without the option, and with the
      option before the `verify` line, the other branch was deleted, exit 0; with it
      right before the `delete` line, only the symbolic ref). `<base tip>` is the tip
      it has just read and found to be the approved one or a descendant of it, as in
      step 8c; when the base moves again before the transaction, the transaction fails
      and the purge reads the base once more, a few times at most. A base that moved any
      other way could leave the branch the last name of commits the list did not show,
      so then the branch stays. Observed with git 2.56: with the base moved, the
      transaction failed, exit 128, and the branch stayed; and `git update-ref -d`
      alone, at another tip, refused and kept the branch. The folder is gone by then, so
      the status file records that the folder was removed and the branch kept, the purge
      says exactly that, and a later `task purge <id>` offers to delete only the branch,
      with a new list of its commits that are not on the base and both tips. Wherever a
      branch's deletion is offered, the list also holds the commits that only the
      branch's own reflog still names, as after the branch was moved and moved back: git
      deletes the reflog with the branch (observed with git 2.56 on 2026-11-27), and
      those commits would have no name left. The reflog is part of the manifest too, so
      a change to it after the approval stops the purge. It also keeps the branch while
      any worktree still needs it, here and in a purge of the branch alone, in each of
      the ways in which git itself refuses to delete a branch: `git worktree list
      --porcelain` shows it checked out there; a rebase in progress there started from
      it, which that listing shows only as `detached` (Retire, above); a rebase stopped
      there is to move it when it ends, which the rebase's `update-refs` file names; or
      a bisect in progress there started from it, which `BISECT_START` names. The
      low-level deletion checks none of this. Observed with git 2.56: `git update-ref
      -d` deleted a branch that another worktree had checked out, where `git branch -d`
      refused, and that worktree's `HEAD` then named a branch that no longer existed.
      And on 2026-11-27: `git branch -D` refused a branch that a bisect in another
      worktree had started from, "used by worktree ... for bisect", and one that a
      rebase stopped at a conflict with `--update-refs` was still to move, while both
      worktrees showed as `detached`. The listing and the transaction are two steps, so
      a checkout of the branch in the instant between them is not caught: the purge's
      precondition, which the user confirms, includes that nobody checks out the task's
      branch while the purge runs.

   A write made after step 8c by a program the user left running is not protected,
   and the purge says so when it asks.

   A purge that stops after the move of step 8a, at step 8b, 8c, or 8d, leaves the
   worktree where the move put it. It locks it again there, at the purging path, with
   the task's reason, and records that path in the status file. The next
   `task purge <id>` begins there: it finds the folder at the purging path, takes
   the list and the manifest anew, and asks for a new OK. Then it checks the lock's
   reason and unlocks the worktree, as step 8a does, leaves out only the move, and
   goes on with step 8b: a worktree that is still locked could not be removed in
   step 8d, since the git-worktree manual asks for `--force` twice to remove a locked
   one.

   One purge works on a task at a time. From its first look at the folder to its
   last record, a purge holds a claim of its own in the task's log folder, a folder
   that `mkdir` creates or refuses in one step, with the process id of its script. A
   second `task purge` for the task that finds the claim stops and names it. An
   unlocked worktree is the usual state of a purge that is under way between steps
   8a and 8d, so nothing is recovered while the claim's holder may still run: only
   when that process has ended, or, where that cannot be told, after the user
   confirmed that no purge of the task runs, does the next purge take the claim
   over.

   A purge can end without a stop of its own, when its process dies between the
   unlock and the move, inside the move, or right after it. Before a retirement or a
   purge moves a worktree, the status file records the name of the worktree's record
   in the repository and both paths. The purge that takes over looks at both paths
   and at that record. Where the folder and git's record agree, at the retired path
   or at the purging path, and the worktree is unlocked, it locks it again with the
   task's reason before anything else, and then begins as above, with a new list, a
   new manifest, and a new OK. Where they do not agree, because git renames the
   folder before it records the new place and the process died in between, the
   folder is at the new path while git still names the old one. The purge then
   changes nothing: it names that state and the command that mends it,
   `git worktree repair <path>`, which the git-worktree manual gives for a worktree
   that was moved without git, and begins anew once the user has run it. A
   retirement that finds the same state does the same.

   **A purge that fails halfway.** Git 2.56 unregisters a worktree even when deleting
   its folder failed: its `remove_worktree` runs `delete_git_dir` "even if ret is
   non-zero" (same source). What is left is a folder at the purging path, partly or
   wholly empty and no longer a worktree, and the branch stays. The next purge removes
   such a folder only when it is empty and sits at the purging path the status file
   records; anything else is listed for the user to inspect, with a new OK. Observed on
   2026-11-30 on Windows, with one file of the folder held open: `git worktree remove
   --force` exited 255 with "failed to delete", left the folder with part of its files
   and without its `.git` file, and git no longer listed the worktree. Logs stay in
   every case.
9. **Never pushed.** Nothing in these steps pushes, force-pushes, amends, or resets,
   and nothing aborts a rebase (step 5).

### 4.8 Stops, failures, and resuming

- A stop records the phase `stopped` with the step and the reason, writes the report so
  far, and asks the user in the task session what to do, as the prototype's step 14
  does. The folder and the branch stay.
- After a shutdown, or when a session failed, a reply asking it to continue, from the
  peek panel or after `claude attach <short id>`, restarts it from its saved
  conversation and picks the interrupted work back up. A restart alone, by attaching
  or by `claude respawn <id>`, reopens the conversation without continuing the work:
  the agent view page says "To pick the interrupted work back up, send it a reply
  asking it to continue" (section "Sessions show as failed or stopped after
  shutdown", read 2026-11-24). The same reply continues a task after `task stop`
  (4.2), and a task whose session is gone gets a new one with `task resume` (4.2).
  The task session then reads its status file, and after a compaction of its context
  it does the same. The end-to-end checklist of section 8 checks that such a reply
  brings a task to its next recorded step.
- A compaction can leave a session with only the start of a long skill: the loop's
  skill records that on 2026-11-23 the copy Claude Code kept of it ended in its
  step 4. The task session cannot invoke `task-run` a second time, because that skill
  is user-invoked only. So `task-run` opens as the loop's skill does: whenever the
  copy in the session's context ends before its last step, the session reads the
  skill's own file in full before it goes on.
- A status file written in one step can still lag behind git: a crash can fall
  between a merge and the line that records it. So before each step that changes git
  state, the status file records the step and what is known before it runs: for a
  commit, the branch's tip, which becomes the parent, the approved tree, and the
  commit's message; for a rebase, the task's tip and the base commit it rebases onto;
  for a merge, the base's tip, the commit to merge, and the main folder's index entries;
  for a retirement, the folder and the retired path it moves to; for a purge, the
  approved manifest and the branch's tip. A commit's own id is not known before the
  commit exists, so it is never recorded in advance.
- On a restart the task session reads the repository before it does anything: the
  tips of both branches, whether a rebase or a merge is in progress, the index and the
  folder's fingerprint, and `git worktree list`. A leftover `index.lock` in the main
  folder's git folder stops it before any recovery, and is reported as 4.7, step 7
  says. A new commit on the recorded parent is the task's own only when it is the one
  commit there and carries the message the journal recorded for the step; its tree
  is then checked as after a hook (4.7, step 3). Any other commit there may be
  someone else's, as when the session ended before it committed and the user
  committed since, or a hook rewrote the message: the task stops and asks the user
  before it takes the commit for its own, as rule 2 has it for a commit anyone else
  made. Tips and an index still as recorded
  mean the step did not start, except for a merge, whose step 6b can stop inside git
  after writing some files and before writing the index. So for a merge that the
  journal shows open, the restart runs the merge's own recovery, which tells by each
  file's bytes whether step 6b started, puts back only what that step wrote, and
  keeps the merge lock until every file is accounted for (4.7, step 6; decision
  D16). Any other state, such as a staged index without a commit, or a rebase in
  progress that the status file does not record as a conflict under resolution,
  stops the task and asks the user. Nothing is replayed on a guess. The control session
  does the same before it goes on with a retirement or a purge that was interrupted.
- Closing the control session does not stop the task sessions.
- To give up a task that is not finished: `task abandon <slug>` (4.2), also during a
  conflict.

### 4.9 Limits of parallel work

- **How many at once.** Claude and Codex usage grow with the number of tasks running,
  and so does the user's reviewing. Claude Code's agent-teams page advises starting
  "with 3-5 teammates", and the Codex issues above report errors with about three
  sessions at once. `task new` asks before starting a fourth active task in one
  repository, showing the three active ones with their phases (decision D8). A task
  is active from its start approval until it is finished or retired: its line in
  `tasks.md` says `starting`, or says `started` while its phase is not a finished one
  (4.5). A paused or a stopped task counts, because it is to go on. `task new` counts
  again under the lock of `tasks.md`, at the moment it writes the task's line. When
  three tasks are active then and this start approval did not ask the question,
  because another control session started a task in between, it writes nothing, asks
  the question, and on a yes starts again from the lock. It
  counts the tasks of one repository only, while tasks in other repositories use the
  same allowances. A queue for Codex reviews comes only if spike S5 shows that two
  reviews at once interfere (4.6).
- **Ports and databases.** Test suites that bind a fixed port or share a local
  database collide across task folders. The first release does not solve this; the
  guide says so, and a repository can document a per-folder setting in its
  `AGENTS.md`. Other tools give each worktree its own range of ports, which a later
  release could copy.
- **Disk and install time.** Each task folder is a full checkout with its own
  dependencies.
- **Overlapping tasks.** Two tasks that change the same files conflict at the second
  merge, or need a second review after the rebase. One file is such a meeting point
  whatever the tasks are about: the loop adds a row to `docs/reviews/decisions.md`
  for each finding it rejects, at the end of that file's table, so the second of two
  tasks that each rejected a finding conflicts there at its rebase, and the
  resolution keeps both rows (4.7, step 5). Observed with git 2.56 on 2026-11-25: of
  two branches that each added a row after the table's last row, the second stopped
  with a conflict in that file when it was rebased onto the first. Such a task asks
  for its merge in any case (4.7, step 2). Changes that do not share files can
  still break each other's behavior; the checks after every rebase onto a moved base
  are the guard, with the reviews that 4.7, step 4 asks for (decision D13).

### 4.10 What the guards are for, and what they assume

The guards of 4.7 and 4.8 are built for three things, and phase 1's tests cover
each:

- a step that is cut short, by a crash, a full disk, a file held open, or a
  terminal that closes;
- two task commands, or two sessions, at work on one task or one repository at the
  same moment;
- the user's ordinary work while tasks run: edits, staged changes, and commits in
  the main folder, and git commands in any worktree that move a branch.

Each check holds for the moment it runs. The guards are not built for a person or
a program that changes, in the seconds a step takes, the very thing the step has
just checked. Where git offers a way to refuse such a change in the same step that
writes, as the compare-and-swap of a branch does, the steps use it. Where it does
not, the step states what it assumes, and the user sees that before the OK that
covers the step:

| Step | It assumes | Shown to the user in |
|---|---|---|
| Merge (4.7, step 6) | While it runs, the user runs no git command in the main folder, and no program creates a file at a path the task adds | The start approval of a task that may merge on its own; the merge question |
| Purge (4.7, step 8) | No program still writes into the retired folder, and nobody checks out the task's branch while the purge runs | The purge's question |
| Retire (4.7, step 8) | Nothing: it deletes no file, so a program that still writes loses nothing | |
| The records (4.4) | Only the task commands and the loop write the files of the log folders | |

A case outside these three purposes and these assumptions is handled only where a
step names it. This is the measure for a later reading of the plan, and for the
tests of phase 1: a new guard is worth its text and its test when the case it
covers is one of the three, or when it costs one check that git already offers.

## 5. Safety: what stays and what changes

**Stays as it is:** the reviewer's read-only sandbox, the limits on its tools, the
fingerprints before and after each round, the second look and the rebuttal, the
handling of instruction files, logs outside the reviewed repository, and setup that
writes only after the user approves.

**Changes, as decided (D6).** `AGENTS.md` lists among the safety guarantees:
"nothing in this plugin commits, pushes, or installs software". The task commands
commit on a task branch, merge into the base, after the user's OK or on their own
when the user allowed it, and run a repository's own dependency install in a task
folder. The new wording, with the changes of decisions D5, D7, D13, and D15:

> Nothing in this plugin commits, pushes, or installs software, with three
> exceptions, all in the task commands. The first is a commit on a task branch, at
> most one per approval of the user, or one when the task merges automatically. The
> second is a fast-forward of the base branch in the main folder, one merge at a
> time, from the base commit the task was rebased onto to the commit that was
> checked, whose change was reviewed, and that was reviewed again after a rebase
> whenever the base brought changes to the same files or to an instruction file, and,
> for an automatic merge, after any rebase onto a moved base. It happens after the
> user's explicit OK, or automatically when the user allowed that in the task's start
> approval, the base is neither `main` nor `master`, and the task is clean: the latest
> review returned no findings and no suggestions, no finding was rejected or
> overridden, nothing is left for the user to answer or decide, the reviewer
> confirmed every acceptance criterion, no locked test changed, and the checks pass
> on that commit. The third is the repository's own install command, the one the user
> approved, run inside a task folder. The task commands never push, force-push,
> amend, or reset; never abort a rebase; never rebase over a file git does not
> track; never send to review or merge a change that holds a copied local file;
> when they clean up, delete nothing of a task's folder, branch, or review record,
> but move the folder aside, and delete only the task's Claude Code session, with
> its scratch folder, after the user's OK; and delete a retired folder and its
> branch only in a purge the user approved, of the files, commits, and changes it
> listed, when they are still as listed.

**A second rule changes with it.** The block that setup installs in the user's
`~/.claude/CLAUDE.md` says, in `templates/claude-rules.md`: "CI, not an agent, decides
whether a change is mergeable." A task's local merge has no CI behind it, whether the
task merges on its own or after the user's OK. The sentence becomes:

> CI, not an agent, decides whether a change is mergeable. The one exception is a
> task of `/codex-review-loop:task`: it merges into its base branch on your computer
> only as you said in its start approval or in its merge approval, and no CI has run
> on that merge.

The block's id and markers stay, so setup updates the block in place, after the user
approves the change; what a task does under the earlier block is in 4.3. The same
block says that the loop never commits or pushes, which stays true: the task commands
commit, not the loop.

**New guarantees,** most of them carried over from the prototype: the task commands
are user-invoked only; one task session per task; one commit per task, and a second
only after the user's OK; the commit holds the approved tree; the merge
fast-forwards to the exact commit the checks saw, from the exact base commit, one
merge at a time under a lock, stops for an ignored file in its way, never stashes,
never squashes, and checks its result; a merge without the user's OK only under every
condition of 4.7, step 2, and never into `main` or `master`; tests written first
stay locked unless a recorded decision changes one, and a changed one blocks an
automatic merge; a merge cut short puts back only files that are, byte for byte, the
task's version, and a stale `index.lock` is reported, never removed; no rebase is
aborted; branch names resolve as
`refs/heads/<name>`;
`.worktreeinclude` decides which gitignored files are copied, and a copied file found
in the index, in a review's scope, or in a commit stops the task; a rebase stops
before it would replace a file git does not track; cleanup moves folders aside and
deletes nothing of a task but its session; a purge unlinks links first and deletes only
what the user approved, as it was then, and a branch only at the approved tip; and the
task commands change the main folder only through the merge, and through a switch to
`dev` that the user approves in `task new` (4.1).

**What the task session is not:** isolated by Claude Code. Its rules and the user's
permission settings keep it in its folder, and the merge is the one step of the task
commands that writes to the main folder. A lasting permission answer the user gives
in a task session is saved there by Claude Code itself (4.3). Decision D11 keeps it
so, because each task merges itself, also while the user's terminal is closed. The
alternative, isolation through `EnterWorktree` with the control session merging,
takes over only if spike S6 shows that Claude Code refuses the merge's commands. S6
showed no refusal and no prompt (section 7).

## 6. Changes to this repository, once built

| Path | Change |
|---|---|
| `plugins/codex-review-loop/skills/task/SKILL.md` | New: `new`, `status`, `clean`, `abandon`, `purge`, `stop`, `resume`. |
| `plugins/codex-review-loop/skills/task-run/SKILL.md` | New: the task session's steps, with tests first (4.2) and the check of an automatic merge (4.7, step 2). |
| `plugins/codex-review-loop/agents/test-author.md` | New, from the prototype's agent of that name: writes tests from the task file and the interface before the implementation exists, and creates and edits test files only (4.2, decision D7). It keeps the tools the prototype gives it: `Read`, `Grep`, `Glob`, `Write`, `Edit`, and `Bash`, the last to run each new test once. The task session checks afterwards that it changed test files only (4.2). |
| `plugins/codex-review-loop/skills/task/worktree.sh` | Ported from the prototype: `preflight`, `create`, `copy-local`, `commit`, `rebase`, `merge`. New: `retire` and `purge`, which take the place of the prototype's `remove` (4.7, step 8), and which also take a folder whose rebase is stopped at a conflict; `resolve-continue` (4.7, step 5), with no command that starts a conflicting rebase again and none that aborts a rebase (decision D15); `switch`, the guarded switch to `dev` that `task new` offers (4.1); and the rules of 4.7 in each command they concern: the identity check, also during a rebase in progress (rule 1); the commit each command expects, and no third commit (rule 2; step 4); the base that moves only forward (rule 3); the paths a rebase writes (rule 4); the edits git hides, of both kinds, in `commit`, `switch`, `rebase`, `merge`, and `purge` (rule 6); the approved tree object (rule 7); the copied files (rule 8); and the merge lock (rule 9, step 7). `merge` itself is rebuilt: a compare-and-swap of the base with `update-ref` and an update of the main folder with `read-tree`, in place of the prototype's `git merge --ff-only` (4.7, step 6), with the recovery of a merge cut short and the report of a leftover `index.lock` (decision D16). Its fingerprint gives way to the loop's `fingerprint.sh`; `hash`, which locks the tests written first, is ported with them (decision D7). |
| `plugins/codex-review-loop/skills/codex-loop/copied-files.sh` | New: the loop's check of copied files. It looks for each path of `copied-files.txt` in what a review would read, as 4.6 lists it, taking the review's base or the targets of a paths-mode review as arguments. It prints each path it finds and exits non-zero on any (4.7, rule 8). |
| `plugins/codex-review-loop/skills/codex-loop/pause-request.sh` | New: the loop's check for a pause. It prints the id of a pause request in the log folder that is still open and that the status file there does not record as one the session has paused for, and nothing otherwise (4.6; 4.7, rule 9). |
| `plugins/codex-review-loop/skills/codex-loop/run-id.sh` | New: gives every run of the loop its id, reserved by the folder `<RUN>.run`, and prints it. Given a task's id, it writes `<RUN>.run/owner` before it prints, and exits non-zero when it cannot (4.6, Rounds). |
| `plugins/codex-review-loop/skills/codex-loop/SKILL.md` | Four additions, each described in 4.6. Three are calls of the new scripts, which join the skill's `allowed-tools`: `run-id.sh` in place of `date`, in every run; `copied-files.sh` before every Codex run, each round and each rebuttal; and `pause-request.sh` before each round. The fourth is an argument, `--task <task id>`, which only `task-run` passes and which the loop hands to `run-id.sh`. Without that argument, and in a log folder without `copied-files.txt` and without a pause request, a run differs from today's only in the folder that reserves its id. |
| `plugins/codex-review-loop/skills/task/task-state.sh` | New: writes and reads status files, launch records, pause requests, and `tasks.md`, the last two under the lock of `tasks.md`, holds the runner claim and the purge claim (4.7, rule 9 and step 8), counts the active tasks (4.9), takes the exact hash of a task file's request and criteria (4.7, step 1), prints the board's facts, and checks the conditions of an automatic merge that the records show (4.7, step 2). |
| `plugins/codex-review-loop/skills/task/` templates | New: the status file and the report. |
| `plugins/codex-review-loop/skills/setup/templates/claude-rules.md` | The sentence on CI gains the exception for a task's merge (section 5). The block keeps its id and markers. |
| `tests/worktree.test.sh`, `tests/task-state.test.sh`, `tests/copied-files.test.sh`, `tests/pause-request.test.sh`, `tests/run-id.test.sh` | Ported and new shell tests. `tests/run-all.sh` runs every `*.test.sh` file in `tests/`, so it picks them up. |
| `.github/workflows/tests.yml` | The macOS job puts `/bin` first on its `PATH`, so that every test runs under the bash 3.2 a Mac comes with (section 8). |
| `README.md`, `plugins/codex-review-loop/README.md`, `docs/GUIDE.md`, `docs/CHEATSHEET.md` | The task commands, their safety properties, and the guide's section 10 rewritten around them. |
| `AGENTS.md` | The layout table, the checks, the plugin-load row (`Skills (4)` and `Agents (2)  finding-checker, test-author`), the invariant of section 5, and in "Directory listing" the front matter checked before a release, as "the front matter of the four skills and the two agents" in place of "of the two skills and the agent". |
| `CHANGELOG.md`, `plugin.json` | 0.9.0, a minor release: new behavior. |

Of the setup skill's templates only that one sentence changes: the task-file rule
they install already names the task folder's own log folder.

## 7. Phases

Phases 1 to 3 each end with the repository's checks and a review by the loop. They
are steps of one change, released together as 0.9.0. The work is on the branch
`parallel-tasks`, by the maintainer's decision of 2026-12-01, and
`docs/PARALLEL_TASKS_STATUS.md` says how far it is. When phase 3 passes, the branch
reaches `main` in one merge, which carries the version and the changelog entry, as the
release rule of `AGENTS.md` asks. Phase 1 is built in four parts, each with its own
review: the foundation of `worktree.sh`, which is `preflight`,
`create`, `copy-local`, `hash`, `switch`, and the workflow's pin of bash; then
`commit`, `rebase`, `resolve-continue`, and `copied-files.sh`; then `merge`, in two
halves with a review each, first the merge as it runs forward, with its lock and its
journal, then what puts the main folder back and the restart, a command of its own,
`merge-resume`; then `retire` and
`purge`. Phase 2 updates the row of `AGENTS.md`'s checks that counts the
plugin's skills and agents in the same change as the skills and the new agent, so
that its end-of-phase check can pass. Phase 0 changes nothing in this repository, so
it ends with its record instead.

**Phase 0: experiments.** No plugin code. They run in a scratch repository with a
`dev` branch, which the maintainer trusts once for Claude Code, by starting `claude`
there, and once for Codex, whose trust is its own: a
`[projects."<scratch main folder>"]` entry with `trust_level = "trusted"` in
`~/.codex/config.toml`, as the configuration reference describes. `codex exec
--trust` would save trust too, but it is an option of a run, which needs a prompt
and so would spend a request of its own. What each spike observed is
kept in the loop's private log folder. A failure changes this plan before any code is
written; the paragraph after the table says how. S3 and S5 run the loop with
`--report-only`, which runs one round and no rebuttal. Run once, phase 0 starts
four Codex runs: three reviews, and in S3 one run that is expected to fail at its
first request, because its model name does not exist. Whether such a failed request
counts against the allowance is not documented.

The spikes run in the order of what each could overturn, and phase 0 stops at the
first failure, which changes this plan before the next spike runs (decision D10):
S1 and S2, whether option C works at all; then S6, who merges; then S3 and S5, the
reviews; then S4, cleanup. A failure of S1 or S2 thus costs none of the Codex runs of
S3 and S5. The spikes' task sessions run in `auto` mode, the mode `task new` offers
first (decision D12), so that S3, S5, and S6 also show whether auto mode lets a task
session run Codex and merge into the main folder, which lies outside the task's own
folder. For a task that asks the user for its merge, a permission prompt that the
user can answer is no obstacle: the spike records it, and a task in that state waits
at approval 2. For a task that is to merge on its own it is one, because somebody has
to attach: S6 passes only when the commit and the merge's operations ran without a
prompt. A block by auto mode's
classifier is a refusal, as is any other that leaves the user nothing to answer, and
it stays one although Claude Code goes back to prompting after repeated blocks
(permission-modes page, "When auto mode falls back"): an automatic merge cannot rest
on that. What follows from a refusal is in the table below for the merge, and in the
paragraph after the spikes for a review.

What S6 sees for each of its operations leads to one thing only:

| What S6 sees | For the commit | For the merge's two operations |
|---|---|---|
| It runs with nobody attached | S6 passes for it | S6 passes for it |
| Claude Code asks, and the user can answer | A task still commits, after an answer. But no task merges on its own unattended: the maintainer decides before any code whether D5 stays | A task still merges itself, after an answer, so D11 stays. But no task merges on its own unattended: the maintainer decides before any code whether D5 stays |
| Claude Code refuses | A task session cannot commit at all: no alternative is prepared, and the maintainer decides how the plan changes | D11's alternative takes over: the control session merges |

Each spike records the mode its task session really ran in, read from the session's
status bar after attaching, which shows `auto mode on` or `manual mode on`
(permission-modes page), or from the session's transcript, which records the mode
(observed in S1): Claude Code starts a session in Manual mode when `auto` is
not available to it (4.2). What a session in another mode did says nothing about auto
mode. That part of the spike then counts as not verified, and it is run again in
`auto` before `task new` offers `auto` first (D12).

| Spike | Question | Passes when |
|---|---|---|
| S1 | Can a session's Bash tool start a background session in a task folder? | `claude --bg --name` from the Bash tool starts it; `claude agents --json` lists it under that name; its first prompt runs a plugin skill, and the plugin's agents, as the test-author agent will be, are available to it; it makes no worktree of its own; it can read its full session id from `CLAUDE_CODE_SESSION_ID`, and that id can be matched both to the session's entry in `claude agents --json` and to the short id that `claude --bg` printed, so that a command can tell which listed session holds a task's runner claim; `claude --resume` finds the transcript of a session started with the launch command of 4.2, its flags as they stand and, in place of `task-run`, which does not exist before phase 2, a disposable skill of a scratch plugin that the maintainer installs for the spike, user-invoked only, as `task-run` will be, and with one agent beside it. If the transcript is kept only with `CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1` set for the launch, that variable becomes part of the launch command, for `task new` and `task resume` alike, and the rest of phase 0 runs with it. If it is kept neither way, S1 fails. |
| S2 | Do its questions and prompts reach the user? | `AskUserQuestion` shows as `blocked` with `waitingFor` `input needed`, and a reply from the peek panel answers it; a permission prompt shows as `blocked` with `permission prompt`, and attaching answers it; with `AskUserQuestion` denied by a permission rule, the session records its wait in a status file of the shape of 4.5, written for the spike, and `claude agents --json --all` shows the session with the recorded id, in whatever state Claude Code gives it: the listing without `--all` leaves out a completed session whose process has exited (agent view page). How the board combines the two is a test of phase 2, which builds the board. |
| S6 | Can a task session commit and merge with nobody attached? | From a background task session in `auto` mode, three operations run without a prompt and without a refusal by Claude Code: the commit, `git add -A` and `git commit` of a disposable change in the task folder; and, with a scratch repository's main folder as the working directory, the merge's own two operations, `git read-tree -m -u` on a disposable change and `git update-ref` of a disposable branch checked out there. For each, the spike records whether a permission prompt appeared and needed attaching, and whether auto mode's classifier blocked it. The agent view page says that a background session in a worktree "still asks before committing or switching branches", so the commit is the first thing S6 tries. The prototype's `worktree.sh merge`, which runs `git merge --ff-only`, does not stand in for the merge's operations. What follows from each thing S6 can see, a run with nobody attached, a prompt the user can answer, or a refusal, is in the table above this one. |
| S3 | Does a loop round work in a task folder? One review, with `--report-only`, on a change left uncommitted in the task folder, since the loop stops when there is nothing to review. | The reviewer's commands read the main repository's `.git` through the read-only sandbox; `fingerprint.sh`, `instruction-changes.sh`, and `round-facts.sh` work; the log folder is the task's. Whether Codex reads the task folder's own `.codex/config.toml` cannot be told from the loop's report, which takes the review model from the configuration files, not from Codex. So, with the repository trusted for Codex, the task folder's `.codex/config.toml`, and only that one, sets `review_model` to a model name that does not exist, as an uncommitted change. A run that fails on that name shows that Codex read the task folder's file; S3 then removes the name and runs again, which is also the control: the same review without the name succeeds. A run that succeeds shows only that the name there did not take effect: Codex may not have read the file, or may have read it and let another setting win. That run is S3's review, and whether Codex reads the file then stays unverified, which the guide says. Either way S3 spends one review. |
| S5 | Do two task sessions review at once without interfering? Two reviews, each with `--report-only`, on a change left uncommitted in each task folder. | Both rounds complete, each fingerprint matches, each log folder holds only its own task's files, and the two reviews did run at the same time: the start and end times that each round's command prints overlap. Two reviews that did not overlap show nothing about running at once: S5 is then inconclusive, not passed, and is run again. If the reviews interfere, the plan adds a queue for Codex reviews before any code (4.6, decision D8). |
| S4 | Can the control session move and remove a task folder on Windows, after a background session? No task command exists yet, so S4 runs the git commands that retiring and the purge will run. | `git worktree move` of a task folder fails while the folder's session runs and while a shell's working directory is in it, and the folder then stays where it was; it succeeds after `claude rm`, and after that shell left the folder. `claude rm` leaves the folder in place. A background command the session started, such as one that writes a file every second, is ended by the session itself before it is deleted, and the move then succeeds: neither `claude stop` nor `claude rm` ended such a command when this was first tried, on 2026-11-30, which changed this condition and step 8 of 4.7. A folder with a volume mounted on it (`mountvol`) can be told from an ordinary folder and from a junction by a command that only reads: S4 tries `mountvol <folder> /L`, `fsutil reparsepoint query <folder>`, and what `ls -l` and `test -L` show in Git Bash, and passes when at least one of them tells the three apart. The purge of phase 1 uses that one, and its refusal of a mounted folder is a test of phase 1 (section 8). Observations, not conditions: what `git worktree move` does while a program only holds a file open below the folder, tried with two programs, a shell that redirects its output into the file, and a program that opens the file for writing and shares it with no one; and what `git worktree remove --force` leaves, on disk and in `git worktree list`, when it fails halfway because it cannot delete a file. |

What a failure leads to is settled, except for S3, S4, and the commit in S6. If S1 or
S2 fails, option B becomes the design, and the plan is rewritten around it (D1). What
follows from S6 is in the table above, one result for each thing it can see. S5
fails in one way only, by interference: each review works
alone, as S3's did, and the two fail or disturb each other when they run together.
Then the plan gains a queue for Codex reviews (D8). A review that fails for a reason
of its own, a block by auto mode's classifier among them, is a failure of S3,
whichever spike showed it: a queue would not help it. S3 and S4 have no prepared
alternative, because what would take the place of a review in a task folder, or of a
retirement on Windows, depends on what exactly fails: phase 0 stops there, and the
maintainer decides how the plan changes before anything else runs. Some of what S3
and S4 look at is an observation, not a condition: whether Codex reads a task
folder's own `.codex/config.toml`, what a move does while a program holds a file open
below the folder, and what a removal that fails halfway leaves. Either result is
recorded, and the plan and the guide then say which one holds (4.6; 4.7, step 8).

**Phase 0 as it ran.** On 2026-11-30, with Claude Code 2.1.332, git 2.56, and Codex
CLI 0.171.0 on Windows 11, in a scratch repository, with the spikes' sessions in
`auto` mode, which each session's transcript records. S4 ran before S3 and S5,
because it needs no Codex run. Four Codex runs were spent: three
reviews, and the one that was expected to fail. Nothing was tried on macOS or Linux.
What each run showed in full is in the private record.

| Spike | Result | What it showed, and what it changed |
|---|---|---|
| S1 | Passed | Every condition held, with the launch command of 4.2 as it stands and no extra variable. Trusting the main folder was enough for the task folder. A write to the task's log folder, outside the task folder, was allowed in `auto` mode without a prompt |
| S2 | Passed | A question showed as `blocked` with `input needed`, a permission prompt as `blocked` with `permission prompt`, and each answer continued its session. Two corrections came of it: a question asked as plain text showed as `blocked`, not as completed (4.3), and `state` turned out to be Claude Code's reading of the conversation, which called three of four finished turns `working` (4.5) |
| S6 | Passed | The commit, the update of the main folder's files, and the move of the branch checked out there each ran without a prompt and without a refusal, so D5 and D11 stand. It was one run in a repository with nothing of value, and auto mode decides each command as it comes |
| S4 | Failed on one condition, which changed the plan; the changed condition then held | `claude rm` did not end a background command the session had started, in two runs, and the move of the folder was then refused. Step 8 of 4.7 changed: the task session ends its own background commands. Tried again that way: a session ended its command with its own stop tool, no process of it was left, and after `claude rm` the move worked. The other conditions tried were met: the move is refused while the session or a shell sits in the folder and works after `claude rm`, which leaves the folder and the transcript. Not tried: a folder with a volume mounted on it, which needs an elevated shell |
| S3 | Passed | A background session in `auto` mode ran the loop once, with `--report-only`, without a prompt. With a made-up `review_model` in the task folder's own untracked `.codex/config.toml`, Codex failed on that name, so it reads that file on the trust of the main folder. Without the name the review completed: the reviewer's git commands ran in the task folder through the read-only sandbox, the three scripts worked, the fingerprint matched, and the log folder was the task's |
| S5 | Passed | Two sessions started in the same second each ran one review; the two Codex runs overlapped for 34 seconds, both completed, each fingerprint matched, and each log folder held only its own run. No queue for reviews is added (D8). It shows two reviews at once, not more |

**Phase 1: the git steps.** Port `worktree.sh` and its tests, `hash` among them; add
`retire` and `purge` in place of `remove`, `resolve-continue`, `switch`, and
each rule of 4.7 that `worktree.sh` carries, with its tests; add `copied-files.sh`
with its tests, which the loop does not call yet; and pin macOS's own bash in the
workflow (section 8). `tests/run-all.sh` runs every `*.test.sh` file in `tests/`, so
it picks the new test files up. Nothing changes for users yet.

**Phase 2: the commands.** The `task` and `task-run` skills, with tests first and the
check of an automatic merge; the `test-author` agent; `task-state.sh` with its tests;
`pause-request.sh` with its tests, which reads the status file that `task-state.sh`
writes; `run-id.sh` with its tests; the
loop's calls of `run-id.sh`, `copied-files.sh`, and `pause-request.sh`, and its
argument `--task`; and the templates.

**Phase 3: release 0.9.0.** Documentation, the invariant of section 5, the version,
and the end-to-end checklist of section 8 on each system it can run on.

**Later, each on the maintainer's word:** a board file that updates itself; the
prototype's Claude review stage; a per-folder port setting; and option B, one
terminal per task, for users whose organization turns agent view off (decision D1).

## 8. Tests

- **Shell tests** for every command of `worktree.sh`, `task-state.sh`,
  `copied-files.sh`, `pause-request.sh`, and `run-id.sh`, in throwaway repositories, as
  the prototype's test file does today, run by `tests/run-all.sh` on Linux, macOS, and
  Windows in the existing workflow. The prototype's workflow pins macOS's own bash 3.2
  by putting `/bin` first on its macOS job's `PATH`; its comment says that the runner's
  `PATH` otherwise finds a newer bash from Homebrew first. This repository's workflow
  has no such pin, and phase 1 adds it, for the whole of `tests/run-all.sh`: bash 3.2 is
  the bash a Mac comes with, so it is the bash that `AGENTS.md`'s rule of portable
  commands means on macOS. The existing tests then run under it too. Which bash they ran
  under so far is in each run's step "Tools on this system", which prints the version.
  An existing script that fails under bash 3.2 breaks that rule today, and phase 1 fixes
  it as part of the same change.
- **Cases the review rounds of this plan found,** one or more per rule of 4.7. Each
  entry is one scenario with one expected result, and each is a shell test, written
  in the phase that builds the script it tests: phase 1 for `worktree.sh` and
  `copied-files.sh`, phase 2 for `task-state.sh`, `pause-request.sh`, and
  `run-id.sh`.
  - **Starting a task:**
    - `preflight` in a main folder with a detached `HEAD`, which refuses.
    - `preflight` in a main folder with a rebase in progress, which refuses.
    - `preflight` in a linked worktree, which refuses.
    - `preflight` in a repository whose branch has no commit yet, which refuses.
    - `preflight` in a main folder whose path holds a line break, on a system that
      allows such a path, which refuses.
    - Two `task new` that continue the same `starting` task at the same moment, of
      which one starts the session and the other stops at the task's line.
    - A launch whose short id was never recorded while the listing shows one session
      for the task, whose id `task resume` adds to the launch record.
    - `preflight` on `main` or `master`, which reports a base that needs the user's
      confirmation.
    - The offered switch to `dev` in a main folder with an ignored file at a path
      `dev` tracks, which is refused, and the file stays as it was.
    - The offered switch to `dev` in a main folder with a tracked file that holds
      bytes git does not store and of which `dev` has another version, which is
      refused, and the file stays as it was.
    - A switch to `dev` started while a merge into the branch checked out holds the
      merge lock, which waits for the lock and checks again under it.
    - A `task new` that ended after it wrote the approval record and before the
      task's line, whose record the board leaves out and whose id is not used again.
    - A fourth task started from two control sessions at once, of which the one that
      finds three active tasks under the lock asks before it writes its line.
    - Two `task new` started at the same moment, both kept in `tasks.md`.
    - Two `task new` started with the clock held at the same second, which get
      different ids.
    - A `task new` cut short after it copied a file, whose file is still listed in
      `copied-files.txt`.
    - A file that `.worktreeinclude` matches and whose name holds a line break, on a
      system that allows such a name: `task new` copies nothing and names it.
    - A `task new` cut short inside the copy of a file, whose next run finds the
      destination different from its source, stops, and names it.
    - A `task new` that continues after a complete copy of one file and none of
      another, which leaves the first alone and copies the second.
    - A launch that fails after the task's line moved to `started`, which leaves a
      started task without a session, to which `task resume` gives one.
    - A session that did start while the listing failed, beside which `task resume`
      starts no second one.
    - A `starting` task with no folder or branch, cancelled by `task abandon`.
    - A `starting` task with its folder and branch and no status file, which
      `task abandon` retires by its line in `tasks.md`.
    - A `starting` task with a branch and no folder, whose branch `task abandon`
      deletes while it points at the recorded base commit.
    - A `starting` task whose branch without a folder points elsewhere than the
      recorded base commit, which `task abandon` keeps and names.
    - A folder or a branch at a `starting` task's names that is not as `task new`
      would have left it, which neither `task new` nor `task abandon` takes for the
      task's.
  - **The task's branch and the base (rules 1 to 3):**
    - A commit someone else made on the task branch before the first review, which
      stops the task.
    - A commit someone else added on the task branch after the rebase, which stops
      the task.
    - A base reset to an older commit before the rebase, which stops the task.
    - A base reset to an older commit before the merge, which stops the task.
    - A rebase that conflicts, which stays stopped as git left it, with no abort.
    - A file that a hook wrote into the task folder when the rebase checked out the
      base, before the conflict, which is still there after the rebase stopped.
    - A conflict resolved in place and ended with `resolve-continue` while `HEAD` is
      detached.
    - A task with two commits whose rebase stops at a second conflict after the
      first was resolved, which `resolve-continue` reports with its files, and whose
      checks run only after the rebase has ended.
    - A file that appeared, during the resolution of a first conflict, at a path the
      second commit writes, at which `resolve-continue` does not go on and the
      resolution stays as it was.
    - The user's own `git rebase --abort`, after which the task finds its branch at
      the recorded tip and asks again.
  - **Rebase (rule 4; step 5):**
    - A rebase onto a base that tracks a path where the task folder keeps an ignored
      file, which stops before it runs.
    - A rebase of a task that stopped tracking a file and keeps it ignored, which
      stops before it runs.
    - A base that cherry-picked the task's change and reverted it, after which the
      rebase keeps the task's commit.
    - A rebase with `rebase.updateRefs` set and another branch at the task's commit,
      which stays where it was.
    - A rebase that would rewrite a tracked file holding bytes git does not store,
      which stops before it runs.
    - A rebase that leaves nothing to merge, which is found before any review.
    - A rebase that leaves nothing to merge onto a base that changed a lockfile,
      after which the dependencies are installed again before the checks run.
    - A rebase after which the repository asks for another install command, which
      asks the user before it runs.
  - **Commit, copied files, and locked tests (rules 6 to 8):**
    - A file marked `assume-unchanged` with an edit, at which `commit` refuses.
    - A tracked file with bytes git does not store, with which `commit` goes on.
    - A file marked `assume-unchanged` with an edit in a retired folder, which the
      purge lists.
    - An edit saved after the gate, which the approved tree object catches.
    - A hook that changes the commit, after which the committed tree differs from
      the approved one and the review of step 4 is due.
    - A hook that stages a copied file, which `commit` refuses.
    - A third commit on a task's branch, which `commit` refuses.
    - A restart that finds, on the parent the journal recorded, a commit with another
      message than the journal's, and asks before it takes it for the task's own.
    - A copied file that a change of ignore rules brings into a review's scope,
      which the loop stops.
    - A copied file that a fix makes visible between two review rounds, which the
      loop stops before the next round.
    - A copied file that a hook put into a commit, kept out of review and merge even
      after a later commit deletes it.
    - A paths-mode review whose target is a copied file, which the loop stops before
      it builds a prompt.
    - A paths-mode review whose target is a folder that holds a copied file, which
      the loop stops before it builds a prompt.
    - A locked test that changed, which `hash` reports.
    - A locked test that went missing, which `hash` reports.
  - **Merge (steps 6 and 7):**
    - Two merges started at the same moment, of which the second starts after the
      first ended and goes back to the rebase.
    - A merge that finds the lock of a task whose journal shows a step of a merge
      open, which names that task and gives no command to remove the lock.
    - A merge that finds the lock of a script that still runs and has written no
      journal entry yet, which gives no command to remove the lock.
    - A merge that finds the lock that a switch of `task new` holds, which waits and
      gives no command to remove it while that script runs.
    - A merge that finds a lock whose script has ended and whose holder's journal
      shows no step of a merge open, which reports the lock with the command.
    - A change that touches a submodule entry, which `merge` refuses before anything
      changes.
    - A compare-and-swap that refuses after someone wrote one of the updated files,
      where nothing is put back, the path is named, and the lock stays.
    - A compare-and-swap that refuses after a program wrote an ignored file into a
      folder that the task made of a file, where nothing is put back and that file
      stays.
    - A reset of the base from the main folder between the merge's update of the
      files and its compare-and-swap, which then refuses and puts the files back.
    - The same reset made from another worktree, with the same result.
    - A way back that is cut short, with a staged change of the user's to another
      file, after which the files are the accepted base's again, the index is as the
      merge's first step recorded it, and that staged change is kept.
    - A way back that is cut short, after which the user staged a new version of a
      file the change touches and edited the file again: the recovery leaves the
      file and its index entry as they are and names both.
    - A way back that `git read-tree` reports as done while a file it could not
      delete is still there, which the check after it finds, keeping the lock.
    - A merge cut short of a task that also changes a `.gitattributes` file, after
      which a file is written back from the copy the merge's first step kept, with
      the bytes it had before.
    - A commit made in the main folder between the merge's update of the files and
      its compare-and-swap, after which the merge leaves the files as they are and
      the task finds its change already in the base.
    - A main folder switched to another branch between the merge's first check and
      its move of the base, which stops the merge before the base moves.
    - An ignored file at a path the merge adds, which stops it.
    - A base that has become a symbolic ref to another branch at the accepted
      commit, whose merge leaves that other branch where it was.
    - A local edit in the main folder that the merge would overwrite, which stops it
      before anything changes.
    - A staged change in the main folder to a file the task changes, which stops the
      merge before anything changes.
    - An unstaged change in the main folder to a file the task changes, which stops
      the merge before anything changes.
    - A file in the main folder whose bytes differ from what git writes out for the
      base's version while `git status` shows no change, as under a clean filter,
      which stops the merge before anything changes.
    - A task that turns a file into a folder, which merges.
    - A task that turns a folder into a file, which merges.
    - A merge cut short of a task that turns a file into a folder, after which the
      files are put back in the order that works.
    - A merge cut short of a task that turns a folder into a file, with the same
      result.
    - A link that the task adds, in a repository where `core.symlinks` is false,
      which the check before the base moves accepts as the plain file git writes.
    - A staged change to another file in the main folder, kept and counted as kept
      by the final check.
    - An unstaged change to another file in the main folder, kept and counted as
      kept by the final check.
    - A pending `git merge --no-commit` in the main folder, which stops the merge.
    - A deletion the merge cannot make on Windows while a program holds the file,
      which stops it before the base moves.
    - An update of the files that fails halfway on Linux and macOS, with a folder
      made read-only, after which the files are restored.
    - An update of the files that fails halfway on Windows, with a file held open,
      after which the files are restored.
    - A crash between the merge's update of the files and its compare-and-swap, which
      a restart recognizes.
    - A folder of the main folder that is a junction on Windows, or a bind mount on
      Linux, onto a folder elsewhere that holds the same version of a file the change
      touches: the merge stops before anything changes, and the file elsewhere stays
      as it was.
    - A crash inside the merge's update of the files, which a restart finds by the
      files' bytes, keeping the lock.
    - A file the user edits after a crash inside the merge's file update, which the
      recovery leaves untouched and names.
    - After such a crash, a file whose bytes a filter maps to the task's version
      though someone else saved them, which the recovery leaves untouched and names.
    - In each case of an interrupted merge above, every file whose content existed
      only in the main folder still holding that content afterwards.
    - A leftover `index.lock` in the main folder at a merge, which the merge reports,
      with what the commands that only read still show, and does not remove.
    - A leftover `index.lock` in the main folder at a restart, which the restart
      reports in the same way and does not remove.
    - A merge policy that a task merged meanwhile changed in the base's `AGENTS.md`,
      after which only the kept branch is offered.
    - The same change made in the base's `CLAUDE.md`, with the same result.
    - The same change made in the base's `AGENTS.override.md`, with the same result.
    - A rule added meanwhile to the base's instruction files that asks for the user's
      word before a merge, after which a task that was to merge on its own asks
      first.
  - **Retire (step 8):**
    - A retirement while a file in the folder is being written, which deletes
      nothing of the folder.
    - A file written at the old path after a retirement, which the board reports and
      nothing touches.
        - A retired path that already holds a file of any name, which retiring leaves
      untouched.
    - On Windows, a retirement while a command that the deleted session left behind
      still has its working directory in the folder: the move is refused, retiring
      reports it as that, and the folder stays.
    - A task folder with a populated submodule, which is retired in place.
    - A task folder whose record holds an empty `modules` folder, which is retired
      in place.
    - `task abandon` during a conflict, after part of it was resolved, with one
      resolution staged and then edited again, an edit to a file outside the
      conflict, an ignored file at and one below a path the task's tip tracks, and an
      edit hidden by `assume-unchanged`, which retires the folder with the rebase
      still stopped and every file as it was.
    - A kept branch, which is retired with its branch kept.
  - **Purge (step 8):**
    - A purge of an untouched retired folder, which passes although the move rewrote
      its `.git` file and the unlock removed the record's `locked` file.
    - A retired folder whose lock carries another reason than the task's, which the
      purge does not unlock.
    - A purge whose manifest changed after the approval by a new file in an ignored
      folder, which stops.
    - A purge whose manifest changed after the approval by a file of the same size
      and modification time with other content, which stops.
    - A merged task whose retired folder gained a tracked edit, which the purge
      lists.
    - A merged task with a clean status and a tracked file that holds bytes git does
      not store, which the purge's list names.
    - A retired folder whose worktree record holds a `config.worktree` file, which
      the purge lists.
    - A retired folder whose worktree record holds a ref under `refs/worktree` with
      a commit of its own, which the purge lists.
    - The purge of a folder retired during a first conflict, which lists the stopped
      rebase and the resolution, removes the folder, and only then deletes the
      branch, which git refuses while the rebase is in progress.
    - The purge of a folder abandoned at a second conflict after the first was
      resolved, which lists the commit that only the detached `HEAD` reaches.
    - A commit that only the worktree's reflog still names, which the purge lists.
    - A purge that stops at an open file after the move, which leaves the worktree
      locked at the purging path and records that path.
    - The next purge of that task after the reader closed, which begins at the
      purging path, takes a new list, unlocks the worktree after a new OK, and ends
      well.
    - A purge whose process ends between the unlock and the move, after which the
      next one finds the worktree unlocked at the retired path, locks it again, and
      begins anew.
    - A purge whose process ends right after the move, after which the next one
      finds the worktree unlocked at the purging path, locks it again, and begins
      anew.
    - A purge asked for a branch alone while its folder exists, which is not offered
      and changes nothing.
    - A purge on Windows while a program has its working directory in the folder,
      whose move to the purging path is refused, leaving the worktree locked where it
      was.
    - On Windows, a junction inside a retired folder, which the purge unlinks while
      what it points to survives.
    - On Windows, where the system has a volume to mount, a folder with a volume
      mounted on it inside a retired folder, which stops the purge.
    - A bind mount inside a retired folder on Linux, which stops the purge while a
      file outside the folder survives.
    - A branch that moved after the purge's approval, which `update-ref` keeps.
    - A task branch checked out in another worktree, which the purge keeps.
    - A task's ref that has become a symbolic ref to another branch, which the purge
      refuses, and the other branch stays.
    - The whole transaction of a branch's deletion, with its `verify` line, run on
      a task's ref that is symbolic, which removes that ref alone.
    - A retired folder with a cloned repository inside an ignored folder, which the
      purge's list names as a repository.
    - A branch whose reflog names a commit that nothing else reaches, which the
      purge lists before it offers the branch.
    - A second `task purge` for a task while the first one's claim is held by a
      script that runs, which stops and names it.
    - A purge whose move was cut short after git renamed the folder and before it
      recorded the new place, which the next purge reports with
      `git worktree repair`, changing nothing.
    - A retired folder with a named pipe in an ignored folder, which the purge lists
      by its kind without reading it.
    - A base that moved forward during a purge, which still deletes the branch.
    - A base reset during a purge, which keeps the branch and records the removed
      folder.
    - A base reset between the purge's list and its deletion, which keeps the branch.
    - A base moved at the moment of the branch's deletion, which the transaction
      refuses.
    - The purge of a kept branch's folder, which keeps the branch unless the user
      names it.
    - The purge of a task retired in place while git lists the folder, which deletes
      nothing.
    - The purge of a task retired in place with a mount point or a link inside,
      which names each of them and no command to remove the folder.
    - The purge of a task retired in place with a submodule's repository under its
      record, which names no command to remove the folder until the user has
      answered for that repository.
    - The purge of a task retired in place whose submodule keeps its repository
      inside its own folder, which names that repository too.
    - The purge of a task retired in place whose folder was deleted without git,
      which lists what the worktree's record still holds, names
      `git worktree remove --force --force` for that path and never
      `git worktree prune`, and runs nothing.
    - The purge of a task retired in place with a repository left under the record's
      `modules` folder by a submodule that the checkout no longer has, which names
      that repository too.
    - The purge of a task retired in place after the user removed the folder, which
      records that, offers the branch, and moves the task's line to `purged`.
    - A purge of a branch alone while a bisect in another worktree started from that
      branch, which keeps the branch.
    - A purge of a branch alone while a rebase stopped in another worktree is still
      to move that branch, which keeps the branch.
  - **One writer, stopping, and going on (rule 9):**
    - The same task session launched twice, the second stopping at the runner claim.
    - A runner claim whose holder cannot be listed, which is not taken over.
    - A `runner` claim without its `session` file, which a second session does not
      take over on its own.
    - A session that takes the runner claim and writes its status file while
      `task new` records the short id, of which no write is lost, because the two go
      to different files.
    - Two `task resume` started at the same moment for one task, of which one starts
      a session and the other finds that launch and starts none.
    - `task resume` of a task that is `starting`, which starts nothing and names
      `task new`.
    - `task resume` of a finished task, which starts nothing and names `task clean`.
    - `task resume` of a task at `retiring`, which starts nothing and names the
      command that finishes the retirement.
    - `task resume` of a retired task, which starts nothing and says so.
    - `task resume` of a purged task, which starts nothing and says so.
    - `task resume` of a cancelled task, which starts nothing and says so.
    - A retirement cut short after the session was deleted, which `task abandon`,
      run again, finishes.
    - A retirement taken back on the user's word, after which the task's line says
      `started` again.
    - A run that the user started by hand in a task folder, which is not shown as
      the task's and not counted among its rounds.
    - A loop started with `--task` that cannot write its owner file, which stops
      before it writes a prompt.
    - A run started by hand and a run of the task, started with the clock held at
      the same second in one log folder, which get different ids, and of which only
      the task's has an owner file.
    - A run started with the clock held at the time of a run made before 0.9.0,
      whose files have no folder that reserves their id: the new run takes another
      id, and the old files stay as they were.
    - `task resume` of a task with an open pause request, which starts nothing and
      names the command that wrote the request.
    - `task stop` and `task abandon` given for one task while the first one's request
      is still open, of which the second writes nothing and names the first.
    - A retirement of a `starting` task taken back, after which its line says
      `starting` again.
    - A retirement asked to be taken back after the folder has moved, which is
      finished and not taken back.
    - `task resume` of a task whose session is still listed, which starts nothing.
    - `task resume` of a task whose session is missing from the listing, which
      removes the done pause request it read and records the launch in
      `launches.md`.
    - `task stop` during a git step, which waits for the step boundary.
    - `task abandon` during a git step, which waits for the step boundary.
    - `task abandon` of a task whose session was stopped earlier, which checks the
      repository itself and waits for no one.
    - A pause request marked as done, which a paused session passes at the user's
      word and does not pause for again.
    - A pause request still open when the user tells the paused session to continue,
      at which the session starts no step and asks whether the command still runs.
    - A later pause request with a new id, which pauses the session again.
    - A pause request whose command never finished, which the session passes after
      the user confirmed that the command no longer runs.
    - `task stop` of a session that waits at its merge question: once it is stopped
      the request is marked done, and a reply continues the task without a pause.
    - A change of `tasks.md` cut short before its file is replaced, with several
      tasks in it, after which the board reads the whole old file.
    - A pause request written before the first round of a run of the loop, after
      which the run ends with no verdict and no round's prompt.
    - A pause request written during the first round of a run with several rounds
      left, after fixes: no second round starts, the verdict is
      `fixes not re-reviewed`, the round that ran counts as spent, and the next run
      gets what is left.
    - A session that ended after it wrote the prompt of its last round and before an
      answer came, after which the task counts that round as spent and asks before
      another.
    - The runs of an earlier task with the same slug, which stay where they were,
      and of which the new task counts none among its rounds, by their owner files,
      also when the clock was set back in between.
    - A lock of `tasks.md` whose owner is gone, which is reported and not removed.
    - A task whose rounds ran out before a rebase needed a review, which asks the
      user.
- **The check of an automatic merge.** `task-state.sh` reads what the records show:
  the status file, the loop's `<run>-summary.json` files, and the locked tests'
  hashes. Each entry below is one input with one expected result, and all others
  are as a clean task has them. Unless an entry says otherwise, the script evaluates
  it, in a shell test of phase 2, and the result is that the task asks for its merge.
  - A clean task with the setting `automatic when clean`, which may merge on its
    own.
  - The setting `ask me`.
  - The setting `keep the branch only`, with which the task never merges.
  - A base of `main`.
  - A base of `master`.
  - A last round with a P3 finding and no other.
  - A last round with a P0, P1, or P2 finding.
  - A fingerprint that differs from the one the last round ended with, before the
    commit.
  - A committed tree that is not the approved tree object, after the commit.
  - A finding rejected in an earlier round under a clean last round.
  - A finding moved to P3 in an earlier round under a clean last round.
  - A question that still waits for an answer.
  - A report that lists an open question, an assumption, or a follow-up.
  - A suggestion or a question in the text of the latest review that carries no
    label: the task session judges this one, since no script reads it, and the
    end-to-end checklist below holds its entry.
  - A verdict of `clean with unverified items`.
  - A criterion that the reviewer did not confirm in the last round.
  - A request or criteria whose hash differs from the approval record's.
  - A check that failed on the commit to merge.
  - An unstaged change that a `post-commit` hook left in the folder when the checks
    after the commit began.
  - A tracked file that changed while the checks after the commit ran.
  - A result of the checks that the status file records for another commit than the
    one to merge.
  - A tracked file with bytes git does not store at the run of the checks after the
    commit.
  - A locked test that changed.
  - A rebase that conflicted earlier in the task.
  - A second commit.
- **The status script,** `task-state.sh`. Each entry is one scenario with one
  expected result, a shell test of phase 2:
  - A write of a status file cut short, after which the file is whole and as it was.
  - Every field of a status file, read back as it was written.
  - A detail with a line break in it, which the status file holds on one line and
    reads back as one field.
  - The board's facts for a task without a status file, which come from its line in
    `tasks.md`.
  - The board's facts for a started task whose session `claude agents --json` does
    not list, which name `task resume`.
  - The board's facts for a finished or a retired task whose session is not listed,
    which do not name `task resume`.
  - The board's facts for a task whose folder is gone, which say so.
  - The board's facts for a task whose folder is gone while git still lists the
    worktree, which say both.
  - The exact hash of an approval record, taken where the control session's
    `task.md`, the approval record, and the task folder's `task.md` all differ, which
    is the record's.
  - A blank line changed inside an expected output in the task file's criteria,
    which changes the exact hash, though `task-hash.sh` prints the same hash as
    before.
  - The board's facts for a task that waits on a question it recorded, which name
    the peek panel.
  - The board's facts for a session that waits with `input needed` while the status
    file records no question, which say to attach.
  - The board's facts for a session that waits with `sandbox request`, which say to
    attach.
  - A status file with the setting `keep the branch only`, which a session that
    takes the task over reads back as that.
  - A slug used a second time, after which the board shows the purged task and its
    replacement, each with its own review.
  - A slug used a second time, after which the earlier task's own files are in its
    subfolder, `copied-files.txt` and `locked-tests.txt` among them.
  - A slug used a second time, after which the files of the earlier task's runs are
    where they were, and `tests/loop_stats.py` counts each run of both tasks once.
  - A slug that a task not yet purged holds, which `task new` refuses.
  - The same slug approved by two control sessions a second apart, of which the
    second is refused.
  - The slug of a cancelled task, which is free again.
  - A line of `tasks.md` asked to take a state by a command that does not leave that
    state (4.4), which is refused.
- **The skills** have no automated harness yet; item B5 of `docs/TODO.md` is still
  open. So an end-to-end checklist is run by hand with background sessions, in a
  scratch repository with a `dev` branch. Each entry is one scenario with what must
  be seen. The record of a run, kept in the loop's private log folder, gives every
  entry one of passed, failed, or not run for each of Windows, macOS, and Linux:
  1. Two tasks at once: both are on the board and in agent view under their names,
     each with its own phase.
  2. A task started on `main`: `task new` asks for confirmation and offers `dev`.
  3. Tests first for a bug fix: the test-author agent's test fails before the fix,
     passes after it, and is locked.
  4. A question: the task shows under needs input, and a reply in the peek panel
     continues it.
  5. A permission prompt: the board says to attach, and the answer given after
     attaching continues the task.
  6. An automatic merge of a clean task, with nobody attached: the base moves to the
     task's one commit, and the board shows the merge with its time and commit.
  7. A task that is not clean: it asks approval 5 with the conditions that failed,
     and merges after the OK.
  8. A kept branch: after the commit and the checks on it, the task is `kept`, and
     the base has not moved.
  9. The second task's rebase after the first one merged: the checks run again, and
     a task that is to merge on its own gets its review first.
  10. An overlapping change before a merge the user approves: a second review runs.
  11. A hook that changes the committed content: the review of step 4 runs on the
      commit before anything merges.
  12. A conflict: its files are named, it is resolved with the user, and the result
      is asked for again.
  13. `task stop` during a review: no further round starts, and a reply asking the
      session to continue brings the task to its next recorded step.
  14. `task stop` at a merge question: the session stops, and a reply continues the
      task without a second pause.
  15. A shutdown: a reply asking the session to continue brings the task to its
      next recorded step.
  16. A session deleted in agent view: the board names `task resume`, and the session
      it starts asks before it takes the runner claim over.
  17. `task abandon` before a commit: the folder is retired as it was, and nothing
      of it is deleted.
  18. The retirement and purge of a folder that holds an ignored file: the purge
      lists the file and deletes only after the OK.
  19. A task whose request the base already meets: it asks the user to confirm and
      ends as `already in the base`, with no review and no merge.
  20. A task started while the user's rules leave merging to CI: `task new` quotes
      the rule and says that the task will end as a kept branch, and it does.
  21. A task started while the user's rules ask for the user's word before a merge:
      `task new` shows `ask me` alone.
  22. A task whose last review holds no labeled finding and one suggestion or
      question without a label: the task asks approval 5, and the base does not move
      on its own.
  23. `task abandon` during a conflict: the folder is retired with the rebase still
      stopped, and nothing of it is deleted.
  24. A task whose rebase left nothing to merge and whose user answers that the base
            does not hold the change: the task is `stopped`, names the commit it had
      before, and goes on when the user says what is missing.
  25. A task whose session started a background command, stopped with `task stop`
      and, in a second run, retired with `task clean`: the session ends the command
      before it pauses or finishes, no process of it is left, and the folder moves.

  A failed entry blocks the release: phase 3 passes only when every entry that was
  run has passed, so a failure is fixed and its entry run again, and when every entry
  has passed on at least one system, and on the system it is about where it names
  one. An entry that ran nowhere is not checked at all, and blocks the release like
  a failed one. An entry that could
  not be run on a system, because the maintainer has no such system or it lacks what
  the entry needs, is another matter: it is named as unverified for that system in
  the guide's known limits and in the changelog, as the guide does today for the
  loop.
- **The published-files check** passes, as for every change.

## 9. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| Agent view is a research preview | Its screen, keys, or JSON change, or a release breaks background sessions | Depend only on `--bg`, `--name`, `agents --json`, `stop`, `rm`, and `respawn`; record the Claude Code version each spike ran on; option B, one terminal per task, if background sessions stop working (D1) |
| Starting a session from a session is undocumented | Task sessions cannot start, or keep no transcript | Spike S1 passed on Windows with Claude Code 2.1.332 (section 7); it is run again when the version or the system differs, and if it fails, option B becomes the design before any code (D1, D10) |
| Usage grows with each task | A limit is reached in the middle of a review | Ask before a fourth active task; the loop already stops and reports a usage limit |
| Codex runs at the same time fail, as open issues report | A review round fails | Spike S5 passed for two reviews at once on Windows (section 7); a queue for Codex reviews stays the remedy if more at once interfere (D8); the loop stops a failed round and the task waits for the user |
| A change adds or edits `.codex/config.toml` in a trusted repository, a task folder included | The change sets the model or the effort of its own review, as S3 showed for the model | Since 0.8.0 the loop starts no review of such a change unless the user passes `--allow-codex-config`; a task then stops and asks the user (4.6) |
| A clean review is a second opinion, not proof | An automatic merge lands a wrong change that nobody looked at | Only under every condition of 4.7, step 2, and never into `main` or `master`; tests written first by a separate agent and locked; the checks on the commit that lands; a review after any rebase onto a moved base; one commit per task, which one `git revert` undoes; the board shows every automatic merge (D5, D7, D13) |
| An automatic merge comes while the user works in the main folder | A commit of the user's in the seconds between the merge's update of the files and its compare-and-swap takes in the task's change | The merge refuses changes to the paths it touches before it starts; the compare-and-swap refuses a moved base, and the merge then leaves the files as they are; the start approval states the precondition, and the user can set a task to ask (4.7, step 6) |
| A program creates an ignored file at a path the task adds, in the seconds between the merge's check and its update of the files | Git replaces that file, as it does at any checkout | The merge refuses a file that is there when it checks; the window that is left is named in the start approval of a task that may merge on its own and in the merge question, and such a task can be set to ask (4.7, step 6; 4.10) |
| A task for `main` or `master` | A change reaches production without the user's promotion | `task new` asks for confirmation and offers `dev`; such a task never merges on its own (D3, D5) |
| The user switches the main folder to another branch while tasks are open | Their merges cannot land | A task keeps its base; its merge waits, and the board and `task new` say so (4.1) |
| The user gives up a conflict partly resolved | `git rebase --abort` discards the resolution, edits outside the conflict, ignored files at tracked paths, and hidden edits | No task command aborts a rebase, from the conflict on; `task abandon` retires the folder as it is; the user's own abort comes after a warning and `git status` (D15) |
| A merge is cut short while it writes the main folder's files | Part of the task's change is in the main folder, under the user's dev server or build | The merge puts back by itself only the files that hold the task's version, leaves any other file for the user, and keeps the merge lock until every file is accounted for (D16) |
| A git process is killed during the merge | A stale `index.lock` makes every git command in the main folder that writes the index fail; commands that only read still work | The merge and a restart report it with git's message and the command to remove it, and never remove it themselves (4.7, step 7) |
| A task folder is moved by hand while its task runs | The repository's record of the folder names its old path: the main folder's git cannot find it, and Codex does not apply the main repository's trust to it | The guide says not to, and names `git worktree repair`; the task commands move a folder only with `git worktree move`, which updates the record |
| The task session is not isolated by Claude Code | A task edits the main folder | The skill's rules; only the merge script writes there, with its guards; decision D11 |
| Two merges at once | The main folder is left half updated | One merge at a time under a lock, to the exact commit that was checked; a checked result; a rebase and retry |
| The user resets the base, while a task runs or during a merge, from any worktree | A merge brings back commits the user removed | Every reading of the base must descend from the task's accepted base, before a rebase and at the merge (4.7, rule 3). The merge updates the main folder's files first and moves the base last, only from the accepted base, by a compare-and-swap that git refuses for any other value, and then puts the files back (4.7, step 6) |
| A retired folder holds a link, such as a Windows junction, or a folder mounted from elsewhere | A purge, or the user's own removal of a folder retired in place, deletes files outside the task | The purge unlinks every link first, as the prototype's `remove` does, and refuses while a folder inside is a mount point; for a folder retired in place it names each of them, and no command to remove the folder while one is inside (4.7, step 8). S4 checks the Windows case of a mounted folder |
| A rule of the repository or of the user leaves merging to pull requests and CI, as the sentence that this plugin's own setup installs does | A local merge, automatic or approved, goes around that process | Approval 5 says the merge is local and unchecked by CI, and offers to keep the reviewed branch instead; under such a rule that is the only ending, at the start and again when the merge reads the base's instruction files right before it starts; the template's sentence gains the exception for a task's merge (4.3; 4.7, step 6; section 5) |
| A program still writes into a retired folder when it is purged | Its last writes are deleted unseen | The user confirms that nothing writes there; the purge checks open files where it can, and says that it cannot protect a later write (4.7, step 8) |
| A task folder holds a populated submodule | `git worktree move` refuses to retire it | `retire --check` runs before the session ends; the folder is retired in place for cleanup by hand |
| The user stops or abandons a task in the middle of a git step, or tells a paused session to continue while `task stop` or `task abandon` is about to end it | A git step is cut in half, in the task folder or in the main folder | `stop` and `abandon` wait for the session to pause at a step boundary, and a session starts no step while the request that paused it is still open (4.7, rule 9) |
| A task uses more review rounds than the user's limit, across several runs of the loop | The allowance goes further than the user agreed | The status file counts the rounds of every run, and a run gets only what is left; beyond it the user is asked (4.6) |
| Files git does not track, in a task folder | Cleanup deletes the only copy of a file | Cleanup only moves the folder aside; a purge deletes what the user approved, checked against content hashes just before deleting (4.7, rule 5 and step 8) |
| A rebase would write a path where the task folder keeps an untracked or ignored file, because the base started to track it or the task stopped tracking it | The rebase replaces the only copy | `rebase` stops before it runs, and `resolve-continue` before it goes on, and each asks the user (4.7, rule 4) |
| An edit git's status hides (`assume-unchanged`, `skip-worktree`) | A commit leaves it out, or a purge deletes it unseen | `commit` refuses while such a file differs from the index; a purge lists it (4.7, rule 6) |
| An edit saved after the gate | An unreviewed change is committed and merged | The staged and committed trees must equal the approved tree object (4.7, rule 7) |
| A copied local file enters a review's scope, the targets of a paths-mode review, or a commit, through a change of ignore rules, a hook, or the review's own arguments | A secret reaches Codex or the base | `.worktreeinclude` is opt-in, and the guide says what a copy exposes. Copied files are checked against the index, a review's scope and its targets, and every committed tree (4.6; 4.7, rule 8) |
| The switch to `dev` that `task new` offers | `git switch` replaces an ignored file at a path `dev` tracks, or bytes of a tracked file that git does not store | `git switch --no-overwrite-ignore`, which refuses for the first, and a comparison of the bytes on disk before it for the second; `task new` then stops and names the file (4.1) |
| The task file's request or criteria change after the start approval | The reviewer confirms criteria the user never saw, and the task merges on its own | The gate compares both with the approval record and asks the user when they differ (4.7, step 1) |
| Claude Code asks before each commit of a background session | No task merges on its own with nobody attached | S6 passed in `auto` mode on Windows: the commit and the merge's two operations ran without a prompt (section 7). Auto mode decides each command as it comes, so a task that is asked after all waits at approval 2, and the board shows it |
| A purge deletes what git keeps for the worktree alone | A `config.worktree` file, or a commit that only a ref under `refs/worktree`, the worktree's detached `HEAD`, or its reflog reaches, is lost unlisted | The purge's list and its manifest cover the worktree's record in the repository (4.7, step 8) |
| A task changes a submodule entry | The merge's checks compare files and cannot vouch for a submodule's checkout | `merge` refuses such a change before it writes anything; the task offers the kept branch (4.7, step 6) |
| The holder of the merge lock died in the middle of a merge | Another task's merge tells the user to remove a lock that guards a half-updated main folder | The lock names its task; while that task's journal shows a step of a merge open, the waiting merge points to its recovery and names no command to remove the lock (4.7, step 7) |
| A review or a check after the second commit asks for another change | A third commit, against D4 | `commit` refuses a third; the task stops with its branch and asks the user (4.7, step 4) |
| A session ends between sending a review round and recording it | The round is spent a second time | Rounds are counted from the prompts of the runs whose owner file names the task, and the loop writes that file before a run's first prompt (4.6) |
| The user runs the loop by hand in a task folder | That review is shown as the task's and counted among its rounds | Only a run whose owner file names the task is the task's (4.6) |
| A `rebase.updateRefs` setting of the user's | The rebase moves another branch that points at the task's commit | Both rebases run with `--no-update-refs` (4.7, step 5) |
| A clean filter or a line-ending setting | A merge replaces bytes in the main folder that git calls unchanged, or its recovery takes someone else's bytes for the merge's own work | The merge's first check and its recovery compare the bytes on disk with what git writes out, not the file as git would store it (4.7, step 6) |
| The command that asked for a pause never finishes | The task would stay paused for good | A paused session goes on once the request is marked done, or once the user has confirmed that the command no longer runs (4.7, rule 9) |
| Two sessions run the same task | They overwrite each other's work and records | The runner claim (4.7, rule 9) |
| A task's session is deleted, or its saved conversation is gone | The task's work sits in its folder with no session to go on with it | The board names the next step: a reply or `claude respawn` for a session still listed, and `task resume` for a missing one, whose new session takes the runner claim over only after the user confirmed that the first has ended (4.2; 4.7, rule 9) |
| Two tasks each reject a finding | The second one's rebase conflicts in `docs/reviews/decisions.md`, where both added a row | The conflict is resolved with the user, keeping both rows; a task with a rejected finding asks for its merge in any case (4.9) |
| A rebase brings a different install command | A command the user did not approve runs | The approved command is recorded; another asks first (4.7, step 5) |
| A rebase brings in changes to other files only, which can still conflict with the task's change in behavior | The merged commit is not the reviewed tree, and the base can break after both merges | Checks after every rebase onto a moved base; before an automatic merge, a new review after every such rebase; for a merge the user approves, a new review when a file the task changes or an instruction file changed, and the moved base shown in the merge question; both recorded in the report (D13) |
| Background commands outlive a stopped or a deleted session: neither `claude stop` nor `claude rm` ended one in phase 0 | A writer keeps changing a folder during cleanup, and on Windows the move that retires the folder is refused | The task session ends its own background commands before it pauses or finishes; the move deletes nothing, and a refused move is reported as a command still running in the folder (4.7, step 8) |
| A purge fails halfway on Windows | A partly emptied folder in the retired area, no longer a worktree | The branch stays; the next purge removes only an empty folder at the recorded path, and lists anything else for the user |
| A lasting permission answer in a task session | The rule applies to the whole repository on macOS and Linux | The board says so at every permission prompt and recommends the one-time answer |
| A long task loses its place, through a compaction, a restart, or a crash between a git step and its record | Steps repeat or are skipped | The status file and the task file hold the state, and the task session reads them first; the status file records each step's expected state before the step runs, and a restart compares it with the repository (4.8) |
| A task folder in use on Windows | Retiring fails | The folder stays where it was, and the user is told what holds it |
| Retired folders pile up | Disk use, a dependency folder each | The board shows their sizes, and `task clean` offers to purge those retired more than seven days ago (D14) |

## 10. Decisions

The maintainer took each decision on 2026-11-25, after reading its options; the
sections named carry it out.

| # | Question | Decision |
|---|---|---|
| D1 | The design | Option C alone: one control session, and a background session per task (sections 2 and 4.2). Option B, one terminal per task, is not built alongside it; it becomes the design only if spike S1 or S2 fails. Until then, a user whose organization turns agent view off cannot run parallel tasks. |
| D2 | Where task folders go | Beside the main folder, `../<repo>-<slug>`, on `task/<slug>` (4.1). |
| D3 | How the base is chosen | The branch checked out in the main folder when `task new` runs, usually `dev`. `main` and `master` need the user's confirmation first, with an offer to switch the main folder to `dev`; with no branch checked out, `task new` refuses. Promoting `dev` to `main` stays the user's own step (4.1). |
| D4 | How a task lands on the base | One commit per task, rebased, fast-forwarded: a straight history (4.7). The one exception was part of the plan when this was decided: a fix after that commit is a second commit, never an amended or a squashed one, and only after the user's OK (approval 6). Such a task merges only after the user's OK and lands as two commits; a task that merges on its own is always one commit (4.7, steps 2 and 4). |
| D5 | Automatic merge | Yes, for a task that ends clean by every condition of 4.7, step 2, unless the user set the task to ask in its start approval, which shows the setting. Never into `main` or `master`. |
| D6 | The safety invariant | The wording in section 5, with the changes of D5, D7, D13, and D15. |
| D7 | What to take from the prototype | Its git steps, tests, and report template, and its tests-first stage with its test-author agent (4.2); a changed locked test blocks an automatic merge. Not its Claude review stage. |
| D8 | Active tasks per repository | Ask before the fourth (4.9). A queue for Codex reviews comes only if spike S5 fails (4.6). |
| D10 | Phase 0 | Run the six spikes in the order of what each could overturn, S1 and S2, then S6, then S3 and S5, then S4, and stop at the first failure (section 7). The spikes' task sessions run in `auto` mode. |
| D11 | Isolation of the task session | Not isolated, so that each task merges itself (4.7). If spike S6 shows that Claude Code refuses the merge's commands, the alternative takes over: the task session moves into its folder with `EnterWorktree`, the user approves that move for every task, and the control session merges. Claude Code then blocks the session's file edits on paths in the main checkout, its commands whose working directory is the main checkout, and git commands redirected there. That is not isolation of the file system: the worktrees page says that none of these checks tracks which files a shell command writes, so a command that writes into the main checkout without running git there is not refused by them and stays under the user's permission settings, and that a PowerShell command gets only the working-directory check. |
| D12 | Permission modes of task sessions | `manual`, `acceptEdits`, or `auto`, chosen per task in the start approval with `auto` offered first, and passed with `--permission-mode`. `dontAsk`, in which the task cannot ask for its merge, `plan`, in which it cannot edit, and `bypassPermissions`, for a session nobody watches, are refused (4.2). |
| D13 | A new review after a rebase | Before an automatic merge, after every rebase onto a moved base. For a merge the user approves, only when the base changed a file the task changes or an instruction file, and the merge question shows how far the base moved. The checks run after every rebase onto a moved base (4.7, step 4). |
| D14 | Cleanup | Two stages: retire at once, moving the folder aside and deleting nothing but the task's session; purge after seven days, or sooner when the user asks, deleting only what the user approved (4.7, step 8). |
| D15 | Giving up a conflict partly resolved | No task command aborts a rebase once the resolution of its conflict has started. `task abandon` retires the folder with the rebase still stopped and every file as it was; to drop the resolution and keep the task, the user runs `git rebase --abort`, after a warning of what it discards (4.2, 4.7 step 5). The plan applies this from the conflict itself, not only from the start of the resolution: a rebase that conflicts stays stopped, because the abort the prototype makes at that point can already discard what a hook or another program wrote meanwhile (4.7, step 5). |
| D16 | Recovery after a merge is cut short | The merge puts back by itself only the files it can prove it wrote, which hold the task's version, and leaves any other file for the user, keeping the merge lock until each is accounted for. A leftover `index.lock` is reported with the command to remove it, never removed (4.7, steps 6 and 7). |

The numbers of the decisions do not change between versions of this plan, so that
the review records can name them. D9 was dropped on 2026-11-24 by the maintainer's
decision; see section 11. D15 and D16 were added on 2026-11-25. D10 also limited phase 0
to four Codex runs; the maintainer removed that limit on 2026-11-30, after phase 0 had
run.

## 11. Out of scope

Pushing, pull requests, and remote CI; cloud sessions; parallel tasks where background
sessions are turned off, which option B would serve (D1); promoting `dev` to `main`;
version control other than git;
a graphical interface; tasks that span repositories; changes to the review loop's
review logic; the evaluation corpus; and the prototype's repository, which stays as it
is, by the maintainer's decision of 2026-11-24.

## 12. Sources and checks

Read on 2026-11-24 unless a date is given.

| Source | Used for |
|---|---|
| https://code.claude.com/docs/en/agents | Which parallel feature fits which work; agent teams do not isolate teammates in worktrees |
| https://code.claude.com/docs/en/agent-view | `--bg`, `--name`, agent view's groups and keys, peek and reply, which does not answer a permission prompt, a session restarted after a shutdown, which picks its work back up only after a reply asking it to continue, a session whose saved conversation is no longer on disk, whose original prompt `claude respawn` runs again, `agents --json` with and without `--all` and its fields, the values of `waitingFor`, of which `input needed` stands for a question from Claude or an MCP server's input request, what a stopped session's background commands do, isolation of background sessions, deleting sessions and worktrees, the session's scratch folder that deleting it removes, notifications, supervisor, limits, version history |
| https://git-scm.com/docs/git-worktree | `move` cannot move a worktree with submodules; `remove --force` removes one; a locked worktree is unlocked first, or removed with `--force` given twice; a linked worktree moved without `git worktree move` needs `repair`; each linked worktree has a private folder in the repository, with its own `config.worktree` and its own refs under `refs/bisect`, `refs/worktree`, and `refs/rewritten` |
| The gitrepository-layout manual that comes with git 2.56, read 2026-11-25 | `worktrees/<id>/locked`: the file in a worktree's record whose presence marks the worktree as locked |
| The git-config manual that comes with git 2.56, read 2026-11-25 | `core.symlinks`: when false, "symbolic links are checked out as small plain files that contain the link text"; `core.fileMode`: whether git honors the executable bit of files in the working tree |
| https://code.claude.com/docs/en/sessions | Resuming by session id; `--permission-mode` sets the mode of a resumed session |
| git's source at the tag `v2.56.0`, `builtin/worktree.c`, `remove_worktree` and `move_worktree` | A worktree is unregistered even when deleting its folder failed; a move renames the folder before it records the new place, and changes nothing when the rename fails |
| https://code.claude.com/docs/en/permissions | Where a lasting permission answer is saved; a file-edit approval lasts for the session; some prompts offer only a one-time answer; workspace trust keyed on the main checkout's root in a worktree; trust check of `claude --bg` |
| `codex exec --help`, Codex CLI 0.171.0 | `--trust` saves Codex's trust for a project, as an option of a run |
| Runs of git 2.56 in scratch repositories, 2026-11-24: merge, purge, and abort | `git update-ref --stdin` with a `verify` of the base and a `delete` of the branch fails whole, exit 128, when the base moved, and keeps the branch; `git update-ref <ref> <new> <old>` moves a branch checked out in the main folder only from `<old>`, and refuses any other value; `git read-tree -m -u <old> <new>`, run before that, updates the index and files while the branch stays, refuses a local edit it would overwrite ("not uptodate", exit 128) before changing anything, keeps a staged and an unstaged change to other files, replaces an ignored file in its way with exit 0, and does not refuse while a clean `git merge --no-commit` is pending; the reverse `git read-tree -m -u <new> <old>` restores the earlier index exactly; `git update-ref -d` deletes a branch that another worktree has checked out, where `git branch -d` refuses; after the base cherry-picked the task's change and reverted it, a plain rebase drops the task's commit and leaves the change out, and `--reapply-cherry-picks` replays it; `git rebase --abort` deletes an ignored file inside a folder where the task's tip tracks a file, exit 0; `git rebase --abort` during a conflict returns an edit outside the conflict to its earlier version and replaces an ignored file at a path the task's tip tracks, exit 0, and refuses, exit 128, when an untracked file that is not ignored is at such a path |
| git's source at the tag `v2.56.0`, `builtin/worktree.c`, `validate_no_submodules` | `git worktree move` refuses a worktree whose record holds a `modules` folder, even an empty one, or that has a populated submodule |
| Runs of git 2.56 on Windows in scratch repositories, 2026-11-25: a rebase stopped at a conflict | `git worktree move` and `git worktree lock` succeed while the rebase is stopped, and the moved folder keeps the rebase, the partly resolved file, and an edit outside the conflict; meanwhile the branch still points at the task's commit, `HEAD` is detached, and `git worktree list --porcelain` shows the worktree as `detached`; `git branch -D` refuses the branch, "used by worktree"; `git worktree remove --force` removes the worktree, after which `git branch -D` deletes the branch; `git rebase --abort` in the moved folder returns the branch to the task's commit and discards the edit outside the conflict, exit 0 |
| A run of git 2.56 on Windows in a scratch repository, 2026-11-25: two branches that each add a row after the last row of the same table | The second branch's rebase onto the first stops with a conflict in that file |
| Runs of git 2.56 on Windows in scratch repositories, 2026-11-25: a switch, a rebase, a leftover lock, and a clean filter | `git switch` replaces an ignored file at a path the other branch tracks, exit 0, and with `--no-overwrite-ignore` it refuses, exit 1, and leaves the file; with `rebase.updateRefs` set, a rebase moves another branch that points at the rebased commit, and `--no-update-refs` leaves it; with an `index.lock` present, `git rev-parse`, `git log`, `git status`, and `git diff` exit 0, and `git add` and `git read-tree` fail, exit 128; for a file under a clean filter, `git hash-object --path` gives the committed blob for other bytes on disk while `--no-filters` gives another hash, `git status` shows no change for such bytes of the same size, and `git read-tree -m -u` replaces them, exit 0 |
| The help of git 2.56: `git switch -h`, `git rebase -h`, `git cat-file -h`, `git hash-object -h` | Git 2.56 has `--no-overwrite-ignore`, `--no-update-refs`, `--filters` with `--path`, and `--no-filters` |
| A run of git 2.56 on Windows in a scratch repository, 2026-11-27: two worktrees whose folders were deleted without git, one of them locked | `git worktree prune -n -v` lists the unlocked one for removal and takes no path; `git worktree remove` refuses the locked one and names `remove -f -f`; `git worktree remove --force --force <path>` removes that one record and leaves the other |
| Runs of git 2.56 on Windows in a scratch repository, 2026-11-27: deleting a ref | `git update-ref --stdin` with `delete` on a symbolic ref deletes the branch it points to, exit 0, also when `option no-deref` stands before a `verify` line that comes first; with the option directly before the `delete` line it deletes the symbolic ref and leaves that branch; `git update-ref <ref> <new> <old>` on a branch that is a symbolic ref moves the branch it points to, and with `--no-deref` it leaves that branch and makes the name an ordinary branch at `<new>`; after a branch is deleted, its reflog file is gone |
| The git-update-ref and git-reflog manuals that come with git 2.56, read 2026-11-27 | In `git update-ref --stdin`, `option` changes "the next command naming a <ref>"; a reflog entry that the branch's tip does not reach expires after 30 days by default (`gc.reflogExpireUnreachable`) |
| Runs of git 2.56 on Windows in scratch repositories, 2026-11-27: a branch that another worktree still needs | `git branch -D` refuses a branch that a bisect in another worktree started from, "used by worktree ... for bisect", exit 1, and one that a rebase stopped at a conflict with `--update-refs` is still to move, which the rebase's `update-refs` file names; both worktrees show as `detached` in `git worktree list --porcelain` |
| The git-cat-file and gitsubmodules manuals that come with git 2.56, read 2026-11-27 | `--filters` converts with "the filters configured in the current working tree"; an old-form submodule is "a working directory with an embedded .git directory" |
| The help of Windows 11's `mountvol` and `fsutil reparsepoint`, read 2026-11-25 | `mountvol <folder> /L` lists the volume mounted on a folder; `fsutil reparsepoint query` queries a reparse point. Whether either tells a mounted folder from a junction is what S4 finds |
| git's source at the tag `v2.56.0`, `unable_to_lock_message` in `lockfile.c` | The message for a lock file that exists: another git process may be running, or the lock file may be stale |
| The prototype, 0.3.0 at `3a7a44b`: `agents/test-author.md` and the tests-first stage of `skills/start/SKILL.md`, read 2026-11-25 | The test-author agent's tools and limits; when tests come first; the interface, the failing tests, the lock by hash, and the reviewer's check of a changed locked test |
| git's source at the tag `v2.56.0`: `check_updates` in `unpack-trees.c`, `cmd_read_tree` in `builtin/read-tree.c`, `remove_dir_recurse` in `dir.c`, `ACTION_ABORT` in `builtin/rebase.c` | `git read-tree -u` writes files one at a time and, when one fails, exits without writing the index, and it ignores a failed deletion; git's recursive removal descends into every folder, a mounted one too; `git rebase --abort` resets the working tree hard |
| Runs of git 2.56 in a scratch repository, 2026-11-24: locks, reflogs, and rebases | A locked worktree refuses `git worktree move`, and `git worktree list --porcelain` shows the lock's reason; `git reflog exists` tells whether a branch has a reflog; a rebase onto a base that already holds the same change drops the task's commit, and the tip ends at the base |
| https://code.claude.com/docs/en/permission-modes | `dontAsk` denies anything that would ask; the `--permission-mode` flag comes before `permissions.defaultMode` in the order that sets a new session's mode; `auto` is a terminal session's built-in default; after repeated blocks by its classifier, auto mode pauses and Claude Code goes back to prompting; the status bar shows the active mode, such as `auto mode on` |
| https://code.claude.com/docs/en/worktrees | `--worktree` location and branch, `worktree.baseRef`, `.worktreeinclude`, which sessions the isolation checks cover, what the four checks block, that none of them tracks which files a shell command writes, and that a PowerShell command gets only the working-directory check, a lasting permission answer saved in the main checkout on macOS and Linux |
| https://code.claude.com/docs/en/sub-agents | Tools removed from every subagent, `AskUserQuestion` among them; background subagents raise their permission prompts in the main session |
| https://code.claude.com/docs/en/errors | `CLAUDE_CODE_CHILD_SESSION` and transcript saving; `Workspace not trusted` |
| https://code.claude.com/docs/en/cross-session-messaging | Messages between local sessions, not used by this design |
| `claude --help`, Claude Code 2.1.331 | `--bg`, `-w`, `--tmux`, `-n`, the choices of `--permission-mode`, and the `agents`, `attach`, `logs`, `stop`, `rm`, `respawn` commands |
| Phase 0, run on 2026-11-30 with Claude Code 2.1.332, git 2.56, and Codex CLI 0.171.0 on Windows 11, in a scratch repository with background sessions in `auto` mode | What section 7 records for the six spikes: a background session started from a session's Bash tool, its saved transcript, its listing, and its trust through the main folder; a question and a permission prompt in the listing and their answers; a commit and the merge's two operations with nobody attached; `git worktree move` refused while a session, a shell, or an open file holds the folder; what `claude stop` and `claude rm` leave running; what a forced removal that fails leaves; how `mountvol` and `fsutil reparsepoint query` answer for an ordinary folder and for a junction; a review in a task folder, with and without a made-up `review_model` in the task folder's own `.codex/config.toml`; two reviews at the same time |
| Runs of git 2.56 in scratch repositories, 2026-11-24 | `git worktree remove` without `--force` deletes an ignored file that is the only copy, and a tracked file's edit hidden by `assume-unchanged`, and exits 0; a rebase replaces an ignored file at a path the base has started to track, and exits 0; `git update-ref -d` with an expected value refuses at another tip and deletes at that one |
| https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-setcurrentdirectory | A process's current directory cannot be deleted while the process runs |
| The prototype, 0.3.0 at `3a7a44b`: `skills/start/SKILL.md`, `worktree.sh`, `tests/worktree.test.sh`, `README.md`, `.github/workflows/tests.yml` | The git steps and their guards, `require_main`, which refuses in a linked worktree, the task flow with `--from`, the install command, and the baseline checks, the report template, and the workflow's pin of macOS's bash 3.2 with the reason its comment gives |
| This repository at `2a99609`: `log-dir.sh`, `SKILL.md` of the loop, `docs/GUIDE.md` sections 9 and 10, `AGENTS.md`, `tests/run-all.sh`, `.github/workflows/tests.yml`, `skills/setup/templates/claude-rules.md`, `skills/codex-loop/task-hash.sh`, `tests/loop_stats.py` | How the loop names its log folder and runs, and what its skill records about a compaction; that `task-hash.sh` leaves blank lines and spaces at line ends out of its hash, and that the statistics tool reads only the files at the top of a log folder; the sentence on CI that setup installs in the user's rules; the current advice for parallel work; the invariants; that `run-all.sh` runs every `*.test.sh` file, and that the workflow sets no bash for macOS and prints the version it ran |
| https://code.claude.com/docs/en/agent-teams | Agent teams are experimental; "Start with 3-5 teammates" |
| https://learn.chatgpt.com/docs/config-file/config-reference | `projects.<path>.trust_level` covers "a project or worktree"; untrusted projects skip project-scoped `.codex/` layers |
| Codex source at the tag `rust-v0.171.0`, `codex-rs/git-utils/src/trust.rs` | A worktree resolves to its main repository for trust, only while the repository's record of the worktree names the folder it is in |
| https://learn.chatgpt.com/docs/pricing | Local messages and cloud chats share one allowance; local reviews count toward the general limits; what a message uses depends on the model and the task's size and complexity, and the message counts are estimates |
| https://git-scm.com/docs/git-read-tree | Two-tree merge: a change the user staged to the new version, edited again or not, keeps its index entry (cases 18 and 19) |
| Codex issues #33741, #42447, #43402, #54010, #54017, #63631 | Reported trouble with concurrent Codex runs |
| Repositories and documentation of claude-squad, ccmanager, Conductor, Crystal and its successor Nimbalyst, Vibe Kanban, uzi, worktrunk, git-worktree-runner, agent-deck, Sculptor, Superset, cmux, the Codex app, the Copilot cloud agent, and Cursor | The survey of section 2: how tools create tasks, show their state, take answers, merge, and clean up; their pain points |

Two statements rested on readings of Codex's source by an assistant, not on a run or
on documentation: that a trusted worktree reads its own `.codex/config.toml`, and
which folders the Windows sandbox lets the reviewer read. S3 settled the first for
Codex 0.171.0: its run failed on the made-up model name (section 7). Of the second it
showed one thing, for the sandbox mode and the layout of folders it ran with: that a
reviewer in a task folder could read the main repository's git data. Which other
folders the reviewer can read, in that mode or another, stays unverified.
