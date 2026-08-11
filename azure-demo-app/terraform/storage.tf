resource "azurerm_storage_account" "main" {
  name                     = local.storage_name
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = split("_", var.storage_sku)[1]
  tags                     = local.common_tags
}

resource "azurerm_storage_share" "uploads" {
  name                 = var.file_share_name
  storage_account_name = azurerm_storage_account.main.name
  quota                = 10
}
