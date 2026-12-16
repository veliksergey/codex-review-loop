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
# A git whose listing of files it does not track passes over a folder it could not open,
# with the warning and the exit code 0 that git gives then.
mkdir -p "$tmp/bin-lswarn" || abort "stand-in folder"
cat > "$tmp/bin-lswarn/git" <<EOF || abort "warning stand-in"
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = --others ]; then
    "$real_git" "\$@" || exit \$?
    echo "warning: could not open directory 'node_modules/lib/': Permission denied" >&2
    exit 0
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin-lswarn/git" || abort "chmod warning stand-in"
# A git for the merge's cases. What it does at read-tree is chosen by $READ_TREE: refuse
# without writing; write $HALF_PATH from $HALF_BLOB and fail; update, then leave $KEEP in
# place as a file git could not delete, with the bytes of $KEEP_BLOB or others; update,
# then put HEAD on the branch other; update, then send the script a TERM signal; wait at
# read-tree until $tmp/go exists; meet an index.lock at the first call only; write every
# file and not the index, and fail (files); or kill the script with signal 9, after
# writing $HALF_PATH (crash) or every file (crash-files). With $READ_TREE_BACK, the first
# read-tree runs as $READ_TREE says and the later ones, the way back, as it says, until
# $tmp/read-tree-seen is removed. $UPDATE_REF runs before the merge's update-ref, and
# $ON_STATUS before its last git status. Both see $git_real and $dir.
mkdir -p "$tmp/bin-merge" || abort "stand-in folder"
cat > "$tmp/bin-merge/git" <<EOF || abort "merge stand-in"
#!/usr/bin/env bash
git_real="$real_git"
dir=. prev=""
for a in "\$@"; do
  [ "\$prev" = -C ] && dir="\$a"
  prev="\$a"
done
for a in "\$@"; do
  case "\$a" in
    read-tree)
      mode="\${READ_TREE:-}"
      if [ -n "\${READ_TREE_BACK:-}" ]; then
        if [ -e "$tmp/read-tree-seen" ]; then mode="\$READ_TREE_BACK"; else : > "$tmp/read-tree-seen"; fi
      fi
      case "\$mode" in
        refuse) echo "fatal: refused before writing" >&2; exit 128 ;;
        half) "\$git_real" -C "\$dir" cat-file blob "\$HALF_BLOB" > "\$dir/\$HALF_PATH"; echo "error: stopped halfway" >&2; exit 128 ;;
        keep)
          "\$git_real" "\$@" || exit \$?
          if [ -n "\${KEEP_BLOB:-}" ]; then "\$git_real" -C "\$dir" cat-file blob "\$KEEP_BLOB" > "\$dir/\$KEEP"; else printf 'held open\n' > "\$dir/\$KEEP"; fi
          exit 0
          ;;
        files)
          cp "\$dir/.git/index" "$tmp/index-aside" && "\$git_real" "\$@" && cp "$tmp/index-aside" "\$dir/.git/index" || exit 99
          echo "error: stopped after the files" >&2
          exit 128
          ;;
        crash)
          if [ -n "\${HALF_DELETE:-}" ]; then rm -f "\$dir/\$HALF_DELETE"; fi
          if [ -n "\${HALF_PATH:-}" ]; then "\$git_real" -C "\$dir" cat-file blob "\$HALF_BLOB" > "\$dir/\$HALF_PATH"; fi
          kill -9 "\$PPID"
          exit 1
          ;;
        crash-files)
          cp "\$dir/.git/index" "$tmp/index-aside" && "\$git_real" "\$@" && cp "$tmp/index-aside" "\$dir/.git/index" || exit 99
          kill -9 "\$PPID"
          exit 1
          ;;
        leave) "\$git_real" "\$@" || exit \$?; "\$git_real" -C "\$dir" symbolic-ref HEAD refs/heads/other; exit 0 ;;
        term) "\$git_real" "\$@"; rc=\$?; kill -TERM "\$PPID"; exit "\$rc" ;;
        hold) : > "$tmp/reached"; while [ ! -e "$tmp/go" ]; do sleep 1; done ;;
        lock-once)
          if [ ! -e "$tmp/locked-once" ]; then
            : > "$tmp/locked-once" && : > "\$dir/.git/index.lock"
            "\$git_real" "\$@"; rc=\$?
            rm -f "\$dir/.git/index.lock"
            exit "\$rc"
          fi
          ;;
      esac
      break
      ;;
    update-ref)
      if [ -n "\${UPDATE_REF:-}" ]; then eval "\$UPDATE_REF" || exit 99; fi
      break
      ;;
    status)
      case " \$* " in
        *" --untracked-files=no "*) if [ -n "\${ON_STATUS:-}" ]; then eval "\$ON_STATUS" || exit 99; fi ;;
      esac
      break
      ;;
    ls-files)
      if [ -n "\${ON_LS_FILES:-}" ] && [ ! -e "$tmp/ls-files-seen" ]; then : > "$tmp/ls-files-seen"; eval "\$ON_LS_FILES" || exit 99; fi
      break
      ;;
  esac
done
exec "\$git_real" "\$@"
EOF
chmod +x "$tmp/bin-merge/git" || abort "chmod merge stand-in"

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
check "switch: a lock left by a switch whose script ended is reported as left behind, with the command to remove it, and left alone" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_HOLDER_RUNS)" = no ] && [ "$(val LOCK_OPERATION)" = switch ] && [ "$(val LOCK_LEFT_BEHIND)" = yes ] && said "rm -r -- '"'"'$lock'"'"'" && [ -f "$lock/holder" ] && on_branch "$repo" main'
rm -r "$lock" || abort "remove the lock"
mkdir "$lock" || abort "a lock without a holder file"
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=0 bash "$wt_sh" switch 2>"$tmp/stderr")"; rc=$?
check "switch: a lock without a holder file is left alone, and no command to remove it is named" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_HOLDER_RUNS)" = unknown ] && ! said "rm -r" && [ -d "$lock" ] && on_branch "$repo" main'
rmdir "$lock" || abort "remove the lock"
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=soon bash "$wt_sh" switch 2>"$tmp/stderr")"; rc=$?
check "switch: a wait that is no number: usage error" eval '[ "$rc" -eq 2 ] && on_branch "$repo" main && [ ! -e "$lock" ]'

# --- commit, rebase, resolve-continue: helpers ---------------------------------------
# make_task: gives $repo the task folder $task on task/feat from main, as create makes
# it. $start is that commit; $list is an empty list of copied files and $msg a message
# file, both outside the repository.
make_task() {
  task="$repo-feat"
  git -C "$repo" worktree add -q --no-track -b task/feat "$task" main || abort "task folder"
  start="$(sha "$repo" main)"
  list="$logs/copied-files.txt"
  msg="$logs/message"
  : > "$list" && printf 'The task'"'"'s change\n' > "$msg" || abort "list and message"
}
# gate <folder>: the tree object of the folder as the gate takes it: from a copy of the
# index that keeps its time, with git add -A.
gate() {
  local index
  index="$(git -C "$1" rev-parse --path-format=absolute --git-path index)" &&
    cp -p "$index" "$tmp/gate-index" &&
    GIT_INDEX_FILE="$tmp/gate-index" git -C "$1" add -A &&
    GIT_INDEX_FILE="$tmp/gate-index" git -C "$1" write-tree
}
# task_commit <expected tip>: commits the task folder's changes with the script, as the
# gate approves them; sets $tip.
task_commit() {
  approved="$(gate "$task")" || abort "gate"
  run_in "$task" commit "$msg" "$1" "$start" "$approved" "$list"
  [ "$rc" -eq 0 ] || abort "the task's commit: rc=$rc $(tr '\n' ' ' < "$tmp/stderr")"
  tip="$(sha "$task" HEAD)"
}
in_rebase() { [ -d "$(git -C "$1" rev-parse --path-format=absolute --git-path rebase-merge)" ]; }
detached() { ! git -C "$1" symbolic-ref --quiet HEAD > /dev/null; }
crlf_in() { [ "$(od -c "$1" | grep -c '\\r')" -gt 0 ]; }
nothing_staged() { git -C "$1" diff --cached --quiet; }
# hook <name> <body>: a hook of $repo, which every worktree of it runs.
hook() { printf '#!/bin/sh\n%s\n' "$2" > "$repo/.git/hooks/$1" && chmod +x "$repo/.git/hooks/$1" || abort "hook $1"; }

# --- commit, rebase, resolve-continue: where they run (rule 1) ------------------------
new_repo identity
make_task
approved="$(gate "$task")" || abort "gate"
for where in "$repo" "$tmp/identity/elsewhere" "$task"; do
  case "$where" in
    "$repo") what="the main folder" ;;
    "$task")
      what="a task folder with a sparse checkout"
      git -C "$task" config core.sparseCheckout true || abort "sparse checkout"
      ;;
    *)
      what="a folder that is not a task's own"
      git -C "$repo" worktree add -q --no-track -b elsewhere "$where" main || abort "another worktree"
      ;;
  esac
  run_in "$where" commit "$msg" "$start" "$start" "$approved" "$list"
  check "commit: refused in $what, and nothing changes" \
    eval '[ "$rc" -eq 3 ] && [ "$(sha "$task" refs/heads/task/feat)" = "$start" ] && nothing_staged "$where"'
  run_in "$where" rebase main "$start" "$start"
  check "rebase: refused in $what" eval '[ "$rc" -eq 3 ] && ! in_rebase "$where"'
  run_in "$where" resolve-continue "$start"
  check "resolve-continue: refused in $what" [ "$rc" -eq 3 ]
done
check "commit, rebase, resolve-continue: a sparse checkout is named as the reason" said "sparse checkout"
git -C "$task" config --unset core.sparseCheckout || abort "no sparse checkout"
run_in "$task" commit "$msg" "$start" "$start"
check "commit: with too few arguments: usage error" [ "$rc" -eq 2 ]
run_in "$task" commit "$msg" "$start" "$start" "not-a-tree" "$list"
check "commit: an approved tree that is no object id: usage error" [ "$rc" -eq 2 ]
run_in "$task" rebase main "$start"
check "rebase: with too few arguments: usage error" [ "$rc" -eq 2 ]
run_in "$task" resolve-continue
check "resolve-continue: without the commit: usage error" [ "$rc" -eq 2 ]
run_in "$task" resolve-continue "$start"
check "resolve-continue: refused where no rebase is in progress" eval '[ "$rc" -eq 3 ] && said "no rebase"'

# --- commit (4.7, step 3; rules 2, 6, 7, 8) -----------------------------------------
new_repo commit
make_task
hook pre-commit "echo ran >> '$tmp/commit/hook-ran'"
echo change >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: the approved change is committed on the task's branch, after the commit given" \
  eval '[ "$rc" -eq 0 ] && [ "$(val COMMIT)" = "$(sha "$task" refs/heads/task/feat)" ] && [ "$(val PARENT)" = "$start" ] && [ "$(sha "$task" HEAD^)" = "$start" ] && on_branch "$task" task/feat'
check "commit: the repository's hooks run, and the committed tree is the approved one" \
  eval '[ -s "$tmp/commit/hook-ran" ] && [ "$(val HOOK_CHANGED)" = no ] && [ "$(val TREE_COMMITTED)" = "$approved" ] && [ "$(sha "$task" "HEAD^{tree}")" = "$approved" ] && [ -z "$(git -C "$task" status --porcelain)" ]'
first="$(val COMMIT)"
echo second >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$first" "$start" "$approved" "$list"
check "commit: a second commit follows the first, and amends nothing" \
  eval '[ "$rc" -eq 0 ] && [ "$(sha "$task" HEAD^)" = "$first" ] && [ "$(git -C "$task" rev-list --count "$start..HEAD")" -eq 2 ]'
second="$(val COMMIT)"
echo third >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$second" "$start" "$approved" "$list"
check "commit: a third commit after the accepted base is refused" \
  eval '[ "$rc" -eq 3 ] && [ "$(sha "$task" HEAD)" = "$second" ] && nothing_staged "$task"'
# Someone else's commit on the task's branch, before the task's next step.
git -C "$task" commit -qam "someone else" || abort "another commit"
echo more >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$second" "$first" "$approved" "$list"
check "commit: a commit someone else made on the task's branch stops it, and nothing is committed" \
  eval '[ "$rc" -eq 3 ] && [ "$(val TIP)" = "$(sha "$task" HEAD)" ] && [ "$(sha "$task" HEAD^)" = "$second" ] && nothing_staged "$task"'

# An edit of the same size in the second of the index's last write: git sees it only by
# its content, because the index is no newer than the file. A copy of the index with a
# newer time would take the file as unchanged. Git compares the time in whole seconds
# and the size alone here, whatever the system keeps besides.
new_repo commitracy
{ git -C "$repo" config core.trustctime false && git -C "$repo" config core.checkStat minimal; } || abort "stat settings"
make_task
touch -r "$task/b.txt" "$tmp/commitracy/stamp" && sed 's/^line3$/edit3/' "$repo/b.txt" > "$task/b.txt" &&
  touch -r "$tmp/commitracy/stamp" "$task/b.txt" &&
  touch -r "$task/b.txt" "$(git -C "$task" rev-parse --path-format=absolute --git-path index)" || abort "an edit in the same second"
if ! git -C "$task" diff --quiet -- b.txt; then
  approved="$(gate "$task")" || abort "gate"
  run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
  check "commit: an edit of the same size in the second of the index's last write is seen, and committed" \
    eval '[ "$rc" -eq 0 ] && [ "$(git -C "$task" show HEAD:b.txt | sed -n 3p)" = edit3 ]'
else
  skip "commit: an edit in the second of the index's last write: git does not see it here"
fi

# A refusal by a hook, an edit saved after the gate, and nothing to commit.
new_repo approval
make_task
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: an approved tree that the branch holds already: nothing to commit" \
  eval '[ "$rc" -eq 3 ] && [ "$(sha "$task" HEAD)" = "$start" ]'
echo change >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
echo "saved after the gate" >> "$task/src/a.txt" || abort "later edit"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: an edit saved after the gate is caught by the approved tree, and the index stays as it was" \
  eval '[ "$rc" -eq 3 ] && [ "$(val TREE_APPROVED)" = "$approved" ] && [ "$(val TREE_STAGED)" != "$approved" ] && [ "$(sha "$task" HEAD)" = "$start" ] && nothing_staged "$task"'
approved="$(gate "$task")" || abort "gate"
hook pre-commit "exit 1"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: a hook that refuses stops it, with exit 3 and nothing committed" \
  eval '[ "$rc" -eq 3 ] && said "refused the commit" && [ "$(sha "$task" HEAD)" = "$start" ]'

