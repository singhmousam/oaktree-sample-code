"""
Locust load test for this app's endpoint, run through APIM (Stage 5 of
docs/apim-endpoint-onboarding.md) — the point is to prove the rate-limit
policy from Stage 3 actually holds under concurrent load, not just a
single curl loop from one IP.

Run with:
    pip install -r locust/requirements.txt
    APIM_BASE_URL="https://<apim-name>.azure-api.net" \
    APIM_SUBSCRIPTION_KEY="<key>" \
    locust -f locust/locustfile.py --host "$APIM_BASE_URL"

Then open http://localhost:8089, set a user count and spawn rate, and
start the test. Watch the Failures column and the /healthz endpoint's
response codes in the Charts tab — 429s should start appearing once
aggregate throughput exceeds the configured rate limit.

Environment variables (all optional except when testing authenticated
routes):
    APIM_SUBSCRIPTION_KEY   Ocp-Apim-Subscription-Key value (Stage 4+)
    APIM_BEARER_TOKEN       Authorization: Bearer <token> for /api/files
                            (get one via /auth/token first, or an Entra ID
                            token if AUTH_MODE=azuread)

See the "interpreting this from a single machine" note at the bottom of
this file — it matters for understanding what you're actually measuring.
"""

import os

from locust import HttpUser, between, task

SUBSCRIPTION_KEY = os.environ.get("APIM_SUBSCRIPTION_KEY")
BEARER_TOKEN = os.environ.get("APIM_BEARER_TOKEN")


def auth_headers() -> dict:
    headers = {}
    if SUBSCRIPTION_KEY:
        headers["Ocp-Apim-Subscription-Key"] = SUBSCRIPTION_KEY
    if BEARER_TOKEN:
        headers["Authorization"] = f"Bearer {BEARER_TOKEN}"
    return headers


class WebAppUser(HttpUser):
    # Each simulated user waits 0.5-2s between tasks, rather than
    # hammering as fast as possible — a somewhat more realistic traffic
    # shape, and one that makes the rate-limit threshold easier to reason
    # about (aggregate requests/sec ≈ user_count / avg_wait_time).
    wait_time = between(0.5, 2)

    @task(5)
    def health_check(self):
        # No auth required (see main.py) — good for isolating whether
        # 429s are coming from the rate limit specifically, without an
        # auth failure muddying the response codes.
        with self.client.get("/healthz", headers=auth_headers(), catch_response=True) as resp:
            if resp.status_code == 429:
                resp.success()  # expected once the rate limit trips; not a test failure
            elif not resp.ok:
                resp.failure(f"unexpected status {resp.status_code}")

    @task(1)
    def list_files(self):
        # Exercises the subscription-key + bearer-token path together, if
        # both env vars are set. Skips gracefully (still counts as a
        # locust request, just against /healthz) if no token was provided,
        # since an unauthenticated call here would just measure 401s.
        path = "/api/files" if BEARER_TOKEN else "/healthz"
        with self.client.get(path, headers=auth_headers(), catch_response=True) as resp:
            if resp.status_code == 429:
                resp.success()
            elif not resp.ok:
                resp.failure(f"unexpected status {resp.status_code}")


# --- Interpreting this from a single machine ---
# All simulated users in one Locust process share the same source IP (the
# machine running Locust). Since Stage 3's policy is
# `<rate-limit-by-key counter-key="@(context.Request.IpAddress)">`, every
# simulated user here counts against the SAME per-IP bucket — so with 50
# simulated users, you're testing "how fast does one source IP get
# throttled," not "does each of 50 sources get its own independent
# allowance." Both are useful facts, but they're different facts.
#
# To test true per-source behavior (many independent buckets), either:
#   - Run Locust in distributed mode across multiple machines/IPs
#     (see Locust's own docs for --master/--worker), or
#   - Temporarily point a few workers at different outbound IPs
#     (e.g. via separate cloud VMs in different regions), or
#   - Accept that a single-machine run validates "the policy triggers
#     correctly," even if it doesn't validate "1000 distinct users each
#     get their own 20-per-minute allowance" — often good enough to prove
#     the policy is live and behaving as configured.
