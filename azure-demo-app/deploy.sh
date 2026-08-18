#!/usr/bin/env bash
###############################################################################
# deploy.sh — End-to-end deploy (or destroy) of the file-upload demo stack.
#
# Stack:
#   Storage Account + File Share  -> uploads land here
#   Azure Function (container, timer trigger) -> scans the share, writes
#                                                 metadata to Cosmos DB
#   Key Vault                     -> holds the storage account key the
#                                     FastAPI app uses for file-share access,
#                                     plus a JWT signing key and a hashed
#                                     demo user list for the app's own
#                                     login / role-based access control
#   Cosmos DB (Table API)         -> stores file metadata
#   FastAPI app (Container Apps)  -> JWT-protected: reads Cosmos, shows an
#                                     HTML table, can scan the share on
#                                     demand, accept uploads through the
#                                     browser, and (admins only) delete a
#                                     record — reader/writer/admin roles
#   ACR                           -> builds/hosts both container images
#   2x User-Assigned Managed Identity -> all service-to-service auth is via
#                                         managed identity (incl. reading
#                                         Key Vault secrets) — the only
#                                         secret values in the whole stack
#                                         are the ones stored in Key Vault
#
# Usage:
#   ./deploy.sh                 # deploy everything
#   ./deploy.sh --destroy       # tear everything down
#   ./deploy.sh --config other.env   # use a different config file
###############################################################################

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/config.env"
STATE_FILE="${SCRIPT_DIR}/.deploy_state"
DESTROY=false

###############################################################################
# Argument parsing
###############################################################################
while [[ $# -gt 0 ]]; do
  case "$1" in
    --destroy) DESTROY=true; shift ;;
    --config) CONFIG_FILE="$2"; shift 2 ;;
    -h|--help)
      grep '^#' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

# shellcheck source=/dev/null
source "$CONFIG_FILE"

