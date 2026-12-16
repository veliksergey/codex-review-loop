#!/usr/bin/env bash
# Git steps for a task that runs in a folder of its own beside the main folder. Each
# command prints KEY=value lines on stdout and explanations on stderr.
# Exit codes: 0 done, 2 usage error, 3 refused (nothing changed, or nothing of a merge
# left to undo, its files put back), 4 a rebase stopped at a conflict and stays as git
# left it, 5 git error or other unexpected failure (state may need a look; a merge's lock
# may stay, for merge-resume).
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: worktree.sh preflight
       worktree.sh create <slug> [<base-commit>]
       worktree.sh copy-local <task-folder> <list-file> [--keep <path>]...
       worktree.sh switch
       worktree.sh hash <file>...
       worktree.sh commit <message-file> <expected-tip> <accepted-base> <approved-tree> <copied-list>
       worktree.sh rebase <base-branch> <expected-tip> <accepted-base>
       worktree.sh resolve-continue <onto-commit>
       worktree.sh merge <task-folder> <base-branch> <task-commit> <accepted-base> <copied-list>
       worktree.sh merge-resume [finish|back] [--holder-ended]
hash, commit, rebase, and resolve-continue run inside the task folder; the others in the
main folder.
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
# The pathspecs below give their magic, such as literal and icase, themselves. A caller's
# environment that sets a global kind would make git read the magic as part of a name.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS

# One temporary folder per run, and the lock that this run holds, if any: both go on
# every exit, except the lock of a merge that began to change the main folder, which
# stays with its journal ($merge_open). A failure that set -e stops on exits with that
# command's own code, which could read as 2 or 3, so every exit that did not come
# through die or usage is reported as 5, the code for "take a look".
scratch="" intended="" lock_held="" merge_dir="" list_tmp="" merge_open="" unchanged="nothing changed"
on_exit() {
  local rc=$? left="$lock_held"
  [ -z "$scratch" ] || rm -rf -- "$scratch" || true
  [ -z "$list_tmp" ] || rm -f -- "$list_tmp" || true
  if [ "$rc" -ne 0 ] && [ "$intended" != yes ]; then
    printf 'worktree.sh: unexpected failure (exit %s); state may need a look\n' "$rc" >&2
    rc=5
  fi
  if [ -n "$left" ] && [ -n "$merge_open" ]; then
    printf 'LOCK=%s\n' "$left"
    printf 'worktree.sh: the merge stopped after it began to change the main folder: its lock stays, with the journal of its steps, in %s. Go on with it in the main folder with: worktree.sh merge-resume\n' "$left" >&2
    rc=5
  elif [ -n "$left" ] && ! release_lock "$rc"; then
    # A lock that stays blocks the next command, so this run does not count as done.
    printf 'worktree.sh: could not remove the lock, which stays: %s\n' "$left" >&2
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
# A line break and a tab as variables, so that no expansion below depends on how a
# version of bash reads an escape inside "${...}".
nl='
'
tab="$(printf '\t')"
# The lines that stop_at printed, each between line breaks.
said="$nl"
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
# after it, and on the branch of that name, which goes to $task_branch. With "rebasing"
# as $2 the branch is left to the caller: a rebase in progress detaches HEAD.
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
  task_branch="task/${name:${#prefix}}"
  if [ "${2:-}" != rebasing ]; then
    [ "$(branch_of "$task_top")" = "$task_branch" ] \
      || die 3 "the folder $task_top is not on its branch $task_branch"
  fi
  # A copy of a task's folder keeps the file that names the worktree, and so passes for
  # it by everything above. Git registers the worktree at one place only.
  list_worktrees
  for folder in "${worktrees[@]}"; do
    if [ -d "$folder" ] && [ "$folder" -ef "$task_top" ]; then registered=yes; fi
  done
  [ -n "$registered" ] || die 3 "git registers no worktree of this repository at $task_top"
}

# Sets $top to the main folder and $task_top and $task_branch to the task folder this
# runs in, which must be a task's own (rule 1), without a sparse checkout, whose rules
# git applies beyond the paths that the commands below check. $1 is passed on to
# require_task_folder.
require_task_here() {
  local here record main=""
  here="$(git rev-parse --show-toplevel 2>/dev/null)" || die 3 "not inside a git repository"
  [ "$(git_dir "$here")" != "$(common_dir "$here")" ] \
    || die 3 "this is the repository's main folder; run this inside the task's folder"
  new_scratch
  git -C "$here" worktree list --porcelain -z > "$scratch/worktree-list" \
    || die 5 "cannot list the repository's worktrees; nothing changed"
  # Git lists the main folder first.
  IFS= read -r -d '' record < "$scratch/worktree-list" || record=""
  case "$record" in
    "worktree "*) main="${record#worktree }" ;;
  esac
  [ -n "$main" ] || die 5 "cannot find the repository's main folder; nothing changed"
  # The x keeps a line break at the end of the path, which $(...) would cut off.
  top="$(git -C "$main" rev-parse --show-toplevel 2>/dev/null && printf x)" \
    || die 3 "the repository's main folder holds no files to work in, as in a bare repository: $(one_line "$main")"
  top="${top%x}"
  top="${top%$nl}"
  case "$top" in
    *"$nl"*) die 3 "the main folder's path holds a line break, which the task's records cannot hold: $(one_line "$top")" ;;
  esac
  [ "$(git_dir "$top")" = "$(common_dir "$top")" ] || die 3 "cannot find the repository's main folder; nothing changed"
  require_task_folder "$here" "${1:-}"
  [ "$(git -C "$task_top" config --type=bool --get core.sparseCheckout || true)" != true ] \
    || die 3 "the task folder has a sparse checkout, whose rules git applies beyond the paths this command checks; nothing changed"
}

# no_operation <folder> [rebase]: refuses while git has an operation in progress in the
# worktree <folder>, a rebase among them unless "rebase" is given: a commit would take
# that operation's state, a rebase would not start, and a merge would move the parent of
# a commit the user makes later.
no_operation() {
  local path
  git -C "$1" rev-parse --path-format=absolute --git-path MERGE_HEAD --git-path CHERRY_PICK_HEAD \
    --git-path REVERT_HEAD --git-path sequencer --git-path BISECT_LOG --git-path rebase-merge \
    --git-path rebase-apply > "$scratch/operations" || die 5 "cannot read the git state of $1; nothing changed"
  while IFS= read -r path; do
    case "${2:-}/${path##*/}" in
      rebase/rebase-merge | rebase/rebase-apply) continue ;;
    esac
    if [ -e "$path" ] || [ -L "$path" ]; then
      die 3 "git has an operation in progress in $1 (${path##*/}); end it first; nothing changed"
    fi
  done < "$scratch/operations"
}

# check_id <what> <value>: <value> must be an object id, whole or abbreviated.
check_id() {
  case "$2" in
    '' | *[!0123456789abcdef]*) die 2 "$1 must be an object id: '$2'" ;;
  esac
}

# Sets $tip to the commit of the task's branch, which must be the commit <expected>
# (rule 2): a commit that anyone else made there, or one that is gone, stops the task.
require_tip() {
  local want
  want="$(git -C "$task_top" rev-parse --verify --quiet "$1^{commit}")" || die 3 "no such commit: $1"
  tip="$(git -C "$task_top" rev-parse --verify --quiet "refs/heads/$task_branch^{commit}")" \
    || die 3 "the branch $task_branch has no commit"
  if [ "$tip" != "$want" ]; then
    printf 'TIP=%s\n' "$tip"
    die 3 "the branch $task_branch is at $tip, not at the commit given, $want: a commit that the task did not record is there, or one it recorded is gone; nothing changed"
  fi
}

# Sets $accepted_sha to the commit <accepted>, the base the task sits on, which the
# branch's tip must hold.
require_accepted() {
  accepted_sha="$(git -C "$task_top" rev-parse --verify --quiet "$1^{commit}")" || die 3 "no such commit: $1"
  git -C "$task_top" merge-base --is-ancestor "$accepted_sha" "$tip" \
    || die 3 "the accepted base $accepted_sha is not part of the branch $task_branch; nothing changed"
}

# Sets $magic to the pathspec magic for a path as it is, and $glob_magic for a pattern:
# by the letters' case too, where git records that the file system of $wt ignores case.
set_magic() {
  magic=":(top,literal)"
  glob_magic=":(top,glob)"
  if [ "$(git -C "$wt" config --type=bool --get core.ignorecase || true)" = true ]; then
    magic=":(top,literal,icase)"
    glob_magic=":(top,glob,icase)"
  fi
}

# glob_escape <path>: the path as a pattern of git's glob magic that matches it alone.
glob_escape() {
  local rest="$1" out="" c
  while [ -n "$rest" ]; do
    c="${rest:0:1}"
    rest="${rest:1}"
    case "$c" in
      '*' | '?' | '[' | '\') out="$out\\$c" ;;
      *) out="$out$c" ;;
    esac
  done
  printf '%s' "$out"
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

# quoted <text>: the text between single quotes, as a shell reads it back.
quoted() {
  local q="'" bs='\'
  printf "'%s'" "${1//$q/$q$bs$q$q}"
}

# Reports the lock $1 that another command holds, and stops. A merge keeps a journal of
# its steps beside its holder file: from step 6b on, the main folder may be half updated,
# and the lock must stay until that merge is put right. So the command to remove a lock
# is named only when its holder has ended and no such step is open.
report_lock() {
  local dir="$1" holder="" operation="" pid="" time="" key value alive line step="" open=no left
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
  if [ -f "$dir/journal" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        "step: 6a") step=6a open=no ;;
        "step: "*) step="${line#step: }" open=yes ;;
        "end: "*) step=ended open=no ;;
      esac
    done < "$dir/journal"
  fi
  alive="$(runs "$pid")"
  if [ "$alive" = yes ] || [ "$open" = yes ]; then
    left=no
  elif [ "$alive" = no ]; then
    left=yes
  else
    left=unknown
  fi
  printf 'LOCK=%s\nLOCK_HOLDER=%s\nLOCK_OPERATION=%s\nLOCK_TIME=%s\nLOCK_PID=%s\nLOCK_HOLDER_RUNS=%s\nLOCK_STEP=%s\nLOCK_OPEN=%s\nLOCK_LEFT_BEHIND=%s\n' \
    "$dir" "$holder" "$operation" "$time" "$pid" "$alive" "$step" "$open" "$left"
  local who="${holder:-holder unknown}, ${operation:-operation unknown}, since ${time:-an unknown time}"
  if [ "$alive" = yes ]; then
    die 3 "another command holds the lock ($who) and still runs. Nothing was changed here; run this again once it has ended"
  elif [ "$open" = yes ]; then
    die 3 "the lock's journal shows step $step of the merge of ${holder:-a task} begun and not ended: the main folder may be half updated, and the lock stays until that merge is put right. Go on with that merge in the main folder with: worktree.sh merge-resume; do not remove the lock. Nothing was changed here"
  elif [ "$left" = yes ]; then
    die 3 "the lock was left behind: its holder ($who) has ended, and no step of a merge is open. Nothing was changed here. Once no task command runs in this repository, remove the lock with: rm -r -- $(quoted "$dir")"
  fi
  die 3 "another command holds the lock ($who), and whether its process still runs cannot be told. Nothing was changed here, and the lock stays"
}

# release_lock <exit code>: removes the lock this run holds, with a merge's journal,
# records, and copies, after the journal has recorded the end. When the folder cannot be
# removed, its holder file is put back, so that what stays still names its holder.
release_lock() {
  local dir="$lock_held" record
  lock_held=""
  record="$(cat "$dir/holder" 2>/dev/null)" || record=""
  if [ -f "$dir/journal" ]; then printf 'end: exit %s\n' "$1" >> "$dir/journal" 2>/dev/null || true; fi
  if rm -rf -- "$dir/copies" "$dir"/resume-of-* "$dir"/claim-new.* &&
    rm -f -- "$dir/index-6a" "$dir/index-found" "$dir/differs" "$dir/kinds" "$dir/absent" "$dir/attrs-6a" "$dir/holder.new" \
      "$dir/journal" "$dir/holder" && rmdir -- "$dir"; then return 0; fi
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
# The helpers below look at the worktree $wt: the main folder for switch, the task folder
# for the task's commands. $unchanged says what a failure of git among them leaves.
# is_git_output <mode> <blob> <path>: true when the file at <path> in $wt is, by type,
# mode, and bytes, what git writes out here for that blob. Git's status cannot tell: it
# compares a file as it would store it. A link is compared by where it points.
is_git_output() {
  local mode="$1" blob="$2" file="$wt/$3" link_text blob_text
  case "$mode" in
    120000)
      if [ "$core_symlinks" = false ]; then
        # Git writes a link out as a plain file that holds the link's text.
        { [ -f "$file" ] && [ ! -L "$file" ]; } || return 1
        git -C "$wt" cat-file blob "$blob" > "$scratch/expected" \
          || die 5 "git could not write out its version of $(one_line "$3"); $unchanged"
        same_bytes "$scratch/expected" "$file"
      else
        [ -L "$file" ] || return 1
        # -n: no line break of readlink's own, which macOS's leaves out after a target
        # that ends in one. The x keeps a line break at the end, which $(...) would cut.
        link_text="$(readlink -n "$file" && printf x)" \
          || die 5 "cannot read the link $(one_line "$3"); $unchanged"
        blob_text="$(git -C "$wt" cat-file blob "$blob" && printf x)" \
          || die 5 "git could not write out its version of $(one_line "$3"); $unchanged"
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
      git -C "$wt" cat-file --filters --path="$3" "$blob" > "$scratch/expected" \
        || die 5 "git could not write out its version of $(one_line "$3"); $unchanged"
      same_bytes "$scratch/expected" "$file"
      ;;
    *) return 1 ;;
  esac
}

