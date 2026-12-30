# Bring-your-own-IAM (BYO-IAM) resources for one Azure BYOC infra.
#
# Every name below must match what the ClickHouse BYOC composition (crossplane-xrd
# templates/azure/composition-xbridgeiamrole.tpl and composition-xbyocinfras.tpl) and
# data-plane-management look up: ClickHouse observes these resources by name instead of creating
# them when the infra is created with skipIAMCreation.
#
# Not created here, because they depend on resources ClickHouse creates during provisioning:
# - Federated identity credentials: their issuer is the OIDC issuer of the AKS cluster ClickHouse
#   creates (or the ClickHouse management cluster), and data-plane-management adds one per
#   ClickHouse instance at runtime.
# - The AKS cluster's Entra application/service principal and its Network Contributor assignment,
#   the Azure Kubernetes Service role assignments of data-plane-mgmt and ArgoCD on the cluster, and
#   the Key Vault Crypto User assignments on the TDE / named-collections vaults. ClickHouse makes
#   these through the constrained role assignment delegate of the onboarding module, which this
#   module assigns on the default resource group.

locals {
  default_resource_group_name = "clickhouse-cloud-${var.spoken_name}-default"
  storage_resource_group_name = "clickhouse-cloud-${var.spoken_name}-storage"

  tags = merge(var.tags, { clickhouse-byoc = "true" })

  # The built-in roles that ClickHouse may still assign. Each covers an assignment that the
  # crossplane-xrd composition (composition-xbridgeiamrole.tpl, composition-xk8sclusters.tpl)
  # makes in the customer subscription also under skipIAMCreation, because its scope or principal
  # only exists once ClickHouse creates it:
  # - Network Contributor: the AKS cluster service principal (an Entra app ClickHouse creates,
  #   multitenant so it can also pull from the ClickHouse container registry) on the infra's
  #   default resource group.
  # - Azure Kubernetes Service Cluster Admin Role: the data-plane-mgmt identity on the AKS cluster.
  # - Azure Kubernetes Service Cluster User Role and Azure Kubernetes Service RBAC Cluster Admin:
  #   the data-plane-mgmt identity on the AKS cluster, for the clickhouse-recommender when
  #   autoscaling is enabled. The ArgoCD identity also gets RBAC Cluster Admin on the AKS cluster.
  # - Key Vault Crypto User: the TDE delegate identity on the TDE vault, and the data-plane-mgmt
  #   and ClickHouse pod identities on the named-collections vault.
  # Built-in role IDs are the same in every tenant and subscription:
  # https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles
  assignable_role_ids = {
    network_contributor    = "4d97b98b-1d4f-4787-a291-c67834d212e7" # Network Contributor
    aks_cluster_admin      = "0ab0b1a8-8aac-4efd-b8c2-3ee1fb270be8" # Azure Kubernetes Service Cluster Admin Role
    aks_cluster_user       = "4abbcc35-e782-43d8-92c5-2d3f1bd2253f" # Azure Kubernetes Service Cluster User Role
    aks_rbac_cluster_admin = "b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b" # Azure Kubernetes Service RBAC Cluster Admin
    key_vault_crypto_user  = "12338af0-0e69-4776-bea7-57ae8d297424" # Key Vault Crypto User
  }

  # ABAC condition on the role assignment delegate. ClickHouse can create and delete a role
  # assignment only when the role and the principal match 1 of these pairs, which are the
  # assignments the crossplane-xrd composition makes under skipIAMCreation:
  # - Network Contributor, for any principal except the ClickHouse service principal itself. The
  #   principal is the AKS cluster service principal, which ClickHouse creates later, so it
  #   cannot be listed here.
  # - The AKS Cluster Admin and Cluster User roles, for data-plane-mgmt only.
  # - The AKS RBAC Cluster Admin role, for data-plane-mgmt and ArgoCD only.
  # - Key Vault Crypto User, for the TDE delegate, data-plane-mgmt and ClickHouse pod identities
  #   only. So ClickHouse can never give its own identity cryptographic use of the TDE key.
  # Role assignment conditions cannot test the scope, so each pair applies anywhere in the
  # default resource group, which is the scope of the delegate assignment.
  # https://learn.microsoft.com/en-us/azure/role-based-access-control/delegate-role-assignments-examples
  key_vault_crypto_user_principal_ids = flatten([
    azurerm_user_assigned_identity.data_plane_mgmt.principal_id,
    azurerm_user_assigned_identity.clickhouse.principal_id,
    azurerm_user_assigned_identity.tde_delegate[*].principal_id,
  ])

  # @ATTR is @Request for a new assignment (write) and @Resource for an existing one (delete).
  role_assignment_rule = <<-EOT
    (
     (
      @ATTR[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_ids.network_contributor}}
      AND
      @ATTR[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {${var.onboarding.service_principal_object_id}}
     )
     OR
     (
      @ATTR[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_ids.aks_cluster_admin}, ${local.assignable_role_ids.aks_cluster_user}}
      AND
      @ATTR[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {${azurerm_user_assigned_identity.data_plane_mgmt.principal_id}}
     )
     OR
     (
      @ATTR[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_ids.aks_rbac_cluster_admin}}
      AND
      @ATTR[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {${azurerm_user_assigned_identity.data_plane_mgmt.principal_id}, ${azurerm_user_assigned_identity.argocd.principal_id}}
     )
     OR
     (
      @ATTR[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_role_ids.key_vault_crypto_user}}
      AND
      @ATTR[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAnyValues:GuidEquals {${join(", ", local.key_vault_crypto_user_principal_ids)}}
     )
    )
  EOT

  role_assignment_delegate_condition = <<-EOT
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
     )
     OR
     ${trimspace(replace(local.role_assignment_rule, "@ATTR", "@Request"))}
    )
    AND
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
     )
     OR
     ${trimspace(replace(local.role_assignment_rule, "@ATTR", "@Resource"))}
    )
  EOT
}

