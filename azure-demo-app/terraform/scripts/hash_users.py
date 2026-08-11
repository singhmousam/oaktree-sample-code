#!/usr/bin/env python3
"""
Terraform `external` data source program.

Reads a JSON object on stdin (Terraform's `external` data source protocol):
    {"users_json": "<JSON-encoded map: {username: {password, role}}>"}

Writes a JSON object to stdout:
    {"app_users_json": "<JSON-encoded array: [{username, password_hash, role}]>"}

The hashing scheme (PBKDF2-HMAC-SHA256, same format string) is identical to
../../scripts/generate_users_secret.py, which does the equivalent job for
deploy.sh — see that file's docstring for why the format matters (it must
match what fastapi_app/auth_jwt.py and dotnet_app/Services/JwtCurrentUserProvider.cs
expect to verify against).
"""

import binascii
import hashlib
import json
import os
import sys

PBKDF2_ITERATIONS = 200_000


def hash_password(password: str) -> str:
    salt = os.urandom(16)
    derived = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, PBKDF2_ITERATIONS)
    return (
        f"pbkdf2_sha256${PBKDF2_ITERATIONS}"
        f"${binascii.hexlify(salt).decode()}"
        f"${binascii.hexlify(derived).decode()}"
    )


def main():
    query = json.load(sys.stdin)
    users = json.loads(query["users_json"])

    result = []
    for username, info in users.items():
        result.append(
            {
                "username": username,
                "password_hash": hash_password(info["password"]),
                "role": info["role"],
            }
        )

    print(json.dumps({"app_users_json": json.dumps(result)}))


if __name__ == "__main__":
    main()
