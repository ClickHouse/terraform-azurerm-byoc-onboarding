# Changelog

All notable changes to this module are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- CI checks for `terraform fmt`, `terraform validate` and TFLint, and validation of
  pull request titles against Conventional Commits.
- `versions.tf` in the root module, with the provider requirements it already had:
  Terraform `>=1.3`, `azuread` `>=2.44` and `azurerm` `>=3.0`.

### Changed

- The module moved from `modules/azure` of
  [terraform-byoc-onboarding](https://github.com/ClickHouse/terraform-byoc-onboarding)
  to the root of this repository, and `modules/azure-per-infra-iam` to
  `modules/per-infra-iam`. Use `source = "ClickHouse/byoc-onboarding/azurerm"` and
  `source = "ClickHouse/byoc-onboarding/azurerm//modules/per-infra-iam"` from the
  Terraform Registry.

## Earlier versions

Versions up to v2.5.1 were released from
[terraform-byoc-onboarding](https://github.com/ClickHouse/terraform-byoc-onboarding/releases).

[Unreleased]: https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/commits/main