# ---------------------------------------------------------------------------------------------
# Resource groups. The identities and the role assignment scopes live in them, so they must
# exist before the infra is created. ClickHouse observes them under skipIAMCreation.
# ---------------------------------------------------------------------------------------------

resource "azurerm_resource_group" "default" {
  name     = local.default_resource_group_name
  location = var.region
  tags     = local.tags
}

resource "azurerm_resource_group" "storage" {
  name     = local.storage_resource_group_name
  location = var.region
  tags     = local.tags
}

# ---------------------------------------------------------------------------------------------
# ClickHouse provisioner (the BYOC service principal of the onboarding module). Under BYO-IAM
# its roles are scoped to the resource groups of the infra instead of the subscription. Only the
# subscription-level actions (resource provider registration, the AKS node resource group load
# balancer join, the Key Vault name checks) stay in the ClickHouse BYOC Provisioner role that the
# onboarding module assigns on the subscription.
# ---------------------------------------------------------------------------------------------

resource "azurerm_role_assignment" "clickhouse_provisioner" {
  for_each = {
    default = azurerm_resource_group.default.id
    storage = azurerm_resource_group.storage.id
  }

  scope              = each.value
  role_definition_id = var.onboarding.resource_group_provisioner_role_definition_id
  principal_id       = var.onboarding.service_principal_object_id
  principal_type     = "ServicePrincipal"
}

# Every role assignment ClickHouse still makes under BYO-IAM is in the default resource group:
# Network Contributor on the resource group itself, the AKS roles on the AKS cluster, and Key
# Vault Crypto User on the TDE and named-collections vaults. The ABAC condition
# (local.role_assignment_delegate_condition) limits it to those roles and their principals.
resource "azurerm_role_assignment" "clickhouse_role_assignment_delegate" {
  scope              = azurerm_resource_group.default.id
  role_definition_id = var.onboarding.role_assignment_delegate_role_definition_id
  principal_id       = var.onboarding.service_principal_object_id
  principal_type     = "ServicePrincipal"
  condition          = local.role_assignment_delegate_condition
  condition_version  = "2.0"
}

data "azurerm_resource_group" "vnet" {
  count = var.vnet_resource_group_name == null ? 0 : 1

  name = var.vnet_resource_group_name
}

resource "azurerm_role_assignment" "clickhouse_network_user" {
  count = var.vnet_resource_group_name == null ? 0 : 1

  scope              = data.azurerm_resource_group.vnet[0].id
  role_definition_id = var.onboarding.network_user_role_definition_id
  principal_id       = var.onboarding.service_principal_object_id
  principal_type     = "ServicePrincipal"

  lifecycle {
    precondition {
      condition     = var.onboarding.network_user_role_definition_id != null
      error_message = "vnet_resource_group_name requires include_vpc_write_permissions = false on the azure onboarding module."
    }
  }
}

