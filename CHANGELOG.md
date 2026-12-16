# Changelog

Changes to the codex-review-loop plugin, newest first. Claude Code updates an
installed copy only when the version in `plugins/codex-review-loop/.claude-plugin/plugin.json`
changes; see the README's Update section. Documentation changes that need no update
are listed at the end.

## 0.9.0 — 2026-12-16

The review prompt can hold your own engineering standards and asks the reviewer to
report a departure from them as P3.

- When `~/.claude/engineering-standards.md` exists, the loop reads it once, before
  round 1, and puts the whole of it in a new `<standards>` section of the review
  prompt, the same text in every round and rebuttal of the run. Without the file, or
  with one that holds only whitespace, the section says `none`. The file is sent to
  OpenAI with each review, as the task file is.
- The prompt tells the reviewer to apply the standards only to code the change adds or
  edits, and only where the repository's instruction files and the task do not say
  otherwise; an audit of files that hold no change is not checked against them. A
  departure is P3, its title starting with `(standards)`, and never P0 to P2 on its
  own; when the same code is also a defect under security, correctness, tests, or
  contracts, that defect is reported under its own item at its own severity.
  A departure that the task records as a decision, with a reason that holds, is not a
  finding.
- Claude labels a `(standards)` finding P3 at most, so it waits for your decision and
  is not fixed unasked. When Claude rejects one, the agent of the second look receives
  the standards with it, and your request, criteria, and decisions, since the standards
  give way to them. The agent cannot read which code the change adds or edits, so where
  such a finding turns on that alone it answers that it cannot tell.
- A review of a case of the evaluation corpus fills the section with `none` and reads
  no standards file.
- The finding's tag in the run summary and in `tests/loop_stats.py` stays `none`.
- Whether the reviewer keeps such findings at P3 has not been tried in a review yet.

Update if you keep engineering standards for Claude and want the reviewer to check the
code against them. Without the file the prompt holds one more section, which says
`none`.

## 0.8.1 — 2026-12-01

A fix for macOS: the check that 0.8.0 added did not run under the bash that macOS comes
with.

- `codex-config-changes.sh` exited 2 and printed nothing under bash 3.2. Observed on
  2026-12-01 in this repository's workflow, whose macOS job ran the tests under bash
  3.2.57: every case of the script's test that expects an answer failed that way, while
  the same commit passed on Linux. The loop of 0.8.0 stops when that script exits
  non-zero, so on such a system it would stop before every review; that was not tried on
  a Mac.
- The script built its list inside one long command substitution, which also held its
  comments. That part is now a function, and the command substitution only calls it.
  What the script prints is unchanged.
- The check of this fix is the workflow's macOS job, which runs the script's test under
  that bash.

Update if you run the loop on macOS with the system's bash. On other systems nothing
changes.

## 0.8.0 — 2026-11-30

The loop no longer reviews a change under Codex configuration that the change itself
brings. An experiment for the parallel-tasks plan found the defect.

- Codex loads the `.codex` folders of a repository it trusts: OpenAI's configuration
  reference says that an untrusted project skips the "project-scoped .codex/ layers,
  including project-local config, hooks, and rules" (read 2026-11-24). So a change that
  added or edited a file there could decide how its own review ran. Observed on
  2026-11-30 with Codex CLI 0.171.0: an untracked `.codex/config.toml` in a trusted
  repository set `review_model` to a name that does not exist, and the review failed
  with an error that named it, so Codex had read the file. Until now the loop only
  told the reviewer that the change edits such a file.
- The new script `codex-config-changes.sh` lists what a change does to the `.codex`
  folders of the repository, as far as git shows it, compared with `HEAD`, or with the
  merge base in branch mode: a file under one that it adds, edits, or deletes, in the
  working tree, in the index, or not tracked yet; and an entry named `.codex` that is
  itself a link or another repository. It writes a path as git writes it: unless the
  user's `core.quotePath` says otherwise, in quotes and with a byte outside ASCII as a
  number, so that two names stay apart in the loop's messages and records. When it
  cannot make the comparison, as when git warns that it could not read a folder, it
  lists nothing and exits non-zero, and the loop stops.
- The loop runs it before the first Codex command of a run, and in every round after
  the round's first fingerprint and again right before the review starts, a rebuttal's
  too. When it lists a path, the loop starts no Codex command: it stops, names the
  paths, and says what to do.
