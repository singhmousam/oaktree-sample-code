"""
Azure Resources API — two ways to ask Azure "what do I have running?"
Day 11 deep-dive · OakTree Cloud Engineering Capability Program

Every tool you've used all program — the Portal, the CLI, Bicep/Terraform —
is a client of the same underlying control-plane API: Azure Resource
Manager (ARM). This file shows two ways to talk to it directly from code:

  1. azure-mgmt-resource — the direct ARM SDK. Good for CRUD on a specific
     resource or listing within one resource group/subscription. This is
     what every provisioning script in this program has been doing one
     level up, via the `az` CLI.

  2. azure-mgmt-resourcegraph — Azure Resource Graph, a pre-built index
     over ALL your resources across subscriptions, queried with the same
     KQL you just used against Application Insights. It does not modify
     anything (read-only) but is dramatically faster than paging through
     ARM's per-subscription list APIs when you need to ask a question like
     "every VM across every subscription with a specific tag".

Both authenticate the same way as everything else in this program —
DefaultAzureCredential — no keys, no secrets.

Run it:
    pip install azure-identity azure-mgmt-resource azure-mgmt-resourcegraph
    az login
    python azure_resources_api.py <subscription-id> <resource-group-name>
"""
import sys

from azure.identity import DefaultAzureCredential
# Note: as of azure-mgmt-resource 26.x, ResourceManagementClient must be
# imported from the .resources submodule — the older `from azure.mgmt
# .resource import ResourceManagementClient` shown in a lot of older
# tutorials no longer works. Worth knowing before you copy an example
# from a search result and can't figure out why the import fails.
from azure.mgmt.resource.resources import ResourceManagementClient
from azure.mgmt.resourcegraph import ResourceGraphClient
from azure.mgmt.resourcegraph.models import QueryRequest


def list_resources_in_group(subscription_id: str, resource_group: str):
    """The direct ARM SDK approach — good for a single resource group /
    subscription, or when you need to act on what you find (not just read)."""
    credential = DefaultAzureCredential()
    client = ResourceManagementClient(credential, subscription_id)

    print(f"Resources in '{resource_group}':")
    for resource in client.resources.list_by_resource_group(resource_group):
        print(f"  {resource.type:<45} {resource.name}")


def get_one_resource(subscription_id: str, resource_group: str, resource_id: str):
    """Fetching a single resource's full properties by its ARM resource ID —
    the same identifier you've seen in every `az ... show --query id` call
    across this program's provisioning scripts."""
    credential = DefaultAzureCredential()
    client = ResourceManagementClient(credential, subscription_id)
    resource = client.resources.get_by_id(resource_id, api_version="2021-04-01")
    print(f"{resource.name}: location={resource.location}, tags={resource.tags}")


def query_resources_with_resource_graph(subscription_id: str, kql_query: str):
    """
    Azure Resource Graph — the same KQL you just wrote against Application
    Insights, now querying your resource inventory instead of your
    telemetry. This is the tool for governance-style questions: "show me
    every resource of type X, across every subscription, missing tag Y."
    """
    credential = DefaultAzureCredential()
    client = ResourceGraphClient(credential)

    request = QueryRequest(subscriptions=[subscription_id], query=kql_query)
    response = client.resources(request)

    for row in response.data:
        print(row)
    return response.data


# A few Resource Graph queries worth knowing by heart — same KQL syntax as
# the Application Insights queries, running against the "Resources" table
# instead of "requests"/"exceptions".
EXAMPLE_QUERIES = {
    "all_resources_by_type": "Resources | summarize count() by type | order by count_ desc",
    "resources_missing_environment_tag": "Resources | where isnull(tags['environment']) | project name, type, resourceGroup",
    "storage_accounts_allowing_public_access": (
        "Resources | where type == 'microsoft.storage/storageaccounts' "
        "| where properties.allowBlobPublicAccess == true "
        "| project name, resourceGroup, location"
    ),
    "all_app_services_and_their_plans": (
        "Resources | where type == 'microsoft.web/sites' "
        "| project name, resourceGroup, plan = properties.serverFarmId"
    ),
}


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("Usage: python azure_resources_api.py <subscription-id> <resource-group-name>")
        sys.exit(1)

    sub_id, rg = sys.argv[1], sys.argv[2]

    print("=== ARM SDK: list resources in one resource group ===")
    list_resources_in_group(sub_id, rg)

    print("\n=== Resource Graph: all resources by type, across the whole subscription ===")
    query_resources_with_resource_graph(sub_id, EXAMPLE_QUERIES["all_resources_by_type"])