# Edits git hides (rule 6): of a flag, which add -A would leave out; and bytes git does
# not store, which the repository's own setting keeps out of every commit.
new_repo commitflags
{ printf 'crlf.txt text eol=lf\n' > "$repo/.gitattributes" && printf 'one\ntwo\n' > "$repo/crlf.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "a text file"; } || abort "attributes"
make_task
echo change >> "$task/src/a.txt" || abort "edit"
git -C "$task" update-index --assume-unchanged b.txt && echo hidden-edit >> "$task/b.txt" || abort "assume-unchanged"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: a file marked assume-unchanged with an edit is refused, and nothing is staged" \
  eval '[ "$rc" -eq 3 ] && has_line HIDDEN_EDIT=b.txt && [ "$(sha "$task" HEAD)" = "$start" ] && nothing_staged "$task" && [ "$(tail -n 1 "$task/b.txt")" = hidden-edit ]'
{ git -C "$task" update-index --no-assume-unchanged b.txt && git -C "$task" checkout -- b.txt &&
  git -C "$task" update-index --skip-worktree b.txt && echo hidden-edit >> "$task/b.txt"; } || abort "skip-worktree"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: a file marked skip-worktree with an edit is refused" eval '[ "$rc" -eq 3 ] && has_line HIDDEN_EDIT=b.txt'
{ git -C "$task" update-index --no-skip-worktree b.txt && git -C "$task" checkout -- b.txt &&
  printf 'one\r\ntwo\r\n' > "$task/crlf.txt" && git -C "$task" add crlf.txt 2>/dev/null; } || abort "CRLF on disk"
if [ -z "$(git -C "$task" status --porcelain -- crlf.txt)" ]; then
  approved="$(gate "$task")" || abort "gate"
  run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
  check "commit: a tracked file with bytes git does not store does not stop it, and keeps its bytes" \
    eval '[ "$rc" -eq 0 ] && [ "$(sha "$task" HEAD:crlf.txt)" = "$(sha "$task" "$start:crlf.txt")" ] && crlf_in "$task/crlf.txt"'
else
  skip "commit: a tracked file with bytes git does not store: git shows the file as changed here"
fi

# A hook that changes what is committed, and one that puts a copied file in it.
new_repo commithook
make_task
hook pre-commit "echo from-the-hook >> src/hooked.txt && git add src/hooked.txt"
echo change >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: a hook that changes the commit: the committed tree differs from the approved one, and that is reported" \
  eval '[ "$rc" -eq 0 ] && [ "$(val HOOK_CHANGED)" = yes ] && [ "$(val TREE_COMMITTED)" != "$approved" ] && [ "$(val TREE_COMMITTED)" = "$(sha "$task" "HEAD^{tree}")" ]'
first="$(sha "$task" HEAD)"
cp "$repo/.env.local" "$task/.env.local" && printf '.env.local\n' > "$list" || abort "a copied file"
hook pre-commit "git add -f .env.local"
echo again >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$first" "$start" "$approved" "$list"
check "commit: a hook that stages a copied file: the file and the commit are named, exit 5, and nothing is amended or reset" \
  eval '[ "$rc" -eq 5 ] && has_line COPIED_FILE=.env.local && [ "$(val COMMIT)" = "$(sha "$task" HEAD)" ] && [ "$(sha "$task" HEAD^)" = "$first" ] && git -C "$task" cat-file -e HEAD:.env.local'

# A copied file that would be committed: the task stopped ignoring it.
new_repo commitcopied
make_task
cp "$repo/.env.local" "$task/.env.local" && printf '.env.local\n' > "$list" || abort "a copied file"
printf 'node_modules/\n' > "$task/.gitignore" || abort "ignore rules"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$start" "$start" "$approved" "$list"
check "commit: a copied file that would be committed is refused, and nothing is staged" \
  eval '[ "$rc" -eq 3 ] && has_line COPIED_FILE=.env.local && [ "$(sha "$task" HEAD)" = "$start" ] && nothing_staged "$task"'

# --- rebase (4.7, step 5; rules 2 to 4) ---------------------------------------------
new_repo rebase
make_task
echo task >> "$task/src/a.txt" || abort "edit"
task_commit "$start"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a base that has not moved is said so, and nothing changes" \
  eval '[ "$rc" -eq 0 ] && [ "$(val BASE_MOVED)" = no ] && [ "$(sha "$task" HEAD)" = "$tip" ]'
commit_file "$repo" dev.txt dev "the base moves" || abort "base change"
echo uncommitted >> "$task/b.txt" || abort "edit"
run_in "$task" rebase main "$tip" "$start"
check "rebase: an uncommitted change stops it" eval '[ "$rc" -eq 3 ] && [ "$(sha "$task" HEAD)" = "$tip" ] && ! in_rebase "$task"'
git -C "$task" checkout -- b.txt || abort "restore"
run_in "$task" rebase main "$start" "$start"
check "rebase: a branch that is not at the commit given stops it" eval '[ "$rc" -eq 3 ] && [ "$(val TIP)" = "$tip" ] && [ "$(sha "$task" HEAD)" = "$tip" ]'
# A pre-rebase hook that writes an ignored file and refuses: git's state is as before, and
# the message claims no more than that.
hook pre-rebase "mkdir -p node_modules && echo ran > node_modules/pre-rebase.log && exit 1"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a pre-rebase hook that refuses gives exit 3, and the message claims nothing of the files git does not show" \
  eval '[ "$rc" -eq 3 ] && said "refused the rebase" && said "may have changed" && [ "$(sha "$task" HEAD)" = "$tip" ] && ! in_rebase "$task" && [ -s "$task/node_modules/pre-rebase.log" ]'
rm -f "$repo/.git/hooks/pre-rebase" || abort "remove the hook"
run_in "$task" rebase main "$tip" "$start"
check "rebase: onto a base that moved, the task's commit is replayed, and the branch is checked out" \
  eval '[ "$rc" -eq 0 ] && [ "$(val BASE_MOVED)" = yes ] && [ "$(val BASE_SHA)" = "$(sha "$repo" main)" ] && [ "$(val OLD_TIP)" = "$tip" ] && [ "$(val TIP)" = "$(sha "$task" HEAD)" ] && [ "$(sha "$task" HEAD^)" = "$(sha "$repo" main)" ] && on_branch "$task" task/feat && [ "$(val NOTHING_TO_MERGE)" = no ]'
rebased="$(val TIP)"
accepted="$(val BASE_SHA)"
git -C "$task" commit -q --allow-empty -m "someone else" || abort "another commit"
run_in "$task" rebase main "$rebased" "$accepted"
check "rebase: a commit someone else added on the task's branch after the rebase stops it" eval '[ "$rc" -eq 3 ] && [ "$(sha "$task" HEAD^)" = "$rebased" ]'
echo more >> "$task/src/a.txt" || abort "edit"
approved="$(gate "$task")" || abort "gate"
run_in "$task" commit "$msg" "$rebased" "$accepted" "$approved" "$list"
check "commit: a commit someone else added after the rebase stops it too" eval '[ "$rc" -eq 3 ] && nothing_staged "$task"'

# Rule 3: a base reset to an older commit.
new_repo rebasereset
commit_file "$repo" later.txt later "a later base" || abort "base change"
make_task
echo task >> "$task/src/a.txt" || abort "edit"
task_commit "$start"
git -C "$repo" reset -q --hard HEAD^ || abort "reset the base"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a base reset to an older commit stops it, and nothing changes" \
  eval '[ "$rc" -eq 3 ] && [ "$(val BASE_SHA)" = "$(sha "$repo" main)" ] && [ "$(sha "$task" HEAD)" = "$tip" ] && ! in_rebase "$task"'

# Rule 4: a path that the rebase writes where git does not track what is there.
new_repo rebaseignored
make_task
echo task >> "$task/src/a.txt" || abort "edit"
task_commit "$start"
{ mkdir -p "$repo/config" && echo tracked > "$repo/config/local.json" && git -C "$repo" add -f config/local.json &&
  git -C "$repo" commit -q -m "the base tracks the file"; } || abort "the base tracks an ignored path"
mkdir -p "$task/config" && echo only-copy > "$task/config/local.json" || abort "ignored file"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a base that tracks a path where the task folder keeps an ignored file stops before it runs" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=config/local.json && [ "$(cat "$task/config/local.json")" = only-copy ] && [ "$(sha "$task" HEAD)" = "$tip" ] && ! in_rebase "$task"'
out="$(cd "$task" && GIT_LITERAL_PATHSPECS=1 bash "$wt_sh" rebase main "$tip" "$start" 2>"$tmp/stderr")"
rc=$?
check "rebase: a caller's GIT_LITERAL_PATHSPECS does not hide that ignored file" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=config/local.json && [ "$(cat "$task/config/local.json")" = only-copy ] && ! in_rebase "$task"'
rm -rf "$task/config" && echo file > "$task/config" || abort "a file named config"
printf 'config\n' >> "$repo/.git/info/exclude" || abort "exclude"
run_in "$task" rebase main "$tip" "$start"
check "rebase: an ignored file where the base needs a folder stops it" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=config && [ "$(cat "$task/config")" = file ]'
commit_file "$repo" plain.txt tracked "the base tracks plain.txt" || abort "base change"
echo "my own" > "$task/plain.txt" || abort "an untracked file"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a file that git neither tracks nor ignores where the base tracks a path stops it, and is named" \
  eval '[ "$rc" -eq 3 ] && has_line UNTRACKED=plain.txt && [ "$(cat "$task/plain.txt")" = "my own" ] && ! in_rebase "$task"'

# A folder that the base renamed: git's merge takes a file that the task adds there to
# the folder's new name, which neither the base's tip nor the task's commits hold.
new_repo rebasefolder
{ mkdir -p "$repo/old" && echo x > "$repo/old/x.txt" && echo y > "$repo/old/y.txt" && git -C "$repo" add old &&
  git -C "$repo" commit -q -m "a folder"; } || abort "a folder"
make_task
echo added > "$task/old/added.txt" || abort "a new file"
task_commit "$start"
git -C "$repo" mv old new && git -C "$repo" commit -q -m "the base renames the folder" || abort "rename the folder"
printf 'new/added.txt\n' >> "$repo/.git/info/exclude" && mkdir -p "$task/new" && echo only-copy > "$task/new/added.txt" || abort "ignored file"
run_in "$task" rebase main "$tip" "$start"
check "rebase: an ignored file where git's merge takes a file the task adds in a folder the base renamed stops it" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=new/added.txt && [ "$(cat "$task/new/added.txt")" = only-copy ] && ! in_rebase "$task"'

# A file that must give way to a folder: git writes it as <path>~HEAD in a rebase, a
# name that merge-tree, which labels the sides otherwise, does not give.
new_repo rebaseaside
make_task
mkdir -p "$task/node" && echo child > "$task/node/child" || abort "a folder"
task_commit "$start"
commit_file "$repo" node "the base's file" "the base adds a file node" || abort "base change"
printf 'node~*\n' >> "$repo/.git/info/exclude" && echo only-copy > "$task/node~HEAD" || abort "ignored file"
run_in "$task" rebase main "$tip" "$start"
check "rebase: an ignored file where git moves a file aside in a conflict, under a label of its own, stops it" \
  eval '[ "$rc" -eq 3 ] && has_line "IN_THE_WAY=node~HEAD" && [ "$(cat "$task/node~HEAD")" = only-copy ] && ! in_rebase "$task"'
# An ignored folder at that name, which git would delete to write the file there.
rm -f "$task/node~HEAD" && mkdir "$task/node~HEAD" && echo keep > "$task/node~HEAD/keep.txt" || abort "ignored folder"
run_in "$task" rebase main "$tip" "$start"
check "rebase: an ignored folder where git moves a file aside in a conflict stops it, and its file stays" \
  eval '[ "$rc" -eq 3 ] && has_line "IN_THE_WAY=node~HEAD/keep.txt" && [ "$(cat "$task/node~HEAD/keep.txt")" = keep ] && ! in_rebase "$task"'

# A folder above a path the base starts to track that is another repository: git lists
# no file inside it, and the rebase would write into it.
new_repo rebasenested
make_task
echo task >> "$task/src/a.txt" || abort "edit"
task_commit "$start"
{ mkdir -p "$repo/node_modules/lib" && echo "the base's" > "$repo/node_modules/lib/file.txt" &&
  git -C "$repo" add -f node_modules/lib/file.txt && git -C "$repo" commit -q -m "the base tracks a file in node_modules"; } || abort "base change"
{ mkdir -p "$task/node_modules/lib" && git -C "$task/node_modules/lib" init -q . && echo "only copy" > "$task/node_modules/lib/file.txt"; } || abort "another repository"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a folder above a path it writes that is another repository stops it, and its file stays" \
  eval '[ "$rc" -eq 3 ] && has_line OTHER_REPOSITORY=node_modules/lib && [ "$(cat "$task/node_modules/lib/file.txt")" = "only copy" ] && ! in_rebase "$task"'
# Git passes over a folder it may enter and not list, with a warning and exit 0: a listing
# that is not whole is no answer. With nothing in the way, only the warning can stop it.
rm -rf "$task/node_modules" || abort "nothing in the way"
run_with "$tmp/bin-lswarn" "$task" rebase main "$tip" "$start"
check "rebase: a listing from which git passed over a folder it could not open stops it" \
  eval '[ "$rc" -eq 3 ] && said "could not list every file" && [ "$(sha "$task" HEAD)" = "$tip" ] && ! in_rebase "$task"'
mkdir -p "$task/node_modules/lib" && echo "only copy" > "$task/node_modules/lib/file.txt" || abort "ignored file"
if chmod 300 "$task/node_modules/lib" 2>/dev/null && [ "$(id -u 2>/dev/null)" != 0 ] && ! ls "$task/node_modules/lib" > /dev/null 2>&1; then
  run_in "$task" rebase main "$tip" "$start"
  chmod 700 "$task/node_modules/lib"
  check "rebase: a folder that git may enter and not list, where the rebase writes, stops it, and its file stays" \
    eval '[ "$rc" -eq 3 ] && said "could not list every file" && [ "$(cat "$task/node_modules/lib/file.txt")" = "only copy" ] && ! in_rebase "$task"'
else
  chmod 700 "$task/node_modules/lib" 2>/dev/null
  skip "rebase: a folder that git may enter and not list: this system lets the folder be listed anyway"
fi

new_repo rebaseuntrack
commit_file "$repo" notes.txt "tracked notes" "the base tracks notes" || abort "notes"
make_task
{ git -C "$task" rm -q --cached notes.txt && echo notes.txt >> "$task/.gitignore" && echo "my own notes" > "$task/notes.txt"; } || abort "stop tracking"
task_commit "$start"
commit_file "$repo" dev.txt dev "the base moves" || abort "base change"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a task that stopped tracking a file and keeps it ignored stops before it runs" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=notes.txt && [ "$(cat "$task/notes.txt")" = "my own notes" ] && ! in_rebase "$task"'

new_repo rebasecase
if [ "$(git -C "$repo" config --bool core.ignorecase)" = true ]; then
  make_task
  echo task >> "$task/src/a.txt" || abort "edit"
  task_commit "$start"
  commit_file "$repo" Notes.txt tracked "the base tracks Notes.txt" || abort "base change"
  printf 'notes.txt\n' >> "$repo/.git/info/exclude" && echo only-copy > "$task/notes.txt" || abort "ignored file"
  run_in "$task" rebase main "$tip" "$start"
  check "rebase: where the file system ignores case, an ignored file the base tracks in another case stops it" \
    eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=notes.txt && [ "$(cat "$task/notes.txt")" = only-copy ]'
else
  skip "rebase: an ignored file the base tracks in another case: this file system tells case apart"
fi

# Rule 6: what a rebase would write over that git does not store, or that a flag hides.
new_repo rebasebytes
{ printf 'crlf.txt text eol=lf\n' > "$repo/.gitattributes" && printf 'one\ntwo\n' > "$repo/crlf.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "a text file"; } || abort "attributes"
make_task
echo task >> "$task/src/a.txt" || abort "edit"
task_commit "$start"
printf 'one\ntwo\nthree\n' > "$repo/crlf.txt" && git -C "$repo" commit -qam "the base changes crlf.txt" || abort "base change"
printf 'one\r\ntwo\r\n' > "$task/crlf.txt" && git -C "$task" add crlf.txt 2>/dev/null || abort "CRLF on disk"
if [ -z "$(git -C "$task" status --porcelain)" ]; then
  run_in "$task" rebase main "$tip" "$start"
  check "rebase: a tracked file with bytes git does not store, which the rebase would rewrite, stops it before it runs" \
    eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=crlf.txt && crlf_in "$task/crlf.txt" && ! in_rebase "$task"'
else
  skip "rebase: a tracked file with bytes git does not store: git shows the file as changed here"
fi
printf 'one\ntwo\n' > "$task/crlf.txt" && git -C "$task" add crlf.txt || abort "restore crlf.txt"
git -C "$task" update-index --assume-unchanged b.txt && echo hidden-edit >> "$task/b.txt" || abort "assume-unchanged"
commit_file "$repo" b.txt "the base's b" "the base changes b.txt" || abort "base change"
run_in "$task" rebase main "$tip" "$start"
check "rebase: an edit hidden by assume-unchanged in a file the rebase would rewrite stops it, and the edit stays" \
  eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=b.txt && [ "$(tail -n 1 "$task/b.txt")" = hidden-edit ] && ! in_rebase "$task"'
# A file marked skip-worktree that is not on disk holds nothing to lose.
{ git -C "$task" update-index --no-assume-unchanged b.txt && git -C "$task" checkout -- b.txt &&
  git -C "$task" update-index --skip-worktree b.txt && rm -f "$task/b.txt"; } || abort "skip-worktree"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a file marked skip-worktree that is not on disk, which the rebase would rewrite, does not stop it" \
  eval '[ "$rc" -eq 0 ] && [ "$(sha "$task" HEAD^)" = "$(sha "$repo" main)" ]'

# Step 5: what a rebase keeps, and what it moves.
new_repo rebasecherry
make_task
echo "the task's line" >> "$task/src/a.txt" || abort "edit"
task_commit "$start"
# The base moves first: a cherry-pick onto the same parent in the same second would be
# the task's own commit, with its id.
commit_file "$repo" dev.txt dev "the base moves" || abort "base change"
{ git -C "$repo" cherry-pick "$tip" > /dev/null && git -C "$repo" revert --no-edit HEAD > /dev/null; } || abort "cherry-pick and revert"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a base that cherry-picked the task's change and reverted it: the task's commit is kept" \
  eval '[ "$rc" -eq 0 ] && [ "$(val NOTHING_TO_MERGE)" = no ] && [ "$(sha "$task" HEAD^)" = "$(sha "$repo" main)" ] && git -C "$task" show HEAD:src/a.txt | grep -qxF "the task'"'"'s line"'

new_repo rebasenothing
make_task
echo "the task's line" >> "$task/src/a.txt" || abort "edit"
task_commit "$start"
{ commit_file "$repo" dev.txt dev "the base moves" && git -C "$repo" cherry-pick "$tip" > /dev/null; } || abort "cherry-pick"
git -C "$repo" merge-base --is-ancestor "$tip" main && abort "the base holds the task's own commit"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a base that holds the task's change already: the replayed commit is dropped, and nothing is left to merge" \
  eval '[ "$rc" -eq 0 ] && [ "$(val NOTHING_TO_MERGE)" = yes ] && [ "$(val TIP)" = "$(sha "$repo" main)" ] && on_branch "$task" task/feat'

new_repo rebaserefs
if git rebase -h 2>&1 | grep -q update-refs; then
  make_task
  echo task >> "$task/src/a.txt" || abort "edit"
  task_commit "$start"
  { git -C "$repo" branch backup "$tip" && git -C "$repo" config rebase.updateRefs true; } || abort "a backup branch"
  commit_file "$repo" dev.txt dev "the base moves" || abort "base change"
  run_in "$task" rebase main "$tip" "$start"
  check "rebase: with rebase.updateRefs set, another branch at the task's commit stays where it was" \
    eval '[ "$rc" -eq 0 ] && [ "$(sha "$repo" refs/heads/backup)" = "$tip" ] && [ "$(sha "$task" HEAD)" != "$tip" ]'
else
  skip "rebase: rebase.updateRefs: this git has no --update-refs (it came with git 2.38)"
fi

# --- a conflict, and resolve-continue -----------------------------------------------
new_repo conflict
make_task
sed 's/^line3$/task3/' "$repo/b.txt" > "$task/b.txt" || abort "edit"
task_commit "$start"
sed 's/^line3$/base3/' "$repo/b.txt" > "$tmp/conflict/b.txt" && cp "$tmp/conflict/b.txt" "$repo/b.txt" &&
  git -C "$repo" commit -qam "the base changes line 3" || abort "base change"
onto="$(sha "$repo" main)"
# A hook that git runs when the rebase checks out the base, before the conflict.
hook post-checkout "mkdir -p node_modules && echo \"\$*\" >> node_modules/hook-wrote"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a conflict exits 4, names the file, and stays stopped as git left it, with no abort" \
  eval '[ "$rc" -eq 4 ] && has_line CONFLICT=b.txt && [ "$(val ONTO)" = "$onto" ] && [ "$(val STOPPED_AT)" = "$tip" ] && in_rebase "$task" && detached "$task"'
check "rebase: a file that a hook wrote when the rebase checked out the base is still there" [ -s "$task/node_modules/hook-wrote" ]
check "rebase, resolve-continue: the script holds no command that aborts a rebase" eval '! grep -q -e "--abort" "$wt_sh"'
rm -f "$repo/.git/hooks/post-checkout" || abort "remove the hook"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: refused while a path is unmerged, and the rebase stays" eval '[ "$rc" -eq 3 ] && has_line UNMERGED=b.txt && in_rebase "$task"'
printf 'line1\nline2\nresolved3\nline4\nline5\n' > "$task/b.txt" && git -C "$task" add b.txt || abort "resolve"
run_in "$task" resolve-continue "$start"
check "resolve-continue: refused when the rebase is not onto the commit given" eval '[ "$rc" -eq 3 ] && in_rebase "$task"'
echo "not staged" >> "$task/b.txt" || abort "an unstaged edit"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: refused while a change is not staged, and stages nothing itself" \
  eval '[ "$rc" -eq 3 ] && has_line UNSTAGED=b.txt && in_rebase "$task" && [ "$(git -C "$task" show :b.txt | tail -n 1)" = line5 ]'
printf 'line1\nline2\nresolved3\nline4\nline5\n' > "$task/b.txt" && git -C "$task" add b.txt || abort "resolve again"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: a conflict resolved in place while HEAD is detached ends the rebase, with the task's branch checked out" \
  eval '[ "$rc" -eq 0 ] && on_branch "$task" task/feat && ! in_rebase "$task" && [ "$(val TIP)" = "$(sha "$task" HEAD)" ] && [ "$(sha "$task" HEAD^)" = "$onto" ] && [ "$(git -C "$task" show HEAD:b.txt | sed -n 3p)" = resolved3 ] && [ "$(val NOTHING_TO_MERGE)" = no ]'
# A rebase in the task folder that did not start from the task's branch.
{ git -C "$task" switch -q -c other "$start" && git -C "$task" show "$start:b.txt" | sed 's/^line3$/other3/' > "$tmp/conflict/other.txt" &&
  cp "$tmp/conflict/other.txt" "$task/b.txt" && git -C "$task" commit -qam other; } || abort "another branch"
git -C "$task" rebase --merge main > /dev/null 2>&1
if in_rebase "$task"; then
  run_in "$task" resolve-continue "$onto"
  check "resolve-continue: refused for a rebase that did not start from the task's branch" \
    eval '[ "$rc" -eq 3 ] && said "did not start from task/feat" && in_rebase "$task"'
else
  fail "resolve-continue: the rebase of another branch was meant to stop at a conflict"
fi

# Two commits: the second conflicts too, after a file appeared where it writes.
new_repo conflicttwo
make_task
sed 's/^line3$/task3/' "$repo/b.txt" > "$task/b.txt" || abort "edit"
task_commit "$start"
first="$tip"
{ echo "the task's a" > "$task/src/a.txt" && mkdir -p "$task/config" && echo tracked > "$task/config/local.json" &&
  git -C "$task" add -f config/local.json; } || abort "second change"
task_commit "$first"
{ sed 's/^line3$/base3/' "$repo/b.txt" > "$tmp/conflicttwo/b.txt" && cp "$tmp/conflicttwo/b.txt" "$repo/b.txt" &&
  echo "the base's a" > "$repo/src/a.txt" && git -C "$repo" commit -qam "the base changes both"; } || abort "base change"
onto="$(sha "$repo" main)"
run_in "$task" rebase main "$tip" "$start"
check "rebase: a task with two commits stops at the first conflict" eval '[ "$rc" -eq 4 ] && has_line CONFLICT=b.txt && [ "$(val STOPPED_AT)" = "$first" ]'
printf 'line1\nline2\nresolved3\nline4\nline5\n' > "$task/b.txt" && git -C "$task" add b.txt || abort "resolve"
# A build writes an ignored file while the conflict is resolved, where the second commit writes.
mkdir -p "$task/config" && echo "the build's" > "$task/config/local.json" || abort "a file appears"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: a file that appeared during the resolution where the rest of the rebase writes stops it, and the resolution stays" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=config/local.json && in_rebase "$task" && [ "$(git -C "$task" show :b.txt | sed -n 3p)" = resolved3 ] && [ "$(cat "$task/config/local.json")" = "the build'"'"'s" ]'
rm -rf "$task/config" || abort "remove the file"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: the second commit's conflict exits 4 and names its file" \
  eval '[ "$rc" -eq 4 ] && has_line CONFLICT=src/a.txt && ! has_line CONFLICT=b.txt && in_rebase "$task" && detached "$task"'

# Local bytes in a file that the rest of the rebase rewrites.
new_repo conflictbytes
{ printf 'crlf.txt text eol=lf\n' > "$repo/.gitattributes" && printf 'one\ntwo\n' > "$repo/crlf.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "a text file"; } || abort "attributes"
make_task
sed 's/^line3$/task3/' "$repo/b.txt" > "$task/b.txt" || abort "edit"
task_commit "$start"
printf 'one\ntwo\nthree\n' > "$task/crlf.txt" || abort "second change"
task_commit "$tip"
sed 's/^line3$/base3/' "$repo/b.txt" > "$tmp/conflictbytes/b.txt" && cp "$tmp/conflictbytes/b.txt" "$repo/b.txt" &&
  git -C "$repo" commit -qam "the base changes line 3" || abort "base change"
onto="$(sha "$repo" main)"
run_in "$task" rebase main "$tip" "$start"
[ "$rc" -eq 4 ] || abort "the rebase was meant to stop at a conflict: rc=$rc"
printf 'line1\nline2\nresolved3\nline4\nline5\n' > "$task/b.txt" && git -C "$task" add b.txt || abort "resolve"
printf 'one\r\ntwo\r\n' > "$task/crlf.txt" && git -C "$task" add crlf.txt 2>/dev/null || abort "CRLF on disk"
if [ -z "$(git -C "$task" status --porcelain -- crlf.txt)" ]; then
  run_in "$task" resolve-continue "$onto"
  check "resolve-continue: bytes git does not store in a file the rest of the rebase rewrites stop it" \
    eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=crlf.txt && crlf_in "$task/crlf.txt" && in_rebase "$task"'
else
  skip "resolve-continue: bytes git does not store: git shows the file as changed here"
fi

# A file that the base renamed: the rest of the rebase takes the task's change of the old
# name to the new one, which no commit to replay changes.
new_repo conflictrename
{ printf '*.txt text eol=lf\n' > "$repo/.gitattributes" && printf 'a1\na2\na3\na4\na5\na6\n' > "$repo/notes.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "attributes and notes"; } || abort "attributes"
make_task
sed 's/^line3$/task3/' "$repo/b.txt" > "$task/b.txt" || abort "edit"
task_commit "$start"
sed 's/^a6$/task6/' "$repo/notes.txt" > "$task/notes.txt" || abort "second change"
task_commit "$tip"
{ git -C "$repo" mv notes.txt renamed.txt && sed 's/^line3$/base3/' "$repo/b.txt" > "$tmp/conflictrename/b.txt" &&
  cp "$tmp/conflictrename/b.txt" "$repo/b.txt" && git -C "$repo" commit -qam "the base renames notes.txt and changes b.txt"; } || abort "base change"
onto="$(sha "$repo" main)"
run_in "$task" rebase main "$tip" "$start"
[ "$rc" -eq 4 ] || abort "the rebase was meant to stop at a conflict: rc=$rc $(tr '\n' ' ' < "$tmp/stderr")"
printf 'line1\nline2\nresolved3\nline4\nline5\n' > "$task/b.txt" && git -C "$task" add b.txt || abort "resolve"
printf 'a1\r\na2\r\na3\r\na4\r\na5\r\na6\r\n' > "$task/renamed.txt" && git -C "$task" add renamed.txt 2>/dev/null || abort "CRLF on disk"
if [ -z "$(git -C "$task" status --porcelain -- renamed.txt)" ]; then
  run_in "$task" resolve-continue "$onto"
  check "resolve-continue: bytes git does not store in a file the base renamed, which the rest of the rebase rewrites, stop it" \
    eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=renamed.txt && crlf_in "$task/renamed.txt" && in_rebase "$task"'
else
  skip "resolve-continue: bytes git does not store in a renamed file: git shows the file as changed here"
fi

# The rest of the rebase moves a file aside: an ignored file at that name, which appeared
# during the resolution, stops it.
new_repo conflictaside
make_task
sed 's/^line3$/task3/' "$repo/b.txt" > "$task/b.txt" || abort "edit"
task_commit "$start"
mkdir -p "$task/node" && echo child > "$task/node/child" || abort "a folder"
task_commit "$tip"
{ sed 's/^line3$/base3/' "$repo/b.txt" > "$tmp/conflictaside/b.txt" && cp "$tmp/conflictaside/b.txt" "$repo/b.txt" &&
  echo "the base's file" > "$repo/node" && git -C "$repo" add node && git -C "$repo" commit -qam "the base adds node and changes b.txt"; } || abort "base change"
onto="$(sha "$repo" main)"
run_in "$task" rebase main "$tip" "$start"
[ "$rc" -eq 4 ] || abort "the rebase was meant to stop at a conflict: rc=$rc $(tr '\n' ' ' < "$tmp/stderr")"
printf 'line1\nline2\nresolved3\nline4\nline5\n' > "$task/b.txt" && git -C "$task" add b.txt || abort "resolve"
printf 'node~*\n' >> "$repo/.git/info/exclude" && echo only-copy > "$task/node~HEAD" || abort "ignored file"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: an ignored file where the rest of the rebase moves a file aside stops it, and the resolution stays" \
  eval '[ "$rc" -eq 3 ] && has_line "IN_THE_WAY=node~HEAD" && [ "$(cat "$task/node~HEAD")" = only-copy ] && in_rebase "$task" && [ "$(git -C "$task" show :b.txt | sed -n 3p)" = resolved3 ]'
rm -f "$task/node~HEAD" && mkdir "$task/node~HEAD" && echo keep > "$task/node~HEAD/keep.txt" || abort "ignored folder"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: an ignored folder where the rest of the rebase moves a file aside stops it, and its file stays" \
  eval '[ "$rc" -eq 3 ] && has_line "IN_THE_WAY=node~HEAD/keep.txt" && [ "$(cat "$task/node~HEAD/keep.txt")" = keep ] && in_rebase "$task"'

# Another repository appears during the resolution, in a folder above a path that the
# rest of the rebase writes.
new_repo conflictnested
make_task
sed 's/^line3$/task3/' "$repo/b.txt" > "$task/b.txt" || abort "edit"
task_commit "$start"
{ mkdir -p "$task/node_modules/lib" && echo "the task's" > "$task/node_modules/lib/file.txt" &&
  git -C "$task" add -f node_modules/lib/file.txt; } || abort "second change"
task_commit "$tip"
{ sed 's/^line3$/base3/' "$repo/b.txt" > "$tmp/conflictnested/b.txt" && cp "$tmp/conflictnested/b.txt" "$repo/b.txt" &&
  git -C "$repo" commit -qam "the base changes line 3"; } || abort "base change"
onto="$(sha "$repo" main)"
run_in "$task" rebase main "$tip" "$start"
[ "$rc" -eq 4 ] || abort "the rebase was meant to stop at a conflict: rc=$rc $(tr '\n' ' ' < "$tmp/stderr")"
printf 'line1\nline2\nresolved3\nline4\nline5\n' > "$task/b.txt" && git -C "$task" add b.txt || abort "resolve"
{ mkdir -p "$task/node_modules/lib" && git -C "$task/node_modules/lib" init -q . && echo "only copy" > "$task/node_modules/lib/file.txt"; } || abort "another repository"
run_in "$task" resolve-continue "$onto"
check "resolve-continue: another repository that appeared above a path the rest of the rebase writes stops it, and the resolution stays" \
  eval '[ "$rc" -eq 3 ] && has_line OTHER_REPOSITORY=node_modules/lib && [ "$(cat "$task/node_modules/lib/file.txt")" = "only copy" ] && in_rebase "$task" && [ "$(git -C "$task" show :b.txt | sed -n 3p)" = resolved3 ]'
rm -rf "$task/node_modules" || abort "nothing in the way"
run_with "$tmp/bin-lswarn" "$task" resolve-continue "$onto"
check "resolve-continue: a listing from which git passed over a folder it could not open stops it, and the resolution stays" \
  eval '[ "$rc" -eq 3 ] && said "could not list every file" && in_rebase "$task" && [ "$(git -C "$task" show :b.txt | sed -n 3p)" = resolved3 ]'
mkdir -p "$task/node_modules/lib" && echo "only copy" > "$task/node_modules/lib/file.txt" || abort "ignored file"
if chmod 300 "$task/node_modules/lib" 2>/dev/null && [ "$(id -u 2>/dev/null)" != 0 ] && ! ls "$task/node_modules/lib" > /dev/null 2>&1; then
  run_in "$task" resolve-continue "$onto"
  chmod 700 "$task/node_modules/lib"
  check "resolve-continue: a folder that git may enter and not list, where the rest of the rebase writes, stops it" \
    eval '[ "$rc" -eq 3 ] && said "could not list every file" && [ "$(cat "$task/node_modules/lib/file.txt")" = "only copy" ] && in_rebase "$task"'
else
  chmod 700 "$task/node_modules/lib" 2>/dev/null
  skip "resolve-continue: a folder that git may enter and not list: this system lets the folder be listed anyway"
fi

# --- merge (4.7, steps 6 and 7; rules 2, 3, 8): helpers ----------------------------
# merge_repo <case>: a fresh $repo whose main folder is on dev, at main's commit.
merge_repo() { new_repo "$1"; git -C "$repo" switch -q -c dev || abort "branch dev"; }
# merge_folder: the task folder $task on task/feat from dev; $start is that commit, the
# accepted base, and $list an empty list of copied files outside the repository.
merge_folder() {
  task="$repo-feat"
  git -C "$repo" worktree add -q --no-track -b task/feat "$task" dev || abort "task folder"
  start="$(sha "$repo" dev)"
  list="$logs/copied-files.txt"
  : > "$list" || abort "list"
}
# task_tip <message>: commits all that changed in the task folder; sets $tip.
task_tip() { { git -C "$task" add -A && git -C "$task" commit -q -m "$1"; } || abort "the task's commit"; tip="$(sha "$task" HEAD)"; }
merge_run() { run_in "$repo" merge "$task" dev "$tip" "$start" "$list"; }
merge_with() { run_with "$1" "$repo" merge "$task" dev "$tip" "$start" "$list"; }
# untouched: the base at the accepted base, the main folder on it, and no lock.
untouched() { [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && on_branch "$repo" dev && [ ! -e "$(lock_of "$repo")" ]; }
# index_as_start: the index holds the accepted base's tree, whatever commit the base is at.
index_as_start() { [ -z "$(git -C "$repo" diff --cached --name-only "$start")" ]; }
# lock_kept <step>: the lock stays, with a journal whose last step is <step> and no end.
lock_kept() {
  local journal
  journal="$(lock_of "$repo")/journal"
  [ -f "$(lock_of "$repo")/holder" ] && [ "$(grep '^step: ' "$journal" | tail -n 1)" = "step: $1" ] && ! grep -q '^end: ' "$journal"
}
# own_work: an edit of the user's to b.txt, which no task here changes. own_work_kept:
# that edit, and the ignored .env.local, which exist only in the main folder, are there.
own_work() { echo mine >> "$repo/b.txt" || abort "own work"; }
own_work_kept() { [ "$(tail -n 1 "$repo/b.txt")" = mine ] && [ "$(cat "$repo/.env.local")" = SECRET=do-not-print ]; }
resume_run() { run_in "$repo" merge-resume "$@"; }
# crash_with <bin-dir>: a merge that the stand-in ends with signal 9. Its temporary folder
# stays behind, so it is made below $tmp.
crash_with() {
  mkdir -p "$tmp/leftover" || abort "a folder for what a killed run leaves"
  out="$(cd "$repo" && TMPDIR="$tmp/leftover" PATH="$1:$PATH" bash "$wt_sh" merge "$task" dev "$tip" "$start" "$list" 2>"$tmp/stderr")"; rc=$?
}
# On Windows, $tmp/hold.sh <file> <held> <release> makes a PowerShell process hold the file
# open, allowing reads only, as an editor or a dev server can; it returns once <held>
# exists, and the process lets go and removes <held> once <release> exists.
can_hold() {
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN*) command -v powershell.exe > /dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
cat > "$tmp/hold.sh" <<'EOF' || abort "hold script"
#!/usr/bin/env bash
file="$(cygpath -w "$1")" held="$(cygpath -w "$2")" release="$(cygpath -w "$3")"
rm -f "$2" "$3"
powershell.exe -NoProfile -Command "\$f=[System.IO.File]::Open('$file','Open','Read','Read'); New-Item -ItemType File -Path '$held' | Out-Null; \$n=0; while (-not (Test-Path '$release') -and \$n -lt 480) { Start-Sleep -Milliseconds 250; \$n++ }; \$f.Close(); Remove-Item '$held'" < /dev/null > /dev/null 2>&1 &
n=0
while [ ! -e "$2" ] && [ "$n" -lt 240 ]; do sleep 0.25; n=$((n + 1)); done
[ -e "$2" ]
EOF
hold_open() { bash "$tmp/hold.sh" "$1" "$tmp/held" "$tmp/release"; }
let_go() {
  local n=0
  : > "$tmp/release"
  while [ -e "$tmp/held" ] && [ "$n" -lt 120 ]; do sleep 0.25; n=$((n + 1)); done
}

# --- merge: where it runs, and what it is given (rules 2, 8) -------------------------
merge_repo mergeargs
merge_folder
echo two > "$task/src/a.txt" || abort "edit"
task_tip "the task's change"
run_in "$repo" merge "$task" dev "$tip" "$start"
check "merge: with too few arguments: usage error" eval '[ "$rc" -eq 2 ] && untouched'
run_in "$repo" merge "$task" dev "not-a-commit" "$start" "$list"
check "merge: a task's commit that is no object id: usage error" eval '[ "$rc" -eq 2 ] && untouched'
run_in "$repo" merge "$task" -dev "$tip" "$start" "$list"
check "merge: a base that starts with a hyphen: usage error" eval '[ "$rc" -eq 2 ] && untouched'
run_in "$repo" merge "$task" dev "$tip" "$start" "$logs"
check "merge: a list of copied files that is no file: usage error" eval '[ "$rc" -eq 2 ] && untouched'
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=soon bash "$wt_sh" merge "$task" dev "$tip" "$start" "$list" 2>"$tmp/stderr")"; rc=$?
check "merge: a wait that is no number: usage error" eval '[ "$rc" -eq 2 ] && untouched'
run_in "$task" merge "$task" dev "$tip" "$start" "$list"
check "merge: refused outside the main folder, and nothing changes" eval '[ "$rc" -eq 3 ] && untouched && [ "$(cat "$repo/src/a.txt")" = one ]'
git -C "$repo" worktree add -q --no-track -b elsewhere "$tmp/mergeargs/elsewhere" dev || abort "another worktree"
run_in "$repo" merge "$tmp/mergeargs/elsewhere" dev "$start" "$start" "$list"
check "merge: refused for a folder that is not a task's own" eval '[ "$rc" -eq 3 ] && untouched'
run_in "$repo" merge "$task" task/feat "$tip" "$start" "$list"
check "merge: refused when the base is the task's own branch" eval '[ "$rc" -eq 3 ] && untouched'
git -C "$task" checkout -q --detach || abort "detach the task folder"
merge_run
check "merge: refused for a task folder that is not on its branch" eval '[ "$rc" -eq 3 ] && untouched'
git -C "$task" switch -q task/feat || abort "back on the task's branch"
echo more >> "$task/b.txt" && echo new > "$task/new.txt" || abort "changes in the task folder"
merge_run
check "merge: refused for a task folder with an uncommitted change and an untracked file, both named" \
  eval '[ "$rc" -eq 3 ] && has_line UNCOMMITTED=b.txt && has_line UNTRACKED=new.txt && untouched'
git -C "$task" checkout -q -- b.txt && rm -f "$task/new.txt" || abort "a clean task folder"
echo three > "$task/src/a.txt" && git -C "$task" commit -qam "a commit the task did not record" || abort "another commit"
merge_run
check "merge: refused when the task's branch is not at the commit given (rule 2), naming its tip" \
  eval '[ "$rc" -eq 3 ] && [ "$(val TIP)" = "$(sha "$task" HEAD)" ] && untouched'
git -C "$task" reset -q --hard "$tip" || abort "back to the task's commit"
unrelated="$(git -C "$repo" commit-tree -m unrelated "$start^{tree}")" || abort "an unrelated commit"
run_in "$repo" merge "$task" dev "$tip" "$unrelated" "$list"
check "merge: refused when the task's commit does not descend from the accepted base" eval '[ "$rc" -eq 3 ] && untouched'
git -C "$repo" worktree add -q --no-track -b task/empty "$repo-empty" dev || abort "a task without a commit"
run_in "$repo" merge "$repo-empty" dev "$start" "$start" "$list"
check "merge: refused when the task's commit is the accepted base: nothing to merge" \
  eval '[ "$rc" -eq 3 ] && said "nothing to merge" && untouched'

# Rule 8: a copied local file in a commit of the task, also one that a later commit deletes.
merge_repo mergecopied
merge_folder
printf '.env.local\n' > "$list" && echo SECRET=do-not-print > "$task/.env.local" &&
  git -C "$task" add -f .env.local && git -C "$task" commit -q -m "adds the copied file" || abort "a copied file in a commit"
added_in="$(sha "$task" HEAD)"
git -C "$task" rm -q --cached .env.local && git -C "$task" commit -q -m "deletes it again" || abort "deletes the copied file"
tip="$(sha "$task" HEAD)"
merge_run
check "merge: a copied local file that a commit of the task adds, and a later one deletes, is refused, with each commit named (rule 8)" \
  eval '[ "$rc" -eq 3 ] && has_line "COPIED_IN_COMMIT=$added_in .env.local" && has_line "COPIED_IN_COMMIT=$tip .env.local" && untouched'

# A submodule entry: its checkout is a repository of its own.
merge_repo mergemodule
merge_folder
{ git -C "$task" update-index --add --cacheinfo "160000,$start,vendor/lib" && git -C "$task" commit -q -m "a submodule entry" &&
  mkdir -p "$task/vendor/lib"; } 2>/dev/null || abort "a submodule entry"
tip="$(sha "$task" HEAD)"
[ -z "$(git -C "$task" status --porcelain)" ] || abort "the submodule entry shows as a change"
merge_run
check "merge: a change that touches a submodule entry is refused before anything changes" \
  eval '[ "$rc" -eq 3 ] && has_line SUBMODULE=vendor/lib && untouched && [ ! -e "$repo/vendor" ]'

# --- merge: a merge, and the user's own work -----------------------------------------
merge_repo merge
merge_folder
echo two > "$task/src/a.txt" && echo added > "$task/added.txt" || abort "the task's change"
task_tip "the task's change"
own_work
echo 'API_URL=mine' > "$repo/.env.template" && git -C "$repo" add .env.template || abort "a staged change"
merge_run
check "merge: the task's commit is merged: the base moves to it, and the main folder holds its files" \
  eval '[ "$rc" -eq 0 ] && [ "$(val MERGED)" = task/feat ] && [ "$(val HEAD_SHA)" = "$tip" ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && on_branch "$repo" dev && [ "$(cat "$repo/src/a.txt")" = two ] && [ "$(cat "$repo/added.txt")" = added ]'
check "merge: the lock is gone, and the move is recorded as the merge's" \
  eval '[ ! -e "$(lock_of "$repo")" ] && [ "$(git -C "$repo" reflog show -n 1 --format=%gs refs/heads/dev)" = "worktree.sh: merge task/feat" ]'
check "merge: a staged change to another file is kept, and counted as kept" \
  eval '[ "$(git -C "$repo" diff --cached --name-only)" = .env.template ] && [ "$(git -C "$repo" show :.env.template)" = API_URL=mine ] && has_line KEPT=.env.template'
check "merge: an unstaged change to another file is kept, and counted as kept" \
  eval '[ "$(git -C "$repo" diff --name-only)" = b.txt ] && own_work_kept && has_line KEPT=b.txt'

merge_repo mergeshape
mkdir -p "$repo/docs" && echo cfg > "$repo/cfg" && echo x > "$repo/docs/x.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "a file and a folder" || abort "a file and a folder"
merge_folder
{ git -C "$task" rm -q cfg docs/x.txt && mkdir "$task/cfg" && echo inner > "$task/cfg/a.txt" && echo now-a-file > "$task/docs"; } || abort "the task's change"
task_tip "a file becomes a folder, and a folder a file"
merge_run
check "merge: a task that turns a file into a folder merges" \
  eval '[ "$rc" -eq 0 ] && [ "$(cat "$repo/cfg/a.txt")" = inner ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ]'
check "merge: a task that turns a folder into a file merges" \
  eval '[ "$rc" -eq 0 ] && [ -f "$repo/docs" ] && [ "$(cat "$repo/docs")" = now-a-file ] && [ -z "$(git -C "$repo" status --porcelain)" ]'

# Where git cannot make links, it writes one out as a plain file with the link's text.
merge_repo mergelinkfile
git -C "$repo" config core.symlinks false || abort "core.symlinks"
merge_folder
{ blob="$(printf 'src/a.txt' | git -C "$task" hash-object -w --stdin)" &&
  git -C "$task" update-index --add --cacheinfo "120000,$blob,alink" && git -C "$task" commit -q -m "a link" &&
  git -C "$task" checkout -q -- alink; } || abort "a link"
tip="$(sha "$task" HEAD)"
[ -z "$(git -C "$task" status --porcelain)" ] || abort "the link shows as a change"
merge_run
check "merge: a link that the task adds, where core.symlinks is false, merges as the plain file git writes" \
  eval '[ "$rc" -eq 0 ] && [ -f "$repo/alink" ] && [ ! -L "$repo/alink" ] && [ "$(cat "$repo/alink")" = src/a.txt ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ]'

# The journal: each step recorded before it runs, with the task's branch, the base, and
# the two commits, and the index as step 6a found it. The stand-in copies them.
merge_repo mergejournal
merge_folder
echo two > "$task/src/a.txt" || abort "edit"
task_tip "the task's change"
git -C "$repo" ls-files -s -z > "$tmp/mergejournal/index-before" || abort "the index before"
mkdir -p "$tmp/mergejournal/saved" || abort "a folder for copies"
LOCK_DIR="$(lock_of "$repo")" SAVE_TO="$tmp/mergejournal/saved" \
  UPDATE_REF='cp "$LOCK_DIR/journal" "$SAVE_TO/journal-6c" && cp "$LOCK_DIR/holder" "$SAVE_TO/holder" && cp "$LOCK_DIR/index-6a" "$SAVE_TO/index-6a"' \
  ON_STATUS='cp "$LOCK_DIR/journal" "$SAVE_TO/journal-6d"' merge_with "$tmp/bin-merge"
printf 'branch: task/feat\nbase: dev\naccepted: %s\ncommit: %s\nstep: 6a\nstep: 6b\nstep: 6c\n' "$start" "$tip" > "$tmp/mergejournal/expected" || abort "expected journal"
check "merge: the journal records the task's branch, the base, the two commits, and steps 6a to 6c before the move" \
  eval '[ "$rc" -eq 0 ] && cmp -s "$tmp/mergejournal/expected" "$tmp/mergejournal/saved/journal-6c"'
check "merge: the journal records step 6d before the check of the result" \
  eval '[ "$(tail -n 1 "$tmp/mergejournal/saved/journal-6d")" = "step: 6d" ]'
check "merge: the lock names the task's branch and the operation merge, and holds the index as step 6a found it" \
  eval 'grep -qx "holder: task/feat" "$tmp/mergejournal/saved/holder" && grep -qx "operation: merge" "$tmp/mergejournal/saved/holder" && cmp -s "$tmp/mergejournal/index-before" "$tmp/mergejournal/saved/index-6a"'

# --- merge: the base (rule 3), and two merges at once ----------------------------------
merge_repo mergebase
echo dev > "$repo/dev.txt" && git -C "$repo" add dev.txt && git -C "$repo" commit -q -m "dev work" || abort "dev work"
merge_folder
echo two > "$task/src/a.txt" || abort "edit"
task_tip "the task's change"
commit_file "$repo" later.txt later "another task's merge" || abort "the base moves on"
moved="$(sha "$repo" refs/heads/dev)"
merge_run
check "merge: a base that moved forward sends the task back to the rebase, and nothing changes" \
  eval '[ "$rc" -eq 3 ] && [ "$(val BASE_MOVED)" = forward ] && [ "$(val BASE_SHA)" = "$moved" ] && [ "$(sha "$repo" refs/heads/dev)" = "$moved" ] && [ "$(cat "$repo/src/a.txt")" = one ] && [ ! -e "$(lock_of "$repo")" ]'
git -C "$repo" reset -q --hard "$start~1" || abort "a reset of the base"
merge_run
check "merge: a base reset to an older commit is refused as moved other than forward (rule 3)" \
  eval '[ "$rc" -eq 3 ] && [ "$(val BASE_MOVED)" = other ] && [ "$(sha "$repo" refs/heads/dev)" = "$(sha "$repo" "$start~1")" ] && [ ! -e "$(lock_of "$repo")" ]'

merge_repo mergetwo
merge_folder
echo first > "$task/first.txt" || abort "the first task's change"
task_tip "the first task"
second="$repo-second"
{ git -C "$repo" worktree add -q --no-track -b task/second "$second" dev && echo second > "$second/second.txt" &&
  git -C "$second" add -A && git -C "$second" commit -q -m "the second task"; } || abort "a second task"
rm -f "$tmp/reached" "$tmp/go" "$tmp/first.rc" "$tmp/second.rc"
( cd "$repo" && READ_TREE=hold PATH="$tmp/bin-merge:$PATH" bash "$wt_sh" merge "$task" dev "$tip" "$start" "$list" \
  > "$tmp/first.out" 2> "$tmp/first.err"; echo "$?" > "$tmp/first.rc" ) &
first_run=$!
for i in $(seq 1 60); do [ -e "$tmp/reached" ] || sleep 1; done
( cd "$repo" && bash "$wt_sh" merge "$second" dev "$(sha "$second" HEAD)" "$start" "$list" \
  > "$tmp/second.out" 2> "$tmp/second.err"; echo "$?" > "$tmp/second.rc" ) &
second_run=$!
sleep 3
check "merge: of two merges started at the same moment, the second waits while the first holds the lock" \
  eval '[ -e "$tmp/reached" ] && [ ! -e "$tmp/second.rc" ] && [ ! -e "$tmp/first.rc" ]'
: > "$tmp/go"
wait "$first_run"
wait "$second_run"
out="$(cat "$tmp/second.out")"; rc="$(cat "$tmp/second.rc")"; cp "$tmp/second.err" "$tmp/stderr"
check "merge: the first of two merges merges, and the second finds the base moved forward and goes back to the rebase" \
  eval '[ "$(cat "$tmp/first.rc")" -eq 0 ] && [ "$rc" -eq 3 ] && [ "$(val BASE_MOVED)" = forward ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && [ ! -e "$repo/second.txt" ] && [ ! -e "$(lock_of "$repo")" ]'

# --- merge: the main folder (step 6a) ---------------------------------------------------
merge_repo mergemain
merge_folder
echo two > "$task/src/a.txt" || abort "edit"
task_tip "the task's change"
git -C "$repo" switch -q main || abort "the main folder on main"
merge_run
check "merge: refused when the main folder is not on the base" \
  eval '[ "$rc" -eq 3 ] && said "not on the base" && on_branch "$repo" main && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && [ ! -e "$(lock_of "$repo")" ]'
git -C "$repo" switch -q dev || abort "back on dev"
{ git -C "$repo" branch other dev && git -C "$repo" symbolic-ref refs/heads/dev refs/heads/other; } || abort "a symbolic ref"
merge_run
check "merge: refused when the base is a symbolic ref to another branch, on which git then shows the main folder" \
  eval '[ "$rc" -eq 3 ] && said "not on the base" && [ "$(sha "$repo" refs/heads/other)" = "$start" ] && [ ! -e "$(lock_of "$repo")" ]'
{ git -C "$repo" update-ref --no-deref refs/heads/dev "$start" && git -C "$repo" branch -q -D other; } || abort "dev a branch again"
{ git -C "$repo" switch -q -c side && commit_file "$repo" side.txt side "a side branch" && git -C "$repo" switch -q dev &&
  git -C "$repo" merge -q --no-commit --no-ff side > /dev/null 2>&1; } || abort "a pending merge"
merge_run
check "merge: a pending git merge --no-commit in the main folder stops it" \
  eval '[ "$rc" -eq 3 ] && said "MERGE_HEAD" && untouched && [ "$(cat "$repo/src/a.txt")" = one ]'
git -C "$repo" merge --abort || abort "abort the pending merge"
blob="$(echo conflict | git -C "$repo" hash-object -w --stdin)" || abort "a blob"
printf '100644 %s 1\tconflict.txt\000100644 %s 2\tconflict.txt\000' "$blob" "$blob" | git -C "$repo" update-index -z --index-info || abort "an unmerged entry"
merge_run
check "merge: an unmerged entry in the main folder's index stops it" eval '[ "$rc" -eq 3 ] && said "unmerged" && untouched'
git -C "$repo" update-index --force-remove conflict.txt || abort "remove the unmerged entry"
git -C "$repo" config core.sparseCheckout true || abort "sparse checkout"
merge_run
check "merge: a main folder with a sparse checkout is refused" eval '[ "$rc" -eq 3 ] && said "sparse checkout" && untouched'
git -C "$repo" config --unset core.sparseCheckout || abort "no sparse checkout"
merge_run
check "merge: once the main folder is as it should be, the merge goes through" eval '[ "$rc" -eq 0 ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ]'

# --- merge: the paths the task changes (step 6a) ---------------------------------------
merge_repo mergepaths
echo gone > "$repo/gone.txt" && git -C "$repo" add gone.txt && git -C "$repo" commit -q -m "a file to delete" || abort "gone.txt"
merge_folder
{ echo two > "$task/src/a.txt" && git -C "$task" rm -q gone.txt && mkdir -p "$task/config" "$task/newdir" &&
  echo tracked > "$task/config/local.json" && git -C "$task" add -f config/local.json && echo new > "$task/newdir/file.txt"; } || abort "the task's change"
task_tip "the task changes, deletes, and adds"
echo staged > "$repo/src/a.txt" && git -C "$repo" add src/a.txt || abort "a staged change"
merge_run
check "merge: a staged change to a file the task changes stops it before anything changes" \
  eval '[ "$rc" -eq 3 ] && has_line STAGED=src/a.txt && untouched && [ "$(git -C "$repo" show :src/a.txt)" = staged ]'
git -C "$repo" reset -q -- src/a.txt && git -C "$repo" checkout -q -- src/a.txt || abort "undo the staged change"
echo edited > "$repo/src/a.txt" && rm -f "$repo/gone.txt" || abort "unstaged changes"
merge_run
check "merge: an unstaged edit and an unstaged deletion of files the task changes stop it before anything changes" \
  eval '[ "$rc" -eq 3 ] && has_line UNSTAGED=src/a.txt && has_line UNSTAGED=gone.txt && untouched && [ "$(cat "$repo/src/a.txt")" = edited ]'
git -C "$repo" checkout -q -- src/a.txt gone.txt || abort "undo the unstaged changes"
git -C "$repo" update-index --assume-unchanged src/a.txt && echo hidden-edit > "$repo/src/a.txt" || abort "assume-unchanged"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the hidden edit shows in git status"
merge_run
check "merge: a local edit that git status does not show, and the merge would overwrite, stops it before anything changes" \
  eval '[ "$rc" -eq 3 ] && has_line UNSTAGED=src/a.txt && untouched && [ "$(cat "$repo/src/a.txt")" = hidden-edit ]'
git -C "$repo" update-index --no-assume-unchanged src/a.txt && git -C "$repo" checkout -q -- src/a.txt || abort "undo the hidden edit"
mkdir -p "$repo/config" && echo only-copy > "$repo/config/local.json" || abort "an ignored file"
[ -z "$(git -C "$repo" status --porcelain)" ] || abort "the ignored file shows in git status"
merge_run
check "merge: an ignored file at a path the merge adds stops it, and stays" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=config/local.json && untouched && [ "$(cat "$repo/config/local.json")" = only-copy ]'
rm -rf "$repo/config" && echo a-file > "$repo/newdir" || abort "a file where a folder is needed"
merge_run
check "merge: an untracked file where the merge needs a folder stops it, and stays" \
  eval '[ "$rc" -eq 3 ] && has_line IN_THE_WAY=newdir && untouched && [ "$(cat "$repo/newdir")" = a-file ]'
rm -f "$repo/newdir" && git init -q "$repo/newdir" && echo theirs > "$repo/newdir/theirs.txt" || abort "another repository"
merge_run
check "merge: another repository above a path the merge adds stops it" \
  eval '[ "$rc" -eq 3 ] && has_line OTHER_REPOSITORY=newdir && untouched && [ "$(cat "$repo/newdir/theirs.txt")" = theirs ]'
rm -rf "$repo/newdir" && mkdir "$repo/newdir" && echo staged-new > "$repo/newdir/file.txt" && git -C "$repo" add -N newdir/file.txt || abort "an entry at an added path"
merge_run
check "merge: an index entry at a path the merge adds stops it" eval '[ "$rc" -eq 3 ] && has_line STAGED=newdir/file.txt && untouched'
git -C "$repo" rm -q --cached newdir/file.txt && rm -rf "$repo/newdir" || abort "undo the entry"
merge_run
check "merge: once nothing is in the way, the task's change, deletion, and additions merge" \
  eval '[ "$rc" -eq 0 ] && [ ! -e "$repo/gone.txt" ] && [ "$(cat "$repo/config/local.json")" = tracked ] && [ "$(cat "$repo/newdir/file.txt")" = new ] && [ -z "$(git -C "$repo" status --porcelain)" ]'

# A tracked file whose bytes git does not store: with these attributes git stores the
# line ends as LF, so the same text with CRLF on disk, once added, shows as unchanged.
merge_repo mergebytes
{ printf 'crlf.txt text eol=lf\n' > "$repo/.gitattributes" && printf 'one\ntwo\n' > "$repo/crlf.txt" &&
  git -C "$repo" add -A && git -C "$repo" commit -q -m "a text file"; } || abort "attributes"
merge_folder
printf 'one\ntwo\nthree\n' > "$task/crlf.txt" || abort "edit"
task_tip "the task changes the text file"
printf 'one\r\ntwo\r\n' > "$repo/crlf.txt" && git -C "$repo" add crlf.txt 2>/dev/null || abort "CRLF on disk"
if [ -z "$(git -C "$repo" status --porcelain)" ]; then
  merge_run
  check "merge: a file whose bytes differ from what git writes out while git status shows no change stops it, and keeps its bytes" \
    eval '[ "$rc" -eq 3 ] && has_line LOCAL_BYTES=crlf.txt && untouched && crlf_in "$repo/crlf.txt"'
else
  skip "merge: a file whose bytes git does not store: git shows the file as changed here"
fi

# Git writes a file with the attributes of the index, and the checks read the ones on
# disk: an unstaged change to a .gitattributes that applies to a file the task adds.
merge_repo mergeattributes
printf '# none yet\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m "attributes" || abort "attributes"
merge_folder
printf 'new\n' > "$task/new.txt" || abort "a new file"
task_tip "the task adds a file"
printf 'new.txt text eol=crlf\n' > "$repo/.gitattributes" || abort "an unstaged change to the attributes"
merge_run
check "merge: an unstaged change to a .gitattributes that the task does not touch stops it before anything changes" \
  eval '[ "$rc" -eq 3 ] && has_line UNSTAGED=.gitattributes && untouched && [ ! -e "$repo/new.txt" ]'

# A folder above a path the merge changes that leads out of the main folder: a link to a
# folder elsewhere that holds the same file, and a mount point. Git would write there.
merge_repo mergeout
merge_folder
echo two > "$task/src/a.txt" || abort "edit"
task_tip "the task's change"
mkdir -p "$tmp/mergeout/elsewhere" && cp "$repo/src/a.txt" "$tmp/mergeout/elsewhere/a.txt" || abort "a folder elsewhere"
if rm -rf "$repo/src" && make_link "$repo/src" "$tmp/mergeout/elsewhere" 2>/dev/null && [ -L "$repo/src" ]; then
  merge_run
  check "merge: a link or junction to a folder elsewhere above a path it changes stops it, and the file there stays" \
    eval '[ "$rc" -eq 3 ] && has_line THROUGH_LINK=src && untouched && [ "$(cat "$tmp/mergeout/elsewhere/a.txt")" = one ]'
else
  skip "merge: a link to a folder elsewhere above a path it changes: this system makes no such link"
fi
merge_repo mergemount
merge_folder
echo two > "$task/src/a.txt" || abort "edit"
task_tip "the task's change"
mkdir -p "$tmp/mergemount/elsewhere" && cp "$repo/src/a.txt" "$tmp/mergemount/elsewhere/a.txt" || abort "a folder elsewhere"
mounted=""
if unshare -rm true 2>/dev/null; then
  # A mount of its own for this one run: it goes when the run ends.
  out="$(cd "$repo" && unshare -rm bash -c 'mount --bind "$1" src && bash "$2" merge "$3" dev "$4" "$5" "$6"' _ \
    "$tmp/mergemount/elsewhere" "$wt_sh" "$task" "$tip" "$start" "$list" 2>"$tmp/stderr")"; rc=$?
  mounted=yes
elif [ -r /proc/self/mountinfo ] && sudo -n true 2>/dev/null && sudo -n mount --bind "$tmp/mergemount/elsewhere" "$repo/src" 2>/dev/null; then
  merge_run
  sudo -n umount "$repo/src" || abort "unmount the folder"
  mounted=yes
fi
if [ -n "$mounted" ]; then
  check "merge: a mount point above a path it changes stops it, and the file behind it stays" \
    eval '[ "$rc" -eq 3 ] && has_line MOUNT_POINT=src && untouched && [ "$(cat "$tmp/mergemount/elsewhere/a.txt")" = one ]'
else
  skip "merge: a mount point above a path it changes: this system gives the test no way to mount a folder"
fi

# --- merge: the update of the files (step 6b) ------------------------------------------
# merge_stops <case>: a repository with dev two commits long, gone.txt and other among
# them, and a task that changes src/a.txt and deletes gone.txt; the user's own work is in
# the main folder.
merge_stops() {
  merge_repo "$1"
  { echo gone > "$repo/gone.txt" && git -C "$repo" add gone.txt && git -C "$repo" commit -q -m "a file to delete" &&
    git -C "$repo" branch other; } || abort "dev"
  merge_folder
  { echo two > "$task/src/a.txt" && git -C "$task" rm -q gone.txt; } || abort "the task's change"
  task_tip "the task's change"
  own_work
}
merge_stops mergerefused
READ_TREE=refuse merge_with "$tmp/bin-merge"
check "merge: git refusing the update before it writes gives exit 3: nothing changed, and the lock is gone" \
  eval '[ "$rc" -eq 3 ] && said "nothing changed" && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && [ -f "$repo/gone.txt" ] && own_work_kept'

merge_stops mergeindexlock
: > "$repo/.git/index.lock" || abort "a leftover index.lock"
merge_run
check "merge: a leftover index.lock is reported with the command to remove it once no git process runs, and nothing changed" \
  eval '[ "$rc" -eq 3 ] && [ "$(val INDEX_LOCK)" = "$(git -C "$repo" rev-parse --path-format=absolute --git-path index).lock" ] && said "rm -- " && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && own_work_kept'
check "merge: the leftover index.lock is not removed, and commands that only read still show the main folder" \
  eval '[ -e "$repo/.git/index.lock" ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ]'
rm -f "$repo/.git/index.lock" || abort "remove index.lock"
rm -f "$tmp/locked-once"
READ_TREE=lock-once merge_with "$tmp/bin-merge"
check "merge: an index.lock that is gone after a second is waited for, and the merge goes through" \
  eval '[ "$rc" -eq 0 ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && [ ! -e "$repo/.git/index.lock" ] && own_work_kept'

# Where the file system ignores case, a path that the task renames by case alone already
# names the file it renames: a refusal of git before it writes leaves both as they were.
merge_repo mergecase
echo case > "$repo/Case.txt" && git -C "$repo" add Case.txt && git -C "$repo" commit -q -m "a file" || abort "Case.txt"
merge_folder
git -C "$task" mv Case.txt case.txt && git -C "$task" commit -q -m "renamed by case alone" || abort "a rename by case alone"
tip="$(sha "$task" HEAD)"
own_work
: > "$repo/.git/index.lock" || abort "a leftover index.lock"
merge_run
check "merge: git refusing to update a task that renames a file by case alone gives exit 3, with nothing changed" \
  eval '[ "$rc" -eq 3 ] && [ -n "$(val INDEX_LOCK)" ] && ! has_line NOT_AS_BEFORE=case.txt && untouched && [ "$(git -C "$repo" ls-files -- Case.txt case.txt)" = Case.txt ] && own_work_kept'
rm -f "$repo/.git/index.lock" || abort "remove index.lock"
merge_run
check "merge: a task that renames a file by case alone merges" \
  eval '[ "$rc" -eq 0 ] && [ "$(git -C "$repo" ls-files -- Case.txt case.txt)" = case.txt ] && [ "$(cat "$repo/case.txt")" = case ] && [ -z "$(git -C "$repo" status --porcelain -- Case.txt case.txt)" ] && own_work_kept'

merge_stops mergehalf
READ_TREE=half HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" merge_with "$tmp/bin-merge"
check "merge: an update that git reports as failed after it wrote is put back from the copies, releases the lock, and exits 3" \
  eval '[ "$rc" -eq 3 ] && has_line NOT_AS_BEFORE=src/a.txt && has_line PUT_BACK=yes && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'

merge_stops mergereadonly
mkdir -p "$repo/zz" && echo z > "$repo/zz/z.txt" && git -C "$repo" add zz && git -C "$repo" commit -q -m "a folder" || abort "a folder zz"
git -C "$task" rebase -q dev > /dev/null || abort "the task on the new base"
echo zz-two > "$task/zz/z.txt" && git -C "$task" commit -qam "the task changes zz too" || abort "the task changes zz"
start="$(sha "$repo" dev)"
tip="$(sha "$task" HEAD)"
if chmod 555 "$repo/zz" 2>/dev/null && [ "$(id -u 2>/dev/null)" != 0 ] && ! ( : > "$repo/zz/probe" ) 2>/dev/null; then
  merge_run
  chmod 755 "$repo/zz"
  check "merge: an update that fails halfway at a read-only folder is put back: what it wrote, and what it deleted, and the lock goes" \
    eval '[ "$rc" -eq 3 ] && has_line NOT_AS_BEFORE=src/a.txt && has_line PUT_BACK=yes && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ "$(cat "$repo/zz/z.txt")" = z ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'
else
  chmod 755 "$repo/zz" 2>/dev/null
  rm -f "$repo/zz/probe"
  skip "merge: an update that fails halfway at a read-only folder: this system lets a read-only folder be written"
fi

merge_stops mergesignal
READ_TREE=term merge_with "$tmp/bin-merge"
check "merge: a signal after the update began keeps the lock and its journal, and exits 5" \
  eval '[ "$rc" -eq 5 ] && lock_kept 6b && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && own_work_kept'

# --- merge: the files, then the base (step 6c), and the result (step 6d) ---------------
merge_stops mergekept
READ_TREE=keep KEEP=gone.txt KEEP_BLOB="$start:gone.txt" merge_with "$tmp/bin-merge"
check "merge: a file the update could not delete, as one a program holds open on Windows, stops it before the base moves, with the lock kept" \
  eval '[ "$rc" -eq 5 ] && has_line NOT_DELETED=gone.txt && lock_kept 6c && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && said "merge-resume" && own_work_kept'
resume_run
check "merge-resume: after that stop it changes nothing and asks whether to finish or put back, and the lock stays" \
  eval '[ "$rc" -eq 5 ] && [ "$(val ASK)" = finish-or-back ] && lock_kept 6c && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && [ "$(cat "$repo/src/a.txt")" = two ] && [ -f "$repo/gone.txt" ]'
resume_run finish
check "merge-resume finish: a file git could not delete, still as the merge found it, is deleted, and the merge goes through" \
  eval '[ "$rc" -eq 0 ] && [ "$(val MERGED)" = task/feat ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && [ ! -e "$repo/gone.txt" ] && [ ! -e "$(lock_of "$repo")" ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'
merge_stops mergekeptother
READ_TREE=keep KEEP=gone.txt merge_with "$tmp/bin-merge"
resume_run finish
check "merge-resume finish: a file git could not delete whose bytes changed since stays, is named, and the lock stays" \
  eval '[ "$rc" -eq 5 ] && has_line NOT_DELETED=gone.txt && [ "$(cat "$repo/gone.txt")" = "held open" ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && [ -d "$(lock_of "$repo")" ] && own_work_kept'

merge_stops mergeleft
READ_TREE=leave merge_with "$tmp/bin-merge"
check "merge: a main folder switched to another branch before the base moves stops it, with the lock kept" \
  eval '[ "$rc" -eq 5 ] && [ "$(val BRANCH)" = other ] && lock_kept 6c && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && [ "$(sha "$repo" refs/heads/other)" = "$start" ] && own_work_kept'

merge_stops mergereset
echo staged > "$repo/c.txt" && git -C "$repo" add c.txt || abort "a staged file of the user's"
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF='"$git_real" -C "$dir" reset -q --soft "$RACE_TO"' merge_with "$tmp/bin-merge"
check "merge: a compare-and-swap that refuses after a reset of the base from the main folder puts the files and the index back, and exits 3" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = no ] && has_line PUT_BACK=yes && [ "$(val BASE_SHA)" = "$(sha "$repo" "$start~1")" ] && [ "$(sha "$repo" refs/heads/dev)" = "$(sha "$repo" "$start~1")" ] && [ ! -e "$(lock_of "$repo")" ] && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ "$(git -C "$repo" diff --cached --name-only "$start")" = c.txt ] && own_work_kept'

merge_stops mergeresetelsewhere
RACE_TO="$(sha "$repo" "$start~1")" TASK_DIR="$task" UPDATE_REF='"$git_real" -C "$TASK_DIR" update-ref refs/heads/dev "$RACE_TO"' merge_with "$tmp/bin-merge"
check "merge: the same reset made from another worktree gets the files put back too" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ "$(sha "$repo" refs/heads/dev)" = "$(sha "$repo" "$start~1")" ] && [ ! -e "$(lock_of "$repo")" ] && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && own_work_kept'

