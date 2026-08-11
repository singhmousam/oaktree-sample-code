output "resource_group_name" {
  value = azurerm_resource_group.main.name
}

output "web_app_url" {
  description = "Public URL of the deployed web app"
  value       = "https://${azurerm_container_app.main.ingress[0].fqdn}"
}

output "function_app_name" {
  value = azurerm_linux_function_app.main.name
}

output "storage_account_name" {
  value = azurerm_storage_account.main.name
}

output "cosmos_account_name" {
  value = azurerm_cosmosdb_account.main.name
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "acr_login_server" {
  value = azurerm_container_registry.main.login_server
}

output "dashboard_name" {
  value = azurerm_portal_dashboard.main.name
}

output "app_stack" {
  value = var.app_stack
}

output "auth_mode" {
  value = var.auth_mode
}

output "aad_application_client_id" {
  description = "Entra ID app registration client ID (auth_mode=azuread only)"
  value       = var.auth_mode == "azuread" ? azuread_application.main[0].client_id : null
}

output "func_identity_client_id" {
  description = "Client ID of the Function App's managed identity (needed by scripts/upload_to_fileshare.sh-style manual testing, and for debugging)"
  value       = azurerm_user_assigned_identity.func.client_id
}

output "api_identity_client_id" {
  description = "Client ID of the web app's managed identity"
  value       = azurerm_user_assigned_identity.api.client_id
}
