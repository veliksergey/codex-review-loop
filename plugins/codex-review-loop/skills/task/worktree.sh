#!/usr/bin/env bash
# Git steps for a task that runs in a folder of its own beside the main folder. Each
# command prints KEY=value lines on stdout and explanations on stderr.
# Exit codes: 0 done, 2 usage error, 3 refused (nothing changed), 5 git error or other
# unexpected failure (state may need a look).
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: worktree.sh preflight
       worktree.sh create <slug> [<base-commit>]
       worktree.sh copy-local <task-folder> <list-file> [--keep <path>]...
       worktree.sh switch
       worktree.sh hash <file>...
hash runs inside the task folder; the others in the main folder.
EOF
  intended=yes
  exit 2
}

die() {
  local code="$1"
  shift
  printf 'worktree.sh: %s\n' "$*" >&2
  intended=yes
  exit "$code"
}

# Git for Windows fails on paths over 260 characters unless core.longpaths is on, even
# when it only checks whether a revision range is a file name. Other platforms ignore it.
git() { command git -c core.longpaths=true "$@"; }

# One temporary folder per run, and the lock that this run holds, if any: both go on
# every exit. A failure that set -e stops on exits with that command's own code, which
# could read as 2 or 3, so every exit that did not come through die or usage is
# reported as 5, the code for "take a look".
scratch="" intended="" lock_held="" list_tmp=""
on_exit() {
  local rc=$? left="$lock_held"
  [ -z "$scratch" ] || rm -rf -- "$scratch" || true
  [ -z "$list_tmp" ] || rm -f -- "$list_tmp" || true
  if [ -n "$left" ] && ! release_lock; then
    # A lock that stays blocks the next command, so this run does not count as done.
    printf 'worktree.sh: could not remove the lock, which stays: %s\n' "$left" >&2
    rc=5
    intended=yes
  fi
  if [ "$rc" -ne 0 ] && [ "$intended" != yes ]; then
    printf 'worktree.sh: unexpected failure (exit %s); state may need a look\n' "$rc" >&2
    rc=5
  fi
  exit "$rc"
}
trap on_exit EXIT
# A signal ends the run through the same exit, so that the lock goes with it. While the
# lock is being taken, a signal waits until the outcome of mkdir is on record: a lock
# made in that moment would stay otherwise, with nobody to remove it.
signalled="" taking=""
on_signal() {
  signalled="$1"
  [ -n "$taking" ] || exit "$1"
}
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
new_scratch() {
  [ -n "$scratch" ] || scratch="$(mktemp -d)" || die 5 "cannot create a temporary folder; nothing changed"
}

