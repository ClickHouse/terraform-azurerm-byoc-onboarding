# ClickHouse BYOC Azure Onboarding — Per-Infra IAM

This Terraform module creates the IAM resources of one ClickHouse BYOC infrastructure (infra) in your Azure subscription. Use it for bring-your-own-IAM (BYO-IAM) onboarding. It creates the managed identities and the role assignments that ClickHouse otherwise creates when it provisions the infra. The custom roles that it assigns are created by the root onboarding module.

Use this module together with the [root onboarding module](https://registry.terraform.io/modules/ClickHouse/byoc-onboarding/azurerm/latest), applied with `include_iam_write_permissions = false`. See [Bring your own IAM](https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding#bring-your-own-iam-byo-iam) in the root module README for the permissions that ClickHouse keeps.

> **Important:** Apply this module **before** ClickHouse creates the infra. ClickHouse finds the resources by name. Do not rename them.

> **Important:** ClickHouse can add identities and permissions to this module in a new release. Always use the **latest release**. Apply the module again when ClickHouse tells you about an update. If you do not, provisioning and upgrades of the infra can fail.

## Usage

```hcl
# Declare var.tenant_id and var.subscription_id as in the root module example.

provider "azuread" {
  tenant_id = var.tenant_id
}

provider "azurerm" {
  resource_provider_registrations = "none"

  tenant_id       = var.tenant_id
  subscription_id = var.subscription_id
  features {}
}

module "clickhouse_onboarding" {
  source  = "ClickHouse/byoc-onboarding/azurerm"
  version = "<version>"

  include_iam_write_permissions = false
}

module "clickhouse_per_infra_iam" {
  source  = "ClickHouse/byoc-onboarding/azurerm//modules/per-infra-iam"
  version = "<version>"

  # Required — provided by ClickHouse
  spoken_name = "<spoken-name-provided-by-clickhouse>"
  region      = "eastus2"

  onboarding = module.clickhouse_onboarding.byo_iam

  # BYO-VPC only (include_vpc_write_permissions = false on the onboarding module)
  # vnet_resource_group_name = "<resource-group-of-your-vnet>"
}

output "data_plane_management_identity_client_id" {
  value = module.clickhouse_per_infra_iam.data_plane_management_identity_client_id
}
```

Replace `<version>` with the latest release, shown on the
[Terraform Registry](https://registry.terraform.io/modules/ClickHouse/byoc-onboarding/azurerm/latest)
and the [GitHub releases page](https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/releases).
Use the same version for both modules.

Send the `data_plane_management_identity_client_id` output to ClickHouse.

## What the module creates

The module creates the two resource groups of the infra, because the identities and the role assignment scopes are in them. ClickHouse creates all other infra resources in these resource groups.

| Identity | Role | Scope |
|----------|------|-------|
| `<spoken_name>-data-plane-mgmt` | ClickHouse BYOC Storage Control (custom, from the root module, storage accounts without account keys or SAS) | `clickhouse-cloud-<spoken_name>-storage` |
| `<spoken_name>-data-plane-mgmt` | ClickHouse BYOC Storage Blob Access (custom, from the root module, blob data access) | `clickhouse-cloud-<spoken_name>-storage` |
| `<spoken_name>-data-plane-mgmt` | Managed Identity Contributor | `clickhouse-cloud-<spoken_name>-default` |
| `<spoken_name>-data-plane-mgmt` | ClickHouse BYOC Private Link Approver (custom, from the root module) | `clickhouse-cloud-<spoken_name>-default` |
| `<spoken_name>-clickhouse-byoc` | ClickHouse BYOC Storage Data (custom, from the root module, blob data access) | `clickhouse-cloud-<spoken_name>-storage` |
| `<spoken_name>-monitoring` | ClickHouse BYOC Storage Data (custom, from the root module, blob data access) | `clickhouse-cloud-<spoken_name>-storage` |
| `<spoken_name>-tde-delegate` (only if `include_tde = true`) | None. ClickHouse assigns Key Vault Crypto User on the TDE vault | — |
| `<spoken_name>-argocd` | None. ClickHouse assigns Azure Kubernetes Service RBAC Cluster Admin on the AKS cluster | — |

All identities are in the `clickhouse-cloud-<spoken_name>-default` resource group.

The module also gives the ClickHouse service principal access to this infra only. It uses the `onboarding` input:

| Role | Scope |
|------|-------|
| ClickHouse BYOC Resource Group Provisioner | `clickhouse-cloud-<spoken_name>-default` and `clickhouse-cloud-<spoken_name>-storage` |
| ClickHouse BYOC Role Assignment Delegate, with the ABAC condition | `clickhouse-cloud-<spoken_name>-default` |
| ClickHouse BYOC Network User (only if `vnet_resource_group_name` is set) | `vnet_resource_group_name` |

See [Resource group scope](https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding#resource-group-scope) in the root module README for the subscription-level actions that the onboarding module keeps.

The module does not create these resources, because they depend on resources that ClickHouse creates during provisioning:

- The federated identity credentials on the identities. Their issuer is the OIDC issuer of the AKS cluster, or of the ClickHouse management cluster.
- The Entra application and service principal of the AKS cluster, and its Network Contributor role assignment.
- The Azure Kubernetes Service Cluster Admin Role assignment of `<spoken_name>-data-plane-mgmt` on the AKS cluster.
- The Azure Kubernetes Service RBAC Cluster Admin role assignment of `<spoken_name>-argocd` on the AKS cluster.
- The Key Vault Crypto User role assignments on the TDE and named-collections key vaults.

## ArgoCD identity

ClickHouse deploys the BYOC software to the AKS cluster with ArgoCD, which runs in the ClickHouse management cluster. ArgoCD signs in to the AKS cluster as the `<spoken_name>-argocd` identity with short-lived Microsoft Entra tokens, through 2 federated identity credentials that ClickHouse adds. You do not send any value of this identity to ClickHouse.

The identity has no permissions until ClickHouse creates the AKS cluster and assigns it Azure Kubernetes Service RBAC Cluster Admin on that cluster. This role gives full access to the Kubernetes API of the cluster, and no access to other Azure resources.

> **Important:** The identity must exist before ClickHouse creates the infra. If it does not, the infra does not become ready.

If you applied an earlier version of this module, the next plan adds the identity and changes the ABAC condition of the ClickHouse BYOC Role Assignment Delegate role assignment. AzureRM provider 5.x updates the role assignment in place. AzureRM provider 3.x and 4.x replace it, and ClickHouse cannot create or delete role assignments in the infra's default resource group until the replacement is complete. No other role assignment changes.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| spoken_name | The spoken name of the BYOC infra, provided by ClickHouse | string | n/a | yes |
| region | The Azure region (location) of the BYOC infra, for example `eastus2` | string | n/a | yes |
| onboarding | The `byo_iam` output of the root onboarding module | object | n/a | yes |
| vnet_resource_group_name | BYO-VPC only. The resource group of your virtual network. Requires `include_vpc_write_permissions = false` on the onboarding module | string | `null` | no |
| include_tde | Whether to create the delegate identity for Transparent Data Encryption (TDE). Set to `true` before you enable TDE for the infra, together with `include_tde_permissions` on the onboarding module | bool | `false` | no |
| tags | Tags to add to every resource that this module creates | map(string) | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| data_plane_management_identity_client_id | Client ID of the data-plane-mgmt identity. Send it to ClickHouse |
| clickhouse_identity_client_id | Client ID of the identity of the ClickHouse pods |
| monitoring_identity_client_id | Client ID of the monitoring identity |
| argocd_identity_client_id | Client ID of the ArgoCD identity |
| tde_delegate_identity_client_id | Client ID of the TDE delegate identity, or `null` when `include_tde` is `false` |
| default_resource_group_name | Name of the default resource group of the infra |
| storage_resource_group_name | Name of the storage resource group of the infra |

## Requirements

| Name | Version |
|------|---------|
| Terraform | `>= 1.3` |
| AzureRM provider (`hashicorp/azurerm`) | `>= 3.0` |
