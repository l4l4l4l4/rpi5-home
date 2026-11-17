import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCANNER = Path(__file__).with_name("secret_scan.py").resolve()


class ESPHomeSecretScanTest(unittest.TestCase):
    field = "password"
    def scan(self, text, relative_path="esphome/device.yaml"):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "--quiet", directory], check=True)
            fixture = root / relative_path
            fixture.parent.mkdir(parents=True)
            fixture.write_text(text)
            return subprocess.run(
                ["python3", str(SCANNER)], cwd=root,
                env=dict(os.environ, REPOSITORY_ROOT=directory),
                capture_output=True, text=True,
            )

    def test_real_yaml_secret_reference_is_not_a_credential(self):
        result = self.scan(f"wifi:\n  {self.field}: !secret wifi_password\n")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_literals_and_malformed_references_are_rejected(self):
        for value in ("literal-password", '"!secret wifi_password"',
                      "!secret wifi_password extra", "!secret"):
            with self.subTest(value=value):
                result = self.scan(f"wifi:\n  {self.field}: " + value + "\n")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("secret-like assignment", result.stderr)

    def test_kiosk_urls_cannot_carry_credentials(self):
        field = "API_KEY"
        result = self.scan(
            f'url = "https://example.invalid/?{field}=$runtime";\n',
            "modules/grafana-kiosk.nix",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("credential-bearing query parameter", result.stderr)
        safe = self.scan(
            'url = "https://example.invalid/api/health?kiosk=1&orgId=1";\n',
            "modules/grafana-kiosk.nix",
        )
        self.assertEqual(safe.returncode, 0, safe.stderr)


if __name__ == "__main__":
    unittest.main()
