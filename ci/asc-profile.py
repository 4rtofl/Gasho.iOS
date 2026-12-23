# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Makes a fresh App Store provisioning profile for the app with the App Store Connect API, for ci/testflight.sh.

It finds the app's bundle ID (registering it if it is missing) and the Apple Distribution certificate of the p12 (by
its serial number), deletes the profile this script made last time (a profile cannot be changed, and an old one may
have expired or name a revoked certificate), makes a new one, and installs it where Xcode looks. It prints the
profile's name.

The API key is a team key with the App Manager role, which is enough for all of this (build 194, 2026-12-23). When the
API refuses the key (401 or 403), this prints Apple's answer and exits 3. Look then at that answer, at whether the key
is still active in App Store Connect, and at whether APPLE_ASC_KEY, APPLE_ASC_KEY_ID and APPLE_ASC_ISSUER_ID are all of
the same key (CONTRIBUTING.md, "TestFlight").

  asc-profile.py <bundle ID> <certificate serial (hex)>

Environment: APPLE_ASC_KEY (the .p8 key's text), APPLE_ASC_KEY_ID, APPLE_ASC_ISSUER_ID.
"""

import base64
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
PROFILE_NAME = "Gasho Canary CI App Store"


class Refused(Exception):
    pass


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(signature):
    """An ECDSA signature from DER (openssl's output) to r || s, 32 bytes each (JWS ES256)."""

    def read_int(data, at):
        assert data[at] == 0x02
        length = data[at + 1]
        value = data[at + 2 : at + 2 + length]
        return value.lstrip(b"\x00").rjust(32, b"\x00"), at + 2 + length

    assert signature[0] == 0x30
    at = 3 if signature[1] & 0x80 else 2
    r, at = read_int(signature, at)
    s, _ = read_int(signature, at)
    return r + s


def token():
    """A JWT for the App Store Connect API, good for 15 minutes, signed with openssl."""
    header = {"alg": "ES256", "kid": os.environ["APPLE_ASC_KEY_ID"], "typ": "JWT"}
    now = int(time.time())
    claims = {"iss": os.environ["APPLE_ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    signing_input = f"{b64url(json.dumps(header).encode())}.{b64url(json.dumps(claims).encode())}"
    with tempfile.NamedTemporaryFile("w", suffix=".p8", delete=False) as key:
        key.write(os.environ["APPLE_ASC_KEY"])
    try:
        der = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", key.name],
            input=signing_input.encode(),
            capture_output=True,
            check=True,
        ).stdout
    finally:
        os.unlink(key.name)
    return f"{signing_input}.{b64url(der_to_raw(der))}"


def call(method, path, body=None, query=None):
    url = f"{API}{path}"
    if query:
        url += "?" + urllib.parse.urlencode(query)
    request = urllib.request.Request(url, method=method)
    request.add_header("Authorization", f"Bearer {token()}")
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(request, data) as response:
            text = response.read()
            return json.loads(text) if text else None
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")
        if error.code in (401, 403):
            raise Refused(f"{method} {path}: HTTP {error.code}: {detail}") from error
        raise RuntimeError(f"{method} {path}: HTTP {error.code}: {detail}") from error


def bundle_id(identifier):
    found = call("GET", "/bundleIds", query={"filter[identifier]": identifier, "limit": "200"})
    for item in found["data"]:
        if item["attributes"]["identifier"] == identifier:
            return item["id"]
    made = call(
        "POST",
        "/bundleIds",
        {
            "data": {
                "type": "bundleIds",
                "attributes": {"identifier": identifier, "name": "Gasho Canary", "platform": "IOS"},
            }
        },
    )
    print(f"Registered the bundle ID {identifier}", file=sys.stderr)
    return made["data"]["id"]


def certificate(serial):
    want = serial.lower().lstrip("0")
    found = call(
        "GET",
        "/certificates",
        query={"filter[certificateType]": "DISTRIBUTION,IOS_DISTRIBUTION", "limit": "200"},
    )
    for item in found["data"]:
        if item["attributes"].get("serialNumber", "").lower().lstrip("0") == want:
            return item["id"]
    raise RuntimeError(f"No Apple Distribution certificate with the serial number {serial} in the team")


def main():
    identifier, serial = sys.argv[1], sys.argv[2]
    try:
        bundle = bundle_id(identifier)
        cert = certificate(serial)
        old = call("GET", "/profiles", query={"filter[name]": PROFILE_NAME, "limit": "200"})
        for item in old["data"]:
            call("DELETE", f"/profiles/{item['id']}")
        made = call(
            "POST",
            "/profiles",
            {
                "data": {
                    "type": "profiles",
                    "attributes": {"name": PROFILE_NAME, "profileType": "IOS_APP_STORE"},
                    "relationships": {
                        "bundleId": {"data": {"type": "bundleIds", "id": bundle}},
                        "certificates": {"data": [{"type": "certificates", "id": cert}]},
                    },
                }
            },
        )
    except Refused as error:
        print(
            "::error::The App Store Connect API refused the key. The App Manager role is enough, so check that the key "
            "is still active and that APPLE_ASC_KEY, APPLE_ASC_KEY_ID and APPLE_ASC_ISSUER_ID are of the same key "
            f"(CONTRIBUTING.md, TestFlight). Apple's answer: {error}",
            file=sys.stderr,
        )
        return 3
    attributes = made["data"]["attributes"]
    content = base64.b64decode(attributes["profileContent"])
    # Xcode 16 and later read the second folder; older tools the first.
    for folder in ("Library/MobileDevice/Provisioning Profiles", "Library/Developer/Xcode/UserData/Provisioning Profiles"):
        path = pathlib.Path.home() / folder
        path.mkdir(parents=True, exist_ok=True)
        (path / f"{attributes['uuid']}.mobileprovision").write_bytes(content)
    print(attributes["name"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
