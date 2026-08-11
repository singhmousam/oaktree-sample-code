# Terraform deployment

This is a full alternative to `deploy.sh` / `azure-pipelines.yml`'s Terraform
path — same architecture, same resources, same two auth modes
(`auth_mode`) and two app stacks (`app_stack`), managed declaratively
instead of imperatively. See `../docs/journey-portal-to-terraform.md` for
why you'd pick one over the other, and `../docs/terraform-basics.md` if
Terraform itself is new to you.

**A note on how this was built and how confident to be in it:** every
resource here was written against Microsoft's and HashiCorp's documented
schemas (checked during writing, not recalled from memory), and the whole
configuration was checked for HCL syntax errors and cross-file resource
reference consistency. It was **not** run through `terraform init`/`plan`
against a real Azure subscription — the environment that wrote this has no
network access to `registry.terraform.io`, so the provider schemas
themselves couldn't be checked. One resource in particular,
`azapi_resource.container_app_auth` in `azuread.tf` (Container Apps' Easy
Auth config — azurerm has no native resource for it yet), is flagged there
as the least-verified part of this whole config. Run `terraform plan`
before trusting any of this in a real environment, exactly like you would
(and should) with Terraform written by anyone else.

## One-time setup

### 1. Bootstrap the state backend

Terraform's `azurerm` backend stores state *in* a storage account —
meaning Terraform can't create the place it stores its own state before
that place exists. `terraform/bootstrap/` is a tiny, separate Terraform
config (local state, run once, by hand) that creates just enough to solve
that: a resource group + storage account + blob container.

```bash
cd terraform/bootstrap
terraform init
terraform apply
terraform output backend_config
```

Copy the four values it prints into `terraform/backend.hcl` (gitignored —
create it from the template below) or into your CI/CD variable group (see
below):

```hcl
# terraform/backend.hcl
resource_group_name  = "rg-filedemo-tfstate"
storage_account_name = "sttfstatefiledemoXXXXXX"
container_name        = "tfstate"
key                    = "azure-demo-app.tfstate"
```

### 2. Grant the state storage account's data-plane role

