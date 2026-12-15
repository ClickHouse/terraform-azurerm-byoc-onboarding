# Agent instructions

This repository is the public Terraform module `ClickHouse/byoc-onboarding/azurerm`.
Customers apply it in their own Azure subscription to grant ClickHouse BYOC the
access it needs. The root module creates the service principal and its custom
role; `modules/per-infra-iam` creates the identities and role assignments of one
infra when the customer brings their own IAM (BYO-IAM), and takes the root
module's `byo_iam` output as its `onboarding` input.

Every change grants or removes access in customer subscriptions, so keep
permission changes minimal and spell out exactly which actions change.

## Changing the module

- The `Inputs`, `Outputs`, `Resources` and `Requirements` tables in `README.md`
  and `modules/per-infra-iam/README.md` are written by hand. Update them in the
  same pull request as the variables, outputs or resources they describe, and
  keep their descriptions in sync with `variables.tf` and `outputs.tf`.
- Link with absolute `https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/...`
  URLs in the READMEs. Relative links break on the Terraform Registry.
- When renaming or moving a resource, add a `moved` block so existing
  deployments do not destroy and recreate it.
- These are breaking changes and need a major release: removing or renaming a
  variable or output, adding a variable without a default, changing a default in
  a way that changes existing deployments, raising the minimum Terraform or
  provider version, and removing access that existing infras rely on.

## Pull requests

- Titles must be Conventional Commits (`feat: ...`, `fix(per-infra-iam): ...`).
  Allowed types: `feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`,
  `build`, `ci`, `chore`, `revert`. Mark breaking changes with `!`
  (`feat!: ...`).
- Pull requests are merged with a merge commit, so the title is what the release
  tooling reads to check the version bump.

## Changelog

- Every change that affects module users needs an entry under
  `## [Unreleased]` in `CHANGELOG.md`, in a Keep a Changelog section (`Added`,
  `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`). Write it for
  customers: name the variable, output or permission, not the implementation.
- Changes that do not affect module users (CI, tests, this file, other
  repository docs) get no entry. Apply the `skip-changelog` label to the pull
  request instead; the `Changelog updated` check fails otherwise.
- Never edit released sections or the link references at the bottom; the
  release tooling maintains them.

## Checks

CI runs these on every pull request. Run them before pushing:

```sh
terraform fmt -check -recursive
for d in . modules/*/; do terraform -chdir="$d" init -backend=false && terraform -chdir="$d" validate; done
tflint --init
tflint --recursive --config "$PWD/.tflint.hcl"
```

## Releases

- Releases are cut by a maintainer from Actions → Release with a version. It
  opens a `release/vX.Y.Z` pull request that moves `[Unreleased]` under the
  version; merging it tags the merge commit and publishes the GitHub release,
  and the Terraform Registry picks up the tag. Do not create tags, releases or
  `release/v*` branches yourself.
- Tags cannot be moved or deleted.
- After changing `.github/scripts/release.sh`, run
  `.github/scripts/release_test.sh`.
- Pin GitHub Actions by commit SHA with the version in a comment, as the
  existing workflows do.
