#!/usr/bin/env bash
# Tests for plugins/codex-review-loop/skills/task/worktree.sh, in throwaway repositories.
# Run from anywhere: bash tests/worktree.test.sh
# WORKTREE_SH=<script> runs the same cases against another copy of the script.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wt_sh="${WORKTREE_SH:-$here/../plugins/codex-review-loop/skills/task/worktree.sh}"
fails=0
skips=0

abort() { echo "setup failed: $1" >&2; exit 2; }
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }
skip() { echo "skip - $1"; skips=$((skips + 1)); }
# check <name> <command...>: passes when the command succeeds.
check() {
  local name="$1"
  shift
  if "$@"; then pass "$name"
  else fail "$name (rc=$rc, out: $(printf '%s' "$out" | tr '\n' ' '), err: $(tr '\n' ' ' < "$tmp/stderr"))"; fi
}
# run_in <dir> <args...>: runs the script in <dir>; sets $out and $rc.
run_in() { local dir="$1"; shift; out="$(cd "$dir" && bash "$wt_sh" "$@" 2>"$tmp/stderr")"; rc=$?; }
# run_with <bin-dir> <dir> <args...>: like run_in, with stand-in commands from <bin-dir> first on PATH.
run_with() { local bin="$1" dir="$2"; shift 2; out="$(cd "$dir" && PATH="$bin:$PATH" bash "$wt_sh" "$@" 2>"$tmp/stderr")"; rc=$?; }
val() { printf '%s\n' "$out" | sed -n "s/^$1=//p" | head -n 1; }
has_line() { printf '%s\n' "$out" | grep -qxF -- "$1"; }
said() { grep -qF -- "$1" "$tmp/stderr"; }
sha() { git -C "$1" rev-parse "$2"; }
on_branch() { [ "$(git -C "$1" symbolic-ref --quiet --short HEAD)" = "$2" ]; }
commit_file() { printf '%s\n' "$3" > "$1/$2" && git -C "$1" add -- "$2" && git -C "$1" commit -q -m "$4"; }
branch_exists() { git -C "$1" show-ref --verify --quiet "refs/heads/$2"; }
lock_of() { printf '%s/codex-review-loop-merge-lock' "$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)"; }
# make_link <link> <target>: a junction on Windows, a symbolic link elsewhere.
make_link() {
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN*) MSYS2_ARG_CONV_EXCL='*' cmd /c mklink /J "$(cygpath -w "$1")" "$(cygpath -w "$2")" > /dev/null ;;
    *) ln -s "$2" "$1" ;;
  esac
}

# Every write below happens inside this folder, so stop before writing if it is missing.
tmp="$(mktemp -d)" || abort "cannot create a temporary folder"
{ [ -n "$tmp" ] && [ -d "$tmp" ]; } || abort "cannot create a temporary folder"
trap 'rm -rf -- "${tmp:?}"' EXIT
: > "$tmp/stderr" || abort "cannot write in $tmp"
# The fixtures are repositories of their own. What a caller's environment says about
# another one must not reach them: git gives a hook its index in GIT_INDEX_FILE.
unset $(git rev-parse --local-env-vars 2>/dev/null)
# Keeps git from finding a repository above the temp folder, and from reading the
# user's settings and ignore rules.
export GIT_CEILING_DIRECTORIES="$tmp"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
: > "$tmp/no-ignore" || abort "cannot write the empty ignore file"
printf '[user]\n\tname = test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n[commit]\n\tgpgsign = false\n' \
  > "$GIT_CONFIG_GLOBAL" || abort "git config"
git config --file "$GIT_CONFIG_GLOBAL" core.excludesFile "$tmp/no-ignore" || abort "git config"

# Stand-ins. The script copies a file with a cat that has no argument, so these act on
# such a call only: a cat that fails, one that fails from its second such call on, and
# one that writes every byte and then fails. Then a git whose ls-files fails, and a
# mktemp that fails, for this file's own safety case.
real_git="$(command -v git)" || abort "git not found"
real_cat="$(command -v cat)" || abort "cat not found"
mkdir -p "$tmp/bin-nocat" "$tmp/bin-cat-once" "$tmp/bin-cat-late" "$tmp/bin-nolsfiles" "$tmp/bin-nomktemp" || abort "stand-in folders"
printf '#!/bin/sh\n[ $# -gt 0 ] || exit 1\nexec "%s" "$@"\n' "$real_cat" \
  > "$tmp/bin-nocat/cat" && chmod +x "$tmp/bin-nocat/cat" || abort "cat stand-in"
printf '#!/bin/sh\nif [ $# -eq 0 ]; then\n  if [ -e "%s" ]; then exit 1; fi\n  : > "%s"\nfi\nexec "%s" "$@"\n' \
  "$tmp/cat-called" "$tmp/cat-called" "$real_cat" > "$tmp/bin-cat-once/cat" && chmod +x "$tmp/bin-cat-once/cat" || abort "second cat stand-in"
printf '#!/bin/sh\nif [ $# -gt 0 ]; then exec "%s" "$@"; fi\n"%s"\nexit 1\n' "$real_cat" "$real_cat" \
  > "$tmp/bin-cat-late/cat" && chmod +x "$tmp/bin-cat-late/cat" || abort "late cat stand-in"
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = ls-files ] && exit 42; done\nexec "%s" "$@"\n' "$real_git" \
  > "$tmp/bin-nolsfiles/git" && chmod +x "$tmp/bin-nolsfiles/git" || abort "ls-files stand-in"
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin-nomktemp/mktemp" && chmod +x "$tmp/bin-nomktemp/mktemp" || abort "mktemp stand-in"
# An rmdir that fails; a git whose switch refuses and changes nothing; and a git whose
# switch updates the index and the files as a switch to dev would, and then fails before
# the branch changes.
mkdir -p "$tmp/bin-normdir" "$tmp/bin-noswitch" "$tmp/bin-halfswitch" || abort "stand-in folders"
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin-normdir/rmdir" && chmod +x "$tmp/bin-normdir/rmdir" || abort "rmdir stand-in"
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = switch ] && exit 1; done\nexec "%s" "$@"\n' "$real_git" \
  > "$tmp/bin-noswitch/git" && chmod +x "$tmp/bin-noswitch/git" || abort "refusing switch stand-in"
cat > "$tmp/bin-halfswitch/git" <<EOF || abort "half switch stand-in"
#!/usr/bin/env bash
dir=. prev=""
for a in "\$@"; do
  [ "\$prev" = -C ] && dir="\$a"
  prev="\$a"
done
for a in "\$@"; do
  if [ "\$a" = switch ]; then
    "$real_git" -C "\$dir" read-tree -m -u HEAD refs/heads/dev
    exit 1
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin-halfswitch/git" || abort "chmod half switch stand-in"
# A git whose check-ignore fails; a mkdir that makes the merge lock and then sends its
# caller a TERM signal; and a mkdir that fails once for the merge lock and makes nothing,
# as when the holder lets go between two looks.
real_mkdir="$(command -v mkdir)" || abort "mkdir not found"
mkdir -p "$tmp/bin-nocheckignore" "$tmp/bin-termlock" "$tmp/bin-mkdir-later" || abort "stand-in folders"
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = check-ignore ] && exit 128; done\nexec "%s" "$@"\n' "$real_git" \
  > "$tmp/bin-nocheckignore/git" && chmod +x "$tmp/bin-nocheckignore/git" || abort "check-ignore stand-in"
cat > "$tmp/bin-termlock/mkdir" <<EOF || abort "signalling mkdir stand-in"
#!/usr/bin/env bash
"$real_mkdir" "\$@"
rc=\$?
case "\$*" in
  *codex-review-loop-merge-lock*) kill -TERM "\$PPID" ;;
esac
exit "\$rc"
EOF
cat > "$tmp/bin-mkdir-later/mkdir" <<EOF || abort "late mkdir stand-in"
#!/usr/bin/env bash
case "\$*" in
  *codex-review-loop-merge-lock*)
    if [ ! -e "$tmp/mkdir-refused" ]; then
      : > "$tmp/mkdir-refused"
      exit 1
    fi
    ;;
esac
exec "$real_mkdir" "\$@"
EOF
chmod +x "$tmp/bin-termlock/mkdir" "$tmp/bin-mkdir-later/mkdir" || abort "chmod mkdir stand-ins"
# A mkdir that, once it has made the folder for a copy, puts something where the copy
# is to go, as a run beside this one would have: a file at \$APPEAR_FILE, or a folder at
# \$APPEAR_DIR. Only the script's mkdir for a copy has -p as its first argument.
mkdir -p "$tmp/bin-mkdir-appears" || abort "stand-in folder"
cat > "$tmp/bin-mkdir-appears/mkdir" <<EOF || abort "appearing mkdir stand-in"
#!/usr/bin/env bash
"$real_mkdir" "\$@"
rc=\$?
if [ "\$1" = -p ]; then
  if [ -n "\${APPEAR_FILE:-}" ] && [ ! -e "\$APPEAR_FILE" ]; then printf 'edited by the task\n' > "\$APPEAR_FILE"; fi
  if [ -n "\${APPEAR_DIR:-}" ] && [ ! -e "\$APPEAR_DIR" ]; then "$real_mkdir" "\$APPEAR_DIR"; fi
fi
exit "\$rc"
EOF
chmod +x "$tmp/bin-mkdir-appears/mkdir" || abort "chmod appearing mkdir stand-in"
# A mkdir that fails from its second call with -p on: the second copy does not even
# begin. And a cat without an argument that, before it copies, puts another file where
# \$REPLACE names one, as an editor that saves by replacing the file would.
mkdir -p "$tmp/bin-mkdir-once" "$tmp/bin-cat-replaced" || abort "stand-in folders"
cat > "$tmp/bin-mkdir-once/mkdir" <<EOF || abort "second mkdir stand-in"
#!/usr/bin/env bash
if [ "\$1" = -p ]; then
  if [ -e "$tmp/mkdir-called" ]; then exit 1; fi
  : > "$tmp/mkdir-called"
