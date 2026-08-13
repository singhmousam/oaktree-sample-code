# Load-testing the APIM-fronted endpoint with Locust

This is Stage 5 of `docs/apim-endpoint-onboarding.md` — validating that
the rate-limit policy from Stage 3 actually holds under concurrent load,
not just a single `curl` loop from one machine.

## Setup

```bash
pip install -r locust/requirements.txt
```

## Run it

```bash
APIM_BASE_URL="https://<apim-name>.azure-api.net" \
APIM_SUBSCRIPTION_KEY="<key-from-stage-4>" \
locust -f locust/locustfile.py --host "$APIM_BASE_URL"
```

Open `http://localhost:8089`, set a number of users and a spawn rate,
and start the test.

To also exercise the authenticated `/api/files` route (instead of just
the public `/healthz`), get a token first and add it:

```bash
# JWT mode:
TOKEN=$(curl -s -X POST "$APIM_BASE_URL/auth/token" \
  -d "username=writer1&password=<pw>" \
  -H "Ocp-Apim-Subscription-Key: $APIM_SUBSCRIPTION_KEY" | python3 -c "import sys,json; print(json.load(sys.stdin)['access_token'])")

APIM_BASE_URL="https://<apim-name>.azure-api.net" \
APIM_SUBSCRIPTION_KEY="<key>" \
APIM_BEARER_TOKEN="$TOKEN" \
locust -f locust/locustfile.py --host "$APIM_BASE_URL"
```

## Headless mode (for scripting/CI, no web UI)

```bash
APIM_BASE_URL="https://<apim-name>.azure-api.net" \
APIM_SUBSCRIPTION_KEY="<key>" \
locust -f locust/locustfile.py --host "$APIM_BASE_URL" \
  --headless --users 20 --spawn-rate 5 --run-time 60s
```

## What to look for

- **Response codes over time** (Charts tab in the web UI, or the summary
  table in headless mode): once aggregate request volume exceeds Stage
  3's configured limit (20 calls/60s by default), you should start
  seeing `429` responses. The `locustfile.py` treats `429` as an
  *expected*, successful test outcome (not a Locust "failure") — the
  point of this test is to confirm the limit triggers, not to treat
  triggering it as something going wrong.
- **A 429-free run** at low load, with 429s appearing as you increase
  users/spawn-rate, is exactly the signature you want to see — it
  confirms the policy is live and calibrated roughly where you set it.

## Important: what a single-machine run actually measures

Stage 3's policy limits by **source IP**
(`counter-key="@(context.Request.IpAddress)"`). All simulated users in
one Locust process, run from one machine, share that machine's one
outbound IP — so a 50-user single-machine test is really testing "how
fast does *one* source IP get throttled," not "does each of 50
independent sources get its own allowance." Both are legitimate things
to want to know, but they're different questions.

To test true per-source, multi-IP behavior:
- Run Locust in [distributed mode](https://docs.locust.io/en/stable/running-distributed.html)
  across multiple machines/networks (`--master` / `--worker`), so each
  worker's traffic originates from a different IP, or
- Run separate single-machine tests from a few different networks/cloud
  regions and compare, or
- Treat a single-machine run as sufficient proof that "the policy exists
  and triggers correctly" without needing to prove "N independent
  sources each get N independent allowances" — often enough for a demo
  or an initial sanity check.

## Files here

- `locustfile.py` — the test definition (two tasks: `/healthz` and,
  if `APIM_BEARER_TOKEN` is set, `/api/files`)
- `requirements.txt` — just `locust` itself
