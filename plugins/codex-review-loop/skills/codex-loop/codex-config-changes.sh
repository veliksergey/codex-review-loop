#!/usr/bin/env bash
# Lists what the change under review does to the .codex folders of the repository, as
# far as git shows it: each file under one that it adds, edits, or deletes, and each
# entry named .codex that is itself a link or another repository and that it adds,
# changes, or removes. Codex loads a trusted repository's .codex folders before it
# reviews, so such a change can decide how its own review runs. Prints one line per
# path, "<new|modified|deleted>: <path>", or the single word "none". A path is written
# as git writes it: in quotes, with a byte as a number, where git escapes the name.
# Usage: codex-config-changes.sh [<ref>]   compares with the merge base of <ref> and
# HEAD; without <ref>, with HEAD. It looks at the working tree, at the index, and at the
# files git does not track yet. Where git records that the file system ignores case, a
# folder counts as .codex in any case of its letters.
# Not listed, because git does not show them as part of a change: a file git ignores;
# an edit that the assume-unchanged or the skip-worktree flag, or a clean filter, hides
# from git's diffs; and a change to the file that a link under .codex points to.
# Prints nothing and exits non-zero if the comparison cannot be made, as when git warns
# that it could not read a folder.
set -uo pipefail

fail() { echo "codex-config-changes: $1" >&2; exit 1; }

# The patterns below need git's pathspec magic. A caller's environment can turn it off,
# and every query would then succeed with nothing found.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS

root="$(git rev-parse --show-toplevel 2>/dev/null)" || fail "not inside a git repository"
# From the root, so that every path printed is relative to it.
cd "$root" || fail "cannot enter the repository's root"

if [ $# -ge 1 ]; then
  base="$(git merge-base "$1" HEAD 2>/dev/null)" || fail "no common commit with $1"
elif base="$(git rev-parse --verify --quiet HEAD 2>/dev/null)"; then
  :
else
  # No commit yet: every file is new, compared with git's empty tree.
  base="$(git hash-object -t tree /dev/null)" || fail "cannot name the empty tree"
fi

# Git sets core.ignorecase when it makes a repository on a file system that ignores
# case. There .CODEX is the folder Codex opens as .codex; elsewhere it is another one.
magic="top,glob"
if [ "$(git config --bool core.ignorecase 2>/dev/null)" = "true" ]; then
  magic="top,glob,icase"
fi
under=":($magic)**/.codex/**"
entry=":($magic)**/.codex"

# Paths are printed as git prints them, by the user's own core.quotePath: unless that
# is false, a byte outside ASCII is a number and the name is in quotes, so that two
# names stay apart in whatever text a line ends up in. A name with a quote or a control
# character is in quotes either way.

# A setting can tell git's diffs to pass over submodules. An entry of another repository
# counts here, under a .codex folder or named .codex, so no diff passes one over.
names=(--name-status --no-renames --ignore-submodules=none)
raw=(--raw --no-renames --ignore-submodules=none)

tracked="$(git diff "${names[@]}" "$base" -- "$under" 2>/dev/null)" ||
  fail "cannot compare the working tree with the base"
# The index as well: an edit that is staged while the file on disk was put back shows
# only there, and a review reads it with `git diff --cached`.
staged="$(git diff --cached "${names[@]}" "$base" -- "$under" 2>/dev/null)" ||
  fail "cannot compare the index with the base"
# Git passes over a folder it may not read with a warning and still exits 0. A listing
# that is not whole is no answer, so that warning counts as a failure. Only that one
# counts, in English, which the command asks for: git writes traces and warnings about
# other things, such as a caller's settings, to the same stream.
others=(ls-files --others --exclude-standard)
warned="$(LC_ALL=C git "${others[@]}" -- "$under" "$entry" 2>&1 >/dev/null |
  LC_ALL=C awk '/^warning: could not open directory /')" ||
  fail "cannot list the files git does not track"
[ -z "$warned" ] || fail "git could not list every file it does not track: $warned"
untracked="$(git "${others[@]}" -- "$under" 2>/dev/null)" ||
  fail "cannot list the files git does not track"
# The entry named .codex itself. A folder shows through the files under it, above; a
# link or another repository is one entry, which the lines above do not show.
entry_tracked="$(git diff "${raw[@]}" "$base" -- "$entry" 2>/dev/null)" ||
  fail "cannot compare the entries named .codex in the working tree"
entry_staged="$(git diff --cached "${raw[@]}" "$base" -- "$entry" 2>/dev/null)" ||
  fail "cannot compare the entries named .codex in the index"

# Every record below is "<word><tab><path>".
word_of='function word(s) { return (s ~ /^A/) ? "new" : (s ~ /^D/) ? "deleted" : "modified" }'

# Prints the records. A function, and not the body of the command substitution that
# reads it: under the bash 3.2 of macOS the script exited 2 while this text, with its
# comments, stood inside one.
records_of() {
  { printf '%s\n' "$tracked"; printf '%s\n' "$staged"; } | LC_ALL=C awk -F '\t' "$word_of"'
    NF >= 2 { path = $0; sub(/^[^\t]*\t/, "", path); print word($1) "\t" path }' || exit 1

  printf '%s\n' "$untracked" | LC_ALL=C awk 'length($0) { print "new\t" $0 }' || exit 1

  # A raw line is ":<old mode> <new mode> <old id> <new id> <status><tab><path>". Mode
  # 120000 is a link and 160000 another repository; a plain file named .codex is neither.
  { printf '%s\n' "$entry_tracked"; printf '%s\n' "$entry_staged"; } |
    LC_ALL=C awk -F '\t' "$word_of"'
    NF >= 2 {
      split($1, part, " ")
      old = substr(part[1], 2); new = part[2]
      if (old == "120000" || old == "160000" || new == "120000" || new == "160000") {
        path = $0; sub(/^[^\t]*\t/, "", path); print word(part[5]) "\t" path
      }
    }' || exit 1

  # An untracked entry named .codex counts when it is a link: a plain file does not, and
  # a folder shows through its files. The names come as they are on disk, each ended by
  # a NUL byte, so that one git would print in quotes can still be looked at. Each is
  # then shown as git prints it, so that a name with a tab or a line break stays on one
  # line and stays apart from every other name.
  git "${others[@]}" -z -- "$entry" 2>/dev/null |
    while IFS= read -r -d '' path; do
      if [ -L "$path" ]; then
        spec=":(top,literal)$path"
        shown="$(git "${others[@]}" -- "$spec" 2>/dev/null | LC_ALL=C awk 'NR == 1')" || exit 1
        # Without the name as git prints it there is no line to print it on.
        [ -n "$shown" ] || exit 1
        printf 'new\t%s\n' "$shown"
      fi
    done || exit 1
}
records="$(records_of)" || fail "cannot put the lists of changed paths together"

# One line per path. A path named twice with two words, as deleted and as a file git
# does not track, exists and differs from the base: it is modified.
lines="$(printf '%s\n' "$records" | LC_ALL=C awk -F '\t' '
  NF < 2 { next }
  {
    word = $1
    path = $0; sub(/^[^\t]*\t/, "", path)
    if (path in seen && seen[path] != word) word = "modified"
    seen[path] = word
  }
  END { for (path in seen) print path "\t" seen[path] }' | LC_ALL=C sort |
  LC_ALL=C awk -F '\t' '{ print $NF ": " substr($0, 1, length($0) - length($NF) - 1) }')" ||
  fail "cannot sort the list of files"

if [ -z "$lines" ]; then
  echo "none"
else
  printf '%s\n' "$lines"
fi
