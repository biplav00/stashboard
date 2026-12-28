#!/bin/zsh
# Does what .github/workflows/release.yml does, on this Mac, for when GitHub Actions can't.
#   scripts/release-local.sh              release, or finish a release whose build never ran
#   scripts/release-local.sh --dry-run    show what would be released; changes nothing
#   scripts/release-local.sh --build-only build the current commit as a local version; publishes nothing
# Builds run in a temporary clone, so your branch and uncommitted changes are neither touched nor included.
set -euo pipefail
cd "$(dirname "$0")/.."

# --- This repo. Keep in step with release.yml. ---
REPO=biplav00/stashboard
BRANCH=main
RELEASE_PR_HEAD=release-please--branches--main--components--stashboard
MERGE=--merge
PUBLIC_REPO=biplav00/releases   # empty: no public copy
PUBLIC_TAG=stashboard
APP_NAME=Stashboard
version_at() { git show "$1:version.txt"; }
file_name() { echo "Stashboard-$1.dmg"; }
# Runs in the clone with $VERSION set. Leaves the file at build/<file_name>.
build_app() { ./build.sh --test --dmg; }
# --- End of repo settings. ---

die() { echo "error: $*" >&2; exit 1; }
confirm() {
  local reply
  read -r "reply?$1 [y/N] " || reply=
  [[ $reply == [yY]* ]] || die "stopped"
}
rp() { npx -y release-please@17 "$@" --repo-url="$REPO" --target-branch="$BRANCH" --token="$(gh auth token)"; }
# has <newline-separated list> <item>
has() { [[ $'\n'$1$'\n' == *$'\n'"$2"$'\n'* ]]; }

# build <commit> <version>: sets $file
build() {
  local src
  src=$(mktemp -d)/src   # left for macOS to clean up
  git clone -q --no-checkout . "$src"
  git -C "$src" checkout -q --detach "$(git rev-parse "$1^{commit}")"
  export VERSION=$2
  (cd "$src"; build_app)
  file=$PWD/build/$(file_name "$2")
  mkdir -p build
  cp "$src/build/${file:t}" "$file"
  [[ -s $file ]] || die "the build made no file"
}

# load_release <tag>: sets $released and $assets. Lists first, so a network error is not read as "no release".
load_release() {
  local tags
  tags=$(gh release list -R "$REPO" -L 100 --json tagName -q '.[].tagName')
  released=no assets=
  if has "$tags" "$1"; then
    released=yes
    assets=$(gh release view "$1" -R "$REPO" --json assets -q '.assets[].name')
  fi
}

case ${1:-} in
  --build-only)
    [[ -z $(git status --porcelain) ]] || echo "note: uncommitted changes are not in this build"
    build HEAD "$(version_at HEAD)-local.$(git rev-parse --short HEAD)"
    echo "Built $file (not published)"
    exit 0 ;;
  ''|--dry-run) ;;
  *) die "unknown option $1" ;;
esac

git fetch -q --tags origin "$BRANCH"
version=$(version_at "origin/$BRANCH")
load_release "v$version"

if has "$assets" "$(file_name "$version")"; then
  # The current version is complete, so look for a new one.
  if [[ ${1:-} == --dry-run ]]; then
    rp release-pr --dry-run
    exit 0
  fi
  rp release-pr
  pr=$(gh pr list -R "$REPO" --head "$RELEASE_PR_HEAD" --state open --json number -q '.[0].number // empty')
  [[ -n $pr ]] || { echo "v$version is the latest release and there is nothing new to release"; exit 0; }
  gh pr view "$pr" -R "$REPO" --json title,body,url -q '.title, .url, .body'
  confirm "Merge release PR #$pr into $BRANCH?"
  gh pr merge "$pr" -R "$REPO" "$MERGE"
  sha=$(gh pr view "$pr" -R "$REPO" --json mergeCommit -q .mergeCommit.oid)
  git fetch -q --tags origin "$BRANCH"
  version=$(version_at "$sha")
else
  echo "v$version is unfinished: $(file_name "$version") is missing (GitHub release exists: $released)"
  [[ ${1:-} != --dry-run ]] || exit 0
  if [[ $released == yes ]]; then
    sha=$(git rev-parse "v$version^{commit}")
  else
    sha=$(gh pr list -R "$REPO" --head "$RELEASE_PR_HEAD" --state merged -L 1 --json mergeCommit -q '.[0].mergeCommit.oid // empty')
    [[ -n $sha && $(version_at "$sha") == "$version" ]] || die "found no merged release PR for v$version"
  fi
fi

tag=v$version
build "$sha" "$version"
echo "Built $file"
confirm "Publish ${file:t} as $tag${PUBLIC_REPO:+ and in $PUBLIC_REPO}?"

# Actions may have tagged it in the meantime.
load_release "$tag"
[[ $released == yes ]] || rp github-release
git fetch -q --tags origin "$BRANCH"
[[ $(git rev-parse "$tag^{commit}") == "$sha" ]] || die "$tag is not the commit that was built; nothing uploaded"
gh release upload "$tag" "$file" -R "$REPO" --clobber

if [[ -n $PUBLIC_REPO ]]; then
  title="$APP_NAME $version"
  tags=$(gh release list -R "$PUBLIC_REPO" -L 100 --json tagName -q '.[].tagName')
  if has "$tags" "$PUBLIC_TAG"; then
    # The new file goes up before the old one is removed, so there is always one to download.
    gh release upload "$PUBLIC_TAG" "$file" -R "$PUBLIC_REPO" --clobber
    gh release edit "$PUBLIC_TAG" -R "$PUBLIC_REPO" --title "$title"
    assets=$(gh release view "$PUBLIC_TAG" -R "$PUBLIC_REPO" --json assets -q '.assets[].name')
    for old in ${(f)assets}; do
      [[ $old == "${file:t}" ]] || gh release delete-asset "$PUBLIC_TAG" "$old" -R "$PUBLIC_REPO" --yes
    done
  else
    gh release create "$PUBLIC_TAG" "$file" -R "$PUBLIC_REPO" --latest=false --title "$title" --notes "Latest build of $APP_NAME."
  fi
fi
echo "Released $tag: https://github.com/$REPO/releases/tag/$tag"
