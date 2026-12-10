#!/usr/bin/env bash
# Tests for plugins/codex-review-loop/skills/codex-loop/copied-files.sh, in throwaway
# repositories. Run from anywhere: bash tests/copied-files.test.sh
# COPIED_FILES=<script> runs the same cases against another copy of the script.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cf="${COPIED_FILES:-$here/../plugins/codex-review-loop/skills/codex-loop/copied-files.sh}"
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
# another one must not reach them: git gives a hook its index in GIT_INDEX_FILE.
unset $(git rev-parse --local-env-vars 2>/dev/null)
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
: > "$tmp/no-ignore" || abort "cannot write the empty ignore file"
printf '[user]\n\tname = test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n[commit]\n\tgpgsign = false\n' \
  > "$GIT_CONFIG_GLOBAL" || abort "git config"
git config --file "$GIT_CONFIG_GLOBAL" core.excludesFile "$tmp/no-ignore" || abort "git config"

# run <args...>: runs the script in the task folder; sets $out and $rc.
run() { out="$(cd "$task" && bash "$cf" "$@" 2>"$tmp/err")"; rc=$?; }
# finds <name> <line>...: exit 1, and the output is exactly these lines.
finds() {
  local name="$1" want
  shift
  want="$(printf '%s\n' "$@")"
  if [ "$rc" -eq 1 ] && [ "$out" = "$want" ]; then pass "$name"
  else fail "$name: exit $rc, output: $(printf '%s' "$out" | tr '\n' '|'), err: $(tr '\n' ' ' < "$tmp/err")"; fi
}
none() {
  if [ "$rc" -eq 0 ] && [ "$out" = none ]; then pass "$1"
  else fail "$1: exit $rc, output: $(printf '%s' "$out" | tr '\n' '|'), err: $(tr '\n' ' ' < "$tmp/err")"; fi
}
refused() {
  if [ "$rc" -eq 2 ] && [ -z "$out" ]; then pass "$1: exit 2, and nothing on stdout"
  else fail "$1: exit $rc, output: $(printf '%s' "$out" | tr '\n' '|')"; fi
}
# make_link <link> <folder>: a junction on Windows, a symbolic link elsewhere; and its
# removal, which leaves the folder it points to alone.
make_link() {
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN*) MSYS2_ARG_CONV_EXCL='*' cmd /c mklink /J "$(cygpath -w "$1")" "$(cygpath -w "$2")" > /dev/null ;;
    *) ln -s "$2" "$1" ;;
  esac
}
remove_link() {
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN*) MSYS2_ARG_CONV_EXCL='*' cmd /c rmdir "$(cygpath -w "$1")" ;;
    *) rm -f "$1" ;;
  esac
}

# A task folder as a task has it: two local files copied in, which its rules ignore,
# and the list of them in the task's log folder.
task="$tmp/app-feat"
logs="$tmp/logs"
mkdir -p "$task/config" "$task/src" "$logs" || abort "folders"
{ git -C "$task" init -q . && printf '.env*\nconfig/local.json\n' > "$task/.gitignore" && echo one > "$task/src/a.txt" &&
  git -C "$task" add -A && git -C "$task" commit -q -m base; } || abort "repository"
start="$(git -C "$task" rev-parse HEAD)"
echo 'SECRET=do-not-print' > "$task/.env.local" && echo '{"local":true}' > "$task/config/local.json" || abort "copied files"

run "$logs"
none "no copied-files.txt in the log folder: none"
: > "$logs/copied-files.txt" || abort "an empty list"
run "$logs"
none "a list with no file: none"
printf '.env.local\nconfig/local.json\n' > "$logs/copied-files.txt" || abort "the list"
run "$logs"
none "copied files that the task folder ignores and does not track: none"
run "$logs" --base "$start"
none "a branch without commits since the base: none"

# A change of ignore rules brings a copied file into what git status shows.
printf '.env*\n' > "$task/.gitignore" || abort "ignore rules"
run "$logs"
finds "a copied file that a change of ignore rules brings into git status is found among the untracked files" \
  "untracked: config/local.json"
# A fix between two rounds stages a copied file.
git -C "$task" add -f .env.local || abort "stage a copied file"
run "$logs"
finds "a copied file that a fix staged between two rounds is found in the index" \
  "index: .env.local" "untracked: config/local.json"
out="$(cd "$task" && GIT_LITERAL_PATHSPECS=1 bash "$cf" "$logs" 2>"$tmp/err")"
rc=$?
finds "a caller's GIT_LITERAL_PATHSPECS does not hide what is found" \
  "index: .env.local" "untracked: config/local.json"