merge_stops mergeresetwritten
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF='"$git_real" -C "$dir" update-ref refs/heads/dev "$RACE_TO" && echo saved meanwhile > "$dir/src/a.txt"' merge_with "$tmp/bin-merge"
check "merge: a compare-and-swap that refuses after someone wrote an updated file puts nothing back, names the path, and keeps the lock" \
  eval '[ "$rc" -eq 5 ] && has_line NOT_UPDATED=src/a.txt && ! has_line PUT_BACK=yes && lock_kept 6c && [ "$(cat "$repo/src/a.txt")" = "saved meanwhile" ] && [ ! -e "$repo/gone.txt" ] && own_work_kept'

merge_repo mergeresetignored
{ echo p > "$repo/p" && git -C "$repo" add p && git -C "$repo" commit -q -m "a file p"; } || abort "a file p"
merge_folder
{ git -C "$task" rm -q p && mkdir "$task/p" && echo x > "$task/p/x.txt"; } || abort "the task makes a folder of p"
task_tip "p becomes a folder"
own_work
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF='"$git_real" -C "$dir" update-ref refs/heads/dev "$RACE_TO" && echo built > "$dir/p/build.log" && echo "p/build.log" >> "$dir/.git/info/exclude"' merge_with "$tmp/bin-merge"
check "merge: a compare-and-swap that refuses after a program wrote an ignored file into a folder the task made of a file puts nothing back, and that file stays" \
  eval '[ "$rc" -eq 5 ] && has_line IN_THE_WAY=p/build.log && ! has_line PUT_BACK=yes && [ "$(cat "$repo/p/build.log")" = built ] && [ -d "$(lock_of "$repo")" ] && own_work_kept'

