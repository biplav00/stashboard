#!/bin/zsh
# Publish a release: ./release.sh 0.2.0
# Sets VERSION, builds and self-tests, tags vX.Y.Z, pushes, and creates a GitHub release with the zipped app.
set -euo pipefail
cd "$(dirname "$0")"
V=${1:?usage: ./release.sh <version, e.g. 0.2.0>}
[[ $V =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like 1.2.3"; exit 1 }
[[ -z $(git status --porcelain) ]] || { echo "commit your changes first"; exit 1 }
git rev-parse -q --verify "refs/tags/v$V" >/dev/null && { echo "v$V already exists"; exit 1 }

echo $V > VERSION
./build.sh --test
ditto -c -k --keepParent build/Stashboard.app build/Stashboard-$V.zip
git diff --quiet VERSION || git commit -qm "chore(release): v$V" VERSION
git tag -a v$V -m "Stashboard $V"
git push origin HEAD v$V
gh release create v$V build/Stashboard-$V.zip --title "Stashboard $V" --generate-notes