The main config's backend auth uses your (or the pipeline's) own Azure AD
identity via RBAC, not a storage account key — consistent with the
keyless philosophy of the rest of this project. Grant yourself (or the
pipeline's service principal) **Storage Blob Data Contributor** on the
state storage account:

```bash
az role assignment create \
  --assignee <your-user-or-service-principal-object-id> \
  --role "Storage Blob Data Contributor" \
  --scope "$(az storage account show -g rg-filedemo-tfstate -n <storage-account-name> --query id -o tsv)"
```

### 3. Local first run

```bash
cd terraform
terraform init -backend-config=backend.hcl
cp terraform.tfvars.example terraform.tfvars   # then edit it
```

**On a genuinely first-ever apply, do it in two steps** — the Container
App and Function App reference container images that need to already
exist in an ACR that this same config creates, so a single full apply on
a brand-new environment will fail trying to pull an image that doesn't
exist yet (this is a normal, expected Terraform-and-containers ordering
problem, not a bug — see the `EnsureFoundation` stage comment in
`azure-pipelines.yml` for the CI/CD equivalent of this same two-step
dance, done automatically):

```bash
# Step 1: just enough to have somewhere to push images
terraform apply -target=azurerm_resource_group.main -target=azurerm_container_registry.main

# Step 2: build and push the images (reuses deploy.sh's directories directly)
ACR_NAME=$(terraform output -raw acr_login_server | cut -d. -f1)
az acr build -r "$ACR_NAME" -t function-app:latest ../function_app
az acr build -r "$ACR_NAME" -t fastapi-app:latest ../fastapi_app   # or dotnet-app:latest ../dotnet_app

# Step 3: everything else
terraform apply
```

Every subsequent `terraform apply` (after new image pushes, or config
changes) is just `terraform apply` — the two-step dance is only needed
once per environment.

## Day-to-day usage

```bash
terraform plan   # see what would change
terraform apply  # apply it
terraform destroy  # tear everything down (bootstrap/ state backend is separate — see below)
```

Switch `app_stack` or `auth_mode` in `terraform.tfvars` and `terraform
apply` again — Terraform diffs the current state against the new
configuration and only changes what needs to change, unlike `deploy.sh`
which re-runs every `az` command every time.

## CI/CD (Azure Pipelines)

See `../azure-pipelines.yml` at the repo root and the checklist below for
everything it needs to actually run.

### Required: Azure DevOps setup checklist

1. **Service connection** (Project Settings > Service connections > New >
   Azure Resource Manager). Use **Workload identity federation** (OIDC) —
   not a stored client secret — if your Azure DevOps organization supports
   it; it's the modern, keyless equivalent of everything else in this
   project. Name it to match `azureServiceConnection` in the variable
   group below.

   **Permissions the service principal behind this connection needs:**
   - **Contributor** on the target subscription (or resource group, if you
     pre-create it) — to create every Azure resource.
   - **User Access Administrator** (or the narrower **Role Based Access
     Control Administrator**) on the same scope — Terraform creates role
     assignments (`azurerm_role_assignment`, `azurerm_cosmosdb_sql_role_assignment`),
     which plain Contributor can't do.
   - **Storage Blob Data Contributor** on the state storage account from
     bootstrap — to read/write Terraform state.
   - If `auth_mode = "azuread"`: an Entra ID directory role that can
     register applications — **Application Administrator** or **Cloud
     Application Administrator** (or your tenant allowing members to
     register apps by default). This is a *different* permission model
     than the subscription roles above — same reasoning as
     `docs/azure-ad-setup.md`'s explanation of why `scripts/setup_azure_ad.sh`
     is a separate script from `deploy.sh`. If the pipeline's service
     principal doesn't have this and you're using `auth_mode = "azuread"`,
     the `Plan`/`Apply` stages will fail on the `azuread_application`
     resource specifically — everything else will still work.

2. **Variable group** (Pipelines > Library > Variable groups), named
   `terraform-azure-demo-app` to match `azure-pipelines.yml`:

   | Variable | Example | Secret? |
   |---|---|---|
   | `azureServiceConnection` | `azure-demo-app-connection` | no |
   | `tfStateResourceGroup` | `rg-filedemo-tfstate` | no |
   | `tfStateStorageAccount` | `sttfstatefiledemoabc123` | no |
   | `tfStateContainer` | `tfstate` | no |
   | `tfStateKey` | `azure-demo-app.tfstate` | no |
   | `prefix` | `filedemo` | no |
   | `location` | `eastus` | no |
   | `appStack` | `python` or `dotnet` | no |
   | `authMode` | `jwt` or `azuread` | no |
   | `alertEmailAddress` | `ops-team@example.com` | recommended |

   `demo_users` and (if `auth_mode=azuread`) `aad_user_role_assignments`
   are complex types that don't fit a flat variable group cleanly — leave
   them at their `terraform.tfvars.example` defaults for a demo pipeline,
   or set a `TF_VAR_demo_users` secret variable containing the whole map
   as a JSON string (Terraform accepts `TF_VAR_x` env vars for complex
   types as JSON) and reference `$(TF_VAR_demo_users)` similarly in the
   pipeline's `commandOptions`.

3. **Environment with an approval** (Pipelines > Environments > New >
   `azure-demo-app-production`, matching the `Apply` stage in
   `azure-pipelines.yml`). Add a **Approvals** check with whoever should
   sign off before Terraform touches real Azure resources. Without this,
   the pipeline still works — it just applies immediately after a
   successful plan on `main`.

4. **Import the pipeline** (Pipelines > New pipeline > Azure Repos Git >
   this repository > Existing Azure Pipelines YAML file >
   `/azure-pipelines.yml`).

### What happens on a PR vs. a merge to `main`

- **Pull requests**: `Validate` and `Plan` run (through `BuildImages`, so
  the plan reflects real, just-built images) — reviewers can read the
  plan output in the pipeline logs before approving. Nothing is applied.
- **Merge to `main`**: all five stages run, ending with `Apply` — gated by
  the Environment approval from step 3 above, if configured.

## Cleanup

```bash
terraform destroy
```

removes everything the main config created. The state backend from
`terraform/bootstrap/` is deliberately separate and untouched — destroy it
yourself if you're done for good:

```bash
cd terraform/bootstrap
terraform destroy
```