# The base moves to a commit that holds the task's addition and not its edit: the change
# is not in the base, so the lock stays. Every path the task changes is compared.
merge_stops mergepartial
echo added > "$task/added.txt" || abort "an added file"
task_tip "the task adds a file too"
{ GIT_INDEX_FILE="$tmp/mergepartial/index" git -C "$repo" read-tree "$start" &&
  blob="$(echo added | git -C "$repo" hash-object -w --stdin)" &&
  GIT_INDEX_FILE="$tmp/mergepartial/index" git -C "$repo" update-index --add --cacheinfo "100644,$blob,added.txt" &&
  partial="$(git -C "$repo" commit-tree -p "$start" -m "the addition alone" "$(GIT_INDEX_FILE="$tmp/mergepartial/index" git -C "$repo" write-tree)")"; } \
  || abort "a commit that holds the addition alone"
RACE_TO="$partial" UPDATE_REF='"$git_real" -C "$dir" update-ref refs/heads/dev "$RACE_TO"' merge_with "$tmp/bin-merge"
check "merge: a base moved to a commit that holds only part of the task's change gets the files put back, and exits 3" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = no ] && has_line PUT_BACK=yes && [ "$(sha "$repo" refs/heads/dev)" = "$partial" ] && [ ! -e "$repo/added.txt" ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'

merge_stops mergecommitted
UPDATE_REF='"$git_real" -C "$dir" commit -q -m "a commit of the user"' merge_with "$tmp/bin-merge"
check "merge: a commit made in the main folder before the move leaves the files as they are, releases the lock, and exits 3" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = yes ] && [ ! -e "$(lock_of "$repo")" ] && [ "$(git -C "$repo" log -1 --format=%s dev)" = "a commit of the user" ] && [ "$(cat "$repo/src/a.txt")" = two ] && [ ! -e "$repo/gone.txt" ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'
run_in "$task" rebase dev "$tip" "$start"
check "merge: after that commit, the task's rebase finds its change already in the base" \
  eval '[ "$rc" -eq 0 ] && [ "$(val NOTHING_TO_MERGE)" = yes ]'

# A task of two commits that change one line: replaying the first onto a base that holds
# the last would conflict, so the rebase replays nothing when the base's tip holds the
# task's version of every path the task changed.
merge_stops mergecommittedtwo
echo three > "$task/src/a.txt" && git -C "$task" commit -qam "the task's second commit" || abort "a second commit"
tip="$(sha "$task" HEAD)"
UPDATE_REF='"$git_real" -C "$dir" commit -q -m "a commit of the user"' merge_with "$tmp/bin-merge"
check "merge: a commit made in the main folder before the move, of a task of two commits, leaves the files and exits 3" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = yes ] && [ ! -e "$(lock_of "$repo")" ] && [ "$(cat "$repo/src/a.txt")" = three ] && own_work_kept'
run_in "$task" rebase dev "$tip" "$start"
check "merge: after that commit, the rebase of a task whose two commits change one line finds its change in the base, with no conflict" \
  eval '[ "$rc" -eq 0 ] && [ "$(val NOTHING_TO_MERGE)" = yes ] && [ "$(sha "$task" HEAD)" = "$(sha "$repo" refs/heads/dev)" ] && on_branch "$task" task/feat && ! in_rebase "$task"'

