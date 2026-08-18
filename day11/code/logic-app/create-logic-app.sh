#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# create-logic-app.sh
#
# Creates a Consumption Logic App from workflow-definition.json, then
# immediately fetches its trigger URL and calls it — so you see the whole
# loop (create → get URL → call it → see the response) in one script run.
#
# What this Logic App does (a "quick example", deliberately no-code-first):
#   Receives an HTTP POST describing an uploaded file (the same shape the
#   Day 6 Function analyzes) → checks the size → composes a one-line note →
#   returns a structured JSON response. No connector authentication needed
#   (unlike an Office 365 / Teams action), so this script runs start to
#   finish with no manual portal step required.
#
# Note: the `az logic` CLI extension is explicitly marked "experimental" by
# Microsoft — fine for a training exercise, but this script uses `az rest`
# (calling the stable, documented ARM REST API directly) for the one step
# — fetching the callback URL — where the experimental extension's coverage
# is least certain. Same pattern used elsewhere in this program for Cosmos
# DB role assignments and Entra ID app roles.
#
# Usage:
#   ./create-logic-app.sh <env-suffix>
#   e.g. ./create-logic-app.sh dev
# ---------------------------------------------------------------------------
set -euo pipefail

ENV_SUFFIX="${1:-dev}"
LOCATION="${LOCATION:-eastus}"
RG="rg-oaktree-logicapp-${ENV_SUFFIX}"
LOGIC_APP_NAME="la-oaktree-file-notice-${ENV_SUFFIX}"
DEFINITION_FILE="$(dirname "$0")/workflow-definition.json"

echo "== 0. Make sure the Logic Apps CLI extension is installed =="
az extension add --name logic --upgrade -y --only-show-errors 2>/dev/null || true

echo "== 1. Resource group =="
az group create --name "$RG" --location "$LOCATION" --output table

echo "== 2. Create the Logic App (Consumption plan) from workflow-definition.json =="
az logic workflow create \
  --resource-group "$RG" \
  --location "$LOCATION" \
  --name "$LOGIC_APP_NAME" \
  --definition "@${DEFINITION_FILE}" \
  --output table

echo "== 3. Fetch the trigger's callback URL (via az rest — the stable ARM API) =="
SUBSCRIPTION_ID=$(az account show --query id -o tsv)

CALLBACK_URL=$(az rest --method post \
  --uri "https://management.azure.com/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${RG}/providers/Microsoft.Logic/workflows/${LOGIC_APP_NAME}/triggers/manual/listCallbackUrl?api-version=2016-06-01" \
  --query value -o tsv)

echo "   Callback URL retrieved."

echo "== 4. Call it, right now, with a sample payload =="
RESPONSE=$(curl -s -X POST "$CALLBACK_URL" \
  -H "Content-Type: application/json" \
  -d '{"fileName":"Q3-summary.pdf","uploadedBy":"trainer@oaktree.com","contentSizeBytes":204800}')

echo "$RESPONSE" | python3 -m json.tool 2>/dev/null || echo "$RESPONSE"

cat <<SUMMARY

=============================================================================
 Logic App created and verified: ${LOGIC_APP_NAME}
=============================================================================
 Resource group : ${RG}

 Try it yourself with a "large file" payload to see the other branch:
   curl -s -X POST "${CALLBACK_URL}" \\
     -H "Content-Type: application/json" \\
     -d '{"fileName":"trades-archive.csv","uploadedBy":"you@oaktree.com","contentSizeBytes":9000000}'

 See it visually: Azure Portal → Logic Apps → ${LOGIC_APP_NAME} →
 Overview shows a run history entry for every call above — click one to see
 the trigger, the Compose action, and the Response action fire in order.

 Clean up when done:
   az group delete --name ${RG} --yes --no-wait
=============================================================================
SUMMARY
