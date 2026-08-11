# Terraform basics

A short, practical introduction for anyone new to Terraform, using this
repo's own `terraform/` directory as the running example. Not a full
Terraform course — just enough to read and modify what's here confidently.

## What Terraform actually is

You write files describing the infrastructure you want ("**desired
state**"). Terraform compares that against what it last knew existed
("**state**") and what's actually in the cloud, then works out the
minimum set of API calls to make reality match your description. You
never write "create a storage account, then create a container in it" —
you write "here is a storage account, here is a container that belongs to
it," and Terraform figures out the order and the API calls.

This is the core difference from `deploy.sh`: a bash script is a list of
**steps**. A Terraform configuration is a description of an **end state**.

## The core building blocks

### Providers

A provider is a plugin that knows how to talk to a specific API — `azurerm`
for Azure Resource Manager, `azuread` for Microsoft Entra ID, `azapi` for
raw ARM calls not yet covered by `azurerm`. This repo uses three, declared
in `terraform/versions.tf`:

```hcl
required_providers {
  azurerm = { source = "hashicorp/azurerm", version = "~> 3.100" }
  azuread = { source = "hashicorp/azuread", version = "~> 2.47" }
  azapi   = { source = "azure/azapi",       version = "~> 1.13" }
}
```

### Resources

A `resource` block is something Terraform creates and manages — it exists
because your configuration says so, and if you delete the block, Terraform
deletes the real thing on the next `apply`. Every Azure resource in this
project's `terraform/*.tf` files is one of these, for example
(`terraform/main.tf`):

```hcl
resource "azurerm_resource_group" "main" {
  name     = local.rg_name
  location = var.location
}
```

`"azurerm_resource_group"` is the resource *type* (defined by the
provider). `"main"` is the *local name* you chose — how you refer to this
specific resource elsewhere in your configuration, e.g.
`azurerm_resource_group.main.name`, `azurerm_resource_group.main.location`.

### Data sources

A `data` block *reads* something that already exists, without managing
it. This repo reads the currently-authenticated Azure identity
(`terraform/versions.tf`):

```hcl
data "azurerm_client_config" "current" {}
```

then uses `data.azurerm_client_config.current.tenant_id` elsewhere. Notice
the `data.` prefix when referencing it — that's what distinguishes a
reference to a data source from a reference to a resource.

### Variables

Inputs to your configuration, declared once (`terraform/variables.tf`) and
supplied via `.tfvars` files, `-var` flags, or `TF_VAR_*` environment
variables:

```hcl
variable "location" {
  description = "Azure region for all resources"
  type        = string
  default     = "eastus"
}
```

Reference it anywhere as `var.location`.

### Outputs

Values Terraform prints after `apply`, and that other tools (or a CI/CD
pipeline) can read back out — `terraform/outputs.tf`:

```hcl
output "web_app_url" {
  value = "https://${azurerm_container_app.main.ingress[0].fqdn}"
}
```

After `apply`, `terraform output web_app_url` prints it; `azure-pipelines.yml`
uses this exact pattern to find the ACR name for the image-build stage.

### Locals

Named expressions, computed once, used many times — not inputs (like
variables), just a way to avoid repeating yourself. `terraform/main.tf`:

```hcl
locals {
  function_app_name = "func-${var.prefix}-${local.suffix}"
}
```

### State

Terraform's record of what it's created and each resource's last-known
properties. By default this is a local file (`terraform.tfstate`); this
repo configures a **remote backend** instead (`terraform/versions.tf`'s
`backend "azurerm"` block) — state lives in an Azure Storage blob instead
of on one person's laptop, so a team (or a CI/CD pipeline) shares one
source of truth. See `terraform/bootstrap/` for how that storage account
gets created — Terraform can't create the place it stores its own state
before that place exists, which is why bootstrapping is a separate,
smaller step.

**Never edit `.tfstate` by hand and never lose it** — it's the only record
Terraform has of "what's already out there." This repo's `.gitignore`
correctly excludes it from source control specifically because it belongs
in the remote backend, not in git.

## The core workflow

```bash
terraform init      # downloads providers, connects to the backend
terraform plan       # shows what WOULD change — nothing changes yet
terraform apply      # makes the real infrastructure match the config
terraform destroy    # tears down everything Terraform is managing
```

`plan` is the step with no equivalent in `deploy.sh` — a dry run that
diffs desired state, current state, and real infrastructure, and shows
you exactly what's about to happen: `+` create, `~` update in place, `-`
destroy, `-/+` destroy-and-recreate.

## Reading this repo's Terraform

Suggested order, if you're going through `terraform/` for the first time:

1. `versions.tf` — providers and backend (the "how does Terraform even
   talk to Azure" plumbing)
2. `variables.tf` — every input, with descriptions (read this like a
   config file's documentation)
3. `main.tf` — resource group, naming, the two managed identities
4. `storage.tf`, `cosmos.tf`, `keyvault.tf` — the data layer, in the same
   order `deploy.sh` creates them
5. `function_app.tf`, `container_app.tf` — the compute layer
6. `role_assignments.tf` — every piece of managed-identity wiring, in one
   place (compare to how this same wiring is scattered across several
   `create_*` functions in `deploy.sh`)
7. `monitoring.tf`, `alerts.tf`, `dashboard.tf` — observability
8. `azuread.tf` — everything specific to `auth_mode = "azuread"`,
   including the one resource (`azapi_resource.container_app_auth`) that
   needed a provider other than `azurerm`
9. `outputs.tf` — what you get back after `apply`

## A few patterns specific to this configuration, worth noticing

**Conditional resources with `count`.** Several resources only exist for
one `auth_mode` or the other:

```hcl
resource "azurerm_key_vault_secret" "jwt_signing_key" {
  count = var.auth_mode == "jwt" ? 1 : 0
  # ...
}
```

`count = 0` means "don't create this at all." Referencing it elsewhere
needs an index: `azurerm_key_vault_secret.jwt_signing_key[0].id`.

**Dynamic blocks for repeated nested config.** `container_app.tf` loops
over a map of environment variables instead of writing one `env { }` block
per variable by hand:

```hcl
dynamic "env" {
  for_each = local.web_app_env_vars
  content {
    name  = env.key
    value = env.value
  }
}
```

**Shelling out for logic Terraform can't express.** There's no built-in
PBKDF2 password hashing function in HCL, so `keyvault.tf` uses an
`external` data source to run a small Python script
(`terraform/scripts/hash_users.py`) and read its JSON output back into
Terraform. This is a genuine escape hatch, used sparingly — most
configurations never need it.

**Reaching for a different provider when one resource isn't covered
yet.** `azuread.tf`'s Container Apps auth config uses `azapi_resource`
(generic ARM passthrough) because `azurerm` doesn't yet have a dedicated
resource for that specific Azure feature. This is a normal, supported
pattern — not a workaround to be embarrassed about.

## Where to go from here

- [Terraform's own tutorials](https://developer.hashicorp.com/terraform/tutorials) —
  HashiCorp's official learning path, vendor-neutral fundamentals first.
- [AzureRM provider documentation](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs) —
  the authoritative reference for every resource type used here.
- [AzureAD provider documentation](https://registry.terraform.io/providers/hashicorp/azuread/latest/docs) —
  same, for the Entra ID resources in `azuread.tf`.
- [Terraform style conventions](https://developer.hashicorp.com/terraform/language/style) —
  what `terraform fmt` enforces, and why.
- `../docs/journey-portal-to-terraform.md` — the narrative for *why* this
  project has three deployment methods, useful as presentation material.