# A task whose second commit undoes its first changes nothing in all. After a commit in
# the main folder takes in a staged change of the user's to that file, the merge finds
# nothing of the task missing from the base, and the rebase replays nothing either.
merge_repo mergenetempty
merge_folder
{ echo two > "$task/src/a.txt" && git -C "$task" commit -qam "a change" && echo one > "$task/src/a.txt" &&
  git -C "$task" commit -qam "the change undone"; } || abort "a change and its undoing"
tip="$(sha "$task" HEAD)"
echo mine > "$repo/src/a.txt" && git -C "$repo" add src/a.txt || abort "a staged change of the user's"
UPDATE_REF='"$git_real" -C "$dir" commit -q -m "a commit of the user"' merge_with "$tmp/bin-merge"
check "merge: a commit made in the main folder before the move, of a task that changes nothing in all, exits 3 with the change in the base" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = yes ] && [ ! -e "$(lock_of "$repo")" ] && [ "$(cat "$repo/src/a.txt")" = mine ]'
run_in "$task" rebase dev "$tip" "$start"
check "merge: after that commit, the rebase of a task that changes nothing in all replays nothing, and finds nothing to merge" \
  eval '[ "$rc" -eq 0 ] && [ "$(val NOTHING_TO_MERGE)" = yes ] && [ "$(sha "$task" HEAD)" = "$(sha "$repo" refs/heads/dev)" ] && ! in_rebase "$task"'