git_dir() { git -C "$1" rev-parse --path-format=absolute --git-dir; }
rebase_in_progress() {
  [ -e "$(git -C "$1" rev-parse --path-format=absolute --git-path rebase-merge)" ] \
    || [ -e "$(git -C "$1" rev-parse --path-format=absolute --git-path rebase-apply)" ]
}
common_dir() { git -C "$1" rev-parse --path-format=absolute --git-common-dir; }
# The full ref, not --short: with a tag of the same name, --short returns "heads/<name>".
branch_of() {
  local ref
  ref="$(git -C "$1" symbolic-ref --quiet HEAD)" || return 0
  printf '%s\n' "${ref#refs/heads/}"
}
has_branch() { git -C "$top" show-ref --verify --quiet "refs/heads/$1"; }
# names_branch <file> <branch>: true when <file> names <branch> as git reads the branch
# of a rebase or a bisect: without the line breaks at its end, and with or without
# refs/heads/ before it.
names_branch() {
  local name
  [ -f "$1" ] || return 1
  name="$(cat -- "$1")" || return 1
  [ "${name#refs/heads/}" = "$2" ]
}
# in_use_by <git folder> <branch>: true when the worktree of that git folder rebases or
# bisects <branch>, or rebases a branch whose rebase will move <branch> (--update-refs):
# git counts the branch as in use there (branch.c, prepare_checked_out_branches).
in_use_by() {
  names_branch "$1/rebase-merge/head-name" "$2" && return 0
  { [ ! -e "$1/rebase-apply/applying" ] && names_branch "$1/rebase-apply/head-name" "$2"; } && return 0
  { [ -e "$1/BISECT_LOG" ] && names_branch "$1/BISECT_START" "$2"; } && return 0
  [ -f "$1/rebase-merge/update-refs" ] && grep -qxF -- "refs/heads/$2" "$1/rebase-merge/update-refs"
}
# A line break as a variable, so that no expansion below depends on how a version of
# bash reads an escape inside "${...}".
nl='
'
# A name on one line: a line break in it is shown as \n.
one_line() {
  local name="$1" backslash='\'
  printf '%s' "${name//$nl/${backslash}n}"
}
# Sets $parent to the folder of the path $1, or to . for a name without one. Not
# dirname: a name can start with a hyphen, and can end in a line break.
up() {
  case "$1" in
    */*) parent="${1%/*}" ;;
    *) parent=. ;;
  esac
}
# physical <folder>: its path with every link in it resolved. With -P, cd follows each
# link before it reads a ".." after it, as the commands that write there do.
physical() { (cd -P "$1" 2>/dev/null && pwd -P); }
# within <folder> <root>: true when <folder>, given by its physical path, is <root> or
# lies below it. The folders themselves are compared, not how their paths are spelled,
# which a file system that ignores case does not keep apart.
within() {
  local dir="$1"
  while :; do
    if [ "$dir" -ef "$2" ]; then return 0; fi
    [ "$dir" != / ] || return 1
    dir="${dir%/*}"
    [ -n "$dir" ] || dir=/
  done
}

# Sets $top to the main folder; refuses inside a linked worktree. The x keeps a line
# break at the end of the path, which $(...) would cut off.
require_main() {
  top="$(git rev-parse --show-toplevel 2>/dev/null && printf x)" || die 3 "not inside a git repository"
  top="${top%x}"
  top="${top%$nl}"
  case "$top" in
    *"$nl"*) die 3 "the main folder's path holds a line break, which the task's records cannot hold: $(one_line "$top")" ;;
  esac
  if [ "$(git_dir "$top")" != "$(common_dir "$top")" ]; then
    die 3 "this is a linked worktree; run this from the repository's main folder"
  fi
}

# Sets $branch to the branch checked out in $top and $head to its commit; refuses when
# no branch with a commit is checked out there.
require_branch() {
  if rebase_in_progress "$top"; then
    die 3 "a rebase is in progress in $top; end it, then check a branch out"
  fi
  branch="$(branch_of "$top")"
  [ -n "$branch" ] || die 3 "no branch is checked out in $top (HEAD is detached); check one out"
  head="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$branch^{commit}")" \
    || die 3 "the branch $branch has no commit yet; a task starts from a commit"
}

# Sets the array $worktrees to the folders of the repository's worktrees, as git
# registers them. Git ends each record with a NUL byte here, so that a folder's name
# can hold a line break.
list_worktrees() {
  local record
  new_scratch
  git -C "$top" worktree list --porcelain -z > "$scratch/worktree-list" \
    || die 5 "cannot list the repository's worktrees; nothing changed"
  worktrees=()
  while IFS= read -r -d '' record; do
    case "$record" in
      "worktree "*) worktrees+=("${record#worktree }") ;;
    esac
  done < "$scratch/worktree-list"
  [ "${#worktrees[@]}" -gt 0 ] || die 5 "cannot list the repository's worktrees; nothing changed"
}

# Sets $task_top to the top of folder $1, which must be a task's own folder: a linked
# worktree of $top that git registers at that place, beside the main folder, named
# after it, and on the branch of that name.
require_task_folder() {
  local name prefix folder registered=""
  [ -d "$1" ] || die 3 "no such folder: $1"
  task_top="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || die 3 "not a git worktree: $1"
  [ -z "$(git -C "$1" rev-parse --show-prefix)" ] || die 3 "not the top of a worktree: $1"
  [ "$(common_dir "$1")" = "$(common_dir "$top")" ] || die 3 "$1 belongs to another repository"
  [ "$(git_dir "$1")" != "$(common_dir "$1")" ] || die 3 "$1 is the main folder, not a task folder"
  name="$(basename "$task_top")"
  prefix="$(basename "$top")-"
  { [ "${name:0:${#prefix}}" = "$prefix" ] && [ "${#name}" -gt "${#prefix}" ] &&
    [ "$(dirname "$task_top")" -ef "$(dirname "$top")" ]; } \
    || die 3 "not a task's folder beside the main folder: $task_top"
  [ "$(branch_of "$task_top")" = "task/${name:${#prefix}}" ] \
    || die 3 "the folder $task_top is not on its branch task/${name:${#prefix}}"
  # A copy of a task's folder keeps the file that names the worktree, and so passes for
  # it by everything above. Git registers the worktree at one place only.
  list_worktrees
  for folder in "${worktrees[@]}"; do
    if [ -d "$folder" ] && [ "$folder" -ef "$task_top" ]; then registered=yes; fi
  done
  [ -n "$registered" ] || die 3 "git registers no worktree of this repository at $task_top"
}

# --- locks -----------------------------------------------------------------------------
# A lock is a folder, which mkdir creates or refuses in one step, with a file that names
# its holder. It is never removed for another holder. There are two. A merge of a task
# and the switch both work on the main folder's files, so they take turns by the merge
# lock, in the repository's git folder. Two runs of copy-local for one task would each
# read the list before the other wrote it, so a run holds the lock beside the list.

# yes, no, or unknown: whether the process $1 runs.
runs() {
  local said
  case "$1" in
    '' | *[!0123456789]*) echo unknown; return 0 ;;
  esac
  if kill -0 "$1" 2>/dev/null; then echo yes; return 0; fi
  said="$(LC_ALL=C kill -0 "$1" 2>&1)" || true
  case "$said" in
    *"No such process"*) echo no ;;
    *) echo unknown ;;
  esac
}

# Reports the lock $1 that another command holds, and stops.
report_lock() {
  local dir="$1" holder="" operation="" pid="" time="" key value alive
  if [ -f "$dir/holder" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      key="${line%%: *}"
      value="${line#*: }"
      case "$key" in
        holder) holder="$value" ;;
        operation) operation="$value" ;;
        pid) pid="$value" ;;
        time) time="$value" ;;
      esac
    done < "$dir/holder"
  fi
  alive="$(runs "$pid")"
  printf 'LOCK=%s\nLOCK_HOLDER=%s\nLOCK_OPERATION=%s\nLOCK_TIME=%s\nLOCK_PID=%s\nLOCK_HOLDER_RUNS=%s\n' \
    "$dir" "$holder" "$operation" "$time" "$pid" "$alive"
  die 3 "another command holds the lock (${holder:-holder unknown}, ${operation:-operation unknown}, since ${time:-an unknown time}). Nothing was changed here, and the lock stays"
}

# Removes the lock this run holds. When the folder cannot be removed, its holder file is
# put back, so that what stays still names its holder.
release_lock() {
  local dir="$lock_held" record
  lock_held=""
  record="$(cat "$dir/holder" 2>/dev/null)" || record=""
  if rm -f -- "$dir/holder" && rmdir -- "$dir"; then return 0; fi
  [ -z "$record" ] || printf '%s\n' "$record" > "$dir/holder" 2>/dev/null || true
  return 1
}

# take_lock <folder> <holder> <operation> <seconds>: makes the lock, waiting that long at
# most for another holder to let go of it.
take_lock() {
  local dir="$1" waited=0 gone=0 limit="$4"
  while :; do
    taking=yes
    if mkdir "$dir" 2>/dev/null; then lock_held="$dir"; fi
    taking=""
    [ -z "$signalled" ] || exit "$signalled"
    [ -z "$lock_held" ] || break
    if [ -d "$dir" ]; then
      gone=0
      [ "$waited" -lt "$limit" ] || report_lock "$dir"
      sleep 1
      waited=$((waited + 1))
    else
      # The holder let go between the two looks: try again at once, a few times.
      gone=$((gone + 1))
      [ "$gone" -le 3 ] || die 5 "cannot create the lock $dir"
    fi
  done
  printf 'holder: %s\noperation: %s\ntime: %s\npid: %s\n' \
    "$2" "$3" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" > "$dir/holder" \
    || die 5 "cannot write the lock's holder file"
}

# --- what git writes out ---------------------------------------------------------------
# is_git_output <mode> <blob> <path>: true when the file at <path> in $top is, by type,
# mode, and bytes, what git writes out here for that blob. Git's status cannot tell: it
# compares a file as it would store it. A link is compared by where it points.
is_git_output() {
  local mode="$1" blob="$2" file="$top/$3" link_text blob_text
  case "$mode" in
    120000)
      if [ "$core_symlinks" = false ]; then
        # Git writes a link out as a plain file that holds the link's text.
        { [ -f "$file" ] && [ ! -L "$file" ]; } || return 1
        git -C "$top" cat-file blob "$blob" > "$scratch/expected" \
          || die 5 "git could not write out its version of $(one_line "$3"); nothing switched"
        same_bytes "$scratch/expected" "$file"
      else
        [ -L "$file" ] || return 1
        # -n: no line break of readlink's own, which macOS's leaves out after a target
        # that ends in one. The x keeps a line break at the end, which $(...) would cut.
        link_text="$(readlink -n "$file" && printf x)" \
          || die 5 "cannot read the link $(one_line "$3"); nothing switched"
        blob_text="$(git -C "$top" cat-file blob "$blob" && printf x)" \
          || die 5 "git could not write out its version of $(one_line "$3"); nothing switched"
        [ "${link_text%x}" = "${blob_text%x}" ]
      fi
      ;;
    100644 | 100755)
      { [ -f "$file" ] && [ ! -L "$file" ]; } || return 1
      if [ "$core_filemode" != false ]; then
        if [ "$mode" = 100755 ]; then [ -x "$file" ] || return 1; else [ ! -x "$file" ] || return 1; fi
      fi
      # A filter that fails gives no bytes to compare with: that is an error of git, not
      # a file that differs.
      git -C "$top" cat-file --filters --path="$3" "$blob" > "$scratch/expected" \
        || die 5 "git could not write out its version of $(one_line "$3"); nothing switched"
      same_bytes "$scratch/expected" "$file"
      ;;
    *) return 1 ;;
  esac
}

# same_bytes <file> <file>: true when the two hold the same bytes, false when they
# differ. A comparison that could not be made ends the run.
same_bytes() {
  local rc=0
  cmp -s "$1" "$2" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) return 1 ;;
  esac
  die 5 "cannot compare $(one_line "$2") with what it should hold; nothing changed"
}

# True when the index marks <path> in $top as skip-worktree, the mark of a file that a
# sparse checkout leaves out. Git tags such an entry S, or s with assume-unchanged too.
left_out() {
  local tag
  tag="$(git --literal-pathspecs -C "$top" ls-files -t -- "$1")" || return 1
  case "$tag" in
    [Ss]" "*) return 0 ;;
  esac
  return 1
}

# is_entry <path>: true when the index of $top holds <path> itself, a file or a link,
# and not only files below it.
is_entry() {
  local first=""
  git --literal-pathspecs -C "$top" ls-files -z -- "$1" > "$scratch/entry" || return 1
  IFS= read -r -d '' first < "$scratch/entry" || true
  [ "$first" = "$1" ]
}

# find_mounts <folder> <file>: writes the mount points below <folder> to <file>, a
# physical path on each line. Linux names them in /proc/self/mountinfo, bind mounts
# too, with \040 for a space, \011 for a tab, and \134 for a backslash; macOS names
# them in what mount prints. On other systems none is known here, so a link is the
# only way out of the folder that is seen there.
find_mounts() {
  local root line
  root="$(physical "$1")" || die 5 "cannot resolve the folder $1; nothing changed"
  : > "$scratch/all-mounts"
  if [ -r /proc/self/mountinfo ]; then
    LC_ALL=C awk '{ m = $5; gsub(/\\040/, " ", m); gsub(/\\011/, "\t", m); gsub(/\\134/, "\\\\", m); print m }' \
      /proc/self/mountinfo > "$scratch/all-mounts" || die 5 "cannot read the mount points; nothing changed"
  elif [ "$(uname -s)" = Darwin ]; then
    { mount | sed -n 's/^.* on \(.*\) ([^()]*)$/\1/p' > "$scratch/all-mounts"; } \
      || die 5 "cannot read the mount points; nothing changed"
  fi
  : > "$2"
  while IFS= read -r line; do
    case "$line/" in
      "$root"/?*) printf '%s\n' "$line" >> "$2" ;;
    esac
  done < "$scratch/all-mounts"
}

# ignored <folder> <path>: true when git's rules there ignore the path, false when they
# do not. An error of git is neither: it ends the run. The ./ keeps git from reading a
# name that starts with a colon as a pattern with options.
ignored() {
  local rc=0
  git -C "$1" check-ignore -q --no-index -- "./$2" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) return 1 ;;
  esac
  die 5 "git check-ignore failed for $(one_line "$2"); nothing copied"
}

# local_file <path>: true when <path> in the main folder is a plain file that git
# ignores and does not track. Read as a pattern, a name such as .env[x] would match a
# tracked .envx, so ls-files takes the name as it is.
local_file() {
  local tracked
  { [ -f "$top/$1" ] && [ ! -L "$top/$1" ]; } || return 1
  ignored "$top" "$1" || return 1
  tracked="$(git --literal-pathspecs -C "$top" ls-files -- "$1")" \
    || die 5 "git ls-files failed for $(one_line "$1"); nothing copied"
  [ -z "$tracked" ]
}

# kept <path>: true when the caller passed --keep for it.
kept() {
  case "$keeps" in
    *"//$1//"*) return 0 ;;
  esac
  return 1
}

# why_not <path>: sets $why to the reason why the local file <path> must not be copied
# into the task folder, or to nothing.
why_not() {
  local tracked
  why=""
  # A link among the parent folders leads out of a folder: the file would come from
  # outside the main folder, or the copy would go outside the task folder.
  up "$1"
  while [ "$parent" != . ]; do
    if [ -L "$top/$parent" ] || [ -L "$task_top/$parent" ]; then
      why=REFUSED
      return 0
    fi
    # A file where the copy needs a folder, as when the task's base has one of that name.
    if [ -e "$task_top/$parent" ] && [ ! -d "$task_top/$parent" ]; then
      why=REFUSED
      return 0
    fi
    # A mount point in the task folder: the copy would go to whatever is mounted there.
    if [ -s "$scratch/task-mounts" ] && [ -d "$task_top/$parent" ] &&
      grep -qxF -- "$(physical "$task_top/$parent")" "$scratch/task-mounts"; then
      why=REFUSED
      return 0
    fi
    up "$parent"
  done
  # The task's branch can track the path, as an earlier base did: a copy there would
  # put the local file into a tracked one. Its commit counts as well as its index, in
  # which a staged deletion no longer shows the path.
  tracked="$(git -C "$task_top" ls-files --with-tree=HEAD -- "$task_magic$1")" \
    || die 5 "git ls-files failed for $(one_line "$1"); nothing copied"
  if [ -n "$tracked" ]; then
    why=TRACKED
    return 0
  fi
  # The task folder's own ignore rules can differ (another base, an uncommitted
  # .gitignore change): a local file it does not ignore would be committed.
  ignored "$task_top" "$1" || why=NOT_IGNORED
  return 0
}

cmd_preflight() {
  [ $# -eq 0 ] || usage
  require_main
  require_branch
  local dirty=no confirm=no st
  st="$(git -C "$top" status --porcelain --untracked-files=no)" || die 5 "git status failed in $top"
  if [ -n "$st" ]; then dirty=yes; fi
  # main and master are for production: a task that goes there needs the user's word.
  case "$branch" in
    main | master) confirm=yes ;;
  esac
  printf 'REPO_ROOT=%s\nREPO=%s\nBRANCH=%s\nHEAD_SHA=%s\nDIRTY=%s\nCONFIRM_BASE=%s\n' \
    "$top" "$(basename "$top")" "$branch" "$head" "$dirty" "$confirm"
}

cmd_create() {
  { [ $# -ge 1 ] && [ $# -le 2 ]; } || usage
  local slug="$1" want="${2:-}" base_sha task_branch repo path
  # Each letter is named: a range such as a-z follows the locale in some versions of
  # bash, and would let other letters through.
  case "$slug" in
    '' | -* | *- | *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) die 2 "slug must be lowercase letters, digits and inner hyphens: '$slug'" ;;
  esac
  [ "${#slug}" -le 40 ] || die 2 "slug is longer than 40 characters: '$slug'"
  case "$want" in
    *[!0123456789abcdef]*) die 2 "the base commit must be a commit id: '$want'" ;;
  esac
  require_main
  require_branch
  base_sha="$head"
  if [ -n "$want" ]; then
    # The commit the task's record names: the base may have moved on since.
    base_sha="$(git -C "$top" rev-parse --verify --quiet "$want^{commit}")" || die 3 "no such commit: $want"
    git -C "$top" merge-base --is-ancestor "$base_sha" "$head" \
      || die 3 "the commit $want is not part of the branch $branch"
  fi
  task_branch="task/$slug"
  if has_branch "$task_branch"; then die 3 "branch already exists: $task_branch"; fi
  repo="$(basename "$top")"
  path="$(dirname "$top")/$repo-$slug"
  # -L too: a dangling link fails -e, and git creates the branch before rejecting the path.
  if [ -e "$path" ] || [ -L "$path" ]; then die 3 "folder already exists: $path"; fi
  # --no-track: with branch.autoSetupMerge=inherit the branch would take the base's
  # upstream, and git branch -d would later check that instead of the local base.
  git -C "$top" worktree add --quiet --no-track -b "$task_branch" "$path" "$base_sha" >&2 \
    || die 5 "git worktree add failed"
  printf 'WORKTREE=%s\nBRANCH=%s\nBASE=%s\nBASE_SHA=%s\nRUN_NAME=%s\n' \
    "$path" "$task_branch" "$branch" "$base_sha" "$repo-$slug"
}

# Copies gitignored local files, such as .env.local, from the main folder: only the
# files that .worktreeinclude in the main folder names and that git ignores, so a
# tracked file is never duplicated. Every file to copy is in the list file before the
# first one is copied, so a copy that was cut short leaves none unlisted, and the checks
# that keep copied files out of reviews and commits read that list. A later run goes on
# from the list: what it names and the task folder lacks is copied, and what is there
# is compared.
cmd_copy_local() {
  [ $# -ge 2 ] || usage
  local task_arg="$1" list="$2" keeps="//"
  shift 2
  while [ $# -gt 0 ]; do
    { [ "$1" = --keep ] && [ $# -ge 2 ]; } || usage
    keeps="$keeps$2//"
    shift 2
  done
  # A relative name can start with a hyphen, which a command would read as an option.
  case "$list" in
    /* | ?:[/\\]*) ;;
    *) list="./$list" ;;
  esac
  require_main
  require_task_folder "$task_arg"
  local list_dir inside
  # The folder of the list is resolved once, and the lock, the new list, and the list
  # itself are then named by that folder. The x keeps a line break at its end.
  case "$list" in
    */*) list_dir="${list%/*}" ;;
    *) list_dir="$(dirname "$list")" ;;
  esac
  list_dir="$(physical "$list_dir" && printf x)" || die 3 "the folder of the list file does not exist: $list"
  list_dir="${list_dir%x}"
  list_dir="${list_dir%$nl}"
  case "$list" in
    */*) list="$list_dir/${list##*/}" ;;
    *) list="$list_dir/$(basename "$list")" ;;
  esac
  # The list names private files, and a review reads the folders of the repository:
  # its git folder and every worktree, this task's and any other's.
  if within "$list_dir" "$(common_dir "$top")"; then
    die 3 "the list file must be outside the repository's folders: $list"
  fi
  for inside in "${worktrees[@]}"; do
    if [ -d "$inside" ] && within "$list_dir" "$inside"; then
      die 3 "the list file must be outside the repository's folders: $list"
    fi
  done
  # From the reading of the list to the last copy, one run at a time.
  take_lock "$list.lock" "task new" copy-local 0
  if [ -e "$list" ] || [ -L "$list" ]; then
    { [ -f "$list" ] && [ ! -L "$list" ]; } || die 3 "the list file is not a plain file: $list"
  fi
  local rel dest listed=() planned=() earlier=() to_copy=() planned_set="//" broken="" stopped="" count=0 copy_rc
  new_scratch
  # What an earlier run listed. A list that cannot be read stops the run: writing a new
  # one over it would lose the record of what was copied.
  if [ -f "$list" ]; then
    cat -- "$list" > "$scratch/listed" || die 5 "cannot read the list of copied files; nothing copied: $list"
    while IFS= read -r rel || [ -n "$rel" ]; do
      [ -z "$rel" ] || listed+=("$rel")
    done < "$scratch/listed"
  fi
  # Where git records that the file system ignores case, a name finds a tracked file in
  # any case of its letters, as the file system would.
  find_mounts "$task_top" "$scratch/task-mounts"
  task_magic=":(top,literal)"
  if [ "$(git -C "$task_top" config --type=bool --get core.ignorecase || true)" = true ]; then
    task_magic=":(top,literal,icase)"
  fi
  if [ -f "$top/.worktreeinclude" ]; then
    printf 'INCLUDE=.worktreeinclude\n'
    # The listing is complete before anything is decided, so a failed one copies nothing.
    git -C "$top" ls-files -z --others --ignored --exclude-from="$top/.worktreeinclude" > "$scratch/matched" \
      || die 5 "could not list the files .worktreeinclude names; nothing copied"
    while IFS= read -r -d '' rel; do
      local_file "$rel" || continue
      case "$rel" in
        *"$nl"*)
          # The list holds one path on each line, so it cannot hold this one.
          printf 'LINE_BREAK=%s\n' "$(one_line "$rel")"
          broken=yes
          continue
          ;;
      esac
      why_not "$rel"
      if [ -n "$why" ]; then
        printf '%s=%s\n' "$why" "$rel"
        continue
      fi
      planned+=("$rel")
      planned_set="$planned_set$rel//"
    done < "$scratch/matched"
    [ -z "$broken" ] || die 3 "a file to copy has a line break in its name; nothing copied"
  else
    printf 'INCLUDE=none\n'
  fi
  # What an earlier run listed and no rule names now belongs to the plan all the same.
  if [ "${#listed[@]}" -gt 0 ]; then
    for rel in "${listed[@]}"; do
      case "$planned_set" in
        *"//$rel//"*) ;;
        *) earlier+=("$rel") ;;
      esac
    done
  fi
  # Every file is decided before anything is written. A destination that is there is
  # complete only when it equals its source; one that differs was cut short, or changed
  # since, and is never written over. --keep leaves a path as it is.
  if [ "${#planned[@]}" -gt 0 ]; then
    for rel in "${planned[@]}"; do
      dest="$task_top/$rel"
      if [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
        to_copy+=("$rel")
      elif kept "$rel"; then
        printf 'KEPT=%s\n' "$rel"
      elif [ -f "$dest" ] && [ ! -L "$dest" ] && same_bytes "$top/$rel" "$dest"; then
        printf 'COMPLETE=%s\n' "$rel"
      else
        printf 'DIFFERENT=%s\n' "$rel"
        stopped=yes
      fi
    done
  fi
  if [ "${#earlier[@]}" -gt 0 ]; then
    for rel in "${earlier[@]}"; do
      dest="$task_top/$rel"
      if [ -e "$dest" ] || [ -L "$dest" ]; then
        if kept "$rel"; then
          printf 'KEPT=%s\n' "$rel"
        elif [ -f "$dest" ] && [ ! -L "$dest" ] && [ -f "$top/$rel" ] && [ ! -L "$top/$rel" ] &&
          same_bytes "$top/$rel" "$dest"; then
          printf 'COMPLETE=%s\n' "$rel"
        else
          printf 'DIFFERENT=%s\n' "$rel"
          stopped=yes
        fi
        continue
      fi
      # Listed and not there: it is copied when it still can be.
      why=GONE
      if local_file "$rel"; then why_not "$rel"; fi
      if [ -z "$why" ]; then
        to_copy+=("$rel")
      elif kept "$rel"; then
        printf 'WITHOUT=%s\n' "$rel"
      else
        printf 'UNAVAILABLE=%s\n' "$rel"
        stopped=yes
      fi
    done
  fi
  [ -z "$stopped" ] \
    || die 3 "a file of the list differs from its source, or can no longer be copied; nothing copied. Remove what differs, or pass --keep <path> to go on with the path as it is"
  # The list: what an earlier run listed, and what this one will copy.
  : > "$scratch/new-list"
  [ "${#listed[@]}" -eq 0 ] || printf '%s\n' "${listed[@]}" >> "$scratch/new-list"
  [ "${#planned[@]}" -eq 0 ] || printf '%s\n' "${planned[@]}" >> "$scratch/new-list"
  list_tmp="$(mktemp "$list.XXXXXX")" || die 5 "cannot write the list of files to copy; nothing copied"
  LC_ALL=C sort -u "$scratch/new-list" > "$list_tmp" || die 5 "cannot write the list of files to copy; nothing copied"
  mv -f -- "$list_tmp" "$list" || die 5 "cannot write the list of files to copy; nothing copied"
  list_tmp=""
  printf 'LIST=%s\n' "$list"
  if [ "${#to_copy[@]}" -gt 0 ]; then
    for rel in "${to_copy[@]}"; do
      dest="$task_top/$rel"
      mkdir -p "$(dirname "$dest")"
      # The copy makes its file itself, at this path and only where nothing is, for its
      # owner alone, and writes through the file it opened: the path is not opened a
      # second time. So what appeared there since the plan, a file, a folder, or a link,
      # is left as it is, nothing is written into a folder, and what takes the file's
      # place while it is written is not written to. A copy that fails leaves what it
      # wrote; the next run finds a destination that differs, and names it.
      rm -f -- "$scratch/opened"
      copy_rc=0
      (
        umask 077
        set -C
        {
          : > "$scratch/opened"
          if [ -x "$top/$rel" ]; then chmod u+x "$dest" || exit 1; fi
          cat < "$top/$rel" >&3
        } 3> "$dest"
      ) 2> "$scratch/copy-said" || copy_rc=$?
      if [ ! -e "$scratch/opened" ] && { [ -e "$dest" ] || [ -L "$dest" ]; }; then
        printf 'APPEARED=%s\n' "$rel"
        die 5 "something appeared at a destination while this ran and was left as it is: $rel. Run this again"
      fi
      if [ "$copy_rc" -ne 0 ]; then
        cat "$scratch/copy-said" >&2
        exit 1
      fi
      # What is at the path now is looked at once more: a file that took the copy's place
      # is not the copy.
      if ! { [ -f "$dest" ] && [ ! -L "$dest" ] && same_bytes "$top/$rel" "$dest"; }; then
        printf 'APPEARED=%s\n' "$rel"
        die 5 "a destination was replaced while it was copied and was left as it is: $rel. Run this again"
      fi
      printf 'COPIED=%s\n' "$rel"
      count=$((count + 1))
    done
  fi
  printf 'COPIED_COUNT=%s\n' "$count"
}