# stored_differs <mode> <blob> <path>: true when the file at <path> in $wt, as git would
# store it, is not that blob with that mode: an edit, as one that a flag hides from git.
# Bytes that git maps to that blob, as a line-ending setting can, are no edit.
stored_differs() {
  local mode="$1" blob="$2" file="$wt/$3" stored
  case "$mode" in
    # Git stores a link as its text, and writes that text out unchanged.
    120000) ! is_git_output "$mode" "$blob" "$3" ;;
    100644 | 100755)
      { [ -f "$file" ] && [ ! -L "$file" ]; } || return 0
      if [ "$core_filemode" != false ]; then
        if [ "$mode" = 100755 ]; then [ -x "$file" ] || return 0; else [ ! -x "$file" ] || return 0; fi
      fi
      stored="$(git -C "$wt" hash-object --path="$3" -- "$3")" \
        || die 5 "git could not read $(one_line "$3") as it would store it; $unchanged"
      [ "$stored" != "$blob" ]
      ;;
    # A submodule's checkout is a repository of its own, which is not compared here.
    *) return 0 ;;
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
  die 5 "cannot compare $(one_line "$2") with what it should hold; $unchanged"
}

# True when the index marks <path> in $wt as skip-worktree, the mark of a file that a
# sparse checkout leaves out. Git tags such an entry S, or s with assume-unchanged too.
left_out() {
  local tag
  tag="$(git --literal-pathspecs -C "$wt" ls-files -t -- "$1")" || return 1
  case "$tag" in
    [Ss]" "*) return 0 ;;
  esac
  return 1
}

# is_entry <path>: true when the index of $wt holds <path> itself, a file or a link,
# and not only files below it.
is_entry() {
  local first=""
  git --literal-pathspecs -C "$wt" ls-files -z -- "$1" > "$scratch/entry" || return 1
  IFS= read -r -d '' first < "$scratch/entry" || true
  [ "$first" = "$1" ]
}

# stop_at <key> <path>: prints <key>=<path> unless that line was printed already, and
# sets $stopped: two checks can find one path.
stop_at() {
  local line
  line="$1=$(one_line "$2")"
  case "$said" in
    *"$nl$line$nl"*) ;;
    *)
      printf '%s\n' "$line"
      said="$said$line$nl"
      ;;
  esac
  stopped=yes
}

# check_above <path>: looks at each folder above <path> in $wt, since git writes into
# them, whatever they are. For each one that stops the command it prints LINE_BREAK,
# THROUGH_LINK, IN_THE_WAY, MOUNT_POINT, or OTHER_REPOSITORY and sets $stopped. A folder
# that is not there yet goes to $scratch/absent. The folders already looked at are in
# $seen.
check_above() {
  local there
  up "$1"
  while [ "$parent" != . ]; do
    case "$seen" in
      *"//$parent//"*) break ;;
    esac
    seen="$seen$parent//"
    there="$wt/$parent"
    # The list of mount points holds one path on each line, so it cannot say whether a
    # folder with a line break in its name is one.
    case "$parent" in
      *"$nl"*) stop_at LINE_BREAK "$parent" ;;
    esac
    if [ -L "$there" ]; then
      # A link that the index holds is git's own, and git replaces it.
      is_entry "$parent" || stop_at THROUGH_LINK "$parent"
    elif [ -e "$there" ] && [ ! -d "$there" ]; then
      # A file where git needs a folder.
      is_entry "$parent" || stop_at IN_THE_WAY "$parent"
    elif [ -s "$scratch/mounts" ] && [ -d "$there" ] &&
      grep -qxF -- "$(physical "$there")" "$scratch/mounts"; then
      stop_at MOUNT_POINT "$parent"
    elif [ -d "$there" ] && { [ -e "$there/.git" ] || [ -L "$there/.git" ]; }; then
      # Another repository, a submodule's checkout among them: git lists no file inside
      # it, so nothing there can be checked, and it would write into it all the same.
      stop_at OTHER_REPOSITORY "$parent"
    elif [ ! -e "$there" ]; then
      # A folder that is not there yet: one that git makes, also when it fails later.
      printf '%s\0' "$parent" >> "$scratch/absent"
    fi
    up "$parent"
  done
}

# list_untracked <specs> <out>: lists to <out> the files that git does not track, ignored
# or not, at the NUL-separated pathspecs of <specs>. Git passes over a folder it may
# enter and not list with a warning and exit 0, and a listing that is not whole is no
# answer: that warning stops the command. Git's messages are asked for in English.
list_untracked() {
  if ! LC_ALL=C xargs -0 git -c core.longpaths=true -C "$wt" ls-files -z --others -- \
    < "$1" > "$2" 2> "$scratch/listing-said"; then
    cat -- "$scratch/listing-said" >&2
    die 5 "cannot list the files git does not track; $unchanged"
  fi
  [ ! -s "$scratch/listing-said" ] || cat -- "$scratch/listing-said" >&2
  if LC_ALL=C grep -q '^warning: could not open directory ' "$scratch/listing-said"; then
    die 3 "git could not list every file where this writes: it passed over a folder it could not open (see above); $unchanged"
  fi
}

# untracked_at <file of paths>: prints IN_THE_WAY for each file that git does not track,
# ignored or not, at or below a path of the NUL-separated list, and sets $stopped. Each
# path is given with $magic, so that where the file system ignores case a file is found
# by any case of its letters, as git would find it when it writes there.
untracked_at() {
  local path
  [ -s "$1" ] || return 0
  : > "$scratch/specs"
  while IFS= read -r -d '' path; do
    printf '%s%s\0' "$magic" "$path" >> "$scratch/specs"
  done < "$1"
  list_untracked "$scratch/specs" "$scratch/taken"
  while IFS= read -r -d '' path; do
    stop_at IN_THE_WAY "$path"
  done < "$scratch/taken"
}

