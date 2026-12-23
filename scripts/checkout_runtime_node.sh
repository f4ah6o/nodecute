#!/usr/bin/env bash
# Keep only pinned Git objects across jobs. Never share patched working trees.
set -euo pipefail
pin=upstream/v26.15.0/pin.json
tag=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["upstream_tag"])' "$pin")
commit=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["upstream_commit"])' "$pin")
url=https://github.com/nodejs/node.git
dest="${RUNNER_TEMP:?}/node-src"
root=/mnt/nodecute-cache
mirror="$root/node-$commit.git"

if [[ -w "$root" && ! -e "$mirror" ]]; then
  tmp=$(mktemp -d "$root/.node.XXXXXXXX")
  trap 'rm -rf -- "$tmp"' EXIT
  git clone --quiet --bare --depth 1 --single-branch --branch "$tag" "$url" "$tmp"
  test "$(git -C "$tmp" rev-parse HEAD)" = "$commit"
  mv -T "$tmp" "$mirror" || test -d "$mirror"
fi
if [[ -d "$mirror" ]] && git -C "$mirror" cat-file -e "$commit^{commit}"; then
  echo "Using local Node.js mirror ($tag)"
  # A shallow clone ignores --local and repacks objects. A detached worktree
  # shares only Git data. The runner removes the previous worktree at job end.
  git -C "$mirror" worktree prune --expire now
  git -C "$mirror" worktree add --quiet --detach "$dest" "$commit"
else
  git clone --quiet --depth 1 --branch "$tag" "$url" "$dest"
fi
test "$(git -C "$dest" rev-parse HEAD)" = "$commit"
for patch in "$PWD"/patches/v26.15.0/*.patch; do
  git -C "$dest" apply "$patch"
done