- New option `--allow-codex-config`: one review runs although the change touches such
  a path. Claude never passes it by itself. The loop writes the paths to
  `<run>-round<N>-codex-config.txt` in the log folder before the review starts, and
  the triage file and the final report say that the user allowed the review, also when
  it failed.
- `codex login status` loads the same configuration, so the loop runs the check before
  it. When that command prints `Error loading configuration`, the loop now tells the
  user the reason Codex gives and stops, where it sent the user to `codex login`
  before. It does not repeat a line of a file that Codex quotes in that message, which
  can hold a token.
- What the check does not do. It lists a `.codex` folder anywhere in the repository,
  whether or not Codex trusts the repository, in any case of its letters where git
  records that the file system ignores case, and does not work out which of them Codex
  would load. It does not see what git does not show as part of a change: a file that
  git ignores, and an edit that the assume-unchanged or the skip-worktree flag, or a
  clean filter, hides from git's diffs. Codex reads the folder from disk, so it may
  load such content all the same, which was not tried; git delivers none of these
  with a branch: each is made on the user's own computer, by the user or by something
  that runs there, such as the repository's checks. It follows no
  link out of a `.codex` folder, and it does not look inside a submodule. A file saved
  between the last check and the start of Codex is not kept out: when the difference
  is still there at the end of the round, the two fingerprints differ and the loop
  discards that review.
- `tests/codex-config-changes.test.sh` tests the script: new, modified, staged,
  deleted, and untracked files; a staged edit behind an unchanged file; an entry named
  `.codex` that is another repository, and one that is a link, also under a folder
  whose name git prints in quotes; a folder below the root; a folder in other capitals,
  under both records of `core.ignorecase`; a caller that turned git's pathspec magic
  off, one that turned git's tracing on, and one whose setting makes git warn about
  something else; an entry of another repository, named `.codex` or below a `.codex`
  folder, that changes while git is told to pass over submodules; names that differ
  only in a tab and a line break; a name with a byte outside ASCII, as git escapes it
  and as it is; the limits, an ignored file and an edit hidden by a flag, which are not
  listed; a file that a sparse checkout left out; branch mode; and the cases in which
  it must exit non-zero, a folder that git may not list among them. Its fixtures clear
  the git variables of a caller's environment and name their own empty ignore file, and
  its last case runs the file with a caller's index and a caller's ignore rules.

Update to get the check. In a repository whose change touches a `.codex` folder, the
loop now stops where it ran before.

## 0.7.0 — 2026-11-23

A second look at each finding Claude overrides, and a rebuttal from Codex before a
finding it labeled P0 or P1 is rejected: item C2 of the improvement plan.

- Before Claude records an override, a rejection or a P0-P2 finding labeled P3 that is
  neither outside the task nor disputed twice, the new agent `finding-checker` checks
  the finding in a fresh context. Claude decides every finding of a round before it
  writes anything in the repository, and the fingerprint must show the files the review
  saw, so that the agent judges that code. The agent comes with the plugin, has only
  `Read`, `Grep`, and `Glob`, and starts without your `CLAUDE.md` files, which Claude
  Code would otherwise load into it (observed on 2026-11-23); managed policy files that
  an organization sets still load. That takes Claude Code 2.1.271 or later, and a
  folder's own `CLAUDE.md` or rules still reach the agent when it works there: the agent
  says whether any of these reached it, and when one did, its second look counts as not
  run. It gets the finding as Codex wrote it, with its path and lines but without its
  label, the scope of the review, the severity scale, the committed version of each
  instruction file the change edits, and for a requirement finding your request,
  criteria, and decisions; never Claude's decision or evidence, and it neither opens nor
  searches `docs/reviews/decisions.md`; a second look that a line of it reached does not
  count. It answers whether the finding holds and how severe it is, and names the code
  it read; an answer without these counts as one that could not tell. When it disagrees,
  Claude traces its evidence and decides again, and a valid finding is fixed; if Claude
  still holds its override, the finding is `escalated`: not fixed, not recorded as
  rejected, and left to you, and the loop stops after that round.
