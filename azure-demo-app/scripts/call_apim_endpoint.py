#!/usr/bin/env python3
"""
Calls this app's endpoint through APIM (or directly, if you skip
--subscription-key and point --base-url at the Container App itself) —
useful for testing each stage in docs/apim-endpoint-onboarding.md without
reaching for a browser or hand-typing curl commands with several headers.

Usage:
    python3 scripts/call_apim_endpoint.py --base-url https://<apim-name>.azure-api.net --path /healthz

    # With auth (Stage 4 onward):
    python3 scripts/call_apim_endpoint.py \\
        --base-url https://<apim-name>.azure-api.net \\
        --path /api/files \\
        --subscription-key <key> \\
        --bearer-token <jwt-or-entra-token>

    # POST with a body:
    python3 scripts/call_apim_endpoint.py \\
        --base-url https://<apim-name>.azure-api.net \\
        --path /scan --method POST \\
        --subscription-key <key> --bearer-token <token>

    # Quick manual rate-limit smoke-test (fire N requests back to back):
    python3 scripts/call_apim_endpoint.py \\
        --base-url https://<apim-name>.azure-api.net \\
        --path /healthz --repeat 25

Exit code is 0 if every request got a 2xx response, 1 otherwise — handy in
scripts/CI without parsing output.
"""

import argparse
import json
import sys
import time

try:
    import requests
except ImportError:
    sys.exit("Missing dependency. Install it with:\n  pip install requests")


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base-url", required=True, help="e.g. https://<apim-name>.azure-api.net")
    parser.add_argument("--path", default="/healthz", help="e.g. /api/files (default: /healthz)")
    parser.add_argument("--method", default="GET", choices=["GET", "POST", "DELETE"], help="default: GET")
    parser.add_argument("--subscription-key", default=None, help="Ocp-Apim-Subscription-Key value (Stage 4+)")
    parser.add_argument("--bearer-token", default=None, help="Authorization: Bearer <token> value (app-level auth)")
    parser.add_argument("--data", default=None, help="Request body for POST, as a JSON string or form string")
    parser.add_argument("--form", action="store_true", help="Send --data as form-encoded instead of JSON")
    parser.add_argument("--repeat", type=int, default=1, help="Send the request this many times back to back (default: 1)")
    parser.add_argument("--delay", type=float, default=0, help="Seconds to sleep between repeats (default: 0)")
    parser.add_argument("--timeout", type=float, default=10, help="Request timeout in seconds (default: 10)")
    return parser.parse_args()


def build_headers(args) -> dict:
    headers = {}
    if args.subscription_key:
        headers["Ocp-Apim-Subscription-Key"] = args.subscription_key
    if args.bearer_token:
        headers["Authorization"] = f"Bearer {args.bearer_token}"
    return headers


def send_once(session: requests.Session, url: str, method: str, headers: dict, args) -> requests.Response:
    kwargs = {"headers": headers, "timeout": args.timeout}
    if method == "POST" and args.data:
        if args.form:
            kwargs["data"] = args.data
        else:
            try:
                kwargs["json"] = json.loads(args.data)
            except json.JSONDecodeError:
                kwargs["data"] = args.data  # fall back to raw body
    return session.request(method, url, **kwargs)


def describe(resp: requests.Response, elapsed_ms: float) -> str:
    status_notes = {
        401: " (missing/invalid subscription key or bearer token)",
        403: " (blocked by an ip-filter policy, or role/permission denied)",
        429: " (rate limited — see Retry-After header)",
    }
    note = status_notes.get(resp.status_code, "")
    line = f"{resp.status_code}{note}  {elapsed_ms:.0f}ms"
    if resp.status_code == 429 and "Retry-After" in resp.headers:
        line += f"  retry-after={resp.headers['Retry-After']}s"
    return line


def main():
    args = parse_args()
    url = args.base_url.rstrip("/") + args.path
    headers = build_headers(args)

    print(f"{args.method} {url}")
    if headers:
        redacted = {k: (v[:6] + "..." if k == "Ocp-Apim-Subscription-Key" else v) for k, v in headers.items()}
        print(f"headers: {redacted}")
    print()

    session = requests.Session()
    all_ok = True

    for i in range(args.repeat):
        start = time.monotonic()
        try:
            resp = send_once(session, url, args.method, headers, args)
        except requests.RequestException as exc:
            print(f"[{i + 1}/{args.repeat}] request failed: {exc}")
            all_ok = False
            if args.repeat > 1 and args.delay:
                time.sleep(args.delay)
            continue
        elapsed_ms = (time.monotonic() - start) * 1000

        prefix = f"[{i + 1}/{args.repeat}] " if args.repeat > 1 else ""
        print(f"{prefix}{describe(resp, elapsed_ms)}")

        if args.repeat == 1:
            # Show the body on a single-shot call; skip it in repeat mode to
            # keep rate-limit-smoke-test output scannable.
            content_type = resp.headers.get("content-type", "")
            body = resp.text
            if "application/json" in content_type:
                try:
                    body = json.dumps(resp.json(), indent=2)
                except ValueError:
                    pass
            print(body[:2000])

        if not resp.ok:
            all_ok = False
        if args.delay and i < args.repeat - 1:
            time.sleep(args.delay)

    sys.exit(0 if all_ok else 1)


if __name__ == "__main__":
    main()