printf '.env*\nconfig/local.json\n' > "$task/.gitignore" || abort "ignore rules back"

# A commit of the branch holds a copied file, and a later one deletes it again. While
# the deletion is only staged, git diff --cached shows the file's lines.
git -C "$task" commit -q -m "holds a copied file" || abort "commit a copied file"
leak="$(git -C "$task" rev-parse HEAD)"
git -C "$task" rm -q --cached .env.local || abort "stage the deletion"
run "$logs"
finds "a copied file whose deletion is staged, which git diff --cached shows, is found" "staged deletion: .env.local"
git -C "$task" commit -q -m "deletes it again" || abort "delete it again"
fix="$(git -C "$task" rev-parse HEAD)"
run "$logs"
none "the uncommitted changes, after a later commit deleted the copied file: none"
run "$logs" --base "$start"
finds "a branch review finds a copied file in a commit of base..HEAD, also after a later commit deleted it" \
  "commit $fix: .env.local" "commit $leak: .env.local"
run "$logs" --base "$fix"
none "a branch review whose range leaves out those commits: none"
run "$logs" --base no-such-commit
refused "a base that is no commit"
run "$logs" --base
refused "--base without a commit"

# Paths mode reads its targets on disk, ignored files and all.
run "$logs" .env.local
finds "a paths-mode target that is a copied file is found" "target: .env.local"
run "$logs" config
finds "a paths-mode target folder that holds a copied file is found" "target: config/local.json"
run "$logs" ./config/ src
finds "a target written with ./ and a slash at its end is the same target" "target: config/local.json"
run "$logs" .
finds "the whole repository as the target holds every copied file" "target: .env.local" "target: config/local.json"
run "$logs" src conf
none "targets that hold no copied file, also one whose name starts like a copied file's folder: none"
run "$logs" config config/local.json
finds "a copied file that two targets hold is named once" "target: config/local.json"
# A target that reaches a copied file through a link: by its own name, through a link in
# its path, or through a link inside a target folder.
if make_link "$task/alias" "$task/config" 2>/dev/null && make_link "$task/src/conf" "$task/config" 2>/dev/null &&
  [ -f "$task/alias/local.json" ] && [ -f "$task/src/conf/local.json" ]; then
  run "$logs" alias/local.json
  finds "a target that is a copied file reached through a link in its path is found" "target: config/local.json"
  run "$logs" alias
  finds "a target that is a link to the folder of a copied file is found" "target: config/local.json"
  run "$logs" src
  finds "a target folder that holds a link to the folder of a copied file is found" "target: config/local.json"
  remove_link "$task/alias" && remove_link "$task/src/conf" || abort "remove the links"
else
  skip "a target that reaches a copied file through a link: this system cannot create a link"
  skip "a target that is a link to the folder of a copied file: this system cannot create a link"
  skip "a target folder that holds a link to the folder of a copied file: this system cannot create a link"
fi
run "$logs" ../app-feat/.env.local
refused "a target that leaves the repository by .."
run "$logs" "$task/.env.local"
refused "a target given from the root of the disk"

if [ "$(git -C "$task" config --bool core.ignorecase)" = true ]; then
  git -C "$task" add -f .env.local && git -C "$task" mv -f .env.local .ENV.local 2>/dev/null || abort "a name in another case"
  run "$logs"
  finds "where the file system ignores case, a copied file is found in the index by another case" "index: .ENV.local"
  git -C "$task" rm -q --cached .ENV.local || abort "unstage it"
  run "$logs" CONFIG
  finds "where the file system ignores case, a target in another case holds the copied file" "target: config/local.json"
else
  skip "a copied file found by another case: this file system tells case apart"
  skip "a target in another case: this file system tells case apart"
fi

run
refused "without a log folder: usage error"
run "$tmp/no-such-folder"
refused "a log folder that does not exist"
rm -f "$logs/copied-files.txt" && mkdir "$logs/copied-files.txt" || abort "a folder in the list's place"
run "$logs"
refused "a list that is not a file"
rmdir "$logs/copied-files.txt" || abort "remove the folder"
printf '.env.local\n' > "$logs/copied-files.txt" || abort "the list"
out="$(cd "$tmp" && bash "$cf" "$logs" 2>"$tmp/err")"
rc=$?
refused "outside a git repository, with a list"

if [ "$fails" -ne 0 ]; then
  echo "$fails failed"
  exit 1
elif [ "$skips" -ne 0 ]; then
  echo "all passed, $skips skipped"
else
  echo "all passed"
fi
