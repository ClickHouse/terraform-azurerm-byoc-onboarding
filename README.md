# ClickHouse BYOC Azure Onboarding Terraform Module

[![Lint](https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/actions/workflows/lint.yaml/badge.svg)](https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/actions/workflows/lint.yaml)

This repository contains a Terraform module to bootstrap a BYOC Azure tenant and subscription for ClickHouse Cloud. For bring-your-own-IAM onboarding, the [`per-infra-iam`](https://registry.terraform.io/modules/ClickHouse/byoc-onboarding/azurerm/latest/submodules/per-infra-iam) submodule creates the IAM resources of each BYOC infrastructure (infra).

In accordance with Azure guidance for cross-tenant authentication, the module provisions the multitenant application as an Enterprise Application (service principal) in the target tenant and assigns it the required permissions scoped to the target subscription. This allows the ClickHouse provisioner to create Azure resources in the target subscription.

## Usage

```hcl
terraform {
  required_providers {
    azuread = {
      source = "hashicorp/azuread"
    }
    azurerm = {
      source = "hashicorp/azurerm"
    }
  }
}

variable "tenant_id" {
  type        = string
  description = "The Azure tenant ID"
}

variable "subscription_id" {
  type        = string
  description = "The Azure subscription ID to onboard"
}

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
}

output "tenant_id" {
  value = module.clickhouse_onboarding.tenant_id
}

output "subscription_id" {
  value = module.clickhouse_onboarding.subscription_id
}

output "service_principal_client_id" {
  value = module.clickhouse_onboarding.service_principal_client_id
}
```

Replace `<version>` with the latest release, shown on the
[Terraform Registry](https://registry.terraform.io/modules/ClickHouse/byoc-onboarding/azurerm/latest)
and the [GitHub releases page](https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/releases).

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| environment | (Optional) Environment. Default is `production`. The other values are reserved for internal use | string | `production` | no |
| include_vpc_write_permissions | (Optional) Whether to let ClickHouse create and delete the virtual network, its subnets and the NAT egress path (public IPs and NAT gateways). Set to `false` when you bring your own virtual network (BYO-VPC); ClickHouse then only reads it and joins its subnets | bool | `true` | no |
| include_iam_write_permissions | (Optional) Whether to let ClickHouse create and delete the per-infra managed identities and assign them a fixed set of roles, limited by an ABAC condition. See *Role assignments ClickHouse can make* below. Set to `false` when you bring your own IAM (BYO-IAM). See *Bring your own IAM (BYO-IAM)* below | bool | `true` | no |
| include_tde_permissions | (Optional) Whether to let ClickHouse provision the shared resources for Transparent Data Encryption (TDE) in this subscription: one TDE delegate managed identity and one default Key Vault and RSA key (KEK) per infra. Grants no vault/key delete or purge and no cryptographic use of the keys — ClickHouse can never destroy or use your key material with this role. Set to `true` before enabling TDE for an infra | bool | `false` | no |

## Bring your own virtual network (BYO-VNet)

If you pre-create and manage the virtual network yourself, set `include_vpc_write_permissions = false`. ClickHouse then does **not** get permissions to create, delete, or modify the network topology (the virtual network, its subnets, and the NAT egress path — public IPs and NAT gateways), but keeps read access to it and `Microsoft.Network/virtualNetworks/subnets/join/action` so AKS can join your subnets. ClickHouse still creates and manages the resources it owns inside your network — the AKS cluster, and the Private Link Service that fronts it — so PrivateLink and load balancers keep working. (Under BYO-IAM, this read-and-join access is the `ClickHouse BYOC Network User` role, assigned by [`per-infra-iam`](https://registry.terraform.io/modules/ClickHouse/byoc-onboarding/azurerm/latest/submodules/per-infra-iam) on your virtual network's resource group — see *Bring your own IAM (BYO-IAM)* below.)

```hcl
module "clickhouse_onboarding" {
  source                        = "ClickHouse/byoc-onboarding/azurerm"
  version                       = "<version>"
  include_vpc_write_permissions = false
}
```

### The subnets you create

Create one virtual network with the subnets below. ClickHouse validates their shape up front (a preflight check) and fails fast with the specific reason if one is wrong, so it is worth getting these exactly right before you hand them over.

| Subnet | Minimum size | Delegation | Also required |
|--------|--------------|------------|---------------|
| **node** | `/27` (a /27 or larger range, e.g. /24 — a /28 is too small) | **none** | The AKS egress path for your `outboundType` — see below. |
| **pod** | `/25` | `Microsoft.ContainerService/managedClusters` | Azure CNI gives every pod a real VNet IP, so size this for your target pod count. |
| **apiserver** (optional, for a private API server) | `/28` | `Microsoft.ContainerService/managedClusters` | Used only for [API Server VNet Integration](https://learn.microsoft.com/en-us/azure/aks/api-server-vnet-integration); nothing else joins it. |
| **privatelink** (optional, for PrivateLink) | `/28` | **none** | `privateLinkServiceNetworkPolicies = Disabled`, so the istio-ingress Private Link Service can be created. |

All subnets must belong to the virtual network you bring. Sizes are minimums — larger ranges are fine and recommended for the node and pod subnets.

### Egress (`outboundType`)

Unlike EKS and GKE, AKS needs its egress mode stated explicitly, so you choose how the nodes reach the internet and prepare the node subnet to match:

- **`userAssignedNATGateway`** (the default when you set nothing): attach a **NAT gateway** to the node subnet. Create a Standard public IP and a NAT gateway (zone-redundant is recommended), and associate the NAT gateway with the node subnet.
- **`userDefinedRouting`**: attach a **route table** to the node subnet with a `0.0.0.0/0` route to your firewall or NVA (for example Azure Firewall). Use this when all egress must go through your own inspection point.

### AKS service CIDR

The AKS service CIDR (the in-cluster `ClusterIP` range, default `10.0.0.0/16`) **must not overlap** your virtual network or any of its subnets, or in-cluster service IPs collide with pod and node IPs. If your network uses `10.0.0.0/16`, set a non-overlapping service CIDR when you create the infra.

### Handing the network to ClickHouse

When you create the BYOC infra, give ClickHouse the virtual network resource ID and the subnet resource IDs (node, pod, and — if used — API-server and PrivateLink), your `outboundType`, and a non-overlapping service CIDR. ClickHouse observes the network at those IDs instead of creating one.

## Role assignments ClickHouse can make

With the default `include_iam_write_permissions = true`, ClickHouse creates a few managed identities for each infra and assigns them roles on the infra's resource groups, AKS cluster and key vaults. ClickHouse cannot create or change role definitions. The custom roles that ClickHouse assigns are created by this module:

| Custom role | Permissions | Assigned by ClickHouse to |
|-------------|-------------|---------------------------|
| ClickHouse BYOC Storage Data | Read and write blobs in containers | The monitoring and ClickHouse pod identities, on the infra's storage resource group. With BYO-IAM, `per-infra-iam` assigns it |
| ClickHouse BYOC Private Link Approver | Read Private Link Services and approve their private endpoint connections | The data-plane-mgmt identity, on the infra's default resource group. With BYO-IAM, `per-infra-iam` assigns it |
| ClickHouse BYOC Storage Control | Manage storage accounts, without account keys, SAS or local users | The data-plane-mgmt identity, on the infra's storage resource group. With BYO-IAM, `per-infra-iam` assigns it |
| ClickHouse BYOC Storage Blob Access | Read, write and delete blobs | The data-plane-mgmt identity, on the infra's storage resource group. With BYO-IAM, `per-infra-iam` assigns it |

The role assignment rights are in a separate role, `ClickHouse BYOC Role Assignments`. Its assignment to the ClickHouse service principal has an [ABAC condition](https://learn.microsoft.com/en-us/azure/role-based-access-control/delegate-role-assignments-overview):

- **Create:** only the 4 custom roles above and these built-in roles. Never to the ClickHouse service principal itself:
  - Network Contributor
  - Azure Kubernetes Service Cluster Admin Role
  - Azure Kubernetes Service Cluster User Role
  - Azure Kubernetes Service RBAC Cluster Admin
  - Storage Account Contributor
  - Storage Blob Data Contributor
  - Managed Identity Contributor
  - Key Vault Crypto User
- **Delete:** any assignment except Owner, Contributor, User Access Administrator and Role Based Access Control Administrator. So ClickHouse can remove the assignments that it made when it tears an infra down, including those of infras created with earlier module versions.

ClickHouse cannot assign Owner, Contributor, User Access Administrator or any other custom role, and it cannot give a role to its own service principal. A role assignment condition cannot limit the scope or, for identities that ClickHouse creates later, the principal. So we recommend a subscription that is used only for ClickHouse BYOC.

## Upgrading from v3

This version is a breaking change. Applying it:

- removes `Microsoft.Authorization/roleDefinitions/write`, the unconditioned `Microsoft.Authorization/roleAssignments/write` and `/delete`, and `Microsoft.ManagedIdentity/userAssignedIdentities/assign/action` from the `ClickHouse BYOC Provisioner` role. `roleDefinitions/delete` stays;
- adds the 4 custom roles, and with `include_iam_write_permissions = true` the `ClickHouse BYOC Role Assignments` role and its conditioned assignment.
- removes `Microsoft.Resources/subscriptions/resourceGroups/delete` from the `ClickHouse BYOC Provisioner` role.

The service principal and its Microsoft Graph permission do not change.

Infras created with v3 or earlier keep working. They keep their per-infra role definitions (`<spoken_name>-monitoring`, `<spoken_name>-data-plane-mgmt-pls-reader`, `<spoken_name>-clickhouse-byoc`) and the user-assigned identity on their monitoring storage account. ClickHouse can still delete them when it tears the infra down. When needed, ClickHouse moves such an infra to the custom roles of this module, and then tells you which per-infra role definitions and role assignments you can delete.

New infras need ClickHouse provisioning that supports these roles. Contact ClickHouse before you upgrade.

## Deleting an infra

ClickHouse cannot delete resource groups. When ClickHouse deletes an infra, it deletes the resources that it manages one by one, and leaves the `clickhouse-cloud-<spoken_name>-default` and `clickhouse-cloud-<spoken_name>-storage` resource groups in your subscription. The storage accounts in the storage resource group and the key vaults in the default resource group stay, so you keep your data and keys. Delete the 2 resource groups yourself when you no longer need them.

## Bring your own IAM (BYO-IAM)

With the default `include_iam_write_permissions = true`, ClickHouse creates the managed identities and the role assignments of each BYOC infra. To manage them yourself:

1. Set `include_iam_write_permissions = false` on this module.
2. Apply the [`per-infra-iam`](https://registry.terraform.io/modules/ClickHouse/byoc-onboarding/azurerm/latest/submodules/per-infra-iam) module for each infra, before ClickHouse creates the infra. Set its `onboarding` input to the `byo_iam` output of this module.
3. Send the `data_plane_management_identity_client_id` output of that module to ClickHouse.

With `include_iam_write_permissions = false`, the provisioner role does not get these actions:

- `Microsoft.ManagedIdentity/userAssignedIdentities/write` and `/delete`
- `Microsoft.Authorization/roleDefinitions/delete`
- `Microsoft.Resources/subscriptions/resourceGroups/write`. You create the resource groups of each infra with `per-infra-iam`.

The `ClickHouse BYOC Role Assignments` role and its subscription-wide assignment are not created.

### Resource group scope

With BYO-IAM, the provisioner role that this module assigns on the subscription keeps only the subscription-level actions. All other provisioner actions are in the ClickHouse BYOC Resource Group Provisioner role. The `per-infra-iam` module assigns that role on the two resource groups of each infra. So ClickHouse cannot change resources in other resource groups of the subscription.

| Role | Assigned by | Scope |
|------|-------------|-------|
| ClickHouse BYOC Resource Group Provisioner | `per-infra-iam` | `clickhouse-cloud-<spoken_name>-default` and `clickhouse-cloud-<spoken_name>-storage` |
| ClickHouse BYOC Role Assignment Delegate | `per-infra-iam` | `clickhouse-cloud-<spoken_name>-default` |
| ClickHouse BYOC Network User (BYO-VPC only) | `per-infra-iam` | The resource group of your virtual network (`vnet_resource_group_name`) |
| ClickHouse BYOC Provisioner (subscription-level actions only) | This module | The subscription |

With BYO-IAM, the ClickHouse BYOC Provisioner role has only the actions that Azure does not allow at resource group scope:

- `Microsoft.Network/register/action`, `Microsoft.ContainerService/register/action`, `Microsoft.ManagedIdentity/register/action` and `Microsoft.Storage/register/action`.
- `Microsoft.Network/loadBalancers/frontendIPConfigurations/join/action`. For a private API server, ClickHouse puts a Private Link Service in front of the AKS-managed load balancer. That load balancer is in the AKS node resource group (`MC_...`), which AKS creates together with the cluster. This action has no effect without `privateLinkServices/write`, which ClickHouse has only in the infra resource groups.
- With `include_tde_permissions = true`: `Microsoft.KeyVault/register/action`, `Microsoft.KeyVault/checkNameAvailability/read` and `Microsoft.KeyVault/locations/deletedVaults/read`.

The ClickHouse BYOC Network User role exists only with `include_vpc_write_permissions = false`. It has read access to the virtual network, subnets, public IPs and NAT gateways, and `Microsoft.Network/virtualNetworks/subnets/join/action`.

> **Important:** Before you destroy the `per-infra-iam` module of an infra, make sure that ClickHouse has deleted the infra. If you remove the role assignments first, ClickHouse cannot delete the infra resources.

ClickHouse keeps these actions in both modes:

- Read access to managed identities, role definitions and role assignments.
- Read, write and delete of federated identity credentials. Each credential binds one of your identities to a Kubernetes service account. The issuer of most credentials is the AKS cluster that ClickHouse creates, so you cannot create them in advance. ClickHouse also adds one credential for each ClickHouse instance.

Some role assignments have a scope or a principal that ClickHouse creates during provisioning. For these, the module adds the `ClickHouse BYOC Role Assignment Delegate` role. The `per-infra-iam` module assigns it on the default resource group of each infra, with an [ABAC condition](https://learn.microsoft.com/en-us/azure/role-based-access-control/delegate-role-assignments-overview). The condition lets ClickHouse create and delete a role assignment only if the role and the principal match one of these rows:

| Role | Allowed principal | Scope that ClickHouse uses |
|------|-------------------|----------------------------|
| Network Contributor | Any principal except the ClickHouse service principal. ClickHouse uses it for the AKS cluster service principal, which it creates | The infra's default resource group |
| Azure Kubernetes Service Cluster Admin Role | The data-plane-mgmt identity | The AKS cluster |
| Azure Kubernetes Service Cluster User Role | The data-plane-mgmt identity | The AKS cluster (only with autoscaling) |
| Azure Kubernetes Service RBAC Cluster Admin | The data-plane-mgmt and ArgoCD identities | The AKS cluster (for data-plane-mgmt, only with autoscaling) |
| Key Vault Crypto User | The TDE delegate, data-plane-mgmt and ClickHouse pod identities | The TDE and named-collections key vaults |

ClickHouse cannot assign any other role, so it cannot grant Owner, Contributor, User Access Administrator or a custom role. ClickHouse also cannot give these roles to its own service principal, so it cannot get cryptographic use of your TDE key. A role assignment condition cannot limit the scope, so each row applies to the whole default resource group of the infra and the resources in it.

The Microsoft Graph permission `Application.ReadWrite.OwnedBy` stays in both modes. ClickHouse uses it to create the Entra application of the AKS cluster. The application is multitenant, because the cluster also uses it to pull images from the ClickHouse container registry.

## Outputs

| Name | Description |
|------|-------------|
| tenant_id | The Azure AD tenant ID |
| subscription_id | The Azure subscription ID |
| service_principal_client_id | The application (client) ID of the service principal |
| byo_iam | BYO-IAM only. The service principal object ID and the role definition IDs. Set the `onboarding` input of each `per-infra-iam` module to this value. `null` when `include_iam_write_permissions = true` |

## Resources

| Name | Description |
|------|------|
| azuread_service_principal.this | Service principal for the ClickHouse BYOC application |
| azurerm_role_definition.clickhouse_byoc_provisioner | Custom role for ClickHouse to provision Azure BYOC infrastructure resources. Holds no permission to create role definitions or role assignments |
| azurerm_role_assignment.this | Assigns 'ClickHouse BYOC Provisioner' role to the service principal on the subscription. With BYO-IAM the role has only the subscription-level actions |
| azuread_app_role_assignment.graph_permissions["Application.ReadWrite.OwnedBy"] | Grants Application.ReadWrite.OwnedBy Microsoft Graph permission |
| azurerm_role_definition.clickhouse_byoc_role_assignments | `include_iam_write_permissions = true` only. Custom role with `roleAssignments/write` and `roleAssignments/delete` |
| azurerm_role_assignment.role_assignments | `include_iam_write_permissions = true` only. Assigns 'ClickHouse BYOC Role Assignments' to the service principal on the subscription, with an ABAC condition that limits which roles it can assign (see *Role assignments ClickHouse can make*) |
| azurerm_role_definition.clickhouse_byoc_storage_data | Custom role for blob read and write, assigned to the per-infra monitoring and ClickHouse pod identities. ClickHouse assigns it, or `per-infra-iam` with BYO-IAM |
| azurerm_role_definition.clickhouse_byoc_private_link_approver | Custom role to read Private Link Services and approve their private endpoint connections, assigned to the per-infra data-plane-mgmt identity. ClickHouse assigns it, or `per-infra-iam` with BYO-IAM |
| azurerm_role_definition.clickhouse_byoc_storage_control | Custom role for storage account management without account keys, SAS or local users, assigned to the per-infra data-plane-mgmt identity. ClickHouse assigns it, or `per-infra-iam` with BYO-IAM |
| azurerm_role_definition.clickhouse_byoc_storage_blob_access | Custom role for blob read, write and delete, assigned to the per-infra data-plane-mgmt identity. ClickHouse assigns it, or `per-infra-iam` with BYO-IAM |
| azurerm_role_definition.clickhouse_byoc_role_assignment_delegate | BYO-IAM only. Custom role with the role assignment actions. Assigned by `per-infra-iam` |
| azurerm_role_definition.clickhouse_byoc_resource_group_provisioner | BYO-IAM only. Custom role with the provisioner actions that work at resource group scope. Assigned by `per-infra-iam` on the infra resource groups |
| azurerm_role_definition.clickhouse_byoc_network_user | BYO-IAM with `include_vpc_write_permissions = false` only. Custom role with read and join access to your virtual network. Assigned by `per-infra-iam` |

## Requirements

| Name | Version |
|------|---------|
| Terraform | `>= 1.3` |
| AzureAD provider (`hashicorp/azuread`) | `>= 2.44` |
| AzureRM provider (`hashicorp/azurerm`) | `>= 3.0` |

## Changelog

See [CHANGELOG.md](https://github.com/ClickHouse/terraform-azurerm-byoc-onboarding/blob/main/CHANGELOG.md) for the changes in each release.

## Development

CI runs `terraform fmt`, `terraform validate` and [TFLint](https://github.com/terraform-linters/tflint) on every pull request. To run the same checks locally:

```sh
terraform fmt -check -recursive
for d in . modules/*/; do terraform -chdir="$d" init -backend=false && terraform -chdir="$d" validate; done
tflint --init
tflint --recursive --config "$PWD/.tflint.hcl"
```
