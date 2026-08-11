resource "azurerm_portal_dashboard" "main" {
  name                = local.dashboard_name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = local.common_tags

  dashboard_properties = templatefile("${path.module}/templates/dashboard.tpl.json", {
    rg_name           = azurerm_resource_group.main.name
    function_app_name = azurerm_linux_function_app.main.name
    containerapp_name = azurerm_container_app.main.name
    function_app_id    = azurerm_linux_function_app.main.id
    containerapp_id     = azurerm_container_app.main.id
    storage_account_id  = azurerm_storage_account.main.id
    cosmos_account_id   = azurerm_cosmosdb_account.main.id
    keyvault_id         = azurerm_key_vault.main.id
  })
}
