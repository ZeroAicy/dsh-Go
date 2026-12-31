"""Check the Termux entrypoint without running the Android toolchain."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class TermuxBuildTest(unittest.TestCase):
    def exercise(self, runtime_status=0, apk_status=0, config="", store=""):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "runtime").mkdir()
            (root / "tooling").mkdir()
            (root / "tooling/env.sh").write_text(config)
            (root / "runtime/build-runtime.sh").write_text(
                'printf "runtime %s %s\\n" "$*" "$RUNTIME_INPUT_STORE_URL" >> calls\n'
                f"exit {runtime_status}\n")
            (root / "tooling/build-apk.sh").write_text(
                'printf "apk %s\\n" "$*" >> calls\n' + f"exit {apk_status}\n")
            source = Path(__file__).with_name("build.sh").read_text()
            source = source.replace(
                "cd /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go",
                f'cd "{root}"')
            script = root / "build.sh"
            script.write_text(source)
            result = subprocess.run(["bash", str(script)], cwd="/",
                                    env=dict(os.environ, RUNTIME_INPUT_STORE_URL=store),
                                    capture_output=True, text=True, timeout=10)
            calls = root / "calls"
            return result.returncode, calls.read_text().splitlines() if calls.exists() else []

    def test_runtime_precedes_apk(self):
        status, calls = self.exercise()
        self.assertEqual(status, 0)
        self.assertEqual(calls, ["runtime arm64-v8a ", "apk --no-companion"])

    def test_runtime_failure_stops_packaging(self):
        status, calls = self.exercise(runtime_status=23)
        self.assertEqual(status, 23)
        self.assertEqual(len(calls), 1)

    def test_apk_failure_is_preserved(self):
        self.assertEqual(self.exercise(apk_status=24)[0], 24)

    def test_exported_store_is_preserved(self):
        status, calls = self.exercise(store="https://store.invalid/runtime")
        self.assertEqual(status, 0)
        self.assertEqual(calls[0], "runtime arm64-v8a https://store.invalid/runtime")

    def test_local_config_store_is_exported(self):
        status, calls = self.exercise(config='RUNTIME_INPUT_STORE_URL="file:///tmp/input store"\n')
        self.assertEqual(status, 0)
        self.assertEqual(calls[0], "runtime arm64-v8a file:///tmp/input store")


if __name__ == "__main__":
    unittest.main()