###############################################################################
# Derive resource names. A random suffix is generated once and persisted in
# .deploy_state so that re-running deploy.sh (or destroy) is idempotent and
# always targets the same set of resources.
###############################################################################
if [[ -f "$STATE_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$STATE_FILE"
else
  SUFFIX="$(python3 -c "import secrets; print(secrets.token_hex(3))")"
  echo "SUFFIX=${SUFFIX}" > "$STATE_FILE"
fi

RG_NAME="rg-${PREFIX}-${SUFFIX}"
ACR_NAME="acr${PREFIX}${SUFFIX}"                                   # alnum only
STORAGE_NAME="$(echo "st${PREFIX}${SUFFIX}" | cut -c1-24)"         # <=24 chars, alnum
COSMOS_NAME="cosmos-${PREFIX}-${SUFFIX}"
KV_NAME="$(echo "kv-${PREFIX}-${SUFFIX}" | cut -c1-24)"
KV_NAME="${KV_NAME%-}"                                              # no trailing hyphen
STORAGE_KEY_SECRET_NAME="storage-account-key"
ID_FUNC_NAME="id-func-${PREFIX}-${SUFFIX}"
ID_API_NAME="id-api-${PREFIX}-${SUFFIX}"
PLAN_NAME="plan-func-${PREFIX}-${SUFFIX}"
FUNCTION_APP_NAME="func-${PREFIX}-${SUFFIX}"
CAE_NAME="cae-${PREFIX}-${SUFFIX}"
CONTAINERAPP_NAME="ca-${PREFIX}-${SUFFIX}"
LOG_ANALYTICS_NAME="log-${PREFIX}-${SUFFIX}"
APP_INSIGHTS_NAME="appi-${PREFIX}-${SUFFIX}"
ACTION_GROUP_NAME="ag-${PREFIX}-${SUFFIX}"
DASHBOARD_NAME="dash-${PREFIX}-${SUFFIX}"
APIM_NAME="apim-${PREFIX}-${SUFFIX}"
APIM_API_ID="webapp-api"
APIM_PRODUCT_ID="webapp-product"
APIM_SUBSCRIPTION_ID="webapp-subscription"

FUNC_IMAGE="function-app"
FUNC_IMAGE_TAG="latest"
API_IMAGE_TAG="latest"

# APP_STACK picks which implementation is built & deployed as the web app —
# both consume the exact same env vars, Cosmos table, file share, and Key
# Vault secrets, so switching is just a rebuild/redeploy, no infra changes.
if [[ "$APP_STACK" == "dotnet" ]]; then
  API_APP_DIR="${SCRIPT_DIR}/dotnet_app"
  API_IMAGE="dotnet-app"
  WEB_APP_PORT="$DOTNET_APP_PORT"
else
  API_APP_DIR="${SCRIPT_DIR}/fastapi_app"
  API_IMAGE="fastapi-app"
  WEB_APP_PORT="$FASTAPI_PORT"
fi

log()  { echo -e "\n\033[1;34m==>\033[0m $*"; }
ok()   { echo -e "\033[1;32m✓\033[0m $*"; }

###############################################################################
# Helpers
###############################################################################
check_prereqs() {
  command -v az >/dev/null 2>&1 || { echo "Azure CLI ('az') is required."; exit 1; }
  az account show >/dev/null 2>&1 || { echo "Please run 'az login' first."; exit 1; }
  if [[ -n "${SUBSCRIPTION_ID}" ]]; then
    az account set --subscription "${SUBSCRIPTION_ID}"
  fi
  ok "Azure CLI ready, subscription: $(az account show --query name -o tsv)"
}

###############################################################################
# Destroy
###############################################################################
destroy_all() {
  log "Deleting resource group ${RG_NAME} (this deletes every resource in it)"
  if az group show -n "$RG_NAME" >/dev/null 2>&1; then
    az group delete -n "$RG_NAME" --yes --no-wait
    ok "Delete requested (running in background). Check with: az group show -n ${RG_NAME}"
    echo "  Note: Key Vault has soft-delete enabled by default, so '${KV_NAME:-<vault>}'"
    echo "  will remain in a recoverable, soft-deleted state for a retention period"
    echo "  after the group finishes deleting. This doesn't block re-running deploy.sh"
    echo "  (a fresh random suffix is used), but if you want to fully purge it:"
    echo "    az keyvault purge --name <vault-name> --location ${LOCATION}"
  else
    echo "Resource group ${RG_NAME} does not exist — nothing to delete."
  fi
  rm -f "$STATE_FILE"
  ok "Removed local state file. Destroy complete."
  exit 0
}

###############################################################################
# 1. Resource group
###############################################################################
create_resource_group() {
  log "Creating resource group ${RG_NAME} in ${LOCATION}"
  az group create -n "$RG_NAME" -l "$LOCATION" -o none
  ok "Resource group ready"
}

###############################################################################
# 2. ACR
###############################################################################
create_acr() {
  log "Creating Azure Container Registry ${ACR_NAME}"
  az acr create -g "$RG_NAME" -n "$ACR_NAME" --sku "$ACR_SKU" -o none
  ACR_LOGIN_SERVER="$(az acr show -n "$ACR_NAME" --query loginServer -o tsv)"
  ok "ACR ready: ${ACR_LOGIN_SERVER}"
}

###############################################################################
# 3. Managed identities
###############################################################################
create_identities() {
  log "Creating user-assigned managed identities"
  az identity create -g "$RG_NAME" -n "$ID_FUNC_NAME" -o none
  az identity create -g "$RG_NAME" -n "$ID_API_NAME" -o none

  ID_FUNC_ID="$(az identity show -g "$RG_NAME" -n "$ID_FUNC_NAME" --query id -o tsv)"
  ID_FUNC_CLIENT_ID="$(az identity show -g "$RG_NAME" -n "$ID_FUNC_NAME" --query clientId -o tsv)"
  ID_FUNC_PRINCIPAL_ID="$(az identity show -g "$RG_NAME" -n "$ID_FUNC_NAME" --query principalId -o tsv)"

  ID_API_ID="$(az identity show -g "$RG_NAME" -n "$ID_API_NAME" --query id -o tsv)"
  ID_API_CLIENT_ID="$(az identity show -g "$RG_NAME" -n "$ID_API_NAME" --query clientId -o tsv)"
  ID_API_PRINCIPAL_ID="$(az identity show -g "$RG_NAME" -n "$ID_API_NAME" --query principalId -o tsv)"

  ok "Identities ready (func: ${ID_FUNC_CLIENT_ID}, api: ${ID_API_CLIENT_ID})"
}

###############################################################################
# 4. Storage account + file share
###############################################################################
create_storage() {
  log "Creating storage account ${STORAGE_NAME} and file share ${FILE_SHARE_NAME}"
  az storage account create \
    -g "$RG_NAME" -n "$STORAGE_NAME" -l "$LOCATION" \
    --sku "$STORAGE_SKU" --kind StorageV2 -o none

  # Share creation needs a data-plane credential; the deploying user's own
  # az login context is used here just for this one-time setup step.
  az storage share-rm create \
    -g "$RG_NAME" --storage-account "$STORAGE_NAME" \
    --name "$FILE_SHARE_NAME" --quota 10 -o none

  STORAGE_ID="$(az storage account show -g "$RG_NAME" -n "$STORAGE_NAME" --query id -o tsv)"
  ok "Storage account and file share ready"
}

###############################################################################
# 5. Cosmos DB (Table API)
###############################################################################
create_cosmos() {
  log "Creating Cosmos DB account ${COSMOS_NAME} (Table API)"
  az cosmosdb create \
    -g "$RG_NAME" -n "$COSMOS_NAME" \
    --capabilities EnableTable \
    --locations regionName="$LOCATION" failoverPriority=0 isZoneRedundant=False \
    -o none

  az cosmosdb table create \
    -g "$RG_NAME" -a "$COSMOS_NAME" \
    -n "$COSMOS_TABLE_NAME" --throughput "$COSMOS_THROUGHPUT" -o none

  COSMOS_ID="$(az cosmosdb show -g "$RG_NAME" -n "$COSMOS_NAME" --query id -o tsv)"
  COSMOS_TABLE_ENDPOINT="https://${COSMOS_NAME}.table.cosmos.azure.com:443/"
  ok "Cosmos DB ready: ${COSMOS_TABLE_ENDPOINT}"
}

###############################################################################
# 5b. Key Vault — stores the storage account key that the FastAPI app's
#     scan/upload features use to talk to the file share, plus the JWT
#     signing key and the hashed demo user list for the app's own login.
###############################################################################
create_keyvault() {
  log "Creating Key Vault ${KV_NAME}"
  az keyvault create \
    -g "$RG_NAME" -n "$KV_NAME" -l "$LOCATION" \
    --enable-rbac-authorization true -o none

  KV_ID="$(az keyvault show -g "$RG_NAME" -n "$KV_NAME" --query id -o tsv)"
  KV_URI="$(az keyvault show -g "$RG_NAME" -n "$KV_NAME" --query properties.vaultUri -o tsv)"

  # RBAC-mode vaults deny everyone (including the creator) by default, so the
  # deploying user needs a role here just to write the secrets below.
  DEPLOYER_OBJECT_ID="$(az ad signed-in-user show --query id -o tsv 2>/dev/null || true)"
  if [[ -z "$DEPLOYER_OBJECT_ID" ]]; then
    echo "  Could not resolve your user object id (are you signed in as a service principal?)."
    echo "  Grant yourself 'Key Vault Secrets Officer' on ${KV_NAME} manually, then re-run."
    exit 1
  fi
  az role assignment create --assignee-object-id "$DEPLOYER_OBJECT_ID" --assignee-principal-type User \
    --role "Key Vault Secrets Officer" --scope "$KV_ID" -o none

  log "Waiting for RBAC role propagation (~20s)"
  sleep 20

  log "Storing the storage account key as a Key Vault secret"
  STORAGE_KEY="$(az storage account keys list -g "$RG_NAME" --account-name "$STORAGE_NAME" --query "[0].value" -o tsv)"
  az keyvault secret set --vault-name "$KV_NAME" --name "$STORAGE_KEY_SECRET_NAME" --value "$STORAGE_KEY" -o none

  if [[ "$AUTH_MODE" == "jwt" ]]; then
    log "Generating a JWT signing key and storing it in Key Vault"
    JWT_SECRET_VALUE="$(python3 -c "import secrets; print(secrets.token_hex(32))")"
    az keyvault secret set --vault-name "$KV_NAME" --name "$JWT_SECRET_NAME" --value "$JWT_SECRET_VALUE" -o none

    log "Hashing demo user passwords and storing them in Key Vault (plaintext never leaves this machine)"
    USERS_JSON="$(printf '%s\n' "$DEMO_USERS" | python3 "${SCRIPT_DIR}/scripts/generate_users_secret.py")"
    az keyvault secret set --vault-name "$KV_NAME" --name "$APP_USERS_SECRET_NAME" --value "$USERS_JSON" -o none
  fi

  ok "Key Vault ready: ${KV_URI}"
}

###############################################################################
# 5c. Log Analytics workspace — created explicitly (rather than letting
#     Container Apps auto-create one) so its name is known, its retention is
#     controlled, and Application Insights can be workspace-based on it too.
#     This is the backing store for both platform logs and any app logs.
###############################################################################
create_log_analytics() {
  log "Creating Log Analytics workspace ${LOG_ANALYTICS_NAME}"
  az monitor log-analytics workspace create \
    -g "$RG_NAME" -n "$LOG_ANALYTICS_NAME" -l "$LOCATION" \
    --retention-time "$LOG_ANALYTICS_RETENTION_DAYS" -o none

  LOG_ANALYTICS_ID="$(az monitor log-analytics workspace show -g "$RG_NAME" -n "$LOG_ANALYTICS_NAME" --query id -o tsv)"
  LOG_ANALYTICS_CUSTOMER_ID="$(az monitor log-analytics workspace show -g "$RG_NAME" -n "$LOG_ANALYTICS_NAME" --query customerId -o tsv)"
  LOG_ANALYTICS_SHARED_KEY="$(az monitor log-analytics workspace get-shared-keys -g "$RG_NAME" -n "$LOG_ANALYTICS_NAME" --query primarySharedKey -o tsv)"

  ok "Log Analytics workspace ready: ${LOG_ANALYTICS_NAME}"
}

###############################################################################
# 5d. Application Insights (workspace-based, on the workspace above) — wired
#     into the Function App via a single app setting
#     (APPLICATIONINSIGHTS_CONNECTION_STRING). The Functions host recognizes
#     this automatically: request/failure/duration/exception telemetry
#     starts flowing with no code change. The web app doesn't get SDK-level
#     instrumentation here (that would need an actual code change in
#     fastapi_app/dotnet_app) — its health is covered by Container Apps'
#     platform metrics and console/system logs instead. See README.
###############################################################################
create_app_insights() {
  log "Creating Application Insights ${APP_INSIGHTS_NAME} (workspace-based)"
  az extension add --name application-insights --upgrade -o none 2>/dev/null || true
  az monitor app-insights component create \
    --app "$APP_INSIGHTS_NAME" -g "$RG_NAME" -l "$LOCATION" \
    --workspace "$LOG_ANALYTICS_ID" \
    --kind web \
    -o none

  APP_INSIGHTS_CONNECTION_STRING="$(az monitor app-insights component show \
    --app "$APP_INSIGHTS_NAME" -g "$RG_NAME" --query connectionString -o tsv)"

  ok "Application Insights ready: ${APP_INSIGHTS_NAME}"
}

###############################################################################
# 6. Role assignments (all service-to-service access is managed-identity
#    based; the storage account key held in Key Vault is the only secret
#    value anywhere in the stack, and only the FastAPI identity may read it)
###############################################################################
assign_roles() {
  log "Assigning RBAC roles to managed identities"

  # --- ACR pull, for both identities ---
  az role assignment create --assignee-object-id "$ID_FUNC_PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
    --role "AcrPull" --scope "$(az acr show -n "$ACR_NAME" --query id -o tsv)" -o none
  az role assignment create --assignee-object-id "$ID_API_PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
    --role "AcrPull" --scope "$(az acr show -n "$ACR_NAME" --query id -o tsv)" -o none

  # --- Storage: Function identity needs the runtime's own storage roles
  #     (for identity-based AzureWebJobsStorage) plus file share read access ---
  for role in "Storage Blob Data Owner" "Storage Queue Data Contributor" "Storage Table Data Contributor" "Storage File Data Privileged Contributor"; do
    az role assignment create --assignee-object-id "$ID_FUNC_PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
      --role "$role" --scope "$STORAGE_ID" -o none
  done

  # --- Key Vault: only the FastAPI identity can read the storage key secret ---
  az role assignment create --assignee-object-id "$ID_API_PRINCIPAL_ID" --assignee-principal-type ServicePrincipal \
    --role "Key Vault Secrets User" --scope "$KV_ID" -o none

  # --- Cosmos DB data-plane RBAC (works for the Table API too — it shares
  #     the same account-level data-plane role system). The API identity now
  #     gets Contributor (not just Reader) because the FastAPI app's new
  #     "scan now" and "upload" features write records directly, in addition
  #     to the Function still writing on its own timer schedule. ---
  CONTRIBUTOR_ROLE_ID="00000000-0000-0000-0000-000000000002"   # built-in: Data Contributor

  az cosmosdb sql role assignment create \
    -g "$RG_NAME" -a "$COSMOS_NAME" \
    --role-definition-id "$CONTRIBUTOR_ROLE_ID" \
    --principal-id "$ID_FUNC_PRINCIPAL_ID" \
    --scope "$COSMOS_ID" -o none

  az cosmosdb sql role assignment create \
    -g "$RG_NAME" -a "$COSMOS_NAME" \
    --role-definition-id "$CONTRIBUTOR_ROLE_ID" \
    --principal-id "$ID_API_PRINCIPAL_ID" \
    --scope "$COSMOS_ID" -o none

  ok "Role assignments complete"
}

###############################################################################
# 7. Build & push both container images (built inside ACR — no local Docker needed)
###############################################################################
build_images() {
  log "Building and pushing the Function App image"
  az acr build -r "$ACR_NAME" -t "${FUNC_IMAGE}:${FUNC_IMAGE_TAG}" "${SCRIPT_DIR}/function_app" -o none

  log "Building and pushing the web app image (${APP_STACK} stack)"
  az acr build -r "$ACR_NAME" -t "${API_IMAGE}:${API_IMAGE_TAG}" "$API_APP_DIR" -o none

  ok "Both images built and pushed to ${ACR_LOGIN_SERVER}"
}

###############################################################################
# 8. Deploy the Function App (Elastic Premium Linux plan, custom container)
###############################################################################
deploy_function() {
  log "Creating Function App hosting plan (${FUNCTION_PLAN_SKU}, Linux)"
  az functionapp plan create \
    -g "$RG_NAME" -n "$PLAN_NAME" --sku "$FUNCTION_PLAN_SKU" --is-linux -o none

  log "Creating Function App ${FUNCTION_APP_NAME}"
  az functionapp create \
    -g "$RG_NAME" -n "$FUNCTION_APP_NAME" \
    --plan "$PLAN_NAME" \
    --functions-version 4 \
    --image "${ACR_LOGIN_SERVER}/${FUNC_IMAGE}:${FUNC_IMAGE_TAG}" \
    --assign-identity "$ID_FUNC_ID" \
    -o none

  log "Configuring image pull from ACR via the managed identity (no admin creds)"
  az resource update \
    --ids "$(az functionapp show -g "$RG_NAME" -n "$FUNCTION_APP_NAME" --query id -o tsv)" \
    --set properties.siteConfig.acrUseManagedIdentityCreds=true \
    --set properties.siteConfig.acrUserManagedIdentityID="$ID_FUNC_CLIENT_ID" \
    -o none

  log "Configuring identity-based settings (no connection strings / keys)"
  az functionapp config appsettings set -g "$RG_NAME" -n "$FUNCTION_APP_NAME" --settings \
    "AzureWebJobsStorage__accountName=${STORAGE_NAME}" \
    "AzureWebJobsStorage__credential=managedidentity" \
    "AzureWebJobsStorage__clientId=${ID_FUNC_CLIENT_ID}" \
    "AZURE_CLIENT_ID=${ID_FUNC_CLIENT_ID}" \
    "STORAGE_ACCOUNT_NAME=${STORAGE_NAME}" \
    "FILE_SHARE_NAME=${FILE_SHARE_NAME}" \
    "COSMOS_TABLE_ENDPOINT=${COSMOS_TABLE_ENDPOINT}" \
    "COSMOS_TABLE_NAME=${COSMOS_TABLE_NAME}" \
    "TIMER_SCHEDULE=${TIMER_SCHEDULE}" \
    "FUNCTIONS_WORKER_RUNTIME=python" \
    "APPLICATIONINSIGHTS_CONNECTION_STRING=${APP_INSIGHTS_CONNECTION_STRING}" \
    -o none

  ok "Function App deployed: ${FUNCTION_APP_NAME}"
}

###############################################################################
# 9. Deploy the web app (Azure Container Apps) — Python or .NET per APP_STACK.
#    See README's "Why Container Apps" section for why this hosting choice
#    is shared by both stacks instead of putting .NET on Azure App Service.
###############################################################################
deploy_fastapi() {
  log "Ensuring Container Apps extension/providers are ready"
  az extension add --name containerapp --upgrade -o none 2>/dev/null || true
  az provider register --namespace Microsoft.App -o none
  az provider register --namespace Microsoft.OperationalInsights -o none

  log "Creating Container Apps environment ${CAE_NAME}"
  az containerapp env create -g "$RG_NAME" -n "$CAE_NAME" -l "$LOCATION" \
    --logs-workspace-id "$LOG_ANALYTICS_CUSTOMER_ID" \
    --logs-workspace-key "$LOG_ANALYTICS_SHARED_KEY" \
    -o none

  log "Creating Container App ${CONTAINERAPP_NAME} (${APP_STACK} stack)"
  az containerapp create \
    -g "$RG_NAME" -n "$CONTAINERAPP_NAME" \
    --environment "$CAE_NAME" \
    --image "${ACR_LOGIN_SERVER}/${API_IMAGE}:${API_IMAGE_TAG}" \
    --target-port "$WEB_APP_PORT" \
    --ingress external \
    --min-replicas 1 \
    --registry-server "$ACR_LOGIN_SERVER" \
    --registry-identity "$ID_API_ID" \
    --user-assigned "$ID_API_ID" \
    --env-vars \
      "AZURE_CLIENT_ID=${ID_API_CLIENT_ID}" \
      "COSMOS_TABLE_ENDPOINT=${COSMOS_TABLE_ENDPOINT}" \
      "COSMOS_TABLE_NAME=${COSMOS_TABLE_NAME}" \
      "KEY_VAULT_URL=${KV_URI}" \
      "STORAGE_KEY_SECRET_NAME=${STORAGE_KEY_SECRET_NAME}" \
      "STORAGE_ACCOUNT_NAME=${STORAGE_NAME}" \
      "FILE_SHARE_NAME=${FILE_SHARE_NAME}" \
      "AUTH_MODE=${AUTH_MODE}" \
      "JWT_SECRET_NAME=${JWT_SECRET_NAME}" \
      "APP_USERS_SECRET_NAME=${APP_USERS_SECRET_NAME}" \
      "ACCESS_TOKEN_EXPIRE_MINUTES=${ACCESS_TOKEN_EXPIRE_MINUTES}" \
    -o none

  APP_URL="https://$(az containerapp show -g "$RG_NAME" -n "$CONTAINERAPP_NAME" --query properties.configuration.ingress.fqdn -o tsv)"
  ok "Web app deployed (${APP_STACK} stack): ${APP_URL}"
}

###############################################################################
# 9b. Configure Microsoft Entra ID authentication on the Container App
#     (only when AUTH_MODE=azuread — see docs/azure-ad-setup.md). Runs
#     scripts/setup_azure_ad.sh automatically the first time, since it needs
#     the Container App's URL (now known) for the redirect URI. If you ran
#     that script yourself ahead of time, its output is reused as-is.
###############################################################################
configure_azuread_auth() {
  if [[ "$AUTH_MODE" != "azuread" ]]; then
    return 0
  fi

  local state_file="${SCRIPT_DIR}/.azuread_state"
  if [[ ! -f "$state_file" ]]; then
    log "AUTH_MODE=azuread and no prior Azure AD setup found — running scripts/setup_azure_ad.sh"
    echo "  (This step registers an app in Entra ID and needs directory permission"
    echo "  to do so — separate from the Contributor role used for everything else"
    echo "  in this script. See docs/azure-ad-setup.md if it fails here.)"
    "${SCRIPT_DIR}/scripts/setup_azure_ad.sh" \
      --redirect-uri "${APP_URL}/.auth/login/aad/callback" \
      --display-name "${AAD_APP_DISPLAY_NAME}-${SUFFIX}"
  fi

  # shellcheck source=/dev/null
  source "$state_file"   # provides AAD_APP_ID, AAD_TENANT_ID, AAD_CLIENT_SECRET

  log "Storing the Azure AD client secret in Key Vault"
  az keyvault secret set --vault-name "$KV_NAME" --name "aad-client-secret" --value "$AAD_CLIENT_SECRET" -o none

  log "Referencing the Key Vault secret from the Container App (no secret in plain env vars)"
  az containerapp secret set \
    -n "$CONTAINERAPP_NAME" -g "$RG_NAME" \
    --secrets "aad-client-secret=keyvaultref:${KV_URI}secrets/aad-client-secret,identityref:${ID_API_ID}" \
    -o none

  log "Enabling Microsoft Entra ID authentication on the Container App"
  az containerapp auth microsoft update \
    -g "$RG_NAME" -n "$CONTAINERAPP_NAME" \
    --client-id "$AAD_APP_ID" \
    --client-secret-name "aad-client-secret" \
    --tenant-id "$AAD_TENANT_ID" \
    --yes -o none

  az containerapp auth update \
    -g "$RG_NAME" -n "$CONTAINERAPP_NAME" \
    --action RedirectToLoginPage \
    --enabled true \
    -o none

  ok "Microsoft Entra ID authentication enabled on ${CONTAINERAPP_NAME}"
}

###############################################################################
# 9b. API Management — fronts the web app, becomes the only public entry
#     point once restrict_containerapp_to_apim() runs. Skipped entirely if
#     ENABLE_APIM is not "true". See docs/apim-setup.md for the
#     necessity/architecture write-up and the Azure Portal equivalent of
#     every step below.
###############################################################################
create_apim() {
  if [[ "$ENABLE_APIM" != "true" ]]; then
    return 0
  fi

  if [[ "$AUTH_MODE" == "azuread" ]]; then
    echo ""
    echo "  *** AUTH_MODE=azuread + ENABLE_APIM=true ***"
    echo "  The Entra ID app registration's redirect URI was just set to this"
    echo "  Container App's own hostname. Once restrict_containerapp_to_apim()"
    echo "  locks the Container App down to APIM-only traffic, browsers can no"
    echo "  longer reach that hostname directly for the Easy Auth sign-in"
    echo "  callback. This is a known interaction, not a silent failure — see"
    echo "  docs/apim-setup.md's 'Using this with AUTH_MODE=azuread' section"
    echo "  for the redirect-URI update it needs. Continuing anyway."
    echo ""
  fi

  log "Creating API Management instance ${APIM_NAME} (${APIM_SKU} tier)"
  if [[ "$APIM_SKU" == "Developer" || "$APIM_SKU" == "Premium" || "$APIM_SKU" == "Standard" || "$APIM_SKU" == "Basic" ]]; then
    echo "  ${APIM_SKU} tier provisioning is slow — commonly 30-45 minutes for"
    echo "  a new instance. This is normal APIM behavior, not a hang."
  fi

  az apim create \
    -g "$RG_NAME" -n "$APIM_NAME" -l "$LOCATION" \
    --publisher-name "$APIM_PUBLISHER_NAME" \
    --publisher-email "$APIM_PUBLISHER_EMAIL" \
    --sku-name "$APIM_SKU" \
    -o none

  ok "API Management instance ready: ${APIM_NAME}"
}

###############################################################################
# 9c. The API definition — one catch-all API forwarding every path and both
#     HTTP methods this app actually uses (GET, POST) straight to the
#     Container App. APIM doesn't support a true wildcard HTTP method, so
#     this is two operations, each using APIM's documented "/{*path}"
#     catch-all URL template rather than one that would only match /.
###############################################################################
configure_apim_api() {
  if [[ "$ENABLE_APIM" != "true" ]]; then
    return 0
  fi

  log "Creating the API definition (proxies everything to ${CONTAINERAPP_NAME})"
  az apim api create \
    -g "$RG_NAME" --service-name "$APIM_NAME" \
    --api-id "$APIM_API_ID" \
    --path "" \
    --display-name "Web app" \
    --service-url "$APP_URL" \
    --protocols https \
    -o none

  az apim api operation create \
    -g "$RG_NAME" --service-name "$APIM_NAME" --api-id "$APIM_API_ID" \
    --url-template "/{*path}" --method GET \
    --display-name "GET catch-all" \
    --template-parameters name=path type=string required=false \
    -o none

  az apim api operation create \
    -g "$RG_NAME" --service-name "$APIM_NAME" --api-id "$APIM_API_ID" \
    --url-template "/{*path}" --method POST \
    --display-name "POST catch-all" \
    --template-parameters name=path type=string required=false \
    -o none

  ok "API definition ready (GET/POST, every path, forwarded to the web app)"
}

###############################################################################
# 9d. Product, policies, and a subscription key. This is where rate
#     limiting, the subscription-key (API key) requirement, and (if
#     configured) client-IP allowlisting for calling APIM itself all live —
#     APIM applies policies at the product or API scope, not per-request
#     code, so all three are pure configuration.
###############################################################################
configure_apim_product_and_policies() {
  if [[ "$ENABLE_APIM" != "true" ]]; then
    return 0
  fi

  log "Creating product '${APIM_PRODUCT_ID}' (subscription required: ${APIM_REQUIRE_SUBSCRIPTION_KEY})"
  az apim product create \
    -g "$RG_NAME" --service-name "$APIM_NAME" \
    --product-id "$APIM_PRODUCT_ID" \
    --product-name "Web app" \
    --description "Access to the demo web app through APIM" \
    --subscription-required "$APIM_REQUIRE_SUBSCRIPTION_KEY" \
    --state published \
    -o none

  az apim product api add \
    -g "$RG_NAME" --service-name "$APIM_NAME" \
    --product-id "$APIM_PRODUCT_ID" --api-id "$APIM_API_ID" \
    -o none

  log "Applying rate-limit policy (${APIM_RATE_LIMIT_CALLS} calls / ${APIM_RATE_LIMIT_PERIOD_SECONDS}s)"
  local ip_filter_xml=""
  if [[ -n "$APIM_ALLOWED_CLIENT_CIDRS" ]]; then
    local ranges_xml=""
    IFS=',' read -ra CIDR_ARRAY <<< "$APIM_ALLOWED_CLIENT_CIDRS"
    for cidr in "${CIDR_ARRAY[@]}"; do
      ranges_xml="${ranges_xml}<address-range from=\"${cidr%/*}\" to=\"${cidr%/*}\" />"
    done
    ip_filter_xml="<ip-filter action=\"allow\">${ranges_xml}</ip-filter>"
    echo "  Restricting APIM callers to: ${APIM_ALLOWED_CLIENT_CIDRS}"
    echo "  (note: the policy above allowlists exact addresses, not CIDR ranges —"
    echo "  see docs/apim-setup.md if you need true subnet-range matching, which"
    echo "  requires the XML's <address-range> written out per address or a"
    echo "  <cidr-range> depending on your APIM API version; check the Portal's"
    echo "  policy editor if this doesn't parse ranges as you expect.)"
  fi

  local policy_file
  policy_file="$(mktemp /tmp/apim_policy.XXXXXX.xml)"
  trap 'rm -f "$policy_file"' RETURN
  cat > "$policy_file" <<EOF
<policies>
  <inbound>
    <base />
    <rate-limit calls="${APIM_RATE_LIMIT_CALLS}" renewal-period="${APIM_RATE_LIMIT_PERIOD_SECONDS}" />
    ${ip_filter_xml}
  </inbound>
  <backend><base /></backend>
  <outbound><base /></outbound>
  <on-error><base /></on-error>
</policies>
EOF

  az apim product policy create \
    -g "$RG_NAME" --service-name "$APIM_NAME" \
    --product-id "$APIM_PRODUCT_ID" \
    --policy-content "@${policy_file}" \
    -o none

  log "Creating a subscription key for testing"
  APIM_SUBSCRIPTION_KEY="$(az apim subscription create \
    -g "$RG_NAME" --service-name "$APIM_NAME" \
    --product-id "$APIM_PRODUCT_ID" \
    --display-name "Demo subscription" \
    --state active \
    --query primaryKey -o tsv)"

  ok "Product, policies, and subscription key ready"
}

###############################################################################
# 9e. Lock the Container App down to APIM-only traffic. This is the step
#     that actually removes public access to the app — everything before it
#     just builds the APIM front door; this is what makes it the ONLY door.
#     Skipped (with a clear explanation, not a silent no-op) for
#     Consumption-tier APIM, which has no static outbound IP to allowlist.
###############################################################################
restrict_containerapp_to_apim() {
  if [[ "$ENABLE_APIM" != "true" ]]; then
    return 0
  fi

  if [[ "$APIM_SKU" == "Consumption" ]]; then
    echo ""
    echo "  APIM_SKU=Consumption has no static outbound IP address (it runs on"
    echo "  shared infrastructure), so there is no single IP to allowlist on"
    echo "  the Container App. Leaving the Container App's ingress as-is"
    echo "  (still directly, publicly reachable). See docs/apim-setup.md's"
    echo "  'Consumption tier tradeoff' section for the region-wide IP-range"
    echo "  allowlisting alternative if you need this combination."
    echo ""
    return 0
  fi

  log "Restricting ${CONTAINERAPP_NAME} to APIM-only traffic"
  APIM_OUTBOUND_IP="$(az apim show -g "$RG_NAME" -n "$APIM_NAME" --query publicIpAddresses[0] -o tsv)"

  az containerapp ingress access-restriction set \
    -g "$RG_NAME" -n "$CONTAINERAPP_NAME" \
    --rule-name "allow-apim-only" \
    --ip-address "${APIM_OUTBOUND_IP}/32" \
    --action Allow \
    --description "Only API Management (${APIM_NAME}) may call this app directly" \
    -o none

  ok "${CONTAINERAPP_NAME} now only accepts traffic from ${APIM_NAME} (${APIM_OUTBOUND_IP})"
  echo "  Direct requests to ${APP_URL} will now get a connection/TLS failure from"
  echo "  everywhere except APIM. Use the APIM gateway URL instead — see the"
  echo "  summary at the end of this script."
}

###############################################################################
# 10. Action group — the notification target for every alert rule below.
#     Skipped entirely (with a clear message) if ALERT_EMAIL_ADDRESS is
#     empty, since an alert with nowhere to notify isn't useful.
###############################################################################
create_action_group() {
  if [[ -z "$ALERT_EMAIL_ADDRESS" ]]; then
    log "ALERT_EMAIL_ADDRESS is empty in config.env — skipping action group and alert rules"
    echo "  (The dashboard, Log Analytics workspace, and Application Insights are still created.)"
    return 0
  fi

  log "Creating action group ${ACTION_GROUP_NAME}"
  az monitor action-group create \
    -g "$RG_NAME" -n "$ACTION_GROUP_NAME" \
    --short-name "demoalerts" \
    --action email demo-team "$ALERT_EMAIL_ADDRESS" \
    -o none

  ACTION_GROUP_ID="$(az monitor action-group show -g "$RG_NAME" -n "$ACTION_GROUP_NAME" --query id -o tsv)"
  ok "Action group ready — alerts will notify ${ALERT_EMAIL_ADDRESS}"
}

###############################################################################
# 11. Metric alerts — one per health signal that matters for each service.
#     All point at the same action group. Thresholds are reasonable demo
#     defaults, not tuned for any particular production workload — adjust
#     them for your own traffic patterns before relying on this for real.
###############################################################################
create_alerts() {
  if [[ -z "$ALERT_EMAIL_ADDRESS" ]]; then
    return 0
  fi

  log "Creating metric alerts (7 total)"

  az monitor metrics alert create \
    -g "$RG_NAME" -n "alert-function-5xx" \
    --scopes "$(az functionapp show -g "$RG_NAME" -n "$FUNCTION_APP_NAME" --query id -o tsv)" \
    --condition "total Http5xx > 5" \
    --window-size 5m --evaluation-frequency 5m --severity 2 \
    --description "Function App is returning HTTP 5xx errors" \
    --action "$ACTION_GROUP_ID" -o none

  az monitor metrics alert create \
    -g "$RG_NAME" -n "alert-webapp-restarts" \
    --scopes "$(az containerapp show -g "$RG_NAME" -n "$CONTAINERAPP_NAME" --query id -o tsv)" \
    --condition "total RestartCount > 3" \
    --window-size 15m --evaluation-frequency 5m --severity 2 \
    --description "Web app container is restarting repeatedly (possible crash loop)" \
    --action "$ACTION_GROUP_ID" -o none

  az monitor metrics alert create \
    -g "$RG_NAME" -n "alert-webapp-down" \
    --scopes "$(az containerapp show -g "$RG_NAME" -n "$CONTAINERAPP_NAME" --query id -o tsv)" \
    --condition "avg Replicas < 1" \
    --window-size 5m --evaluation-frequency 5m --severity 1 \
    --description "Web app has no running replicas" \
    --action "$ACTION_GROUP_ID" -o none

  az monitor metrics alert create \
    -g "$RG_NAME" -n "alert-storage-availability" \
    --scopes "$STORAGE_ID" \
    --condition "avg Availability < 99" \
    --window-size 5m --evaluation-frequency 5m --severity 1 \
    --description "Storage account availability has dropped" \
    --action "$ACTION_GROUP_ID" -o none

  az monitor metrics alert create \
    -g "$RG_NAME" -n "alert-cosmos-ru-consumption" \
    --scopes "$COSMOS_ID" \
    --condition "max NormalizedRUConsumption > 80" \
    --window-size 5m --evaluation-frequency 5m --severity 2 \
    --description "Cosmos DB RU consumption is approaching capacity (risk of 429 throttling)" \
    --action "$ACTION_GROUP_ID" -o none

  az monitor metrics alert create \
    -g "$RG_NAME" -n "alert-cosmos-availability" \
    --scopes "$COSMOS_ID" \
    --condition "avg ServiceAvailability < 99.9" \
    --window-size 15m --evaluation-frequency 15m --severity 1 \
    --description "Cosmos DB service availability has dropped" \
    --action "$ACTION_GROUP_ID" -o none

  az monitor metrics alert create \
    -g "$RG_NAME" -n "alert-keyvault-availability" \
    --scopes "$KV_ID" \
    --condition "avg Availability < 100" \
    --window-size 5m --evaluation-frequency 5m --severity 1 \
    --description "Key Vault availability has dropped (requests failing)" \
    --action "$ACTION_GROUP_ID" -o none

  ok "Alert rules created"
}

###############################################################################
# 12. Dashboard — one Azure Portal dashboard covering every service, built
#     by scripts/generate_dashboard.py (see that file for the tile layout).
###############################################################################
create_dashboard() {
  log "Building the Azure Monitor dashboard"
  az extension add --name portal --upgrade -o none 2>/dev/null || true

  local dashboard_file
  dashboard_file="$(mktemp /tmp/dashboard.XXXXXX.json)"
  trap 'rm -f "$dashboard_file"' RETURN

  FUNCTION_APP_ID="$(az functionapp show -g "$RG_NAME" -n "$FUNCTION_APP_NAME" --query id -o tsv)" \
  CONTAINERAPP_ID="$(az containerapp show -g "$RG_NAME" -n "$CONTAINERAPP_NAME" --query id -o tsv)" \
  STORAGE_ACCOUNT_ID="$STORAGE_ID" \
  COSMOS_ACCOUNT_ID="$COSMOS_ID" \
  KEYVAULT_ID="$KV_ID" \
  RG_NAME="$RG_NAME" \
  FUNCTION_APP_NAME="$FUNCTION_APP_NAME" \
  CONTAINERAPP_NAME="$CONTAINERAPP_NAME" \
  python3 "${SCRIPT_DIR}/scripts/generate_dashboard.py" > "$dashboard_file"

  az portal dashboard create \
    -g "$RG_NAME" -n "$DASHBOARD_NAME" -l "$LOCATION" \
    --input-path "$dashboard_file" \
    -o none

  ok "Dashboard ready: ${DASHBOARD_NAME}"
}

###############################################################################
# 13. Summary
###############################################################################
print_summary() {
  local public_url="$APP_URL"
  if [[ "$ENABLE_APIM" == "true" ]]; then
    public_url="https://${APIM_NAME}.azure-api.net"
  fi

  log "Deployment complete"
  echo ""
  echo "  Resource group     : ${RG_NAME}"
  echo "  Storage account     : ${STORAGE_NAME}  (file share: ${FILE_SHARE_NAME})"
  if [[ "$AUTH_MODE" == "jwt" ]]; then
    echo "  Key Vault           : ${KV_NAME}       (secrets: ${STORAGE_KEY_SECRET_NAME}, ${JWT_SECRET_NAME}, ${APP_USERS_SECRET_NAME})"
  else
    echo "  Key Vault           : ${KV_NAME}       (secrets: ${STORAGE_KEY_SECRET_NAME}, aad-client-secret)"
  fi
  echo "  Cosmos DB account   : ${COSMOS_NAME}   (table: ${COSMOS_TABLE_NAME})"
  echo "  ACR                 : ${ACR_LOGIN_SERVER}"
  echo "  Function App        : ${FUNCTION_APP_NAME}  (polls the file share every ${TIMER_SCHEDULE})"
  if [[ "$ENABLE_APIM" == "true" ]]; then
    echo "  Web app (direct)    : ${APP_URL}  (stack: ${APP_STACK}) — ${APIM_SKU_LOCKDOWN_NOTE:-locked to APIM only, see below}"
  else
    echo "  Web app             : ${APP_URL}  (stack: ${APP_STACK})"
  fi
  echo "  Auth mode           : ${AUTH_MODE}"
  echo "  Log Analytics       : ${LOG_ANALYTICS_NAME}"
  echo "  Application Insights: ${APP_INSIGHTS_NAME}  (wired into the Function App)"
  echo "  Dashboard           : ${DASHBOARD_NAME}  (Azure Portal > Dashboard > select it from the list,"
  echo "                          or search 'Dashboard' and open it from your resource group)"
  if [[ -n "$ALERT_EMAIL_ADDRESS" ]]; then
    echo "  Alerts              : 7 rules -> ${ACTION_GROUP_NAME} -> ${ALERT_EMAIL_ADDRESS}"
  else
    echo "  Alerts              : none (ALERT_EMAIL_ADDRESS is empty in config.env)"
  fi
  if [[ "$ENABLE_APIM" == "true" ]]; then
    echo "  API Management      : ${APIM_NAME} (${APIM_SKU} tier)"
    echo "  Gateway URL         : ${public_url}"
    if [[ "$APIM_SKU" != "Consumption" ]]; then
      echo "                          (the only way in now — ${APP_URL} rejects everything except APIM's own IP)"
    else
      echo "                          (Consumption tier: ${APP_URL} is still directly reachable too — see docs/apim-setup.md)"
    fi
    echo "  Rate limit          : ${APIM_RATE_LIMIT_CALLS} calls / ${APIM_RATE_LIMIT_PERIOD_SECONDS}s per subscription key"
    if [[ "$APIM_REQUIRE_SUBSCRIPTION_KEY" == "true" ]]; then
      echo "  Subscription key    : ${APIM_SUBSCRIPTION_KEY:-<see 'az apim subscription list'>}"
      echo "                          (send as header: Ocp-Apim-Subscription-Key: <key>)"
    else
      echo "  Subscription key    : not required (APIM_REQUIRE_SUBSCRIPTION_KEY=false)"
    fi
  fi
  echo ""

  if [[ "$AUTH_MODE" == "jwt" ]]; then
    echo "  Demo accounts (passwords are whatever you set for each user in config.env's"
    echo "  DEMO_USERS — not repeated here since only their hashes were sent to Azure):"
    printf '%s\n' "$DEMO_USERS" | awk -F: '{printf "    - %-10s role: %s\n", $1, $3}'
    echo ""
    echo "  Try it:"
    echo "    1. Open ${public_url} — you'll be redirected to sign in first."
    echo "    2. Sign in as a 'writer' or 'admin' account, then upload a file directly"
    echo "       in the browser, or use 'Scan file share now' to pick up files already"
    echo "       sitting in the share. 'admin' accounts can also delete a record."
    echo "    3. To test the API directly:"
    if [[ "$ENABLE_APIM" == "true" && "$APIM_REQUIRE_SUBSCRIPTION_KEY" == "true" ]]; then
      echo "       curl -X POST ${public_url}/auth/token -d \"username=writer1&password=<pw>\" \\"
      echo "         -H \"Content-Type: application/x-www-form-urlencoded\" \\"
      echo "         -H \"Ocp-Apim-Subscription-Key: ${APIM_SUBSCRIPTION_KEY:-<key>}\""
      echo "       # then call, e.g.:"
      echo "       curl ${public_url}/api/files -H \"Authorization: Bearer <token>\" \\"
      echo "         -H \"Ocp-Apim-Subscription-Key: ${APIM_SUBSCRIPTION_KEY:-<key>}\""
    else
      echo "       curl -X POST ${public_url}/auth/token -d \"username=writer1&password=<pw>\" \\"
      echo "         -H \"Content-Type: application/x-www-form-urlencoded\""
      echo "       # then call, e.g.:"
      echo "       curl ${public_url}/api/files -H \"Authorization: Bearer <token>\""
    fi
  else
    echo "  Entra ID app        : ${AAD_APP_ID:-<see .azuread_state>} (tenant ${AAD_TENANT_ID:-<see .azuread_state>})"
    echo ""
    echo "  Try it:"
    echo "    1. Open ${public_url} — Entra ID will prompt you to sign in."
    echo "    2. Only users assigned a Reader/Writer/Admin app role can get in."
    echo "       Check/add assignments: Entra ID > Enterprise applications >"
    echo "       '${AAD_APP_DISPLAY_NAME}-${SUFFIX}' > Users and groups."
    echo "    3. For API testing, acquire a token for app ID ${AAD_APP_ID:-<app-id>} via"
    echo "       MSAL/az CLI and call, e.g.: curl ${public_url}/api/files -H \"Authorization: Bearer <token>\""
    echo "    See docs/azure-ad-setup.md for details."
    if [[ "$ENABLE_APIM" == "true" ]]; then
      echo ""
      echo "  *** ENABLE_APIM=true with AUTH_MODE=azuread: the sign-in redirect was"
      echo "  registered against ${APP_URL}, not the APIM gateway URL above — see"
      echo "  docs/apim-setup.md's 'Using this with AUTH_MODE=azuread' section before"
      echo "  relying on sign-in working through the APIM URL. ***"
    fi
  fi

  echo ""
  echo "  To remove everything:"
  echo "    ./deploy.sh --destroy"
}

###############################################################################
# Main
###############################################################################
check_prereqs

if [[ "$DESTROY" == true ]]; then
  destroy_all
fi

create_resource_group
create_acr
create_identities
create_storage
create_cosmos
create_keyvault
create_log_analytics
create_app_insights
assign_roles
build_images
# deploy_function
deploy_fastapi
configure_azuread_auth
create_apim
configure_apim_api
configure_apim_product_and_policies
restrict_containerapp_to_apim
create_action_group
create_alerts
create_dashboard
print_summary
