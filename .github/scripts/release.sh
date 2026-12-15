#!/usr/bin/env bash
# Release helpers for the Release and Publish release workflows. They also run
# locally from a checkout of main.
#
#   release.sh prepare VERSION
#     Check that VERSION can be released from HEAD, move the [Unreleased]
#     section of CHANGELOG.md under a VERSION heading, and print the release
#     pull request body.
#
#   release.sh publish VERSION
#     Check that HEAD is the merged release of VERSION and print its release
#     notes (the VERSION section of CHANGELOG.md).
#
# Errors and warnings go to stderr as GitHub Actions annotations. The
# repository (owner/name) comes from GITHUB_REPOSITORY, or from the origin
# remote when unset.
set -euo pipefail

changelog=CHANGELOG.md
warnings=()

die() {
  echo "::error::$*" >&2
  exit 1
}

warn() {
  echo "::warning::$*" >&2
  warnings+=("$*")
}

usage() {
  die "usage: release.sh prepare|publish VERSION"
}

# Strips an optional leading "v" and rejects anything but MAJOR.MINOR.PATCH.
parse_version() {
  local v=${1#v}
  [[ $v =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die "'$1' is not a MAJOR.MINOR.PATCH version"
  echo "$v"
}

# Succeeds if version $1 is strictly greater than version $2.
version_gt() {
  local -a a b
  local i
  IFS=. read -ra a <<<"$1"
  IFS=. read -ra b <<<"$2"
  for i in 0 1 2; do
    if ((a[i] != b[i])); then
      ((a[i] > b[i]))
      return
    fi
  done
  return 1
}

repository() {
  if [[ -n ${GITHUB_REPOSITORY:-} ]]; then
    echo "$GITHUB_REPOSITORY"
    return
  fi
  local url
  url=$(git remote get-url origin) || die "no origin remote"
  [[ $url =~ github\.com[:/]([^/]+/[^/]+)$ ]] ||
    die "cannot tell the repository from origin '$url'; set GITHUB_REPOSITORY"
  echo "${BASH_REMATCH[1]%.git}"
}

# The highest vMAJOR.MINOR.PATCH tag, or nothing.
latest_tag() {
  git tag -l 'v*' --sort=-v:refname |
    { grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true; } |
    sed -n 1p
}

# Succeeds if origin has the ref, fails if it does not, and stops on any other
# error, so an unreachable remote never reads as "tag does not exist".
remote_has() {
  local rc=0
  git ls-remote --exit-code origin "$1" >/dev/null || rc=$?
  case $rc in
    0) return 0 ;;
    2) return 1 ;;
    *) die "could not query origin for $1" ;;
  esac
}

has_heading() {
  awk -v h="## [$1]" 'index($0, h) == 1 { found = 1 } END { exit !found }' "$changelog"
}

# The lines of the "## [NAME]" section of CHANGELOG.md, without its heading.
section() {
  awk -v h="## [$1]" 'index($0, h) == 1 { s = 1; next } s && /^## / { exit } s' "$changelog"
}

has_text() {
  grep -q '[^[:space:]]' <<<"$1"
}

trim_blank_lines() {
  awk 'NF { for (; n > 0; n--) print ""; print; started = 1; next } started { n++ }'
}

# The pull request title behind each first-parent commit in the range: GitHub
# puts it on the first body line of a merge commit and in the subject of a
# squash commit.
merged_titles() {
  local sha subject
  while read -r sha; do
    subject=$(git log -1 --format=%s "$sha")
    if [[ $subject == "Merge pull request #"* ]]; then
      git log -1 --format=%b "$sha" | awk 'NF && !done { print; done = 1 }'
    else
      echo "$subject"
    fi
  done < <(git rev-list --first-parent "$1")
}