# A task whose earlier commit tracks a generated file that a later one stops tracking and
# ignores, with the file left on disk: a rebase that replays nothing writes no such path,
# so that file does not stop it.
merge_stops mergegenerated
{ mkdir -p "$task/gen" && echo generated > "$task/gen/out.txt" && git -C "$task" add gen/out.txt &&
  git -C "$task" commit -q -m "tracks a generated file" && git -C "$task" rm -q --cached gen/out.txt &&
  echo 'gen/' >> "$task/.gitignore" && git -C "$task" add .gitignore && git -C "$task" commit -q -m "ignores it"; } \
  || abort "a generated file tracked, then ignored"
tip="$(sha "$task" HEAD)"
[ -z "$(git -C "$task" status --porcelain --untracked-files=all)" ] || abort "the generated file shows as a change"
UPDATE_REF='"$git_real" -C "$dir" commit -q -m "a commit of the user"' merge_with "$tmp/bin-merge"
check "merge: a commit made in the main folder before the move, of a task that tracked a file and then ignored it, exits 3 with the change in the base" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = yes ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'
run_in "$task" rebase dev "$tip" "$start"
check "merge: after that commit, the task's rebase replays nothing, finds its change in the base, and leaves the ignored file" \
  eval '[ "$rc" -eq 0 ] && [ "$(val NOTHING_TO_MERGE)" = yes ] && [ "$(cat "$task/gen/out.txt")" = generated ] && on_branch "$task" task/feat && ! in_rebase "$task"'

merge_stops mergesymref
UPDATE_REF='"$git_real" -C "$dir" symbolic-ref refs/heads/dev refs/heads/other' merge_with "$tmp/bin-merge"
check "merge: a base that became a symbolic ref to another branch before the move is moved itself, and the other branch stays" \
  eval '[ "$rc" -eq 0 ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && [ "$(sha "$repo" refs/heads/other)" = "$start" ] && ! git -C "$repo" symbolic-ref -q refs/heads/dev > /dev/null && own_work_kept'

# --- merge: the lock that another command holds (step 7) -------------------------------
merge_repo mergelock
merge_folder
echo two > "$task/src/a.txt" || abort "edit"
task_tip "the task's change"
lock="$(lock_of "$repo")"
# hold_merge_lock <operation> <pid> [<journal lines>]: holds the lock as that command would.
hold_merge_lock() {
  mkdir "$lock" && printf 'holder: task/other\noperation: %s\ntime: 2026-01-01T00:00:00Z\npid: %s\n' "$1" "$2" > "$lock/holder" || abort "hold the lock"
  [ -z "${3:-}" ] || printf '%s' "$3" > "$lock/journal" || abort "a journal"
}
merge_waiting() { out="$(cd "$repo" && WORKTREE_LOCK_WAIT="$1" bash "$wt_sh" merge "$task" dev "$tip" "$start" "$list" 2>"$tmp/stderr")"; rc=$?; }
sleep 300 &
holder=$!
hold_merge_lock merge "$holder"
merge_waiting 1
check "merge: the lock of a merge that still runs and has written no journal yet stops it, with no command to remove the lock" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_HOLDER_RUNS)" = yes ] && [ "$(val LOCK_LEFT_BEHIND)" = no ] && ! said "rm -r" && [ -f "$lock/holder" ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ]'
rm -r "$lock" || abort "release the lock"
hold_merge_lock switch "$holder"
merge_waiting 1
check "merge: the lock that a switch of task new holds while it runs stops it, with no command to remove the lock" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_OPERATION)" = switch ] && [ "$(val LOCK_HOLDER_RUNS)" = yes ] && ! said "rm -r" && [ -f "$lock/holder" ]'
rm -f "$tmp/waiting.rc"
( cd "$repo" && WORKTREE_LOCK_WAIT=60 bash "$wt_sh" merge "$task" dev "$tip" "$start" "$list" > "$tmp/waiting.out" 2> "$tmp/waiting.err"; echo "$?" > "$tmp/waiting.rc" ) &
waiter=$!
sleep 3
check "merge: while a switch holds the lock, the merge waits, and nothing changes" \
  eval '[ ! -e "$tmp/waiting.rc" ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && [ "$(cat "$repo/src/a.txt")" = one ]'
rm -r "$lock" || abort "release the lock"
wait "$waiter"
out="$(cat "$tmp/waiting.out")"; rc="$(cat "$tmp/waiting.rc")"; cp "$tmp/waiting.err" "$tmp/stderr"
check "merge: once the switch let go of the lock, the merge goes on" \
  eval '[ "$rc" -eq 0 ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && [ ! -e "$lock" ]'
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null
git -C "$repo" reset -q --hard "$start" || abort "back to the accepted base"
true &
gone=$!
wait "$gone"
hold_merge_lock merge "$gone" "$(printf 'branch: task/other\nstep: 6a\nstep: 6b\nstep: 6c\n')"
merge_waiting 0
check "merge: the lock of an ended merge whose journal shows a step open names that task, and gives no command to remove the lock" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_OPEN)" = yes ] && [ "$(val LOCK_STEP)" = 6c ] && [ "$(val LOCK_LEFT_BEHIND)" = no ] && said "task/other" && ! said "rm -r" && [ -f "$lock/journal" ]'
rm -r "$lock" || abort "remove the lock"
hold_merge_lock merge "$gone" "$(printf 'branch: task/other\nstep: 6a\nstep: 6b\nstep: 6c\nstep: 6d\nend: exit 0\n')"
merge_waiting 0
check "merge: a lock whose merge has ended with no step open is reported as left behind, with the command to remove it, and left alone" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_OPEN)" = no ] && [ "$(val LOCK_LEFT_BEHIND)" = yes ] && said "rm -r -- '"'"'$lock'"'"'" && [ -f "$lock/holder" ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ]'
rm -r "$lock" || abort "remove the lock"
hold_merge_lock merge "$gone" "$(printf 'branch: task/other\nstep: 6a\n')"
merge_waiting 0
check "merge: a lock whose merge ended during its checks is reported as left behind" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_STEP)" = 6a ] && [ "$(val LOCK_LEFT_BEHIND)" = yes ] && said "rm -r"'
rm -r "$lock" || abort "remove the lock"
hold_merge_lock merge "not-a-process"
merge_waiting 0
check "merge: a lock whose holder cannot be told to run or not is reported so, with no command to remove it" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_HOLDER_RUNS)" = unknown ] && [ "$(val LOCK_LEFT_BEHIND)" = unknown ] && ! said "rm -r" && [ -d "$lock" ]'
rm -r "$lock" || abort "remove the lock"

# --- merge: the way back, and the recovery (4.7, step 6; D16) ---------------------------
# In these cases the stand-in's update-ref first moves the base to the commit before the
# accepted base, so that the compare-and-swap refuses.
reset_ref='"$git_real" -C "$dir" update-ref refs/heads/dev "$RACE_TO"'
printf 'one\n' > "$tmp/one-lf" && printf 'two\r\n' > "$tmp/two-crlf" || abort "files of known bytes"

merge_stops mergebackhalf
echo staged > "$repo/c.txt" && git -C "$repo" add c.txt || abort "a staged file of the user's"
index_before="$(git -C "$repo" ls-files -s)"
rm -f "$tmp/read-tree-seen"
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF="$reset_ref" READ_TREE_BACK=half HALF_PATH=src/a.txt HALF_BLOB="$start:src/a.txt" \
  merge_with "$tmp/bin-merge"
rm -f "$tmp/read-tree-seen"
check "merge: a way back cut short, with a staged change of the user's to another file, leaves the accepted base's files, step 6a's index, and that staged change" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ ! -e "$(lock_of "$repo")" ] && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ "$(git -C "$repo" ls-files -s)" = "$index_before" ] && own_work_kept'

merge_stops mergebackcrash
rm -f "$tmp/read-tree-seen"
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF="$reset_ref" READ_TREE_BACK=crash crash_with "$tmp/bin-merge"
rm -f "$tmp/read-tree-seen"
check "merge: a run that ends during the way back leaves the lock, with the way back open in its journal" \
  eval '[ "$rc" -ne 0 ] && lock_kept back'
{ echo staged > "$repo/src/a.txt" && git -C "$repo" add src/a.txt && echo "edited again" > "$repo/src/a.txt"; } || abort "the user's change after the run ended"
staged_blob="$(git -C "$repo" rev-parse :src/a.txt)"
resume_run
check "merge-resume: after a way back cut short, a file the user staged and edited again stays as it is, with its entry, and both are named; the rest is put back" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && has_line LEFT_ENTRY=src/a.txt && [ "$(cat "$repo/src/a.txt")" = "edited again" ] && [ "$(git -C "$repo" rev-parse :src/a.txt)" = "$staged_blob" ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ -z "$(git -C "$repo" diff --cached --name-only "$start" -- gone.txt)" ] && lock_kept back && own_work_kept'