- A finding Codex labeled P0 or P1 that is still rejected after its second look goes
  back to Codex once before its row in `docs/reviews/decisions.md` is written: at most
  one more `codex exec review` per round, under every rule of a round, with the review
  prompt, the round's base, focus, and instruction files, and a scope that holds the
  findings and Claude's evidence, and it checks the version of the code a finding is
  about, staged or on disk. A finding Codex withdraws is recorded as rejected; one it
  maintains is decided again or escalated. A rebuttal that fails, that finds the files
  changed since the review, whose facts come from another log, or whose review is
  missing or blank stops the loop as a failed review, and its findings are escalated. A
  rebuttal does not count toward `--rounds`, and `--report-only` runs none. In paths
  mode and in an audit, it keeps the rule that existing defects are in scope. In branch
  mode, a round resolves its merge base once, and its prompt, its second looks, and its
  rebuttal all compare with that commit. Observed once on 2026-11-23, in a scratch
  repository of synthetic code: Codex withdrew the finding whose rejection was right and
  maintained the one whose evidence was false, and reported nothing else.
- `escalated` is a seventh decision word, and it makes the verdict `open findings`.
  The triage file has an `## Overrides` table and, after a rebuttal, the rebuttal's
  judge record. Each finding in the run summary has `second_look` and `rebuttal`, and
  a round whose rebuttal failed keeps its findings there. The final report lists
  escalated findings first, then every other row of the overrides tables, also one
  whose decision the second look or the rebuttal changed.
- A skill installed by hand, outside the plugin, has no agent: the loop records each
  override as before and reports that its second look did not run.
- `tests/loop_stats.py` accepts the new word and keys, counts how second looks and
  rebuttals ended, and names a summary whose verdict contradicts an escalated finding
  or a failed rebuttal, that has either before its last round, whose failed rebuttal
  leaves a finding withdrawn, maintained, or not escalated, whose decision on a finding
  contradicts its second look or its rebuttal, or that gives a finding one of the two
  keys without the other; summaries of earlier versions, which hold neither, still
  read. A new test, `tests/finding-checker.test.sh`, fails when the agent can gain a
  tool or its `CLAUDE.md` files, also through front matter that YAML cannot read, or
  when the skill's call names another agent, and `tests/rebuttal-facts.test.sh`
  covers how the facts of a rebuttal are read.
- The skill tells Claude to read it again in full when the copy in its context ends
  early, as after a compaction, which can keep only its start (observed on
  2026-11-23): the rules for findings, overrides, and the final report come late in it.
- The READMEs, the guide, the cheat sheet, and the manual install pages describe the
  agent and the rebuttal, and what a rebuttal sends to OpenAI.

## 0.6.3 — 2026-11-23

Wording only; nothing the loop runs changed.

- The skill, the header of `tool-flags.sh`, and the plugin's README said that a review
  has its sandboxed shell and web search and nothing else, or that the loop checks that
  no other tool is on. Codex also gives the reviewer its own tools, and three of them
  list and read the resources of MCP servers. Codex registers those three whenever an
  MCP server is on, and always with a model that runs its tools in code mode only, and
  offers them unless a setting hides them. No setting that the loop can use removes
  them: checked on 2026-11-23 against the source of Codex 0.171.0, its pull request
  50546, and its configuration reference. The three files now say so, and that without
  `--allow-tools` a call of one of those tools that Codex's log records stops the
  review, as the loop already did. The skill's guardrail also says that web search is
  the one connector the loop asks Codex for, except with `--web off`, as the
  repository's rules do, and the skill and the README say what the check before a
  review looks at, and what it does not.

## 0.6.2 — 2026-11-20

One fix to the fingerprint. A review of the released script found the defect; each form
of it was reproduced before it was fixed, and each has a regression test.

- The fingerprint missed a change of a tracked file that git does not report. Tracked
  files reached it only through git's status and diffs, which compare what git would
  store. With `core.autocrlf=true`, a file that was modified already could be rewritten
  with other line endings; with a clean filter, text that the filter drops could change
  without a change of size; and a file marked with `git update-index --assume-unchanged`
  could be edited, or a link marked that way pointed elsewhere. In each case all four
  hashes stayed the same. `fingerprint.sh` now also records every tracked file by its
  bytes on disk, and every tracked link by where it points.

The fingerprint now reads every tracked file, where it read only the untracked ones
before, so it takes longer on a large tree. A tracked file that cannot be read stops
the fingerprint, as an untracked one already did. A fingerprint taken with 0.6.2 differs
from one taken with 0.6.1 for the same tree. That matters only inside one review round,
where both fingerprints come from the same version.

