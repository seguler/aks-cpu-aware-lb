#!/usr/bin/env python3
"""Resolve the current delegated ARM user without Microsoft Graph."""
import base64
import binascii
import json
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request


class DiscoveryError(ValueError):
    pass


def guid(value):
    if not isinstance(value, str) or not re.fullmatch(
        r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", value
    ):
        raise DiscoveryError("Expected a tenant-local GUID.")
    return value.lower()


def az_json(arguments):
    result = subprocess.run(
        ["az", *arguments, "--only-show-errors", "-o", "json"],
        capture_output=True, text=True, check=False,
    )
    if result.returncode:
        raise DiscoveryError("Azure CLI context/token read failed; refresh the selected native login.")
    return json.loads(result.stdout)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def discover(subscription):
    context = az_json(["account", "show", "--subscription", subscription])
    selected_id = guid(context["id"])
    tenant = guid(context["tenantId"])
    if context.get("state") != "Enabled" or context.get("user", {}).get("type") != "user":
        raise DiscoveryError("Automatic bootstrap requires a delegated User login; use an explicit typed installer override for other principals.")
    token = az_json([
        "account", "get-access-token", "--subscription", selected_id,
        "--resource", "https://management.azure.com/",
    ])["accessToken"]
    if not isinstance(token, str):
        raise DiscoveryError("Azure CLI returned an invalid token.")
    request = urllib.request.Request(
        f"https://management.azure.com/subscriptions/{selected_id}?api-version=2022-12-01",
        headers={"Authorization": "Bearer " + token},
    )
    # ARM validates this exact token. Decoding JWT claims alone proves nothing.
    try:
        with urllib.request.build_opener(NoRedirect()).open(request, timeout=30) as response:
            accepted = json.load(response)
    except urllib.error.HTTPError as error:
        raise DiscoveryError(f"ARM did not accept the selected caller context (HTTP {error.code}); no installer was inferred.") from None
    except urllib.error.URLError:
        raise DiscoveryError("ARM context validation could not connect; no installer was inferred.") from None
    if guid(accepted["subscriptionId"]) != selected_id or guid(accepted["tenantId"]) != tenant:
        raise DiscoveryError("ARM returned a different subscription or tenant.")
    parts = token.split(".")
    if len(parts) != 3:
        raise DiscoveryError("ARM token claims are not readable; supply an explicit typed installer override.")
    claims = json.loads(base64.urlsafe_b64decode(parts[1] + "=" * (-len(parts[1]) % 4)))
    if guid(claims["tid"]) != tenant:
        raise DiscoveryError("Accepted token tenant does not match the selected subscription.")
    expires, starts = claims["exp"], claims["nbf"]
    if type(expires) not in (int, float) or type(starts) not in (int, float) or not starts <= time.time() < expires:
        raise DiscoveryError("Accepted token is outside its validity interval.")
    if claims.get("idtyp") not in (None, "user") or not isinstance(claims.get("scp"), str) or not claims["scp"].strip():
        raise DiscoveryError("Automatic bootstrap requires a delegated User token, not an application identity.")
    return guid(claims["oid"])


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: installer_identity.py <selected subscription>")
    try:
        print(discover(sys.argv[1]))
    except DiscoveryError as error:
        raise SystemExit(str(error)) from None
    except (ValueError, KeyError, TypeError, binascii.Error, OSError):
        # Never echo token payloads, raw CLI diagnostics, or network exception text.
        raise SystemExit("Unexpected Azure context/token response; no installer was inferred.") from None
