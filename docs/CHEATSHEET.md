# Codex review loop: cheat sheet

Claude Code writes the code and a task file: your request word for word, the
acceptance criteria, its decisions, and its handoff. Codex reviews the change
read-only against that file. Claude verifies every finding, fixes P0-P2 with a
regression test, holds P3 for you, and re-reviews, at most three rounds. The loop
never commits. Full guide: [GUIDE.md](GUIDE.md).

## Daily workflow

1. Open Claude Code at the repository root, never at a parent folder.
2. Check the branch: `git branch --show-current`, `git status --short`.
3. Give Claude the task. Read the acceptance criteria it prints and correct them if
   they are wrong.
4. Claude implements, runs the checks, and starts the loop. Say "skip review" to
   skip it. If the change edits `AGENTS.md`, `CLAUDE.md`, a `.codex` folder, or
   `docs/reviews/decisions.md`, Claude names those files before each round; the
   reviewer is told to apply their committed versions.
5. Read the rounds and the final report. It starts with a verdict, then any finding
   escalated to you, then the findings Claude overrode. Decide on the escalated
   findings and the P3 items.
6. Read the diff, then commit yourself.

## Commands

| Command | What it does | When to use |
|---|---|---|
| `/codex-loop` | Reviews all uncommitted changes: staged, unstaged, and new files. Fixes P0-P2, re-reviews, up to 3 rounds. | After a task. Claude runs it on its own once the checks pass; run it yourself after editing code by hand. |
| `/codex-loop --report-only` | One round, findings only, no edits. | To see what Codex thinks before anything is changed. |
| `/codex-loop <path> ...` | Reviews those files or folders as they are on disk, plus uncommitted changes in them. A path with no changes is an audit. | One module at a time, or an audit of existing code: one top-level folder at a time, `--report-only` first. |
| `/codex-loop --base main` | Reviews every commit on the branch since `main`, plus uncommitted changes. | Before a pull request. |
| `/codex-loop --focus "text"` | Adds a focus for the reviewer. Combines with any mode. | Risky areas, for example `"token audience, replay, open redirects"`. |
| `/codex-loop --rounds N` | Caps the rounds. Default 3. | Small changes or a tight usage budget: `--rounds 2`. |
| `/codex-loop --model <slug>` | Another review model, this review only. | Authentication, authorization, payments, migrations, secrets, and the last pass before a pull request. |
| `/codex-loop --effort <level>` | Another reasoning effort, this review only. | A harder look at risky code, for example `--effort xhigh`. |
| `/codex-loop --web off` | No web search for the reviewer, this review only. | Code you do not want described in a search query. |
| `/codex-loop --allow-tools` | Lets the reviewer use your own Codex connectors, plugins, and MCP servers, this review only. They are off otherwise. | A review that needs one of those tools. |
| `/codex-loop --allow-codex-config` | Lets this review run although the change edits a file under a `.codex` folder, which Codex may load before it reviews. The loop stops before such a review otherwise. | After you have read those files yourself. |
| `/codex-review-loop:setup` | Installs or updates the rule blocks in your global files, showing each change first. | Once per computer, and again after a plugin update. |
| `/codex-review-loop:setup repo` | Adds `docs/reviews/decisions.md` and an `AGENTS.md` starter to the current repository. | Once per repository, before its first review. |
| `/codex-review-loop:setup check` | Reports what is installed. Changes nothing. | When the loop does not start or something looks wrong. |

`/codex-loop` is short for `/codex-review-loop:codex-loop`. Paths and `--base` are
separate modes; the other options combine with either.

## Plugin and Codex commands

| Command | Where | What it does | When to use |
|---|---|---|---|
| `claude plugin marketplace update codex-review-loop` | Terminal | Refreshes the list of available versions. Does not update the installed plugin. | First step of an update. |
| `claude plugin update codex-review-loop@codex-review-loop` | Terminal | Installs the newest version from that list. | Second step of an update. Then restart Claude Code or run `/reload-plugins`, and run `/codex-review-loop:setup`. |
| `claude plugin list` | Terminal | Shows installed plugins and their versions. | To confirm an update; compare with the newest entry in `CHANGELOG.md`. |
| `/reload-plugins` | Claude Code | Loads installed or updated plugins into the running session. | Right after installing or updating, instead of starting a new session. |
| `/plugin` | Claude Code | Shows installed plugins, marketplaces, and plugin errors. | A command is missing, or to turn on auto-update under **Marketplaces**. |
| `claude plugin uninstall codex-review-loop@codex-review-loop` | Terminal | Removes the plugin. | To uninstall. The README lists the remaining cleanup. |
| `codex login` | Terminal | Signs in to Codex with your ChatGPT account. | First setup, or when the loop reports that you are not logged in. |
| `codex login status` | Terminal | Shows whether Codex is signed in. | Before a first review, or when a review fails to start. |
| `codex resume <session-id>` | Terminal | Opens Codex's full session for a review round. The loop's report prints the id. | To see exactly what Codex read and ran. |
| `codex update` | Terminal | Updates the Codex CLI, where the install supports self-update. On Windows, run it from PowerShell, not Git Bash. | Now and then, or when a model or option you expect is missing. |

