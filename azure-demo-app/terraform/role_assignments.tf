###############################################################################
# ACR pull — both identities
###############################################################################

resource "azurerm_role_assignment" "func_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}

resource "azurerm_role_assignment" "api_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.api.principal_id
}

###############################################################################
# Storage — the Function identity needs its own runtime storage roles (for
# the identity-based AzureWebJobsStorage connection) plus file-share read
# access for the timer-triggered scan.
###############################################################################

resource "azurerm_role_assignment" "func_storage_blob_owner" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}

resource "azurerm_role_assignment" "func_storage_queue_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Queue Data Contributor"
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}

resource "azurerm_role_assignment" "func_storage_table_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage Table Data Contributor"
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}

resource "azurerm_role_assignment" "func_storage_file_privileged_contributor" {
  scope                = azurerm_storage_account.main.id
  role_definition_name = "Storage File Data Privileged Contributor"
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}

###############################################################################
# Cosmos DB data-plane RBAC — this is Cosmos's own role-assignment system
# (distinct from Azure RBAC above), which is why it's a different resource
# type. Works for Table API accounts too, same as the `az cosmosdb sql role
# assignment create` calls in deploy.sh's assign_roles(). Both identities
# get Contributor: the Function writes on its timer, and the web app writes
# too now (its "scan now" and "upload" features write records directly).
###############################################################################

locals {
  cosmos_data_contributor_role_id = "00000000-0000-0000-0000-000000000002"
}

resource "azurerm_cosmosdb_sql_role_assignment" "func" {
  resource_group_name = azurerm_resource_group.main.name
  account_name         = azurerm_cosmosdb_account.main.name
  role_definition_id   = "${azurerm_cosmosdb_account.main.id}/sqlRoleDefinitions/${local.cosmos_data_contributor_role_id}"
  principal_id         = azurerm_user_assigned_identity.func.principal_id
  scope                = azurerm_cosmosdb_account.main.id
}

resource "azurerm_cosmosdb_sql_role_assignment" "api" {
  resource_group_name = azurerm_resource_group.main.name
  account_name         = azurerm_cosmosdb_account.main.name
  role_definition_id   = "${azurerm_cosmosdb_account.main.id}/sqlRoleDefinitions/${local.cosmos_data_contributor_role_id}"
  principal_id         = azurerm_user_assigned_identity.api.principal_id
  scope                = azurerm_cosmosdb_account.main.id
}