# untracked_aside <file of paths>: prints IN_THE_WAY for each file that git does not
# track, ignored or not, named as a path of the NUL-separated list, then "~", then
# anything, or inside a folder so named, which git deletes to write the file there.
# Where a conflict makes git move a file aside, it writes it as <path>~<label>, and a
# rebase labels the sides otherwise than merge-tree does: "HEAD", or the commit's short
# id and subject, with a number after it when that name is taken.
untracked_aside() {
  local path escaped
  [ -s "$1" ] || return 0
  : > "$scratch/aside-specs"
  while IFS= read -r -d '' path; do
    escaped="$(glob_escape "$path")"
    # In git's glob magic * stops at a slash, and **, after one, takes the rest.
    printf '%s%s~*\0%s%s~*/**\0' "$glob_magic" "$escaped" "$glob_magic" "$escaped" >> "$scratch/aside-specs"
  done < "$1"
  list_untracked "$scratch/aside-specs" "$scratch/taken"
  while IFS= read -r -d '' path; do
    stop_at IN_THE_WAY "$path"
  done < "$scratch/taken"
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
  wt="$top"
  unchanged="nothing switched"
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
    check_above "$path"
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
    unchanged="look at $top"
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

# Commits the approved change on the task's branch (4.7, step 3): what it stages must be
# the approved tree, it runs the repository's hooks, and it never amends. The list of
# copied files is the one copy-local wrote, a path on each line.
cmd_commit() {
  [ $# -eq 5 ] || usage
  local msg="$1" expected="$2" accepted="$3" approved="$4" copied="$5"
  local count approved_tree entry meta tag mode blob stage path hidden="" found="" index staged now new parents tree changed=no
  check_id "the expected tip" "$expected"
  check_id "the accepted base" "$accepted"
  check_id "the approved tree" "$approved"
  { [ -f "$msg" ] && [ -s "$msg" ]; } || die 2 "the message file is missing or empty: $msg"
  [ -f "$copied" ] || die 2 "the list of copied files is not a file: $copied"
  # Git runs in the task folder, so a relative name is made whole.
  case "$msg" in
    /* | ?:[/\\]*) ;;
    *) msg="$PWD/$msg" ;;
  esac
  require_task_here
  no_operation "$task_top"
  require_tip "$expected"
  require_accepted "$accepted"
  # A task makes two commits at most (4.7, step 4).
  count="$(git -C "$task_top" rev-list --count "$accepted_sha..$tip")" || die 5 "cannot count the task's commits; nothing changed"
  [ "$count" -lt 2 ] \
    || die 3 "the branch $task_branch holds $count commits after the accepted base, and a task makes two at most; nothing committed"
  [ "$(git -C "$task_top" cat-file -t "$approved" 2>/dev/null)" = tree ] || die 3 "no such tree: $approved"
  approved_tree="$(git -C "$task_top" rev-parse --verify --quiet "$approved^{tree}")" || die 3 "no such tree: $approved"
  [ "$approved_tree" != "$(git -C "$task_top" rev-parse "$tip^{tree}")" ] \
    || die 3 "the approved tree is the one the branch holds already: nothing to commit"
  wt="$task_top"
  unchanged="nothing committed"
  core_symlinks="$(git -C "$wt" config --type=bool --get core.symlinks || true)"
  core_filemode="$(git -C "$wt" config --type=bool --get core.filemode || true)"
  set_magic
  : > "$scratch/copied-specs"
  while IFS= read -r path || [ -n "$path" ]; do
    [ -z "$path" ] || printf '%s%s\0' "$magic" "$path" >> "$scratch/copied-specs"
  done < "$copied"
  [ -z "$(git -C "$wt" ls-files -u)" ] || die 3 "the index holds unmerged paths; nothing committed"
  # Git tags a file marked assume-unchanged with a small letter, and one marked
  # skip-worktree with S; add -A passes over both, and would leave their edits out.
  # Without -z git quotes a name, so that each entry is one line: the index is read
  # entry by entry only when some entry carries a flag.
  git -C "$wt" ls-files -v > "$scratch/tags" || die 5 "cannot list the index; nothing committed"
  if grep -q -e '^[abcdefghijklmnopqrstuvwxyz] ' -e '^S ' "$scratch/tags"; then
    git -C "$wt" ls-files -v -s -z > "$scratch/entries" || die 5 "cannot list the index; nothing committed"
  else
    : > "$scratch/entries"
  fi
  while IFS= read -r -d '' entry; do
    meta="${entry%%$tab*}"
    path="${entry#*$tab}"
    read -r tag mode blob stage <<< "$meta"
    case "$tag" in
      [abcdefghijklmnopqrstuvwxyz] | S) ;;
      *) continue ;;
    esac
    if stored_differs "$mode" "$blob" "$path"; then
      printf 'HIDDEN_EDIT=%s\n' "$(one_line "$path")"
      hidden=yes
    fi
  done < "$scratch/entries"
  [ -z "$hidden" ] \
    || die 3 "a file whose flag hides its edit from git differs from the index, and git add would leave the edit out of the commit; nothing committed"
  # What would be staged is computed in a copy of the index, as the gate computes the
  # approved tree, so that a refusal leaves the index as it is. The copy keeps the time
  # of the index: git takes a file whose size and time match its entry as unchanged
  # unless the index is no newer than the file, and a newer copy would hide an edit made
  # in the second of the index's last write.
  index="$(git -C "$wt" rev-parse --path-format=absolute --git-path index)" || die 5 "cannot find the index; nothing committed"
  cp -p -- "$index" "$scratch/index" || die 5 "cannot copy the index; nothing committed"
  GIT_INDEX_FILE="$scratch/index" git -C "$wt" add -A >&2 || die 5 "git add failed in a copy of the index; nothing committed"
  staged="$(GIT_INDEX_FILE="$scratch/index" git -C "$wt" write-tree)" || die 5 "git write-tree failed; nothing committed"
  if [ -s "$scratch/copied-specs" ]; then
    GIT_INDEX_FILE="$scratch/index" xargs -0 git -c core.longpaths=true -C "$wt" ls-files -z -- \
      < "$scratch/copied-specs" > "$scratch/found" || die 5 "cannot look for the copied files; nothing committed"
    while IFS= read -r -d '' path; do
      printf 'COPIED_FILE=%s\n' "$(one_line "$path")"
      found=yes
    done < "$scratch/found"
    [ -z "$found" ] || die 3 "a local file that was copied into the task folder would be committed; nothing committed"
  fi
  if [ "$staged" != "$approved_tree" ]; then
    printf 'TREE_STAGED=%s\nTREE_APPROVED=%s\n' "$staged" "$approved_tree"
    die 3 "what would be committed is not the approved tree: something changed after the approval; nothing committed"
  fi
  git -C "$wt" add -A >&2 || die 5 "git add failed, and the index can hold some of the changes staged; nothing committed"
  staged="$(git -C "$wt" write-tree)" || die 5 "git write-tree failed; the index holds the changes staged; nothing committed"
  if [ "$staged" != "$approved_tree" ]; then
    printf 'TREE_STAGED=%s\nTREE_APPROVED=%s\n' "$staged" "$approved_tree"
    die 5 "the folder changed while this ran: the index holds its changes staged, and they are not the approved tree; nothing committed"
  fi
  now="$(git -C "$wt" rev-parse --verify --quiet "refs/heads/$task_branch^{commit}")" || now=""
  [ "$now" = "$tip" ] || die 5 "the branch $task_branch moved while this ran; nothing committed; look at $wt"
  # No --no-verify: the repository's hooks run. No --amend: a commit is always new.
  if ! git -C "$wt" commit --quiet -F "$msg" >&2; then
    now="$(git -C "$wt" rev-parse --verify --quiet "refs/heads/$task_branch^{commit}")" || now=""
    [ "$now" = "$tip" ] || die 5 "git commit failed after the branch moved; look at $wt"
    die 3 "git or a hook refused the commit (see above); nothing was committed, and the changes stay staged"
  fi
  new="$(git -C "$wt" rev-parse --verify --quiet "refs/heads/$task_branch^{commit}")" || die 5 "cannot read the commit made; look at $wt"
  [ "$(git -C "$wt" symbolic-ref --quiet HEAD || true)" = "refs/heads/$task_branch" ] \
    || die 5 "after the commit $new the task folder is not on $task_branch; look at $wt"
  parents="$(git -C "$wt" rev-list --parents -n 1 "$new")" || die 5 "cannot read the commit made; look at $wt"
  [ "$parents" = "$new $tip" ] || die 5 "the branch's new commit $new does not follow $tip alone; look at $wt"
  tree="$(git -C "$wt" rev-parse "$new^{tree}")" || die 5 "cannot read the commit made; look at $wt"
  # A hook can stage a copied file that no ignore rule keeps out of it then.
  if [ -s "$scratch/copied-specs" ]; then
    GIT_INDEX_FILE="$scratch/committed" git -C "$wt" read-tree "$tree" \
      || die 5 "cannot read the commit $new to look for copied files; look at $wt"
    GIT_INDEX_FILE="$scratch/committed" xargs -0 git -c core.longpaths=true -C "$wt" ls-files -z -- \
      < "$scratch/copied-specs" > "$scratch/found" || die 5 "cannot look for copied files in the commit $new; look at $wt"
    while IFS= read -r -d '' path; do
      printf 'COPIED_FILE=%s\n' "$(one_line "$path")"
      found=yes
    done < "$scratch/found"
    if [ -n "$found" ]; then
      printf 'COMMIT=%s\n' "$new"
      die 5 "a hook put a local file that was copied into the task folder into the commit $new, which this command neither amends nor resets; the task stays stopped. Look at $wt"
    fi
  fi
  [ "$tree" = "$approved_tree" ] || changed=yes
  printf 'COMMIT=%s\nPARENT=%s\nTREE_APPROVED=%s\nTREE_COMMITTED=%s\nHOOK_CHANGED=%s\n' \
    "$new" "$tip" "$approved_tree" "$tree" "$changed"
}

# rebase_stopped <onto>: the rebase stopped, and stays as git left it. At a conflict it
# names each file and exits 4; stopped for another reason, it exits 5.
rebase_stopped() {
  local entry path last="" any="" at
  at="$(git -C "$task_top" rev-parse --verify --quiet REBASE_HEAD)" || at=""
  printf 'ONTO=%s\nSTOPPED_AT=%s\n' "$1" "$at"
  git -C "$task_top" ls-files -u -z > "$scratch/unmerged" \
    || die 5 "the rebase stopped, and its unmerged paths cannot be listed; it stays as git left it in $task_top"
  # A path has a line for each of its stages, one after the other.
  while IFS= read -r -d '' entry; do
    path="${entry#*$tab}"
    [ "$path" != "$last" ] || continue
    last="$path"
    printf 'CONFLICT=%s\n' "$(one_line "$path")"
    any=yes
  done < "$scratch/unmerged"
  [ -n "$any" ] || die 5 "the rebase stopped without a conflict (see git's message above); it stays as git left it in $task_top"
  die 4 "the rebase stopped at a conflict and stays as git left it: resolve it in $task_top, stage the resolution, and run resolve-continue"
}

# rebase_ended <onto>: the rebase is over, so the task folder must be on its branch
# again (rule 1), whose tip holds <onto>.
rebase_ended() {
  local now nothing=no
  [ "$(branch_of "$task_top")" = "$task_branch" ] \
    || die 5 "the rebase ended, but the task folder is not on $task_branch; look at $task_top"
  now="$(git -C "$task_top" rev-parse --verify --quiet "refs/heads/$task_branch^{commit}")" \
    || die 5 "cannot read the branch $task_branch after the rebase; look at $task_top"
  git -C "$task_top" merge-base --is-ancestor "$1" "$now" \
    || die 5 "after the rebase the branch $task_branch does not hold $1; look at $task_top"
  # Replaying the task's commits changed nothing: the base holds the change already.
  [ "$now" != "$1" ] || nothing=yes
  printf 'TIP=%s\nNOTHING_TO_MERGE=%s\n' "$now" "$nothing"
}

# check_rewritten <file>: for each tracked path of the NUL-separated list, the folders
# above it, and whether the file is what git writes out for it (rule 6). A rebase writes
# over a file that is not: LOCAL_BYTES. A submodule's checkout is a repository of its
# own, which no check here covers: SUBMODULE.
check_rewritten() {
  local entry meta path mode blob stage
  [ -s "$1" ] || return 0
  xargs -0 git -c core.longpaths=true --literal-pathspecs -C "$wt" ls-files -s -z -- \
    < "$1" > "$scratch/tracked" || die 5 "cannot list the tracked files; $unchanged"
  while IFS= read -r -d '' entry; do
    meta="${entry%%$tab*}"
    path="${entry#*$tab}"
    read -r mode blob stage <<< "$meta"
    check_above "$path"
    if [ "$mode" = 160000 ]; then
      stop_at SUBMODULE "$path"
    elif [ ! -e "$wt/$path" ] && [ ! -L "$wt/$path" ]; then
      # A file that a flag keeps git from seeing gone: nothing is there to lose.
      continue
    elif ! is_git_output "$mode" "$blob" "$path"; then
      stop_at LOCAL_BYTES "$path"
    fi
  done < "$scratch/tracked"
}

# add_paths <from> <to> <git args...>: runs git diff-tree with the args, -r -z --raw
# --no-renames, and adds each path it prints to the NUL-separated list <to>. A change
# to or from a submodule stops the command: SUBMODULE.
add_paths() {
  local list="$1" meta path old_mode new_mode old_blob new_blob status
  shift
  git -C "$wt" diff-tree -r -z --raw --no-renames "$@" > "$scratch/diff" \
    || die 5 "cannot list the paths the rebase writes; $unchanged"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the rebase writes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    if [ "$old_mode" = 160000 ] || [ "$new_mode" = 160000 ]; then
      stop_at SUBMODULE "$path"
    fi
    printf '%s\0' "$path" >> "$list"
  done < "$scratch/diff"
}

# Refuses a git whose merge-tree cannot work out a merge without writing it, which came
# with git 2.38.
require_merge_tree() {
  local usage_text
  usage_text="$(git merge-tree -h 2>&1)" || true
  case "$usage_text" in
    *--write-tree*) ;;
    *) die 3 "this command needs git 2.38 or newer, whose merge-tree works out what a rebase writes; $unchanged" ;;
  esac
}

# simulate_picks <tree> <file> <list> <aside>: what each pick of the commits in <file>,
# oldest first, writes onto <tree>, as git's merge works it out in merge-tree without
# writing anything: the merge follows a rename of a file or of a folder to where the
# change then goes, which the commits' own paths do not show. The paths that differ
# between each pick's tree and the tree before it go to the NUL-separated <list>; for a
# file that the merge moved aside, as <path>~<label>, the <path> goes to <aside>. The
# picks stop at the first one that conflicts, as the rebase does.
simulate_picks() {
  local ours="$1" commit parent temp out rc result name label suffix
  while IFS= read -r commit; do
    parent="$(git -C "$wt" rev-parse --verify --quiet "$commit^")" \
      || die 5 "cannot read the parent of the commit $commit; $unchanged"
    # A commit of <tree> on the pick's own parent, which belongs to no branch: merge-tree
    # then merges from that parent, as the pick does.
    temp="$(GIT_AUTHOR_NAME=worktree.sh GIT_AUTHOR_EMAIL=worktree.sh@example.invalid \
      GIT_COMMITTER_NAME=worktree.sh GIT_COMMITTER_EMAIL=worktree.sh@example.invalid \
      git -C "$wt" commit-tree --no-gpg-sign -p "$parent" -m "what a pick writes" "$ours")" \
      || die 5 "cannot work out what the rebase writes; $unchanged"
    rc=0
    out="$(git -C "$wt" merge-tree --write-tree "$temp" "$commit")" || rc=$?
    [ "$rc" -le 1 ] || die 5 "git merge-tree failed; $unchanged"
    # The first line is the merged tree; what follows names the conflicts.
    result="${out%%$nl*}"
    git -C "$wt" diff-tree -r -z --no-renames --name-only "$ours" "$result" > "$scratch/pick" \
      || die 5 "cannot work out what the rebase writes; $unchanged"
    cat -- "$scratch/pick" >> "$3" || die 5 "cannot work out what the rebase writes; $unchanged"
    # merge-tree labels the sides by the ids it was given.
    while IFS= read -r -d '' name; do
      for label in "$temp" "$commit"; do
        suffix="~$label"
        case "$name" in
          *"$suffix"*) printf '%s\0' "${name%%$suffix*}" >> "$4" ;;
        esac
      done
    done < "$scratch/pick"
    [ "$rc" -eq 0 ] || break
    ours="$result"
  done < "$2"
}

# held_in <commit>: true when <commit> holds the task's tip's version of each path that
# the task changed since its accepted base, also when the task changed none in all, as
# the merge's change_in counts it.
held_in() {
  local path
  git -C "$wt" diff-tree -r -z --name-only --no-renames "$accepted_sha" "$tip" > "$scratch/task-paths" \
    || die 5 "cannot list the paths the task changed; nothing changed"
  [ -s "$scratch/task-paths" ] || return 0
  : > "$scratch/task-specs"
  while IFS= read -r -d '' path; do
    printf ':(top,literal)%s\0' "$path" >> "$scratch/task-specs"
  done < "$scratch/task-paths"
  xargs -0 git -c core.longpaths=true -C "$wt" diff-tree -r -z --name-only --no-renames "$tip" "$1" -- \
    < "$scratch/task-specs" > "$scratch/held" || die 5 "cannot compare the task's paths with the base; nothing changed"
  [ ! -s "$scratch/held" ]
}

# Rebases the task's branch onto the tip of its base (4.7, step 5). It never aborts a
# rebase: one that stops at a conflict stays as git left it, for resolve-continue.
cmd_rebase() {
  [ $# -eq 3 ] || usage
  local base="$1" expected="$2" accepted="$3" base_sha st commit path record rc=0 stopped="" seen="//" onto
  case "$base" in
    '' | -*) die 2 "the base must be the name of a branch: '$base'" ;;
  esac
  check_id "the expected tip" "$expected"
  check_id "the accepted base" "$accepted"
  require_task_here
  no_operation "$task_top"
  [ "$base" != "$task_branch" ] || die 3 "the base cannot be the task's own branch"
  require_tip "$expected"
  require_accepted "$accepted"
  # Each change and each file that git neither tracks nor ignores is named: one can be
  # where the rebase writes.
  git -C "$task_top" status --porcelain=v1 -z --no-renames --untracked-files=all > "$scratch/status" \
    || die 5 "git status failed in $task_top"
  while IFS= read -r -d '' record; do
    if [ "${record:0:2}" = '??' ]; then
      stop_at UNTRACKED "${record:3}"
    else
      stop_at UNCOMMITTED "${record:3}"
    fi
  done < "$scratch/status"
  [ -z "$stopped" ] \
    || die 3 "the task folder has uncommitted changes or files that git does not track, named above; nothing changed"
  # The base is read once: its checks and the rebase use this commit.
  base_sha="$(git -C "$task_top" rev-parse --verify --quiet "refs/heads/$base^{commit}")" || die 3 "there is no branch $base"
  # Rule 3: a base that moved other than forward could take back what the user removed.
  if ! git -C "$task_top" merge-base --is-ancestor "$accepted_sha" "$base_sha"; then
    printf 'BASE_SHA=%s\n' "$base_sha"
    die 3 "the base $base, at $base_sha, does not descend from the accepted base $accepted_sha: it moved other than forward, as after a reset; nothing changed"
  fi
  if [ "$base_sha" = "$accepted_sha" ]; then
    printf 'BASE_MOVED=no\nBASE_SHA=%s\nTIP=%s\n' "$base_sha" "$tip"
    return 0
  fi
  # Rule 4: git treats an ignored file as expendable, so the paths the rebase writes are
  # checked first. The commits it replays are those of the branch that the base lacks.
  wt="$task_top"
  unchanged="nothing changed"
  core_symlinks="$(git -C "$wt" config --type=bool --get core.symlinks || true)"
  core_filemode="$(git -C "$wt" config --type=bool --get core.filemode || true)"
  set_magic
  find_mounts "$wt" "$scratch/mounts"
  : > "$scratch/absent"
  : > "$scratch/new-paths"
  : > "$scratch/rewritten"
  : > "$scratch/aside"
  require_merge_tree
  # Paths the task's tip does not track and the rebase writes: tracked in the base's tip,
  # or in a commit it replays. Then the tracked files it rewrites: those whose version
  # differs between the task's tip and the base's tip, and those a replayed commit changes.
  add_paths "$scratch/new-paths" --diff-filter=A "$tip" "$base_sha"
  add_paths "$scratch/rewritten" "$tip" "$base_sha"
  # A base whose tip holds the task's version of each path the task changed, as after a
  # merge's update committed in the main folder: replaying leaves that tip, and a commit
  # before the task's last can conflict there. The rebase then replays nothing, and
  # writes only what differs between the two tips.
  onto=(--onto "$base_sha" "$tip")
  if ! held_in "$base_sha"; then
    onto=("$base_sha")
    git -C "$wt" rev-list "$base_sha..$tip" > "$scratch/replayed" || die 5 "cannot list the commits to replay; nothing changed"
    while IFS= read -r commit; do
      add_paths "$scratch/new-paths" --diff-filter=A "$tip" "$commit"
      add_paths "$scratch/rewritten" "$commit^" "$commit"
    done < "$scratch/replayed"
    # And what each pick writes onto the base's tip, which follows the base's renames.
    git -C "$wt" rev-list --reverse "$base_sha..$tip" > "$scratch/picks" || die 5 "cannot list the commits to replay; nothing changed"
    : > "$scratch/picked"
    simulate_picks "$(git -C "$wt" rev-parse "$base_sha^{tree}")" "$scratch/picks" "$scratch/picked" "$scratch/aside"
    cat -- "$scratch/picked" >> "$scratch/new-paths" && cat -- "$scratch/picked" >> "$scratch/rewritten" \
      || die 5 "cannot list the paths the rebase writes; nothing changed"
  fi
  while IFS= read -r -d '' path; do
    check_above "$path"
  done < "$scratch/new-paths"
  untracked_at "$scratch/new-paths"
  untracked_aside "$scratch/aside"
  check_rewritten "$scratch/rewritten"
  [ -z "$stopped" ] || die 3 "the rebase would write where git cannot restore what is there; nothing changed"
  # --merge and -c rebase.updateRefs=false: the user's settings choose neither the backend
  # nor which other branches move along. --reapply-cherry-picks: a commit is dropped only
  # when replaying it changes nothing, not because the base once held the same patch.
  GIT_EDITOR=true git -C "$wt" -c rebase.updateRefs=false rebase --merge --reapply-cherry-picks \
    --no-autostash --no-rerere-autoupdate --quiet "${onto[@]}" >&2 || rc=$?
  if rebase_in_progress "$wt"; then
    rebase_stopped "$base_sha"
  fi
  if [ "$rc" -ne 0 ]; then
    # Git can refuse before it begins, as a pre-rebase hook can make it. What such a hook
    # writes besides is its own, and git's status does not show all of it.
    st="$(git -C "$wt" status --porcelain --untracked-files=all)" || st=failed
    if [ "$(branch_of "$wt")" = "$task_branch" ] && [ -z "$st" ] &&
      [ "$(git -C "$wt" rev-parse --verify --quiet "refs/heads/$task_branch^{commit}")" = "$tip" ]; then
      die 3 "git refused the rebase (see above): the branch, its commit, and what git status shows are as before, though a hook that ran may have changed other files"
    fi
    die 5 "git rebase failed (see above); look at $wt"
  fi
  printf 'BASE_MOVED=yes\nBASE_SHA=%s\nOLD_TIP=%s\n' "$base_sha" "$tip"
  rebase_ended "$base_sha"
}

# Goes on with a rebase that stopped at a conflict, once its resolution is staged (4.7,
# step 5). It stages nothing itself: the replayed commit holds what was staged.
cmd_resolve_continue() {
  [ $# -eq 1 ] || usage
  local onto onto_given state record path line cmd commit rest rc=0 stopped="" seen="//" open=""
  check_id "the commit the rebase is onto" "$1"
  require_task_here rebasing
  state="$(git -C "$task_top" rev-parse --path-format=absolute --git-path rebase-merge)" \
    || die 5 "cannot read the task folder's git state; nothing changed"
  if [ ! -d "$state" ]; then
    if rebase_in_progress "$task_top"; then
      die 3 "the rebase in progress in $task_top is not of git's merge backend, which this script's rebase uses; nothing changed"
    fi
    die 3 "no rebase is in progress in $task_top"
  fi
  # Rule 1 while HEAD is detached: the rebase started from the task's branch, onto the
  # commit that the task recorded.
  names_branch "$state/head-name" "$task_branch" \
    || die 3 "the rebase in progress did not start from $task_branch; nothing changed"
  onto_given="$(git -C "$task_top" rev-parse --verify --quiet "$1^{commit}")" || die 3 "no such commit: $1"
  onto="$(cat -- "$state/onto" 2>/dev/null)" || onto=""
  [ "$onto" = "$onto_given" ] \
    || die 3 "the rebase in progress is onto ${onto:-a commit that cannot be read}, not onto $onto_given; nothing changed"
  if git -C "$task_top" symbolic-ref --quiet HEAD > /dev/null; then
    die 3 "HEAD is on a branch, which a rebase stopped at a conflict does not leave; nothing changed"
  fi
  no_operation "$task_top" rebase
  # The resolution is what was staged: no path left unmerged, and nothing unstaged.
  git -C "$task_top" ls-files -u -z > "$scratch/unmerged" || die 5 "cannot list the unmerged paths; nothing changed"
  while IFS= read -r -d '' record; do
    path="${record#*$tab}"
    case "$open" in
      *"//$path//"*) continue ;;
    esac
    open="$open$path//"
    printf 'UNMERGED=%s\n' "$(one_line "$path")"
  done < "$scratch/unmerged"
  [ "$open" = "" ] || die 3 "a path is still unmerged: resolve it and stage it; nothing changed"
  git -C "$task_top" status --porcelain=v1 -z --no-renames --untracked-files=all > "$scratch/status" \
    || die 5 "git status failed in $task_top; nothing changed"
  while IFS= read -r -d '' record; do
    path="${record:3}"
    if [ "${record:0:2}" = '??' ]; then
      printf 'UNTRACKED=%s\n' "$(one_line "$path")"
      stopped=yes
    elif [ "${record:1:1}" != ' ' ]; then
      printf 'UNSTAGED=%s\n' "$(one_line "$path")"
      stopped=yes
    fi
  done < "$scratch/status"
  [ -z "$stopped" ] \
    || die 3 "a change is not staged, or a file that git does not track is in the task folder: stage the resolution, or move away what is not part of it; nothing changed"
  # Rule 4 again, for the commits still to replay, against the folder as it is now.
  wt="$task_top"
  unchanged="the rebase stays stopped, with its resolution"
  core_symlinks="$(git -C "$wt" config --type=bool --get core.symlinks || true)"
  core_filemode="$(git -C "$wt" config --type=bool --get core.filemode || true)"
  set_magic
  find_mounts "$wt" "$scratch/mounts"
  : > "$scratch/absent"
  : > "$scratch/written"
  : > "$scratch/picks"
  [ -f "$state/git-rebase-todo" ] || die 5 "cannot read the rest of the rebase; it stays stopped, with its resolution"
  while IFS= read -r line || [ -n "$line" ]; do
    cmd="" commit=""
    read -r cmd commit rest <<< "$line" || true
    case "$cmd" in
      '' | '#'* | noop) continue ;;
      pick | p) ;;
      *) die 3 "the rest of the rebase holds a step other than a pick ($cmd), which this command does not go on with; the rebase stays stopped, with its resolution" ;;
    esac
    commit="$(git -C "$wt" rev-parse --verify --quiet "$commit^{commit}")" \
      || die 5 "cannot read a commit still to replay; the rebase stays stopped, with its resolution"
    add_paths "$scratch/written" "$commit^" "$commit"
    printf '%s\n' "$commit" >> "$scratch/picks"
  done < "$state/git-rebase-todo"
  # And what those picks write onto the staged resolution, which follows the base's
  # renames. The index has no unmerged path here, so it makes a tree.
  require_merge_tree
  : > "$scratch/aside"
  simulate_picks "$(git -C "$wt" write-tree)" "$scratch/picks" "$scratch/written" "$scratch/aside"
  while IFS= read -r -d '' path; do
    check_above "$path"
  done < "$scratch/written"
  untracked_at "$scratch/written"
  untracked_aside "$scratch/aside"
  check_rewritten "$scratch/written"
  [ -z "$stopped" ] \
    || die 3 "the rest of the rebase would write where git cannot restore what is there; it does not go on, and the resolution stays as it is"
  GIT_EDITOR=true git -C "$wt" -c rebase.updateRefs=false rebase --continue >&2 || rc=$?
  if rebase_in_progress "$wt"; then
    rebase_stopped "$onto"
  fi
  [ "$rc" -eq 0 ] || die 5 "git rebase --continue failed (see above); look at $wt"
  printf 'ONTO=%s\n' "$onto"
  rebase_ended "$onto"
}

# --- merge (4.7, steps 6 and 7) ----------------------------------------------------------
# The helpers below work on the main folder, $top, and on the paths that differ between
# the accepted base and the task's commit: $scratch/differs, as git diff-tree -z --raw
# prints them, and $scratch/change-specs, each path with $magic. Step 6a writes to
# $scratch/kinds a line for each path: what was there, as found_at says for a path the
# merge adds, and none or compared for the others.

# journal <line>: records a step of the merge, before it runs, beside the lock's holder.
journal() {
  printf '%s\n' "$1" >> "$lock_held/journal" || die 5 "cannot write the journal of the merge; $unchanged"
}

# index_is <file>: true when the main folder's index lists, as git ls-files --stage -z
# prints it, what <file> holds. The listing goes to $scratch/index-now.
index_is() {
  git -C "$top" ls-files -s -z > "$scratch/index-now" || die 5 "cannot list the main folder's index; $unchanged"
  same_bytes "$1" "$scratch/index-now"
}

# expect_index: writes to $scratch/index-expected the index that step 6b makes: the
# entries step 6a recorded, with the task's entry at each path the merge changes.
expect_index() {
  local meta path old_mode new_mode old_blob new_blob status zero
  zero="${accepted_sha//[0123456789abcdef]/0}"
  : > "$scratch/apply"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    if [ "$new_mode" = 000000 ]; then
      # Mode 0 removes the entry.
      printf '0 %s\t%s\0' "$zero" "$path" >> "$scratch/apply"
    else
      printf '%s %s\t%s\0' "$new_mode" "$new_blob" "$path" >> "$scratch/apply"
    fi
  done < "$scratch/differs"
  { GIT_INDEX_FILE="$scratch/expected-index" git -C "$top" update-index -z --index-info < "$merge_dir/index-6a" &&
    GIT_INDEX_FILE="$scratch/expected-index" git -C "$top" update-index -z --index-info < "$scratch/apply" &&
    GIT_INDEX_FILE="$scratch/expected-index" git -C "$top" ls-files -s -z > "$scratch/index-expected"; } \
    || die 5 "cannot work out the index that the merge makes; $unchanged"
}

# found_at <path>: sets $found_kind to what is at a path the merge adds: none; folder,
# where the task makes a file of a folder; or "file" or "link" with the hash of the bytes
# or of the link's text, where the file system ignores case and the task renames a path
# by case alone, so that the path already names what it renames; or other.
found_at() {
  local file="$top/$1" text hash
  if [ -L "$file" ]; then
    text="$(readlink -n "$file" && printf x)" || die 5 "cannot read the link $(one_line "$1"); $unchanged"
    hash="$(printf '%s' "${text%x}" | git hash-object --stdin)" || die 5 "cannot hash the link $(one_line "$1"); $unchanged"
    found_kind="link $hash"
  elif [ -d "$file" ]; then
    found_kind=folder
  elif [ -f "$file" ]; then
    hash="$(git -C "$top" hash-object --no-filters -- "$1")" || die 5 "cannot hash $(one_line "$1"); $unchanged"
    found_kind="file $hash"
  elif [ -e "$file" ]; then
    found_kind=other
  else
    found_kind=none
  fi
}

# merge_as_before: true when the index and each path the merge changes are as step 6a
# found them. It prints NOT_AS_BEFORE for each path that is not, and INDEX_CHANGED.
merge_as_before() {
  local meta path old_mode new_mode old_blob new_blob status kind same=yes
  if ! index_is "$merge_dir/index-6a"; then
    printf 'INDEX_CHANGED=yes\n'
    same=no
  fi
  while IFS= read -r -d '' path; do
    if [ -e "$top/$path" ] || [ -L "$top/$path" ]; then
      stop_at NOT_AS_BEFORE "$path"
      same=no
    fi
  done < "$scratch/absent"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    IFS= read -r kind <&3 || die 5 "cannot read what step 6a found; $unchanged"
    if [ "$old_mode" = 000000 ]; then
      found_at "$path"
      [ "$found_kind" = "$kind" ]
    elif [ "$kind" = none ]; then
      [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ]
    else
      is_git_output "$old_mode" "$old_blob" "$path"
    fi || {
      stop_at NOT_AS_BEFORE "$path"
      same=no
    }
  done < "$scratch/differs" 3< "$scratch/kinds"
  [ "$same" = yes ]
}

# merge_as_task: true when each path the merge changes is as the task's commit has it: a
# file of the task's version, by type, mode, and bytes, and no file where the task
# deletes one. It prints NOT_UPDATED or NOT_DELETED for each path that is not.
merge_as_task() {
  local meta path old_mode new_mode old_blob new_blob status same=yes
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    if [ "$new_mode" != 000000 ]; then
      if ! is_git_output "$new_mode" "$new_blob" "$path"; then
        stop_at NOT_UPDATED "$path"
        same=no
      fi
    elif ! deleted_ok "$path"; then
      stop_at NOT_DELETED "$path"
      same=no
    fi
  done < "$scratch/differs"
  [ "$same" = yes ]
}

# deleted_ok <path>: true when a path the task deletes holds no file of its own in the main
# folder, whose index holds the task's entries.
deleted_ok() {
  local tracked
  { [ -e "$top/$1" ] || [ -L "$top/$1" ]; } || return 0
  # Behind a link of the task's that took a folder's place, the path is not the file
  # that was deleted: git writes such a link only once the folder is gone.
  up "$1"
  while [ "$parent" != . ]; do
    if [ -L "$top/$parent" ] && is_entry "$parent"; then return 0; fi
    up "$parent"
  done
  # A folder with files the task tracks below it, where a file became a folder, or,
  # where the file system ignores case, the file under the name the task gives it.
  tracked="$(git -C "$top" ls-files -- "$magic$1")" || die 5 "cannot list the main folder's index; $unchanged"
  [ -n "$tracked" ]
}

# change_in <commit>: true when <commit> holds the task's version of each path the merge
# changes, as a commit made in the main folder after step 6b does.
change_in() {
  [ -s "$scratch/change-specs" ] || return 0
  xargs -0 git -c core.longpaths=true -C "$top" diff-tree -r -z --name-only --no-renames "$tip" "$1" -- \
    < "$scratch/change-specs" > "$scratch/still" || return 1
  [ ! -s "$scratch/still" ]
}

# --- putting the main folder back (4.7, step 6; D16) ------------------------------------
# Step 6a records in the lock's folder: differs, the paths the merge changes; kinds, what
# it found at each, a line each (for a path of the accepted base "compared file <hash>" or
# "compared link <hash>", else what found_at says, or none for a file a sparse checkout
# left out); absent, the folders that were not there; index-6a; and copies/<n>, the bytes
# of the n-th path, or a link's text.

# keep_record: writes that record, with a copy of each path that the accepted base has,
# whose hash is checked against the file's.
keep_record() {
  local meta path kind n=0 text hash
  { mkdir -- "$merge_dir/copies" && cp -- "$scratch/differs" "$merge_dir/differs" &&
    cp -- "$scratch/kinds" "$merge_dir/kinds" && cp -- "$scratch/absent" "$merge_dir/absent"; } \
    || die 5 "cannot keep the record of the main folder in the lock's folder; nothing changed"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; nothing changed"
    IFS= read -r kind <&3 || die 5 "cannot read what step 6a found; nothing changed"
    n=$((n + 1))
    case "$kind" in
      "compared link "*)
        text="$(readlink -n "$top/$path" && printf x)" || die 5 "cannot read the link $(one_line "$path"); nothing changed"
        printf '%s' "${text%x}" > "$merge_dir/copies/$n" || die 5 "cannot keep a copy of $(one_line "$path"); nothing changed"
        ;;
      "compared file "*)
        cp -- "$top/$path" "$merge_dir/copies/$n" || die 5 "cannot keep a copy of $(one_line "$path"); nothing changed"
        ;;
      *) continue ;;
    esac
    hash="$(git -C "$top" hash-object --no-filters --stdin < "$merge_dir/copies/$n")" \
      || die 5 "cannot hash the copy of $(one_line "$path"); nothing changed"
    [ "$hash" = "${kind##* }" ] || die 5 "the copy of $(one_line "$path") is not the file step 6a found, which changed meanwhile; nothing changed"
  done < "$scratch/differs" 3< "$scratch/kinds"
  attributes_env "$merge_dir/attrs-6a"
}

# mode_is <mode> <path>: true when the executable bit of the file is as <mode> has it,
# where git records that bit here.
mode_is() {
  [ "$core_filemode" != false ] || return 0
  case "$1" in
    100755) [ -x "$top/$2" ] ;;
    100644) [ ! -x "$top/$2" ] ;;
    *) return 0 ;;
  esac
}

# as_found <path> <old mode> <kind>: true when the path is what step 6a found there.
as_found() {
  case "$3" in
    none) [ ! -e "$top/$1" ] && [ ! -L "$top/$1" ] ;;
    "compared "*) found_at "$1" && [ "compared $found_kind" = "$3" ] && mode_is "$2" "$1" ;;
    *) found_at "$1" && [ "$found_kind" = "$3" ] ;;
  esac
}

# state_of <file>: sets $state to none, other, "file" with the hash of the bytes, or
# "link" with the hash of the link's text and that of the bytes it leads to, or none.
state_of() {
  local text
  if [ -L "$1" ]; then
    text="$(readlink -n "$1" && printf x)" || die 5 "cannot read the link $(one_line "$1"); $unchanged"
    state="$(printf '%s' "${text%x}" | git hash-object --stdin)" || die 5 "cannot hash the link $(one_line "$1"); $unchanged"
    # Git reads such a file through its link.
    if [ -f "$1" ]; then
      state="link $state $(git -C "$top" hash-object --no-filters -- "$1")" || die 5 "cannot hash what the link $(one_line "$1") leads to; $unchanged"
    else
      state="link $state none"
    fi
  elif [ -f "$1" ]; then
    state="$(git -C "$top" hash-object --no-filters -- "$1")" || die 5 "cannot hash $(one_line "$1"); $unchanged"
    state="file $state"
  elif [ -e "$1" ]; then
    state=other
  else
    state=none
  fi
}

# system_attributes <file>: appends what the system's attributes file sets for each path
# the merge changes, as git reads it in an empty repository of this run's own: git var
# finds that file only from git 2.42 on.
system_attributes() {
  local probe="$scratch/attributes-probe" icase=false
  [ "$magic" = ":(top,literal)" ] || icase=true
  (
    unset $(git rev-parse --local-env-vars)
    { [ -d "$probe/.git" ] || git init -q --template= "$probe" > /dev/null; } &&
      git -C "$probe" -c core.attributesFile="$scratch/attributes-none" -c core.ignorecase="$icase" \
        check-attr --stdin -z -a < "$scratch/attr-paths"
  ) >> "$1" || die 5 "cannot read what the system's attributes file sets; $unchanged"
}

# attributes_env <file>: writes what decides how git writes out the paths the merge
# changes, apart from the .gitattributes files it changes: the .gitattributes of each
# folder above such a path, ignored or not, info/attributes, and the global attributes
# file, each by its bytes, what the system's attributes file sets for each path, and the
# settings of line endings, filters, and attributes.
attributes_env() {
  local meta path p skip state where rest file seen="//"
  : > "$scratch/touched-attrs"
  : > "$scratch/attr-paths"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    printf '%s\0' "$path" >> "$scratch/attr-paths"
    ! is_attributes "$path" || printf '%s\0' "$path" >> "$scratch/touched-attrs"
  done < "$scratch/differs"
  : > "$1" || die 5 "cannot write in the temporary folder; $unchanged"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    rest="$path"
    while :; do
      case "$rest" in
        */*) rest="${rest%/*}"; file="$rest/.gitattributes" ;;
        *) rest=""; file=.gitattributes ;;
      esac
      case "$seen" in
        *"//$file//"*) ;;
        *)
          seen="$seen$file//"
          skip=no
          while IFS= read -r -d '' p; do [ "$p" != "$file" ] || skip=yes; done < "$scratch/touched-attrs"
          if [ "$skip" = no ]; then
            state_of "$top/$file"
            printf 'attributes %s\0%s\0' "$state" "$file" >> "$1"
          fi
          ;;
      esac
      [ -n "$rest" ] || break
    done
  done < "$scratch/differs"
  where="$(git -C "$top" rev-parse --path-format=absolute --git-path info/attributes)" \
    || die 5 "cannot find the main folder's info/attributes; $unchanged"
  state_of "$where"
  printf 'info %s\0' "$state" >> "$1"
  where="$(git -C "$top" config --path --get core.attributesFile)" || where="${XDG_CONFIG_HOME:-$HOME/.config}/git/attributes"
  state_of "$where"
  printf 'global %s\0' "$state" >> "$1"
  printf 'system\0' >> "$1"
  system_attributes "$1"
  git -C "$top" config -z --get-regexp '^(core\.(autocrlf|eol|attributesfile|checkroundtripencoding)|filter\..*|attr\..*)$' >> "$1" || true
}

