#!/bin/bash
# release.sh: publishes build/release (from package.sh) as the version in Info.plist, with the notes in
# NOTES.md. Needs GitHub's gh, signed in. The release stays a draft until every file is there, so if
# something fails on the way, run it again.
set -euo pipefail
cd "$(dirname "$0")"
PATH=$PATH:/opt/homebrew/bin:/usr/local/bin
command -v gh >/dev/null || { echo "Install gh (brew install gh), then: gh auth login"; exit 1; }
tag=v$(plutil -extract CFBundleShortVersionString raw Info.plist)
[ -z "$(git status --porcelain)" ] || { echo "Commit first."; exit 1; }
[ "$(git rev-parse HEAD)" = "$(git ls-remote origin refs/heads/main | cut -f1)" ] || { echo "Push main first."; exit 1; }
state() { gh release view "$tag" --json isDraft --jq .isDraft 2>/dev/null || echo none; }
was=$(state)
[ "$was" != false ] || { echo "$tag is published already. Raise the version in Info.plist."; exit 1; }
(cd build/release && shasum -a 256 -c SHA256SUMS)
files=(build/release/{MacFrames.dmg,MacFrames.flatpak,headset.sh,SHA256SUMS})

git rev-parse -q --verify "refs/tags/$tag" >/dev/null || git tag -a "$tag" -m "MacFrames ${tag#v}"
[ "$(git rev-parse "$tag^{commit}")" = "$(git rev-parse HEAD)" ] || { echo "The tag $tag is on another commit."; exit 1; }
git push -q origin "refs/tags/$tag"
if [ "$was" = none ]; then
    gh release create "$tag" --verify-tag --draft --title "MacFrames ${tag#v}" --notes-file NOTES.md "${files[@]}" >/dev/null
else
    gh release edit "$tag" --notes-file NOTES.md >/dev/null
    gh release upload "$tag" --clobber "${files[@]}"
fi
# What GitHub has must be what's here, before anyone can get it.
there=$(gh release view "$tag" --json assets --jq '.assets[] | "\(.digest | ltrimstr("sha256:"))  \(.name)"' | sort)
here=$(cd build/release && shasum -a 256 "${files[@]##*/}" | sort)
[ "$there" = "$here" ] || { echo "GitHub's files differ from these, so $tag stays a draft:"; echo "$there"; exit 1; }
# (first where the headset app updates from: its button shows as soon as the release is out)
./site.sh
gh release edit "$tag" --draft=false --latest >/dev/null
echo "$tag is out: $(gh release view "$tag" --json url --jq .url)"
