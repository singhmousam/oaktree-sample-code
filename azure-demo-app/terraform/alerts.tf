locals {
  alerts_enabled = var.alert_email_address != ""
}

resource "azurerm_monitor_action_group" "main" {
  count               = local.alerts_enabled ? 1 : 0
  name                = local.action_group_name
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "demoalerts"

  email_receiver {
    name          = "demo-team"
    email_address = var.alert_email_address
  }

  tags = local.common_tags
}

resource "azurerm_monitor_metric_alert" "function_5xx" {
  count               = local.alerts_enabled ? 1 : 0
  name                = "alert-function-5xx"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_linux_function_app.main.id]
  description         = "Function App is returning HTTP 5xx errors"
  severity            = 2
  window_size         = "PT5M"
  frequency           = "PT5M"

  criteria {
    metric_namespace = "Microsoft.Web/sites"
    metric_name      = "Http5xx"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 5
  }

  action {
    action_group_id = azurerm_monitor_action_group.main[0].id
  }
}

resource "azurerm_monitor_metric_alert" "webapp_restarts" {
  count               = local.alerts_enabled ? 1 : 0
  name                = "alert-webapp-restarts"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_container_app.main.id]
  description         = "Web app container is restarting repeatedly (possible crash loop)"
  severity            = 2
  window_size         = "PT15M"
  frequency           = "PT5M"

  criteria {
    metric_namespace = "Microsoft.App/containerapps"
    metric_name      = "RestartCount"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 3
  }

  action {
    action_group_id = azurerm_monitor_action_group.main[0].id
  }
}

resource "azurerm_monitor_metric_alert" "webapp_down" {
  count               = local.alerts_enabled ? 1 : 0
  name                = "alert-webapp-down"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_container_app.main.id]
  description         = "Web app has no running replicas"
  severity            = 1
  window_size         = "PT5M"
  frequency           = "PT5M"

  criteria {
    metric_namespace = "Microsoft.App/containerapps"
    metric_name      = "Replicas"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 1
  }

  action {
    action_group_id = azurerm_monitor_action_group.main[0].id
  }
}

resource "azurerm_monitor_metric_alert" "storage_availability" {
  count               = local.alerts_enabled ? 1 : 0
  name                = "alert-storage-availability"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_storage_account.main.id]
  description         = "Storage account availability has dropped"
  severity            = 1
  window_size         = "PT5M"
  frequency           = "PT5M"

  criteria {
    metric_namespace = "Microsoft.Storage/storageAccounts"
    metric_name      = "Availability"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 99
  }

  action {
    action_group_id = azurerm_monitor_action_group.main[0].id
  }
}

resource "azurerm_monitor_metric_alert" "cosmos_ru_consumption" {
  count               = local.alerts_enabled ? 1 : 0
  name                = "alert-cosmos-ru-consumption"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_cosmosdb_account.main.id]
  description         = "Cosmos DB RU consumption is approaching capacity (risk of 429 throttling)"
  severity            = 2
  window_size         = "PT5M"
  frequency           = "PT5M"

  criteria {
    metric_namespace = "Microsoft.DocumentDB/databaseAccounts"
    metric_name      = "NormalizedRUConsumption"
    aggregation      = "Maximum"
    operator         = "GreaterThan"
    threshold        = 80
  }

  action {
    action_group_id = azurerm_monitor_action_group.main[0].id
  }
}

resource "azurerm_monitor_metric_alert" "cosmos_availability" {
  count               = local.alerts_enabled ? 1 : 0
  name                = "alert-cosmos-availability"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_cosmosdb_account.main.id]
  description         = "Cosmos DB service availability has dropped"
  severity            = 1
  window_size         = "PT15M"
  frequency           = "PT15M"

  criteria {
    metric_namespace = "Microsoft.DocumentDB/databaseAccounts"
    metric_name      = "ServiceAvailability"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 99.9
  }

  action {
    action_group_id = azurerm_monitor_action_group.main[0].id
  }
}

resource "azurerm_monitor_metric_alert" "keyvault_availability" {
  count               = local.alerts_enabled ? 1 : 0
  name                = "alert-keyvault-availability"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_key_vault.main.id]
  description         = "Key Vault availability has dropped (requests failing)"
  severity            = 1
  window_size         = "PT5M"
  frequency           = "PT5M"

  criteria {
    metric_namespace = "Microsoft.KeyVault/vaults"
    metric_name      = "Availability"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 100
  }

  action {
    action_group_id = azurerm_monitor_action_group.main[0].id
  }
}