# attributes_told: sets $attrs_told to yes when each .gitattributes file the change
# touches is on disk as the task's commit has it. Step 6b writes with the task's
# attributes, and the look at a file reads the ones on disk (observed with git 2.56).
attributes_told() {
  local meta path old_mode new_mode old_blob new_blob status
  attrs_told=yes
  # The rest of what decides how git writes files out is as step 6a recorded it.
  attributes_env "$scratch/attrs-now"
  cmp -s -- "$merge_dir/attrs-6a" "$scratch/attrs-now" || attrs_told=no
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    is_attributes "$path" || continue
    if [ "$new_mode" = 000000 ]; then
      { [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ]; } || attrs_told=no
    else
      is_git_output "$new_mode" "$new_blob" "$path" || attrs_told=no
    fi
  done < "$scratch/differs"
}
# is_attributes <path>: true for a .gitattributes file, in any case of its letters, where
# a file system that ignores case would read it.
is_attributes() {
  case "/$1" in
    */.[gG][iI][tT][aA][tT][tT][rR][iI][bB][uU][tT][eE][sS]) return 0 ;;
  esac
  return 1
}

# is_task <new mode> <new blob> <path>: true when the path holds what step 6b writes for
# the task's version, as far as the attributes on disk let that be told; a link has none.
is_task() {
  [ "$1" != 000000 ] || return 1
  [ "$attrs_told" = yes ] || [ "$1" = 120000 ] || return 1
  is_git_output "$1" "$2" "$3"
}

