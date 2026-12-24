"""Перевірка встановлення без завантажень і без доступу до моделей користувача."""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path


class ModelRetentionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.tool = Path(tmp.name) / "installer"
        subprocess.run(["swiftc", str(Path(__file__).with_name("install-model.swift")), "-o", cls.tool], check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.settings = self.root / "local.json"

    def test_file_and_directory(self):
        for name in ("model.bin", "model-coreml"):
            target = self.root / name
            staged = self.root / (name + ".part")
            archive = self.root / ".previous" / name

            def payload(path):
                return path if name.endswith(".bin") else path / "weights"

            for version, policy, expected in [
                ("a", None, []), ("b", None, ["a"]), ("c", "one", ["b"]),
                ("d", "all", ["b", "c"]), ("e", "none", []), ("f", "one", ["e"]),
            ]:
                if policy:
                    self.settings.write_text(json.dumps({"modelRetention": policy}))
                elif self.settings.exists():
                    self.settings.write_text("{}")
                payload(staged).parent.mkdir(exist_ok=True)
                payload(staged).write_text(version)
                subprocess.run([self.tool, target, self.settings], check=True)
                self.assertEqual(payload(target).read_text(), version)
                self.assertFalse(staged.exists())
                self.assertEqual(sorted(payload(p).read_text() for p in archive.glob("*/" + name)), expected)
            (self.root / "local.json").write_text('{"modelRetention":"unknown"}')
            payload(staged).parent.mkdir(exist_ok=True)
            payload(staged).write_text("g")
            self.assertNotEqual(subprocess.run([self.tool, target, self.settings], capture_output=True).returncode, 0)
            self.assertEqual(payload(target).read_text(), "f")
            self.assertEqual(payload(staged).read_text(), "g")


if __name__ == "__main__":
    unittest.main()
