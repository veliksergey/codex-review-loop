#!/usr/bin/env bash
# Looks for the local files that were copied into a task's folder in what a review
# would read, so that the loop can stop before it sends one to Codex. The files are
# listed in copied-files.txt in the loop's log folder, a path on each line, as a task
# writes it there; a log folder without that file has nothing to look for.
# Usage: copied-files.sh <log-dir> [--base <commit> | <path>...]
#   nothing after <log-dir>: a review of the uncommitted changes;
#   --base <commit>: a review of the branch since <commit>, the merge base the loop uses;
#   <path>...: a review of these targets, relative to the repository's root.
# Every review reads the index, a deletion staged against HEAD, whose lines
# git diff --cached shows, and the files that git does not track and does not ignore,
# the ones git status shows. A review of a branch reads too every commit of
# <commit>..HEAD that adds, changes, or deletes a listed file, also when a later commit
# deleted the file again; a review of targets reads a listed file that is a target or
# lies below one, ignored or not. Where git records that the file system ignores case,
# a name is found in any case of its letters.
# Prints "none", or a line for each file found: "index: <path>",
# "staged deletion: <path>", "untracked: <path>", "commit <id>: <path>", or
# "target: <path>". A line break in a name is shown as \n.
# Exit 0: none. Exit 1: a file was found. Exit 2: wrong arguments, or a look that could
# not be made, with the reason on stderr.
set -uo pipefail

fail() { echo "copied-files: $1" >&2; exit 2; }
usage() { fail "usage: copied-files.sh <log-dir> [--base <commit> | <path>...]"; }

# The pathspecs below give their magic themselves. A caller's environment that sets a
# global kind would make git read the magic as part of a name.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS

nl='
'
one_line() {
  local name="$1" backslash='\'
  printf '%s' "${name//$nl/${backslash}n}"
}

[ $# -ge 1 ] || usage
log_dir="$1"
shift
base=""
if [ $# -ge 1 ] && [ "$1" = --base ]; then
  { [ $# -eq 2 ] && [ -n "$2" ]; } || usage
  base="$2"
  shift 2
fi
[ -d "$log_dir" ] || fail "no such folder: $log_dir"
list="$log_dir/copied-files.txt"
if [ ! -e "$list" ] && [ ! -L "$list" ]; then
  echo none
  exit 0
fi
[ -f "$list" ] || fail "not a file: $list"
copied=()
while IFS= read -r path || [ -n "$path" ]; do
  [ -z "$path" ] || copied+=("$path")
done < "$list" || fail "cannot read $list"
if [ "${#copied[@]}" -eq 0 ]; then
  echo none
  exit 0
fi

root="$(git rev-parse --show-toplevel 2>/dev/null)" || fail "not inside a git repository"
cd "$root" || fail "cannot enter the repository's root"
if [ -n "$base" ]; then
  base="$(git rev-parse --verify --quiet "$base^{commit}")" || fail "no such commit: $base"
fi
magic=":(top,literal)"
icase=""
if [ "$(git config --bool core.ignorecase 2>/dev/null)" = true ]; then
  magic=":(top,literal,icase)"
  icase=yes
fi
tmp="$(mktemp -d)" || fail "cannot create a temporary folder"
trap 'rm -rf -- "$tmp"' EXIT
: > "$tmp/specs" || fail "cannot write in a temporary folder"
for path in "${copied[@]}"; do
  printf '%s%s\0' "$magic" "$path" >> "$tmp/specs"
done
: > "$tmp/found"

# found <kind> <file>: a line for each name of the NUL-separated <file>.
found() {
  local name
  while IFS= read -r -d '' name; do
    printf '%s: %s\n' "$1" "$(one_line "$name")" >> "$tmp/found"
  done < "$2"
}

xargs -0 git ls-files -z -- < "$tmp/specs" > "$tmp/index" || fail "cannot read the index"
found index "$tmp/index"
# A deletion that is staged is gone from the index, and git diff --cached shows the
# file's lines all the same.
xargs -0 git diff --cached --name-only -z --no-renames --diff-filter=D -- < "$tmp/specs" > "$tmp/deleted" \
  || fail "cannot compare the index with HEAD"
found "staged deletion" "$tmp/deleted"
xargs -0 git ls-files -z --others --exclude-standard -- < "$tmp/specs" > "$tmp/untracked" \
  || fail "cannot list the files that git does not track"
found untracked "$tmp/untracked"

if [ -n "$base" ]; then
  # Every commit that adds, changes, or deletes the file, on every line of the history.
  for path in "${copied[@]}"; do
    git rev-list --full-history "$base..HEAD" -- "$magic$path" > "$tmp/commits" \
      || fail "cannot list the commits since $base"
    while IFS= read -r commit; do
      printf 'commit %s: %s\n' "$commit" "$(one_line "$path")" >> "$tmp/found"
    done < "$tmp/commits"
  done
fi

# lower <text>: the text in small letters, for a file system that ignores case.
lower() {
  if [ -n "$icase" ]; then
    printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'
  else
    printf '%s' "$1"
  fi
}

if [ $# -ge 1 ]; then
  windows=""
  case "$(uname -s)" in
    MINGW* | MSYS* | CYGWIN*) windows=yes ;;
  esac
  # The listed files that are on disk, for the look through links below.
  present=()
  for path in "${copied[@]}"; do
    if [ -f "$path" ]; then present+=("$path"); fi
  done
  for target in "$@"; do
    # Windows takes a backslash for a slash in a path.
    if [ -n "$windows" ]; then target="${target//\\//}"; fi
    # A path from the root of a disk, or one that leaves a folder by "..", could name
    # any file: neither is taken for a target.
    case "/$target/" in
      //* | /?:/* | */../*) fail "a target must be a path inside the repository, relative to its root: $target" ;;
    esac
    # The same path in fewer letters: no "./", no "//", and no slash at the end.
    while :; do
      case "$target" in
        ./*) target="${target#./}" ;;
        */./*) target="${target%%/./*}/${target#*/./}" ;;
        *//*) target="${target%%//*}/${target#*//}" ;;
        */.) target="${target%/.}" ;;
        */) target="${target%/}" ;;
        *) break ;;
      esac
    done
    [ "$target" != . ] || target=""
    want="$(lower "$target")"
    for path in "${copied[@]}"; do
      have="$(lower "$path")"
      # The whole repository, the file itself, or a folder above it.
      case "$have" in
        "$want" | "$want"/*) ;;
        *) [ -z "$want" ] || continue ;;
      esac
      printf 'target: %s\n' "$(one_line "$path")" >> "$tmp/found"
    done
    # A review reads a target as it is on disk, through links too: a link in its path, a
    # link that it is, or a link inside it can lead to a copied file. Each file found
    # below the target, links followed, is compared with each copied file as the same
    # file on disk. A search that could not read everything is no answer.
    if [ -n "$want" ] && [ "${#present[@]}" -gt 0 ] && { [ -e "./$target" ] || [ -L "./$target" ]; }; then
      find -L "./$target" -type f -print0 > "$tmp/reached" 2> "$tmp/find-said" ||
        fail "cannot read every file below the target $target: $(head -n 1 "$tmp/find-said")"
      while IFS= read -r -d '' file; do
        for path in "${present[@]}"; do
          if [ "$file" -ef "$path" ]; then printf 'target: %s\n' "$(one_line "$path")" >> "$tmp/found"; fi
        done
      done < "$tmp/reached"
    fi
  done
fi

if [ ! -s "$tmp/found" ]; then
  echo none
  exit 0
fi
# A file that two targets hold is named once.
awk '!seen[$0]++' "$tmp/found"
exit 1