# safe_parents <path>: true when each folder above it that is there is a folder of the
# main folder's own: no link, junction, mount point, or other repository, which a write
# would go through, and no name with a line break, which the list of mount points cannot
# hold.
safe_parents() {
  local folder="$1" there
  while :; do
    case "$folder" in
      */*) folder="${folder%/*}" ;;
      *) return 0 ;;
    esac
    case "$folder" in
      *"$nl"*) return 1 ;;
    esac
    there="$top/$folder"
    [ ! -L "$there" ] || return 1
    [ -e "$there" ] || continue
    [ -d "$there" ] || return 1
    { [ ! -e "$there/.git" ] && [ ! -L "$there/.git" ]; } || return 1
    if [ -s "$scratch/mounts" ] && grep -qxF -- "$(physical "$there")" "$scratch/mounts"; then return 1; fi
  done
}

# entry_at <index file or empty> <path>: sets $entry to the entries of the path itself in
# that index, or in the main folder's, as "<mode> <blob> <stage>;" each.
entry_at() {
  local record
  entry=""
  if [ -n "$1" ]; then
    GIT_INDEX_FILE="$1" git -C "$top" ls-files -s -z -- "$magic$2" > "$scratch/entries"
  else
    git -C "$top" ls-files -s -z -- "$magic$2" > "$scratch/entries"
  fi || die 5 "cannot list the main folder's index; $unchanged"
  while IFS= read -r -d '' record; do
    [ "${record#*$tab}" != "$2" ] || entry="$entry${record%%$tab*};"
  done < "$scratch/entries"
}

# entries_as <task|6a> [<key>]: true when the index entry of each path the merge changes
# is the task's, or the one step 6a recorded. With a key, each other path is printed.
entries_as() {
  local meta path old_mode new_mode old_blob new_blob status want same=yes
  if [ "$1" = 6a ]; then
    rm -f -- "$scratch/index-6a"
    GIT_INDEX_FILE="$scratch/index-6a" git -C "$top" update-index -z --index-info < "$merge_dir/index-6a" \
      || die 5 "cannot read the record of the main folder's index; $unchanged"
  fi
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    if [ "$1" = 6a ]; then
      entry_at "$scratch/index-6a" "$path"
      want="$entry"
    elif [ "$new_mode" = 000000 ]; then
      want=""
    else
      want="$new_mode $new_blob 0;"
    fi
    entry_at "" "$path"
    if [ "$entry" != "$want" ]; then
      same=no
      [ -z "${2:-}" ] || stop_at "$2" "$path"
    fi
  done < "$scratch/differs"
  [ "$same" = yes ]
}

# write_back <n> <path> <old mode> <kind>: writes the path back from step 6a's copy, once
# the copy's hash is checked, in place of the task's version or of an empty folder; true
# when the path is then as step 6a found it. A link is written by git, as a checkout does.
write_back() {
  local copy="$merge_dir/copies/$1" file="$top/$2" hash
  safe_parents "$2" || return 1
  hash="$(git -C "$top" hash-object --no-filters --stdin < "$copy")" || return 1
  [ "$hash" = "${4##* }" ] || return 1
  if [ -d "$file" ] && [ ! -L "$file" ]; then
    rmdir -- "$file" 2>/dev/null || return 1
  elif [ -e "$file" ] || [ -L "$file" ]; then
    rm -f -- "$file" || return 1
  fi
  case "$2" in
    */*) mkdir -p -- "$top/${2%/*}" || return 1 ;;
  esac
  case "$4" in
    "compared link "*)
      rm -f -- "$scratch/link-index"
      { GIT_INDEX_FILE="$scratch/link-index" git -C "$top" update-index --add --cacheinfo "120000,$hash,$2" &&
        GIT_INDEX_FILE="$scratch/link-index" git -C "$top" checkout-index -f -- "$2"; } || return 1
      ;;
    *)
      cp -- "$copy" "$file" || return 1
      if [ "$core_filemode" != false ]; then
        if [ "$3" = 100755 ]; then chmod +x "$file"; else chmod -x "$file"; fi || return 1
      fi
      ;;
  esac
  as_found "$2" "$3" "$4"
}