fi
exec "$real_mkdir" "\$@"
EOF
cat > "$tmp/bin-cat-replaced/cat" <<EOF || abort "replacing cat stand-in"
#!/usr/bin/env bash
if [ \$# -eq 0 ] && [ -n "\${REPLACE:-}" ]; then
  rm -f "\$REPLACE" && printf 'edited meanwhile\n' > "\$REPLACE"
fi
exec "$real_cat" "\$@"
EOF
chmod +x "$tmp/bin-mkdir-once/mkdir" "$tmp/bin-cat-replaced/cat" || abort "chmod stand-ins"
# Two gits that move the branch dev to the commit \$RACE_TO, as a git command that knows
# nothing of the lock could: one right after the script compared the two branches, and
# one in the moment of the switch itself.
mkdir -p "$tmp/bin-devmoves-early" "$tmp/bin-devmoves-late" || abort "stand-in folders"
cat > "$tmp/bin-devmoves-early/git" <<EOF || abort "early move stand-in"
#!/usr/bin/env bash
dir=. prev=""
for a in "\$@"; do
  [ "\$prev" = -C ] && dir="\$a"
  prev="\$a"
done
for a in "\$@"; do
  if [ "\$a" = diff-tree ]; then
    "$real_git" "\$@"
    rc=\$?
    "$real_git" -C "\$dir" update-ref refs/heads/dev "\$RACE_TO" || exit 99
    exit "\$rc"
  fi
done
exec "$real_git" "\$@"
EOF
cat > "$tmp/bin-devmoves-late/git" <<EOF || abort "late move stand-in"
#!/usr/bin/env bash
dir=. prev=""
for a in "\$@"; do
  [ "\$prev" = -C ] && dir="\$a"
  prev="\$a"
done
for a in "\$@"; do
  if [ "\$a" = switch ]; then
    "$real_git" -C "\$dir" update-ref refs/heads/dev "\$RACE_TO" || exit 99
    break
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin-devmoves-early/git" "$tmp/bin-devmoves-late/git" || abort "chmod move stand-ins"
# A git whose switch goes well but leaves the file \$KEEP in place, as git does when it
# cannot delete a file, on Windows while a program holds it open: it warns and goes on.
mkdir -p "$tmp/bin-keepdeleted" || abort "stand-in folder"
cat > "$tmp/bin-keepdeleted/git" <<EOF || abort "file-keeping stand-in"
#!/usr/bin/env bash
dir=. prev=""
for a in "\$@"; do
  [ "\$prev" = -C ] && dir="\$a"
  prev="\$a"
done
for a in "\$@"; do
  if [ "\$a" = switch ]; then
    "$real_git" "\$@" || exit \$?
    printf 'held open\n' > "\$dir/\$KEEP"
    exit 0
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin-keepdeleted/git" || abort "chmod file-keeping stand-in"

# new_repo <case>: sets $repo to a fresh repository $tmp/<case>/app with one commit on
# main, and $logs to a folder beside it for a list file.
new_repo() {
  repo="$tmp/$1/app"
  logs="$tmp/$1/logs"
  mkdir -p "$repo/src" "$logs" &&
    git -C "$repo" init -q . &&
    printf '.env*\n!.env.template\nnode_modules/\nconfig/local.json\n' > "$repo/.gitignore" &&
    echo 'API_URL=' > "$repo/.env.template" &&
    echo 'SECRET=do-not-print' > "$repo/.env.local" &&
    echo one > "$repo/src/a.txt" &&
    printf 'line1\nline2\nline3\nline4\nline5\n' > "$repo/b.txt" &&
    git -C "$repo" add . &&
    git -C "$repo" commit -q -m base || abort "repository $1"
}
# with_dev: gives $repo a branch dev with one commit more than main, which changes
# src/a.txt and adds dev.txt. The main folder stays on main.
with_dev() {
  git -C "$repo" switch -q -c dev && echo two > "$repo/src/a.txt" && echo dev > "$repo/dev.txt" &&
    git -C "$repo" add -A && git -C "$repo" commit -q -m "dev work" && git -C "$repo" switch -q main || abort "branch dev"
}

# --- usage ---------------------------------------------------------------------------
mkdir -p "$tmp/nogit" || abort "mkdir nogit"
run_in "$tmp/nogit"
check "no command: usage error" [ "$rc" -eq 2 ]
run_in "$tmp/nogit" frobnicate
check "unknown command: usage error" [ "$rc" -eq 2 ]

# --- preflight -----------------------------------------------------------------------
new_repo preflight
run_in "$repo" preflight
check "preflight: main folder accepted" [ "$rc" -eq 0 ]
check "preflight: reports repo, branch and a clean tree" \
  eval '[ "$(val REPO)" = app ] && [ "$(val BRANCH)" = main ] && [ "$(val DIRTY)" = no ] && [ "$(val HEAD_SHA)" = "$(sha "$repo" HEAD)" ]'
check "preflight on main: the base needs the user's confirmation" [ "$(val CONFIRM_BASE)" = yes ]
echo changed >> "$repo/src/a.txt"
run_in "$repo" preflight
check "preflight: an edited tracked file is reported as dirty" [ "$(val DIRTY)" = yes ]
git -C "$repo" checkout -q -- src/a.txt
run_in "$tmp/nogit" preflight
check "preflight: outside git refused" [ "$rc" -eq 3 ]

# A tag with the name of the checked-out branch must not change the branch name.
git -C "$repo" tag main || abort "tag main"
run_in "$repo" preflight
check "preflight: a tag named like the current branch still reports the plain branch name" \
  eval '[ "$rc" -eq 0 ] && [ "$(val BRANCH)" = main ]'
git -C "$repo" tag -d main > /dev/null || abort "delete tag main"

git -C "$repo" branch -m master || abort "rename to master"
run_in "$repo" preflight
check "preflight on master: the base needs the user's confirmation" \
  eval '[ "$rc" -eq 0 ] && [ "$(val BRANCH)" = master ] && [ "$(val CONFIRM_BASE)" = yes ]'
git -C "$repo" switch -q -c dev || abort "branch dev"
run_in "$repo" preflight
check "preflight on dev: no confirmation is needed" \
  eval '[ "$rc" -eq 0 ] && [ "$(val BRANCH)" = dev ] && [ "$(val CONFIRM_BASE)" = no ]'

git -C "$repo" checkout -q --detach || abort "detach"
run_in "$repo" preflight
check "preflight: a detached HEAD is refused" eval '[ "$rc" -eq 3 ] && [ -z "$out" ] && said "detached"'
git -C "$repo" switch -q dev || abort "back to dev"

# A rebase that stopped at a conflict in the main folder.
new_repo rebasing
{ git -C "$repo" switch -q -c other && commit_file "$repo" b.txt other "other edit" &&
  git -C "$repo" switch -q main && commit_file "$repo" b.txt main "main edit"; } || abort "two edits"
git -C "$repo" rebase other > /dev/null 2>&1
[ -d "$(git -C "$repo" rev-parse --path-format=absolute --git-path rebase-merge)" ] || abort "the rebase did not stop"
run_in "$repo" preflight
check "preflight: a rebase in progress is refused" eval '[ "$rc" -eq 3 ] && [ -z "$out" ] && said "rebase"'
run_in "$repo" create midrebase
check "create: a rebase in progress is refused, no folder made" \
  eval '[ "$rc" -eq 3 ] && [ ! -e "$tmp/rebasing/app-midrebase" ] && ! branch_exists "$repo" task/midrebase'

mkdir -p "$tmp/unborn/app" && git -C "$tmp/unborn/app" init -q . || abort "unborn repository"
run_in "$tmp/unborn/app" preflight
check "preflight: a branch without a commit is refused" eval '[ "$rc" -eq 3 ] && [ -z "$out" ] && said "no commit"'

# A path with a line break, inside it and at its end. Windows has no such path.
nl_repo="$tmp/line
break/app"
if mkdir -p "$nl_repo" 2>/dev/null && git -C "$nl_repo" init -q . 2>/dev/null &&
  [ "$(git -C "$nl_repo" rev-parse --show-toplevel | wc -l)" -gt 1 ]; then
  ( cd "$nl_repo" && echo one > a.txt && git add a.txt && git commit -q -m base ) || abort "line break repository"
  run_in "$nl_repo" preflight
  check "preflight: a main folder whose path holds a line break is refused" eval '[ "$rc" -eq 3 ] && [ -z "$out" ] && said "line break"'
  end_repo="$tmp/ends/app
"
  ( mkdir -p "$end_repo" && cd "$end_repo" && git init -q . && echo one > a.txt && git add a.txt && git commit -q -m base ) || abort "repository whose path ends in a line break"
  run_in "$end_repo" preflight
  check "preflight: a main folder whose path ends in a line break is refused" eval '[ "$rc" -eq 3 ] && [ -z "$out" ] && said "line break"'
else
  skip "preflight: a main folder whose path holds a line break: this system has no such path"
  skip "preflight: a main folder whose path ends in a line break: this system has no such path"
fi

# --- create --------------------------------------------------------------------------
new_repo create
main_sha="$(sha "$repo" main)"
run_in "$repo" create feat
check "create: exit 0" [ "$rc" -eq 0 ]
check "create: sibling folder <repo>-<slug> exists" [ -d "$tmp/create/app-feat" ]
check "create: branch task/<slug> starts at the base" [ "$(sha "$repo" task/feat)" = "$main_sha" ]
check "create: reports branch, base, base sha and run name" \
  eval '[ "$(val BRANCH)" = task/feat ] && [ "$(val BASE)" = main ] && [ "$(val BASE_SHA)" = "$main_sha" ] && [ "$(val RUN_NAME)" = app-feat ]'
check "create: the folder is checked out on the task branch" on_branch "$tmp/create/app-feat" task/feat

run_in "$tmp/create/app-feat" create other
check "create: refused inside a task folder" [ "$rc" -eq 3 ]
run_in "$tmp/create/app-feat" preflight
check "preflight: a linked worktree is refused" eval '[ "$rc" -eq 3 ] && [ -z "$out" ] && said "linked worktree"'

git -C "$repo" branch task/taken || abort "branch task/taken"
run_in "$repo" create taken
check "create: existing branch refused, no folder made" eval '[ "$rc" -eq 3 ] && [ ! -e "$tmp/create/app-taken" ]'

mkdir -p "$tmp/create/app-occupied" || abort "mkdir app-occupied"
run_in "$repo" create occupied
check "create: existing folder refused, no branch made" eval '[ "$rc" -eq 3 ] && ! branch_exists "$repo" task/occupied'

make_link "$tmp/create/app-dangling" "$tmp/create/no-such-folder" 2>/dev/null
if [ -L "$tmp/create/app-dangling" ]; then
  run_in "$repo" create dangling
  check "create: a dangling link at the folder path is refused, no branch made" \
    eval '[ "$rc" -eq 3 ] && [ -L "$tmp/create/app-dangling" ] && ! branch_exists "$repo" task/dangling'
  rm -f "$tmp/create/app-dangling"
else
  skip "create: a dangling link at the folder path: this system cannot create one"
fi

for bad in Bad_Slug -lead trail- 'a b' ''; do
  run_in "$repo" create "$bad"
  check "create: invalid slug '$bad' refused" [ "$rc" -eq 2 ]
done
run_in "$repo" create aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
check "create: 41-character slug refused" [ "$rc" -eq 2 ]
# A range of letters follows the locale in some versions of bash: under a locale with
# other letters between a and z, a capital and an accented letter are still refused.
accented="$(printf 'caf\303\251')"
if [ "$(LC_ALL=en_US.UTF-8 locale charmap 2>/dev/null)" = UTF-8 ]; then
  for bad in B "$accented"; do
    out="$(cd "$repo" && LC_ALL=en_US.UTF-8 bash "$wt_sh" create "$bad" 2>"$tmp/stderr")"; rc=$?
    check "create: slug '$bad' refused under the locale en_US.UTF-8" eval '[ "$rc" -eq 2 ] && ! branch_exists "$repo" "task/$bad"'
  done
else
  skip "create: a slug with a capital under the locale en_US.UTF-8: this system has no such locale"
  skip "create: a slug with an accented letter under the locale en_US.UTF-8: this system has no such locale"
fi

# The base commit that the task's record names: an earlier commit of the base is taken,
# a commit that is not part of the base is not.
commit_file "$repo" later.txt later "later work" || abort "later commit"
run_in "$repo" create early "$main_sha"
check "create: starts from the commit given, an earlier one of the base" \
  eval '[ "$rc" -eq 0 ] && [ "$(sha "$repo" task/early)" = "$main_sha" ] && [ "$(val BASE_SHA)" = "$main_sha" ] && [ "$(val BASE)" = main ]'
{ git -C "$repo" switch -q -c side "$main_sha" && commit_file "$repo" side.txt side "side work" &&
  git -C "$repo" switch -q main; } || abort "side branch"
run_in "$repo" create offbase "$(sha "$repo" side)"
check "create: a commit that is not part of the base is refused, nothing made" \
  eval '[ "$rc" -eq 3 ] && [ ! -e "$tmp/create/app-offbase" ] && ! branch_exists "$repo" task/offbase'
run_in "$repo" create nocommit 0123456789abcdef
check "create: an id that names no commit is refused, nothing made" \
  eval '[ "$rc" -eq 3 ] && [ ! -e "$tmp/create/app-nocommit" ] && ! branch_exists "$repo" task/nocommit'
run_in "$repo" create notanid main
check "create: a base commit that is no id is a usage error" eval '[ "$rc" -eq 2 ] && [ ! -e "$tmp/create/app-notanid" ]'

git -C "$repo" branch dev || abort "branch dev"
git -C "$repo" tag dev "$main_sha" || abort "tag dev"
git -C "$repo" switch -q dev 2>/dev/null || git -C "$repo" switch -q refs/heads/dev 2>/dev/null || git -C "$repo" symbolic-ref HEAD refs/heads/dev || abort "switch to dev"
run_in "$repo" create fromdev
check "create: a tag with the base's name is ignored; the branch tip is used" \
  eval '[ "$rc" -eq 0 ] && [ "$(val BASE)" = dev ] && [ "$(sha "$repo" task/fromdev)" = "$(sha "$repo" refs/heads/dev)" ] && [ "$(sha "$repo" refs/heads/dev)" != "$(sha "$repo" refs/tags/dev)" ]'
git -C "$repo" tag -d dev > /dev/null || abort "delete tag dev"
git -C "$repo" switch -q main || abort "back to main"

git -C "$repo" update-ref refs/remotes/origin/main main &&
  git -C "$repo" config branch.main.remote origin && git -C "$repo" config branch.main.merge refs/heads/main &&
  git -C "$repo" config branch.autoSetupMerge inherit || abort "upstream setup"
run_in "$repo" create inherits
check "create: the task branch never takes the base's upstream" \
  eval '[ "$rc" -eq 0 ] && ! git -C "$repo" config --get branch.task/inherits.merge >/dev/null'
git -C "$repo" config --unset branch.autoSetupMerge && git -C "$repo" config --unset branch.main.remote &&
  git -C "$repo" config --unset branch.main.merge || abort "upstream teardown"

git -C "$repo" checkout -q --detach || abort "detach"
run_in "$repo" create detached
check "create: a detached HEAD is refused, no folder made" eval '[ "$rc" -eq 3 ] && [ ! -e "$tmp/create/app-detached" ]'
git -C "$repo" switch -q main || abort "back to main"

# --- copy-local ----------------------------------------------------------------------
# Copying is opt-in: without .worktreeinclude in the main folder, nothing is copied.
new_repo copy
run_in "$repo" create feat
task="$tmp/copy/app-feat"
list="$logs/copied-files.txt"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: without .worktreeinclude nothing is copied, not even a root .env file" \
  eval '[ "$rc" -eq 0 ] && [ "$(val INCLUDE)" = none ] && [ "$(val COPIED_COUNT)" = 0 ] && ! printf "%s" "$out" | grep -q ^COPIED= && [ ! -e "$task/.env.local" ]'
check "copy-local: without .worktreeinclude the list file is there and empty" eval '[ -f "$list" ] && [ ! -s "$list" ]'
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: copies the gitignored root .env file that .worktreeinclude lists" \
  eval '[ "$rc" -eq 0 ] && [ "$(val INCLUDE)" = .worktreeinclude ] && has_line COPIED=.env.local && [ "$(cat "$task/.env.local")" = SECRET=do-not-print ]'
check "copy-local: skips the tracked .env.template and counts one file" \
  eval '! has_line COPIED=.env.template && [ "$(val COPIED_COUNT)" = 1 ]'
check "copy-local: the list holds the copied file, one path on a line" [ "$(cat "$list")" = .env.local ]
check "copy-local: never prints file contents" eval '! printf "%s" "$out" | grep -q do-not-print'
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a complete copy is left alone" \
  eval '[ "$rc" -eq 0 ] && has_line COMPLETE=.env.local && [ "$(val COPIED_COUNT)" = 0 ] && [ "$(cat "$list")" = .env.local ]'
run_in "$repo" copy-local "$repo" "$list"
check "copy-local: the main folder as target refused" [ "$rc" -eq 3 ]
run_in "$repo" copy-local "$tmp/nogit" "$list"
check "copy-local: a folder outside git refused" [ "$rc" -eq 3 ]
run_in "$repo" copy-local "$task" "$logs/missing/copied-files.txt"
check "copy-local: a list file whose folder is missing is refused" [ "$rc" -eq 3 ]
run_in "$repo" copy-local "$task"
check "copy-local: without a list file: usage error" [ "$rc" -eq 2 ]
# The list names private files, and a review reads the repository's folders.
run_in "$repo" copy-local "$task" copied-files.txt
check "copy-local: a list file inside the main folder is refused, and none is written" \
  eval '[ "$rc" -eq 3 ] && [ ! -e "$repo/copied-files.txt" ]'
run_in "$repo" copy-local "$task" "$task/copied-files.txt"
check "copy-local: a list file inside the task folder is refused, and none is written" \
  eval '[ "$rc" -eq 3 ] && [ ! -e "$task/copied-files.txt" ]'
run_in "$repo" copy-local "$task" "$repo/.git/copied-files.txt"
check "copy-local: a list file inside the repository's git folder is refused, and none is written" \
  eval '[ "$rc" -eq 3 ] && [ ! -e "$repo/.git/copied-files.txt" ]'
run_in "$repo" copy-local "$task" b.txt
check "copy-local: a tracked file of the main folder given as the list is refused and stays as it was" \
  eval '[ "$rc" -eq 3 ] && said "must be outside" && [ -z "$(git -C "$repo" status --porcelain -- b.txt)" ] && [ "$(wc -l < "$repo/b.txt" | tr -d " ")" = 5 ]'
# The same folder under another spelling, where the file system ignores case.
if [ "$tmp/copy/APP" -ef "$repo" ]; then
  run_in "$repo" copy-local "$task" "$tmp/copy/APP/b.txt"
  check "copy-local: a list file inside the main folder, named in other capitals, is refused and stays as it was" \
    eval '[ "$rc" -eq 3 ] && said "must be outside" && [ -z "$(git -C "$repo" status --porcelain -- b.txt)" ] && [ "$(wc -l < "$repo/b.txt" | tr -d " ")" = 5 ]'
else
  skip "copy-local: a list file inside the main folder, named in other capitals: this file system tells the two apart"
fi

# Only a task's own folder takes copies: beside the main folder, on its task branch.
git -C "$task" checkout -q --detach || abort "detach the task folder"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a task folder that is no longer on its branch is refused" \
  eval '[ "$rc" -eq 3 ] && said "not on its branch"'
git -C "$task" switch -q task/feat || abort "back to the task branch"
git -C "$repo" worktree add -q -b other-work "$tmp/copy/elsewhere" || abort "another linked worktree"
run_in "$repo" copy-local "$tmp/copy/elsewhere" "$logs/elsewhere.txt"
check "copy-local: a linked worktree that is not a task's folder is refused, and nothing is copied or listed" \
  eval '[ "$rc" -eq 3 ] && [ ! -e "$tmp/copy/elsewhere/.env.local" ] && [ ! -e "$logs/elsewhere.txt" ]'
# Another task's folder and any other worktree are folders of the repository too.
run_in "$repo" create second
run_in "$repo" copy-local "$task" "$tmp/copy/app-second/copied-files.txt"
check "copy-local: a list file inside another task's folder is refused, and none is written" \
  eval '[ "$rc" -eq 3 ] && said "must be outside" && [ ! -e "$tmp/copy/app-second/copied-files.txt" ]'
run_in "$repo" copy-local "$task" "$tmp/copy/elsewhere/copied-files.txt"
check "copy-local: a list file inside another linked worktree is refused, and none is written" \
  eval '[ "$rc" -eq 3 ] && said "must be outside" && [ ! -e "$tmp/copy/elsewhere/copied-files.txt" ]'
# A list path that goes through a link into the task folder and then up with "..": the
# commands that write follow the link first, so the folder checked must be that one.
mkdir -p "$task/sub" || abort "a folder in the task folder"
if make_link "$logs/through" "$task/sub" 2>/dev/null && [ -L "$logs/through" ]; then
  run_in "$repo" copy-local "$task" "$logs/through/../copied-files.txt"
  check "copy-local: a list path that leads into the task folder through a link and \"..\" is refused, and none is written" \
    eval '[ "$rc" -eq 3 ] && said "must be outside" && [ ! -e "$task/copied-files.txt" ] && [ -z "$(ls -A "$task" | grep "^copied-files")" ]'
  rm -f "$logs/through"
else
  skip "copy-local: a list path that leads into the task folder through a link: this system cannot create a link"
fi
rmdir "$task/sub" 2>/dev/null
# The same for a worktree whose path holds a line break. Windows has no such path.
odd_tree="$tmp/copy/odd
tree"
if git -C "$repo" worktree add -q -b odd-work "$odd_tree" 2>/dev/null && [ -d "$odd_tree" ] &&
  [ "$(git -C "$odd_tree" rev-parse --show-toplevel | wc -l)" -gt 1 ]; then
  run_in "$repo" copy-local "$task" "$odd_tree/copied-files.txt"
  check "copy-local: a list file inside a worktree whose path holds a line break is refused, and none is written" \
    eval '[ "$rc" -eq 3 ] && said "must be outside" && [ ! -e "$odd_tree/copied-files.txt" ]'
else
  skip "copy-local: a list file inside a worktree whose path holds a line break: this system has no such path"
fi

# An earlier list whose last line has no line break: its entry stays one entry.
printf '.env.local' > "$logs/unended.txt" || abort "a list without a last line break"
run_in "$repo" copy-local "$task" "$logs/unended.txt"
check "copy-local: a list whose last line has no line break keeps that entry as it is" \
  eval '[ "$rc" -eq 0 ] && [ "$(cat "$logs/unended.txt")" = .env.local ]'

# A copy that is cut short: the mkdir stand-in lets one copy through and fails before
# the next one begins.
new_repo cut
echo 'OTHER=do-not-print' > "$repo/.env.other" || abort "second local file"
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/cut/app-feat"
list="$logs/copied-files.txt"
rm -f "$tmp/mkdir-called"
run_with "$tmp/bin-mkdir-once" "$repo" copy-local "$task" "$list"
copied_now="$(ls -A "$task" | grep -c -E '^\.env\.(local|other)$')"
check "copy-local cut short after one file: exits 5 with one file copied" eval '[ "$rc" -eq 5 ] && [ "$copied_now" -eq 1 ]'
check "copy-local cut short after one file: both planned files are in the list" \
  [ "$(cat "$list")" = ".env.local
.env.other" ]
run_in "$repo" copy-local "$task" "$list"
check "copy-local run again: the complete copy is left alone and the missing one is copied" \
  eval '[ "$rc" -eq 0 ] && [ "$(val COPIED_COUNT)" = 1 ] && [ "$(printf "%s\n" "$out" | grep -c "^COMPLETE=")" -eq 1 ] && cmp -s "$repo/.env.local" "$task/.env.local" && cmp -s "$repo/.env.other" "$task/.env.other"'

# A copy cut short inside a file leaves a destination that differs from its source.
printf 'OTH' > "$task/.env.other" || abort "partial copy"
echo 'THIRD=do-not-print' > "$repo/.env.third" || abort "third local file"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a destination that differs stops it and is named" \
  eval '[ "$rc" -eq 3 ] && has_line DIFFERENT=.env.other && ! has_line DIFFERENT=.env.local'
check "copy-local: a destination that differs is not written over, and nothing else is copied or listed" \
  eval '[ "$(cat "$task/.env.other")" = OTH ] && [ ! -e "$task/.env.third" ] && ! grep -qxF .env.third "$list"'
run_in "$repo" copy-local "$task" "$list" --keep .env.other
check "copy-local --keep: the named destination stays as it is, and the rest is copied" \
  eval '[ "$rc" -eq 0 ] && has_line KEPT=.env.other && [ "$(cat "$task/.env.other")" = OTH ] && has_line COPIED=.env.third && cmp -s "$repo/.env.third" "$task/.env.third"'
check "copy-local --keep: the kept file stays in the list" \
  [ "$(cat "$list")" = ".env.local
.env.other
.env.third" ]
rm -f "$task/.env.other" || abort "remove the partial copy"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: once the differing destination is removed, the file is copied" \
  eval '[ "$rc" -eq 0 ] && has_line COPIED=.env.other && cmp -s "$repo/.env.other" "$task/.env.other"'
run_in "$repo" copy-local "$task" "$list" --keep
check "copy-local: --keep without a path: usage error" [ "$rc" -eq 2 ]

# What an earlier run listed is looked at again, also when a rule no longer names it: a
# copy that was cut short must not pass because .worktreeinclude changed since.
printf '.env.local\n' > "$repo/.worktreeinclude" || abort "narrower worktreeinclude"
printf 'OTH' > "$task/.env.other" || abort "partial copy"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a listed destination that differs stops it, though no rule names the file any more" \
  eval '[ "$rc" -eq 3 ] && has_line DIFFERENT=.env.other && [ "$(cat "$task/.env.other")" = OTH ]'
cp "$repo/.env.other" "$task/.env.other" && rm -f "$repo/.env.third" || abort "source gone"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a listed destination whose source is gone stops it and is named" \
  eval '[ "$rc" -eq 3 ] && has_line DIFFERENT=.env.third && ! has_line DIFFERENT=.env.other && [ -f "$task/.env.third" ]'
run_in "$repo" copy-local "$task" "$list" --keep .env.third
check "copy-local --keep: goes on, and the list keeps every file an earlier run listed" \
  eval '[ "$rc" -eq 0 ] && [ -f "$task/.env.third" ] && [ "$(cat "$list")" = ".env.local
.env.other
.env.third" ]'

# What the list names and the task folder lacks is copied, also when no rule names it
# any more: the list is the plan. What can no longer be copied stops the run.
rm -f "$task/.env.other" || abort "remove a copy"
run_in "$repo" copy-local "$task" "$list" --keep .env.third
check "copy-local: a listed file that is missing and can still be copied is copied, though no rule names it" \
  eval '[ "$rc" -eq 0 ] && has_line COPIED=.env.other && cmp -s "$repo/.env.other" "$task/.env.other"'
rm -f "$task/.env.other" "$task/.env.third" || abort "remove two copies"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a listed file that is missing and whose source is gone stops it and is named, and nothing is copied" \
  eval '[ "$rc" -eq 3 ] && has_line UNAVAILABLE=.env.third && [ ! -e "$task/.env.third" ] && [ ! -e "$task/.env.other" ]'
run_in "$repo" copy-local "$task" "$list" --keep .env.third --keep .env.other
check "copy-local --keep: a file that cannot be copied is left out, and one that can is copied, not kept" \
  eval '[ "$rc" -eq 0 ] && has_line WITHOUT=.env.third && has_line COPIED=.env.other && ! has_line KEPT=.env.other && [ -f "$task/.env.other" ]'

# A destination that cannot be read was not found to differ: the comparison failed.
if chmod 000 "$task/.env.other" 2>/dev/null && [ "$(id -u 2>/dev/null)" != 0 ] && ! cat "$task/.env.other" > /dev/null 2>&1; then
  run_in "$repo" copy-local "$task" "$list" --keep .env.third
  chmod 644 "$task/.env.other"
  check "copy-local: a destination that cannot be read gives exit 5, not a file that differs" \
    eval '[ "$rc" -eq 5 ] && said "cannot compare" && ! has_line DIFFERENT=.env.other'
else
  chmod 644 "$task/.env.other" 2>/dev/null
  skip "copy-local: a destination that cannot be read: this system lets the file be read anyway"
fi

# A list that cannot be read stops the run: a new one written over it would lose the
# record of what was copied.
if chmod 000 "$list" 2>/dev/null && [ "$(id -u 2>/dev/null)" != 0 ] && ! cat "$list" > /dev/null 2>&1; then
  run_in "$repo" copy-local "$task" "$list" --keep .env.third
  chmod 644 "$list"
  check "copy-local: a list that cannot be read stops it, and the list keeps what it held" \
    eval '[ "$rc" -eq 5 ] && [ "$(cat "$list")" = ".env.local
.env.other
.env.third" ]'
else
  chmod 644 "$list" 2>/dev/null
  skip "copy-local: a list that cannot be read: this system lets the file be read anyway"
fi

# A name with a line break cannot be a line of the list. Windows has no such name.
new_repo linebreak
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/linebreak/app-feat"
list="$logs/copied-files.txt"
broken_name=".env
x"
if { printf 'x\n' > "$repo/$broken_name"; } 2>/dev/null &&
  git -C "$repo" ls-files --others --ignored --exclude-standard | grep -q 'env\\nx'; then
  run_in "$repo" copy-local "$task" "$list"
  check "copy-local: a file to copy with a line break in its name is named" \
    eval '[ "$rc" -eq 3 ] && has_line "LINE_BREAK=.env\\nx" && said "line break"'
  check "copy-local: with such a name nothing is copied and no list is written" \
    eval '[ ! -e "$task/.env.local" ] && [ ! -e "$list" ] && [ "$(val COPIED_COUNT)" = "" ]'
else
  skip "copy-local: a file to copy with a line break in its name: this system has no such name"
  skip "copy-local: with such a name nothing is copied: this system has no such name"
fi

# A name that starts as a pattern with options does: it is a name. Windows has no colon
# in a file name.
new_repo colonname
{ printf '*.secret\n' >> "$repo/.gitignore" && git -C "$repo" commit -qam "ignore secrets" &&
  printf '*.secret\n' > "$repo/.worktreeinclude"; } || abort "secret rules"
run_in "$repo" create feat
task="$tmp/colonname/app-feat"
list="$logs/copied-files.txt"
odd=':(example)x.secret'
if { printf 'x\n' > "$repo/$odd"; } 2>/dev/null &&
  git -C "$repo" ls-files --others --ignored --exclude-standard | grep -qF "$odd"; then
  run_in "$repo" copy-local "$task" "$list"
  check "copy-local: a file whose name starts like a pattern with options is copied as a name" \
    eval '[ "$rc" -eq 0 ] && has_line "COPIED=$odd" && [ -f "$task/$odd" ] && grep -qxF "$odd" "$list"'
else
  skip "copy-local: a file whose name starts like a pattern with options: this system has no such name"
fi

# A path that the task's branch tracks, with no file there: a copy would put the local
# file into a tracked one.
new_repo trackedthere
mkdir -p "$repo/config" && echo '{"local":true}' > "$repo/config/local.json" &&
  printf 'config/local.json\n' > "$repo/.worktreeinclude" || abort "local file"
run_in "$repo" create feat
task="$tmp/trackedthere/app-feat"
list="$logs/copied-files.txt"
{ mkdir -p "$task/config" && echo tracked > "$task/config/local.json" && git -C "$task" add -f config/local.json &&
  git -C "$task" commit -q -m "the task's branch tracks the path" && rm -f "$task/config/local.json"; } || abort "tracked in the task folder"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a path that the task's branch tracks is reported TRACKED, and not copied or listed" \
  eval '[ "$rc" -eq 0 ] && has_line TRACKED=config/local.json && [ ! -e "$task/config/local.json" ] && ! grep -qxF config/local.json "$list"'

# A deletion that is staged takes the path out of the index, and the task's commit
# still tracks it.
git -C "$task" rm -q --cached config/local.json 2>/dev/null || abort "stage the deletion"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a path whose deletion the task has staged is still reported TRACKED, and not copied" \
  eval '[ "$rc" -eq 0 ] && has_line TRACKED=config/local.json && [ ! -e "$task/config/local.json" ]'

# A file in the task folder where the copy needs a folder.
new_repo fileparent
mkdir -p "$repo/config" && echo '{"local":true}' > "$repo/config/local.json" &&
  printf 'config/local.json\n.env*\n' > "$repo/.worktreeinclude" || abort "local files"
run_in "$repo" create feat
task="$tmp/fileparent/app-feat"
list="$logs/copied-files.txt"
echo "a file, not a folder" > "$task/config" || abort "a file named config"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a file where the copy needs a folder is reported as refused, before anything is listed or copied there" \
  eval '[ "$rc" -eq 0 ] && has_line REFUSED=config/local.json && has_line COPIED=.env.local && ! grep -qxF config/local.json "$list" && [ "$(cat "$task/config")" = "a file, not a folder" ]'

# A mount point in the task folder where a copy would go: the copy would land in what
# is mounted there.
new_repo copymount
mkdir -p "$repo/config" "$tmp/copymount/elsewhere" && echo '{"local":true}' > "$repo/config/local.json" &&
  printf 'config/local.json\n.env*\n' > "$repo/.worktreeinclude" || abort "local files"
run_in "$repo" create feat
task="$tmp/copymount/app-feat"
list="$logs/copied-files.txt"
mkdir -p "$task/config" || abort "a folder to mount on"
mounted=""
if unshare -rm true 2>/dev/null; then
  out="$(cd "$repo" && unshare -rm bash -c 'mount --bind "$1" "$2" && bash "$3" copy-local "$4" "$5"' _ \
    "$tmp/copymount/elsewhere" "$task/config" "$wt_sh" "$task" "$list" 2>"$tmp/stderr")"; rc=$?
  mounted=yes
elif [ -r /proc/self/mountinfo ] && sudo -n true 2>/dev/null && sudo -n mount --bind "$tmp/copymount/elsewhere" "$task/config" 2>/dev/null; then
  run_in "$repo" copy-local "$task" "$list"
  sudo -n umount "$task/config" || abort "unmount the folder"
  mounted=yes
fi
if [ -n "$mounted" ]; then
  check "copy-local: a mount point in the task folder above a destination is refused, and nothing lands behind it" \
    eval '[ "$rc" -eq 0 ] && has_line REFUSED=config/local.json && has_line COPIED=.env.local && [ -z "$(ls -A "$tmp/copymount/elsewhere")" ] && ! grep -qxF config/local.json "$list"'
else
  skip "copy-local: a mount point in the task folder: this system gives the test no way to mount a folder"
fi

# A destination that appears between the plan and the copy is not written over.
new_repo appears
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/appears/app-feat"
list="$logs/copied-files.txt"
APPEAR_FILE="$task/.env.local" run_with "$tmp/bin-mkdir-appears" "$repo" copy-local "$task" "$list"
check "copy-local: a destination that appeared after the plan is left as it is and named" \
  eval '[ "$rc" -eq 5 ] && has_line APPEARED=.env.local && [ "$(cat "$task/.env.local")" = "edited by the task" ]'
# A folder that appears there: nothing is written into it.
new_repo appearsdir
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/appearsdir/app-feat"
list="$logs/copied-files.txt"
APPEAR_DIR="$task/.env.local" run_with "$tmp/bin-mkdir-appears" "$repo" copy-local "$task" "$list"
check "copy-local: a folder that appeared at a destination after the plan is left empty and named" \
  eval '[ "$rc" -eq 5 ] && has_line APPEARED=.env.local && [ -d "$task/.env.local" ] && [ -z "$(ls -A "$task/.env.local")" ]'

# A copy that wrote every byte and then failed is no copy: its file goes again, so that
# a later run copies anew.
new_repo copylate
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/copylate/app-feat"
list="$logs/copied-files.txt"
run_with "$tmp/bin-cat-late" "$repo" copy-local "$task" "$list"
check "copy-local: a copy that fails after its last byte exits 5 and is not reported as copied" \
  eval '[ "$rc" -eq 5 ] && ! has_line COPIED=.env.local && [ "$(cat "$list")" = .env.local ]'
run_in "$repo" copy-local "$task" "$list"
check "copy-local: the next run finds every byte there and takes the copy for complete" \
  eval '[ "$rc" -eq 0 ] && has_line COMPLETE=.env.local && cmp -s "$repo/.env.local" "$task/.env.local"'
# A copy that fails inside a file leaves what it wrote: the next run stops and names it.
new_repo copyinside
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/copyinside/app-feat"
list="$logs/copied-files.txt"
rm -f "$tmp/cat-called"
: > "$tmp/cat-called"
run_with "$tmp/bin-cat-once" "$repo" copy-local "$task" "$list"
check "copy-local: a copy that fails inside a file exits 5 and leaves the file as far as it was written" \
  eval '[ "$rc" -eq 5 ] && ! has_line COPIED=.env.local && [ -f "$task/.env.local" ] && [ ! -s "$task/.env.local" ]'
run_in "$repo" copy-local "$task" "$list"
check "copy-local: the next run finds that destination different, names it, and does not write over it" \
  eval '[ "$rc" -eq 3 ] && has_line DIFFERENT=.env.local && [ ! -s "$task/.env.local" ]'
# The file is replaced while it is written, as an editor that saves by replacing does:
# the copy writes through the file it opened, so the new file is not written to.
new_repo copyreplaced
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/copyreplaced/app-feat"
list="$logs/copied-files.txt"
REPLACE="$task/.env.local" run_with "$tmp/bin-cat-replaced" "$repo" copy-local "$task" "$list"
if [ "$(cat "$task/.env.local" 2>/dev/null)" = "edited meanwhile" ] || [ "$rc" -eq 5 ]; then
  check "copy-local: a file that takes the copy's place while it is written is not written to, and is named" \
    eval '[ "$rc" -eq 5 ] && has_line APPEARED=.env.local && ! has_line COPIED=.env.local && [ "$(cat "$task/.env.local")" = "edited meanwhile" ]'
else
  skip "copy-local: a file that takes the copy's place while it is written: this system does not let an open file be replaced"
fi
check "copy-local: no lock is left beside the list, after a run that failed and after one that went well" [ ! -e "$list.lock" ]

# One run at a time for a list: a second one finds the lock beside the list and stops
# before it reads the list.
new_repo copylock
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/copylock/app-feat"
list="$logs/copied-files.txt"
sleep 300 &
copier=$!
mkdir "$list.lock" && printf 'holder: task new\noperation: copy-local\ntime: 2026-01-01T00:00:00Z\npid: %s\n' "$copier" > "$list.lock/holder" || abort "hold the copy lock"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a second run for the same list stops at the lock, and copies and lists nothing" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_OPERATION)" = copy-local ] && [ "$(val LOCK_HOLDER_RUNS)" = yes ] && [ ! -e "$task/.env.local" ] && [ ! -e "$list" ] && [ -f "$list.lock/holder" ]'
kill "$copier" 2>/dev/null
wait "$copier" 2>/dev/null
rm -r "$list.lock" || abort "release the copy lock"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: once the lock is gone the run goes on, and leaves no lock of its own" \
  eval '[ "$rc" -eq 0 ] && has_line COPIED=.env.local && [ ! -e "$list.lock" ]'

# A copy of a task's folder at the task's place, while git registers the worktree
# elsewhere: the copy still names the worktree, and is not it.
new_repo stalecopy
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/stalecopy/app-feat"
list="$logs/copied-files.txt"
if cp -R "$task" "$tmp/stalecopy/kept-copy" && git -C "$repo" worktree move "$task" "$tmp/stalecopy/moved" 2>/dev/null &&
  mv "$tmp/stalecopy/kept-copy" "$task"; then
  run_in "$repo" copy-local "$task" "$list"
  check "copy-local: a copy of the task's folder, where git registers the worktree elsewhere, is refused" \
    eval '[ "$rc" -eq 3 ] && said "registers no worktree" && [ ! -e "$task/.env.local" ] && [ ! -e "$list" ]'
else
  skip "copy-local: a copy of the task's folder: this system could not move the worktree"
fi

# The same where the file system ignores case: the task's branch tracks the path in
# other capitals.
new_repo trackedcase
mkdir -p "$repo/config" && echo '{"local":true}' > "$repo/config/local.json" &&
  printf 'config/local.json\n' > "$repo/.worktreeinclude" || abort "local file"
run_in "$repo" create feat
task="$tmp/trackedcase/app-feat"
list="$logs/copied-files.txt"
if [ "$(git -C "$task" config --type=bool --get core.ignorecase || true)" = true ]; then
  { mkdir -p "$task/config" && echo tracked > "$task/config/LOCAL.JSON" && git -C "$task" add -f config/LOCAL.JSON &&
    git -C "$task" commit -q -m "the task's branch tracks the path in capitals" && rm -f "$task/config/LOCAL.JSON"; } || abort "tracked in capitals"
  run_in "$repo" copy-local "$task" "$list"
  check "copy-local: a path that the task's branch tracks in other capitals is reported TRACKED, and not copied" \
    eval '[ "$rc" -eq 0 ] && has_line TRACKED=config/local.json && [ ! -e "$task/config/local.json" ]'
else
  skip "copy-local: a path that the task's branch tracks in other capitals: this file system tells the two apart"
fi

# A folder whose name starts with a hyphen is a folder, not an option.
new_repo hyphen
mkdir -p "$repo/-cfg" && echo 'HYPHEN=do-not-print' > "$repo/-cfg/.env.x" &&
  printf '.env*\n' > "$repo/.worktreeinclude" || abort "a folder named with a hyphen"
run_in "$repo" create feat
task="$tmp/hyphen/app-feat"
list="$logs/copied-files.txt"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a file in a folder whose name starts with a hyphen is copied" \
  eval '[ "$rc" -eq 0 ] && has_line COPIED=-cfg/.env.x && cmp -s "$repo/-cfg/.env.x" "$task/-cfg/.env.x"'

# An error of git's ignore check is no answer: nothing is copied and no list is written.
new_repo ignorefails
printf '.env*\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/ignorefails/app-feat"
list="$logs/copied-files.txt"
run_with "$tmp/bin-nocheckignore" "$repo" copy-local "$task" "$list"
check "copy-local: a failing ignore check exits 5, copies nothing, and writes no list" \
  eval '[ "$rc" -eq 5 ] && said "check-ignore failed" && [ ! -e "$task/.env.local" ] && [ ! -e "$list" ]'
run_in "$repo" copy-local "$task" "$list" --keep .env.local
check "copy-local --keep: a file that is not there yet is copied, not reported as kept" \
  eval '[ "$rc" -eq 0 ] && has_line COPIED=.env.local && ! has_line KEPT=.env.local && [ -f "$task/.env.local" ]'

# A file behind a link among the source's parent folders is outside the main folder.
new_repo sourcelink
mkdir -p "$tmp/sourcelink/elsewhere" && echo 'OUTSIDE=do-not-print' > "$tmp/sourcelink/elsewhere/.env.outside" &&
  printf '.env*\n' > "$repo/.worktreeinclude" || abort "a folder elsewhere"
run_in "$repo" create feat
task="$tmp/sourcelink/app-feat"
list="$logs/copied-files.txt"
if make_link "$repo/shared" "$tmp/sourcelink/elsewhere" 2>/dev/null && [ -L "$repo/shared" ]; then
  run_in "$repo" copy-local "$task" "$list"
  check "copy-local: a file behind a link among the source's parent folders is not copied or listed" \
    eval '[ "$rc" -eq 0 ] && [ ! -e "$task/shared/.env.outside" ] && ! grep -q "^shared/" "$list" && has_line COPIED=.env.local'
  if git -C "$repo" ls-files --others --ignored --exclude-from="$repo/.worktreeinclude" | grep -q '^shared/'; then
    check "copy-local: such a file is reported as refused" has_line REFUSED=shared/.env.outside
  else
    skip "copy-local: a file behind a link reported as refused: git lists no file behind a link here"
  fi
else
  skip "copy-local: a file behind a link among the source's parent folders: this system cannot create a link"
  skip "copy-local: a file behind a link reported as refused: this system cannot create a link"
fi

# An unexpected failure (here of the copy) exits 5, not the failing command's code.
new_repo copyfail
printf '.env.local\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
run_with "$tmp/bin-nocat" "$repo" copy-local "$tmp/copyfail/app-feat" "$logs/copied-files.txt"
check "copy-local: an unexpected failure exits 5 with a message" \
  eval '[ "$rc" -eq 5 ] && said "unexpected failure"'

# The task folder's own ignore rules do not cover the local file: copying it would expose it.
new_repo notignored
printf '.env.local\n' > "$repo/.worktreeinclude" || abort "worktreeinclude"
run_in "$repo" create feat
task="$tmp/notignored/app-feat"
list="$logs/copied-files.txt"
printf 'node_modules/\n' > "$task/.gitignore" || abort "other ignore rules"
run_in "$repo" copy-local "$task" "$list"
check "copy-local: a file the task folder would not ignore is reported NOT_IGNORED and not copied" \
  eval '[ "$rc" -eq 0 ] && has_line NOT_IGNORED=.env.local && [ ! -e "$task/.env.local" ] && ! grep -qxF .env.local "$list"'

new_repo include
mkdir -p "$repo/config" || abort "mkdir config"
echo '{"local":true}' > "$repo/config/local.json"
echo notes > "$repo/notes.txt"
printf 'config/local.json\nnotes.txt\n' > "$repo/.worktreeinclude"
run_in "$repo" create feat
task="$tmp/include/app-feat"
list="$logs/copied-files.txt"
run_in "$repo" copy-local "$task" "$list"
check ".worktreeinclude: copies a listed gitignored file" eval 'has_line COPIED=config/local.json && [ -f "$task/config/local.json" ]'
check ".worktreeinclude: a listed file git does not ignore is not copied" eval '! has_line COPIED=notes.txt && [ ! -e "$task/notes.txt" ]'
check ".worktreeinclude: an unlisted .env file is not copied" eval '! has_line COPIED=.env.local && [ ! -e "$task/.env.local" ]'
check ".worktreeinclude: the list names the path from the folder's root" [ "$(cat "$list")" = config/local.json ]

run_in "$repo" create feat2
task2="$tmp/include/app-feat2"
list2="$logs/copied-files-2.txt"
run_with "$tmp/bin-nolsfiles" "$repo" copy-local "$task2" "$list2"
check "copy-local: a failed listing exits 5, copies nothing, and writes no list" \
  eval '[ "$rc" -eq 5 ] && ! printf "%s" "$out" | grep -q ^COPIED= && [ ! -e "$task2/config/local.json" ] && [ ! -e "$list2" ]'
mkdir -p "$tmp/include/elsewhere" || abort "mkdir elsewhere"
if make_link "$task2/config" "$tmp/include/elsewhere" 2>/dev/null && [ -L "$task2/config" ]; then
  run_in "$repo" copy-local "$task2" "$list2"
  check "copy-local: a link among the destination's parent folders is refused" \
    eval '[ "$rc" -eq 0 ] && has_line REFUSED=config/local.json && [ ! -e "$tmp/include/elsewhere/local.json" ]'
  rm -f "$task2/config" || abort "remove config link"
else
  skip "copy-local: a link among the destination's parent folders: this system cannot create one"
fi
mkdir -p "$task2/config" && make_link "$task2/config/local.json" "$tmp/include/elsewhere/missing.json" 2>/dev/null
if [ -L "$task2/config/local.json" ]; then
  run_in "$repo" copy-local "$task2" "$list2"
  check "copy-local: a link at the destination stops it, and nothing is written through" \
    eval '[ "$rc" -eq 3 ] && has_line DIFFERENT=config/local.json && [ ! -e "$tmp/include/elsewhere/missing.json" ]'
else
  skip "copy-local: a link at the destination: this system cannot create one"
fi

# --- hash ----------------------------------------------------------------------------
new_repo hash
run_in "$repo" create feat
task="$tmp/hash/app-feat"
run_in "$task" hash src/a.txt b.txt
check "hash: one HASH line per file, the hash of its bytes" \
  eval '[ "$rc" -eq 0 ] && has_line "HASH=$(git -C "$task" hash-object --no-filters src/a.txt) src/a.txt" && has_line "HASH=$(git -C "$task" hash-object --no-filters b.txt) b.txt"'
locked="$(val HASH)"
echo changed >> "$task/src/a.txt"
run_in "$task" hash src/a.txt b.txt
check "hash: a locked test that changed gets another hash" \
  eval '[ "$rc" -eq 0 ] && [ "$(val HASH)" != "$locked" ] && has_line "HASH=$(git -C "$task" hash-object b.txt) b.txt"'
# A deleted locked test is a change to report, not a failure to read.
rm -f "$task/src/a.txt" || abort "remove a locked test"
run_in "$task" hash src/a.txt b.txt
check "hash: a locked test that went missing prints HASH=missing, and the others are still hashed" \
  eval '[ "$rc" -eq 0 ] && has_line "HASH=missing src/a.txt" && has_line "HASH=$(git -C "$task" hash-object b.txt) b.txt"'
run_in "$task" hash src
check "hash: a path that exists but cannot be hashed still exits 5" [ "$rc" -eq 5 ]
# Two files that git would store as one are two files to whoever runs them.
printf 'locked.sh text eol=lf\n' > "$task/.gitattributes" && printf 'echo one\n' > "$task/locked.sh" || abort "a test with LF"
run_in "$task" hash locked.sh
with_lf="$(val HASH)"
printf 'echo one\r\n' > "$task/locked.sh" || abort "the test with CRLF"
run_in "$task" hash locked.sh
check "hash: a locked test whose line ends changed gets another hash, though git would store it alike" \
  eval '[ "$rc" -eq 0 ] && [ -n "$with_lf" ] && [ "$(val HASH)" != "$with_lf" ]'
run_in "$task" hash
check "hash: without a file: usage error" [ "$rc" -eq 2 ]
# A record is one line, so a name with a line break has none.
run_in "$task" hash b.txt "no
such"
check "hash: a name with a line break is refused, and no record is printed" eval '[ "$rc" -eq 3 ] && [ -z "$out" ] && said "line break"'
# A link where a locked test was, to a file with the same bytes: the test is no longer
# the file that was locked.
cp "$task/b.txt" "$task/same-bytes.txt" || abort "a file with the same bytes"
if rm -f "$task/b.txt" && ln -s same-bytes.txt "$task/b.txt" 2>/dev/null && [ -L "$task/b.txt" ]; then
  run_in "$task" hash b.txt
  check "hash: a link where a locked test was is refused, though it points to the same bytes" \
    eval '[ "$rc" -eq 5 ] && [ -z "$out" ] && said "not a plain file"'
else
  skip "hash: a link where a locked test was: this system cannot create a link"
fi
rm -f "$task/b.txt" && cp "$task/same-bytes.txt" "$task/b.txt" || abort "put the test back"
# A named pipe where a locked test was: reading it would wait for a writer for good.
# The run is given twenty seconds, and a run that still waits then is ended.
if mkfifo "$task/pipe.test" 2>/dev/null && [ -p "$task/pipe.test" ]; then
  rm -f "$tmp/pipe.rc"
  ( cd "$task" && bash "$wt_sh" hash b.txt pipe.test > "$tmp/pipe.out" 2> "$tmp/stderr"; echo "$?" > "$tmp/pipe.rc" ) &
  piped=$!
  waited=0
  while [ ! -s "$tmp/pipe.rc" ] && [ "$waited" -lt 20 ]; do
    sleep 1
    waited=$((waited + 1))
  done
  if [ -s "$tmp/pipe.rc" ]; then
    rc="$(cat "$tmp/pipe.rc")"
  else
    rc=waited
    kill "$piped" 2>/dev/null
    # A writer lets the read that still waits come to its end.
    ( : > "$task/pipe.test" ) 2>/dev/null &
  fi
  wait "$piped" 2>/dev/null
  out="$(cat "$tmp/pipe.out" 2>/dev/null)"
  check "hash: a named pipe is refused at once, with exit 5, and is not read" eval '[ "$rc" = 5 ] && said "not a plain file"'
  rm -f "$task/pipe.test"
else
  skip "hash: a named pipe: this system cannot make one"
fi

# --- switch --------------------------------------------------------------------------
new_repo switch
run_in "$repo" switch
check "switch: without a branch dev it is refused" eval '[ "$rc" -eq 3 ] && on_branch "$repo" main'
with_dev
run_in "$repo" switch
check "switch: the main folder moves to dev" \
  eval '[ "$rc" -eq 0 ] && [ "$(val SWITCHED)" = dev ] && [ "$(val FROM)" = main ] && on_branch "$repo" dev && [ "$(val HEAD_SHA)" = "$(sha "$repo" refs/heads/dev)" ] && [ "$(cat "$repo/src/a.txt")" = two ]'
check "switch: the merge lock is gone afterwards" [ ! -e "$(lock_of "$repo")" ]
run_in "$repo" switch
check "switch: on dev already it is refused" eval '[ "$rc" -eq 3 ] && on_branch "$repo" dev'
run_in "$repo" switch now
check "switch: with an argument: usage error" [ "$rc" -eq 2 ]
run_in "$tmp/switch/app" create feat
run_in "$tmp/switch/app-feat" switch
check "switch: refused inside a task folder" eval '[ "$rc" -eq 3 ] && on_branch "$tmp/switch/app-feat" task/feat'

new_repo switchdirty
with_dev
echo edited >> "$repo/b.txt"
run_in "$repo" switch
check "switch: an uncommitted change in the main folder stops it" \
  eval '[ "$rc" -eq 3 ] && on_branch "$repo" main && [ "$(tail -n 1 "$repo/b.txt")" = edited ] && [ ! -e "$(lock_of "$repo")" ]'

# Git treats an ignored file as expendable: a plain switch replaces the only copy.
new_repo switchignored
{ git -C "$repo" switch -q -c dev && mkdir -p "$repo/config" && echo tracked > "$repo/config/local.json" &&
  git -C "$repo" add -f config/local.json && git -C "$repo" commit -q -m "dev tracks the file" &&
  git -C "$repo" switch -q main; } || abort "dev tracks an ignored path"
mkdir -p "$repo/config" && echo only-copy > "$repo/config/local.json" || abort "ignored file"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the ignored file shows in git status"
run_in "$repo" switch
check "switch: an ignored file at a path dev tracks stops it and is named" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=config/local.json && on_branch "$repo" main'
check "switch: that ignored file stays as it was, and the lock is gone" \
  eval '[ "$(cat "$repo/config/local.json")" = only-copy ] && [ ! -e "$(lock_of "$repo")" ]'

# A tracked file whose bytes git does not store: with these attributes git stores the
# line ends as LF, so the same text with CRLF on disk, once added, shows as unchanged.
new_repo switchbytes
{ printf 'crlf.txt text eol=lf\nsame.txt text eol=lf\n' > "$repo/.gitattributes" && printf 'one\ntwo\n' > "$repo/crlf.txt" &&
  printf 'one\ntwo\n' > "$repo/same.txt" && git -C "$repo" add -A && git -C "$repo" commit -q -m "two text files" &&
  git -C "$repo" switch -q -c dev && printf 'one\ntwo\nthree\n' > "$repo/crlf.txt" &&
  git -C "$repo" commit -qam "dev has another version of crlf.txt" && git -C "$repo" switch -q main; } || abort "attributes"
printf 'one\r\ntwo\r\n' > "$repo/crlf.txt" && printf 'one\r\ntwo\r\n' > "$repo/same.txt" &&
  git -C "$repo" add crlf.txt same.txt 2>/dev/null || abort "CRLF on disk"
if [ -z "$(git -C "$repo" status --porcelain)" ]; then
  run_in "$repo" switch
  check "switch: a tracked file with bytes git does not store, of which dev has another version, stops it" \
    eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=crlf.txt && ! has_line LOCAL_BYTES=same.txt && on_branch "$repo" main'
  check "switch: that file keeps its bytes" [ "$(od -c "$repo/crlf.txt" | grep -c '\\r')" -gt 0 ]
  # A file that dev has the same version of is not touched by the switch, so it does not stop it.
  printf 'one\ntwo\n' > "$repo/crlf.txt" && git -C "$repo" add crlf.txt || abort "restore crlf.txt"
  [ -z "$(git -C "$repo" status --porcelain)" ] || abort "crlf.txt shows as changed"
  run_in "$repo" switch
  check "switch: such bytes in a file that dev has the same version of do not stop it, and stay" \
    eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && [ "$(od -c "$repo/same.txt" | grep -c "\\\\r")" -gt 0 ]'
else
  skip "switch: a tracked file with bytes git does not store: git shows the file as changed here"
  skip "switch: that file keeps its bytes: git shows the file as changed here"
  skip "switch: such bytes in a file that dev has the same version of: git shows the file as changed here"
fi

# An edit that a flag hides from git's status.
new_repo switchflag
with_dev
git -C "$repo" update-index --assume-unchanged src/a.txt && echo hidden-edit > "$repo/src/a.txt" || abort "assume-unchanged"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the flagged edit shows in git status"
run_in "$repo" switch
check "switch: an edit hidden by assume-unchanged in a file dev changes stops it, and the edit stays" \
  eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=src/a.txt && on_branch "$repo" main && [ "$(cat "$repo/src/a.txt")" = hidden-edit ]'

# A file that a sparse checkout leaves out is not on disk, so nothing there can be lost.
new_repo switchsparse
with_dev
git -C "$repo" update-index --skip-worktree src/a.txt && rm -f "$repo/src/a.txt" || abort "skip-worktree"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the file left out shows in git status"
run_in "$repo" switch
check "switch: a file that dev changes and that a sparse checkout left out does not stop it" \
  eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev'

# A sparse checkout whose rules changed and were not applied yet: a switch would apply
# them to every path, and delete a file outside the paths that differ, with bytes that
# git does not store. A main folder with a sparse checkout is refused.
new_repo switchsparserules
{ mkdir -p "$repo/keep" && printf 'keep/crlf.txt text eol=lf\n' > "$repo/.gitattributes" &&
  printf 'one\ntwo\n' > "$repo/keep/crlf.txt" && git -C "$repo" add -A && git -C "$repo" commit -q -m "a text file in a folder"; } || abort "a text file"
with_dev
sparse="$(git -C "$repo" rev-parse --path-format=absolute --git-path info/sparse-checkout)"
{ printf 'one\r\ntwo\r\n' > "$repo/keep/crlf.txt" && git -C "$repo" add keep/crlf.txt 2>/dev/null &&
  git -C "$repo" config core.sparseCheckout true && mkdir -p "$(dirname "$sparse")" && printf '/*\n' > "$sparse" &&
  git -C "$repo" read-tree -mu HEAD && printf '/*\n!/keep/\n' > "$sparse"; } || abort "a sparse checkout whose rules are not applied"
if [ -z "$(git -C "$repo" status --porcelain)" ] && [ "$(od -c "$repo/keep/crlf.txt" | grep -c '\\r')" -gt 0 ]; then
  run_in "$repo" switch
  check "switch: a main folder with a sparse checkout is refused, and a file outside the paths that differ keeps its bytes" \
    eval '[ "$rc" -eq 3 ] && said "sparse checkout" && on_branch "$repo" main && [ "$(od -c "$repo/keep/crlf.txt" | grep -c "\\\\r")" -gt 0 ]'
else
  skip "switch: a main folder with a sparse checkout: git shows the file as changed here"
fi

# Files git does not track where dev adds a path: at it, below it, and above it.
new_repo switchway
{ printf 'cache/\ngen\n' >> "$repo/.gitignore" && git -C "$repo" commit -qam "more ignore rules" &&
  git -C "$repo" switch -q -c dev && echo dev > "$repo/dev.txt" && echo file > "$repo/cache" && mkdir -p "$repo/gen" &&
  echo x > "$repo/gen/x.txt" && git -C "$repo" add -f dev.txt cache gen/x.txt && git -C "$repo" commit -q -m "dev adds paths" &&
  git -C "$repo" switch -q main; } || abort "dev adds paths"
echo mine > "$repo/dev.txt" || abort "untracked file"
run_in "$repo" switch
check "switch: an untracked file at a path dev adds stops it and stays" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=dev.txt && on_branch "$repo" main && [ "$(cat "$repo/dev.txt")" = mine ]'
rm -f "$repo/dev.txt" && mkdir -p "$repo/cache" && echo keep > "$repo/cache/keep.bin" || abort "ignored folder"
run_in "$repo" switch
check "switch: an ignored file below a path dev adds as a file stops it and stays" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=cache/keep.bin && on_branch "$repo" main && [ "$(cat "$repo/cache/keep.bin")" = keep ]'
rm -rf "$repo/cache" && echo keep > "$repo/gen" || abort "ignored file"
run_in "$repo" switch
check "switch: an ignored file where dev needs a folder stops it and stays" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=gen && on_branch "$repo" main && [ "$(cat "$repo/gen")" = keep ]'
rm -f "$repo/gen" || abort "remove gen"
run_in "$repo" switch
check "switch: with those files out of the way it goes on" eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && [ -f "$repo/gen/x.txt" ]'

# A file that becomes a folder, and a folder that becomes a file, with nothing untracked there.
new_repo switchshape
{ mkdir -p "$repo/tree" && echo leaf > "$repo/tree/leaf.txt" && echo flat > "$repo/flat" && git -C "$repo" add -A &&
  git -C "$repo" commit -q -m "a folder and a file" && git -C "$repo" switch -q -c dev &&
  git -C "$repo" rm -q -r tree flat && echo now-a-file > "$repo/tree" && mkdir -p "$repo/flat" && echo now-a-folder > "$repo/flat/in.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "shapes swapped" && git -C "$repo" switch -q main; } || abort "shapes"
run_in "$repo" switch
check "switch: a file that dev makes a folder, and a folder that dev makes a file, are switched" \
  eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && [ "$(cat "$repo/tree")" = now-a-file ] && [ "$(cat "$repo/flat/in.txt")" = now-a-folder ]'

# A git switch that fails. One that refused and changed nothing is a refusal; one that
# failed after it wrote is not reported as "nothing switched".
new_repo switchrefused
with_dev
run_with "$tmp/bin-noswitch" "$repo" switch
check "switch: a git switch that refuses and changes nothing is a refusal" \
  eval '[ "$rc" -eq 3 ] && on_branch "$repo" main && said "git refused" && [ ! -e "$(lock_of "$repo")" ]'
run_with "$tmp/bin-halfswitch" "$repo" switch
check "switch: a git switch that fails after it changed the files exits 5 and says so" \
  eval '[ "$rc" -eq 5 ] && said "changed the main folder" && ! said "nothing switched" && [ ! -e "$(lock_of "$repo")" ]'

# A filter that must run and fails on a file dev adds, after git wrote another file that
# dev adds, or made a folder for the file: git stops, and status shows neither.
new_repo switchpartial
{ printf 'new2.txt filter=boom\nnewdir/** filter=boom\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes &&
  git -C "$repo" commit -q -m "attributes" && git -C "$repo" config filter.boom.clean cat &&
  git -C "$repo" switch -q -c dev && echo one > "$repo/new1.txt" && echo two > "$repo/new2.txt" &&
  git -C "$repo" add new1.txt new2.txt && git -C "$repo" commit -q -m "dev adds two files" &&
  git -C "$repo" switch -q -c devdir main && mkdir -p "$repo/newdir" && echo three > "$repo/newdir/x.txt" &&
  git -C "$repo" add newdir/x.txt && git -C "$repo" commit -q -m "a file in a new folder" && git -C "$repo" switch -q main &&
  git -C "$repo" config filter.boom.smudge false && git -C "$repo" config filter.boom.required true; } || abort "a filter that fails on a file dev adds"
{ [ ! -e "$repo/new1.txt" ] && [ ! -e "$repo/newdir" ] && [ -z "$(git -C "$repo" status --porcelain)" ]; } || abort "the files dev adds are there"
run_in "$repo" switch
check "switch: a git switch that fails after it wrote a file dev adds exits 5, not 3" \
  eval '[ "$rc" -eq 5 ] && said "changed the main folder" && ! said "nothing switched" && on_branch "$repo" main && [ -f "$repo/new1.txt" ] && [ ! -e "$(lock_of "$repo")" ]'
rm -f "$repo/new1.txt" && git -C "$repo" branch -f dev devdir || abort "dev adds a file in a new folder"
run_in "$repo" switch
check "switch: a git switch that fails after it made a folder for a file dev adds exits 5, not 3" \
  eval '[ "$rc" -eq 5 ] && said "changed the main folder" && on_branch "$repo" main && [ -d "$repo/newdir" ] && [ ! -e "$(lock_of "$repo")" ]'
# The same filter fails after git rewrote a file that dev changes and that is marked
# assume-unchanged: status does not look at such a file, the comparison of bytes does.
new_repo switchhidden
{ printf 'zz.txt filter=boom\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes &&
  git -C "$repo" commit -q -m "attributes" && git -C "$repo" config filter.boom.clean cat &&
  git -C "$repo" switch -q -c dev && echo changed > "$repo/b.txt" && echo zz > "$repo/zz.txt" &&
  git -C "$repo" add b.txt zz.txt && git -C "$repo" commit -q -m "dev changes b.txt and adds zz.txt" &&
  git -C "$repo" switch -q main && git -C "$repo" config filter.boom.smudge false &&
  git -C "$repo" config filter.boom.required true && git -C "$repo" update-index --assume-unchanged b.txt; } || abort "a flagged file and a failing filter"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the flagged file shows in git status"
run_in "$repo" switch
check "switch: a git switch that fails after it rewrote a file marked assume-unchanged exits 5, not 3" \
  eval '[ "$rc" -eq 5 ] && said "changed the main folder" && on_branch "$repo" main && [ "$(cat "$repo/b.txt")" = changed ] && [ ! -e "$(lock_of "$repo")" ]'
# The same filter fails after git deleted a file that dev deletes and that is marked
# skip-worktree while it is on disk: only a file that was absent may be absent after.
new_repo switchskipped
{ printf 'zz.txt filter=boom\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes &&
  git -C "$repo" commit -q -m "attributes" && git -C "$repo" config filter.boom.clean cat &&
  git -C "$repo" switch -q -c dev && git -C "$repo" rm -q b.txt && echo zz > "$repo/zz.txt" &&
  git -C "$repo" add zz.txt && git -C "$repo" commit -q -m "dev deletes b.txt and adds zz.txt" &&
  git -C "$repo" switch -q main && git -C "$repo" config filter.boom.smudge false &&
  git -C "$repo" config filter.boom.required true && git -C "$repo" update-index --skip-worktree b.txt; } || abort "a flagged file and a failing filter"
{ [ -f "$repo/b.txt" ] && [ -z "$(git -C "$repo" status --porcelain)" ]; } || abort "the flagged file is not as it should be"
run_in "$repo" switch
check "switch: a git switch that fails after it deleted a file marked skip-worktree exits 5, not 3" \
  eval '[ "$rc" -eq 5 ] && said "changed the main folder" && on_branch "$repo" main && [ ! -e "$repo/b.txt" ] && [ ! -e "$(lock_of "$repo")" ]'

# Git warns and goes on when it cannot delete a file that dev deletes: the switch says
# so, and the main folder is on dev. A file that dev renames in case only is switched.
new_repo switchkept
{ commit_file "$repo" gone.txt "held open" "a file dev deletes" && git -C "$repo" switch -q -c dev &&
  git -C "$repo" rm -q gone.txt && git -C "$repo" commit -q -m "dev deletes it" && git -C "$repo" switch -q main; } || abort "a file dev deletes"
KEEP=gone.txt run_with "$tmp/bin-keepdeleted" "$repo" switch
check "switch: a file that git could not delete exits 5 and is named, with the main folder on dev" \
  eval '[ "$rc" -eq 5 ] && has_line NOT_DELETED=gone.txt && on_branch "$repo" dev && [ -f "$repo/gone.txt" ] && [ ! -e "$(lock_of "$repo")" ]'
new_repo switchcase
{ commit_file "$repo" Case.txt same "a file in capitals" && git -C "$repo" switch -q -c dev &&
  git -C "$repo" mv Case.txt case.txt && git -C "$repo" commit -q -m "dev renames it in case only" &&
  git -C "$repo" switch -q main; } || abort "a rename in case only"
run_in "$repo" switch
check "switch: a file that dev renames in case only is switched" \
  eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && [ "$(git -C "$repo" ls-files -- case.txt)" = case.txt ]'
# A folder that dev makes a link to a folder that holds a file of the same name: the
# deleted file's path leads through the new link, and is not a file left behind. Where
# git writes no links, the link is a plain file, and the case passes as a control.
new_repo switchtolink
{ mkdir -p "$repo/shared" "$repo/dir" && echo shared > "$repo/shared/file" && echo own > "$repo/dir/file" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "two folders" && git -C "$repo" switch -q -c dev &&
  git -C "$repo" rm -q -r dir && blob="$(printf 'shared' | git -C "$repo" hash-object -w --stdin)" &&
  git -C "$repo" update-index --add --cacheinfo "120000,$blob,dir" && git -C "$repo" commit -q -m "dir is a link now" &&
  git -C "$repo" checkout -q -- dir && git -C "$repo" switch -q main; } || abort "a folder that dev makes a link"
{ [ -f "$repo/dir/file" ] && [ -z "$(git -C "$repo" status --porcelain)" ]; } || abort "the folder is not back"
run_in "$repo" switch
check "switch: a folder that dev makes a link to a folder with a file of the same name is switched" \
  eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && ! has_line NOT_DELETED=dir/file'

# A folder above a path the switch writes that leads out of the main folder: a link to
# a folder elsewhere that holds the same files, which git for Windows reads through, and
# a mount point. Git would write into the folder elsewhere.
new_repo switchout
with_dev
mkdir -p "$tmp/switchout/elsewhere" && cp "$repo/src/a.txt" "$tmp/switchout/elsewhere/a.txt" || abort "a folder elsewhere"
if rm -rf "$repo/src" && make_link "$repo/src" "$tmp/switchout/elsewhere" 2>/dev/null && [ -L "$repo/src" ] &&
  [ -z "$(git -C "$repo" status --porcelain)" ]; then
  run_in "$repo" switch
  check "switch: a link to a folder elsewhere above a path it writes stops it, and the file there stays" \
    eval '[ "$rc" -eq 3 ] && has_line THROUGH_LINK=src && on_branch "$repo" main && [ "$(cat "$tmp/switchout/elsewhere/a.txt")" = one ]'
else
  skip "switch: a link to a folder elsewhere above a path it writes: git shows the link as a change here"
fi
new_repo switchmount
with_dev
mkdir -p "$tmp/switchmount/elsewhere" && cp "$repo/src/a.txt" "$tmp/switchmount/elsewhere/a.txt" || abort "a folder elsewhere"
mounted=""
if unshare -rm true 2>/dev/null; then
  # A mount of its own for this one run: it goes when the run ends.
  out="$(cd "$repo" && unshare -rm bash -c 'mount --bind "$1" src && bash "$2" switch' _ "$tmp/switchmount/elsewhere" "$wt_sh" 2>"$tmp/stderr")"; rc=$?
  mounted=yes
elif [ -r /proc/self/mountinfo ] && sudo -n true 2>/dev/null && sudo -n mount --bind "$tmp/switchmount/elsewhere" "$repo/src" 2>/dev/null; then
  run_in "$repo" switch
  sudo -n umount "$repo/src" || abort "unmount the folder"
  mounted=yes
fi
if [ -n "$mounted" ]; then
  check "switch: a mount point above a path it writes stops it, and the file behind it stays" \
    eval '[ "$rc" -eq 3 ] && has_line MOUNT_POINT=src && [ "$(cat "$tmp/switchmount/elsewhere/a.txt")" = one ]'
else
  skip "switch: a mount point above a path it writes: this system gives the test no way to mount a folder"
fi

# A folder with a line break in its name above a path the switch writes: the list of
# mount points holds one path on a line and cannot say whether it is one.
new_repo switchbreak
odd_dir="odd
name"
if mkdir -p "$repo/$odd_dir" 2>/dev/null && echo one > "$repo/$odd_dir/f.txt" &&
  git -C "$repo" add -A 2>/dev/null && git -C "$repo" ls-files | grep -q 'odd\\nname'; then
  { git -C "$repo" commit -q -m "a folder with a line break" && git -C "$repo" switch -q -c dev &&
    echo two > "$repo/$odd_dir/f.txt" && git -C "$repo" commit -qam "dev changes the file there" &&
    git -C "$repo" switch -q main; } || abort "a folder with a line break"
  run_in "$repo" switch
  check "switch: a folder with a line break in its name above a path it writes stops it" \
    eval '[ "$rc" -eq 3 ] && has_line "LINE_BREAK=odd\\nname" && on_branch "$repo" main'
else
  skip "switch: a folder with a line break in its name: this system has no such name"
fi

# A filter that must run and fails: git cannot say what it would write out, which is
# an error, not a file that differs.
new_repo switchfilter
{ printf 'f.txt filter=boom\n' > "$repo/.gitattributes" && echo one > "$repo/f.txt" && git -C "$repo" add -A &&
  git -C "$repo" commit -q -m "a file with a filter" && git -C "$repo" switch -q -c dev && echo two > "$repo/f.txt" &&
  git -C "$repo" commit -qam "dev changes it" && git -C "$repo" switch -q main &&
  git -C "$repo" config filter.boom.clean cat && git -C "$repo" config filter.boom.smudge false &&
  git -C "$repo" config filter.boom.required true; } || abort "a failing filter"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the filtered file shows as changed"
run_in "$repo" switch
check "switch: a filter that fails gives exit 5, not a file that differs" \
  eval '[ "$rc" -eq 5 ] && said "could not write out" && ! has_line LOCAL_BYTES=f.txt && on_branch "$repo" main && [ ! -e "$(lock_of "$repo")" ]'

# The branch dev moves while the switch is at work, by a git command that knows nothing
# of the lock. Moved after its paths were compared, nothing is switched. Moved in the
# moment of the switch, the main folder is at a commit whose paths were not compared,
# and the run says so.
new_repo switchmoves
{ printf 'keep.txt text eol=lf\n' > "$repo/.gitattributes" && printf 'one\ntwo\n' > "$repo/keep.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "a text file"; } || abort "a text file"
with_dev
dev_was="$(sha "$repo" refs/heads/dev)"
{ git -C "$repo" switch -q -c ahead dev && commit_file "$repo" ahead.txt ahead "one commit more" &&
  printf 'one\ntwo\nthree\n' > "$repo/keep.txt" && git -C "$repo" commit -qam "the commit ahead changes keep.txt" &&
  git -C "$repo" switch -q main; } || abort "a commit ahead of dev"
# Bytes git does not store, in a file that dev leaves alone and the commit ahead changes.
printf 'one\r\ntwo\r\n' > "$repo/keep.txt" && git -C "$repo" add keep.txt 2>/dev/null || abort "CRLF on disk"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "keep.txt shows as changed"
RACE_TO="$(sha "$repo" refs/heads/ahead)" run_with "$tmp/bin-devmoves-early" "$repo" switch
check "switch: dev moved after its paths were compared: nothing is switched" \
  eval '[ "$rc" -eq 3 ] && said "moved while" && on_branch "$repo" main && [ ! -e "$repo/dev.txt" ] && [ ! -e "$(lock_of "$repo")" ]'
git -C "$repo" update-ref refs/heads/dev "$dev_was" || abort "put dev back"
RACE_TO="$(sha "$repo" refs/heads/ahead)" run_with "$tmp/bin-devmoves-late" "$repo" switch
check "switch: dev moved in the moment of the switch: exit 5, and the main folder holds the commit that was checked" \
  eval '[ "$rc" -eq 5 ] && said "moved while the switch ran" && [ "$(sha "$repo" HEAD)" = "$dev_was" ] && [ ! -e "$repo/ahead.txt" ] && [ ! -e "$(lock_of "$repo")" ]'
check "switch: the bytes that the commit dev moved to would have replaced are still there" \
  [ "$(od -c "$repo/keep.txt" | grep -c '\\r')" -gt 0 ]
# dev checked out in another worktree: git would refuse the switch, and so does this one.
new_repo switchelsewhere
with_dev
git -C "$repo" worktree add -q "$tmp/switchelsewhere/on-dev" dev || abort "dev in another worktree"
run_in "$repo" switch
check "switch: dev checked out in another worktree stops it" \
  eval '[ "$rc" -eq 3 ] && said "another worktree" && on_branch "$repo" main && [ ! -e "$(lock_of "$repo")" ]'

# dev in use by another worktree whose HEAD is detached: by a rebase of dev that stopped
# at a conflict, with either backend; by a bisect that started from dev; and by a rebase
# that will update dev. A rebase of another branch leaves dev free.
for backend in merge apply; do
  new_repo "switchrebase$backend"
  with_dev
  wt="$tmp/switchrebase$backend/on-dev"
  { git -C "$repo" switch -q -c other && commit_file "$repo" src/a.txt three "other edit" &&
    git -C "$repo" switch -q main && git -C "$repo" worktree add -q "$wt" dev; } || abort "a worktree on dev"
  git -C "$wt" rebase "--$backend" other > /dev/null 2>&1
  if [ ! -d "$(git -C "$wt" rev-parse --path-format=absolute --git-path "rebase-$backend")" ]; then
    [ "$backend" = apply ] || abort "the rebase in the other worktree did not stop"
    skip "switch: dev in a rebase that stopped in another worktree (apply backend): this git did not stop there"
    continue
  fi
  run_in "$repo" switch
  check "switch: dev in a rebase that stopped in another worktree ($backend backend) stops it" \
    eval '[ "$rc" -eq 3 ] && said "in a rebase or a bisect" && on_branch "$repo" main && [ ! -e "$(lock_of "$repo")" ]'
done
new_repo switchbisect
with_dev
wt="$tmp/switchbisect/on-dev"
{ git -C "$repo" worktree add -q "$wt" dev && commit_file "$wt" more.txt one "more work" &&
  commit_file "$wt" more.txt two "still more work" && git -C "$wt" bisect start dev main > /dev/null 2>&1; } || abort "a bisect from dev"
! git -C "$wt" symbolic-ref -q HEAD > /dev/null || abort "the bisect left HEAD on a branch"
run_in "$repo" switch
check "switch: a bisect in another worktree that started from dev stops it" \
  eval '[ "$rc" -eq 3 ] && said "in a rebase or a bisect" && on_branch "$repo" main && [ ! -e "$(lock_of "$repo")" ]'
# rebase --update-refs came with git 2.38, and switch needs 2.36 or newer. The help
# names it --update-refs or --[no-]update-refs.
case "$(git rebase -h 2>&1)" in
  *update-refs*)
    new_repo switchupdaterefs
    with_dev
    wt="$tmp/switchupdaterefs/stack"
    { git -C "$repo" switch -q -c other && commit_file "$repo" src/a.txt three "other edit" &&
      git -C "$repo" switch -q main && git -C "$repo" worktree add -q -b stack "$wt" dev &&
      commit_file "$wt" stack.txt stack "work stacked on dev"; } || abort "a branch stacked on dev"
    git -C "$wt" rebase --update-refs other > /dev/null 2>&1
    grep -qxF refs/heads/dev "$(git -C "$wt" rev-parse --path-format=absolute --git-path rebase-merge/update-refs)" 2>/dev/null ||
      abort "the rebase of the stacked branch did not stop with dev to update"
    run_in "$repo" switch
    check "switch: a rebase in another worktree that will update dev stops it" \
      eval '[ "$rc" -eq 3 ] && said "in a rebase or a bisect" && on_branch "$repo" main && [ ! -e "$(lock_of "$repo")" ]'
    ;;
  *) skip "switch: a rebase in another worktree that will update dev: this git has no rebase --update-refs" ;;
esac
new_repo switchrebaseother
with_dev
wt="$tmp/switchrebaseother/on-side"
{ git -C "$repo" switch -q -c other && commit_file "$repo" b.txt other "other edit" &&
  git -C "$repo" switch -q -c side main && commit_file "$repo" b.txt side "side edit" &&
  git -C "$repo" switch -q main && git -C "$repo" worktree add -q "$wt" side; } || abort "a worktree on another branch"
git -C "$wt" rebase other > /dev/null 2>&1
[ -d "$(git -C "$wt" rev-parse --path-format=absolute --git-path rebase-merge)" ] || abort "the rebase of the other branch did not stop"
run_in "$repo" switch
check "switch: a rebase of another branch in another worktree does not stop it" eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev'

# A folder whose name starts with a hyphen, among the paths dev adds.
new_repo switchhyphen
{ git -C "$repo" switch -q -c dev && mkdir -p "$repo/-dir" && echo new > "$repo/-dir/new.txt" && git -C "$repo" add -A &&
  git -C "$repo" commit -q -m "dev adds a folder named with a hyphen" && git -C "$repo" switch -q main; } || abort "a folder named with a hyphen"
run_in "$repo" switch
check "switch: a folder whose name starts with a hyphen, which dev adds, is switched" \
  eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && [ -f "$repo/-dir/new.txt" ]'

# A signal that arrives right after the lock was made, before the script has taken note
# of it: the lock goes with the run all the same.
new_repo switchsignal
with_dev
run_with "$tmp/bin-termlock" "$repo" switch
check "switch: stopped by a signal right after it made the lock, it removes the lock" \
  eval '[ "$rc" -ne 0 ] && [ ! -e "$(lock_of "$repo")" ] && on_branch "$repo" main'

# The lock was there at one look and gone at the next: the switch tries again.
new_repo switchhandoff
with_dev
rm -f "$tmp/mkdir-refused"
run_with "$tmp/bin-mkdir-later" "$repo" switch
check "switch: a lock that its holder let go between two looks is taken at the next try" \
  eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && [ ! -e "$(lock_of "$repo")" ]'

# A lock that cannot be removed blocks the next command, so the run is not a success.
new_repo switchstuck
with_dev
run_with "$tmp/bin-normdir" "$repo" switch
check "switch: a lock that cannot be removed makes the run exit 5 and is named" \
  eval '[ "$rc" -eq 5 ] && said "could not remove the lock" && [ -d "$(lock_of "$repo")" ]'
check "switch: the lock that stays still names its holder" \
  eval 'grep -qx "operation: switch" "$(lock_of "$repo")/holder" && grep -q "^pid: [0-9]" "$(lock_of "$repo")/holder"'
rm -r "$(lock_of "$repo")" || abort "remove the lock that stayed"

# A link whose destination gained a line break at its end, with a flag that hides the
# change from git's status. Windows has neither such a link nor such a name.
new_repo switchlinkend
ended="target
"
if ln -s target "$repo/alink" 2>/dev/null && [ -L "$repo/alink" ] &&
  [ "$(git -C "$repo" config --type=bool --get core.symlinks || echo true)" != false ] &&
  git -C "$repo" add alink && git -C "$repo" commit -q -m "a link" && git -C "$repo" switch -q -c dev &&
  rm "$repo/alink" && ln -s other "$repo/alink" && git -C "$repo" commit -qam "the link points elsewhere" &&
  git -C "$repo" switch -q main && rm "$repo/alink" && ln -s "$ended" "$repo/alink" 2>/dev/null &&
  git -C "$repo" update-index --assume-unchanged alink && [ -z "$(git -C "$repo" status --porcelain)" ]; then
  run_in "$repo" switch
  check "switch: a link whose destination gained a line break at its end, hidden by a flag, stops it" \
    eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=alink && on_branch "$repo" main'
else
  skip "switch: a link whose destination gained a line break at its end: this system has no such link"
fi

# A link whose destination differs between the branches. Where git cannot make links, it
# writes one out as a plain file with the link's text, and that file is what is expected.
new_repo switchlink
{ blob="$(printf 'src/a.txt' | git -C "$repo" hash-object -w --stdin)" &&
  git -C "$repo" update-index --add --cacheinfo "120000,$blob,alink" && git -C "$repo" commit -q -m "a link" &&
  git -C "$repo" checkout -q -- alink && git -C "$repo" switch -q -c dev &&
  blob="$(printf 'b.txt' | git -C "$repo" hash-object -w --stdin)" &&
  git -C "$repo" update-index --cacheinfo "120000,$blob,alink" && git -C "$repo" commit -q -m "the link points elsewhere" &&
  git -C "$repo" checkout -q -- alink && git -C "$repo" switch -q main; } || abort "link"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the link shows as changed"
run_in "$repo" switch
check "switch: a link whose destination dev changes is switched" eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev'

# A submodule entry: its checkout is a repository of its own.
new_repo switchmodule
{ git -C "$repo" switch -q -c dev &&
  git -C "$repo" update-index --add --cacheinfo "160000,$(sha "$repo" HEAD),vendor/lib" &&
  git -C "$repo" commit -q -m "a submodule entry" && git -C "$repo" switch -q main; } 2>/dev/null || abort "submodule entry"
run_in "$repo" switch
check "switch: a submodule entry that dev adds stops it" \
  eval '[ "$rc" -eq 3 ] && has_line SUBMODULE=vendor/lib && on_branch "$repo" main'

# The merge lock. A stand-in holds it as a merge would: a folder with a holder file that
# names a process.
new_repo switchlock
with_dev
lock="$(lock_of "$repo")"
sleep 300 &
holder=$!
hold_lock() { mkdir "$lock" && printf 'holder: task 20260101-000000-other\noperation: %s\ntime: 2026-01-01T00:00:00Z\npid: %s\n' "$1" "$2" > "$lock/holder" || abort "hold the lock"; }
hold_lock merge "$holder"
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=1 bash "$wt_sh" switch 2>"$tmp/stderr")"; rc=$?
check "switch: a lock that stays held stops it, and nothing is switched" \
  eval '[ "$rc" -eq 3 ] && on_branch "$repo" main && [ "$(val LOCK_OPERATION)" = merge ] && [ "$(val LOCK_HOLDER_RUNS)" = yes ] && [ "$(val LOCK_PID)" = "$holder" ]'
check "switch: the held lock is left alone, and no command to remove it is named" \
  eval '[ -f "$lock/holder" ] && ! said "rm -r"'

# While the switch waits, the holder puts a file where dev tracks one, as a merge could:
# the checks run under the lock, after the wait.
git -C "$repo" switch -q dev && mkdir -p "$repo/config" && echo tracked > "$repo/config/local.json" && git -C "$repo" add -f config/local.json &&
  git -C "$repo" commit -q -m "dev tracks the file" && git -C "$repo" switch -q main || abort "dev tracks an ignored path"
( cd "$repo" && WORKTREE_LOCK_WAIT=60 bash "$wt_sh" switch > "$tmp/waiting.out" 2> "$tmp/waiting.err"; echo "$?" > "$tmp/waiting.rc" ) &
waiter=$!
sleep 3
check "switch: while the lock is held it waits, and the main folder stays on its branch" \
  eval '[ ! -e "$tmp/waiting.rc" ] && on_branch "$repo" main'
mkdir -p "$repo/config" && echo only-copy > "$repo/config/local.json" || abort "ignored file"
rm -r "$lock" || abort "release the lock"
wait "$waiter"
out="$(cat "$tmp/waiting.out")"; rc="$(cat "$tmp/waiting.rc")"; cp "$tmp/waiting.err" "$tmp/stderr"
check "switch: after the wait it checks again under the lock, and stops at what appeared meanwhile" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=config/local.json && on_branch "$repo" main && [ "$(cat "$repo/config/local.json")" = only-copy ] && [ ! -e "$lock" ]'

rm -f "$repo/config/local.json" "$tmp/waiting.rc" || abort "remove the ignored file"
hold_lock merge "$holder"
( cd "$repo" && WORKTREE_LOCK_WAIT=60 bash "$wt_sh" switch > "$tmp/waiting.out" 2> "$tmp/waiting.err"; echo "$?" > "$tmp/waiting.rc" ) &
waiter=$!
sleep 3
rm -r "$lock" || abort "release the lock"
wait "$waiter"
out="$(cat "$tmp/waiting.out")"; rc="$(cat "$tmp/waiting.rc")"; cp "$tmp/waiting.err" "$tmp/stderr"
check "switch: once the lock is free it goes on" eval '[ "$rc" -eq 0 ] && on_branch "$repo" dev && [ ! -e "$lock" ]'
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null

# A lock that a switch left behind: its script has ended, and a switch has no journal.
git -C "$repo" switch -q main || abort "back to main"
true &
gone=$!
wait "$gone"
hold_lock switch "$gone"
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=0 bash "$wt_sh" switch 2>"$tmp/stderr")"; rc=$?
check "switch: a lock left by a switch whose script ended is reported as that, and left alone" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_HOLDER_RUNS)" = no ] && [ "$(val LOCK_OPERATION)" = switch ] && ! said "rm -r" && [ -f "$lock/holder" ] && on_branch "$repo" main'
rm -r "$lock" || abort "remove the lock"
mkdir "$lock" || abort "a lock without a holder file"
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=0 bash "$wt_sh" switch 2>"$tmp/stderr")"; rc=$?
check "switch: a lock without a holder file is left alone, and no command to remove it is named" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_HOLDER_RUNS)" = unknown ] && ! said "rm -r" && [ -d "$lock" ] && on_branch "$repo" main'
rmdir "$lock" || abort "remove the lock"
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=soon bash "$wt_sh" switch 2>"$tmp/stderr")"; rc=$?
check "switch: a wait that is no number: usage error" eval '[ "$rc" -eq 2 ] && on_branch "$repo" main && [ ! -e "$lock" ]'