## 0.6.1 — 2026-11-18

Six fixes to two scripts of the loop. A review of the released scripts found the
defects; each was reproduced before it was fixed, and each has a regression test.

- The fingerprint missed a change that git's settings hide. An untracked file was
  hashed the way git would store it, so with `core.autocrlf=true` a change from LF to
  CRLF left the fingerprint the same. `fingerprint.sh` now hashes the bytes on disk.
- The fingerprint did not hold the commit. A clean tree at another commit printed the
  same four hashes. The commit is now part of the first hash; a repository without a
  commit still gets four.
- The fingerprint did not look into a submodule. Git says that a submodule is changed,
  not what changed in it, so a submodule that was dirty already could be edited again
  unseen. A submodule that is checked out is now recorded by its own four hashes.
- The fingerprint could not be taken, and the loop stopped, when the tree held an
  untracked folder that is a git repository of its own. Such a folder is now recorded by
  its own four hashes, and a change inside it is seen.
- The fingerprint could not be taken when an untracked folder held a folder that git
  ignores and that cannot be read. Ignored folders are no longer entered in the search
  for links; nothing in them counted before either.
- The loop reported a changed request when it had not changed. `task-hash.sh` took any
  heading that begins like one of the task template's five headings for that heading,
  so an edit under `## Request/response examples` in the handoff changed the hash. A
  heading now counts only when it is the name alone, with nothing after it but words in
  parentheses, as in `## Request (verbatim)`, or a colon.
- The README in the plugin folder now says, as the main README does, that Claude Code
  itself sends your prompts and the model's outputs to the model provider you run it
  with.

A fingerprint taken with 0.6.1 differs from one taken with 0.6.0 for the same tree,
because the commit is now part of it. That matters only inside one review round, where
both fingerprints come from the same version.

## 0.6.0 — 2026-11-16

- The loop writes a summary of each run, `<run>-summary.json`, to the log folder at the
  final report: the mode and options, the verdict, the checklist, and for each round its
  duration, its fingerprint, whether it gave a usable review, what the reviewer ran, and
  each finding's tag, labels, and decision. The shape is fixed by the new
  `summary-template.json`, and the summary holds no text of a finding.
- The loop notices when the request or the acceptance criteria change during a run. The
  new `task-hash.sh` prints a hash of those two sections of the task file; the loop
  takes it before every round and before the final report, and tells you when it
  changes.
- The command that runs Codex prints the time before and after, so a round's duration
  is recorded.
- New in the repository, not in the plugin: `tests/loop_stats.py` prints figures about
  your own review runs from one or more log folders. It reads the new summaries, and
  older runs from their review files, logs, and triage notes. It needs Python 3.8 or
  newer, writes no file, and its output is private: see the guide, section 12.

## 0.5.0 — 2026-11-13

Run `/codex-review-loop:setup` after updating: the block of rules it installs for
Claude changed, and setup shows the change before it writes anything.

- A decision in the task file no longer shields a defect. The review prompt said that
  decisions "are intentional" and must not be flagged. It now says that a decision
  explains intent, and tells the reviewer to report one that contradicts the request,
  a criterion, or a repository rule, or that creates a security, data-loss, or
  correctness defect.
- Decisions are marked as yours, with the date and your words quoted, or as the
  implementer's, in the task template and in the rules setup installs.
- A change can no longer quietly rewrite the rules it is judged by. Before each round
  the new `instruction-changes.sh` lists the instruction files the change edits:
  `AGENTS.md`, `AGENTS.override.md`, and `CLAUDE.md` in any folder, anything under a
  `.codex` folder, and `docs/reviews/decisions.md`. The loop names them to you, and
  the prompt tells the reviewer to apply their committed versions, to review the
  edits, and to check each new row of `decisions.md` once against the code.
- The prompt says that its severity scale replaces the one built into Codex, and that
  P0 covers an exploitable flaw or data loss even when a specific input is needed. An
  unmet criterion is at least P1 and no longer "P1 by default".
- When you review chosen files or folders, the reviewer is told that defects already
  in them are in scope, changed recently or not.