# alias_is_task <path>: where the file system ignores case, true when the file at a path
# the task deletes is the task's version of a path it adds under other capitals: a
# rename by case alone, whose two names are one file.
alias_is_task() {
  local meta other old_mode new_mode old_blob new_blob status lower
  [ "$magic" = ":(top,literal,icase)" ] || return 1
  lower="$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' other || return 1
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    { [ "$new_mode" != 000000 ] && [ "$other" != "$1" ]; } || continue
    [ "$(printf '%s' "$other" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$lower" ] || continue
    if is_task "$new_mode" "$new_blob" "$1"; then return 0; fi
  done < "$scratch/differs"
  return 1
}

# in_the_way <path>: true when the main folder's index holds an entry that git would drop
# to add the path, a file in place of a folder above it or one below it, and put_back
# does not remove that entry itself.
in_the_way() {
  local folder="$1" name
  while :; do
    case "$folder" in
      */*) folder="${folder%/*}" ;;
      *) break ;;
    esac
    entry_at "" "$folder"
    if [ -n "$entry" ] && ! listed "$folder" "$scratch/removed"; then return 0; fi
  done
  git -C "$top" ls-files -z -- ":(top,literal)$1" > "$scratch/below" || die 5 "cannot list the main folder's index; $unchanged"
  while IFS= read -r -d '' name; do
    case "$name" in
      "$1"/*) listed "$name" "$scratch/removed" || return 0 ;;
    esac
  done < "$scratch/below"
  return 1
}

# below_removed <path>: true when a folder above the path is a link of the task's that
# put_back's plan removes. Git lists a path before the paths below it.
below_removed() {
  local folder="$1"
  [ -s "$scratch/removed-links" ] || return 1
  while :; do
    case "$folder" in
      */*) folder="${folder%/*}" ;;
      *) return 1 ;;
    esac
    ! listed "$folder" "$scratch/removed-links" || return 0
  done
}

# listed <path> <file>: true when the file's list of paths, each ended by NUL, holds it.
listed() {
  local p
  while IFS= read -r -d '' p; do [ "$p" != "$1" ] || return 0; done < "$2"
  return 1
}

# put_back: puts each path the merge changes back as step 6a found it, where what is
# there is the task's version or nothing, and their index entries where they are the
# task's (D16). Every path is judged before any is written, and a .gitattributes file is
# written last, so that what decides how files are judged changes last. True when the
# paths and entries are as step 6a recorded; otherwise each one left is named.
put_back() {
  local meta path old_mode new_mode old_blob new_blob status kind act n pass gone zero was record left=""
  attributes_told
  : > "$scratch/plan"
  : > "$scratch/removed-links"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    IFS= read -r kind <&3 || die 5 "cannot read what step 6a found; $unchanged"
    if [ "${kind%% *}" = compared ] && below_removed "$path"; then
      # Under a link of the task's, which goes first: what is there is not the path's.
      act=write
    elif as_found "$path" "$old_mode" "$kind"; then
      act=stay
    elif [ "${kind%% *}" != compared ]; then
      # Nothing of the accepted base was there, so a file of the task's version goes.
      if is_task "$new_mode" "$new_blob" "$path"; then
        act=remove
        [ ! -L "$top/$path" ] || printf '%s\0' "$path" >> "$scratch/removed-links"
      else
        act=leave
      fi
    elif [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ]; then
      act=write
    elif [ "$new_mode" = 000000 ] && [ -d "$top/$path" ] && [ ! -L "$top/$path" ]; then
      # A folder the task made of a file: written back once it is empty.
      act=write
    elif is_task "$new_mode" "$new_blob" "$path"; then
      act=write
    elif [ "$new_mode" = 000000 ] && alias_is_task "$path"; then
      act=write
    else
      act=leave
    fi
    printf '%s\n' "$act" >> "$scratch/plan"
  done < "$scratch/differs" 3< "$merge_dir/kinds"
  # The task's files first, then the folders step 6b made, so that what is written back
  # finds room where the task made a folder of a file, or a file of a folder.
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    IFS= read -r act <&4 || die 5 "cannot read the plan of the way back; $unchanged"
    if [ "$act" = remove ] && safe_parents "$path"; then rm -f -- "$top/$path" || true; fi
  done < "$scratch/differs" 4< "$scratch/plan"
  gone=yes
  while [ "$gone" = yes ]; do
    gone=no
    while IFS= read -r -d '' path; do
      if [ -d "$top/$path" ] && [ ! -L "$top/$path" ] && safe_parents "$path" && rmdir -- "$top/$path" 2>/dev/null; then gone=yes; fi
    done < "$merge_dir/absent"
  done
  for pass in files attributes; do
    n=0
    while IFS= read -r -d '' meta; do
      IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
      read -r old_mode new_mode old_blob new_blob status <<< "$meta"
      old_mode="${old_mode#:}"
      IFS= read -r kind <&3 || die 5 "cannot read what step 6a found; $unchanged"
      IFS= read -r act <&4 || die 5 "cannot read the plan of the way back; $unchanged"
      n=$((n + 1))
      [ "$act" = write ] || continue
      if is_attributes "$path"; then [ "$pass" = attributes ] || continue; else [ "$pass" = files ] || continue; fi
      write_back "$n" "$path" "$old_mode" "$kind" || true
    done < "$scratch/differs" 3< "$merge_dir/kinds" 4< "$scratch/plan"
  done
  # Each entry on its own: the task's becomes step 6a's; any other stays.
  entries_as 6a || true
  zero="${accepted_sha//[0123456789abcdef]/0}"
  : > "$scratch/apply"
  : > "$scratch/restore"
  : > "$scratch/removed"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    entry_at "$scratch/index-6a" "$path"
    was="$entry"
    entry_at "" "$path"
    [ "$entry" != "$was" ] || continue
    if [ "$new_mode" = 000000 ]; then [ -z "$entry" ] || continue; else [ "$entry" = "$new_mode $new_blob 0;" ] || continue; fi
    if [ -n "$was" ]; then
      printf '%s\t%s\0' "${was%;}" "$path" >> "$scratch/restore"
    else
      printf '0 %s\t%s\0' "$zero" "$path" >> "$scratch/apply"
      printf '%s\0' "$path" >> "$scratch/removed"
    fi
  done < "$scratch/differs"
  # Git drops an entry that is in the way of one it adds: a file in place of a folder
  # above it, or a file below it. Such an entry that stays is kept, and named below.
  while IFS= read -r -d '' record; do
    in_the_way "${record#*$tab}" || printf '%s\0' "$record" >> "$scratch/apply"
  done < "$scratch/restore"
  if [ -s "$scratch/apply" ] && ! git -C "$top" update-index -z --index-info < "$scratch/apply"; then
    index_locked
    die 5 "cannot put the main folder's index entries back; $unchanged"
  fi
  # What is not as step 6a recorded is named, with the lock kept.
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    IFS= read -r kind <&3 || die 5 "cannot read what step 6a found; $unchanged"
    if ! as_found "$path" "${old_mode#:}" "$kind"; then
      stop_at LEFT_PATH "$path"
      left=yes
    fi
  done < "$scratch/differs" 3< "$merge_dir/kinds"
  while IFS= read -r -d '' path; do
    if [ -e "$top/$path" ] || [ -L "$top/$path" ]; then
      stop_at LEFT_PATH "$path"
      left=yes
    fi
  done < "$merge_dir/absent"
  entries_as 6a LEFT_ENTRY || left=yes
  [ -z "$left" ]
}

# put_back_and_end <what happened>: puts the main folder back, and ends the run: exit 3
# with the lock gone when everything is back, exit 5 with the lock kept otherwise.
put_back_and_end() {
  if put_back; then
    merge_open=""
    printf 'PUT_BACK=yes\n'
    die 3 "$1: the merge put the files and the index entries it changed back as step 6a found them. Nothing merged"
  fi
  die 5 "$1: the merge put back what it could tell it wrote, and left each path and entry named above as it is, with the lock. Make each as the accepted base $accepted_sha has it, keeping elsewhere what you want, then run in $top: worktree.sh merge-resume"
}

# index_locked: when git's index.lock is in the main folder's git folder, names it and the
# command to remove it, and ends the run with the merge lock kept. It is never removed
# here: a git process of the user's may still hold it.
index_locked() {
  [ -e "$index_lock" ] || return 0
  printf 'INDEX_LOCK=%s\n' "$index_lock"
  die 5 "git cannot write the main folder's index while $index_lock is there: another git process may run there, or one that was cut short left it. The merge lock stays. Once no git process runs in $top, remove it with: rm -- $(quoted "$index_lock"); then run there: worktree.sh merge-resume"
}

# as_6b_left: the two checks before the way back, and before a restart finishes a merge
# (4.7, step 6): each path the merge changes is as step 6b left it, with its index entry,
# and no file that git does not track is at or below a path the way back writes. A path
# the task deletes that is still as step 6a found it, as a file git could not delete,
# passes both. True when nothing failed; what failed is named.
as_6b_left() {
  local meta path old_mode new_mode old_blob new_blob status kind
  stopped="" seen="//"
  : > "$scratch/back"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    IFS= read -r kind <&3 || die 5 "cannot read what step 6a found; $unchanged"
    check_above "$path"
    if [ "$new_mode" != 000000 ]; then
      is_git_output "$new_mode" "$new_blob" "$path" || stop_at NOT_UPDATED "$path"
    elif ! as_found "$path" "$old_mode" "$kind"; then
      deleted_ok "$path" || stop_at NOT_DELETED "$path"
      printf '%s\0' "$path" >> "$scratch/back"
    fi
  done < "$scratch/differs" 3< "$merge_dir/kinds"
  untracked_at "$scratch/back"
  entries_as task ENTRY_CHANGED || true
  [ -z "$stopped" ]
}

# way_back <what happened>: after the update went through and the base cannot move, puts
# the main folder back: the two checks, then git read-tree from the task's commit to the
# accepted base, then the look of put_back, also when git reports it done. It never moves
# the base.
way_back() {
  # The look at the files reads the attributes on disk, and git would write over bytes
  # that they map to the index's version.
  attributes_told
  if [ "$attrs_told" != yes ]; then
    printf 'ATTRIBUTES_CHANGED=yes\n'
    die 5 "$1, and what decides how git writes files out is not as the update had it: a .gitattributes file, info/attributes, the global attributes file, or a setting of line endings or filters changed since. Nothing is put back, and the lock stays. Make it as it was, then run in $top: worktree.sh merge-resume"
  fi
  as_6b_left || die 5 "$1, and the paths named above are not as the update left them: nothing is put back, and the lock stays. Once they are, run in $top: worktree.sh merge-resume"
  journal "step: back"
  git -C "$top" read-tree -m -u "$tip" "$accepted_sha" 2> "$scratch/update-said" || true
  [ ! -s "$scratch/update-said" ] || cat -- "$scratch/update-said" >&2
  put_back_and_end "$1"
}

