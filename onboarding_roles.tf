# Custom roles that ClickHouse assigns to the identities it creates for each infra, and the
# ABAC-conditioned role that lets ClickHouse make those role assignments.
#
# ClickHouse cannot create or change role definitions: the custom roles it assigns are created
# here, and the crossplane-xrd composition assigns them by name when an infra has
# azureUseOnboardingRoles. The names must match the ones the composition and the data-plane-management
# onboarding validator look up: "<role> (<environment>)".

locals {
  subscription_scope = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"

  # Built-in roles that ClickHouse assigns in this subscription (crossplane-xrd
  # composition-xbridgeiamrole.tpl and composition-xk8sclusters.tpl). Built-in role IDs are the
  # same in every tenant and subscription:
  # https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles
  clickhouse_assignable_builtin_role_ids = [
    "4d97b98b-1d4f-4787-a291-c67834d212e7", # Network Contributor: AKS cluster service principal, on the infra's default resource group (and a BYO VNet)
    "0ab0b1a8-8aac-4efd-b8c2-3ee1fb270be8", # Azure Kubernetes Service Cluster Admin Role: data-plane-mgmt identity, on the infra's AKS cluster
    "4abbcc35-e782-43d8-92c5-2d3f1bd2253f", # Azure Kubernetes Service Cluster User Role: data-plane-mgmt identity, on the infra's AKS cluster (autoscaling)
    "b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b", # Azure Kubernetes Service RBAC Cluster Admin: data-plane-mgmt (autoscaling) and ArgoCD identities, on the infra's AKS cluster
    "17d1049b-9a84-46fb-8f53-869881c3d3ab", # Storage Account Contributor: data-plane-mgmt identity of infras without the onboarding roles, on the infra's storage resource group
    "ba92f5b4-2d11-453d-a403-e96b0029c9fe", # Storage Blob Data Contributor: data-plane-mgmt identity of infras without the onboarding roles, on the infra's storage resource group
    "e40ec5ca-96e0-45a2-b4ff-59039f2c2b59", # Managed Identity Contributor: data-plane-mgmt identity, on the infra's default resource group
    "12338af0-0e69-4776-bea7-57ae8d297424", # Key Vault Crypto User: TDE delegate, data-plane-mgmt and ClickHouse pod identities, on the infra's key vaults
  ]

  clickhouse_assignable_role_ids = concat(local.clickhouse_assignable_builtin_role_ids, [
    azurerm_role_definition.clickhouse_byoc_storage_data.role_definition_id,
    azurerm_role_definition.clickhouse_byoc_private_link_approver.role_definition_id,
    azurerm_role_definition.clickhouse_byoc_storage_control.role_definition_id,
    azurerm_role_definition.clickhouse_byoc_storage_blob_access.role_definition_id,
  ])

  # Roles whose assignments ClickHouse can never remove. Removal is a denylist rather than an
  # allowlist so that ClickHouse can still tear down infras created before this module version:
  # their role assignments reference per-infra custom roles whose IDs are not known here.
  privileged_role_ids = [
    "8e3af657-a8ff-443c-a75c-2fe8c4bcb635", # Owner
    "b24988ac-6180-42a0-ab88-20f7382dd24c", # Contributor
    "18d7d88d-d35e-4fb5-a5c3-7773c20a72d9", # User Access Administrator
    "f58310d9-a9f6-439a-9e8d-f62e7b41a168", # Role Based Access Control Administrator
  ]

  # ABAC condition (version 2.0) on the assignment of clickhouse_byoc_role_assignments:
  # - create: only the roles in clickhouse_assignable_role_ids, and never to the ClickHouse
  #   service principal itself;
  # - delete: never an assignment of one of privileged_role_ids.
  # Role assignment conditions cannot test the scope.
  # https://learn.microsoft.com/en-us/azure/role-based-access-control/delegate-role-assignments-examples
  clickhouse_role_assignment_condition = <<-EOT
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
     )
     OR
     (
      @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${join(", ", local.clickhouse_assignable_role_ids)}}
      AND
      @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {${azuread_service_principal.this.object_id}}
     )
    )
    AND
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
     )
     OR
     (
      @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAllValues:GuidNotEquals {${join(", ", local.privileged_role_ids)}}
     )
    )
  EOT
}

