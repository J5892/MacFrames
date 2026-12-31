#!/bin/bash
# site.sh: puts build/repo.tar (from headset/flatpak.sh) on the project's GitHub Pages, where the headset app
# gets its updates from (headset/update.h). Files of older versions stay, for whoever is downloading just then.
# release.sh runs it. It returns when the new version can be had there.
set -euo pipefail
cd "$(dirname "$0")"
PATH=$PATH:/opt/homebrew/bin:/usr/local/bin
site=https://j5892.github.io/MacFrames origin=$(git remote get-url origin) work=$(mktemp -d)
name=$(git log -1 --format=%an) mail=$(git log -1 --format=%ae)
trap 'rm -rf "$work"' EXIT
if git ls-remote --exit-code origin refs/heads/gh-pages >/dev/null; then git clone -q --depth 1 --branch gh-pages "$origin" "$work/site"
else git init -q -b gh-pages "$work/site"; git -C "$work/site" remote add origin "$origin"; fi
tar xf build/repo.tar -C "$work"
rm -rf "$work/repo/tmp"; mkdir -p "$work/site/repo"
cp -R "$work/repo/." "$work/site/repo/"
touch "$work/site/.nojekyll"
echo '<!doctype html><meta charset="utf-8"><title>MacFrames</title><meta http-equiv="refresh" content="0; url=https://github.com/J5892/MacFrames"><p><a href="https://github.com/J5892/MacFrames">MacFrames is on GitHub</a>.' > "$work/site/index.html"
cd "$work/site"; git add -A
if ! git diff --cached --quiet; then
    git -c user.name="$name" -c user.email="$mail" commit -q -m "The headset app $(plutil -extract CFBundleShortVersionString raw "$OLDPWD/Info.plist")"
    git push -q origin gh-pages
fi
gh api repos/J5892/MacFrames/pages >/dev/null 2>&1 || gh api -X POST repos/J5892/MacFrames/pages -f 'source[branch]=gh-pages' -f 'source[path]=/' >/dev/null 2>&1 || true   # (GitHub may have done it itself, for a branch of that name)
for _ in $(seq 60); do
    curl -fsS -m 10 "$site/repo/summary?$RANDOM" 2>/dev/null | cmp -s - repo/summary && { echo "The headset app's updates are at $site/repo/"; exit; }
    sleep 5
done
echo "$site/repo/ doesn't have the new version yet. Look at the repository's Pages settings, then run this again."; exit 1