# base_elsewhere <tip of the base>: the base left the accepted base during the merge, and
# the merge never moves it from another value. A tip that holds the task's change leaves
# the files as they are and lets go of the lock; any other gets the way back.
base_elsewhere() {
  printf 'BASE_SHA=%s\n' "$1"
  if [ -n "$1" ] && change_in "$1"; then
    merge_open=""
    printf 'CHANGE_IN_BASE=yes\n'
    die 3 "the base $base moved to $1 during the merge, and that commit holds the task's change, as after a commit made in the main folder: the files stay as they are. Rebase the task onto the base, which finds its change there"
  fi
  printf 'CHANGE_IN_BASE=no\n'
  way_back "the base $base moved to ${1:-no commit} during the merge"
}

# move_base <whole|entries>: moves the base from the accepted base to the task's commit,
# then checks the result (4.7, steps 6c and 6d): the whole index as the merge makes it,
# or, for a restart, the entries of the paths the merge changes, since the user may have
# staged other files meanwhile.
move_base() {
  local now rc=0 record
  git -C "$top" update-ref --no-deref -m "worktree.sh: merge $task_branch" "refs/heads/$base" "$tip" "$accepted_sha" >&2 || rc=$?
  if [ "$rc" -ne 0 ]; then
    now="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$base^{commit}")" || now=""
    if [ "$now" = "$accepted_sha" ]; then
      printf 'BASE_SHA=%s\n' "$now"
      die 5 "git did not move the base $base (see above), which is still at the accepted base: the main folder holds the task's change, and the lock stays. Once what kept git from it is gone, run in $top: worktree.sh merge-resume finish, or merge-resume back to put the files back"
    fi
    base_elsewhere "$now"
  fi
  journal "step: 6d"
  now="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$base^{commit}")" || now=""
  [ "$now" = "$tip" ] || die 5 "after the move, the base $base is at ${now:-no commit}, not at the task's commit $tip"
  [ "$(branch_of "$top")" = "$base" ] || die 5 "after the move, the main folder is not on the base $base"
  if [ "$1" = whole ]; then
    if ! index_is "$scratch/index-expected"; then
      cp -- "$scratch/index-now" "$merge_dir/index-found" 2>/dev/null || true
      printf 'INDEX_DIFFERS=yes\n'
      die 5 "after the move, the main folder's index is not the one the merge makes"
    fi
  elif ! entries_as task; then
    printf 'INDEX_DIFFERS=yes\n'
    die 5 "after the move, the main folder's index does not hold the task's entries"
  fi
  merge_open=""
  printf 'MERGED=%s\nBASE=%s\nFROM=%s\nHEAD_SHA=%s\n' "$task_branch" "$base" "$accepted_sha" "$tip"
  # The user's own changes to other files, which the merge kept.
  if git -C "$top" status --porcelain=v1 -z --no-renames --untracked-files=no > "$scratch/status" 2>/dev/null; then
    while IFS= read -r -d '' record; do
      printf 'KEPT=%s\n' "$(one_line "${record:3}")"
    done < "$scratch/status"
  fi
}

# Merges a task into its base (4.7, steps 6 and 7): brings the main folder's index and
# files from the accepted base to the task's commit, checks them, and only then moves the
# base, from the accepted base alone. The list of copied files is the one copy-local
# wrote. An update that fails after it wrote, and a base that moves meanwhile, get the
# files put back; any other stop after the update began keeps the lock for merge-resume.
cmd_merge() {
  [ $# -eq 5 ] || usage
  local task_arg="$1" base="$2" expected="$3" accepted="$4" copied="$5" wait="${WORKTREE_LOCK_WAIT:-180}"
  local lock base_sha meta path old_mode new_mode old_blob new_blob status commit record now index_lock
  local added=0 stopped="" seen="//" found="" staged_set="//" tries=0 rc
  case "$base" in
    '' | -*) die 2 "the base must be the name of a branch: '$base'" ;;
  esac
  check_id "the task's commit" "$expected"
  check_id "the accepted base" "$accepted"
  [ -f "$copied" ] || die 2 "the list of copied files is not a file: $copied"
  case "$wait" in
    '' | *[!0123456789]*) die 2 "WORKTREE_LOCK_WAIT must be a number of seconds: '$wait'" ;;
  esac
  require_main
  require_task_folder "$task_arg"
  [ "$base" != "$task_branch" ] || die 3 "the base cannot be the task's own branch"
  new_scratch
  no_operation "$task_top"
  # The task folder holds its commit and nothing else: each change, and each file that git
  # neither tracks nor ignores, is named.
  git -C "$task_top" status --porcelain=v1 -z --no-renames --untracked-files=all > "$scratch/status" \
    || die 5 "git status failed in $task_top; nothing changed"
  while IFS= read -r -d '' record; do
    if [ "${record:0:2}" = '??' ]; then
      stop_at UNTRACKED "${record:3}"
    else
      stop_at UNCOMMITTED "${record:3}"
    fi
  done < "$scratch/status"
  [ -z "$stopped" ] \
    || die 3 "the task folder has uncommitted changes or files that git does not track, named above; nothing changed"
  require_tip "$expected"
  require_accepted "$accepted"
  [ "$tip" != "$accepted_sha" ] || die 3 "the task's commit is the accepted base: there is nothing to merge; nothing changed"
  wt="$top"
  set_magic
  git -C "$top" diff-tree -r -z --no-renames --raw "$accepted_sha" "$tip" > "$scratch/differs" \
    || die 5 "cannot compare the task's commit with the accepted base; nothing changed"
  : > "$scratch/change-specs"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; nothing changed"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    # A submodule's checkout is a repository of its own, which no check here covers.
    if [ "$old_mode" = 160000 ] || [ "$new_mode" = 160000 ]; then stop_at SUBMODULE "$path"; fi
    printf '%s%s\0' "$magic" "$path" >> "$scratch/change-specs"
  done < "$scratch/differs"
  [ -z "$stopped" ] || die 3 "the change touches a submodule entry, which this command does not merge; nothing changed"
  # Rule 8: no commit of the task adds, changes, or deletes a copied local file, also when
  # a later commit deletes it again.
  while IFS= read -r path || [ -n "$path" ]; do
    [ -n "$path" ] || continue
    git -C "$top" rev-list --full-history "$accepted_sha..$tip" -- "$magic$path" > "$scratch/commits" \
      || die 5 "cannot list the task's commits; nothing changed"
    while IFS= read -r commit; do
      printf 'COPIED_IN_COMMIT=%s %s\n' "$commit" "$(one_line "$path")"
      found=yes
    done < "$scratch/commits"
  done < "$copied"
  [ -z "$found" ] \
    || die 3 "a commit of the task adds, changes, or deletes a local file that was copied into the task folder; nothing changed"

  # Step 7: one merge at a time, and no switch meanwhile. The journal starts with the merge.
  lock="$(common_dir "$top")/codex-review-loop-merge-lock"
  take_lock "$lock" "$task_branch" merge "$wait"
  merge_dir="$lock"
  printf 'branch: %s\nbase: %s\naccepted: %s\ncommit: %s\n' "$task_branch" "$base" "$accepted_sha" "$tip" \
    > "$lock/journal" || die 5 "cannot write the journal of the merge; nothing changed"
  journal "step: 6a"
  # Rule 3, under the lock: the base must still be the accepted base.
  base_sha="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$base^{commit}")" \
    || die 3 "there is no branch $base; nothing changed"
  if [ "$base_sha" != "$accepted_sha" ]; then
    if git -C "$top" merge-base --is-ancestor "$accepted_sha" "$base_sha"; then
      printf 'BASE_MOVED=forward\nBASE_SHA=%s\n' "$base_sha"
      die 3 "the base $base moved forward to $base_sha, as after another task's merge: rebase the task onto it first; nothing changed"
    fi
    printf 'BASE_MOVED=other\nBASE_SHA=%s\n' "$base_sha"
    die 3 "the base $base, at $base_sha, does not descend from the accepted base $accepted_sha: it moved other than forward, as after a reset; nothing changed"
  fi

  # Step 6a: the main folder, and each path the merge changes there.
  no_operation "$top"
  [ "$(branch_of "$top")" = "$base" ] || die 3 "the main folder is not on the base $base; nothing changed"
  git -C "$top" ls-files -u -z > "$scratch/unmerged" || die 5 "cannot list the main folder's index; nothing changed"
  [ ! -s "$scratch/unmerged" ] || die 3 "the main folder's index holds unmerged paths; nothing changed"
  [ "$(git -C "$top" config --type=bool --get core.sparseCheckout || true)" != true ] \
    || die 3 "the main folder has a sparse checkout, whose rules git applies beyond the paths these checks cover; nothing changed"
  core_symlinks="$(git -C "$top" config --type=bool --get core.symlinks || true)"
  core_filemode="$(git -C "$top" config --type=bool --get core.filemode || true)"
  find_mounts "$top" "$scratch/mounts"
  : > "$scratch/added"
  : > "$scratch/absent"
  : > "$scratch/kinds"
  : > "$scratch/staged"
  # A change staged at a path the merge changes: git keeps one in some cases, and nothing
  # could tell it from what the merge wrote.
  if [ -s "$scratch/change-specs" ]; then
    xargs -0 git -c core.longpaths=true -C "$top" diff-index --cached -z --name-only --no-renames "$accepted_sha" -- \
      < "$scratch/change-specs" > "$scratch/staged" || die 5 "cannot compare the main folder's index with the accepted base; nothing changed"
  fi
  while IFS= read -r -d '' path; do
    stop_at STAGED "$path"
    staged_set="$staged_set$path//"
  done < "$scratch/staged"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; nothing changed"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    check_above "$path"
    if [ "$old_mode" = 000000 ]; then
      printf '%s\0' "$path" >> "$scratch/added"
      added=$((added + 1))
      found_at "$path"
      [ "$found_kind" != other ] || stop_at IN_THE_WAY "$path"
      printf '%s\n' "$found_kind" >> "$scratch/kinds"
      continue
    fi
    case "$staged_set" in
      *"//$path//"*)
        printf 'staged\n' >> "$scratch/kinds"
        continue
        ;;
    esac
    if [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ] && left_out "$path"; then
      # A file that the skip-worktree flag left out: nothing is on disk to lose.
      printf 'none\n' >> "$scratch/kinds"
    elif is_git_output "$old_mode" "$old_blob" "$path"; then
      found_at "$path"
      printf 'compared %s\n' "$found_kind" >> "$scratch/kinds"
    elif { [ ! -e "$top/$path" ] && [ ! -L "$top/$path" ]; } || stored_differs "$old_mode" "$old_blob" "$path"; then
      stop_at UNSTAGED "$path"
    else
      # Bytes that git does not store: git's own check sees no change, and replaces them.
      stop_at LOCAL_BYTES "$path"
    fi
  done < "$scratch/differs"
  # Git writes the files with the attributes of the index, and the checks here read the
  # ones on disk: a tracked .gitattributes whose file differs from its entry stops it.
  git -C "$top" ls-files -s -z -- "$glob_magic**/.gitattributes" > "$scratch/attributes" \
    || die 5 "cannot list the main folder's .gitattributes files; nothing changed"
  while IFS= read -r -d '' record; do
    read -r old_mode old_blob status <<< "${record%%$tab*}"
    if stored_differs "$old_mode" "$old_blob" "${record#*$tab}"; then stop_at UNSTAGED "${record#*$tab}"; fi
  done < "$scratch/attributes"
  # Files git does not track, ignored or not, at or below a path the merge adds.
  untracked_at "$scratch/added"
  [ -z "$stopped" ] || die 3 "the merge would write where git cannot restore what is there, at the paths named above; nothing changed"
  git -C "$top" ls-files -s -z > "$lock/index-6a" || die 5 "cannot record the main folder's index; nothing changed"
  keep_record
  expect_index
  index_lock="$(git -C "$top" rev-parse --path-format=absolute --git-path index).lock" \
    || die 5 "cannot find the main folder's index; nothing changed"

  # Step 6b: the index and the files, from the accepted base to the task's commit, while
  # the base still names the accepted base.
  journal "step: 6b"
  merge_open=yes
  unchanged="look at $top"
  while :; do
    rc=0
    git -C "$top" read-tree -m -u "$accepted_sha" "$tip" 2> "$scratch/update-said" || rc=$?
    [ ! -s "$scratch/update-said" ] || cat -- "$scratch/update-said" >&2
    [ "$rc" -ne 0 ] || break
    # Git refuses before it writes; one that fails while it writes leaves some paths
    # written and the index as it was, which are put back. So "nothing changed" is said
    # only of what was looked at.
    merge_as_before || put_back_and_end "git's update of the main folder failed after it had changed it, at what is named above"
    if grep -qF -- index.lock "$scratch/update-said"; then
      if [ "$tries" -eq 0 ]; then
        tries=1
        sleep 1
        continue
      fi
      merge_open=""
      printf 'INDEX_LOCK=%s\n' "$index_lock"
      die 3 "git cannot write the main folder's index while $index_lock is there: another git process may run there, or one that was cut short left it. Nothing changed. Once no git process runs in $top, remove it with: rm -- $(quoted "$index_lock")"
    fi
    merge_open=""
    die 3 "git refused to update the main folder (see above); nothing changed"
  done

  # Step 6c: the files, then the base, which git moves only from the accepted base.
  # A stop here keeps the lock: merge-resume finishes the merge or puts the files back.
  journal "step: 6c"
  merge_as_task \
    || die 5 "after the update, the paths named above are not as the task's commit has them; the base stays at $accepted_sha, and the lock stays. Once they are, run in $top: worktree.sh merge-resume finish, or merge-resume back to put the files back"
  if ! index_is "$scratch/index-expected"; then
    cp -- "$scratch/index-now" "$lock/index-found" 2>/dev/null || true
    printf 'INDEX_DIFFERS=yes\n'
    die 5 "after the update, the main folder's index is not the one the merge makes; the base stays at $accepted_sha, and the lock stays, for worktree.sh merge-resume"
  fi
  now="$(branch_of "$top")"
  if [ "$now" != "$base" ]; then
    printf 'BRANCH=%s\n' "$now"
    die 5 "the main folder left the base $base while the merge ran, for ${now:-a detached HEAD}; the base stays at $accepted_sha, and the lock stays, for worktree.sh merge-resume"
  fi
  # Step 6d: the result. Every entry but those of the paths the merge changes is as step
  # 6a recorded it, so the user's staged work counts as kept.
  move_base whole
}

