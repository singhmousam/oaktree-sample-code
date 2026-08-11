###############################################################################
# Input variables — deliberately named and grouped to mirror config.env, so
# anyone who's used deploy.sh already recognizes every one of these.
###############################################################################

variable "prefix" {
  description = "Short name used as a prefix for every resource (lowercase letters/numbers only)"
  type        = string
  default     = "filedemo"
}

variable "location" {
  description = "Azure region for all resources"
  type        = string
  default     = "eastus"
}

variable "file_share_name" {
  description = "Name of the file share used for uploads"
  type        = string
  default     = "uploads"
}

variable "cosmos_table_name" {
  description = "Name of the Cosmos DB (Table API) table that stores file metadata"
  type        = string
  default     = "filemetadata"
}

variable "timer_schedule" {
  description = "NCRONTAB schedule for the Function's file-share scan"
  type        = string
  default     = "0 */2 * * * *"
}

variable "function_plan_sku" {
  description = "Elastic Premium SKU for the Function App's hosting plan"
  type        = string
  default     = "EP1"
}

variable "cosmos_throughput" {
  description = "Cosmos DB manual throughput (RU/s)"
  type        = number
  default     = 400
}

variable "acr_sku" {
  description = "Azure Container Registry SKU"
  type        = string
  default     = "Basic"
}

variable "storage_sku" {
  description = "Storage account replication SKU"
  type        = string
  default     = "Standard_LRS"
}

variable "app_stack" {
  description = "Which web app implementation to deploy: \"python\" (fastapi_app/) or \"dotnet\" (dotnet_app/)"
  type        = string
  default     = "python"
  validation {
    condition     = contains(["python", "dotnet"], var.app_stack)
    error_message = "app_stack must be \"python\" or \"dotnet\"."
  }
}

variable "fastapi_port" {
  description = "Container ingress port for the Python (FastAPI) stack"
  type        = number
  default     = 8000
}

variable "dotnet_app_port" {
  description = "Container ingress port for the .NET stack"
  type        = number
  default     = 8080
}

###############################################################################
# Auth mode
###############################################################################

variable "auth_mode" {
  description = "\"jwt\" (this app's own login) or \"azuread\" (Microsoft Entra ID via Container Apps built-in auth)"
  type        = string
  default     = "jwt"
  validation {
    condition     = contains(["jwt", "azuread"], var.auth_mode)
    error_message = "auth_mode must be \"jwt\" or \"azuread\"."
  }
}

variable "jwt_secret_name" {
  description = "Key Vault secret name for the JWT signing key (auth_mode=jwt)"
  type        = string
  default     = "jwt-signing-key"
}

variable "app_users_secret_name" {
  description = "Key Vault secret name for the hashed demo user list (auth_mode=jwt)"
  type        = string
  default     = "app-users"
}

variable "access_token_expire_minutes" {
  description = "How long an issued JWT stays valid (auth_mode=jwt)"
  type        = number
  default     = 60
}

variable "demo_users" {
  description = <<-EOT
    Demo accounts for auth_mode=jwt, one map entry per user:
      { username = { password = "...", role = "reader|writer|admin" } }
    Only the PBKDF2 hash of each password is ever sent to Azure (computed in
    local_password_hash.tf) — the plaintext here stays local to whoever runs
    `terraform apply` / whichever CI/CD variable group holds it. Override
    this in terraform.tfvars (gitignored) rather than editing the default.
  EOT
  type = map(object({
    password = string
    role     = string
  }))
  default = {
    reader1 = { password = "ReaderPass!123", role = "reader" }
    writer1 = { password = "WriterPass!123", role = "writer" }
    admin1  = { password = "AdminPass!123", role = "admin" }
  }
  sensitive = true
}

variable "aad_app_display_name" {
  description = "Display name for the Entra ID app registration (auth_mode=azuread)"
  type        = string
  default     = "azure-demo-app-auth"
}

variable "aad_user_role_assignments" {
  description = <<-EOT
    Users to assign to each Entra ID App Role (auth_mode=azuread), as
    { userPrincipalName = "reader|writer|admin" }. Users must already exist
    in your tenant. Leave empty and assign later in the Portal if you'd
    rather not manage this list here.
  EOT
  type    = map(string)
  default = {}
}

###############################################################################
# Monitoring & alerting
###############################################################################

variable "alert_email_address" {
  description = "Email address that receives alert notifications. Leave empty to skip the action group and every alert rule."
  type        = string
  default     = ""
}

variable "log_analytics_retention_days" {
  description = "Log Analytics workspace retention, in days"
  type        = number
  default     = 30
}

###############################################################################
# Image tags — set by CI/CD (see azure-pipelines.yml) to the build ID, so
# every pipeline run that pushes new images also updates the Container App
# / Function App to actually use them. Defaults to "latest" for local/manual
# apply, matching deploy.sh's behavior.
###############################################################################

variable "function_image_tag" {
  description = "Tag of the function-app image in ACR to deploy"
  type        = string
  default     = "latest"
}

variable "web_app_image_tag" {
  description = "Tag of the web app image in ACR to deploy"
  type        = string
  default     = "latest"
}