- What testing showed, in seeded reviews of a made-up repository, one run per case:
  the reviewer reported a defect that a decision excused, one that an edited
  `AGENTS.md` allowed, one that a false row in `decisions.md` covered, and an existing
  defect in an unchanged file. It did not use P0: a defect that deleted stored data was
  rated P1 every time it was tried. Claude sets the final label from the scale.

## 0.4.0 — 2026-11-13

- The final report starts with one of five verdicts: `verified`, `clean with
  unverified items`, `fixes not re-reviewed`, `open findings`, or `review failed`.
  Before, a run in which Codex could not check a criterion, and a run whose last
  fixes no review had seen, both ended as "clean".
- The requirement checklist names who verified each criterion: the reviewer, the
  implementer, or nobody.
- The report lists "Implementer overrides" first: every finding Claude rejected, and
  every finding Codex rated P0 to P2 that Claude rated P3.
- Each round's triage note has a fixed shape, given by the new `triage-template.md`:
  one table with Codex's label, Claude's label, a decision word, the evidence, and the
  proof; the checklist; and a judge record with the plugin version, a hash of the
  prompt, the commit, the fingerprint, the web search mode, and what the reviewer ran.
- The loop stops when another repository with the same folder name already uses the
  log folder. The new `log-dir.sh` records the repository's path in
  `repository-root.txt` there. Before, the two shared one task file and one set of
  logs without notice.
- `round-facts.sh` also prints a hash of the round's prompt and the current commit.
- Corrections: the guide says that Codex stores older session records compressed; the
  README no longer says that a reviewer from another vendor "does not share the
  author's blind spots"; and the check that looks for new file names in the log is
  called a mention check and says what a name that appears proves.

## 0.3.0 — 2026-11-13

- A review no longer has the connectors, plugins, and MCP servers of your Codex
  installation. Codex's read-only sandbox limits the commands the reviewer runs. It
  does not cover those tools, and before this version a review could call any of
  them. The loop now turns them off on every review, and asks Codex before each round
  whether anything is still on; if so, the review does not start. `--allow-tools`
  lets one review use them.
- Web search stays on, and `--web off` removes it for one review. `--web live` asks
  Codex for live search; in testing it fetched the same pages as the default mode,
  `cached`.
- After each review the loop shows what the reviewer used: the Codex CLI version, the
  sandbox mode, how many shell commands ran, the web searches, and any other tool
  call.
- The loop stops a review as failed when no sandboxed shell command ran, or when a
  tool that should be off was called. Before, a review that Codex produced without its
  sandboxed shell looked like any other.
- The second fingerprint of the working tree is taken by the same command that runs
  Codex, so nothing can change the tree in between.
- `setup` no longer writes `web_search = "live"` to `~/.codex/config.toml`. That line
  set web search for all your Codex sessions, not only reviews. Run
  `/codex-review-loop:setup` after updating: it shows the line and offers to remove
  it. Setup also says now that `model_reasoning_effort` applies to every Codex
  session.
- The READMEs and the guide say what can leave your computer: the task file, whatever
  the reviewer reads, which is not limited to the change, and its web searches.
- Three scripts join `fingerprint.sh`, each with tests: `mcp-off-flags.sh` prints
  the flag that turns your configured MCP servers off, `tool-flags.sh` builds the
  flags that limit the reviewer's tools and checks them against Codex, and
  `round-facts.sh` reads what the reviewer ran from Codex's log.

## 0.2.4 — 2026-10-21

- The fingerprint records untracked links by where they point and never follows
  them. Before, it read the files behind a link: a link to a folder, or a broken
  link, made the fingerprint fail on macOS and Linux, and on Windows git lists a
  junction's contents as if it were a folder. A link moved to another folder with
  identical contents went unnoticed.
- The check also covers these cases:
  - links to empty folders;
  - links inside new untracked folders;
  - a junction that replaces a tracked folder;
  - file and link names with spaces, which can no longer make two different trees
    look the same.
- Links inside ignored folders stay uncovered, like every ignored file. A `!` rule
  that un-ignores a path is honored. What lies behind a link is never part of the
  check.
- An untracked file's executable bit is now part of the fingerprint, because git
  commits it.

## 0.2.3 — 2026-10-21

