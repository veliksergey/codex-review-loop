#!/usr/bin/env bash
# Regression test for plugins/codex-review-loop/skills/codex-loop/codex-config-changes.sh.
# Run from anywhere: bash tests/codex-config-changes.test.sh
# CODEX_CONFIG_CHANGES=<script> runs the same cases against another implementation.
# Every repository below is made in a temporary folder.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cc="${CODEX_CONFIG_CHANGES:-$here/../plugins/codex-review-loop/skills/codex-loop/codex-config-changes.sh}"
fails=0
skips=0

abort() { echo "setup failed: $1" >&2; exit 2; }
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }
skip() { echo "skip - $1"; skips=$((skips + 1)); }

tmp="$(mktemp -d)" || abort "cannot create a temporary folder"
{ [ -n "$tmp" ] && [ -d "$tmp" ]; } || abort "cannot create a temporary folder"
trap 'rm -rf -- "${tmp:?}"' EXIT
export GIT_CEILING_DIRECTORIES="$tmp"
# The fixtures are repositories of their own. What a caller's environment says about
# another one must not reach them: git gives a hook its index in GIT_INDEX_FILE, and
# the fixtures stage files.
unset $(git rev-parse --local-env-vars 2>/dev/null)
# Nor do a developer's own ignore rules count: each fixture names this empty file.
: > "$tmp/no-ignore" || abort "cannot write the empty ignore file"

