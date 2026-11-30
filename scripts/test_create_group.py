import io
import unittest
import uuid
from unittest.mock import patch

import create_group


class CreateGroupTests(unittest.TestCase):
    def test_only_confirmed_new_create_enables_caller_cleanup(self):
        for status in (200, 201):
            with self.subTest(status=status), \
                    patch.object(create_group, "az_json", return_value={"accessToken": "fixture"}), \
                    patch.object(create_group.urllib.request, "build_opener") as opener:
                response = io.BytesIO(b"{}")
                response.status = status
                opener.return_value.open.return_value = response
                if status == 201:
                    create_group.create(str(uuid.uuid4()), "fixture-new", "westus2")
                else:
                    with self.assertRaisesRegex(ValueError, "refusing adoption"):
                        create_group.create(str(uuid.uuid4()), "fixture-new", "westus2")
                request = opener.return_value.open.call_args.args[0]
                self.assertEqual(request.method, "PUT")
                self.assertEqual(request.get_header("If-none-match"), "*")


if __name__ == "__main__":
    unittest.main()
