# Onboarding this app's endpoint into an existing APIM

A staged runbook for adding this app's Container App as an API in an
**existing** API Management instance — one you already have, whether it
was created by `./deploy.sh` (`ENABLE_APIM=true`), by hand in the Portal,
or is a shared instance your org already runs. If you don't have an APIM
instance yet and want one created from scratch alongside this whole
stack, use `ENABLE_APIM=true` in `config.env` instead (see
`docs/apim-setup.md`) — this document assumes the APIM instance already
exists and walks through onboarding one endpoint into it, one capability
at a time.

Each stage below is independently useful and independently testable —
verify one works before moving to the next. Every stage has Portal steps
(primary) and an Azure CLI equivalent (for scripting/automation).

## What you'll need before starting

- An existing APIM instance, and permission to modify it (API Management
  Service Contributor role, or Owner/Contributor on its resource group).
- The Container App's URL: Portal > your Container App > **Overview** >
  **Application Url**, or:
  ```bash
  az containerapp show -g <resource-group> -n <container-app-name> \
    --query properties.configuration.ingress.fqdn -o tsv
  ```
- `az login` and, if using the CLI steps, the `apim` extension (installed
  automatically on first use).

Throughout, replace `<apim-name>`, `<resource-group>`, and
`<container-app-fqdn>` with your actual values.

---

## Stage 1 — Get it reachable through APIM, no restrictions yet

The goal here is purely plumbing: prove APIM can reach the Container App
and forward requests to it. No security added yet — that's Stages 2-4.

### Portal steps

1. Open your APIM instance > **APIs** (left nav) > **+ Add API** > **HTTP**.
2. Fill in:
   - **Display name**: `Web app`
   - **Name**: `webapp-api` (auto-fills from display name)
   - **Web service URL**: `https://<container-app-fqdn>`
   - **API URL suffix**: leave blank, so the API sits at APIM's root
     instead of under a sub-path
3. **Create**.
4. Select the new API > **+ Add operation**, and add two catch-all
   operations (APIM doesn't support a wildcard HTTP method, so this is
   one operation per verb this app uses):
   - **Display name**: `GET catch-all`, **HTTP verb**: `GET`,
     **URL template**: `/{path}` — then find the template parameter `path`
     that appears below the URL field and mark it **not required** (so it
     also matches the bare root `/`).
   - Repeat with **Display name**: `POST catch-all`, **HTTP verb**: `POST`,
     same URL template and template parameter setting.
5. **Save** each.

### CLI equivalent

```bash
az apim api create \
  -g <resource-group> --service-name <apim-name> \
  --api-id webapp-api --path "" --display-name "Web app" \
  --service-url "https://<container-app-fqdn>" --protocols https

az apim api operation create \
  -g <resource-group> --service-name <apim-name> --api-id webapp-api \
  --url-template "/{*path}" --method GET --display-name "GET catch-all" \
  --template-parameters name=path type=string required=false

az apim api operation create \
  -g <resource-group> --service-name <apim-name> --api-id webapp-api \
  --url-template "/{*path}" --method POST --display-name "POST catch-all" \
  --template-parameters name=path type=string required=false
```

### Verify

```bash
curl https://<apim-name>.azure-api.net/healthz
```

Expect `{"status":"ok"}` — the same response you'd get calling the
Container App directly, now proxied through APIM. If you get a 404,
double check the API's path suffix is blank and the operation's URL
template is exactly `/{path}` (Portal) / `/{*path}` (CLI/REST).

At this point, the Container App is **still directly publicly reachable
too** — Stage 1 only adds a second way in, it doesn't close the first.
That's intentional; nothing is locked down until you're ready.

---

## Stage 2 — Add IP restrictions

