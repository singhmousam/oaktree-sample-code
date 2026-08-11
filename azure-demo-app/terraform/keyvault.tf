resource "azurerm_key_vault" "main" {
  name                       = local.kv_name
  resource_group_name       = azurerm_resource_group.main.name
  location                   = azurerm_resource_group.main.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  enable_rbac_authorization  = true
  soft_delete_retention_days = 7
  tags                       = local.common_tags
}

# RBAC-mode vaults deny everyone (including the creator) by default — the
# identity running `terraform apply` needs a role here just to write the
# secrets below, exactly like deploy.sh grants itself "Key Vault Secrets
# Officer" before calling `az keyvault secret set`.
resource "azurerm_role_assignment" "deployer_kv_secrets_officer" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "api_kv_secrets_user" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.api.principal_id
}

resource "azurerm_key_vault_secret" "storage_account_key" {
  name         = local.storage_key_secret_name
  key_vault_id = azurerm_key_vault.main.id
  value        = azurerm_storage_account.main.primary_access_key
  depends_on   = [azurerm_role_assignment.deployer_kv_secrets_officer]
}

###############################################################################
# auth_mode = "jwt" secrets
###############################################################################

resource "random_password" "jwt_secret" {
  count   = var.auth_mode == "jwt" ? 1 : 0
  length  = 64
  special = false # keep it URL/env-var safe; length carries the entropy
}

resource "azurerm_key_vault_secret" "jwt_signing_key" {
  count        = var.auth_mode == "jwt" ? 1 : 0
  name         = var.jwt_secret_name
  key_vault_id = azurerm_key_vault.main.id
  value        = random_password.jwt_secret[0].result
  depends_on   = [azurerm_role_assignment.deployer_kv_secrets_officer]
}

# Hashes var.demo_users with the same PBKDF2 scheme as
# scripts/generate_users_secret.py (must match fastapi_app/auth_jwt.py's
# verification exactly). Implemented as an `external` data source rather
# than in HCL because Terraform has no built-in PBKDF2 function — this
# shells out to Python (already a hard dependency of this repo) once per
# plan/apply. Requires python3 on whatever machine runs Terraform.
data "external" "hashed_users" {
  count   = var.auth_mode == "jwt" ? 1 : 0
  program = ["python3", "${path.module}/scripts/hash_users.py"]
  query = {
    users_json = jsonencode(var.demo_users)
  }
}

resource "azurerm_key_vault_secret" "app_users" {
  count        = var.auth_mode == "jwt" ? 1 : 0
  name         = var.app_users_secret_name
  key_vault_id = azurerm_key_vault.main.id
  value        = data.external.hashed_users[0].result.app_users_json
  depends_on   = [azurerm_role_assignment.deployer_kv_secrets_officer]
}

###############################################################################
# auth_mode = "azuread" secret (the app registration itself lives in azuread.tf)
###############################################################################

resource "azurerm_key_vault_secret" "aad_client_secret" {
  count        = var.auth_mode == "azuread" ? 1 : 0
  name         = "aad-client-secret"
  key_vault_id = azurerm_key_vault.main.id
  value        = azuread_application_password.main[0].value
  depends_on   = [azurerm_role_assignment.deployer_kv_secrets_officer]
}
