import base64
import io
import json
import time
import unittest
import urllib.error
import uuid
from unittest.mock import patch

import installer_identity as identity


class InstallerIdentityTests(unittest.TestCase):
    def setUp(self):
        self.subscription, self.tenant, self.user = (str(uuid.uuid4()) for _ in range(3))
        self.context = {
            "id": self.subscription, "tenantId": self.tenant, "state": "Enabled",
            "user": {"type": "user"},
        }
        self.claims = {
            "tid": self.tenant, "oid": self.user, "scp": "user_impersonation",
            "nbf": time.time() - 60, "exp": time.time() + 3600,
        }

    def token(self):
        payload = base64.urlsafe_b64encode(json.dumps(self.claims).encode()).decode().rstrip("=")
        return "fixture." + payload + ".fixture"

    def discover(self, arm_error=None, returned_tenant=None):
        token = self.token()
        with patch.object(identity, "az_json", side_effect=[self.context, {"accessToken": token}]), \
                patch.object(identity.urllib.request, "build_opener") as opener:
            if arm_error:
                opener.return_value.open.side_effect = arm_error
            else:
                opener.return_value.open.return_value = io.BytesIO(
                    json.dumps({
                        "subscriptionId": self.subscription,
                        "tenantId": returned_tenant or self.tenant,
                    }).encode()
                )
            result = identity.discover("fixture-subscription")
            request = opener.return_value.open.call_args.args[0]
            self.assertEqual(request.get_header("Authorization"), "Bearer " + token)
            self.assertEqual(
                request.full_url,
                f"https://management.azure.com/subscriptions/{self.subscription}?api-version=2022-12-01",
            )
            return result

    def test_exact_arm_accepted_token_supplies_tenant_local_user(self):
        self.assertEqual(self.discover(), self.user)

    def test_decodable_claims_do_not_override_arm_rejection(self):
        error = urllib.error.HTTPError("fixture", 403, "denied", {}, None)
        with self.assertRaisesRegex(ValueError, "HTTP 403"):
            self.discover(error)

    def test_arm_subscription_tenant_must_match_selected_context(self):
        with self.assertRaisesRegex(ValueError, "different subscription or tenant"):
            self.discover(returned_tenant=str(uuid.uuid4()))

    def test_wrong_tenant_expired_application_and_invalid_oid_are_rejected(self):
        for field, value in [
            ("tid", str(uuid.uuid4())), ("exp", time.time() - 1),
            ("nbf", time.time() + 3600), ("scp", ""), ("oid", "not-a-guid"),
        ]:
            with self.subTest(field=field):
                original = self.claims[field]
                self.claims[field] = value
                with self.assertRaises(ValueError):
                    self.discover()
                self.claims[field] = original

    def test_service_principal_context_is_not_fabricated_as_user(self):
        self.context["user"]["type"] = "servicePrincipal"
        with self.assertRaisesRegex(ValueError, "delegated User login"):
            self.discover()

    def test_application_marker_is_rejected_even_with_user_shaped_claims(self):
        self.claims["idtyp"] = "app"
        with self.assertRaisesRegex(ValueError, "delegated User token"):
            self.discover()


if __name__ == "__main__":
    unittest.main()