merge_stops mergebackkept
echo added > "$task/added.txt" || abort "an added file"
task_tip "the task adds a file too"
rm -f "$tmp/read-tree-seen"
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF="$reset_ref" READ_TREE_BACK=keep KEEP=added.txt KEEP_BLOB="$tip:added.txt" \
  merge_with "$tmp/bin-merge"
rm -f "$tmp/read-tree-seen"
check "merge: a way back that git reports as done while the task's file it could not delete is still there is looked at, and that file goes" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ ! -e "$repo/added.txt" ] && [ ! -e "$(lock_of "$repo")" ] && index_as_start && [ "$(git -C "$repo" diff --name-only)" = b.txt ] && own_work_kept'

merge_stops mergebackreadonly
{ mkdir -p "$task/new" && echo added > "$task/new/added.txt"; } || abort "an added file in a new folder"
task_tip "the task adds a folder"
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF='"$git_real" -C "$dir" update-ref refs/heads/dev "$RACE_TO" && chmod 555 "$dir/new"' merge_with "$tmp/bin-merge"
if [ "$(id -u 2>/dev/null)" != 0 ] && [ -d "$repo/new" ] && ! ( : > "$repo/new/probe" ) 2>/dev/null; then
  check "merge: a way back that git reports as done while a file it could not delete is still there keeps the lock, and names that file" \
    eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=new/added.txt && ! has_line PUT_BACK=yes && lock_kept back && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && own_work_kept'
  chmod 755 "$repo/new"
  resume_run
  check "merge-resume: once that file can be deleted, the restart puts the rest back and lets go of the lock" \
    eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ ! -e "$repo/new" ] && [ ! -e "$(lock_of "$repo")" ] && index_as_start && [ "$(git -C "$repo" diff --name-only)" = b.txt ] && own_work_kept'
else
  chmod 755 "$repo/new" 2>/dev/null
  rm -f "$repo/new/probe"
  skip "merge: a way back that cannot delete a file in a read-only folder: this system lets a read-only folder be written"
  skip "merge-resume: the restart after that way back: this system lets a read-only folder be written"
fi

if can_hold; then
  merge_stops mergebackheld
  echo added > "$task/added.txt" || abort "an added file"
  task_tip "the task adds a file too"
  RACE_TO="$(sha "$repo" "$start~1")" HOLD="$tmp/hold.sh" HELD="$tmp/held" RELEASE="$tmp/release" \
    UPDATE_REF='"$git_real" -C "$dir" update-ref refs/heads/dev "$RACE_TO" && bash "$HOLD" "$dir/added.txt" "$HELD" "$RELEASE"' merge_with "$tmp/bin-merge"
  check "merge: on Windows, a way back that cannot delete a file a program holds open keeps the lock, and names that file" \
    eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=added.txt && lock_kept back && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && own_work_kept'
  let_go
  resume_run
  check "merge-resume: on Windows, once the program let go of it, the restart deletes that file and lets go of the lock" \
    eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ ! -e "$repo/added.txt" ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'

  merge_stops mergeheld
  hold_open "$repo/src/a.txt" || abort "hold src/a.txt open"
  merge_run
  let_go
  check "merge: on Windows, an update that fails halfway at a file a program holds open is put back" \
    eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'

  merge_stops mergeheldgone
  hold_open "$repo/gone.txt" || abort "hold gone.txt open"
  merge_run
  check "merge: on Windows, a file the task deletes that a program holds open stops the merge before the base moves, with the lock kept" \
    eval '[ "$rc" -eq 5 ] && has_line NOT_DELETED=gone.txt && lock_kept 6c && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && own_work_kept'
  let_go
  resume_run finish
  check "merge-resume finish: on Windows, once the program let go of that file, it is deleted and the merge goes through" \
    eval '[ "$rc" -eq 0 ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && [ ! -e "$repo/gone.txt" ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'
else
  skip "merge: a way back at a file a program holds open: only Windows keeps such a file from being deleted, with PowerShell to hold it"
  skip "merge-resume: the restart after that way back: only on Windows"
  skip "merge: an update that fails halfway at a file a program holds open: only on Windows"
  skip "merge: a file the task deletes that a program holds open: only on Windows"
  skip "merge-resume finish: the file a program held open: only on Windows"
fi

# Step 6b writes with the task's attributes; the copy gives back the bytes that were there.
merge_repo mergeattrsback
{ printf 'src/*.txt -text\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m "attributes"; } \
  || abort "a .gitattributes file"
merge_folder
{ git -C "$task" config core.safecrlf false && printf 'src/*.txt text eol=crlf\n' > "$task/.gitattributes" && echo two > "$task/src/a.txt"; } || abort "the task's change"
task_tip "the task changes the attributes too"
own_work
READ_TREE=files merge_with "$tmp/bin-merge"
check "merge: a merge cut short of a task that also changes .gitattributes writes a file back from the copy, with the bytes it had before" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && cmp -s "$tmp/one-lf" "$repo/src/a.txt" && [ "$(cat "$repo/.gitattributes")" = "src/*.txt -text" ] && untouched && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'

merge_repo mergefilefolder
{ echo p > "$repo/p" && git -C "$repo" add p && git -C "$repo" commit -q -m "a file p"; } || abort "a file p"
merge_folder
{ git -C "$task" rm -q p && mkdir "$task/p" && echo x > "$task/p/x.txt"; } || abort "the task makes a folder of p"
task_tip "p becomes a folder"
own_work
READ_TREE=files merge_with "$tmp/bin-merge"
check "merge: a merge cut short of a task that turns a file into a folder is put back in the order that works" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ -f "$repo/p" ] && [ "$(cat "$repo/p")" = p ] && untouched && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'

merge_repo mergefolderfile
{ mkdir -p "$repo/d" && echo x > "$repo/d/x.txt" && git -C "$repo" add d && git -C "$repo" commit -q -m "a folder d"; } || abort "a folder d"
merge_folder
{ git -C "$task" rm -q -r d && echo d > "$task/d"; } || abort "the task makes a file of d"
task_tip "d becomes a file"
own_work
READ_TREE=files merge_with "$tmp/bin-merge"
check "merge: a merge cut short of a task that turns a folder into a file is put back in the order that works" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ "$(cat "$repo/d/x.txt")" = x ] && untouched && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'

# --- merge-resume: the restart (4.7, steps 6 and 7; 4.8) ---------------------------------
merge_stops mergecrashbetween
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
check "merge: a run that ends between the update of the files and the move of the base leaves the lock, with step 6c open" \
  eval 'lock_kept 6c && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && [ "$(cat "$repo/src/a.txt")" = two ]'
out="$(cd "$repo" && WORKTREE_LOCK_WAIT=0 bash "$wt_sh" merge "$task" dev "$tip" "$start" "$list" 2>"$tmp/stderr")"; rc=$?
check "merge: a merge that finds the lock of a merge whose journal shows a step open names that task and merge-resume, and gives no command to remove the lock" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_OPEN)" = yes ] && [ "$(val LOCK_STEP)" = 6c ] && [ "$(val LOCK_LEFT_BEHIND)" = no ] && said "task/feat" && said "merge-resume" && ! said "rm -r" && lock_kept 6c'
resume_run finish back
check "merge-resume: two choices: usage error" eval '[ "$rc" -eq 2 ] && lock_kept 6c'
resume_run sideways
check "merge-resume: an unknown argument: usage error" eval '[ "$rc" -eq 2 ] && lock_kept 6c'
run_in "$task" merge-resume
check "merge-resume: refused outside the main folder" eval '[ "$rc" -eq 3 ] && lock_kept 6c'
resume_run
check "merge-resume: a restart after a run that ended between the update and the move recognizes it, changes nothing, and asks" \
  eval '[ "$rc" -eq 5 ] && [ "$(val ASK)" = finish-or-back ] && [ "$(val RESUMED_AT)" = 6c ] && lock_kept 6c && [ "$(cat "$repo/src/a.txt")" = two ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ]'
# The claim of another restart, a file that holds its process: one that runs, one whose
# process is not known, and one whose process ended before it wrote the holder file.
claim="$(lock_of "$repo")/resume-of-$(sed -n 's/^pid: //p' "$(lock_of "$repo")/holder")"
sleep 300 &
claimer=$!
echo "$claimer" > "$claim" || abort "the claim of a restart that runs"
resume_run finish --holder-ended
check "merge-resume: a merge that another restart has taken over, which still runs, is refused, also with --holder-ended, and nothing changes" \
  eval '[ "$rc" -eq 3 ] && said "another merge-resume" && lock_kept 6c && [ "$(cat "$repo/src/a.txt")" = two ] && [ "$(cat "$claim")" = "$claimer" ] && [ ! -e "$claim.again" ]'
kill "$claimer" 2>/dev/null
wait "$claimer" 2>/dev/null
echo not-a-process > "$claim" || abort "a claim whose process cannot be told"
resume_run finish
check "merge-resume: a claim whose restart cannot be told to run or not is not taken over without --holder-ended" \
  eval '[ "$rc" -eq 3 ] && said "--holder-ended" && lock_kept 6c && [ ! -e "$claim.again" ] && [ "$(cat "$repo/src/a.txt")" = two ]'
true &
gone=$!
wait "$gone"
echo "$gone" > "$claim" || abort "the claim of a restart that has ended"
resume_run finish
check "merge-resume finish: a claim left by a restart that ended before it took the lock over does not block the next one; the base moves, and the lock goes" \
  eval '[ "$rc" -eq 0 ] && [ "$(val MERGED)" = task/feat ] && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ] && [ ! -e "$(lock_of "$repo")" ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'
resume_run
check "merge-resume: with no merge lock it is refused, and nothing changes" eval '[ "$rc" -eq 3 ] && said "no merge lock" && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ]'

merge_stops mergecrashback
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
resume_run back
check "merge-resume back: after a run that ended between the update and the move, the files and the index are put back, and the lock goes" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'

# A link or junction that takes the place of a folder after the run ended: nothing is
# written through it, neither by the way back nor by the recovery.
merge_stops mergecrashlinkback
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
mkdir -p "$tmp/mergecrashlinkback/elsewhere" && echo two > "$tmp/mergecrashlinkback/elsewhere/a.txt" || abort "a folder elsewhere"
if rm -rf "$repo/src" && make_link "$repo/src" "$tmp/mergecrashlinkback/elsewhere" 2>/dev/null && [ -L "$repo/src" ]; then
  resume_run back
  check "merge-resume back: a link or junction that took the place of a folder above a path stops it before the way back; nothing is put back, and the file there stays" \
    eval '[ "$rc" -eq 5 ] && has_line THROUGH_LINK=src && ! has_line PUT_BACK=yes && lock_kept 6c && [ "$(cat "$tmp/mergecrashlinkback/elsewhere/a.txt")" = two ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && own_work_kept'
else
  skip "merge-resume back: a link that took the place of a folder: this system makes no such link"
fi

merge_stops mergecrashlinkinside
READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
mkdir -p "$tmp/mergecrashlinkinside/elsewhere" && echo two > "$tmp/mergecrashlinkinside/elsewhere/a.txt" || abort "a folder elsewhere"
if rm -rf "$repo/src" && make_link "$repo/src" "$tmp/mergecrashlinkinside/elsewhere" 2>/dev/null && [ -L "$repo/src" ]; then
  resume_run
  check "merge-resume: the recovery writes nothing through a link or junction that took the place of a folder, and names the path behind it" \
    eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && ! has_line PUT_BACK=yes && lock_kept 6b && [ "$(cat "$tmp/mergecrashlinkinside/elsewhere/a.txt")" = two ] && own_work_kept'
else
  skip "merge-resume: the recovery and a link that took the place of a folder: this system makes no such link"
fi

merge_stops mergecrashelsewhere
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
git -C "$repo" update-ref refs/heads/dev "$start~1" || abort "the base moves elsewhere"
resume_run finish
check "merge-resume: a choice where the merge asks none is refused, and nothing changes" \
  eval '[ "$rc" -eq 3 ] && lock_kept 6c && [ "$(cat "$repo/src/a.txt")" = two ]'
resume_run
check "merge-resume: a base that moved elsewhere since the run ended gets the files put back, and stays where it is" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = no ] && has_line PUT_BACK=yes && [ "$(sha "$repo" refs/heads/dev)" = "$(sha "$repo" "$start~1")" ] && [ "$(cat "$repo/src/a.txt")" = one ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'

# The user commits the task's change on the base after the run ended, then stages an
# edit: the base holds the change, so the files and the index stay as they are.
merge_stops mergecrashcommitted
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
{ git -C "$repo" commit -q -m "the task's change, committed by hand" && echo three > "$repo/src/a.txt" && git -C "$repo" add src/a.txt; } \
  || abort "the user's commit and staged edit"
committed="$(sha "$repo" refs/heads/dev)"
resume_run
check "merge-resume: a base that took the task's change since the run ended, with an edit staged after it, keeps the files and the index as they are, and the lock goes" \
  eval '[ "$rc" -eq 3 ] && [ "$(val CHANGE_IN_BASE)" = yes ] && ! has_line PUT_BACK=yes && [ "$(sha "$repo" refs/heads/dev)" = "$committed" ] && [ "$(cat "$repo/src/a.txt")" = three ] && [ ! -e "$repo/gone.txt" ] && [ "$(git -C "$repo" diff --cached --name-only)" = src/a.txt ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'

# A sparse checkout turned on after the run ended: git would apply its rules to every
# path, beyond the paths a restart checks.
merge_stops mergecrashsparse
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
{ git -C "$repo" config core.sparseCheckout true && printf '/src/\n' > "$repo/.git/info/sparse-checkout"; } || abort "a sparse checkout"
resume_run back
check "merge-resume back: a main folder with a sparse checkout is refused before the way back, and nothing changes" \
  eval '[ "$rc" -eq 3 ] && said "sparse checkout" && lock_kept 6c && [ "$(cat "$repo/src/a.txt")" = two ] && [ ! -e "$repo/gone.txt" ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && own_work_kept'

# A task that turns the folder d into a link to a folder that holds the same file, cut
# short once the link is made: the link goes, and the file under d is written back.
mkdir -p "$tmp/link-probe-target" || abort "a folder to link to"
MSYS=winsymlinks:nativestrict ln -s "$tmp/link-probe-target" "$tmp/link-probe" 2>/dev/null || true
if [ -L "$tmp/link-probe" ]; then
  merge_repo mergecrashtasklink
  { mkdir -p "$repo/d" "$repo/other" && echo same > "$repo/d/a.txt" && echo same > "$repo/other/a.txt" &&
    git -C "$repo" add d other && git -C "$repo" commit -q -m "two folders" && git -C "$repo" config core.symlinks true; } || abort "two folders"
  merge_folder
  { git -C "$task" rm -q -r d && MSYS=winsymlinks:nativestrict ln -s other "$task/d"; } || abort "the task makes a link of d"
  task_tip "d becomes a link"
  [ "$(git -C "$task" ls-files -s d | cut -c1-6)" = 120000 ] || abort "the task's link"
  own_work
  READ_TREE=crash crash_with "$tmp/bin-merge"
  { rm -rf "$repo/d" && MSYS=winsymlinks:nativestrict ln -s other "$repo/d" && [ -L "$repo/d" ]; } || abort "the link the update made"
  resume_run
  check "merge-resume: after a run that ended once the update made a link of a folder, the link goes and the file under that folder is written back" \
    eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ -d "$repo/d" ] && [ ! -L "$repo/d" ] && [ "$(cat "$repo/d/a.txt")" = same ] && untouched && own_work_kept'
else
  skip "merge-resume: a task that makes a link of a folder: this system makes no link that git reads as one"
fi

merge_stops mergecrashinside
READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
check "merge: a run that ends inside the update leaves the lock, with step 6b open" \
  eval 'lock_kept 6b && [ "$(cat "$repo/src/a.txt")" = two ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ]'
sed 's/^pid: .*/pid: not-a-process/' "$(lock_of "$repo")/holder" > "$tmp/holder" && cp "$tmp/holder" "$(lock_of "$repo")/holder" || abort "a holder that cannot be told"
resume_run
check "merge-resume: a holder that cannot be told to run or not is not taken over without --holder-ended" \
  eval '[ "$rc" -eq 3 ] && said "--holder-ended" && lock_kept 6b && grep -q "pid: not-a-process" "$(lock_of "$repo")/holder" && [ "$(cat "$repo/src/a.txt")" = two ]'