Now restrict *who may call APIM at all* to a short allow-list of known
IPs. This is a policy on the API (or a Product, if you're grouping
multiple APIs together — this runbook keeps it on the API directly for
simplicity, since we're onboarding one endpoint, not building a catalog).

### Portal steps

1. Open the `Web app` API > **Design** tab > **Inbound processing** >
   the `</> ` (code editor) icon.
2. Inside the `<inbound>` element, right after `<base />`, add:
   ```xml
   <ip-filter action="allow">
     <address-range from="203.0.113.5" to="203.0.113.5" />
     <address-range from="198.51.100.9" to="198.51.100.9" />
   </ip-filter>
   ```
   One `<address-range>` per allowed address (use different `from`/`to`
   values to allow a contiguous block instead of a single IP).
3. **Save**.

### CLI equivalent

```bash
cat > ip-filter-policy.xml <<'EOF'
<policies>
  <inbound>
    <base />
    <ip-filter action="allow">
      <address-range from="203.0.113.5" to="203.0.113.5" />
      <address-range from="198.51.100.9" to="198.51.100.9" />
    </ip-filter>
  </inbound>
  <backend><base /></backend>
  <outbound><base /></outbound>
  <on-error><base /></on-error>
</policies>
EOF

az apim api policy create \
  -g <resource-group> --service-name <apim-name> --api-id webapp-api \
  --policy-content @ip-filter-policy.xml
```

### Verify

From an allowed IP: the `curl` from Stage 1 still works. From anywhere
else (a phone on cellular data, a cloud shell in a different network, a
colleague not on the list): the same `curl` should now get `403
Forbidden` with a body naming the `ip-filter` policy as the cause.

**Before locking this down for real**, add your own current IP first —
`curl https://ifconfig.me` tells you what it is — so you don't
accidentally block yourself.

---

## Stage 3 — Add rate limiting, by source

"By source" means **per calling IP address**, not one shared limit
across every caller — so this uses `<rate-limit-by-key>` with the
client's IP as the key, not the plain `<rate-limit>` policy (which
limits per subscription key instead — useful too, but answers a
different question: "how much can this API key do," not "how much can
this IP do"). Both can coexist if you want both limits enforced
simultaneously; this stage adds the by-source one specifically, since
that's what was asked for.

### Portal steps

1. Same API > **Inbound processing** > code editor.
2. Add, inside `<inbound>`, after the `<ip-filter>` from Stage 2:
   ```xml
   <rate-limit-by-key calls="20" renewal-period="60"
     counter-key="@(context.Request.IpAddress)" />
   ```
   This allows 20 calls per 60 seconds, tracked independently for each
   source IP.
3. **Save**.

### CLI equivalent

```bash
cat > rate-limit-policy.xml <<'EOF'
<policies>
  <inbound>
    <base />
    <ip-filter action="allow">
      <address-range from="203.0.113.5" to="203.0.113.5" />
      <address-range from="198.51.100.9" to="198.51.100.9" />
    </ip-filter>
    <rate-limit-by-key calls="20" renewal-period="60"
      counter-key="@(context.Request.IpAddress)" />
  </inbound>
  <backend><base /></backend>
  <outbound><base /></outbound>
  <on-error><base /></on-error>
</policies>
EOF

az apim api policy create \
  -g <resource-group> --service-name <apim-name> --api-id webapp-api \
  --policy-content @rate-limit-policy.xml
```

### Verify

```bash
for i in $(seq 1 25); do
  curl -s -o /dev/null -w "%{http_code}\n" https://<apim-name>.azure-api.net/healthz
done
```

Expect `200` for the first 20, then `429 Too Many Requests` for the
remaining 5 within that 60-second window. Wait 60 seconds and the count
resets. (Stage 5 below uses Locust to do this properly, with many
simulated source IPs at once, instead of one `curl` loop from one IP.)

---

## Stage 4 — Add API key authentication

Require a subscription key (`Ocp-Apim-Subscription-Key`) on every call —
a distinct, earlier check from whatever auth the application itself does
(JWT or Entra ID sign-in). This is normally done at the **Product**
level (APIM's unit of "what a consumer subscribes to"), so this stage
introduces one.

### Portal steps

1. APIM instance > **Products** (left nav) > **+ Add**.
2. **Display name**: `Web app`, **Id**: `webapp-product`.
3. **Requires subscription**: checked.
4. **State**: **Published**.
5. Under **APIs**, add the `Web app` API from Stage 1.
6. **Create**.
7. Open the product > **Subscriptions** tab > **+ Add subscription** >
   give it a name > **Create**. Copy the **Primary key** — this is what
   callers now need to supply.

### CLI equivalent

```bash
az apim product create \
  -g <resource-group> --service-name <apim-name> \
  --product-id webapp-product --product-name "Web app" \
  --subscription-required true --state published

az apim product api add \
  -g <resource-group> --service-name <apim-name> \
  --product-id webapp-product --api-id webapp-api

az apim subscription create \
  -g <resource-group> --service-name <apim-name> \
  --product-id webapp-product --display-name "Demo subscription" \
  --state active --query primaryKey -o tsv
```

### Verify

```bash
# Without a key — expect 401 Unauthorized
curl -i https://<apim-name>.azure-api.net/healthz

# With the key — expect 200
curl https://<apim-name>.azure-api.net/healthz \
  -H "Ocp-Apim-Subscription-Key: <key-from-above>"
```

**Note on ordering**: once the API is behind a Product with a required
subscription, calls need the key regardless of source IP or rate — all
four stages' checks now run in sequence (IP filter, then rate limit,
then subscription key, then the request finally reaches the app). A
request failing an earlier check never reaches the later ones or the
app itself.

---

## Stage 5 — Load-test it with Locust

Now that Stage 3's rate limit is in place, this is where you actually
prove it holds up under concurrent load from many simulated clients —
not just one `curl` loop from one IP, which only exercises a single
counter bucket.

See `locust/README.md` and `locust/locustfile.py` for the full setup.
Quick start:

```bash
pip install -r locust/requirements.txt

APIM_BASE_URL="https://<apim-name>.azure-api.net" \
APIM_SUBSCRIPTION_KEY="<key-from-stage-4>" \
locust -f locust/locustfile.py --host "$APIM_BASE_URL"
```

Then open `http://localhost:8089`, set a number of users and spawn rate,
and start the test. Watch the **Failures** column — a healthy chunk of
`429` responses once you exceed 20 requests/minute *per simulated user*
(Locust assigns each simulated user its own source IP only if you're
running distributed across multiple machines/IPs; from a single machine,
all simulated users share one IP, so the rate limit's 20-per-60s bucket
applies to the whole test run, not per simulated user — see
`locust/README.md` for how to interpret this and how to test true
per-source behavior with multiple IPs).

## Testing it end to end (all four stages combined)

```bash
python3 scripts/call_apim_endpoint.py \
  --base-url https://<apim-name>.azure-api.net \
  --path /api/files \
  --subscription-key <key> \
  --bearer-token <jwt-or-entra-token>
```

See `scripts/call_apim_endpoint.py`'s own `--help` for every option
(method, request body, repeat count for a quick manual rate-limit
smoke-test before reaching for Locust).

## Rolling any stage back

Each stage is one policy addition — remove the corresponding XML block
from the API's (or Product's) policy and save, or set
`--subscription-required false` on the product to drop the API-key
requirement without deleting the product itself. Nothing here is
one-way.
