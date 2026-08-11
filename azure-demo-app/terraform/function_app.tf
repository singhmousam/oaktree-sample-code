resource "azurerm_service_plan" "function" {
  name                = local.plan_name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  os_type             = "Linux"
  sku_name            = var.function_plan_sku
  tags                = local.common_tags
}

resource "azurerm_linux_function_app" "main" {
  name                = local.function_app_name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  service_plan_id     = azurerm_service_plan.function.id

  storage_account_name       = azurerm_storage_account.main.name
  storage_uses_managed_identity = true
  functions_extension_version   = "~4"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.func.id]
  }

  site_config {
    container_registry_use_managed_identity        = true
    container_registry_managed_identity_client_id  = azurerm_user_assigned_identity.func.client_id

    application_stack {
      docker {
        registry_url = "https://${azurerm_container_registry.main.login_server}"
        image_name   = "function-app"
        image_tag    = var.function_image_tag
      }
    }
  }

  # Identity-based AzureWebJobsStorage connection (no storage key anywhere),
  # plus everything function_app/function_app.py reads from the environment
  # — mirrors deploy.sh's deploy_function() app settings exactly.
  app_settings = {
    "AzureWebJobsStorage__accountName"    = azurerm_storage_account.main.name
    "AzureWebJobsStorage__credential"     = "managedidentity"
    "AzureWebJobsStorage__clientId"       = azurerm_user_assigned_identity.func.client_id
    "AZURE_CLIENT_ID"                     = azurerm_user_assigned_identity.func.client_id
    "STORAGE_ACCOUNT_NAME"                = azurerm_storage_account.main.name
    "FILE_SHARE_NAME"                     = var.file_share_name
    "COSMOS_TABLE_ENDPOINT"               = "https://${azurerm_cosmosdb_account.main.name}.table.cosmos.azure.com:443/"
    "COSMOS_TABLE_NAME"                   = var.cosmos_table_name
    "TIMER_SCHEDULE"                      = var.timer_schedule
    "FUNCTIONS_WORKER_RUNTIME"            = "python"
    "APPLICATIONINSIGHTS_CONNECTION_STRING" = azurerm_application_insights.main.connection_string
  }

  tags = local.common_tags

  depends_on = [
    azurerm_role_assignment.func_acr_pull,
    azurerm_role_assignment.func_storage_blob_owner,
    azurerm_role_assignment.func_storage_queue_contributor,
    azurerm_role_assignment.func_storage_table_contributor,
    azurerm_role_assignment.func_storage_file_privileged_contributor,
  ]
}
