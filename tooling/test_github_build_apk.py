"""The GitHub APK build loop must retry dependency-network failures.

Run with: python3 -m unittest discover -s tooling -p 'test_github_build_apk.py'
"""

import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPT = ROOT / ".github" / "scripts" / "build-apk.sh"

FLUTTER = """#!/usr/bin/env bash
state="${FAKE_FLUTTER_STATE:?}"
n=$(cat "$state")
n=$((n + 1))
echo "$n" > "$state"
if [ "$n" -le "${FAKE_FAIL_TIMES:-0}" ]; then
  echo "${FAKE_FAIL_MESSAGE:-Could not GET dependency}" >&2
  exit 1
fi
mkdir -p build/app/outputs/flutter-apk
: > build/app/outputs/flutter-apk/app-release.apk
exit 0
"""


class BuildApkScriptTest(unittest.TestCase):
    def run_script(self, failures: int, message: str = "Could not GET dependency"):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "app").mkdir()
            bin_dir = root / "bin"
            bin_dir.mkdir()
            flutter = bin_dir / "flutter"
            flutter.write_text(FLUTTER, encoding="utf-8")
            sleep = bin_dir / "sleep"
            sleep.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "${FAKE_SLEEP_LOG:?}"\n', encoding="utf-8")
            flutter.chmod(0o755)
            sleep.chmod(0o755)
            state = root / "flutters"
            state.write_text("0", encoding="utf-8")
            sleeps = root / "sleeps"
            env = {
                **os.environ,
                "GITHUB_WORKSPACE": str(root),
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "FAKE_FLUTTER_STATE": str(state),
                "FAKE_SLEEP_LOG": str(sleeps),
                "FAKE_FAIL_TIMES": str(failures),
                "FAKE_FAIL_MESSAGE": message,
            }
            result = subprocess.run(
                ["bash", str(SCRIPT), "--release"],
                env=env,
                capture_output=True,
                text=True,
                timeout=20,
            )
            return result, int(state.read_text(encoding="utf-8")), sleeps.read_text(encoding="utf-8").split() if sleeps.exists() else []

    def test_dependency_network_failure_retries_three_times(self):
        result, calls, sleeps = self.run_script(2)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, 3)
        self.assertEqual(sleeps, ["30", "60"])

    def test_compile_failure_is_not_retried(self):
        result, calls, sleeps = self.run_script(1, "Gradle task assembleRelease failed")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, 1)
        self.assertEqual(sleeps, [])


if __name__ == "__main__":
    unittest.main()