# Goes on with a merge whose journal shows a step open, from that journal and the record
# of step 6a in the lock's folder (4.7, step 6; 4.8). finish or back answers the question
# that a stop between the update and the move asks; --holder-ended confirms that the run
# that held the lock has ended, where that cannot be told.
cmd_merge_resume() {
  local choice="" ended="" arg lock line key value pid="" step="" open=no alive claim now state record
  local holder_was journal_was owner
  local meta path old_mode new_mode old_blob new_blob status kind
  base="" task_branch="" accepted_sha="" tip=""
  for arg in "$@"; do
    case "$arg" in
      finish | back) [ -z "$choice" ] || usage; choice="$arg" ;;
      --holder-ended) ended=yes ;;
      *) usage ;;
    esac
  done
  require_main
  new_scratch
  lock="$(common_dir "$top")/codex-review-loop-merge-lock"
  [ -d "$lock" ] || die 3 "there is no merge lock in this repository, so no merge to go on with; nothing changed"
  # As read here; the take-over below checks that the lock still holds them.
  holder_was="$(cat -- "$lock/holder" 2>/dev/null)" || holder_was=""
  journal_was="$(cat -- "$lock/journal" 2>/dev/null)" || journal_was=""
  while IFS= read -r line; do
    case "$line" in
      "pid: "*) pid="${line#pid: }" ;;
    esac
  done <<< "$holder_was"
  while IFS= read -r line; do
    key="${line%%: *}"
    value="${line#*: }"
    case "$key" in
      branch) task_branch="$value" ;;
      base) base="$value" ;;
      accepted) accepted_sha="$value" ;;
      commit) tip="$value" ;;
      step) step="$value" open=yes; [ "$value" != 6a ] || open=no ;;
      end) step=ended open=no ;;
    esac
  done <<< "$journal_was"
  # Nothing of a merge open: the lock is reported as any command reports it.
  [ "$open" = yes ] || report_lock "$lock"
  alive="$(runs "$pid")"
  [ "$alive" != yes ] || die 3 "the merge of $task_branch that holds the lock still runs, as process $pid; nothing changed. Run this once it has ended"
  if [ "$alive" = unknown ] && [ "$ended" != yes ]; then
    die 3 "whether the run that holds the lock (the merge of $task_branch, process ${pid:-unknown}) still runs cannot be told; nothing changed. Once you are sure that no task command runs in this repository, run: worktree.sh merge-resume --holder-ended"
  fi

  # The record of step 6a; until the lock is taken over, nothing here writes.
  { [ -n "$task_branch" ] && [ -n "$base" ]; } || die 5 "the merge's journal names no branch or no base; the lock stays"
  accepted_sha="$(git -C "$top" rev-parse --verify --quiet "$accepted_sha^{commit}")" \
    || die 5 "the merge's journal names no accepted base that is a commit here; the lock stays"
  tip="$(git -C "$top" rev-parse --verify --quiet "$tip^{commit}")" \
    || die 5 "the merge's journal names no task's commit that is a commit here; the lock stays"
  for record in index-6a differs kinds absent attrs-6a copies; do
    [ -e "$lock/$record" ] || die 5 "the lock's folder holds no $record, which the merge's step 6a records; the lock stays"
  done
  merge_dir="$lock"
  # As at a merge: git applies the rules of a sparse checkout to every path.
  [ "$(git -C "$top" config --type=bool --get core.sparseCheckout || true)" != true ] \
    || die 3 "the main folder has a sparse checkout, whose rules git applies beyond the paths a restart checks; nothing changed, and the lock stays. Once it is turned off, run in $top: worktree.sh merge-resume"
  wt="$top"
  set_magic
  core_symlinks="$(git -C "$top" config --type=bool --get core.symlinks || true)"
  core_filemode="$(git -C "$top" config --type=bool --get core.filemode || true)"
  find_mounts "$top" "$scratch/mounts"
  cp -- "$lock/differs" "$scratch/differs" && cp -- "$lock/absent" "$scratch/absent" \
    || die 5 "cannot read the record of step 6a; nothing changed"
  : > "$scratch/change-specs"
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; nothing changed"
    printf '%s%s\0' "$magic" "$path" >> "$scratch/change-specs"
  done < "$scratch/differs"
  # A leftover index.lock stops it before anything is put back, as at a merge.
  index_lock="$(git -C "$top" rev-parse --path-format=absolute --git-path index).lock" \
    || die 5 "cannot find the main folder's index; nothing changed"
  if [ -e "$index_lock" ]; then
    printf 'LOCK=%s\n' "$lock"
    now="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$base^{commit}")" || now=""
    printf 'BASE_SHA=%s\n' "$now"
    git -C "$top" status --short --untracked-files=no >&2 || true
    index_locked
  fi

  # Where the merge stopped: the step, the base, and the index.
  now="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$base^{commit}")" || now=""
  if [ "$step" = back ]; then
    state=back
  elif [ "$step" = 6d ] || [ "$now" = "$tip" ]; then
    state=moved
  elif [ -n "$now" ] && [ "$now" != "$accepted_sha" ] && change_in "$now"; then
    # The base took the task's change meanwhile, as by a commit made in the main folder:
    # what the index holds since does not make it an update cut short.
    state=elsewhere
  elif ! entries_as task; then
    state=inside
  elif [ "$now" != "$accepted_sha" ]; then
    state=elsewhere
  else
    state=between
  fi
  if [ "$state" = between ] && [ -z "$choice" ]; then
    printf 'LOCK=%s\nRESUMED_AT=%s\nASK=finish-or-back\n' "$lock" "$step"
    die 5 "the merge of $task_branch stopped between the update of the main folder and the move of the base: the main folder holds the task's change, and the base $base is still at the accepted base. Nothing changed. Run worktree.sh merge-resume finish to move the base, or merge-resume back to put the files back"
  fi
  if [ "$state" != between ] && [ -n "$choice" ]; then
    die 3 "the merge of $task_branch asks for no choice where it stopped; nothing changed. Run worktree.sh merge-resume without $choice"
  fi

  # The take-over: one restart at a time. The claim is a file that holds the restart's
  # process from the moment it exists: a hard link, which ln makes for one of two. A
  # claim whose restart ended before it wrote the holder file is passed, one name on.
  [ -d "$lock" ] || die 3 "the merge lock changed while this ran: another command has it now; nothing changed"
  printf '%s\n' "$$" > "$lock/claim-new.$$" || die 5 "cannot write the claim of this restart; nothing changed"
  claim="$lock/resume-of-${pid//[!0123456789]/}"
  while :; do
    if [ ! -e "$claim" ] && [ ! -L "$claim" ] && ln -- "$lock/claim-new.$$" "$claim" 2>/dev/null; then break; fi
    if [ ! -e "$claim" ] && [ ! -L "$claim" ]; then
      rm -f -- "$lock/claim-new.$$"
      die 5 "cannot make the claim of this restart in $lock; nothing changed"
    fi
    owner=""
    if [ -f "$claim" ] && [ ! -L "$claim" ]; then IFS= read -r owner < "$claim" || true; fi
    case "$(runs "$owner")" in
      yes)
        rm -f -- "$lock/claim-new.$$"
        die 3 "another merge-resume, process $owner, has taken this merge over and still runs; nothing changed"
        ;;
      unknown)
        if [ "$ended" != yes ]; then
          rm -f -- "$lock/claim-new.$$"
          die 3 "another merge-resume has taken this merge over, and whether it still runs cannot be told; nothing changed. Once you are sure that no task command runs in this repository, run: worktree.sh merge-resume --holder-ended"
        fi
        ;;
    esac
    claim="$claim.again"
  done
  rm -f -- "$lock/claim-new.$$"
  # The lock is still the one read above: no other restart ended it, and no other merge
  # took it since.
  if [ "$(cat -- "$lock/holder" 2>/dev/null)" != "$holder_was" ] || [ "$(cat -- "$lock/journal" 2>/dev/null)" != "$journal_was" ]; then
    rm -f -- "$claim"
    die 3 "the merge lock changed while this ran: another command has it now; nothing changed"
  fi
  if ! { printf 'holder: %s\noperation: merge-resume\ntime: %s\npid: %s\n' "$task_branch" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" > "$lock/holder.new" &&
    mv -f -- "$lock/holder.new" "$lock/holder"; }; then
    rm -f -- "$claim"
    die 5 "cannot write the lock's holder file; nothing changed"
  fi
  lock_held="$lock"
  merge_open=yes
  unchanged="look at $top"
  printf 'RESUMED_AT=%s\n' "$step"
  case "$state" in
    back) put_back_and_end "the way back of the merge was cut short" ;;
    inside) put_back_and_end "the update of the main folder was cut short" ;;
    moved) move_base_checked ;;
    elsewhere) base_elsewhere "$now" ;;
  esac
  if [ "$choice" = back ]; then way_back "the merge stopped before the move of the base, and back was asked"; fi
  # finish: a file git could not delete, still as step 6a found it, goes now (step 6c).
  stopped=""
  while IFS= read -r -d '' meta; do
    IFS= read -r -d '' path || die 5 "cannot read the paths the merge changes; $unchanged"
    read -r old_mode new_mode old_blob new_blob status <<< "$meta"
    old_mode="${old_mode#:}"
    IFS= read -r kind <&3 || die 5 "cannot read what step 6a found; $unchanged"
    [ "$new_mode" = 000000 ] && [ "${kind%% *}" = compared ] || continue
    { [ -f "$top/$path" ] || [ -L "$top/$path" ]; } && as_found "$path" "$old_mode" "$kind" || continue
    # Not a leftover: the file the task renames by case alone, or one behind its link.
    ! deleted_ok "$path" || continue
    if ! { safe_parents "$path" && rm -f -- "$top/$path"; }; then stop_at NOT_DELETED "$path"; fi
  done < "$scratch/differs" 3< "$lock/kinds"
  [ -z "$stopped" ] || die 5 "cannot delete the paths named above, which the task deletes: a program may still hold them. The lock stays; run worktree.sh merge-resume finish again once none does"
  as_6b_left || die 5 "the paths named above are not as the update left them; the base stays at $accepted_sha, and the lock stays"
  now="$(branch_of "$top")"
  if [ "$now" != "$base" ]; then
    printf 'BRANCH=%s\n' "$now"
    die 5 "the main folder is not on the base $base but on ${now:-a detached HEAD}; the base stays at $accepted_sha, and the lock stays"
  fi
  journal "step: 6c"
  move_base entries
}

# move_base_checked: a restart after the move of the base: step 6d's checks alone.
move_base_checked() {
  local now record
  journal "step: 6d"
  now="$(git -C "$top" rev-parse --verify --quiet "refs/heads/$base^{commit}")" || now=""
  [ "$now" = "$tip" ] || die 5 "the base $base is at ${now:-no commit}, not at the task's commit $tip, after the merge moved it; the lock stays"
  [ "$(branch_of "$top")" = "$base" ] || die 5 "the main folder is not on the base $base; the lock stays"
  if ! entries_as task; then
    printf 'INDEX_DIFFERS=yes\n'
    die 5 "the main folder's index does not hold the task's entries; the lock stays"
  fi
  merge_open=""
  printf 'MERGED=%s\nBASE=%s\nFROM=%s\nHEAD_SHA=%s\n' "$task_branch" "$base" "$accepted_sha" "$tip"
  if git -C "$top" status --porcelain=v1 -z --no-renames --untracked-files=no > "$scratch/status" 2>/dev/null; then
    while IFS= read -r -d '' record; do
      printf 'KEPT=%s\n' "$(one_line "${record:3}")"
    done < "$scratch/status"
  fi
  exit 0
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
  commit) cmd_commit "$@" ;;
  rebase) cmd_rebase "$@" ;;
  resolve-continue) cmd_resolve_continue "$@" ;;
  merge) cmd_merge "$@" ;;
  merge-resume) cmd_merge_resume "$@" ;;
  *) usage ;;
esac
