"""Static checks for the architecture-parameterized macOS build scripts.

    python3 -m unittest discover -s tooling -p 'test_*.py'

The build scripts cannot be run in a unit test (Xcode, Flutter and minutes of
compile time), so these pin the contract: one target architecture per build,
never derived from the host, and the manifest names the abi it was built for.
"""

import pathlib
import re
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUILD = ROOT / "tooling" / "build-macos.sh"
RUNTIME = ROOT / "runtime" / "build-runtime-macos.sh"


class BuildMacOSArchTest(unittest.TestCase):
    def test_scripts_parse(self):
        for script in (BUILD, RUNTIME):
            result = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, f"{script.name}: {result.stderr}")

    def test_build_accepts_an_explicit_arch(self):
        text = BUILD.read_text(encoding="utf-8")
        self.assertRegex(text, r"--arch\)")
        self.assertRegex(text, r"--arch=\*\)")
        self.assertIn('ditto --arch "$ditto_arch"', text)
        self.assertIn("dsh-go-mac-$version-macos-$arch$suffix.dmg", text)
        # The runtime is built for the selected architecture, not the host's.
        self.assertIn('ARCH="$arch" bash "$ROOT/runtime/build-runtime-macos.sh"', text)

    def test_runtime_takes_arch_and_writes_it_into_the_manifest(self):
        text = RUNTIME.read_text(encoding="utf-8")
        self.assertIn('ARCH="${ARCH:-$(uname -m)}"', text)
        self.assertIn('PLATFORM="darwin-$ARCH"', text)
        self.assertIn('archive="runtime-$ARCH.tar.xz"', text)
        self.assertIn('"abi": abi', text)
        self.assertIn('"platform": platform', text)
        self.assertIn('assert manifest["abi"] == abi', text)
        # Cross builds must ask npm for the target platform's optional native deps.
        self.assertIn("--os=darwin --cpu=", text)
        # No remaining hard-coded arm64 prebuild directory in the prune step.
        self.assertNotIn('!= "darwin-arm64"', text)

    def test_runtime_manifest_check_matches_arch(self):
        text = BUILD.read_text(encoding="utf-8")
        self.assertRegex(text, r'\$manifest_abi" != "\$arch"')

    def test_bundle_versions_separate_user_name_from_numeric_short_version(self):
        text = BUILD.read_text(encoding="utf-8")
        # CFBundleShortVersionString must stay numeric (2.4.1); the user-facing
        # prerelease name goes to DSHUserVersion; the build number to CFBundleVersion.
        self.assertIn("bundle_name=\"${bundle_full%%+*}\"", text)
        self.assertIn("bundle_short=\"${bundle_name%%-*}\"", text)
        self.assertIn("bundle_number=\"${bundle_full##*+}\"", text)
        self.assertIn('Set :CFBundleShortVersionString $bundle_short', text)
        self.assertIn('Set :CFBundleVersion $bundle_number', text)
        self.assertIn('Add :DSHUserVersion string $bundle_name', text)
        # The plist is edited before signing, or the signature would be stale.
        self.assertLess(text.index("Add :DSHUserVersion"), text.index('codesign "${sign_args[@]}" --entitlements'))


if __name__ == "__main__":
    unittest.main()