# ---------------------------------------------------------------------------------------------
# data-plane-mgmt: the identity the ClickHouse management plane federates into to manage the
# infra (instance storage, private endpoint approval, per-instance federated credentials).
# ---------------------------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "data_plane_mgmt" {
  name                = "${var.spoken_name}-data-plane-mgmt"
  resource_group_name = azurerm_resource_group.default.name
  location            = var.region
  tags                = local.tags
}

resource "azurerm_role_assignment" "data_plane_mgmt_storage_control" {
  scope              = azurerm_resource_group.storage.id
  role_definition_id = var.onboarding.storage_control_role_definition_id
  principal_id       = azurerm_user_assigned_identity.data_plane_mgmt.principal_id
  principal_type     = "ServicePrincipal"
}

resource "azurerm_role_assignment" "data_plane_mgmt_storage_blob_access" {
  scope              = azurerm_resource_group.storage.id
  role_definition_id = var.onboarding.storage_blob_access_role_definition_id
  principal_id       = azurerm_user_assigned_identity.data_plane_mgmt.principal_id
  principal_type     = "ServicePrincipal"
}

# Lets data-plane-mgmt add and remove the per-instance federated identity credentials on the
# identities in the default resource group (ClickHouse pods, TDE delegate).
resource "azurerm_role_assignment" "data_plane_mgmt_identity" {
  scope                = azurerm_resource_group.default.id
  role_definition_name = "Managed Identity Contributor"
  principal_id         = azurerm_user_assigned_identity.data_plane_mgmt.principal_id
  principal_type       = "ServicePrincipal"
}

# ClickHouse BYOC Private Link Approver, created by the onboarding module: read the infra's Private
# Link Services and approve their private endpoint connections.
resource "azurerm_role_assignment" "data_plane_mgmt_pls_reader" {
  scope              = azurerm_resource_group.default.id
  role_definition_id = var.onboarding.private_link_approver_role_definition_id
  principal_id       = azurerm_user_assigned_identity.data_plane_mgmt.principal_id
  principal_type     = "ServicePrincipal"
}

# ---------------------------------------------------------------------------------------------
# ClickHouse pods: shared identity for all ClickHouse instances of the infra.
# ---------------------------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "clickhouse" {
  name                = "${var.spoken_name}-clickhouse-byoc"
  resource_group_name = azurerm_resource_group.default.name
  location            = var.region
  tags                = local.tags
}

# ClickHouse BYOC Storage Data, created by the onboarding module: blob read and write on the
# infra's storage accounts.
resource "azurerm_role_assignment" "clickhouse" {
  scope              = azurerm_resource_group.storage.id
  role_definition_id = var.onboarding.storage_data_role_definition_id
  principal_id       = azurerm_user_assigned_identity.clickhouse.principal_id
  principal_type     = "ServicePrincipal"
}

# ---------------------------------------------------------------------------------------------
# Monitoring (Thanos, Prometheus): metrics storage.
# ---------------------------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "monitoring" {
  name                = "${var.spoken_name}-monitoring"
  resource_group_name = azurerm_resource_group.default.name
  location            = var.region
  tags                = local.tags
}

# ClickHouse BYOC Storage Data, created by the onboarding module: blob read and write on the
# infra's storage accounts.
resource "azurerm_role_assignment" "monitoring" {
  scope              = azurerm_resource_group.storage.id
  role_definition_id = var.onboarding.storage_data_role_definition_id
  principal_id       = azurerm_user_assigned_identity.monitoring.principal_id
  principal_type     = "ServicePrincipal"
}

# ---------------------------------------------------------------------------------------------
# ArgoCD: the identity the ArgoCD of the ClickHouse management cluster federates into to deploy
# the BYOC software to the AKS cluster. It has no role until ClickHouse creates the cluster and
# assigns it Azure Kubernetes Service RBAC Cluster Admin there. ClickHouse also adds its 2
# federated identity credentials (argocd-application-controller and argocd-server).
# ---------------------------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "argocd" {
  name                = "${var.spoken_name}-argocd"
  resource_group_name = azurerm_resource_group.default.name
  location            = var.region
  tags                = local.tags
}

# ---------------------------------------------------------------------------------------------
# BYOC+TDE delegate. ClickHouse grants it Key Vault Crypto User on the TDE vault it creates.
# ---------------------------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "tde_delegate" {
  count = var.include_tde ? 1 : 0

  name                = "${var.spoken_name}-tde-delegate"
  resource_group_name = azurerm_resource_group.default.name
  location            = var.region
  tags                = local.tags
}
