"""
Access Monitoring API — who has access to what, and who's actually using it.
Day 11 deep-dive · OakTree Cloud Engineering Capability Program

The companion to azure_resources_api.py: that script answered "what
resources exist?" This one answers two related but different questions:

  1. STATIC access inventory (control plane, via azure-mgmt-authorization):
     "What access does this user/app currently have?" and
     "Who currently has access to this resource?"
     This is a snapshot of *permissions granted* — it doesn't tell you
     whether anyone's actually using that access.

  2. ACTUAL activity (via azure-monitor-query, running the same KQL queries
     from kql-queries.kql programmatically instead of pasting them into the
     Log Analytics portal): "Who actually signed in, and when?"

Both authenticate via DefaultAzureCredential — no keys, no secrets.

Run it:
    pip install azure-identity azure-mgmt-authorization azure-monitor-query
    az login
    python access_monitoring_api.py <subscription-id>
"""
import sys
from datetime import timedelta

from azure.identity import DefaultAzureCredential
from azure.mgmt.authorization import AuthorizationManagementClient
from azure.monitor.query import LogsQueryClient, LogsQueryStatus


# ---------------------------------------------------------------------------
# Part 1 — static access inventory (control plane / Azure RBAC)
# ---------------------------------------------------------------------------

def _resolve_role_name(auth_client: AuthorizationManagementClient, role_definition_id: str) -> str:
    """Role assignments only carry a roleDefinitionId GUID reference — this
    resolves it to the human-readable name ("Contributor", "Storage Blob
    Data Owner", etc.) the same way the Portal displays it."""
    try:
        role_def = auth_client.role_definitions.get_by_id(role_definition_id)
        return role_def.role_name
    except Exception:
        return role_definition_id.rsplit("/", 1)[-1]   # fall back to the raw GUID


def get_access_for_principal(subscription_id: str, principal_object_id: str):
    """
    "What access does this user or app currently have?" — the same
    question `az role assignment list --assignee <id> --all` answers, run
    from code. `principal_object_id` works identically whether it's a
    user, a group, a service principal (an app registration's identity),
    or a Managed Identity — Azure RBAC doesn't distinguish at this layer.
    """
    credential = DefaultAzureCredential()
    auth_client = AuthorizationManagementClient(credential, subscription_id)

    assignments = auth_client.role_assignments.list_for_subscription(
        filter=f"principalId eq '{principal_object_id}'"
    )

    results = []
    for a in assignments:
        results.append({
            "roleName": _resolve_role_name(auth_client, a.role_definition_id),
            "scope": a.scope,
            "principalType": a.principal_type,
            "assignmentId": a.name,
        })
    return results


def get_access_for_resource(subscription_id: str, resource_id: str):
    """
    "Who has access to this resource?" — the same question
    `az role assignment list --scope <resource-id>` answers. `resource_id`
    is a full ARM resource ID, e.g.
    /subscriptions/{sub}/resourceGroups/{rg}/providers/Microsoft.Storage/storageAccounts/{name}
    """
    credential = DefaultAzureCredential()
    auth_client = AuthorizationManagementClient(credential, subscription_id)

    assignments = auth_client.role_assignments.list_for_scope(resource_id)

    results = []
    for a in assignments:
        results.append({
            "principalId": a.principal_id,
            "principalType": a.principal_type,
            "roleName": _resolve_role_name(auth_client, a.role_definition_id),
            "scope": a.scope,   # note: may be broader than resource_id if the
                                # assignment was inherited from the RG or subscription
        })
    return results


# ---------------------------------------------------------------------------
# Part 2 — actual activity (Log Analytics, running KQL from Python)
# ---------------------------------------------------------------------------

def get_recent_signins(workspace_id: str, hours: int = 24, upn: str | None = None):
    """
    Runs (roughly) query #9 from kql-queries.kql programmatically, instead
    of pasting it into the Log Analytics portal — the same query, callable
    from a script, a scheduled job, or a bigger monitoring pipeline.
    """
    credential = DefaultAzureCredential()
    logs_client = LogsQueryClient(credential)

    upn_filter = f"| where UserPrincipalName == '{upn}'" if upn else ""
    query = f"""
        SigninLogs
        | where TimeGenerated > ago({hours}h)
        {upn_filter}
        | project TimeGenerated, UserPrincipalName, AppDisplayName, IPAddress, ResultType
        | order by TimeGenerated desc
        | take 100
    """

    response = logs_client.query_workspace(workspace_id, query, timespan=timedelta(hours=hours))

    if response.status != LogsQueryStatus.SUCCESS:
        raise RuntimeError(f"query did not fully succeed: {response.partial_error}")

    table = response.tables[0]
    return [dict(zip(table.columns, row)) for row in table.rows]


def get_resource_activity(workspace_id: str, resource_id: str, hours: int = 24):
    """Who did what to a specific resource recently — Activity Log, filtered
    by the same resource_id used in get_access_for_resource above, so you
    can answer 'who CAN touch this' and 'who DID touch this' with one ID."""
    credential = DefaultAzureCredential()
    logs_client = LogsQueryClient(credential)

    query = f"""
        AzureActivity
        | where TimeGenerated > ago({hours}h)
        | where _ResourceId =~ "{resource_id}"
        | project TimeGenerated, Caller, OperationNameValue, ActivityStatusValue
        | order by TimeGenerated desc
    """

    response = logs_client.query_workspace(workspace_id, query, timespan=timedelta(hours=hours))
    if response.status != LogsQueryStatus.SUCCESS:
        raise RuntimeError(f"query did not fully succeed: {response.partial_error}")

    table = response.tables[0]
    return [dict(zip(table.columns, row)) for row in table.rows]


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python access_monitoring_api.py <subscription-id> [principal-object-id]")
        sys.exit(1)

    sub_id = sys.argv[1]

    if len(sys.argv) >= 3:
        principal_id = sys.argv[2]
        print(f"=== Access currently granted to principal {principal_id} ===")
        for row in get_access_for_principal(sub_id, principal_id):
            print(f"  {row['roleName']:<30} @ {row['scope']}")
    else:
        print("Pass a principal object ID (user, group, service principal, or")
        print("Managed Identity) as the second argument to see its current access.")
        print("(Log Analytics functions require a workspace ID — call them directly.)")