g() { git -c user.name=test -c user.email=test -c core.autocrlf=false "$@"; }
# put <file> <text>: writes the file, making its folder.
put() { { mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1"; } || abort "write $1"; }
# run [<ref>]: runs the script in the current folder.
run() { out="$(bash "$cc" "$@" 2>"$tmp/err")"; rc=$?; }
# lists <name> <line>...: exit 0, and the output is exactly these lines.
lists() {
  local name="$1" want; shift
  want="$(printf '%s\n' "$@")"
  if [ $rc -eq 0 ] && [ "$out" = "$want" ]; then pass "$name"
  else fail "$name: exit $rc, output: $(printf '%s' "$out" | tr '\n' '|')"; fi
}
none() {
  if [ $rc -eq 0 ] && [ "$out" = "none" ]; then pass "$1"
  else fail "$1: exit $rc, output: $(printf '%s' "$out" | tr '\n' '|')"; fi
}
refused() {
  if [ $rc -ne 0 ] && [ -z "$out" ]; then pass "$1: exits non-zero and prints nothing"
  else fail "$1: exit $rc, output: $out"; fi
}

repo="$tmp/work/repo"
mkdir -p "$repo" || abort "mkdir repo"
cd "$repo" || abort "cd repo"
g init -q -b main . || abort "git init"
g config core.excludesFile "$tmp/no-ignore" || abort "git config"

# No commit yet: every file is new.
run
none "a repository without a commit and without files: none"
put AGENTS.md "rules"
put src/app.py "code"
run
none "a repository without a commit, with an instruction file outside .codex: none"
put .codex/config.toml 'model = "x"'
run
lists "a repository without a commit: a file under .codex is new" "new: .codex/config.toml"

put CLAUDE.md "claude rules"
put docs/reviews/decisions.md "| row 1 |"
put .gitignore "ignored/"
g add -A && g commit -q -m "base" || abort "commit base"

# A run of this file from inside itself, for its last case, ends here: by now the
# fixture has listed files git does not track, staged, and committed.
if [ -n "${CODEX_CONFIG_CHANGES_INNER:-}" ]; then
  [ $fails -eq 0 ] || exit 1
  exit 0
fi

run
none "a clean tree: none"

put src/app.py "code, changed"
run
none "a change to an ordinary file: none"

put AGENTS.md "rules, changed"
put docs/reviews/decisions.md "| row 2 |"
run
none "changes to instruction files outside .codex: none"

put .codex/config.toml 'model = "y"'
run
lists "a modified file under .codex, beside other instruction files" "modified: .codex/config.toml"

g add .codex/config.toml || abort "stage"
run
lists "a staged change to a file under .codex" "modified: .codex/config.toml"

# The review reads a staged edit with `git diff --cached`, also when the file on disk
# holds the base's content again.
put .codex/config.toml 'model = "x"'
run
lists "an edit that is staged while the file on disk was put back" "modified: .codex/config.toml"

g reset -q --hard || abort "reset"
rm .codex/config.toml || abort "rm config"
run
lists "a deleted file under .codex" "deleted: .codex/config.toml"

g reset -q --hard || abort "reset"

# An edit that a flag hides from git's diffs is not part of what git shows, so it is
# not listed. That is a stated limit of the check, like a file git ignores.
g update-index --assume-unchanged .codex/config.toml || abort "assume-unchanged"
put .codex/config.toml 'model = "hidden"'
run
none "an edit that assume-unchanged hides from git's diffs is not listed"
g update-index --no-assume-unchanged .codex/config.toml || abort "no-assume-unchanged"
g reset -q --hard || abort "reset"

# A sparse checkout leaves a file out and marks it skip-worktree. That is no deletion.
g update-index --skip-worktree .codex/config.toml || abort "skip-worktree"
rm .codex/config.toml || abort "rm sparse config"
run
none "a file marked skip-worktree that is not on disk, as in a sparse checkout: none"
g update-index --no-skip-worktree .codex/config.toml || abort "no-skip-worktree"
g reset -q --hard || abort "reset"

# The patterns need git's pathspec magic, whatever the caller's environment says.
put .codex/config.toml 'model = "y"'
out="$(GIT_LITERAL_PATHSPECS=1 bash "$cc" 2>"$tmp/err")"; rc=$?
lists "with GIT_LITERAL_PATHSPECS set by the caller" "modified: .codex/config.toml"
g reset -q --hard || abort "reset"

# A caller's trace settings make git write to its error stream. That is no warning.
out="$(GIT_TRACE=1 GIT_TRACE_PERFORMANCE=1 bash "$cc" 2>"$tmp/err")"; rc=$?
none "with git's tracing turned on by the caller, on a clean tree"

# Nor is a warning about something else: git warns in every command about a relative
# path in GIT_TRACE, and the listing is whole all the same.
out="$(GIT_TRACE=trace-out.txt bash "$cc" 2>"$tmp/err")"; rc=$?
none "with a warning of git that is not about a folder, on a clean tree"

# The entry named .codex itself can be another repository or a link. It is then one
# entry, with no files under it for git to show.
g update-index --add --cacheinfo 160000,"$(g rev-parse HEAD)",vendor/.codex ||
  abort "add an entry of another repository"
run
lists "an entry named .codex that is another repository" "new: vendor/.codex"
g rm -q --cached vendor/.codex || abort "remove the entry"
mkdir -p tools || abort "mkdir tools"
if ln -s ../src tools/.codex 2>/dev/null && [ -L tools/.codex ]; then
  run
  lists "a link named .codex that git does not track yet" "new: tools/.codex"
  g add tools/.codex || abort "stage the link"
  run
  lists "a staged link named .codex" "new: tools/.codex"
    g rm -q --cached tools/.codex || abort "unstage the link"
  # A link under a folder whose name git would print in quotes is still found.
  if mkdir 'q"dir' 2>/dev/null && ln -s ../src 'q"dir/.codex' 2>/dev/null && [ -L 'q"dir/.codex' ]; then
    run
        lists "a link named .codex under a folder whose name git prints in quotes" \
      'new: "q\"dir/.codex"' "new: tools/.codex"
    else
    skip "a link named .codex under a folder whose name git prints in quotes: this system cannot create the folder"
  fi
    rm -rf 'q"dir' || abort "rm the folder with a quote in its name"
  # Two names that differ only in a tab and a line break stay two lines, each shown as
  # git prints it.
  nl_dir="$(printf 'n\nl')"
  tab_dir="$(printf 'n\tl')"
  if mkdir "$nl_dir" "$tab_dir" 2>/dev/null && ln -s ../src "$nl_dir/.codex" 2>/dev/null &&
    ln -s ../src "$tab_dir/.codex" 2>/dev/null; then
    run
    lists "links under folders whose names differ in a tab and a line break" \
      'new: "n\nl/.codex"' 'new: "n\tl/.codex"' "new: tools/.codex"
  else
    skip "links under folders named with a tab and a line break: this system cannot create them"
  fi
  rm -rf "$nl_dir" "$tab_dir" || abort "rm the folders named with a tab and a line break"
else
  skip "a link named .codex that git does not track yet: this system cannot create a link"
  skip "a staged link named .codex: this system cannot create a link"
  skip "a link named .codex under a folder whose name git prints in quotes: this system cannot create a link"
  skip "links under folders whose names differ in a tab and a line break: this system cannot create a link"
fi
rm -rf tools || abort "rm tools"

put .codex/hooks.json '{}'
run
lists "an untracked file under .codex" "new: .codex/hooks.json"

put sub/.codex/rules/a.rules "rule"
run
lists "a file under a .codex folder in a folder below the root" \
  "new: .codex/hooks.json" "new: sub/.codex/rules/a.rules"
rm -r .codex/hooks.json sub || abort "rm new files"

put ".codex/my file.toml" "x"
run
lists "a file under .codex with a space in its name" "new: .codex/my file.toml"
rm ".codex/my file.toml" || abort "rm"

# On a file system that ignores case, .CODEX is the folder Codex opens as .codex; on
# one that tells the case, it is another folder. Git records which kind it found when
# it made the repository, and the script goes by that record. Both records are tried
# here, whatever this system's file system does.
kept_case="$(g config --bool core.ignorecase 2>/dev/null || true)"
put caps/.CODEX/config.toml "x"
put caps/deeper/.Codex/a.toml "x"
g config core.ignorecase true || abort "set core.ignorecase"
run
lists "a folder written .CODEX is listed where git records that case is ignored" \
  "new: caps/.CODEX/config.toml" "new: caps/deeper/.Codex/a.toml"
g config core.ignorecase false || abort "set core.ignorecase"
run
none "a folder written .CODEX is another folder where git records that case counts"
if [ -n "$kept_case" ]; then g config core.ignorecase "$kept_case"; else g config --unset core.ignorecase; fi
rm -r caps || abort "rm caps"

# A name with a byte outside ASCII is printed as git prints it: unless the user's
# settings say otherwise, in quotes, with each such byte as a number, so that two names
# stay apart in any text. The bytes differ between systems.
weird="$(printf '.codex/caf\303\251.toml')"
# The probe writes without put, whose failure would end the whole test.
if { mkdir -p .codex && printf 'x\n' > "$weird"; } 2>/dev/null && [ -f "$weird" ]; then
  g config core.quotePath true || abort "set core.quotePath"
  run
  if [ $rc -eq 0 ] && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = "1" ] &&
    printf '%s\n' "$out" | grep -q -x -E 'new: "\.codex/caf(\\303\\251|e\\314\\201)\.toml"'; then
    pass "a name with a byte outside ASCII is listed as git escapes it"
  else fail "an escaped name under .codex: exit $rc, output: $out"; fi
  g config core.quotePath false || abort "set core.quotePath"
  run
  if [ $rc -eq 0 ] && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = "1" ] &&
    printf '%s' "$out" | grep -q '^new: \.codex/caf'; then
    pass "a name with a byte outside ASCII is listed as it is where the user's git says so"
  else fail "a name under .codex with core.quotePath=false: exit $rc, output: $out"; fi
  g config --unset core.quotePath || abort "unset core.quotePath"
  rm -f "$weird"
