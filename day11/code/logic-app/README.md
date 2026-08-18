# Logic Apps - quick example
**Day 11 deep-dive · OakTree Cloud Engineering Capability Program**

A minimal, connector-auth-free Logic App: an HTTP-triggered workflow that
mimics reacting to a file upload (the same shape the Day 6 Function
analyzes), checks the size, and returns a structured response — built
entirely to be created, called, and inspected in one script run, with
nothing that needs interactive portal consent first.

## Files

| File | Purpose |
|---|---|
| `workflow-definition.json` | The workflow itself — trigger + a conditional Compose + a Response, in Workflow Definition Language |
| `create-logic-app.sh` | Creates it, fetches its callback URL, and calls it immediately so you see the full loop |

## Run it

```bash
az login
./create-logic-app.sh dev
```

The script prints the response inline, plus a second `curl` command to try
with a "large file" payload so you see the other branch of the condition
fire. Then open the Logic App in the Azure Portal — **Overview** shows a
run history entry for each call, and clicking one shows the trigger,
Compose, and Response steps firing in order — the same "read the run" idea
as `func start`'s console output, but for a low-code workflow instead of code.

## Clean up

```bash
az group delete --name rg-oaktree-logicapp-dev --yes --no-wait
```

# CLI Commands
```bash
# All resources in a resource group
az resource list --resource-group rg-oaktree-dev --output table

# Access by user/app
az role assignment list --assignee <user-upn-or-object-id> --all --output table

# Access by resource
az role assignment list --scope <resource-id> --output table
```


## References
- Logic Apps CLI quickstart: `https://learn.microsoft.com/azure/logic-apps/quickstart-logic-apps-azure-cli`
- Workflow Definition Language schema: `https://learn.microsoft.com/azure/logic-apps/logic-apps-workflow-definition-language`
- Consumption vs Standard plans: `https://learn.microsoft.com/azure/logic-apps/single-tenant-overview-compare`