# Subscription-scoped flow only (include_iam_write_permissions = true). Under BYO-IAM, per-infra-iam
# assigns clickhouse_byoc_role_assignment_delegate on each infra's default resource group instead.
resource "azurerm_role_definition" "clickhouse_byoc_role_assignments" {
  count = local.byo_iam ? 0 : 1

  name        = "ClickHouse BYOC Role Assignments (${var.environment})"
  scope       = local.subscription_scope
  description = "Lets ClickHouse create and delete role assignments. Its assignment carries an ABAC condition that limits ClickHouse to the roles its BYOC identities need."

  permissions {
    actions = [
      "Microsoft.Authorization/roleAssignments/write",
      "Microsoft.Authorization/roleAssignments/delete",
    ]
    not_actions = []
  }

  assignable_scopes = [local.subscription_scope]
}

resource "azurerm_role_assignment" "role_assignments" {
  count = local.byo_iam ? 0 : 1

  scope              = data.azurerm_subscription.current.id
  role_definition_id = azurerm_role_definition.clickhouse_byoc_role_assignments[0].role_definition_resource_id
  principal_id       = azuread_service_principal.this.object_id
  principal_type     = "ServicePrincipal"
  description        = "ClickHouse may assign only the roles its BYOC identities need, and never to itself"
  condition_version  = "2.0"
  condition          = local.clickhouse_role_assignment_condition
}

# Blob read and write for the monitoring and ClickHouse pod identities of each infra, assigned on
# the infra's storage resource group. Same permissions as the per-infra <infra>-monitoring and
# <infra>-clickhouse-byoc roles of earlier module versions.
resource "azurerm_role_definition" "clickhouse_byoc_storage_data" {
  name        = "ClickHouse BYOC Storage Data (${var.environment})"
  scope       = local.subscription_scope
  description = "Read and write blobs in ClickHouse storage containers. Assigned by ClickHouse to its own per-infra identities."

  permissions {
    actions = [
      "Microsoft.Storage/storageAccounts/blobServices/containers/read",
      "Microsoft.Storage/storageAccounts/blobServices/containers/write",
    ]
    data_actions = [
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/delete",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/move/action",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action",
    ]
    not_actions = []
  }

  assignable_scopes = [local.subscription_scope]
}

# Private Link Service read and private endpoint connection approval for the data-plane-mgmt
# identity of each infra, assigned on the infra's default resource group. Same permissions as the
# per-infra <infra>-data-plane-mgmt-pls-reader role of earlier module versions.
resource "azurerm_role_definition" "clickhouse_byoc_private_link_approver" {
  name        = "ClickHouse BYOC Private Link Approver (${var.environment})"
  scope       = local.subscription_scope
  description = "Read ClickHouse Private Link Services and approve their private endpoint connections. Assigned by ClickHouse to its own per-infra data-plane-mgmt identity."

  permissions {
    actions = [
      "Microsoft.Network/privateLinkServices/read",
      "Microsoft.Network/privateLinkServices/privateEndpointConnections/read",
      "Microsoft.Network/privateLinkServices/privateEndpointConnections/write",
    ]
    not_actions = []
  }

  assignable_scopes = [local.subscription_scope]
}

# Storage account management without account keys, SAS or local users, for the data-plane-mgmt
# identity of each infra. A narrower replacement for Storage Account Contributor; ClickHouse does
# not assign it yet.
resource "azurerm_role_definition" "clickhouse_byoc_storage_control" {
  name        = "ClickHouse BYOC Storage Control (${var.environment})"
  scope       = local.subscription_scope
  description = "Manage ClickHouse storage accounts without access to account keys, SAS or local users. Assigned by ClickHouse to its own per-infra data-plane-mgmt identity."

  permissions {
    actions = [
      "Microsoft.Resources/subscriptions/resourceGroups/read",
      "Microsoft.Storage/storageAccounts/*",
    ]
    not_actions = [
      "Microsoft.Storage/storageAccounts/listKeys/action",
      "Microsoft.Storage/storageAccounts/regenerateKey/action",
      "Microsoft.Storage/storageAccounts/ListAccountSas/action",
      "Microsoft.Storage/storageAccounts/ListServiceSas/action",
      "Microsoft.Storage/storageAccounts/localusers/*",
    ]
  }

  assignable_scopes = [local.subscription_scope]
}

# Blob read, write and delete for the data-plane-mgmt identity of each infra. ClickHouse assigns it
# with its own condition on the containers it may touch. A narrower replacement for Storage Blob
# Data Contributor; ClickHouse does not assign it yet.
resource "azurerm_role_definition" "clickhouse_byoc_storage_blob_access" {
  name        = "ClickHouse BYOC Storage Blob Access (${var.environment})"
  scope       = local.subscription_scope
  description = "Read, write and delete blobs. Assigned by ClickHouse to its own per-infra data-plane-mgmt identity."

  permissions {
    actions = []
    data_actions = [
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/delete",
    ]
    not_actions = []
  }

  assignable_scopes = [local.subscription_scope]
}
