#!/usr/bin/env python3
"""Require a confirmed new ARM resource group before enabling automatic cleanup."""
import json
import re
import sys
import urllib.error
import urllib.request

from installer_identity import NoRedirect, az_json, guid


def create(subscription, name, location):
    subscription = guid(subscription)
    if not re.fullmatch(r"[a-zA-Z0-9-]+", name):
        raise ValueError("Invalid resource-group name.")
    token = az_json([
        "account", "get-access-token", "--subscription", subscription,
        "--resource", "https://management.azure.com/",
    ])["accessToken"]
    request = urllib.request.Request(
        f"https://management.azure.com/subscriptions/{subscription}/resourcegroups/{name}?api-version=2021-04-01",
        method="PUT",
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json",
                 "If-None-Match": "*"},
        data=json.dumps({"location": location, "tags": {"sample": "aks-cpu-aware-lb"}}).encode(),
    )
    with urllib.request.build_opener(NoRedirect()).open(request, timeout=60) as response:
        # A successful update (200) is not evidence that we created this group.
        if response.status != 201:
            raise ValueError("ARM did not confirm a new resource group (HTTP 201); refusing adoption, provisioning and automatic deletion. Inspect the requested group privately.")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit("Usage: create_group.py <subscription ID> <new group> <location>")
    try:
        create(*sys.argv[1:])
    except urllib.error.HTTPError as error:
        raise SystemExit(error.read().decode("utf-8", errors="replace")) from None
    except (ValueError, KeyError, OSError) as error:
        raise SystemExit(str(error)) from None