- The before/after fingerprint now sees every content change, whatever your git
  config says. Before, it hashed plain `git diff` output, which follows external diff
  tools (`diff.external`) and textconv drivers. A tool that prints nothing could hide
  an edit to a file that was already modified, so a reviewer's write could go
  unnoticed. The diffs now use `--no-ext-diff --no-textconv --binary --full-index`.

## 0.2.2 — 2026-10-07

- No shell grant ends in a wildcard any more. The review command pre-approves only
  fixed commands such as `git diff` and the fingerprint script; the Codex run,
  `git diff` with a base, and the setup backups now follow your permission
  settings, which offer "don't ask again" per command. Anthropic's directory
  held 0.2.1 for "broad shell access in allowed-tools".

## 0.2.1 — 2026-10-06

- A Privacy section in the plugin README and the repository README: the authors
  collect nothing, the only data leaving the machine is what the Codex CLI sends
  to OpenAI under the user's own account, and where to report concerns.

## 0.2.0 — 2026-10-06

- Fixes to your code now follow your normal permission settings instead of being
  pre-approved by the review command. The command pre-approves only the exact
  git, Codex, and helper commands it runs, and file writes only under
  `~/.claude/codex-reviews/` and to `docs/reviews/decisions.md`. Setup pre-approves
  only its checks, the log folder, and the backup copies of the files it edits.
  Anthropic's directory validator asked for both narrowings.
- A plugin icon at `.claude-plugin/icon.png`.

## 0.1.6 — 2026-10-06

- Prepared for Anthropic's plugin directory: `plugin.json` gains `homepage`,
  `repository`, and an author `url`, and the plugin folder gains its own `README.md`,
  which the directory shows as the listing and which describes what the plugin
  runs, sends, and writes.

## 0.1.5 — 2026-10-05

- The review command works when copied by hand into `~/.claude/skills`, outside the
  plugin system: when it needs to create `docs/reviews/decisions.md` and the setup
  template is out of reach, it writes the heading and table header itself.

## 0.1.4 — 2026-10-05

- `--report-only` now truly changes nothing in the repository: a rejected finding
  is recorded in the round log instead of `docs/reviews/decisions.md`.
- A review without a task file — an audit, a missing `task.md`, or your "no
  requirement" answer — no longer updates or archives `task.md`, which is absent or
  belongs to another task.
- Rerunning `setup` with a different model or effort choice now shows and applies
  the change; before, the comparison rule silently kept the old values.
- The documented model fallback is correct: without `review_model`, a review runs
  on the session model (`model` in the config, else the account default), per
  OpenAI's configuration reference.
- The plugin's author reads "The codex-review-loop authors", matching the license.

## 0.1.3 — 2026-10-05

- `setup` no longer reports the `config.toml` review defaults as changed just
  because they hold your own model, effort, and web search values. It compares
  only the markers and comments of that block, so a rerun says "up to date"
  instead of asking "Update / Keep mine" every time. Updating that block keeps
  your values.

## 0.1.2 — 2026-10-05

- The review's before/after check of the working tree now also covers the contents
  of untracked files, so an edit to new code under review is caught.
- That check moved into `skills/codex-loop/fingerprint.sh`. It works from the
  repository root whatever folder Claude Code was started in, and a failing step
  stops the loop instead of printing a fingerprint. The first version of the
  untracked-file check hashed nothing when Claude Code was started in a subfolder.
- The review command no longer pre-approves `cp` and `cat`; it archives the task
  file with Claude's own file tools.
- A missing `docs/reviews/decisions.md` is created from the setup command's
  template.

Copies installed between 2026-10-03 and 2026-10-05 reported 0.1.1 but already had
the untracked-file check in its first, flawed form, plus the `cp`/`cat` and
template changes. Update to get the fixed check.

## 0.1.1 — 2026-10-02

- MIT license, in the repository and in the plugin folder.

## 0.1.0 — 2026-10-02

- First release: the `codex-loop` review command, the `setup` command with
  `machine`, `repo`, and `check` modes, the README, the guide, and the cheat sheet.

## Documentation only (no update needed)