else
  skip "a name with a byte outside ASCII, as git escapes it: this system cannot create the name"
  skip "a name with a byte outside ASCII, as it is: this system cannot create the name"
fi

put my.codex/config.toml "x"
put docs/.codex "a file, not a folder"
run
none "a folder whose name only ends in .codex, and a file named .codex: none"
rm -r my.codex docs/.codex || abort "rm"

# Git passes over a folder it may enter and not list, with a warning and exit 0. The
# script takes that for a comparison it could not make.
mkdir -p locked/.codex || abort "mkdir locked"
put locked/.codex/config.toml "x"
if chmod 100 locked 2>/dev/null && [ "$(id -u 2>/dev/null)" != "0" ] && ! ls locked > /dev/null 2>&1; then
  run
  chmod 700 locked
  refused "a folder that git may enter and not list"
else
  chmod 700 locked 2>/dev/null
  skip "a folder that git may enter and not list: this system lets the folder be listed anyway"
fi
rm -rf locked || abort "rm locked"

# A changed entry of another repository is listed whatever git's settings say about
# submodules. Its own repository, so that the entry does not show in the cases below.
repo3="$tmp/work/repo3"
mkdir -p "$repo3" && cd "$repo3" || abort "cd repo3"
g init -q -b main . || abort "git init repo3"
g config core.excludesFile "$tmp/no-ignore" || abort "git config repo3"
put a.txt "one"
g add -A && g commit -q -m "one" || abort "commit one"
first="$(g rev-parse HEAD)"
put a.txt "two"
g commit -q -am "two" || abort "commit two"
second="$(g rev-parse HEAD)"
g update-index --add --cacheinfo 160000,"$first",vendor/.codex || abort "add the entry"
g update-index --add --cacheinfo 160000,"$first",.codex/rules || abort "add the entry below"
g commit -q -m "two entries of other repositories" || abort "commit the entries"
g config diff.ignoreSubmodules all || abort "set diff.ignoreSubmodules"
g update-index --cacheinfo 160000,"$second",vendor/.codex || abort "change the entry"
g update-index --cacheinfo 160000,"$second",.codex/rules || abort "change the entry below"
run
if [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -q -x 'modified: vendor/.codex'; then
  pass "a changed entry of another repository named .codex, with git told to pass over submodules"
else fail "a changed entry named .codex with diff.ignoreSubmodules=all: exit $rc, output: $out"; fi
if [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -q -x 'modified: .codex/rules'; then
  pass "a changed entry of another repository under .codex, with git told to pass over submodules"
else fail "a changed entry under .codex with diff.ignoreSubmodules=all: exit $rc, output: $out"; fi
cd "$repo" || abort "cd repo"

# A file git ignores is not part of the change, so it is not listed. Whether Codex
# loads such a file was not tried.
put .gitignore "ignored/
.codex/local.toml"
g add .gitignore && g commit -q -m "ignore a local file" || abort "commit ignore"
put .codex/local.toml 'model = "z"'
run
none "a file under .codex that git ignores is not listed"
rm .codex/local.toml || abort "rm"

# Branch mode: what the branch committed since the base counts, with what is uncommitted.
g checkout -q -b feature || abort "branch"
put .codex/config.toml 'model = "branch"'
put sub/.codex/extra.toml 'effort = "low"'
g add -A && g commit -q -m "change codex config" || abort "commit on branch"
run
none "branch mode without a ref: a committed change is not seen"
run main
lists "branch mode: files the branch committed under .codex" \
  "modified: .codex/config.toml" "new: sub/.codex/extra.toml"
put .codex/hooks.json '{}'
run main
lists "branch mode: committed and uncommitted files together" \
  "modified: .codex/config.toml" "new: .codex/hooks.json" "new: sub/.codex/extra.toml"
rm .codex/hooks.json || abort "rm"

# From a folder below the root the paths are still from the root.
( cd sub && out="$(bash "$cc" main 2>/dev/null)" && [ "$out" = "$(printf '%s\n' "modified: .codex/config.toml" "new: sub/.codex/extra.toml")" ] ) &&
  pass "run in a folder below the root: the same list, with paths from the root" ||
  fail "run in a folder below the root"

run no-such-ref
refused "a ref that does not exist"

mkdir -p "$tmp/plain" && cd "$tmp/plain" || abort "cd plain"
run
refused "outside a git repository"

# This file run as a hook would run it, with the caller's index in its environment, and
# by a developer whose own rules ignore .codex. The inner run ends after its first
# commit: the caller's index is as it was, and the cases up to there pass.
if [ -z "${CODEX_CONFIG_CHANGES_INNER:-}" ]; then
  caller="$tmp/caller"
  mkdir -p "$caller" && cd "$caller" || abort "cd caller"
  g init -q -b main . || abort "git init caller"
  put staged.txt "staged"
  g add staged.txt || abort "stage in caller"
  cp .git/index "$tmp/caller-index" || abort "copy the caller's index"
  put "$tmp/caller-ignore" ".codex/"
  g config --file "$tmp/caller-gitconfig" core.excludesFile "$tmp/caller-ignore" ||
    abort "write the caller's git settings"
  inner="$(GIT_INDEX_FILE="$caller/.git/index" GIT_CONFIG_GLOBAL="$tmp/caller-gitconfig" \
    CODEX_CONFIG_CHANGES_INNER=1 bash "$here/$(basename "${BASH_SOURCE[0]}")" 2>&1)"; inner_rc=$?
  if cmp -s .git/index "$tmp/caller-index"; then index_is="as it was"; else index_is="changed"; fi
  if [ $inner_rc -eq 0 ] && [ "$index_is" = "as it was" ]; then
    pass "run with a caller's index and a caller's ignore rules for .codex: the index is as it was"
  else
    fail "run with a caller's index and ignore rules: exit $inner_rc, the index $index_is, output: $(printf '%s' "$inner" | tr '\n' '|')"
  fi
fi



if [ $fails -ne 0 ]; then
  echo "$fails failed"
  exit 1
elif [ $skips -ne 0 ]; then
  echo "all passed, $skips skipped"
else
  echo "all passed"
fi