resume_run --holder-ended
check "merge-resume: a restart finds by the files' bytes what the update wrote, puts it back, and lets go of the lock" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && [ "$(cat "$repo/gone.txt")" = gone ] && [ "$(git -C "$repo" status --porcelain)" = " M b.txt" ] && own_work_kept'

merge_stops mergecrashedited
READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
echo "edited by the user" > "$repo/src/a.txt" || abort "the user's edit"
resume_run
check "merge-resume: a file the user edited after the run ended is left as it is and named, and the lock stays" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && [ "$(cat "$repo/src/a.txt")" = "edited by the user" ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && lock_kept 6b && own_work_kept'

merge_repo mergecrashfilter
{ printf 'src/*.txt text eol=lf\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m "attributes"; } \
  || abort "a .gitattributes file"
merge_folder
echo two > "$task/src/a.txt" || abort "the task's change"
task_tip "the task's change"
own_work
READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
cp "$tmp/two-crlf" "$repo/src/a.txt" || abort "bytes that the filter maps to the task's version"
[ "$(git -C "$repo" hash-object --path=src/a.txt "$repo/src/a.txt")" = "$(git -C "$repo" rev-parse "$tip:src/a.txt")" ] \
  || abort "the filter does not map those bytes to the task's version"
resume_run
check "merge-resume: after such a run, bytes that a filter maps to the task's version, though someone else saved them, are left and named" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && cmp -s "$tmp/two-crlf" "$repo/src/a.txt" && lock_kept 6b && own_work_kept'

# The task changes .gitattributes, and the run ended before git wrote it: the attributes
# on disk are not those git wrote src/a.txt with, so its version cannot be told.
merge_repo mergecrashattrs
{ printf 'src/*.txt -text\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m "attributes"; } \
  || abort "a .gitattributes file"
merge_folder
{ git -C "$task" config core.safecrlf false && printf 'src/*.txt text eol=crlf\n' > "$task/.gitattributes" && echo two > "$task/src/a.txt"; } || abort "the task's change"
task_tip "the task changes the attributes too"
own_work
READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
resume_run
check "merge-resume: a file of a task that also changes .gitattributes, whose version the attributes on disk cannot tell, is left and named" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && [ "$(cat "$repo/src/a.txt")" = two ] && [ "$(cat "$repo/.gitattributes")" = "src/*.txt -text" ] && lock_kept 6b && own_work_kept'

# A .gitattributes that the change does not touch, edited after the run ended: git wrote
# the files with the old one, so the new one cannot tell what git wrote.
merge_repo mergecrashattrsuser
{ printf 'src/*.txt text eol=lf\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m "attributes"; } \
  || abort "a .gitattributes file"
merge_folder
echo two > "$task/src/a.txt" || abort "the task's change"
task_tip "the task's change"
own_work
READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
{ printf 'src/*.txt text eol=crlf\n' > "$repo/.gitattributes" && cp "$tmp/two-crlf" "$repo/src/a.txt"; } || abort "the user's attributes and file"
resume_run
check "merge-resume: after a .gitattributes the change does not touch was edited, a file whose bytes the new attributes map to the task's version is left and named" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && cmp -s "$tmp/two-crlf" "$repo/src/a.txt" && [ "$(cat "$repo/.gitattributes")" = "src/*.txt text eol=crlf" ] && lock_kept 6b && own_work_kept'

# The same edit after a run that ended between the update and the move: the way back
# would let git write over the user's bytes, so it does not start.
merge_repo mergecrashattrsback
{ printf 'src/*.txt text eol=lf\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m "attributes"; } \
  || abort "a .gitattributes file"
merge_folder
echo two > "$task/src/a.txt" || abort "the task's change"
task_tip "the task's change"
own_work
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
{ printf 'src/*.txt text eol=crlf\n' > "$repo/.gitattributes" && cp "$tmp/two-crlf" "$repo/src/a.txt"; } || abort "the user's attributes and file"
resume_run back
check "merge-resume back: after a .gitattributes the change does not touch was edited, the way back does not start, and the user's bytes stay" \
  eval '[ "$rc" -eq 5 ] && has_line ATTRIBUTES_CHANGED=yes && ! has_line PUT_BACK=yes && cmp -s "$tmp/two-crlf" "$repo/src/a.txt" && lock_kept 6c && [ "$(sha "$repo" refs/heads/dev)" = "$start" ] && own_work_kept'

# A .gitattributes that git ignores, above a path the change touches, applies all the same.
merge_repo mergecrashattrsignored
{ printf 'src/.gitattributes\n' >> "$repo/.git/info/exclude" && printf '*.txt text eol=lf\n' > "$repo/src/.gitattributes"; } \
  || abort "an ignored .gitattributes"
merge_folder
echo two > "$task/src/a.txt" || abort "the task's change"
task_tip "the task's change"
own_work
READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
{ printf '*.txt text eol=crlf\n' > "$repo/src/.gitattributes" && cp "$tmp/two-crlf" "$repo/src/a.txt"; } || abort "the user's attributes and file"
resume_run
check "merge-resume: after an ignored .gitattributes above a file was edited, a file whose bytes the new attributes map to the task's version is left and named" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && cmp -s "$tmp/two-crlf" "$repo/src/a.txt" && lock_kept 6b && own_work_kept'

# core.attributesFile names a link: git reads the file it points to, which is edited.
merge_repo mergecrashattrslink
printf 'src/*.txt text eol=lf\n' > "$tmp/mergecrashattrslink/attributes" || abort "an attributes file elsewhere"
if MSYS=winsymlinks:nativestrict ln -s "$tmp/mergecrashattrslink/attributes" "$tmp/mergecrashattrslink/attributes-link" 2>/dev/null &&
  [ -L "$tmp/mergecrashattrslink/attributes-link" ]; then
  git -C "$repo" config core.attributesFile "$tmp/mergecrashattrslink/attributes-link" || abort "core.attributesFile"
  merge_folder
  echo two > "$task/src/a.txt" || abort "the task's change"
  task_tip "the task's change"
  own_work
  READ_TREE=crash HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
  { printf 'src/*.txt text eol=crlf\n' > "$tmp/mergecrashattrslink/attributes" && cp "$tmp/two-crlf" "$repo/src/a.txt"; } || abort "the user's attributes and file"
  resume_run
  check "merge-resume: after the file that core.attributesFile links to was edited, a file whose bytes the new attributes map to the task's version is left and named" \
    eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && cmp -s "$tmp/two-crlf" "$repo/src/a.txt" && lock_kept 6b && own_work_kept'
else
  skip "merge-resume: core.attributesFile as a link: this system makes no link to a file"
fi

# The system's attributes file, which a test cannot edit: GIT_ATTR_NOSYSTEM, set for the
# restart alone, turns it off, which stands for an edit where it sets something for the path.
sys_name=""
sys_file="$(git var GIT_ATTR_SYSTEM 2>/dev/null)" || sys_file=""
if [ -n "$sys_file" ] && [ -f "$sys_file" ]; then
  sys_ext="$(sed -n 's/^\*\.\([A-Za-z0-9]*\)[[:space:]].*/\1/p' "$sys_file" | head -n 1)"
  [ -z "$sys_ext" ] || sys_name="system.$sys_ext"
fi
if [ -n "$sys_name" ]; then
  merge_repo mergecrashattrssystem
  { echo one > "$repo/$sys_name" && git -C "$repo" add -- "$sys_name" && git -C "$repo" commit -q -m "a file the system's attributes name"; } \
    || abort "a file the system's attributes name"
  merge_folder
  echo two > "$task/$sys_name" || abort "the task's change"
  task_tip "the task's change"
  own_work
  READ_TREE=crash HALF_PATH="$sys_name" HALF_BLOB="$tip:$sys_name" crash_with "$tmp/bin-merge"
  GIT_ATTR_NOSYSTEM=1 resume_run
  check "merge-resume: after what the system's attributes file sets for a path changed, a file that holds the task's version is left and named" \
    eval '[ "$rc" -eq 5 ] && has_line "LEFT_PATH=$sys_name" && [ "$(cat "$repo/$sys_name")" = two ] && lock_kept 6b && own_work_kept'
else
  skip "merge-resume: the system's attributes file: none here that git var names, or none that sets something for a kind of file"
fi

# A .gitattributes that the task deletes, gone from the folder while the index, as the
# run left it, still holds it: git reads it from there to tell the files' versions.
merge_repo mergecrashattrsgone
{ printf 'src/*.txt text eol=crlf\n' > "$repo/.gitattributes" && git -C "$repo" add .gitattributes && git -C "$repo" commit -q -m "attributes" &&
  rm "$repo/src/a.txt" && git -C "$repo" checkout -q -- src/a.txt; } || abort "a .gitattributes file"
merge_folder
{ git -C "$task" rm -q .gitattributes && echo two > "$task/src/a.txt"; } || abort "the task's change"
task_tip "the task deletes the attributes"
own_work
READ_TREE=crash HALF_DELETE=.gitattributes HALF_PATH=src/a.txt HALF_BLOB="$tip:src/a.txt" crash_with "$tmp/bin-merge"
cp "$tmp/two-crlf" "$repo/src/a.txt" || abort "the user's file"
resume_run
check "merge-resume: a .gitattributes that the task deletes, gone from the folder but still in the index, does not tell the files' versions: a file is left and named" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_PATH=src/a.txt && cmp -s "$tmp/two-crlf" "$repo/src/a.txt" && lock_kept 6b && own_work_kept'

# Where the file system ignores case, the old name of a file that the task renames by case
# alone names the renamed file: it is not a leftover that git could not delete.
merge_repo mergecrashcase
echo case > "$repo/Case.txt" && git -C "$repo" add Case.txt && git -C "$repo" commit -q -m "a file" || abort "Case.txt"
merge_folder
git -C "$task" mv Case.txt case.txt && git -C "$task" commit -q -m "renamed by case alone" || abort "a rename by case alone"
tip="$(sha "$task" HEAD)"
own_work
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
resume_run finish
check "merge-resume finish: a file that the task renames by case alone is not deleted as a leftover of its old name, and the merge goes through" \
  eval '[ "$rc" -eq 0 ] && [ "$(val MERGED)" = task/feat ] && [ "$(git -C "$repo" ls-files -- Case.txt case.txt)" = case.txt ] && [ "$(cat "$repo/case.txt")" = case ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'

# A way back cut short, of a task that turns a file into a folder, after which the user
# staged a file of their own in that folder: the file's entry is not put back, since git
# would drop the user's entry to make room for it.
merge_repo mergebackcrashfolder
{ echo p > "$repo/p" && git -C "$repo" add p && git -C "$repo" commit -q -m "a file p"; } || abort "a file p"
merge_folder
{ git -C "$task" rm -q p && mkdir "$task/p" && echo x > "$task/p/x.txt"; } || abort "the task makes a folder of p"
task_tip "p becomes a folder"
own_work
rm -f "$tmp/read-tree-seen"
RACE_TO="$(sha "$repo" "$start~1")" UPDATE_REF="$reset_ref" READ_TREE_BACK=crash crash_with "$tmp/bin-merge"
rm -f "$tmp/read-tree-seen"
{ echo mine > "$repo/p/x.txt" && git -C "$repo" add p/x.txt; } || abort "the user's staged file"
staged_blob="$(git -C "$repo" rev-parse :p/x.txt)"
resume_run
check "merge-resume: after a way back cut short, an entry that would drop one the user staged in its place is not put back; both are named, and the user's stays" \
  eval '[ "$rc" -eq 5 ] && has_line LEFT_ENTRY=p && has_line LEFT_ENTRY=p/x.txt && [ "$(git -C "$repo" rev-parse :p/x.txt)" = "$staged_blob" ] && [ "$(cat "$repo/p/x.txt")" = mine ] && lock_kept back && own_work_kept'

# The same rename with a change of the bytes, cut short inside the update: where the file
# system ignores case, the two names are one file, which the copy puts back.
merge_repo mergecrashcasechanged
echo case > "$repo/Case.txt" && git -C "$repo" add Case.txt && git -C "$repo" commit -q -m "a file" || abort "Case.txt"
merge_folder
{ git -C "$task" mv Case.txt case.txt && echo changed > "$task/case.txt" && git -C "$task" add case.txt &&
  git -C "$task" commit -q -m "renamed by case alone, and changed"; } || abort "a rename by case alone with a change"
tip="$(sha "$task" HEAD)"
own_work
READ_TREE=crash HALF_PATH=case.txt HALF_BLOB="$tip:case.txt" crash_with "$tmp/bin-merge"
resume_run
check "merge-resume: a run that ended inside the update of a task that renames a file by case alone and changes it is put back under the old name" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && [ "$(git -C "$repo" ls-files -- Case.txt case.txt)" = Case.txt ] && [ "$(cat "$repo/Case.txt")" = case ] && untouched && own_work_kept'

# Another merge takes the lock after a restart read the old one and before it claims it:
# the restart leaves that lock to its merge.
merge_stops mergeresumegeneration
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
lock="$(lock_of "$repo")"
sleep 300 &
running=$!
rm -f "$tmp/ls-files-seen"
LOCKDIR="$lock" RUNNING="$running" \
  ON_LS_FILES='rm -r "$LOCKDIR" && mkdir "$LOCKDIR" && printf "holder: task/other\noperation: merge\ntime: now\npid: %s\n" "$RUNNING" > "$LOCKDIR/holder" && printf "branch: task/other\nstep: 6a\n" > "$LOCKDIR/journal"' \
  run_with "$tmp/bin-merge" "$repo" merge-resume finish
rm -f "$tmp/ls-files-seen"
check "merge-resume: a lock that another merge took while the restart looked at the old one is left to that merge, and nothing changes" \
  eval '[ "$rc" -eq 3 ] && said "changed" && grep -q "pid: $running" "$lock/holder" && [ -z "$(ls "$lock" | grep resume-of)" ] && [ "$(cat "$repo/src/a.txt")" = two ] && [ "$(sha "$repo" refs/heads/dev)" = "$start" ]'
kill "$running" 2>/dev/null
wait "$running" 2>/dev/null
rm -r "$lock" || abort "remove the lock"

merge_stops mergecrashindexlock
UPDATE_REF='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
: > "$repo/.git/index.lock" || abort "a leftover index.lock"
resume_run back
check "merge-resume: a leftover index.lock stops it before anything is put back; it is named, with the command to remove it, and stays" \
  eval '[ "$rc" -eq 5 ] && [ "$(val INDEX_LOCK)" = "$(git -C "$repo" rev-parse --path-format=absolute --git-path index).lock" ] && [ "$(val BASE_SHA)" = "$start" ] && said "rm -- " && [ -e "$repo/.git/index.lock" ] && lock_kept 6c && [ "$(cat "$repo/src/a.txt")" = two ] && own_work_kept'
rm -f "$repo/.git/index.lock" || abort "remove index.lock"
resume_run back
check "merge-resume back: once the index.lock is gone, the files are put back" \
  eval '[ "$rc" -eq 3 ] && has_line PUT_BACK=yes && untouched && [ "$(cat "$repo/src/a.txt")" = one ] && own_work_kept'

merge_stops mergecrashmoved
ON_STATUS='kill -9 "$PPID"; exit 1' crash_with "$tmp/bin-merge"
check "merge: a run that ends after the move of the base leaves the lock, with step 6d open" \
  eval 'lock_kept 6d && [ "$(sha "$repo" refs/heads/dev)" = "$tip" ]'
resume_run
check "merge-resume: after the move of the base, the restart checks the result and lets go of the lock" \
  eval '[ "$rc" -eq 0 ] && [ "$(val MERGED)" = task/feat ] && [ "$(val RESUMED_AT)" = 6d ] && [ ! -e "$(lock_of "$repo")" ] && own_work_kept'

merge_stops mergeresumeholder
lock="$(lock_of "$repo")"
sleep 300 &
running=$!
hold_merge_lock merge "$running" "$(printf 'branch: task/feat\nbase: dev\naccepted: %s\ncommit: %s\nstep: 6a\nstep: 6b\n' "$start" "$tip")"
resume_run
check "merge-resume: a merge whose run still goes on is not taken over, and nothing changes" \
  eval '[ "$rc" -eq 3 ] && said "still runs" && grep -q "pid: $running" "$lock/holder" && [ ! -e "$lock/resume-of-$running" ]'
kill "$running" 2>/dev/null
wait "$running" 2>/dev/null
rm -r "$lock" || abort "remove the lock"
true &
gone=$!
wait "$gone"
hold_merge_lock merge "$gone" "$(printf 'branch: task/feat\nstep: 6a\nstep: 6b\nstep: 6c\nstep: 6d\nend: exit 0\n')"
resume_run
check "merge-resume: a lock with no step of a merge open is reported as left behind, and nothing is taken over" \
  eval '[ "$rc" -eq 3 ] && [ "$(val LOCK_LEFT_BEHIND)" = yes ] && grep -q "pid: $gone" "$lock/holder"'
rm -r "$lock" || abort "remove the lock"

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