- 2026-11-25 to 2026-11-30: `docs/PARALLEL_TASKS_PLAN.md`, read once more for gaps.
  It now says how a task goes on after it was stopped or lost its session, with a
  `task resume` command; names the states of a task and the command that leaves
  each; gives the loop's check of copied files a script of its own; lists its test
  cases one by one;
  labels the steps of a merge and of a purge so that a reference names one step; and
  makes the pin of macOS's bash 3.2 in the workflow a part of phase 1. Reviews of
  that revision then changed more: a merge, its way back, a rebase, a switch to
  `dev`, and a purge now also protect bytes that git does not store and what git
  keeps for one worktree alone; a pause has an id and holds a task only until its
  command is done; a rule that leaves merging to CI ends a task as a kept branch, and
  the sentence on CI that setup installs is planned to change; the experiments of
  phase 0 are written in commands that exist before any code; the manual checklist
  is a numbered list; no task command aborts a rebase, also not at the first
  conflict; and a new section, 4.10, says what the guards are for and what each step
  assumes. A last pass put each rule in one place: a table at the start of section 4
  says where, other passages name that place, and risk rows that said the same are
  one row. The experiments of phase 0 then ran, and the plan carries what they showed:
  a task session ends its own background commands, because deleting a session did not
  end them; the board no longer takes the listing's `done` for the end of a turn; and
  section 7 has a table of what each experiment showed.
- 2026-11-25: `docs/PARALLEL_TASKS_PLAN.md` plans a feature that is not built: several
  tasks in one repository at the same time, each in its own worktree folder and
  branch, each reviewed by the loop and merged into the branch checked out in the
  main folder, usually `dev`: on its own when the task ends clean, otherwise after
  the user's OK. It records the maintainer's decisions and the experiments to run
  before any code. `docs/TODO.md` lists it.
- 2026-11-24: `docs/TODO.md` lists two small follow-ups of 0.7.0 under "Smaller
  points": what both READMEs say about a Claude Code older than 2.1.271, and two cases
  of `tests/round-facts.test.sh` that expect hashes written out for SHA-1.
- 2026-11-23: `docs/GUIDE.md` names, under "Known limits", the three tools of Codex's
  own that reach MCP servers, which no setting the loop can use turns off, and says what
  to do when a review stopped for one; its troubleshooting table points there.
  `docs/TODO.md` records why no setting the loop can use removes them, and what is
  still open about them.
- 2026-11-23: `docs/TODO.md` lists the open work on this repository in the order
  recommended: the items of the improvement plan that are not started, the experiments
  still to run, and what a clone does not carry to another computer.
- 2026-11-20: two corrections to `tests/eval_review.py`, which runs a review on a case
  of the evaluation corpus, with no change to the plugin. On Windows it now builds the
  fixture below the long name of the folder for temporary files. The system can hand
  that folder over with a short name in its path, and Codex's sandbox was seen to deny a
  reviewer's commands that named the fixture so. And a review in which commands ran and
  not one of them ended with exit code 0 is now marked as not usable: it was counted as
  a review, although the reviewer may have read nothing. Reviews that a results folder
  holds already are not marked again.
- 2026-11-20: two corrections to the evaluation corpus, with no change to the plugin.
  The labels of the eleven cases whose fixture holds a fingerprint check older than 0.6.2
  now name, as a known defect, the one that 0.6.2 corrected: the seven cases made from
  the fingerprint script of 0.6.1, and the four cases from older commits. A finding on it
  is right and is counted apart. And in the task file that the cases `w-handoff` and
  `w-handoff-control` share, the first criterion is now worded for a note that is
  acceptable. It named no exception, while a decision of the implementer made one, so
  the control held a criterion that its code did not meet. No fixture made from a commit
  changes. A case or a label that changed counts as not agreed with until a person
  agrees with it again.
- 2026-11-18: the workflow stops a job after 30 minutes, where it was 20. With the derived
  cases of the evaluation corpus made from 0.6.1, their proofs take longer on Windows,
  and the job there was stopped at the limit just as it printed that every test had
  passed. Linux and macOS take a few minutes.
- 2026-11-18: the evaluation corpus is brought up to 0.6.1, with no change to the plugin.
  The thirteen cases that are derived from a release are now made from the plugin folder
  of 0.6.1, so that their controls no longer hold the defects that release corrected. In
  three of them the defect is put back into the script as 0.6.1 has it, and the labels
  name the lines of the new fixtures. The four cases from older commits keep their
  fixtures; their labels now name, as known defects, those of the corrected defects that
  the old scripts hold. A case or a label that changed counts as not agreed with until a
  person agrees with it again.