# Warns when the bump from $1 to $2 looks too small for what was merged.
check_bump() {
  local prev=$1 version=$2 bump title titles=()
  local -a p v
  IFS=. read -ra p <<<"${prev#v}"
  IFS=. read -ra v <<<"$version"
  if ((v[0] > p[0])); then
    bump="major"
  elif ((v[1] > p[1])); then
    bump="minor"
  else
    bump="patch"
  fi

  while IFS= read -r title; do
    if [[ -n $title ]]; then
      titles+=("$title")
    fi
  done < <(merged_titles "$prev..HEAD")

  if ((${#titles[@]} == 0)); then
    warn "nothing was merged since $prev"
    return
  fi

  if [[ $bump != major ]]; then
    for title in "${titles[@]}"; do
      if [[ $title =~ ^[a-z]+(\([^\)]*\))?!: ]]; then
        warn "'$title' is a breaking change, but v$version is a $bump release"
      fi
    done
    if grep -q '^BREAKING[ -]CHANGE:' < <(git log --format=%B "$prev..HEAD"); then
      warn "a commit since $prev has a BREAKING CHANGE footer, but v$version is a $bump release"
    fi
  fi

  if [[ $bump == patch ]]; then
    for title in "${titles[@]}"; do
      if [[ $title =~ ^feat(\([^\)]*\))?: ]]; then
        warn "'$title' adds a feature, but v$version is a patch release"
      fi
    done
  fi
}

prepare() {
  local version repo prev url link pr warning
  version=$(parse_version "$1")
  repo=$(repository)

  git fetch -q --tags origin || die "could not fetch tags from origin"
  prev=$(latest_tag)
  [[ -n $prev ]] || die "no vMAJOR.MINOR.PATCH tag found to release after"
  version_gt "$version" "${prev#v}" ||
    die "v$version is not greater than the latest release $prev"
  if remote_has "refs/tags/v$version"; then
    die "tag v$version already exists on origin"
  fi
  if remote_has "refs/heads/release/v$version"; then
    pr=$(gh pr list --repo "$repo" --head "release/v$version" --state open \
      --json url --jq '.[0].url // empty' 2>/dev/null || true)
    die "branch release/v$version already exists on origin${pr:+ (pull request $pr)}; close it and delete the branch first"
  fi

  [[ -f $changelog ]] || die "$changelog not found"
  [[ $(grep -c '^## \[Unreleased\]$' "$changelog" || true) == 1 ]] ||
    die "$changelog must have exactly one '## [Unreleased]' heading"
  if has_heading "$version"; then
    die "$changelog already has a '## [$version]' section"
  fi
  has_text "$(section Unreleased)" ||
    die "[Unreleased] in $changelog is empty; there is nothing to release"
  url="https://github.com/$repo"
  link="[Unreleased]: $url/compare/$prev...HEAD"
  grep -qxF -- "$link" "$changelog" ||
    die "$changelog has no '$link' line to update"

  check_bump "$prev" "$version"

  awk -v heading="## [$version] - $(date -u +%Y-%m-%d)" \
    -v old_link="$link" \
    -v new_link="[Unreleased]: $url/compare/v$version...HEAD" \
    -v version_link="[$version]: $url/compare/$prev...v$version" '
      $0 == "## [Unreleased]" { print; print ""; print heading; next }
      $0 == old_link { print new_link; print version_link; next }
      { print }
    ' "$changelog" >"$changelog.tmp"
  mv "$changelog.tmp" "$changelog"

  echo "Release \`v$version\`, started by @${GITHUB_ACTOR:-$(git config user.name || echo unknown)}."
  echo
  echo "Merging this pull request tags the merge commit \`v$version\`, publishes the GitHub release, and the Terraform Registry picks it up. The release notes are the changelog section below."
  if ((${#warnings[@]})); then
    echo
    echo "> [!WARNING]"
    for warning in "${warnings[@]}"; do
      echo "> - $warning"
    done
  fi
  echo
  echo "## v$version"
  echo
  section "$version" | trim_blank_lines
}

publish() {
  local version prev first notes
  version=$(parse_version "$1")

  git fetch -q --tags origin || die "could not fetch tags from origin"
  prev=$(latest_tag)
  [[ -n $prev ]] || die "no vMAJOR.MINOR.PATCH tag found to release after"
  version_gt "$version" "${prev#v}" ||
    die "v$version is not greater than the latest release $prev"
  if remote_has "refs/tags/v$version"; then
    die "tag v$version already exists on origin"
  fi

  [[ -f $changelog ]] || die "$changelog not found"
  first=$(awk '/^## \[Unreleased\]$/ { s = 1; next } s && /^## / { print; exit }' "$changelog")
  [[ $first == "## [$version] - "* ]] ||
    die "the first section after [Unreleased] in $changelog is '${first:-none}', expected '## [$version] - YYYY-MM-DD'"
  notes=$(section "$version" | trim_blank_lines)
  has_text "$notes" || die "the [$version] section of $changelog is empty"
  if has_text "$(section Unreleased)"; then
    warn "[Unreleased] is not empty in the merged commit; those entries are not part of v$version"
  fi

  printf '%s\n' "$notes"
}

[[ $# == 2 ]] || usage
cd "$(git rev-parse --show-toplevel)"
case $1 in
  prepare) prepare "$2" ;;
  publish) publish "$2" ;;
  *) usage ;;
esac
