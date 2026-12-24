import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class CIAndSpecContractTests(unittest.TestCase):
    def test_every_tla_cfg_is_checked_by_check_model_script(self):
        script = (ROOT / "tools" / "check-model.sh").read_text(encoding="utf-8")
        cfgs = sorted(p.name for p in (ROOT / "spec").glob("*.cfg"))
        self.assertTrue(cfgs, "Expected TLA+ model configurations in spec/")
        missing = [cfg for cfg in cfgs if cfg not in script]
        self.assertEqual(missing, [], f"Unchecked TLA+ configs in tools/check-model.sh: {missing}")

    def test_every_core_sql_resource_is_declared_in_package_and_packager(self):
        package = (ROOT / "Package.swift").read_text(encoding="utf-8")
        build_app = (ROOT / "tools" / "build-app.sh").read_text(encoding="utf-8")
        sql_files = sorted(p.name for p in (ROOT / "Sources" / "NotifdexCore").glob("*.sql"))
        self.assertTrue(sql_files, "Expected SQL schema files in Sources/NotifdexCore/")
        missing_in_pkg = [name for name in sql_files if f'Sources/NotifdexCore/{name}' not in package]
        self.assertEqual(missing_in_pkg, [], f"SQL files missing from Package.swift: {missing_in_pkg}")
        uses_glob = "Sources/NotifdexCore/*.sql" in build_app
        if not uses_glob:
            missing_in_build = [name for name in sql_files if name not in build_app]
            self.assertEqual(missing_in_build, [], f"SQL files missing from tools/build-app.sh: {missing_in_build}")

    def test_ci_pins_tla_tools_checksum_and_uses_contract_tests(self):
        workflow = (ROOT / ".github" / "workflows" / "checks.yml").read_text(encoding="utf-8")
        self.assertIn("sha256sum -c -", workflow)
        self.assertRegex(workflow, r"[0-9a-f]{64}\s+\$RUNNER_TEMP/tla2tools\.jar")
        self.assertIn("discover -s contract-tests", workflow)
        self.assertIn("-warnings-as-errors", workflow)

    def test_foundation_checks_deduplicates_feature_branch_pushes(self):
        workflow = (ROOT / ".github" / "workflows" / "checks.yml").read_text(encoding="utf-8")
        self.assertNotRegex(workflow, r"(?m)^on:\s*\[.*push.*\]")
        self.assertRegex(
            workflow,
            r"(?ms)^on:\s*\n.*?^\s{2}push:\s*\n\s{4}branches:\s*(?:\[\s*main\s*\]|\n\s{6}-\s*main\b)",
        )
        self.assertRegex(workflow, r"(?m)^\s{2}pull_request:\s*$")
        self.assertRegex(workflow, r"(?m)^\s{2}workflow_dispatch:\s*$")

    def test_no_python_tests_in_swift_tests_directory(self):
        stray_python = sorted(p.name for p in (ROOT / "Tests").glob("*.py"))
        self.assertEqual(stray_python, [], f"Move Python contract tests to contract-tests/: {stray_python}")

    def test_foundation_checks_cancels_stale_pr_runs_without_canceling_main(self):
        workflow = (ROOT / ".github" / "workflows" / "checks.yml").read_text(encoding="utf-8")
        self.assertRegex(
            workflow,
            r"(?ms)^concurrency:\s*\n\s{2}group:.*\n\s{2}cancel-in-progress:\s*\$\{\{\s*github\.ref\s*!=\s*'refs/heads/main'\s*\}\}",
        )

    def test_macos_workflows_use_apple_silicon_and_preserve_warnings_as_errors(self):
        checks = (ROOT / ".github" / "workflows" / "checks.yml").read_text(encoding="utf-8")
        release = (ROOT / ".github" / "workflows" / "release-macos.yml").read_text(encoding="utf-8")
        for name, content in (("checks.yml", checks), ("release-macos.yml", release)):
            self.assertNotIn("macos-26-intel", content, f"{name} must use Apple Silicon macos-26 runner")
            self.assertRegex(content, r"(?m)^\s+runs-on:\s*macos-26\s*$", f"{name} must run on macos-26")
            self.assertIn("-warnings-as-errors", content, f"{name} must preserve -warnings-as-errors")

    def test_foundation_checks_gates_universal_packaging_off_pull_requests(self):
        workflow = (ROOT / ".github" / "workflows" / "checks.yml").read_text(encoding="utf-8")
        self.assertRegex(
            workflow,
            r"(?ms)-\s+name:\s*Package universal app\s*\n\s+if:\s*github\.event_name\s*!=\s*'pull_request'\s*\n.*?NOTIFDEX_UNIVERSAL:\s*\"?1\"?",
        )
        self.assertRegex(
            workflow,
            r"(?ms)actions/upload-artifact@v4\s*\n\s+if:\s*github\.event_name\s*!=\s*'pull_request'",
        )

    def test_foundation_checks_path_gates_macos_job_safely(self):
        workflow = (ROOT / ".github" / "workflows" / "checks.yml").read_text(encoding="utf-8")
        self.assertRegex(workflow, r"(?m)^\s{2}changes:\s*$")
        self.assertRegex(
            workflow,
            r"(?ms)^\s{2}swift:\s*\n\s{4}needs:\s*changes\s*\n\s{4}if:\s*needs\.changes\.outputs\.macos\s*==\s*'true'",
        )
        self.assertIn("NOTIFDEX_SKIP_BUILD", workflow)

    def test_build_app_avoids_redundant_per_product_swift_build_loops(self):
        script = (ROOT / "tools" / "build-app.sh").read_text(encoding="utf-8")
        self.assertNotRegex(
            script,
            r"swift build[^\n]*--product\s+",
            "tools/build-app.sh must build products in a single swift build pass per architecture",
        )
        self.assertIn("NOTIFDEX_SKIP_BUILD", script)
        self.assertIn("NOTIFDEX_SWIFT_BUILD_FLAGS", script)
