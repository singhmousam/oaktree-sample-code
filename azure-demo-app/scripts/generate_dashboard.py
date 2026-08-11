#!/usr/bin/env python3
"""
Generates the JSON body for `az portal dashboard create --input-path`.

Builds a grid of metric-chart tiles (one Microsoft_Azure_Monitoring
MetricsChartPart per service area) plus a markdown header, covering every
service in the stack: the Function App, the web app (Container App), the
storage account, Cosmos DB, and Key Vault.

Reads resource IDs from environment variables (all required):
    FUNCTION_APP_ID, CONTAINERAPP_ID, STORAGE_ACCOUNT_ID, COSMOS_ACCOUNT_ID,
    KEYVAULT_ID
And optional display names for the markdown header:
    RG_NAME, FUNCTION_APP_NAME, CONTAINERAPP_NAME

Prints the JSON to stdout — deploy.sh redirects it to a temp file and
passes that file to `az portal dashboard create`.

The exact schema here (lenses/parts/position/metadata) is Azure's
documented dashboard-template format — see
https://learn.microsoft.com/en-us/azure/azure-portal/azure-portal-dashboards-create-programmatically
Each metric tile is intentionally simple (1-2 metrics) and placed on a
fixed 3-column grid to avoid overlapping-position bugs, which are the most
common way these hand-built dashboard JSON files break.
"""

import json
import os
import sys


def env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        sys.exit(f"Missing required environment variable: {name}")
    return value


def metrics_chart_part(x, y, resource_id: str, metric_names: list[str], col_span=4, row_span=4):
    """One MetricsChartPart tile showing 1+ metrics from a single resource."""
    return {
        "position": {"x": x, "y": y, "colSpan": col_span, "rowSpan": row_span},
        "metadata": {
            "inputs": [
                {
                    "name": "queryInputs",
                    "value": {
                        "timespan": {"duration": "PT24H"},
                        "id": resource_id,
                        "chartType": 0,
                        "metrics": [{"name": name, "resourceId": resource_id} for name in metric_names],
                    },
                }
            ],
            "type": "Extension/Microsoft_Azure_Monitoring/PartType/MetricsChartPart",
        },
    }


def markdown_part(x, y, col_span, row_span, content: str, title: str = "", subtitle: str = ""):
    settings = {"content": content}
    if title:
        settings["title"] = title
    if subtitle:
        settings["subtitle"] = subtitle
    return {
        "position": {"x": x, "y": y, "colSpan": col_span, "rowSpan": row_span},
        "metadata": {
            "inputs": [],
            "type": "Extension/HubsExtension/PartType/MarkdownPart",
            "settings": {"content": {"settings": settings}},
        },
    }


def main():
    function_app_id = env("FUNCTION_APP_ID")
    containerapp_id = env("CONTAINERAPP_ID")
    storage_id = env("STORAGE_ACCOUNT_ID")
    cosmos_id = env("COSMOS_ACCOUNT_ID")
    keyvault_id = env("KEYVAULT_ID")

    rg_name = os.environ.get("RG_NAME", "")
    function_app_name = os.environ.get("FUNCTION_APP_NAME", "the Function App")
    containerapp_name = os.environ.get("CONTAINERAPP_NAME", "the web app")

    header = markdown_part(
        0, 0, 12, 2,
        content=(
            f"Resource group: **{rg_name}**\n\n"
            f"Function App: **{function_app_name}** &middot; Web app: **{containerapp_name}**\n\n"
            "All charts default to a 24-hour window. See the README's Monitoring section for "
            "what each alert rule watches, and the Log Analytics workspace for log queries "
            "beyond what platform metrics show here."
        ),
        title="Application stack health",
        subtitle="Function App, web app, storage, Cosmos DB, Key Vault",
    )

    # 3-column grid, 3 rows, each tile 4 wide x 4 tall, starting below the header.
    tiles = [
        metrics_chart_part(0, 2, function_app_id, ["Http5xx", "FunctionExecutionCount"]),
        metrics_chart_part(4, 2, function_app_id, ["AverageResponseTime"]),
        metrics_chart_part(8, 2, containerapp_id, ["Requests", "RestartCount"]),

        metrics_chart_part(0, 6, containerapp_id, ["Replicas", "ResponseTime"]),
        metrics_chart_part(4, 6, storage_id, ["Availability", "Transactions"]),
        metrics_chart_part(8, 6, storage_id, ["SuccessE2ELatency"]),

        metrics_chart_part(0, 10, cosmos_id, ["NormalizedRUConsumption", "TotalRequestUnits"]),
        metrics_chart_part(4, 10, cosmos_id, ["ServerSideLatency", "ServiceAvailability"]),
        metrics_chart_part(8, 10, keyvault_id, ["Availability", "ServiceApiLatency"]),
    ]

    dashboard = {
        "lenses": [{"order": 0, "parts": [header] + tiles}],
        "metadata": {"model": {}},
    }

    print(json.dumps(dashboard, indent=2))


if __name__ == "__main__":
    main()