# as_before: true when every path that the switch writes is as its checks recorded it:
# nothing at or below a path that dev adds, no folder that was absent, a file that was
# absent still absent, and each other one still what git writes out, by type, mode, bytes.
as_before() {
  local meta path old_mode new_mode old_blob new_blob status kind
  if [ "$added" -gt 0 ]; then
    xargs -0 git -c core.longpaths=true --literal-pathspecs -C "$top" ls-files -z --others -- \
      < "$scratch/added" > "$scratch/taken" || die 5 "cannot list the files git does not track; look at $top"
    [ ! -s "$scratch/taken" ] || return 1
  fi
  while IFS= read -r -d '' path; do
    { [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ]; } || return 1
  done < "$scratch/absent"
  # The record holds one line for each path that dev changes or deletes, in this order.
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths that differ; look at $top"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    [ "$old_mode" != 000000 ] || continue
    IFS= read -r kind <&3 || die 5 "cannot read what the checks found; look at $top"
    if [ "$kind" = absent ]; then
      { [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ]; } || return 1
    else
      is_git_output "$old_mode" "$old_blob" "$path" || return 1
    fi
  done < "$scratch/differs" 3< "$scratch/kinds"
}

# The guarded switch of the main folder to dev. A clean status does not make a switch
# safe: git replaces an ignored file at a path dev tracks, and a tracked file whose
# bytes git does not store, without asking, and it writes through a link or a mount
# point among a path's folders into whatever lies behind it.
cmd_switch() {
  [ $# -eq 0 ] || usage
  local target=dev from st meta path old_mode new_mode old_blob new_blob status
  local added=0 stopped="" seen="//" there admin target_sha now record wait="${WORKTREE_LOCK_WAIT:-180}"
  local magic tracked behind left=""
  require_main
  require_branch
  from="$branch"
  [ "$from" != "$target" ] || die 3 "the main folder is on $target already"
  target_sha="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$target^{commit}")" \
    || die 3 "there is no branch $target"
  case "$wait" in
    '' | *[!0123456789]*) die 2 "WORKTREE_LOCK_WAIT must be a number of seconds: '$wait'" ;;
  esac
  take_lock "$(common_dir "$top")/codex-review-loop-merge-lock" "task new" switch "$wait"
  # The switch below puts HEAD on dev itself, so it asks what git would ask: dev must not
  # be in use by another worktree, checked out there or in a rebase or a bisect.
  new_scratch
  git -C "$top" worktree list --porcelain -z > "$scratch/worktree-list" \
    || die 5 "cannot list the repository's worktrees; nothing switched"
  while IFS= read -r -d '' record; do
    [ "$record" != "branch refs/heads/$target" ] \
      || die 3 "the branch $target is checked out in another worktree; nothing switched"
  done < "$scratch/worktree-list"
  # A rebase or a bisect there detaches HEAD, so the list above shows no branch for it.
  # Git reads each entry of worktrees/ in the common git folder with a gitdir file.
  admin="$(common_dir "$top")/worktrees"
  for there in "$admin"/* "$admin"/.[!.]* "$admin"/..?*; do
    if [ -s "$there/gitdir" ] && in_use_by "$there" "$target"; then
      die 3 "the branch $target is in a rebase or a bisect in another worktree; nothing switched"
    fi
  done
  # Under the lock, because a merge changes these files and this branch.
  require_branch
  [ "$branch" = "$from" ] || die 3 "the main folder left the branch $from while this waited; nothing switched"
  st="$(git -C "$top" status --porcelain --untracked-files=no)" || die 5 "git status failed in $top"
  [ -z "$st" ] || die 3 "the main folder has uncommitted changes; nothing switched"
  # A switch applies the rules of a sparse checkout to every path, beyond the paths that
  # differ, which are all that the checks below cover.
  [ "$(git -C "$top" config --type=bool --get core.sparseCheckout || true)" != true ] \
    || die 3 "the main folder has a sparse checkout, whose rules a switch applies beyond the paths these checks cover; nothing switched. Switch it to $target yourself"
  core_symlinks="$(git -C "$top" config --type=bool --get core.symlinks || true)"
  core_filemode="$(git -C "$top" config --type=bool --get core.filemode || true)"
  new_scratch
  find_mounts "$top" "$scratch/mounts"
  # dev is read once more under the lock: its paths are compared for this commit.
  target_sha="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$target^{commit}")" \
    || die 3 "there is no branch $target"
  git -C "$top" diff-tree -r -z --no-renames --raw "$head" "$target_sha" > "$scratch/differs" \
    || die 5 "cannot compare $from with $target; nothing switched"
  : > "$scratch/added"
  : > "$scratch/absent"
  : > "$scratch/deleted"
  : > "$scratch/kinds"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths that differ; nothing switched"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    # The folders above the path: git writes into them, whatever they are.
    up "$path"
    while [ "$parent" != . ]; do
      case "$seen" in
        *"//$parent//"*) break ;;
      esac
      seen="$seen$parent//"
      there="$top/$parent"
      case "$parent" in
        *"$nl"*)
          # The list of mount points holds one path on each line, so it cannot say
          # whether this folder is one.
          printf 'LINE_BREAK=%s\n' "$(one_line "$parent")"
          stopped=yes
          ;;
      esac
      if [ -L "$there" ]; then
        # A link that the index holds is git's own, and the switch replaces it.
        if ! is_entry "$parent"; then
          printf 'THROUGH_LINK=%s\n' "$(one_line "$parent")"
          stopped=yes
        fi
      elif [ -e "$there" ] && [ ! -d "$there" ]; then
        # A file where the switch needs a folder.
        if ! is_entry "$parent"; then
          printf 'IN_THE_WAY=%s\n' "$(one_line "$parent")"
          stopped=yes
        fi
      elif [ -s "$scratch/mounts" ] && [ -d "$there" ] &&
        grep -qxF -- "$(physical "$there")" "$scratch/mounts"; then
        printf 'MOUNT_POINT=%s\n' "$(one_line "$parent")"
        stopped=yes
      elif [ ! -e "$there" ]; then
        # A folder that is not there yet: one the switch makes, also when it fails later.
        printf '%s\0' "$parent" >> "$scratch/absent"
      fi
      up "$parent"
    done
    if [ "$old_mode" = 160000 ] || [ "$new_mode" = 160000 ]; then
      # A submodule's checkout is a repository of its own, which no check here covers.
      printf 'SUBMODULE=%s\n' "$(one_line "$path")"
      stopped=yes
    elif [ "$old_mode" = 000000 ]; then
      printf '%s\0' "$path" >> "$scratch/added"
      added=$((added + 1))
    elif [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ] && left_out "$path"; then
      # A sparse checkout left the file out: nothing is on disk for the switch to replace.
      printf 'absent\n' >> "$scratch/kinds"
    elif ! is_git_output "$old_mode" "$old_blob" "$path"; then
      printf 'LOCAL_BYTES=%s\n' "$(one_line "$path")"
      stopped=yes
    else
      printf 'compared\n' >> "$scratch/kinds"
    fi
    [ "$new_mode" != 000000 ] || printf '%s\0' "$path" >> "$scratch/deleted"
  done < "$scratch/differs"
  if [ "$added" -gt 0 ]; then
    # Untracked and ignored files at or below a path the switch adds.
    xargs -0 git -c core.longpaths=true --literal-pathspecs -C "$top" ls-files -z --others -- \
      < "$scratch/added" > "$scratch/taken" || die 5 "cannot list the files git does not track; nothing switched"
    while IFS= read -r -d '' path; do
      printf 'IN_THE_WAY=%s\n' "$(one_line "$path")"
      stopped=yes
    done < "$scratch/taken"
  fi
  [ -z "$stopped" ] || die 3 "the switch to $target would write where git cannot restore what is there; nothing switched"
  # A git command that knows nothing of the lock can move dev. So git is given the
  # commit whose paths were checked, by its id: it writes the files of that commit and
  # of no other. HEAD is put on dev afterwards, while dev still names that commit.
  now="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$target^{commit}")" || now=""
  [ "$now" = "$target_sha" ] \
    || die 3 "the branch $target moved while its paths were checked; nothing switched. Run this again"
  if ! git -C "$top" switch --quiet --no-overwrite-ignore --detach "$target_sha" >&2; then
    # Git refuses before it writes. A switch that failed later, as when a filter that must
    # run fails, can have written some paths while the branch stayed, and status hides a
    # new file and a file marked assume-unchanged: "nothing switched" is said only when
    # the index and every path that differs are found as they were.
    st="$(git -C "$top" status --porcelain --untracked-files=no)" \
      || die 5 "git switch failed, and git status after it; look at $top"
    { [ "$(branch_of "$top")" = "$from" ] && [ "$(git -C "$top" rev-parse HEAD)" = "$head" ] && [ -z "$st" ] &&
      as_before; } || die 5 "git switch failed after it had changed the main folder; look at $top"
    die 3 "git refused the switch to $target; nothing switched"
  fi
  now="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$target^{commit}")" || now=""
  [ "$now" = "$target_sha" ] \
    || die 5 "the branch $target moved while the switch ran: the main folder holds the commit that was checked, $target_sha, with no branch checked out; look at $top"
  git -C "$top" symbolic-ref -m "worktree.sh: switch to $target" HEAD "refs/heads/$target" \
    || die 5 "cannot put the main folder on $target: it holds $target_sha with no branch checked out; look at $top"
  now="$(git -C "$top" rev-parse HEAD)" || die 5 "cannot read the commit switched to; look at $top"
  [ "$now" = "$target_sha" ] \
    || die 5 "the branch $target moved in the moment it was checked out: the files are those of $target_sha, and the branch is at $now; look at $top"
  # Git warns and goes on when it cannot delete a file, as on Windows while a program
  # holds it open. What dev deletes is gone, or dev tracks it or a path below it now.
  magic=":(top,literal)"
  [ "$(git -C "$top" config --type=bool --get core.ignorecase || true)" != true ] || magic=":(top,literal,icase)"
  while IFS= read -r -d '' path; do
    # Behind a link of dev's that took a folder's place, the path is not the file that
    # was deleted: git writes such a link only once the folder is gone.
    behind=""
    up "$path"
    while [ "$parent" != . ]; do
      if [ -L "$top/$parent" ] && is_entry "$parent"; then behind=yes; break; fi
      up "$parent"
    done
    [ -z "$behind" ] || continue
    { [ -e "$top/$path" ] || [ -L "$top/$path" ]; } || continue
    tracked="$(git -C "$top" ls-files -- "$magic$path")" || die 5 "cannot list the files of $target; look at $top"
    [ -z "$tracked" ] || continue
    printf 'NOT_DELETED=%s\n' "$(one_line "$path")"
    left=yes
  done < "$scratch/deleted"
  [ -z "$left" ] \
    || die 5 "the main folder is on $target, but git could not delete these files, which $target does not track; look at $top"
  printf 'SWITCHED=%s\nFROM=%s\nHEAD_SHA=%s\n' "$target" "$from" "$now"
}

# A file that does not exist prints HASH=missing: a deleted locked test is a change to
# report, not a failure to read. A file that exists but cannot be hashed still fails.
# Each file is hashed by itself, as its bytes are on disk: a filter or a line-ending
# setting would give two files that differ one hash.
cmd_hash() {
  [ $# -ge 1 ] || usage
  local file hash
  for file in "$@"; do
    case "$file" in
      *"$nl"*) die 3 "a file name holds a line break, which a line of hashes cannot hold: $(one_line "$file")" ;;
    esac
  done
  for file in "$@"; do
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
      printf 'HASH=missing %s\n' "$file"
    elif [ -f "$file" ] && [ ! -L "$file" ]; then
      hash="$(git hash-object --no-filters -- "$file")" || die 5 "git hash-object failed for $file"
      printf 'HASH=%s %s\n' "$hash" "$file"
    else
      # A named pipe would keep the read waiting, a folder has no bytes, and a link
      # would give the hash of the file it points to.
      die 5 "not a plain file, so it has no hash: $file"
    fi
  done
}

[ $# -ge 1 ] || usage
command="$1"
shift
case "$command" in
  preflight) cmd_preflight "$@" ;;
  create) cmd_create "$@" ;;
  copy-local) cmd_copy_local "$@" ;;
  switch) cmd_switch "$@" ;;
  hash) cmd_hash "$@" ;;
  *) usage ;;
esac
