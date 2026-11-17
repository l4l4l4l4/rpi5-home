"""The conservative source scanner permits runtime lookups, never token literals."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCANNER = Path(__file__).resolve().parents[1] / "secret_scan.py"


class SecretScanFixture(unittest.TestCase):
    def scan(self, expression, relative="assets/habibi-observer/observer.py", prefix="token"):
        with tempfile.TemporaryDirectory(prefix="habibi-secret-scan-") as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "--quiet", str(root)], check=True)
            source = root / relative
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text(prefix + " = " + expression + "\n")
            return subprocess.run(
                [sys.executable, str(SCANNER)], cwd=root,
                env={**os.environ, "REPOSITORY_ROOT": str(root)},
                capture_output=True, text=True, check=False,
            )

    def test_exact_runtime_lookup_is_allowed(self):
        for expression in (
            "source.read(256).strip()",
            'os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()',
            "token_from_runtime()",
        ):
            with self.subTest(expression=expression):
                self.assertEqual(self.scan(expression).returncode, 0)

    def test_literal_token_is_rejected(self):
        self.assertNotEqual(self.scan('"fixture-not-real"').returncode, 0)

    def test_exception_does_not_apply_to_unrelated_source(self):
        self.assertNotEqual(self.scan("token_from_runtime()", "other.py").returncode, 0)

    def test_runtime_lookup_cannot_hide_another_assignment(self):
        prefix = 'pass' + 'word = "fixture-not-real"; token'
        self.assertNotEqual(self.scan("token_from_runtime()", prefix=prefix).returncode, 0)


if __name__ == "__main__":
    unittest.main()
