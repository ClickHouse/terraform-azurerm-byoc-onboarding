#!/usr/bin/env bash
# Tests for release.sh. Runs offline against throwaway clones of a local
# origin seeded with this repository's CHANGELOG.md:
#
#   .github/scripts/release_test.sh
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script=$here/release.sh
changelog_src=$(git -C "$here" rev-parse --show-toplevel)/CHANGELOG.md
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.com
export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.com
export GITHUB_ACTOR=tester

# release.sh only uses gh for a best-effort lookup; keep the tests offline.
mkdir "$tmp/bin"
printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

unreleased_link=$(grep '^\[Unreleased\]: ' "$changelog_src")
GITHUB_REPOSITORY=$(sed -E 's|^\[Unreleased\]: https://github.com/([^/]+/[^/]+)/compare/.*|\1|' <<<"$unreleased_link")
prev=$(sed -E 's|.*/compare/(v[0-9.]+)\.\.\.HEAD$|\1|' <<<"$unreleased_link")
export GITHUB_REPOSITORY
IFS=. read -r major minor patch <<<"${prev#v}"
next_patch="$major.$minor.$((patch + 1))"
next_minor="$major.$((minor + 1)).0"
next_major="$((major + 1)).0.0"
today=$(date -u +%Y-%m-%d)
work=$tmp/work
failures=0

pass() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

# Adds a line under "## [Unreleased]" in CHANGELOG.md.
add_entry() {
  awk -v entry="$1" '{ print } $0 == "## [Unreleased]" { print ""; print entry }' CHANGELOG.md >CHANGELOG.md.tmp
  mv CHANGELOG.md.tmp CHANGELOG.md
}

# A clone whose origin has $prev tagged on this repository's CHANGELOG.md.
# With a title, a pull request with that title and a changelog entry is then
# merged into main; "squash:" in front of the title squash-merges it instead.
setup() {
  local title=${1:-} body=${2:-}
  rm -rf "$tmp/origin.git" "$work"
  git init -q --bare -b main "$tmp/origin.git"
  git init -q -b main "$work"
  cd "$work"
  git remote add origin "$tmp/origin.git"
  awk '$0 == "## [Unreleased]" { print; print ""; s = 1; next } s && /^## / { s = 0 } !s' \
    "$changelog_src" >CHANGELOG.md
  git add CHANGELOG.md
  git commit -qm "chore(release): $prev"
  git tag "$prev"

  if [[ -n $title ]]; then
    if [[ $title == squash:* ]]; then
      add_entry "- ${title#squash:}"
      git commit -qam "${title#squash:} (#2)" ${body:+-m "$body"}
    else
      git switch -qc feature
      add_entry "- $title"
      git commit -qam "$title" ${body:+-m "$body"}
      git switch -q main
      git merge -q --no-ff feature -m "Merge pull request #1 from example/feature" -m "$title"
    fi
  fi
  git push -q origin main "$prev"
}

release() {
  (cd "$work" && "$script" "$@") >"$tmp/out" 2>"$tmp/err"
}

expect_ok() {
  local name=$1
  shift
  if release "$@"; then
    pass "$name"
  else
    fail "$name: $(cat "$tmp/err")"
  fi
}

expect_fail() {
  local name=$1 message=$2
  shift 2
  if release "$@"; then
    fail "$name: succeeded"
  elif grep -qF -- "$message" "$tmp/err"; then
    pass "$name"
  else
    fail "$name: expected '$message', got: $(cat "$tmp/err")"
  fi
}

expect_warning() {
  local name=$1 message=$2
  if grep -qF -- "$message" < <(grep '^::warning::' "$tmp/err"); then
    pass "$name"
  else
    fail "$name: expected warning '$message', got: $(cat "$tmp/err")"
  fi
}

expect_no_warnings() {
  if grep -q '::warning::' "$tmp/err"; then
    fail "$1: unexpected warnings: $(cat "$tmp/err")"
  else
    pass "$1"
  fi
}

# --- prepare ---

setup "feat: add a thing"
expect_ok "prepare: minor release" prepare "$next_minor"
expect_no_warnings "prepare: feat in a minor release does not warn"
if [[ $(awk '$0 == "## [Unreleased]" { getline; a = $0; getline; print a "|" $0; exit }' "$work/CHANGELOG.md") == "|## [$next_minor] - $today" ]]; then
  pass "prepare: version heading follows [Unreleased]"
else
  fail "prepare: version heading follows [Unreleased]: $(sed -n '/^## \[Unreleased\]/,+3p' "$work/CHANGELOG.md")"
fi
url="https://github.com/$GITHUB_REPOSITORY"
if grep -qxF "[Unreleased]: $url/compare/v$next_minor...HEAD" "$work/CHANGELOG.md" &&
  grep -qxF "[$next_minor]: $url/compare/$prev...v$next_minor" "$work/CHANGELOG.md" &&
  ! grep -qxF "$unreleased_link" "$work/CHANGELOG.md"; then
  pass "prepare: link references updated"