## Severity

| Label | Meaning | Loop action |
|---|---|---|
| P0 | Exploitable flaw, data loss, feature unusable | Fixed first, with test |
| P1 | Definite bug or weakness, or an unmet criterion | Fixed, with test |
| P2 | Probable bug, missing guard or test, contract break, false handoff claim | Fixed, with test |
| P3 | Improvement or style | Listed for your decision |
| Rejected | Disproved with evidence, after a second look, and for a P0 or P1 a rebuttal | Row in `docs/reviews/decisions.md`, checked once by the next review |
| Escalated | An override that the second look or the rebuttal contradicts, and Claude still holds | Escalated to you; no row is written |
| Disputed twice | Same finding after a rejection | Escalated to you |

Codex's label is a proposal and Claude sets the final one. In tests the reviewer rated
P0 defects P1. A decision in the task file explains intent; it does not excuse a defect.
Before Claude rejects a finding or moves it below P2, the plugin's read-only agent
checks the finding without seeing Claude's reasoning; a rejected P0 or P1 also goes
back to Codex once, for a rebuttal.

## Verdict

The final report starts with one of these. The first that fits is used.

| Verdict | Meaning | What to do |
|---|---|---|
| `review failed` | The last round gave no usable review, or its rebuttal failed | Fix the cause the report names, rerun. When only the rebuttal failed, the round's findings stand: decide the ones it escalated to you |
| `open findings` | A valid P0-P2 finding of the task is not fixed, or a finding is disputed twice or escalated | Read them and decide |
| `fixes not re-reviewed` | No review has seen the last fixes | Rerun, or read the fixes yourself |
| `clean with unverified items` | Nothing open, but something rests on Claude alone: an unchecked criterion, a rejected or downgraded finding, a defect left as outside the task | Read the listed items |
| `verified` | The last review saw the final code and found nothing to fix; the reviewer checked every criterion; nothing was overridden | Read the diff, commit |

## Where things live

| Item | Path |
|---|---|
| Claude's loop rules | `~/.claude/CLAUDE.md`, block `claude-rules` |
| Codex's reviewer rules | `~/.codex/AGENTS.md`, block `codex-reviewer` |
| Review defaults | `~/.codex/config.toml`: `review_model` for reviews only; `model_reasoning_effort` for every Codex session |
| Per-repository model | `<repo>/.codex/config.toml`, only for trusted repositories |
| Check commands | `<repo>/AGENTS.md` |
| Rejected findings | `<repo>/docs/reviews/decisions.md` |
| Task file and logs | `~/.claude/codex-reviews/<repo>/` |
| Codex sessions | `~/.codex/sessions/`; open one with `codex resume <session-id>` |
| Summary of each run | `~/.claude/codex-reviews/<repo>/<run>-summary.json` |
| Figures about your own runs | From a clone of this repository: `python tests/loop_stats.py ~/.claude/codex-reviews/<repo>`. Private; never commit the output. |

## Model choice, first match wins

`--model` on the command, then `review_model` in the trusted repository's
`.codex/config.toml`, then in `~/.codex/config.toml`, then the session model: the
effective `model` setting (a trusted repository's config outranks `~/.codex/config.toml`),
else the account default. Use a stronger model or higher
effort for authentication, authorization, tenant scope, payments, migrations, and
secrets.

## Quick fixes

| Symptom | Fix |
|---|---|
| Claude skips the loop | New session at the repository root; then `/codex-review-loop:setup check`. |
| Wrong request in the review | `task.md` was stale. Ask Claude to rewrite it and rerun. |
| Not logged in | `codex login`, then `codex login status`. |
| `sandbox: workspace-write` in a hand-run log | Add `-c 'sandbox_mode="read-only"'`. The loop always does. |
| Hangs on `Reading additional input from stdin...` | Hand-run only: add `< /dev/null`. |
| Usage limit | Wait for the window, use a cheaper model, or `--rounds 2`. |
| Stopped: no sandboxed shell command ran | `codex update`, then rerun. The reviewer could not read the code through its sandbox. |
| Stopped: the reviewer's tools cannot be limited | The message names the tool that is still on, or says what Codex could not show. Turn the connector or server off in your Codex configuration, update Codex, or rerun with `--allow-tools`. |
| Stopped: the change edits Codex's own configuration | The message names the files under a `.codex` folder that the change adds, edits, or deletes. Read them. Then rerun with `--allow-codex-config`, or set them aside and review the rest. Committing them helps only when the review is of uncommitted changes, not with `--base`. |
| Stopped: the log folder belongs to another repository | Two repositories share a folder name. Rename one. After moving a repository, delete `repository-root.txt` in its log folder. |
| `1385` in the log on Windows | https://learn.chatgpt.com/docs/windows/windows-sandbox |
