import pathlib
import plistlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

PRODUCTION_SWIFT_DIRS = [
    ROOT / "Sources" / "NotifdexCore",
    ROOT / "Sources" / "NotifdexMac",
    ROOT / "Sources" / "NotifdexApp",
    ROOT / "Sources" / "NotifdexCLI",
    ROOT / "Sources" / "NotifdexMCP",
    ROOT / "Sources" / "NotifdexCapture",
    ROOT / "ios" / "NotifdexiOS",
    ROOT / "ios" / "NotifdexWatch",
    ROOT / "ios" / "NotifdexWatchWidgets",
]

NON_CLI_APP_SWIFT_DIRS = [
    ROOT / "Sources" / "NotifdexCore",
    ROOT / "Sources" / "NotifdexMac",
    ROOT / "ios" / "NotifdexiOS",
    ROOT / "ios" / "NotifdexWatch",
    ROOT / "ios" / "NotifdexWatchWidgets",
]

FORBIDDEN_TELEMETRY_OR_CRASH_SDKS = (
    "Crashlytics",
    "Sentry",
    "MetricKit",
    "Bugsnag",
    "Firebase",
    "Mixpanel",
    "Amplitude",
    "PostHog",
    "TelemetryDeck",
)


def iter_swift_files(dirs: list[pathlib.Path]) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for base in dirs:
        if base.is_dir():
            files.extend(sorted(base.rglob("*.swift")))
    return files


def strip_line_comments(text: str) -> list[tuple[int, str]]:
    result: list[tuple[int, str]] = []
    for idx, line in enumerate(text.splitlines(), start=1):
        stripped = line.lstrip()
        if stripped.startswith("//"):
            continue
        result.append((idx, line))
    return result


