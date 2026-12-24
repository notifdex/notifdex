import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
IOS_ROOT = ROOT / "ios" / "NotifdexiOS"


class IOSArchitectureGuardrailsTests(unittest.TestCase):
    """Architectural guardrails for the modular iOS app (#399 / #406)."""

    def test_god_viewmodel_and_monolithic_snapshot_are_retired(self):
        self.assertFalse(
            (IOS_ROOT / "UI" / "AppViewModel.swift").exists(),
            "AppViewModel.swift must remain retired; use @Observable feature stores + AppDependencies.",
        )
        for swift_file in sorted(IOS_ROOT.rglob("*.swift")):
            text = swift_file.read_text(encoding="utf-8")
            rel = swift_file.relative_to(ROOT)
            self.assertNotIn("class AppViewModel", text, f"{rel} re-introduced AppViewModel")
            self.assertNotIn("struct AppReloadSnapshot", text, f"{rel} re-introduced monolithic AppReloadSnapshot")
            self.assertNotIn("loadFullSnapshotLocked", text, f"{rel} re-introduced loadFullSnapshotLocked")

    def test_no_observable_object_god_viewmodels_in_features(self):
        features_dir = IOS_ROOT / "Features"
        self.assertTrue(features_dir.is_dir())
        violations: list[str] = []
        observable_obj_re = re.compile(r"\bclass\s+\w+\s*:[^{]*\bObservableObject\b")
        for swift_file in sorted(features_dir.rglob("*.swift")):
            text = swift_file.read_text(encoding="utf-8")
            if observable_obj_re.search(text):
                violations.append(str(swift_file.relative_to(ROOT)))
        self.assertEqual(
            violations,
            [],
            f"Feature stores must use @Observable instead of ObservableObject: {violations}",
        )

    def test_zero_sync_queue_calls_in_ui_and_features(self):
        forbidden_re = re.compile(r"\b(ingestQueue|captureQueue)\.sync\b")
        violations: list[str] = []
        for subdir in (IOS_ROOT / "UI", IOS_ROOT / "Features"):
            for swift_file in sorted(subdir.rglob("*.swift")):
                rel = swift_file.relative_to(ROOT)
                for lineno, line in enumerate(swift_file.read_text(encoding="utf-8").splitlines(), start=1):
                    if line.lstrip().startswith("//"):
                        continue
                    if forbidden_re.search(line):
                        violations.append(f"{rel}:{lineno}: {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_swiftui_view_files_stay_under_600_lines(self):
        """Enforce a 600-line ceiling on SwiftUI View files under ios/NotifdexiOS/{UI,Features}/."""
        max_lines = 600
        view_decl_re = re.compile(r"\bstruct\s+\w+\s*:[^{]*\bView\b")
        violations: list[str] = []
        for subdir in (IOS_ROOT / "UI", IOS_ROOT / "Features"):
            for swift_file in sorted(subdir.rglob("*.swift")):
                text = swift_file.read_text(encoding="utf-8")
                if not view_decl_re.search(text):
                    continue
                line_count = len(text.splitlines())
                if line_count > max_lines:
                    violations.append(f"{swift_file.relative_to(ROOT)}: {line_count} lines (limit {max_lines})")
        self.assertEqual(violations, [], "\n".join(violations))


if __name__ == "__main__":
    unittest.main()