# --- safety of this test -------------------------------------------------------------
# Run from inside another repository when no temp folder can be created, this test must
# stop before writing anything. A failing mktemp stand-in simulates that. The nested
# run is marked, so a run that does get a temp folder never nests a second time.
if [ -n "${WORKTREE_TEST_NESTED:-}" ]; then
  pass "no temp folder: safety case skipped inside a nested run"
else
  victim="$tmp/victim"
  mkdir -p "$victim" || abort "mkdir victim"
  ( cd "$victim" && git init -q . && echo original > keep.txt && git add keep.txt && git commit -q -m victim ) || abort "victim repository"
  head_before="$(sha "$victim" HEAD)"
  ( cd "$victim" && WORKTREE_TEST_NESTED=1 PATH="$tmp/bin-nomktemp:$PATH" bash "$here/worktree.test.sh" ) > /dev/null 2>&1
  rc=$?
  out=""
  check "no temp folder: stops without touching the current repository" \
    eval '[ "$rc" -ne 0 ] && [ "$(sha "$victim" HEAD)" = "$head_before" ] && [ -z "$(git -C "$victim" status --porcelain)" ] && [ -z "$(git -C "$victim" branch --list "task/*")" ]'
fi

if [ "$fails" -ne 0 ]; then
  echo "$fails failed"
  exit 1
elif [ "$skips" -ne 0 ]; then
  echo "all passed, $skips skipped"
else
  echo "all passed"
fi
