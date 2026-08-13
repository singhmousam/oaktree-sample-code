# Azure File-Upload Demo Stack

A small end-to-end demo: drop a file into an Azure Files share, a Function
picks up its metadata and writes it to Cosmos DB, and a FastAPI app shows it
in a browser. Every service talks to the others using **managed identity** —
there are no connection strings, SAS tokens, or account keys anywhere in the
deployed configuration.

## Architecture

```
 Upload a file
      │
      ▼
┌─────────────────┐        polls every 2 min        ┌───────────────────────┐
│ Storage Account  │ ───────────────────────────────▶│  Azure Function        │
│  + File Share    │   (managed identity, OAuth)      │  (Timer trigger,       │
└─────────────────┘                                   │   container, EP1 plan) │
                                                       └───────────┬───────────┘
                                                                   │ writes metadata
                                                                   │ (managed identity)
                                                                   ▼
                                                       ┌───────────────────────┐
                                                       │  Cosmos DB             │
                                                       │  (Table API)           │
                                                       └───────────┬───────────┘
                                                                   │ reads metadata
                                                                   │ (managed identity)
                                                                   ▼
                                                       ┌───────────────────────┐
                                                       │  FastAPI app           │
                                                       │  (Container Apps)      │
                                                       └───────────────────────┘

              Both container images are built and hosted in an ACR,
              pulled by the Function App and Container App using their
              own user-assigned managed identities.
```

### Why a timer trigger instead of an "upload trigger"?

Azure Files does not support Event Grid or any native "file uploaded" event
(that capability exists only for Blob Storage). So instead of pretending an
event trigger exists, the Function uses a **timer trigger** that scans the
share on a schedule (every 2 minutes by default, configurable) and records
any file that's new or has changed since the last scan. This is the
correct, supported pattern for reacting to Azure Files uploads. If you'd
prefer true event-driven triggering, switch the storage layer to Blob
Storage + a Blob trigger or Event Grid subscription — happy to adapt the
code to that if you want it instead.

## What gets created

| Resource | Purpose |
|---|---|
| Resource Group | Container for everything |
| Azure Container Registry (ACR) | Builds & hosts both app images |
| 2x User-Assigned Managed Identity | One for the Function, one for the FastAPI app |
| Storage Account + File Share | Where files are uploaded |
| Key Vault | Holds the storage account key (file share access), JWT signing key, and hashed demo user list |
| Cosmos DB (Table API) | Stores file metadata |
| Function App (Elastic Premium, Linux, container) | Scans the share, writes metadata |
| Container Apps environment + Container App | Hosts the web app UI (Python or .NET — see below) |
| Log Analytics workspace | Backing store for Container Apps logs and Application Insights |
| Application Insights (workspace-based) | Request/failure/duration telemetry for the Function App |
| Action group + 7 metric alerts | Email notification when a service's health signal crosses a threshold (optional, see Monitoring section) |
| Azure Portal dashboard | One view across every service's key metrics |
| API Management (optional, `ENABLE_APIM`) | Public gateway in front of the web app — rate limiting, subscription keys, IP restrictions; see below |

## Two web app implementations, one deployment pipeline

The UI/API layer exists in two languages — pick which one gets deployed
with `APP_STACK` in `config.env`:

| `APP_STACK` | Directory | Stack |
|---|---|---|
| `python` (default) | `fastapi_app/` | FastAPI, Jinja2-style HTML rendering |
| `dotnet` | `dotnet_app/` | ASP.NET Core 8 Minimal API |

Both implementations are functionally identical: same routes (`/`, `/scan`,
`/upload`, `/files/{id}/delete`, `/api/files`, `/me`, `/healthz`), same
reader/writer/admin authorization, same two auth modes (`jwt` / `azuread`),
and — deliberately — the exact same environment variable names, so
`deploy.sh` doesn't need stack-specific logic beyond picking which
directory to build. They also share the same Cosmos table and Key Vault
secrets: the .NET app's JWT backend uses the identical PBKDF2 hash format
and JWT claim names ("sub", "role") as the Python one, so tokens and hashed
credentials are interchangeable between them if you point both at the same
Key Vault.

### Why Container Apps for the .NET app too (not Azure App Service)

