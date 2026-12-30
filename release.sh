#!/bin/bash
# release.sh: publishes build/release (from package.sh) as the version in Info.plist, with the notes in
# NOTES.md. It pushes the files on a branch of their own and a tag; GitHub makes the release from them
# (.github/workflows/release.yml) and removes the branch.
set -euo pipefail
cd "$(dirname "$0")"
tag=v$(plutil -extract CFBundleShortVersionString raw Info.plist)
[ -z "$(git status --porcelain)" ] || { echo "Commit first."; exit 1; }
[ "$(git rev-parse HEAD)" = "$(git ls-remote origin refs/heads/main | cut -f1)" ] || { echo "Push main first."; exit 1; }
(cd build/release && shasum -a 256 -c SHA256SUMS)
index=$(mktemp -u); trap 'rm -f "$index"' EXIT
for f in build/release/{MacFrames-mac.zip,MacFrames.flatpak,headset.sh,SHA256SUMS} NOTES.md; do
    GIT_INDEX_FILE=$index git update-index --add --cacheinfo "100644,$(git hash-object -w "$f"),$(basename "$f")"
done
files=$(git commit-tree "$(GIT_INDEX_FILE=$index git write-tree)" -m "Files of $tag")
git push -q origin "$files:refs/heads/files-$tag"
git tag -a "$tag" -m "MacFrames ${tag#v}"
git push -q origin "$tag"
echo "$tag is on its way: $(git remote get-url origin | sed -E 's#git@github.com:(.*)\.git#https://github.com/\1/releases#')"
