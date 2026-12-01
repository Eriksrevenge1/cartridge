"""Cartridge's DLC folder for a .nup (dm/launcher/AocFolder.swift, --aoc-dir): the folder check, compiled with aoc_check.swift and run on macOS."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('swiftc'), 'needs swiftc on macOS')
class AocFolder(unittest.TestCase):
    def test_folder_checks(self):
        with tempfile.TemporaryDirectory() as t:
            exe = Path(t) / 'aoc_check'
            subprocess.run(['swiftc', '-O', '-o', str(exe), str(HERE.parent / 'AocFolder.swift'), str(HERE / 'aoc_check.swift')], check=True, capture_output=True)
            r = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn('0 failed', r.stdout)


if __name__ == '__main__':
    unittest.main()
