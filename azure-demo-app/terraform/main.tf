###############################################################################
# Naming — one random suffix for the whole deployment, generated once and
# kept in state, exactly mirroring deploy.sh's .deploy_state file. Every
# resource name below follows the same <kind>-<prefix>-<suffix> pattern
# deploy.sh uses, so the two are easy to compare side by side.
###############################################################################

resource "random_id" "suffix" {
  byte_length = 3 # 6 hex chars, same length as deploy.sh's suffix
}

locals {
  suffix = random_id.suffix.hex

  rg_name           = "rg-${var.prefix}-${local.suffix}"
  acr_name          = "acr${var.prefix}${local.suffix}"                          # alnum only
  storage_name      = substr("st${var.prefix}${local.suffix}", 0, 24)            # <=24 chars, alnum
  cosmos_name       = "cosmos-${var.prefix}-${local.suffix}"
  kv_name_raw       = "kv-${var.prefix}-${local.suffix}"
  kv_name           = trimsuffix(substr(local.kv_name_raw, 0, 24), "-")
  id_func_name      = "id-func-${var.prefix}-${local.suffix}"
  id_api_name       = "id-api-${var.prefix}-${local.suffix}"
  plan_name         = "plan-func-${var.prefix}-${local.suffix}"
  function_app_name = "func-${var.prefix}-${local.suffix}"
  cae_name          = "cae-${var.prefix}-${local.suffix}"
  containerapp_name = "ca-${var.prefix}-${local.suffix}"
  log_analytics_name = "log-${var.prefix}-${local.suffix}"
  app_insights_name   = "appi-${var.prefix}-${local.suffix}"
  action_group_name   = "ag-${var.prefix}-${local.suffix}"
  dashboard_name      = "dash-${var.prefix}-${local.suffix}"

  storage_key_secret_name = "storage-account-key"

  # Same stack-selection derivation as deploy.sh's API_APP_DIR/API_IMAGE/WEB_APP_PORT
  web_app_image_name = var.app_stack == "dotnet" ? "dotnet-app" : "fastapi-app"
  web_app_port        = var.app_stack == "dotnet" ? var.dotnet_app_port : var.fastapi_port

  common_tags = {
    project   = "azure-demo-app"
    managedBy = "terraform"
  }
}

resource "azurerm_resource_group" "main" {
  name     = local.rg_name
  location = var.location
  tags     = local.common_tags
}

resource "azurerm_container_registry" "main" {
  name                = local.acr_name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = var.acr_sku
  admin_enabled       = false # pull is via managed identity everywhere, no admin creds
  tags                = local.common_tags
}

resource "azurerm_user_assigned_identity" "func" {
  name                = local.id_func_name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = local.common_tags
}

resource "azurerm_user_assigned_identity" "api" {
  name                = local.id_api_name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = local.common_tags
}
