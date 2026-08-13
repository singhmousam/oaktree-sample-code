# Fronting the app with API Management

This covers `ENABLE_APIM=true` in `config.env`: a quick read-out on why
you'd put APIM in front of this app at all, exactly what `deploy.sh` sets
up, and a full Azure Portal walkthrough of the same steps — useful if you
want to configure this by hand, understand what the script did, or adjust
something after the fact.

## Quick read-out: why APIM here

**Scope note:** this is implemented in `deploy.sh` only, not yet in the
Terraform configuration (`terraform/`) — an honest gap, not an oversight
to gloss over. The `azurerm_api_management`, `azurerm_api_management_api`,
`azurerm_api_management_product`, and `azurerm_api_management_policy`
Terraform resources cover the same ground if you want to port this over.

**What changes:** today, the Container App's URL is the app. Anyone who
finds that URL can call it directly. With APIM in front, the Container
App becomes a private implementation detail — the only public URL is
APIM's, and the Container App's own URL is locked down to accept traffic
from nothing except APIM.

**Why that's worth doing, even for a demo app:**

- **A gateway is a chokepoint you can actually govern.** Rate limiting,
  API keys, IP allowlisting — all three of this section's asks — are
  things you *could* try to bolt onto the application code itself, but
  that means every app (this one, plus whatever else your team builds)
  reimplements them independently, inconsistently, and untested. Put them
  at the gateway once, and every backend behind it inherits them for
  free.
- **The backend stops being the security boundary.** Right now, if
  someone finds the Container App's URL, they're one HTTP request away
  from hitting `auth_jwt.py`'s login endpoint directly. After this
  change, they have to go through APIM's policies first — rate limit,
  optional client IP check, subscription key — before a single byte
  reaches the application.
- **One place to see and shape traffic**, independent of which app stack
  (`fastapi_app`/`dotnet_app`) or auth mode is running behind it. APIM's
  policies don't care that this app has two implementations — they apply
  identically to both.
- **It's the natural next step from this project's own future-state
  diagram** (`docs/diagrams/future-state-architecture.svg` from the
  monitoring work) — "Edge & API: Front Door, WAF, APIM" in front of
  "App runtime: Container Apps, private ingress" is exactly this
  pattern, just without a WAF/Front Door layer on top (a reasonable next
  addition, not implemented here).

**What this implementation deliberately is not:** true network isolation.
The Container App still has a public ingress endpoint and a public
IP/DNS name — it's just configured to reject every request except ones
from APIM's IP. That's a real, meaningful access control (verified below
to actually block direct requests), but it's not the same guarantee as a
VNet-injected Container Apps environment with `internal` ingress, which
has no public endpoint to find at all. Going that far means a Premium or
StandardV2 APIM tier injected into a VNet alongside a VNet-integrated
Container Apps environment — considerably more infrastructure and cost,
appropriate for production, and out of scope for this pass. The IP
restriction approach here is the pragmatic, well-documented middle
ground Microsoft itself recommends when full VNet injection isn't in
play.

## What `deploy.sh` actually builds

With `ENABLE_APIM="true"` in `config.env`:

1. **`create_apim()`** — one APIM instance. Default SKU is **Developer**
   (see "Consumption tier tradeoff" below for why).
