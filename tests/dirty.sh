#!/bin/bash

set -euo pipefail

root=$(dirname "$(readlink -f "$0")")
root=$(dirname "$root")
helper=$root/helpers/snapshot

export GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

new_repo() {
  local name=$1
  local repo=$tmp/$name
  mkdir -p "$repo"
  git -C "$repo" init -q -b main
  git -C "$repo" config user.email git-tree@example.com
  git -C "$repo" config user.name git-tree
  git -C "$repo" config commit.gpgsign false
  printf '%s\n' start > "$repo/file"
  git -C "$repo" add file
  git -C "$repo" commit -q -m start
  printf '%s\n' "$repo"
}

snap() {
  local repo=$1
  local title
  title=$(basename "$repo")
  "$helper" --path "$repo" --title "$title" --class folio
}

need() {
  local label=$1
  local json=$2
  local filter=$3
  if ! jq -e "$filter" <<<"$json" >/dev/null; then
    echo "dirty: FAIL $label" >&2
    jq . <<<"$json" >&2 || true
    exit 1
  fi
  echo "dirty: ok $label"
}

repo=$(new_repo clean)
clean=$(snap "$repo")
need clean "$clean" '
  .ok == true and .dirty == false
  and .worktree.staged == 0 and .worktree.modified == 0 and .worktree.untracked == 0
  and (.worktree.entries | length) == 0 and .worktree.truncated == false
'

repo=$(new_repo modified)
printf '%s\n' more >> "$repo/file"
modified=$(snap "$repo")
need modified "$modified" '
  .ok == true and .dirty == true
  and .worktree.staged == 0 and .worktree.modified == 1 and .worktree.untracked == 0
  and .worktree.entries == [{"status":" M","path":"file"}]
'

repo=$(new_repo staged)
printf '%s\n' more >> "$repo/file"
git -C "$repo" add file
staged=$(snap "$repo")
need staged "$staged" '
  .ok == true and .dirty == true
  and .worktree.staged == 1 and .worktree.modified == 0 and .worktree.untracked == 0
  and .worktree.entries == [{"status":"M ","path":"file"}]
'

repo=$(new_repo both)
printf '%s\n' staged >> "$repo/file"
git -C "$repo" add file
printf '%s\n' work >> "$repo/file"
both=$(snap "$repo")
need both "$both" '
  .ok == true and .dirty == true
  and .worktree.staged == 1 and .worktree.modified == 1 and .worktree.untracked == 0
  and .worktree.entries == [{"status":"MM","path":"file"}]
'

repo=$(new_repo untracked)
printf '%s\n' new > "$repo/extra"
untracked=$(snap "$repo")
need untracked "$untracked" '
  .ok == true and .dirty == true
  and .worktree.staged == 0 and .worktree.modified == 0 and .worktree.untracked == 1
  and .worktree.entries == [{"status":"??","path":"extra"}]
'

repo=$(new_repo rename)
git -C "$repo" mv file renamed
renamed=$(snap "$repo")
need rename "$renamed" '
  .ok == true and .dirty == true
  and .worktree.staged == 1 and .worktree.modified == 0 and .worktree.untracked == 0
  and .worktree.entries == [{"status":"R ","path":"file -> renamed"}]
'

repo=$(new_repo spaces)
printf '%s\n' spaced > "$repo/my file.txt"
printf '%s\n' cafe > "$repo/café"
printf '%s\n' q > "$repo/quote\"name"
spaced=$(snap "$repo")
need spaces "$spaced" '
  .ok == true and .dirty == true
  and .worktree.untracked == 3
  and ([.worktree.entries[].path] | index("my file.txt") != null)
  and ([.worktree.entries[].path] | index("café") != null)
  and ([.worktree.entries[].path] | index("quote\"name") != null)
'

repo=$(new_repo dash)
printf '%s\n' dash > "$repo/--output"
dashed=$(snap "$repo")
need dash "$dashed" '
  .ok == true and .dirty == true
  and .worktree.untracked == 1
  and .worktree.entries[0].status == "??"
  and .worktree.entries[0].path == "--output"
'

repo=$(new_repo mixed)
printf '%s\n' more >> "$repo/file"
printf '%s\n' added > "$repo/added"
git -C "$repo" add added
printf '%s\n' loose > "$repo/loose"
mixed=$(snap "$repo")
need mixed "$mixed" '
  .ok == true and .dirty == true
  and .worktree.staged == 1 and .worktree.modified == 1 and .worktree.untracked == 1
  and (.worktree.entries | length) == 3
  and ([.worktree.entries[].status] | index("A ") != null)
  and ([.worktree.entries[].status] | index(" M") != null)
  and ([.worktree.entries[].status] | index("??") != null)
'

repo=$(new_repo capped)
i=0
while [[ $i -lt 90 ]]; do
  printf '%s\n' x > "$repo/untracked-$i"
  i=$((i + 1))
done
capped=$(snap "$repo")
need capped "$capped" '
  .ok == true and .dirty == true
  and .worktree.untracked == 90 and .worktree.staged == 0 and .worktree.modified == 0
  and (.worktree.entries | length) == 80
  and .worktree.truncated == true
  and ([.worktree.entries[].status] | unique) == ["??"]
'

secret='zzPathSecretzz'
repo=$(new_repo argv)
printf '%s\n' secret > "$repo/$secret"
real_git=$(command -v git)
real_jq=$(command -v jq)
bin=$tmp/bin
mkdir -p "$bin"
log=$tmp/argv.log
: > "$log"
export GIT_TREE_ARGV_LOG=$log
cat > "$bin/git" <<EOF
#!/bin/bash
{
  printf '%s' "\$0"
  for arg in "\$@"; do
    printf '\\0%s' "\$arg"
  done
  printf '\\n'
} >> "\$GIT_TREE_ARGV_LOG"
exec $real_git "\$@"
EOF
cat > "$bin/jq" <<EOF
#!/bin/bash
{
  printf '%s' "\$0"
  for arg in "\$@"; do
    printf '\\0%s' "\$arg"
  done
  printf '\\n'
} >> "\$GIT_TREE_ARGV_LOG"
exec $real_jq "\$@"
EOF
chmod +x "$bin/git" "$bin/jq"
proc=$tmp/proc.log
: > "$proc"
flag=$tmp/sampling
touch "$flag"
(
  while [[ -f $flag ]]; do
    for cmdf in /proc/[0-9]*/cmdline; do
      [[ -r $cmdf ]] || continue
      tr '\0' ' ' < "$cmdf" 2>/dev/null || true
      printf '\n'
    done
    sleep 0.02
  done
) >> "$proc" &
sampler=$!
title=$(basename "$repo")
argv_json=$(PATH="$bin:$PATH" "$helper" --path "$repo" --title "$title" --class folio)
rm -f "$flag"
wait "$sampler" || true
if grep -a -F -q -e "$secret" "$log" "$proc"; then
  echo "dirty: FAIL argv path appeared in process arguments" >&2
  exit 1
fi
if ! jq -e --arg secret "$secret" '
  .ok == true and .dirty == true
  and .worktree.untracked == 1
  and .worktree.entries[0].path == $secret
' <<<"$argv_json" >/dev/null; then
  echo "dirty: FAIL argv json" >&2
  jq . <<<"$argv_json" >&2 || true
  exit 1
fi
echo "dirty: ok argv"

echo "dirty: ok"
