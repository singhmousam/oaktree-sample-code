###############################################################################
# auth_mode = "azuread" — mirrors scripts/setup_azure_ad.sh + deploy.sh's
# configure_azuread_auth(). Everything here is count = 0 (created and does
# nothing) when auth_mode = "jwt".
#
# One thing this Terraform version does differently than deploy.sh: the
# script had to run *after* the Container App existed, because it needed
# the app's real URL for the redirect URI (Terraform can't know a resource's
# computed attributes before creating it either — but unlike the imperative
# script, Terraform's dependency graph resolves this automatically: the
# redirect_uris reference below is a normal Terraform reference to
# azurerm_container_app.main's computed FQDN, so Terraform creates the
# Container App first, learns its URL, then creates the app registration
# with the right redirect URI, in one `terraform apply` — no two-phase
# bootstrap needed for this part specifically.
###############################################################################

resource "random_uuid" "aad_role_reader" {
  count = var.auth_mode == "azuread" ? 1 : 0
}

resource "random_uuid" "aad_role_writer" {
  count = var.auth_mode == "azuread" ? 1 : 0
}

resource "random_uuid" "aad_role_admin" {
  count = var.auth_mode == "azuread" ? 1 : 0
}

resource "azuread_application" "main" {
  count        = var.auth_mode == "azuread" ? 1 : 0
  display_name = "${var.aad_app_display_name}-${local.suffix}"
  owners       = [data.azurerm_client_config.current.object_id]
  sign_in_audience = "AzureADMyOrg"

  web {
    redirect_uris = ["https://${azurerm_container_app.main.ingress[0].fqdn}/.auth/login/aad/callback"]
  }

  app_role {
    id                   = random_uuid.aad_role_reader[0].result
    allowed_member_types = ["User"]
    display_name         = "Reader"
    description          = "Can view uploaded file records"
    value                = "Reader"
  }

  app_role {
    id                   = random_uuid.aad_role_writer[0].result
    allowed_member_types = ["User"]
    display_name         = "Writer"
    description          = "Can view, upload, and scan the file share"
    value                = "Writer"
  }

  app_role {
    id                   = random_uuid.aad_role_admin[0].result
    allowed_member_types = ["User"]
    display_name         = "Admin"
    description          = "Can view, upload, scan, and delete file records"
    value                = "Admin"
  }
}

resource "azuread_service_principal" "main" {
  count     = var.auth_mode == "azuread" ? 1 : 0
  client_id = azuread_application.main[0].client_id
}

# Valid 1 year, same as scripts/setup_azure_ad.sh's `az ad app credential
# reset --years 1`. Rotate by tainting this resource and re-applying.
resource "azuread_application_password" "main" {
  count          = var.auth_mode == "azuread" ? 1 : 0
  application_id = azuread_application.main[0].id
  display_name   = "terraform-managed"
  end_date_relative = "8760h"
}

# Optional user -> role assignments, from var.aad_user_role_assignments.
# Looked up by UPN; skipped (with a plan-time error, not a silent no-op) if
# the user doesn't exist in the tenant — same "fail loudly" preference as
# deploy.sh, which just logs and moves on. If you'd rather match deploy.sh's
# more forgiving behavior, do the assignment in the Portal instead and leave
# this map empty.
data "azuread_user" "assignees" {
  for_each            = var.aad_user_role_assignments
  user_principal_name = each.key
}

locals {
  aad_role_id_by_name = var.auth_mode == "azuread" ? {
    reader = random_uuid.aad_role_reader[0].result
    writer = random_uuid.aad_role_writer[0].result
    admin  = random_uuid.aad_role_admin[0].result
  } : {}
}

resource "azuread_app_role_assignment" "users" {
  for_each            = var.auth_mode == "azuread" ? var.aad_user_role_assignments : {}
  app_role_id         = local.aad_role_id_by_name[each.value]
  principal_object_id = data.azuread_user.assignees[each.key].object_id
  resource_object_id  = azuread_service_principal.main[0].object_id
}

###############################################################################
# Container Apps built-in authentication (Easy Auth), configured against
# the Entra ID app above. As of this writing, azurerm has no first-class
# resource for the Container Apps authConfig sub-resource, so this uses the
# azapi provider (Microsoft's official generic ARM-passthrough provider —
# the standard escape hatch for Azure features ahead of azurerm's coverage).
#
# *** This is the single least-verified resource in this entire Terraform
# configuration. *** I could not run `terraform plan` against a real Azure
# subscription in the environment that wrote this (no registry.terraform.io
# access), so double-check the api-version and body shape against
# https://learn.microsoft.com/en-us/azure/templates/microsoft.app/containerapps/authconfigs
# before relying on it. If it fails, the CLI-based equivalent in
# deploy.sh's configure_azuread_auth() (`az containerapp auth microsoft
# update` / `az containerapp auth update`) is the well-tested fallback —
# run that by hand against a Terraform-created Container App if needed.
###############################################################################

resource "azapi_resource" "container_app_auth" {
  count     = var.auth_mode == "azuread" ? 1 : 0
  type      = "Microsoft.App/containerApps/authConfigs@2023-05-01"
  name      = "current"
  parent_id = azurerm_container_app.main.id

  body = jsonencode({
    properties = {
      platform = {
        enabled = true
      }
      globalValidation = {
        unauthenticatedClientAction = "RedirectToLoginPage"
        redirectToProvider          = "azureactivedirectory"
      }
      identityProviders = {
        azureActiveDirectory = {
          enabled = true
          registration = {
            clientId                = azuread_application.main[0].client_id
            clientSecretSettingName = "aad-client-secret"
            openIdIssuer            = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}/v2.0"
          }
        }
      }
    }
  })

  depends_on = [azurerm_container_app.main]
}
