"""Compliance, App Store 5.1.2(i), Privacy Manifest (#354), and Architecture Contracts (#356)."""
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def strip_macos_only_blocks(swift_source: str) -> str:
    """Return lines that compile on non-macOS platforms (drops `#if os(macOS)` branches)."""
    out: list[str] = []
    stack: list[tuple[bool, bool]] = []  # (is_macos_guard, in_else)
    for line in swift_source.splitlines():
        stripped = line.strip()
        if stripped.startswith("#if "):
            is_macos = stripped == "#if os(macOS)"
            stack.append((is_macos, False))
            continue
        if stripped.startswith("#elseif "):
            if stack:
                is_macos, _ = stack.pop()
                stack.append((stripped == "#elseif os(macOS)", False))
            continue
        if stripped == "#else":
            if stack:
                is_macos, _ = stack.pop()
                stack.append((is_macos, True))
            continue
        if stripped == "#endif":
            if stack:
                stack.pop()
            continue
        inside_macos_only = any(is_macos and not in_else for is_macos, in_else in stack)
        if not inside_macos_only:
            out.append(line)
    return "\n".join(out)


class PrivacyControlPlaneContractTests(unittest.TestCase):
    def test_ios_and_watchos_targets_enforce_app_review_512i_binary_scoping(self):
        shipped_dirs = [
            ROOT / "ios" / "NotifdexiOS",
            ROOT / "ios" / "NotifdexWatch",
            ROOT / "ios" / "NotifdexWatchWidgets",
        ]
        allowed_suffixes = {".swift", ".plist", ".xcprivacy", ".strings", ".xcstrings"}
        forbidden_patterns = [
            (r"\bmcp\b", "MCP reference"),
            (r"\bclaude\b", "Claude reference"),
            (r"\bopenai\b", "OpenAI reference"),
            (r"\bcodex\b", "Codex reference"),
            (r"\bcursor\b", "Cursor reference"),
            (r"\bchatgpt\b", "ChatGPT reference"),
            (r"\blocal\s+ai\b", "Local AI reference"),
            (r"\bllm\b", "LLM reference"),
            (r"full\s+disk\s+access", "Full Disk Access reference"),
            (r"AXIsProcessTrusted", "macOS Accessibility reference"),
            (r"agent-access\.json", "macOS agent-access.json reference"),
            (r"mcp-audit\.db", "macOS mcp-audit.db reference"),
            (r"shortcuts\s+telemetry", "misleading 'Shortcuts telemetry' label"),
        ]

        checked_files = 0
        for base_dir in shipped_dirs:
            self.assertTrue(base_dir.is_dir(), f"Missing shipped Apple target directory: {base_dir}")
            for path in sorted(base_dir.rglob("*")):
                if not path.is_file() or path.suffix not in allowed_suffixes:
                    continue
                checked_files += 1
                text = path.read_text(encoding="utf-8")
                rel = path.relative_to(ROOT)
                for pattern, label in forbidden_patterns:
                    match = re.search(pattern, text, re.IGNORECASE)
                    self.assertIsNone(
                        match,
                        f"App Review 5.1.2(i) / scoping violation: {label} found in {rel}: {match.group(0) if match else ''}",
                    )
        self.assertGreater(checked_files, 15, "Expected to audit all shipped iOS/watchOS source & manifest files")

    def test_all_three_apple_privacy_manifests_valid_and_bundled(self):
        expected_manifests = {
            ROOT / "ios" / "NotifdexiOS" / "PrivacyInfo.xcprivacy": {
                "NSPrivacyAccessedAPICategoryFileTimestamp": {"C617.1"},
                "NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1", "1C8F.1"},
            },
            ROOT / "ios" / "NotifdexWatch" / "PrivacyInfo.xcprivacy": {
                "NSPrivacyAccessedAPICategoryFileTimestamp": {"C617.1"},
                "NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1", "1C8F.1"},
            },
            ROOT / "ios" / "NotifdexWatchWidgets" / "PrivacyInfo.xcprivacy": {
                "NSPrivacyAccessedAPICategoryUserDefaults": {"1C8F.1"},
            },
        }

        for manifest_path, expected_apis in expected_manifests.items():
            self.assertTrue(manifest_path.is_file(), f"Missing privacy manifest: {manifest_path.relative_to(ROOT)}")
            data = plistlib.loads(manifest_path.read_bytes())
            self.assertIs(data.get("NSPrivacyTracking"), False, f"{manifest_path.name} must set NSPrivacyTracking=false")
            self.assertEqual(data.get("NSPrivacyTrackingDomains"), [], f"{manifest_path.name} must have empty tracking domains")
            self.assertEqual(data.get("NSPrivacyCollectedDataTypes"), [], f"{manifest_path.name} must declare zero collected data")

            declared = {
                entry.get("NSPrivacyAccessedAPIType"): set(entry.get("NSPrivacyAccessedAPITypeReasons") or [])
                for entry in (data.get("NSPrivacyAccessedAPITypes") or [])
            }
            for api_type, required_reasons in expected_apis.items():
                self.assertIn(api_type, declared, f"{manifest_path.relative_to(ROOT)} missing required reason API {api_type}")
                self.assertTrue(
                    required_reasons.issubset(declared[api_type]),
                    f"{manifest_path.relative_to(ROOT)} missing reasons {required_reasons - declared[api_type]} for {api_type}",
                )

        pbxproj = (ROOT / "ios" / "NotifdexiOS.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        self.assertGreaterEqual(
            pbxproj.count("PrivacyInfo.xcprivacy in Resources"),
            3,
            "All 3 Apple targets (NotifdexiOS, NotifdexWatch, NotifdexWatchWidgets) must bundle PrivacyInfo.xcprivacy in Resources",
        )

        archive_script = (ROOT / "tools" / "archive-ios-testflight.sh").read_text(encoding="utf-8")
        self.assertIn("NotifdexWatchWidgets.appex", archive_script)
        self.assertGreaterEqual(
            archive_script.count("PrivacyInfo.xcprivacy"),
            3,
            "tools/archive-ios-testflight.sh must verify PrivacyInfo.xcprivacy across all 3 Apple bundles",
        )

    def test_banned_overclaims_absent_and_honest_disclosures_present(self):
        ios_privacy_files = sorted((ROOT / "ios" / "NotifdexiOS" / "Features" / "Settings").glob("Privacy*.swift"))
        self.assertTrue(ios_privacy_files, "Missing iOS PrivacyControl feature files")
        ios_privacy_combined = "\n".join(p.read_text(encoding="utf-8") for p in ios_privacy_files)

        audited_files = [
            ROOT / "Sources" / "NotifdexApp" / "PrivacyWorkspaceView.swift",
            ROOT / "Sources" / "NotifdexApp" / "PrivacyChangePlanSheet.swift",
            *ios_privacy_files,
            ROOT / "website" / "src" / "privacy.html",
            ROOT / "website" / "src" / "agents.html",
        ]
        banned_phrases = [
            r"gdpr\s+compliant",
            r"hipaa\s+compliant",
            r"100%\s+private",
            r"nothing\s+leaves\s+your\s+machine",
        ]

        for path in audited_files:
            self.assertTrue(path.is_file(), f"Missing audited privacy surface: {path.relative_to(ROOT)}")
            text = path.read_text(encoding="utf-8")
            for pattern in banned_phrases:
                self.assertIsNone(
                    re.search(pattern, text, re.IGNORECASE),
                    f"Banned overclaim matching /{pattern}/ found in {path.relative_to(ROOT)}",
                )

        # Non-legal-advice disclaimer must appear on macOS, iOS, and website privacy surfaces.
        for label, text in (
            ("PrivacyWorkspaceView.swift", (ROOT / "Sources" / "NotifdexApp" / "PrivacyWorkspaceView.swift").read_text(encoding="utf-8")),
            ("PrivacyChangePlanSheet.swift", (ROOT / "Sources" / "NotifdexApp" / "PrivacyChangePlanSheet.swift").read_text(encoding="utf-8")),
            ("ios/NotifdexiOS/Features/Settings/Privacy*.swift", ios_privacy_combined),
            ("website/src/privacy.html", (ROOT / "website" / "src" / "privacy.html").read_text(encoding="utf-8")),
        ):
            self.assertIsNotNone(
                re.search(r"(?:not|do not constitute)\s+legal\s+advice", text, re.IGNORECASE),
                f"{label} missing non-legal-advice disclaimer",
            )

        # #344 cloud-vs-local LLM irreversibility warning must be explicit on macOS & website.
        for path in (
            ROOT / "Sources" / "NotifdexApp" / "PrivacyWorkspaceView.swift",
            ROOT / "Sources" / "NotifdexApp" / "PrivacyChangePlanSheet.swift",
            ROOT / "website" / "src" / "privacy.html",
            ROOT / "website" / "src" / "agents.html",
        ):
            text = path.read_text(encoding="utf-8").lower()
            self.assertIn("cloud", text, f"{path.relative_to(ROOT)} missing cloud LLM boundary disclosure (#344)")
            self.assertTrue(
                "irreversible" in text or "cannot be recalled" in text or "cannot be automatically recalled" in text,
                f"{path.relative_to(ROOT)} missing irreversibility disclosure (#344)",
            )

        # #231 remote snapshot retention & #354 telemetry vs Apple OS diagnostics split.
        for label, text in (
            ("PrivacyWorkspaceView.swift", (ROOT / "Sources" / "NotifdexApp" / "PrivacyWorkspaceView.swift").read_text(encoding="utf-8")),
            ("ios/NotifdexiOS/Features/Settings/Privacy*.swift", ios_privacy_combined),
            ("website/src/privacy.html", (ROOT / "website" / "src" / "privacy.html").read_text(encoding="utf-8")),
        ):
            self.assertIn("Notifdex App Telemetry", text, f"{label} missing Notifdex App Telemetry disclosure (#354)")
            self.assertIn("Apple OS Crash", text, f"{label} missing Apple OS Crash & Hang Diagnostics split (#354)")
            self.assertIn("Hide Rules", text, f"{label} missing honest Hide Rules sync disclosure")
            self.assertTrue(
                "snapshot" in text.lower(),
                f"{label} missing #231 remote iCloud snapshot retention disclosure",
            )

    def test_privacy_core_modules_are_pure_and_gate_macos_only_copy(self):
        core_files = [
            ROOT / "Sources" / "NotifdexCore" / "PrivacyControlPlane.swift",
            ROOT / "Sources" / "NotifdexCore" / "PrivacyRuntimeStatus.swift",
            ROOT / "Sources" / "NotifdexCore" / "PrivacyChangePlanner.swift",
        ]
        forbidden_imports = ("SwiftUI", "AppKit", "UIKit", "CSQLite", "SQLite3", "CloudKit")
        pkg = (ROOT / "Package.swift").read_text(encoding="utf-8")

        for path in core_files:
            self.assertTrue(path.is_file(), f"Missing pure Privacy Core file: {path.relative_to(ROOT)}")
            rel = str(path.relative_to(ROOT))
            self.assertIn(f'"{rel}"', pkg, f"{rel} not registered in Package.swift")

            src = path.read_text(encoding="utf-8")
            for imp in forbidden_imports:
                self.assertIsNone(
                    re.search(rf"^\s*import\s+{imp}\b", src, re.MULTILINE),
                    f"Pure core file {rel} must not import {imp}",
                )

            # Verify no macOS-only user-facing string literals leak outside `#if os(macOS)` blocks.
            non_macos = strip_macos_only_blocks(src)
            literals = re.findall(r'"([^"\n]*)"', non_macos)
            for literal in literals:
                for forbidden in ("Full Disk Access", "Local AI", "Local MCP", "agent-access.json", "notifdex-mcp"):
                    self.assertNotIn(
                        forbidden.lower(),
                        literal.lower(),
                        f"macOS-only string literal {literal!r} leaked into iOS/watchOS build in {rel}",
                    )

    def test_widening_gates_and_egress_security_fixes_are_enforced(self):
        # macOS Privacy UI must remain strictly @State-free.
        for name in ("PrivacyWorkspaceView.swift", "PrivacyChangePlanSheet.swift"):
            src = (ROOT / "Sources" / "NotifdexApp" / name).read_text(encoding="utf-8")
            self.assertNotIn("@State ", src, f"{name} must not use @State")

        # Settings / LocalAgentAccess / iOS Settings must route widening through shared Plan/Diff confirmation.
        settings_mac = (ROOT / "Sources" / "NotifdexApp" / "SettingsModalView.swift").read_text(encoding="utf-8")
        self.assertIn("model.requestEnableCloudKitSync()", settings_mac)
        self.assertIn("model.requestOpenFullDiskAccessSettings()", settings_mac)
        self.assertIn("model.requestSilentDatabaseRecoveryChange(", settings_mac)
        self.assertIn("model.requestAutoSyncChange(", settings_mac)
        self.assertNotIn("model.enableCloudKitSync()", settings_mac)

        local_agent_mac = (ROOT / "Sources" / "NotifdexApp" / "LocalAgentAccessView.swift").read_text(encoding="utf-8")
        self.assertIn("model.requestAgentAccessChange(", local_agent_mac)
        self.assertNotIn("model.updateAgentAccess(", local_agent_mac)

        settings_ios = "\n".join(
            p.read_text(encoding="utf-8")
            for p in (
                ROOT / "ios" / "NotifdexiOS" / "UI" / "RootTabView.swift",
                ROOT / "ios" / "NotifdexiOS" / "Features" / "Settings" / "SettingsScreen.swift",
            )
        )
        self.assertIn("requestEnableCloudKitSync()", settings_ios)
        self.assertIn("requestSetAutoSyncEnabled(", settings_ios)
        self.assertNotIn("settingsStore.enableCloudKitSync()", settings_ios)
        self.assertNotIn("store.enableCloudKitSync()", settings_ios)

        # #339 search_people empty-allowlist bypass must stay removed, and CLI must enforce redaction parity.
        mcp_proto = (ROOT / "Sources" / "NotifdexCore" / "AgentMCPProtocol.swift").read_text(encoding="utf-8")
        self.assertNotIn('name != "search_people"', mcp_proto)

        cli_main = (ROOT / "Sources" / "NotifdexCLI" / "main.swift").read_text(encoding="utf-8")
        self.assertIn("queryEvaluated(", cli_main)
        self.assertIn("AgentNotificationDTO.make(from:", cli_main)
        self.assertIn("policy.protections.redactContacts", cli_main)

    def test_privacy_control_plane_tla_spec_and_invariants_are_wired(self):
        tla_path = ROOT / "spec" / "PrivacyControlPlane.tla"
        cfg_path = ROOT / "spec" / "PrivacyControlPlane.cfg"
        self.assertTrue(tla_path.is_file(), "Missing spec/PrivacyControlPlane.tla")
        self.assertTrue(cfg_path.is_file(), "Missing spec/PrivacyControlPlane.cfg")

        tla = tla_path.read_text(encoding="utf-8")
        cfg = cfg_path.read_text(encoding="utf-8")
        check_script = (ROOT / "tools" / "check-model.sh").read_text(encoding="utf-8")
        formal_docs = (ROOT / "docs" / "formal-methods.md").read_text(encoding="utf-8")

        required_invariants = (
            "TypeOK",
            "IOSPlatformIsolation",
            "DriftDetectionSoundness",
            "RemoteSnapshotHonesty",
        )
        required_properties = (
            "NoSilentWidening",
            "HighRiskWideningRequiresAck",
            "TighteningPreservesCuratedRules",
        )

        for inv in required_invariants:
            self.assertIn(f"{inv} ==", tla, f"spec/PrivacyControlPlane.tla missing invariant {inv}")
            self.assertIn(f"INVARIANT {inv}", cfg, f"spec/PrivacyControlPlane.cfg missing INVARIANT {inv}")

        for prop in required_properties:
            self.assertIn(f"{prop} ==", tla, f"spec/PrivacyControlPlane.tla missing property {prop}")
            self.assertIn(f"PROPERTY {prop}", cfg, f"spec/PrivacyControlPlane.cfg missing PROPERTY {prop}")

        self.assertIn("run_tlc PrivacyControlPlane.cfg PrivacyControlPlane.tla", check_script)
        self.assertIn("PrivacyControlPlane.tla", formal_docs)

    def test_crash_logs_and_os_logging_never_interpolate_dynamic_data_or_use_nslog(self):
        production_roots = [
            ROOT / "Sources",
            ROOT / "ios" / "NotifdexiOS",
            ROOT / "ios" / "NotifdexWatch",
            ROOT / "ios" / "NotifdexWatchWidgets",
        ]
        checked_files = 0
        # Extract full balanced argument lists so nested calls like `fatalError(fn() + "\(x)")` cannot evade the check.
        def iter_balanced_call_args(source: str, prefix_regex: re.Pattern[str]):
            for match in prefix_regex.finditer(source):
                start = match.end()  # immediately after opening '('
                depth = 1
                i = start
                in_string = False
                escaped = False
                while i < len(source) and depth > 0:
                    ch = source[i]
                    if in_string:
                        if escaped:
                            escaped = False
                        elif ch == "\\":
                            escaped = True
                        elif ch == '"':
                            in_string = False
                    else:
                        if ch == '"':
                            in_string = True
                        elif ch == "(":
                            depth += 1
                        elif ch == ")":
                            depth -= 1
                    i += 1
                yield source[start : max(start, i - 1)]

        trap_prefixes = [
            ("fatalError", re.compile(r"\bfatalError\s*\(")),
            ("preconditionFailure", re.compile(r"\bpreconditionFailure\s*\(")),
            ("assertionFailure", re.compile(r"\bassertionFailure\s*\(")),
            ("DispatchQueue(label:)", re.compile(r"\bDispatchQueue\s*\(")),
        ]
        thread_name_pattern = re.compile(r"\bThread(?:\.current)?\.name\s*=\s*([^\n]+)")

        for base_dir in production_roots:
            self.assertTrue(base_dir.is_dir(), f"Missing production Swift root: {base_dir}")
            for path in sorted(base_dir.rglob("*.swift")):
                rel = path.relative_to(ROOT)
                if "Tests" in rel.parts:
                    continue
                checked_files += 1
                text = path.read_text(encoding="utf-8")

                for label, prefix in trap_prefixes:
                    for arg in iter_balanced_call_args(text, prefix):
                        self.assertNotIn(
                            "\\(",
                            arg,
                            f"Dynamic string interpolation in {label} in {rel}: {arg.strip()}",
                        )
                for match in thread_name_pattern.finditer(text):
                    self.assertNotIn(
                        "\\(",
                        match.group(1),
                        f"Dynamic string interpolation in Thread.name in {rel}: {match.group(0).strip()}",
                    )

                self.assertIsNone(
                    re.search(r"\bNSLog\s*\(", text),
                    f"Production Swift file {rel} must not call NSLog(",
                )
                self.assertIsNone(
                    re.search(r"privacy\s*:\s*\.public\b", text),
                    f"Production Swift file {rel} must not log dynamic data with privacy: .public",
                )

        self.assertGreater(checked_files, 40, "Expected to audit all production macOS, iOS, and watchOS Swift files")


if __name__ == "__main__":
    unittest.main()
