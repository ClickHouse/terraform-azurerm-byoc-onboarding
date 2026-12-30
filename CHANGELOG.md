# Changelog

All notable changes to this module are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `Microsoft.Storage/storageAccounts/queueServices/read` in the
  `ClickHouse BYOC Provisioner` role.
- Custom roles `ClickHouse BYOC Storage Data`, `ClickHouse BYOC Private Link
  Approver`, `ClickHouse BYOC Storage Control` and `ClickHouse BYOC Storage Blob
  Access`. ClickHouse assigns them to the identities it creates for each infra,
  instead of creating its own role definitions.
- With `include_iam_write_permissions = true`: the `ClickHouse BYOC Role
  Assignments` role, assigned to the service principal on the subscription with
  an ABAC condition. ClickHouse can create assignments of only a fixed set of
  roles and never to itself, and cannot delete Owner, Contributor, User Access
  Administrator or Role Based Access Control Administrator assignments.

### Changed

- `per-infra-iam` assigns `ClickHouse BYOC Storage Data` and `ClickHouse BYOC
  Private Link Approver` from the root module, and no longer creates the
  per-infra role definitions `<spoken_name>-monitoring`,
  `<spoken_name>-clickhouse-byoc` and `<spoken_name>-data-plane-mgmt-pls-reader`.
  The `byo_iam` output has 2 new attributes for these roles, which the
  `onboarding` input of `per-infra-iam` requires.
- `per-infra-iam` assigns `ClickHouse BYOC Storage Control` and `ClickHouse
  BYOC Storage Blob Access` to the `<spoken_name>-data-plane-mgmt` identity on
  the storage resource group, in place of Storage Account Contributor and
  Storage Blob Data Contributor. The identity can no longer read the storage
  account keys or create SAS tokens. The `byo_iam` output has 2 new attributes
  for these roles, which the `onboarding` input of `per-infra-iam` requires.
  Apply the root module and `per-infra-iam` at the same version.

### Removed

- `Microsoft.Storage/storageAccounts/listkeys/action` from the
  `ClickHouse BYOC Provisioner` role. ClickHouse can no longer
  read the access keys of the storage accounts.
- **Breaking:** `Microsoft.Authorization/roleDefinitions/write` and the
  unconditioned `Microsoft.Authorization/roleAssignments/write` and
  `Microsoft.Authorization/roleAssignments/delete` from the `ClickHouse BYOC
  Provisioner` role. ClickHouse can no longer create or change role definitions.
- **Breaking:** `Microsoft.ManagedIdentity/userAssignedIdentities/assign/action`
  from the `ClickHouse BYOC Provisioner` and `ClickHouse BYOC Resource Group
  Provisioner` roles. ClickHouse can no longer attach user-assigned identities
  to resources. Infras created with earlier versions keep working; see
  "Upgrading from v3" in the README.
- `Microsoft.Resources/subscriptions/resourceGroups/delete` from the
  `ClickHouse BYOC Provisioner` role. ClickHouse leaves both resource groups of
  an infra in your subscription when it deletes the infra; see "Deleting an
  infra" in the README.

## [3.1.0] - 2026-12-24

### Added

- `per-infra-iam` creates the `<spoken_name>-argocd` managed identity, which
  ClickHouse ArgoCD uses to deploy to the AKS cluster with short-lived Microsoft
  Entra tokens. The new `argocd_identity_client_id` output has its client ID.
  Apply this version before ClickHouse creates a new BYO-IAM infra.

### Changed

- The ABAC condition of the `ClickHouse BYOC Role Assignment Delegate` role
  assignment in `per-infra-iam` also lets ClickHouse assign Azure Kubernetes
  Service RBAC Cluster Admin to the `<spoken_name>-argocd` identity, in the default
  resource group of the infra. On upgrade, AzureRM provider 5.x updates this
  role assignment in place, and 3.x and 4.x replace it.

## [3.0.1] - 2026-12-15

### Fixed

- Broken links in the READMEs on the Terraform Registry (the changelog and the
  `per-infra-iam` submodule).

## [3.0.0] - 2026-12-05

First release from this repository. The resources are unchanged from v2.5.1 of
terraform-byoc-onboarding: the source address changes, the root module now declares
its provider requirements, and variable and output descriptions name the
`per-infra-iam` submodule.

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

[Unreleased]: https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/compare/v3.0.1...HEAD
[3.0.1]: https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/compare/v3.0.0...v3.0.1
[3.0.0]: https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/releases/tag/v3.0.0