- 2026-11-18: one test corrected after the workflow ran on 0.6.1, with no change to the
  plugin. Two new cases of `tests/fingerprint.test.sh` put a link in the place of a
  submodule and expected a fingerprint; they passed on Windows and failed on Linux and
  macOS. Git stops on a symbolic link in the place of a submodule, so there is no status
  to hash and `fingerprint.sh` exits non-zero, as it did in 0.6.0. The two cases now run
  only where git gives a status for such a tree, which is Windows with a junction.
  Elsewhere one case checks that the script exits non-zero and prints no hash.
- 2026-11-17: a runner for reviews of the evaluation corpus, with no change to the
  plugin. `tests/eval_review.py run <case>` runs one Codex review on a case as the review
  loop runs one: the plugin's prompt, the flags of `tool-flags.sh`, the read-only
  sandbox, and the fingerprint before and after. It runs without web search, because
  this repository is public and Codex's log does not say what a search fetched. It
  refuses a case whose label nobody agreed with, marks a review that cannot be trusted
  as not usable, and keeps what a review leaves outside the repository. `judge` lists
  the findings of a review beside the label for a person to state what each is, and
  `report` prints figures from the reviews that are judged, each with the size of its
  sample. Each call of `run` spends one review of your Codex allowance; the tests use a
  stand-in for Codex and spend none. The 25 labels of the corpus are recorded as agreed
  with.
- 2026-11-17: an evaluation corpus in `tests/eval/`, with no change to the plugin. It
  holds 25 cases that a review can be run on: a defect case and the same case without
  the defect, from this repository's own history, from one past fix put back into a
  released file, and from a made-up project. A label beside each case says what is
  wrong, and most labels are proved by a test. `tests/eval_corpus.py` builds a case
  outside the repository, checks the labels, and records which labels a person agreed
  with. Nothing in it starts a review, and no result of a review is kept here.
- 2026-11-16: two tests corrected after the first run of the workflow, with no change
  to the plugin. On macOS the run did not get past `tests/fingerprint.test.sh` and was
  cancelled at its time limit: the last case of that test starts the test once more and
  relied on `mktemp` reading `TMPDIR`. The case now makes `mktemp` fail itself, and a
  run started that way can no longer start another. On Linux a case of
  `tests/test_loop_stats.py` expected every Python to refuse a deeply nested file; it
  now passes whether the interpreter refuses the file or reads it.
- 2026-11-16: the README's privacy section said that only the Codex CLI sends data
  from your computer. It now also names what Claude Code itself sends to the model
  provider you run it with, the review included. The README in the plugin folder
  still has the old sentence and follows with the next release.
- 2026-11-16: tests and checks of this repository, with no change to the plugin. A
  workflow, `.github/workflows/tests.yml`, runs the tests on Linux, macOS, and Windows
  for a push to `main` and for a pull request. The new `tests/run-all.sh` runs every
  test file and prints the cases that passed, failed, and were skipped in each. The new
  `tests/published-files.sh` looks for a home-folder path or an e-mail address in the
  files git would publish. `tests/fingerprint.test.sh` now reports a case it cannot run
  as skipped, not as passed.
- 2026-11-12: `docs/IMPROVEMENT_PLAN.md` consolidates two earlier reports, which are
  not kept in this repository, with further research into current practice and the
  behavior of both tools, and sets out a prioritized improvement plan with the
  maintainer's decisions.
- 2026-10-05: `docs/manual-install/` explains how to review the plugin and install
  it without trusting GitHub: from your own clone, by copying the plugin folder, or
  by hand. Linked from the README.
- 2026-10-05: the repository is public — the README and guide now say the plain
  install needs no credentials, and the stored-credential steps apply only to a
  private fork or mirror. The README opens with why the loop uses a reviewer from
  a different vendor. The guide and cheat sheet state the session-model fallback.
- 2026-10-05: update steps in the README, guide, and cheat sheet now use
  `claude plugin update codex-review-loop@codex-review-loop` after refreshing the
  marketplace; refreshing alone leaves the installed version unchanged.
- 2026-10-05: README Update section explains how to check the installed version;
  this changelog.
- 2026-10-05: cheat sheet gains a "When to use" column and a table of plugin and
  Codex commands.
- 2026-10-03: README states that reviewed code and the task file are sent to OpenAI
  through your ChatGPT account, and names the install command's account.