2. **`configure_apim_api()`** — one API, mounted at APIM's root path, with
   two catch-all operations (GET and POST — APIM doesn't support a true
   wildcard HTTP method, so this app's two verbs are two operations) using
   APIM's `/{*path}` catch-all URL template, forwarding everything to the
   Container App's URL. From the outside, every route this app has
   (`/`, `/scan`, `/upload`, `/api/files`, `/me`, `/auth/*`, ...) works
   identically through APIM — same paths, same methods, nothing rewritten.
3. **`configure_apim_product_and_policies()`** — a Product (APIM's unit of
   "here's what a consumer subscribes to") with the API attached, three
   policies applied:
   - **Rate limiting** — `<rate-limit calls="N" renewal-period="S" />`,
     configurable via `APIM_RATE_LIMIT_CALLS`/`APIM_RATE_LIMIT_PERIOD_SECONDS`.
   - **Subscription key (API key) requirement** — `subscription-required`
     on the Product, toggled by `APIM_REQUIRE_SUBSCRIPTION_KEY`. When on,
     every call needs an `Ocp-Apim-Subscription-Key` header — `deploy.sh`
     creates one and prints it in the summary.
   - **Client IP allowlisting** (optional) — `<ip-filter action="allow">`,
     populated from `APIM_ALLOWED_CLIENT_CIDRS` if you set it. This is a
     *second*, independent IP restriction from the one below — this one
     controls who may call APIM at all; the one below controls whether
     APIM's own calls to the backend get through.
4. **`restrict_containerapp_to_apim()`** — the step that actually removes
   public access: reads APIM's static outbound IP
   (`az apim show --query publicIpAddresses`) and adds it as the sole
   `Allow` rule on the Container App's ingress
   (`az containerapp ingress access-restriction set`). Container Apps'
   access-restriction rules work like a firewall allowlist: the moment
   any `Allow` rule exists, everything not matching it is denied — so
   this one rule is sufficient to lock the backend to APIM-only.

### The Consumption tier tradeoff

APIM's **Consumption** tier is dramatically cheaper (pay-per-call, ~5
minute provisioning vs. Developer's 30-45 minutes) but runs on shared
infrastructure with **no static outbound IP address** — Microsoft's own
guidance for restricting traffic from a Consumption-tier instance is to
allowlist the entire Azure *region's* IP range instead of a single IP
(published as a downloadable JSON file of Azure datacenter IP ranges).
That's a real option, but it's a far blunter instrument — you'd be
trusting "anything from this Azure region," not "specifically this APIM
instance." `deploy.sh` reflects this honestly: with `APIM_SKU=Consumption`,
`restrict_containerapp_to_apim()` skips the lockdown entirely (with a
clear message, not a silent no-op) rather than implementing a
region-range allowlist that's a materially weaker guarantee than what
"restrict to APIM" implies. If you want the actual backend lockdown, use
Developer (or Basic/Standard/Premium) tier, which all have static IPs.

### Using this with `AUTH_MODE=azuread`

There's a real interaction here, and `deploy.sh` warns about it rather
than pretending it's handled: `configure_azuread_auth()` registers the
Entra ID app's redirect URI against the Container App's **own** hostname
(`https://<container-app-fqdn>/.auth/login/aad/callback`), because at the
point that runs, APIM doesn't exist yet and the Container App's own
hostname is the only URL available. Once `restrict_containerapp_to_apim()`
later locks the Container App down to APIM-only, a browser can no longer
reach that hostname directly — but that's exactly where Entra ID's
sign-in flow tries to redirect it back to.

**To fix this by hand after deploying with both `ENABLE_APIM=true` and
`AUTH_MODE=azuread`:**

1. Update the app registration's redirect URI to point at the APIM
   gateway instead:
   ```bash
   az ad app update --id "$(grep AAD_APP_ID .azuread_state | cut -d= -f2)" \
     --web-redirect-uris "https://<apim-name>.azure-api.net/.auth/login/aad/callback"
   ```
2. Confirm APIM forwards the `Host` header through unmodified (this is
   APIM's default behavior — no policy needed unless something upstream
   changed it).

This wasn't automated in `deploy.sh` because it genuinely depends on
whether you want APIM's hostname or a custom domain to be the "real"
identity of the app going forward, which is a decision worth making
deliberately rather than having a script guess at.

## Testing it

```bash
# Through APIM (the only path that works once locked down):
curl https://<apim-name>.azure-api.net/api/files \
  -H "Authorization: Bearer <jwt>" \
  -H "Ocp-Apim-Subscription-Key: <key-from-deploy-summary>"

# Rate limit: fire this more than APIM_RATE_LIMIT_CALLS times within
# APIM_RATE_LIMIT_PERIOD_SECONDS and watch it start returning 429:
for i in $(seq 1 25); do
  curl -s -o /dev/null -w "%{http_code}\n" https://<apim-name>.azure-api.net/healthz \
    -H "Ocp-Apim-Subscription-Key: <key>"
done

# Direct access (should fail once restrict_containerapp_to_apim() has run,
# for Developer/Basic/Standard/Premium tier — Consumption tier is exempt,
# see above):
curl https://<container-app-fqdn>/healthz
# expect a connection failure / TLS handshake failure, not an HTTP response
```

## Doing this by hand in the Azure Portal

Equivalent to everything `deploy.sh` does above, if you'd rather click
through it or need to adjust something afterward.

### 1. Create the APIM instance

1. Portal > **Create a resource** > search **API Management** > **Create**.
2. Resource group: the same one everything else in this project uses.
   Region: match your other resources.
3. **Resource name**: anything unique, e.g. `apim-yourproject-demo`.
4. **Organization name** / **Administrator email**: any values (shown in
   the developer portal and system emails).
5. **Pricing tier**: **Developer** (has a static IP — see the tradeoff
   note above if you're tempted by Consumption).
6. **Create**. This takes 30-45 minutes for Developer tier — genuinely,
   not a stuck progress bar.

### 2. Add the API

1. Once created, open the APIM instance > **APIs** (left nav) > **+ Add
   API** > **HTTP** (under "Define a new API").
2. **Display name**: `Web app`. **Name**: `webapp-api`.
3. **Web service URL**: the Container App's URL (Container Apps resource
   > Overview > **Application Url**).
4. **API URL suffix**: leave blank (mounts the API at APIM's root).
5. **Create**.
6. Select the new API > **+ Add operation**:
   - **Display name**: `GET catch-all`. **HTTP verb**: `GET`.
   - **URL template**: `/{path}` — then, in the template parameters
     section that appears below the URL field, mark `path` as **not
     required**, so it also matches the bare root path.
   - **Save**.
7. Repeat step 6 for `POST catch-all` with **HTTP verb**: `POST`.

### 3. Create the Product, attach the API, require a subscription key

1. **Products** (left nav) > **+ Add**.
2. **Display name**: `Web app`. **Id**: `webapp-product`.
3. **Requires subscription**: checked (this is the "API key required"
   toggle).
4. **State**: **Published**.
5. Under **APIs**, add the `Web app` API you just created.
6. **Create**.
7. Open the product > **Subscriptions** tab > **+ Add subscription** to
   generate a key you can test with. Copy the **Primary key**.

### 4. Add the rate-limit (and optional IP-filter) policy

1. Open the `Web app` product > **Policies** (left nav) > **</> Code
   editor** (or the pencil icon next to Inbound processing).
2. Inside the `<inbound>` element, just after `<base />`, add:
   ```xml
   <rate-limit calls="20" renewal-period="60" />
   ```
   (adjust the numbers to taste — these match `deploy.sh`'s defaults).
3. **Optional** — to also restrict which clients may call APIM itself,
   add directly below the rate-limit line:
   ```xml
   <ip-filter action="allow">
     <address-range from="203.0.113.5" to="203.0.113.5" />
   </ip-filter>
   ```
   (one `<address-range>` per allowed address; use a range with different
   `from`/`to` values to allow a block of addresses).
4. **Save**.

### 5. Lock the Container App down to APIM-only

1. Find APIM's static IP: open the APIM instance > **Overview** — the
   **Virtual IP** field. (Developer/Basic/Standard/Premium tier only —
   Consumption tier has no static IP; see the tradeoff note above.)
2. Go to the **Container App** resource > **Ingress** (left nav, under
   Settings).
3. Toggle **IP Security Restrictions Mode** to **Allow traffic from IPs
   configured below, deny all other traffic**.
4. **+ Add** > enter APIM's IP as `<that-ip>/32`, give it a name like
   `allow-apim-only`, **Add**.
5. **Save**. From this point, only APIM can reach the Container App
   directly.

### 6. Test it

Same as the "Testing it" section above — call the APIM gateway URL
(APIM instance > **Overview** > **Gateway URL**) with the subscription
key from step 3.7, and confirm the Container App's own direct URL now
fails.

## Cleanup

`./deploy.sh --destroy` (or deleting the resource group in the Portal)
removes the APIM instance along with everything else — no separate
cleanup step needed, unlike the Entra ID app registration from
`docs/azure-ad-setup.md`, which intentionally lives outside the resource
group.