else
  fail "prepare: link references updated: $(tail -4 "$work/CHANGELOG.md")"
fi
if [[ $(awk '$0 == "## [Unreleased]" { s = 1; next } s && /^## / { exit } s && NF' "$work/CHANGELOG.md") == "" ]]; then
  pass "prepare: [Unreleased] is left empty"
else
  fail "prepare: [Unreleased] is left empty"
fi
if grep -qxF "## v$next_minor" "$tmp/out" && grep -qxF -- "- feat: add a thing" "$tmp/out" &&
  grep -qF "started by @tester" "$tmp/out"; then
  pass "prepare: pull request body"
else
  fail "prepare: pull request body: $(cat "$tmp/out")"
fi

git -C "$work" commit -qam "chore(release): v$next_minor"
expect_ok "publish: merged release" publish "$next_minor"
if [[ $(cat "$tmp/out") == "- feat: add a thing" ]]; then
  pass "publish: notes are the version section"
else
  fail "publish: notes are the version section: $(cat "$tmp/out")"
fi
expect_no_warnings "publish: no warnings"
expect_fail "publish: wrong version" "expected '## [$next_patch] - YYYY-MM-DD'" publish "$next_patch"

(cd "$work" && add_entry "- fix: later" && git commit -qam "fix: later")
expect_ok "publish: later [Unreleased] entries" publish "$next_minor"
expect_warning "publish: warns about later [Unreleased] entries" "[Unreleased] is not empty"

git -C "$work" tag "v$next_minor"
git -C "$work" push -q origin "v$next_minor"
expect_fail "publish: already released" "v$next_minor is not greater than the latest release v$next_minor" publish "$next_minor"

setup "feat: add a thing"
expect_ok "prepare: leading v" prepare "v$next_minor"

setup "feat: add a thing"
expect_fail "prepare: malformed version" "is not a MAJOR.MINOR.PATCH version" prepare "${major}.${minor}"
expect_fail "prepare: pre-release version" "is not a MAJOR.MINOR.PATCH version" prepare "$next_minor-rc1"
expect_fail "prepare: not greater than latest" "is not greater than the latest release $prev" prepare "${prev#v}"

git -C "$work" tag "v$next_minor"
git -C "$work" push -q origin "v$next_minor"
git -C "$work" tag -d "v$next_minor" >/dev/null
expect_fail "prepare: tag on origin only" "v$next_minor is not greater than the latest release v$next_minor" prepare "$next_minor"

setup "feat: add a thing"
git -C "$work" push -q origin "main:refs/heads/release/v$next_minor"
expect_fail "prepare: release branch exists" "branch release/v$next_minor already exists on origin" prepare "$next_minor"

setup
expect_fail "prepare: empty [Unreleased]" "[Unreleased] in CHANGELOG.md is empty" prepare "$next_minor"

setup "feat: add a thing"
(cd "$work" && grep -v '^\[Unreleased\]: ' CHANGELOG.md >x && mv x CHANGELOG.md && git commit -qam "drop link")
expect_fail "prepare: missing link line" "has no '$unreleased_link' line" prepare "$next_minor"

setup "feat: add a thing"
expect_ok "prepare: feat in a patch release" prepare "$next_patch"
expect_warning "prepare: warns about feat in a patch release" "'feat: add a thing' adds a feature, but v$next_patch is a patch release"
if grep -qxF "> [!WARNING]" "$tmp/out"; then
  pass "prepare: warnings are in the pull request body"
else
  fail "prepare: warnings are in the pull request body: $(cat "$tmp/out")"
fi

setup "squash:feat(aws): add a thing"
expect_ok "prepare: squash-merged feat in a patch release" prepare "$next_patch"
expect_warning "prepare: reads squash commit subjects" "'feat(aws): add a thing (#2)' adds a feature"

setup "fix: repair a thing"
expect_ok "prepare: fix in a patch release" prepare "$next_patch"
expect_no_warnings "prepare: fix in a patch release does not warn"

setup "feat!: drop a thing"
expect_ok "prepare: breaking title in a minor release" prepare "$next_minor"
expect_warning "prepare: warns about breaking title" "'feat!: drop a thing' is a breaking change, but v$next_minor is a minor release"

setup "feat!: drop a thing"
expect_ok "prepare: breaking title in a major release" prepare "$next_major"
expect_no_warnings "prepare: breaking title in a major release does not warn"

setup "feat: drop a thing" "BREAKING CHANGE: the thing is gone"
expect_ok "prepare: breaking footer in a minor release" prepare "$next_minor"
expect_warning "prepare: warns about breaking footer" "has a BREAKING CHANGE footer, but v$next_minor is a minor release"

echo
if ((failures)); then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
