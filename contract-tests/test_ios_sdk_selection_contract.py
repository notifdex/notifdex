import os
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE_SCRIPT = ROOT / "tools" / "archive-ios-testflight.sh"


def make_fake_xcode(base: Path, name: str, version: str) -> Path:
    dev_dir = base / name / "Contents" / "Developer"
    dev_dir.mkdir(parents=True, exist_ok=True)
    plist_path = base / name / "Contents" / "Info.plist"
    with plist_path.open("wb") as f:
        plistlib.dump({"CFBundleShortVersionString": version}, f)
    return dev_dir


class IOSSDKSelectionContractTests(unittest.TestCase):
    def test_archive_script_prefers_newest_stable_xcode_27_over_older_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            apps = Path(tmp)
            make_fake_xcode(apps, "Xcode.app", "26.6")
            make_fake_xcode(apps, "Xcode_26.6.app", "26.6")
            make_fake_xcode(apps, "Xcode_27.0-beta.app", "27.0")
            expected = make_fake_xcode(apps, "Xcode_27.0.app", "27.0")

            env = {k: v for k, v in os.environ.items() if k != "DEVELOPER_DIR"}
            env["NOTIFDEX_XCODE_SEARCH_DIR"] = str(apps)

            res = subprocess.run(
                ["bash", str(ARCHIVE_SCRIPT), "--print-developer-dir"],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res.returncode, 0, msg=res.stdout + res.stderr)
            self.assertEqual(res.stdout.strip(), str(expected))

    def test_archive_script_honors_explicit_developer_dir_override(self):
        custom_dir = "/custom/Xcode_27.1.app/Contents/Developer"
        env = {**os.environ, "DEVELOPER_DIR": custom_dir}
        res = subprocess.run(
            ["bash", str(ARCHIVE_SCRIPT), "--print-developer-dir"],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, msg=res.stdout + res.stderr)
        self.assertEqual(res.stdout.strip(), custom_dir)

    def test_archive_script_logs_sdk_version_and_warns_on_itms_90725(self):
        script = ARCHIVE_SCRIPT.read_text(encoding="utf-8")
        for required in (
            "xcrun --sdk iphoneos --show-sdk-version",
            "ITMS-90725",
            "NOTIFDEX_REQUIRE_IOS_SDK_27",
        ):
            self.assertIn(required, script)


if __name__ == "__main__":
    unittest.main()