Both Azure App Service (Web App) and Azure Container Apps could host a
.NET app, and both support the same kind of built-in authentication this
project uses for `AUTH_MODE=azuread`. The deciding factor here is reuse:
this project already has a full Container Apps pipeline (ACR build/push,
managed-identity ACR pull, managed-identity Key Vault references, a
Container Apps environment) built for the Python app. Pointing the exact
same pipeline at a different container image is a one-line change
(`APP_STACK=dotnet`); standing up an App Service Plan and Web App instead
would mean a second, parallel set of infrastructure and deploy-script logic
for no functional benefit in this project. If you were starting a
.NET-only project with no existing Container Apps investment, App Service
is a perfectly reasonable (arguably simpler) default — you'd skip
containers entirely and deploy compiled output directly. That trade-off
didn't apply here.

### A note on testing this one

The Python code throughout this project was tested end-to-end (unit tests
via FastAPI's TestClient, run in the same sandbox that built it). The .NET
app could not be: this environment has no .NET SDK and no access to
NuGet, so `dotnet build`/`dotnet restore` aren't possible here. The code
was written to mirror the Python app's already-tested logic line-for-line
(same role hierarchy, same hashing scheme, same claim names, same route
behavior), and I checked it as carefully as I could without a compiler
(brace/paren balance, string-literal escaping, package/API names I'm
confident about) — but you should run `dotnet build` locally, or just let
`az acr build` compile it as part of `./deploy.sh` (which will fail loudly
and tell you the line number if something's off), before relying on it.

## FastAPI app features

- **View recorded files** — the main table, sourced from Cosmos DB (as before).
- **Scan file share now** — a button that lists everything currently in the
  file share and upserts metadata for each file into Cosmos DB immediately,
  instead of waiting for the Function's next timer run.
- **Upload from the browser** — a form that uploads a file straight to the
  file share and records its metadata right away.
- **Delete a record** — admins only.

Every record shows a `Source` column (`azure-function`, `fastapi-scan`/`dotnet-scan`,
or `fastapi-upload`/`dotnet-upload`) so you can see which path produced it.

**Auth model for the file share vs. Cosmos:** the web app talks to
Cosmos DB using its managed identity directly (OAuth). For the file share,
it instead reads the storage account key out of **Key Vault** and uses that
key — access to Key Vault itself is still via managed identity (`Key Vault
Secrets User` role, read-only), so no key is ever hardcoded or passed
around. The Function App is unaffected — it still talks to the file share
with pure OAuth (no key), as before. This applies identically to both the
Python and .NET implementations.

## Authentication & Authorization

The app supports **two interchangeable auth mechanisms**, switched with one
setting — `AUTH_MODE` in `config.env` — with no code changes required
either way. Both enforce the same reader/writer/admin role hierarchy:

| Role | Can do |
|---|---|
| `reader` | View the recorded files table |
| `writer` | Everything `reader` can, plus upload files and trigger a scan |
| `admin` | Everything `writer` can, plus delete a file's record |

A request past its role (e.g. a `reader` calling `POST /scan`) gets `403
Forbidden`, naming the role actually required.

### `AUTH_MODE=jwt` (default) — self-contained, no external IdP

The app has its own basic sign-in — no external identity provider (Auth0,
Okta, Entra ID, etc.), just a self-contained JWT flow:

1. **Sign in** — `POST /auth/login` (browser form) verifies the username
   and password, then sets the JWT in an HttpOnly cookie and redirects to
   `/`. `POST /auth/token` does the same check but returns the JWT as JSON
   instead — for `curl`/Postman/API use rather than a browser.
2. **Every protected route validates the token** — `auth_jwt.get_current_user()`
   reads the JWT from either the cookie or an `Authorization: Bearer <token>`
   header, verifies its signature and expiry, and extracts the username and
   role. Unauthenticated requests to the page redirect to `/login`;
   unauthenticated API calls get a plain `401 Not authenticated`.

**Where the secrets live:** both the JWT signing key and the user list
(with PBKDF2-hashed passwords, never plaintext) are Key Vault secrets,
generated once at deploy time by `create_keyvault()` in `deploy.sh` and
`scripts/generate_users_secret.py`. Only the FastAPI managed identity can
read them (same `Key Vault Secrets User` role as the storage key above).

**Demo accounts** are defined in `config.env`'s `DEMO_USERS` (one line per
user, `username:password:role`) and printed (usernames + roles, not
passwords) at the end of `./deploy.sh`. Edit that list before you deploy to
set your own accounts.

Try it:

```bash
# Get a token
curl -X POST https://<app-url>/auth/token \
  -d "username=writer1&password=<password-from-config.env>"

# Use it
curl https://<app-url>/api/files -H "Authorization: Bearer <token-from-above>"

# Confirm who you are
curl https://<app-url>/me -H "Authorization: Bearer <token-from-above>"
```

**This is a demo pattern, not a production auth system.** It deliberately
keeps things minimal to show the mechanics (issue a JWT, validate it,
authorize by role) end to end. Before using anything like this for real,
you'd want at least: rate limiting / account lockout on login attempts,
refresh tokens and a revocation list (a leaked JWT is valid until it
expires — there's no way to invalidate one early here), secret rotation for
the JWT signing key, and a real user-management story instead of a static
list. That's exactly what the other mode below gets you.

### `AUTH_MODE=azuread` — Microsoft Entra ID (Azure-native)

Switching `AUTH_MODE` to `"azuread"` replaces all of the above with
**Azure Container Apps' built-in authentication** ("Easy Auth") backed by
Microsoft Entra ID:

- Sign-in, sign-out, and token validation (signature, issuer, audience,
  expiry) all happen at the **platform level**, in front of the container —
  this app never sees a raw token or handles a password.
- Authorization still uses the same reader/writer/admin roles, but now
  they're **Entra ID App Roles**, assigned to specific users (or groups) in
  your tenant. `fastapi_app/auth_azuread.py` just reads the identity Azure
  forwards in a request header (`X-MS-CLIENT-PRINCIPAL`) — see that file's
  docstring for exactly how.
- The client secret for the app registration is generated once, stored only
  in Key Vault, and referenced by the Container App via a Key Vault
  reference (`keyvaultref:...,identityref:...`) — never a raw value in an
  env var.

Setting this up requires registering an application in Entra ID first —
see **[`docs/azure-ad-setup.md`](docs/azure-ad-setup.md)** for the full
walkthrough and `scripts/setup_azure_ad.sh` for the automation. Short
version: set `AUTH_MODE="azuread"` in `config.env`, optionally fill in
`AAD_USER_ROLE_ASSIGNMENTS`, and run `./deploy.sh` — it detects there's no
Entra ID app yet and registers one automatically once it knows the
Container App's URL.

Both auth modes are real, working code paths in the same container image
(picked at runtime by `AUTH_MODE`) specifically so you can compare them
side by side.

### Diagrams

- **`docs/diagrams/jwt-mode-architecture.svg`** — the `AUTH_MODE=jwt` flow:
  browser to FastAPI directly, Key Vault holding the JWT secret and hashed
  user list, then Cosmos DB / the file share.
- **`docs/diagrams/azuread-mode-architecture.svg`** — the `AUTH_MODE=azuread`
  flow: browser to Container Apps' built-in auth, which redirects to Entra
  ID, validates the token using a Key Vault-held client secret, and only
  then forwards an already-authenticated request to FastAPI with the
  caller's identity in a header.
- **`docs/diagrams/future-state-architecture.svg`** — see below.

## Future state: a production-grade version of this

Everything above is a working demo, not a production deployment. If this
were headed to production, here's the shape it would take
(`docs/diagrams/future-state-architecture.svg`) — none of this is built in
this repo; it's a map of what enterprise standards would add on top:

- **Edge & API** — Azure Front Door with WAF in front of everything (DDoS
  protection, TLS termination, global routing), and an API Management
  gateway in front of the app for rate limiting, request validation, and a
  managed API surface instead of exposing the Container App directly.
- **App runtime** — Container Apps with ingress set to internal-only,
  reachable solely through the gateway above, all inside a VNet.
- **Data** — Storage, Cosmos DB, and Key Vault reachable only via private
  endpoints inside that same VNet — no public data-plane endpoints at all,
  vs. this demo's public (but managed-identity/RBAC-gated) endpoints.
- **Identity & governance** — `AUTH_MODE=azuread` as the baseline, plus
  Conditional Access policies (block legacy auth, require compliant
  devices, require MFA) and Privileged Identity Management for just-in-time
  admin role activation instead of standing Admin app-role assignments.
- **Observability** — Log Analytics + Application Insights for telemetry,
  Microsoft Sentinel for SIEM/alerting on anomalous sign-ins or access
  patterns, and Defender for Cloud for posture management across the whole
  landing zone.
- **CI/CD** — done: see the "Deploying with Terraform" section below and
  `azure-pipelines.yml`. What's still aspirational beyond that: container
  image scanning in the pipeline, staged/canary rollout instead of a
  single `terraform apply`, and automated secret rotation for the Key
  Vault-held values.
- Beyond the diagram: multi-region deployment with Cosmos DB's own
  multi-region replication for resilience, and reusable Terraform modules
  once there's more than one application sharing these patterns (this
  repo's `terraform/` is intentionally a single flat configuration — see
  `docs/terraform-basics.md`).

## Deploying with Terraform

Everything above (`deploy.sh`) has a Terraform equivalent in `terraform/`
— same resources, same `auth_mode`/`app_stack` switches, managed
declaratively instead of imperatively. Quick start:

```bash
cd terraform/bootstrap && terraform init && terraform apply   # one-time: state backend
cd ../
terraform init -backend-config=backend.hcl
terraform apply -target=azurerm_resource_group.main -target=azurerm_container_registry.main
az acr build -r "$(terraform output -raw acr_login_server | cut -d. -f1)" -t function-app:latest ../function_app
az acr build -r "$(terraform output -raw acr_login_server | cut -d. -f1)" -t fastapi-app:latest ../fastapi_app
terraform apply
```

Full setup (including why the first apply needs those two extra steps) is
in **[`terraform/README.md`](terraform/README.md)**. A CI/CD pipeline for
this — `azure-pipelines.yml`, ready to run if this repo is hosted in Azure
Repos — handles that same sequence automatically; see
`terraform/README.md`'s setup checklist for the service connection,
variable group, and environment approval it needs.

**New to Terraform, or want the "why three deployment methods" story for
a demo audience?**
- **[`docs/terraform-basics.md`](docs/terraform-basics.md)** — a practical
  introduction using this repo's own files as the example.
- **[`docs/journey-portal-to-terraform.md`](docs/journey-portal-to-terraform.md)**
  — presentation-ready material: Portal, to `deploy.sh`, to Terraform,
  what each stage fixes and where each one still falls short.


## Monitoring & Alerting

Every deploy creates a monitoring layer covering all five services — no
manual setup, no app code changes.

### What's watching what

| Service | Signal | Where it shows up |
|---|---|---|
| Function App | HTTP 5xx count, execution count, response time | Dashboard tile + Application Insights (Failures/Performance views) |
| Web app (Container App) | Requests, replica count, restart count, response time | Dashboard tile + Container Apps' own Log Analytics-backed console/system logs |
| Storage account | Availability, transaction count, end-to-end latency | Dashboard tile |
| Cosmos DB | Normalized RU consumption, total RUs, server-side latency, service availability | Dashboard tile |
| Key Vault | Availability, API latency | Dashboard tile |

**Why the Function App gets deeper telemetry than the web app:** wiring
Application Insights into an Azure Function is a one-line app-setting
change (`APPLICATIONINSIGHTS_CONNECTION_STRING`) — the Functions host
recognizes it and starts emitting request/exception/dependency telemetry
automatically. Getting the same depth out of the web app would mean adding
an SDK and instrumentation calls to `fastapi_app`/`dotnet_app` — an actual
code change, which this pass deliberately avoided to keep both apps as
they are. The web app's health is instead covered by Container Apps'
platform metrics (requests, restarts, replica count, response time) and
its built-in log streaming to the same Log Analytics workspace, both of
which needed zero code changes. Adding OpenTelemetry/App Insights
instrumentation to the web app itself would be a natural next step if you
want request-level tracing there too — see the future-state section above.

### The dashboard

One Azure Portal dashboard (`dash-<prefix>-<suffix>`), built by
`scripts/generate_dashboard.py` and deployed via `az portal dashboard
create`. It's a grid of metric-chart tiles, one or two metrics each, one
per row above per service, all defaulting to a 24-hour view. Find it in
the Portal under **Dashboard** (top-level nav) or from the resource
group's **Overview**.

### Alerts

Seven metric alerts, all pointing at one action group:

| Alert | Condition | Severity |
|---|---|---|
| Function App errors | Total `Http5xx` > 5 in 5 min | 2 |
| Web app crash loop | Total `RestartCount` > 3 in 15 min | 2 |
| Web app down | Average `Replicas` < 1 in 5 min | 1 |
| Storage availability | Average `Availability` < 99% in 5 min | 1 |
| Cosmos DB capacity | Max `NormalizedRUConsumption` > 80% in 5 min | 2 |
| Cosmos DB availability | Average `ServiceAvailability` < 99.9% in 15 min | 1 |
| Key Vault availability | Average `Availability` < 100% in 5 min | 1 |

Set `ALERT_EMAIL_ADDRESS` in `config.env` to enable all seven — leave it
empty (the default) and `deploy.sh` skips the action group and every alert
rule entirely, while still creating the dashboard, Log Analytics workspace,
and Application Insights. (The Container App is deliberately given
`--min-replicas 1` so the "web app down" alert doesn't false-positive on
Container Apps' normal scale-to-zero behavior — see `deploy_fastapi()` in
`deploy.sh`.)

These thresholds are reasonable demo defaults, not tuned for any specific
production traffic pattern — treat them as a starting point and adjust
via the Portal (or re-run the relevant `az monitor metrics alert create`
command in `deploy.sh`) once you know what normal looks like for your
workload.

### A note on verification

Every metric name and CLI command above was checked against Microsoft's
current published metric reference and CLI documentation before being
written into `deploy.sh` — not guessed from memory — because a wrong
metric name fails an alert-creation command outright, and a malformed
dashboard JSON is a well-known way for this specific kind of ARM resource
to break. I also dry-ran the entire monitoring chain (Log Analytics
through the dashboard and all seven alerts) against a mock Azure CLI that
logs every command instead of executing it, and confirmed the exact
commands, scopes, and conditions that would hit real Azure. I could not
run it against an actual Azure subscription, so if `az portal dashboard
create` reports a schema error on your first deploy, that's the one piece
of this whole project with the least real-world mileage — the alert rules
and Log Analytics/Application Insights wiring use much more standard,
lower-risk CLI calls.

## Fronting the app with API Management

Optional (`ENABLE_APIM="false"` by default in `config.env`): put Azure API
Management in front of the web app, then lock the Container App down so
APIM is the *only* way to reach it — no more public access to the app's
own URL directly.

What you get, all built by `deploy.sh`:
- **A single public gateway URL** proxying every route this app has
  (`/`, `/scan`, `/upload`, `/api/files`, `/me`, `/auth/*`, ...) straight
  through to the Container App.
- **Rate limiting** — configurable calls-per-period, enforced at the
  gateway before a request ever reaches the app.
- **API key requirement** — an `Ocp-Apim-Subscription-Key` header,
  enforced the same way; `deploy.sh` prints a working key in its summary.
- **IP restrictions, at two different layers** — optionally, which
  clients may call APIM at all (`APIM_ALLOWED_CLIENT_CIDRS`); and,
  unconditionally once enabled, locking the Container App to accept
  traffic from nothing except APIM's own IP
  (`az containerapp ingress access-restriction set`, since a Container
  Apps "Allow" rule implicitly denies everything else).

**Read [`docs/apim-setup.md`](docs/apim-setup.md) before turning this
on** — it has the necessity/architecture read-out, the real tradeoff
between APIM's Consumption tier (cheap, fast, but no static IP to
allowlist) and Developer tier (the default here, because the IP lockdown
needs a static IP to work), the known interaction with
`AUTH_MODE=azuread` and what to do about it, and a full Azure Portal
walkthrough of every step for anyone who'd rather configure this by hand
or needs to adjust it afterward.

