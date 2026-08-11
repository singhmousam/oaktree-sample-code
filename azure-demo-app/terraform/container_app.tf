resource "azurerm_container_app_environment" "main" {
  name                       = local.cae_name
  resource_group_name        = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id
  tags                       = local.common_tags
}

locals {
  # Every env var both apps read, by name — kept as a map so the container
  # block below can loop over it with a dynamic "env" block instead of
  # hand-listing 11 near-identical blocks. Mirrors deploy_fastapi()'s
  # --env-vars list in deploy.sh exactly.
  web_app_env_vars = merge(
    {
      AZURE_CLIENT_ID          = azurerm_user_assigned_identity.api.client_id
      COSMOS_TABLE_ENDPOINT    = "https://${azurerm_cosmosdb_account.main.name}.table.cosmos.azure.com:443/"
      COSMOS_TABLE_NAME        = var.cosmos_table_name
      KEY_VAULT_URL            = azurerm_key_vault.main.vault_uri
      STORAGE_KEY_SECRET_NAME  = local.storage_key_secret_name
      STORAGE_ACCOUNT_NAME     = azurerm_storage_account.main.name
      FILE_SHARE_NAME          = var.file_share_name
      AUTH_MODE                = var.auth_mode
    },
    var.auth_mode == "jwt" ? {
      JWT_SECRET_NAME             = var.jwt_secret_name
      APP_USERS_SECRET_NAME       = var.app_users_secret_name
      ACCESS_TOKEN_EXPIRE_MINUTES = tostring(var.access_token_expire_minutes)
    } : {}
  )
}

resource "azurerm_container_app" "main" {
  name                         = local.containerapp_name
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  revision_mode                = "Single"
  tags                         = local.common_tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.api.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.api.id
  }

  # Only present when auth_mode=azuread — the Entra ID client secret,
  # referenced from Key Vault (never a raw value here). See azuread.tf and
  # the azapi_resource auth config that references this secret by name.
  dynamic "secret" {
    for_each = var.auth_mode == "azuread" ? [1] : []
    content {
      name                = "aad-client-secret"
      identity            = azurerm_user_assigned_identity.api.id
      key_vault_secret_id = azurerm_key_vault_secret.aad_client_secret[0].id
    }
  }

  ingress {
    external_enabled = true
    target_port      = local.web_app_port
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1 # never scale to zero — see README's alert-accuracy note

    container {
      name   = "web"
      image  = "${azurerm_container_registry.main.login_server}/${local.web_app_image_name}:${var.web_app_image_tag}"
      cpu    = 0.5
      memory = "1Gi"

      dynamic "env" {
        for_each = local.web_app_env_vars
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  depends_on = [
    azurerm_role_assignment.api_acr_pull,
    azurerm_role_assignment.api_kv_secrets_user,
  ]
}
