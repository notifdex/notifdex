import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUMP_VERSION = ROOT / "tools" / "bump-version.sh"


class BumpVersionContractTests(unittest.TestCase):
    def test_bump_version_script_updates_version_and_pbxproj_in_sync(self):
        self.assertTrue(BUMP_VERSION.is_file(), "Missing tools/bump-version.sh")

        with tempfile.TemporaryDirectory() as tmp:
            tmp_root = Path(tmp)
            shutil.copy2(ROOT / "VERSION", tmp_root / "VERSION")
            pbx_dest = tmp_root / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj"
            pbx_dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(
                ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj",
                pbx_dest,
            )

            env = {**os.environ, "NOTIFDEX_REPO_ROOT": str(tmp_root)}

            ok = subprocess.run(
                ["bash", str(BUMP_VERSION), "9.8.7"],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(ok.returncode, 0, msg=ok.stdout + ok.stderr)
            self.assertEqual(
                (tmp_root / "VERSION").read_text(encoding="utf-8").strip(),
                "9.8.7",
            )

            ios_versions = re.findall(
                r"MARKETING_VERSION = ([^;]+);",
                pbx_dest.read_text(encoding="utf-8"),
            )
            self.assertGreaterEqual(len(ios_versions), 2)
            self.assertEqual(
                [v.strip() for v in ios_versions],
                ["9.8.7"] * len(ios_versions),
            )

            for bad_input in ("v9.8.8", "not-a-version", "1.2"):
                bad = subprocess.run(
                    ["bash", str(BUMP_VERSION), bad_input],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertNotEqual(
                    bad.returncode,
                    0,
                    msg=f"Expected rejection for {bad_input}",
                )

            # Failed runs must not corrupt the previously written version.
            self.assertEqual(
                (tmp_root / "VERSION").read_text(encoding="utf-8").strip(),
                "9.8.7",
            )


if __name__ == "__main__":
    unittest.main()
