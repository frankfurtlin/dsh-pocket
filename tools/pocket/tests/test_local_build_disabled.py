#!/usr/bin/env python3
"""本地 Android 构建禁用（2026-12-17）的回归测试。

- 两个 build-apk.sh 入口必须拒绝执行并提示 CNB。
- publish_local.sh 已删除。
- release.py 只接受 CNB 构建并签名的 dist/app-arm64-release.apk，拒绝 app/build 本地包。
"""

import os
import pathlib
import subprocess
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(HERE.parent))
import release  # noqa: E402


class LocalBuildDisabledTest(unittest.TestCase):
    def test_build_apk_scripts_refuse(self):
        for script in (ROOT / "tools" / "build-apk.sh", ROOT / "tooling" / "build-apk.sh"):
            for args in ((), ("--release",), ("--debug", "--dry-run"), ("--pub-get-only",)):
                result = subprocess.run(["bash", str(script), *args], capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0, (script, args))
                self.assertIn("本地 Android 构建已禁用", result.stderr)
                self.assertIn("CNB", result.stderr)
                self.assertNotIn("flutter build", result.stdout)

    def test_publish_local_removed(self):
        self.assertFalse((ROOT / "tools" / "pocket" / "publish_local.sh").exists())

    def test_release_default_apk_is_cnb_dist(self):
        expected = ROOT / "dist" / "app-arm64-release.apk"
        self.assertEqual(os.path.realpath(release.DEFAULT_APK), os.path.realpath(expected))

    def test_release_refuses_local_build_apk(self):
        local = os.path.join(
            release.APP, "build", "app", "outputs", "flutter-apk", "app-arm64-release.apk"
        )
        with self.assertRaises(release.Fail) as caught:
            release.resolve_apk(local)
        self.assertIn("本地构建已禁用", str(caught.exception))

    def test_release_missing_apk_points_to_cnb(self):
        with self.assertRaises(release.Fail) as caught:
            release.resolve_apk("/nonexistent/dsh-pocket-missing.apk")
        self.assertIn("cnb_release.py", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