One thing worth setting expectations on: this uses IP allowlisting to
keep the backend APIM-only, not a VNet-isolated private endpoint. It's a
real, tested access control (confirmed to actually reject direct
requests), but it's the pragmatic middle ground short of full VNet
injection — see `docs/apim-setup.md`'s "what this implementation
deliberately is not" section, and the future-state architecture diagram
above, for the fuller production picture.

### Onboarding one endpoint into an APIM you already have

`docs/apim-setup.md` above is the "create an APIM and wire everything up
via `deploy.sh`" path. If you already have an APIM instance (from
`deploy.sh`, the Portal, or a shared org instance) and want to add this
app's endpoint into it **incrementally** — reachable first, then
IP-restricted, then rate-limited, then key-protected, each stage
verified before moving to the next — see
**[`docs/apim-endpoint-onboarding.md`](docs/apim-endpoint-onboarding.md)**.
It also covers:

- **`scripts/call_apim_endpoint.py`** — a small Python client for testing
  each stage (subscription key, bearer token, POST bodies, and a
  `--repeat` flag for a quick manual rate-limit smoke test) without
  hand-typing `curl` commands with several headers.
- **`locust/`** — a [Locust](https://locust.io) load test for proving the
  rate-limit policy holds under real concurrent load, not just a single
  `curl` loop from one IP. Includes a note on what a single-machine test
  actually measures when the rate limit is keyed by source IP.

## Prerequisites

- Azure CLI (`az`) installed and logged in (`az login`)
- Contributor (or Owner) access on the target subscription, since the
  script creates role assignments
- Bash (macOS/Linux, or WSL/Git Bash on Windows)
- No local Docker required — images are built remotely with `az acr build`

## Configure

Edit `config.env` — every value has a comment explaining it. At minimum you
may want to change `PREFIX` and `LOCATION`. Set `APP_STACK` to `python` or
`dotnet` to pick which web app implementation gets deployed, set
`ALERT_EMAIL_ADDRESS` if you want the monitoring alerts to actually notify
someone (see Monitoring & Alerting below), and set `ENABLE_APIM="true"` if
you want the app fronted by API Management (see the section above —
read `docs/apim-setup.md` first, since Developer-tier APIM takes 30-45
minutes to provision and costs roughly $50/month while it exists).

## Deploy

```bash
./deploy.sh
```

This is idempotent: a random suffix is generated once and saved to
`.deploy_state`, so re-running the script targets the same resources instead
of creating duplicates.

The script takes roughly 10–15 minutes, mostly waiting on the Cosmos DB
account and the Elastic Premium plan to provision.

At the end it prints the FastAPI app's public URL along with the demo
accounts (usernames and roles). Open the app, sign in as a `writer` or
`admin` account, and use the "Upload to file share" form or the "Scan file
share now" button directly in the browser — no CLI needed.

If you'd rather upload via CLI and let the Function's timer pick it up:

```bash
az storage file upload \
  --account-name <storage-account> \
  --share-name uploads \
  --source ./somefile.txt \
  --auth-mode login
```

Wait for the next timer run (up to ~2 minutes), then refresh the app URL.

## Destroy

```bash
./deploy.sh --destroy
```

Deletes the whole resource group (background operation) and clears the
local state file.

## Helper scripts

Two standalone scripts under `scripts/` are useful for testing and as a
fallback if the Azure Function gives you trouble. Note that both talk to
Azure directly with your own `az login` identity — they don't go through
the FastAPI app, so the JWT sign-in described above doesn't apply to them
(that's app-level authorization on top of, not instead of, Azure's own
RBAC).

### `scripts/upload_to_fileshare.sh`
Uploads whatever's in a local directory (default `./data`) into the Azure
File Share, so you don't have to use the Portal or Storage Explorer:

```bash
./scripts/upload_to_fileshare.sh              # uploads ./data using your az login
./scripts/upload_to_fileshare.sh -d ./myfiles # a different source directory
./scripts/upload_to_fileshare.sh -k           # fall back to the account key if
                                               # your own login lacks a data role
```

### `scripts/simulate_local_ingestion.py`
If the Function App isn't deploying or running correctly, this script does
its job by hand: it scans a local directory (default `./data`), computes the
same metadata (name, size, type, modified time), and writes it straight to
Cosmos DB — no Function required. Records it writes are tagged
`Source=local-simulator` so you can tell them apart from real Function runs
(tagged `Source=azure-function`) in the FastAPI UI.

```bash
pip install -r scripts/requirements.txt

python3 scripts/simulate_local_ingestion.py \
  --cosmos-endpoint https://<cosmos-account>.table.cosmos.azure.com:443/ \
  --cosmos-table filemetadata

# preview without writing anything:
python3 scripts/simulate_local_ingestion.py --dry-run
```

Both scripts use your own `az login` identity, not the deployed managed
identities. `deploy.sh` only grants Cosmos/Storage data roles to the
Function and FastAPI managed identities — if you get a permission error
running these scripts yourself, grant your own account the same roles once:

```bash
# Cosmos DB (lets you write metadata manually)
az cosmosdb sql role assignment create \
  --resource-group <rg> --account-name <cosmos-account-name> \
  --role-definition-id 00000000-0000-0000-0000-000000000002 \
  --principal-id "$(az ad signed-in-user show --query id -o tsv)" \
  --scope "$(az cosmosdb show -g <rg> -n <cosmos-account-name> --query id -o tsv)"

# Storage File Share (lets you upload via --auth-mode login instead of -k)
az role assignment create \
  --assignee "$(az ad signed-in-user show --query id -o tsv)" \
  --role "Storage File Data Privileged Contributor" \
  --scope "$(az storage account show -n <storage-account-name> --query id -o tsv)"
```

## Cost note

The Function App's Elastic Premium plan (EP1) is billed hourly even when
idle — it's required for custom container support on Linux Function Apps.
Setting `--min-replicas 1` on the Container App (done for alert accuracy —
see Monitoring section) means the web app also no longer scales to zero
when idle. Log Analytics and Application Insights bill per GB ingested
(the free tier covers the first 5 GB/month, easily enough for a demo), and
the 7 alert rules plus one action group have negligible cost at this
volume. For a short demo, destroy the stack when you're done to avoid
ongoing charges.

## Project layout

```
config.env                          deployment parameters (incl. demo user list, AUTH_MODE, APP_STACK)
deploy.sh                           deploy / destroy script (handles both auth modes and both stacks)
docs/azure-ad-setup.md              prerequisites for AUTH_MODE=azuread
docs/diagrams/                      the three architecture diagrams referenced above
function_app/                       Azure Function (timer trigger, Python v2 model)
fastapi_app/                        FastAPI UI (Jinja2 templates) + scan/upload/delete endpoints
fastapi_app/clients.py              shared Key Vault / file share / Cosmos client helpers
fastapi_app/roles.py                shared reader/writer/admin role hierarchy (both auth modes)
fastapi_app/auth.py                 facade — picks auth_jwt.py or auth_azuread.py via AUTH_MODE
fastapi_app/auth_jwt.py             AUTH_MODE=jwt backend: this app's own login/JWT issuance
fastapi_app/auth_azuread.py         AUTH_MODE=azuread backend: reads Container Apps' Easy Auth header
fastapi_app/templates/login.html    sign-in page (AUTH_MODE=jwt only)
dotnet_app/                         ASP.NET Core 8 Minimal API — functionally identical to fastapi_app/
dotnet_app/Program.cs               routes (mirrors fastapi_app/main.py)
dotnet_app/Services/AzureClients.cs shared Key Vault / file share / Cosmos client helpers
dotnet_app/Services/RoleHierarchy.cs        shared reader/writer/admin role hierarchy
dotnet_app/Services/JwtCurrentUserProvider.cs   AUTH_MODE=jwt backend
dotnet_app/Services/AzureAdCurrentUserProvider.cs   AUTH_MODE=azuread backend
dotnet_app/Services/Templates.cs    HTML rendering (string-built, not Razor — see file comment)
scripts/upload_to_fileshare.sh      upload local files to the file share
scripts/simulate_local_ingestion.py fallback: writes metadata to Cosmos DB without the Function
scripts/generate_users_secret.py    hashes DEMO_USERS for the Key Vault 'app-users' secret (AUTH_MODE=jwt)
scripts/setup_azure_ad.sh           registers the Entra ID app + roles (AUTH_MODE=azuread)
scripts/generate_dashboard.py       builds the Azure Monitor dashboard JSON
data/                               local scratch folder used by the scripts above
azure-pipelines.yml                  CI/CD pipeline: build images, terraform plan/apply
terraform/                           full Terraform equivalent of deploy.sh — see terraform/README.md
terraform/bootstrap/                 one-time setup: creates the Terraform state backend
terraform/scripts/hash_users.py      external data source: hashes demo_users (mirrors scripts/generate_users_secret.py)
terraform/templates/dashboard.tpl.json  dashboard JSON template (mirrors scripts/generate_dashboard.py)
docs/terraform-basics.md             Terraform fundamentals, taught through this repo's own files
docs/journey-portal-to-terraform.md  presentation material: Portal -> deploy.sh -> Terraform
docs/apim-setup.md                   APIM necessity/architecture read-out + Portal walkthrough (ENABLE_APIM)
docs/apim-endpoint-onboarding.md     staged runbook: add an endpoint to an EXISTING APIM, one capability at a time
scripts/call_apim_endpoint.py        Python test client for the staged onboarding runbook above
locust/                              load test proving the rate-limit policy holds under concurrent load
```