class CrashPIIGuardrailsContractTests(unittest.TestCase):
    """P1 Privacy Guardrails (Issue #384): zero PII leakage in crash logs, diagnostics, and Release logs."""

    def test_no_nslog_os_log_debug_print_dump_or_public_privacy_in_production_swift(self):
        patterns = [
            (re.compile(r"\bNSLog\s*\("), "NSLog() is banned across the codebase"),
            (re.compile(r"\bos_log\s*\("), "os_log() is banned; use zero-logging in Release builds"),
            (re.compile(r"\bdebugPrint\s*\("), "debugPrint() is banned in production code"),
            (re.compile(r"\bdump\s*\("), "dump() is banned in production code"),
            (re.compile(r"privacy\s*:\s*\.public\b"), "privacy: .public is banned to prevent OSLog PII leaks"),
            (re.compile(r"\btry!"), "try! is banned in production code"),
            (re.compile(r"\bNSException\s*\("), "NSException() is banned in production code"),
        ]
        violations: list[str] = []
        for path in iter_swift_files(PRODUCTION_SWIFT_DIRS):
            rel = path.relative_to(ROOT)
            for lineno, line in strip_line_comments(path.read_text(encoding="utf-8")):
                for regex, reason in patterns:
                    if regex.search(line):
                        violations.append(f"{rel}:{lineno}: {reason} -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_no_unguarded_print_in_non_cli_app_targets(self):
        print_re = re.compile(r"(?<![A-Za-z0-9_])print\s*\(")
        violations: list[str] = []
        for path in iter_swift_files(NON_CLI_APP_SWIFT_DIRS):
            rel = path.relative_to(ROOT)
            for lineno, line in strip_line_comments(path.read_text(encoding="utf-8")):
                if print_re.search(line):
                    violations.append(f"{rel}:{lineno}: print() is banned in app/core targets -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_no_string_interpolation_in_crash_traps(self):
        trap_re = re.compile(r"\b(fatalError|preconditionFailure|assertionFailure|precondition|assert)\s*\(([^)]*)\)")
        violations: list[str] = []
        for path in iter_swift_files(PRODUCTION_SWIFT_DIRS):
            rel = path.relative_to(ROOT)
            for lineno, line in strip_line_comments(path.read_text(encoding="utf-8")):
                for match in trap_re.finditer(line):
                    args = match.group(2)
                    if r"\(" in args:
                        violations.append(
                            f"{rel}:{lineno}: string interpolation inside {match.group(1)}() -> {line.strip()}"
                        )
        self.assertEqual(violations, [], "\n".join(violations))

    def test_dispatch_queue_labels_are_static_reverse_dns_and_no_thread_name_mutation(self):
        queue_re = re.compile(r'DispatchQueue\s*\(\s*label\s*:\s*([^,\)]+)')
        static_label_re = re.compile(r'^"com\.notifdex\.[a-z0-9.\-]+"$')
        thread_name_re = re.compile(r"\bThread(\.current)?\.name\b")
        violations: list[str] = []
        for path in iter_swift_files(PRODUCTION_SWIFT_DIRS):
            rel = path.relative_to(ROOT)
            for lineno, line in strip_line_comments(path.read_text(encoding="utf-8")):
                for match in queue_re.finditer(line):
                    label_expr = match.group(1).strip()
                    if not static_label_re.match(label_expr):
                        violations.append(
                            f"{rel}:{lineno}: DispatchQueue label must be static com.notifdex.* literal -> {label_expr}"
                        )
                if thread_name_re.search(line):
                    violations.append(f"{rel}:{lineno}: Thread.name access/mutation is banned -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_no_third_party_crash_or_telemetry_sdks(self):
        scan_files = [ROOT / "Package.swift"] + iter_swift_files(PRODUCTION_SWIFT_DIRS)
        pbxproj = ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj"
        if pbxproj.is_file():
            scan_files.append(pbxproj)
        violations: list[str] = []
        sdk_re = re.compile(r"\b(" + "|".join(FORBIDDEN_TELEMETRY_OR_CRASH_SDKS) + r")\b")
        for path in scan_files:
            rel = path.relative_to(ROOT)
            for lineno, line in strip_line_comments(path.read_text(encoding="utf-8")):
                if sdk_re.search(line):
                    violations.append(f"{rel}:{lineno}: forbidden crash/telemetry SDK reference -> {line.strip()}")
        self.assertEqual(violations, [], "\n".join(violations))

    def test_capture_intent_os_logger_is_debug_only(self):
        intent_path = ROOT / "ios" / "NotifdexiOS" / "Intents" / "CaptureNotificationIntent.swift"
        text = intent_path.read_text(encoding="utf-8")
        # Ensure logger.error / logger.info only appear inside an `#if DEBUG` block in `record(...)`.
        record_match = re.search(r"public static func record\((.*?)\n    \}", text, re.S)
        self.assertIsNotNone(record_match, "Could not locate CaptureIntentDiagnostics.record")
        body = record_match.group(1)
        self.assertIn("#if DEBUG", body, "OSLog calls in CaptureIntentDiagnostics.record must be gated behind #if DEBUG")
        self.assertNotIn("privacy: .public", body)

    def test_privacy_manifests_declare_zero_tracking_and_zero_collected_data(self):
        manifests = [
            ROOT / "ios" / "NotifdexiOS" / "PrivacyInfo.xcprivacy",
            ROOT / "ios" / "NotifdexWatch" / "PrivacyInfo.xcprivacy",
            ROOT / "ios" / "NotifdexWatchWidgets" / "PrivacyInfo.xcprivacy",
        ]
        for manifest in manifests:
            self.assertTrue(manifest.is_file(), f"Missing {manifest.relative_to(ROOT)}")
            data = plistlib.loads(manifest.read_bytes())
            self.assertIs(data.get("NSPrivacyTracking"), False, f"{manifest.name}: NSPrivacyTracking must be false")
            self.assertEqual(
                data.get("NSPrivacyCollectedDataTypes"),
                [],
                f"{manifest.name}: NSPrivacyCollectedDataTypes must be empty",
            )


if __name__ == "__main__":
    unittest.main()
