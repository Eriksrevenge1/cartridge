"""Cartridge's amiibo collection (dm/launcher/Amiibo.swift): the dump check and file names of AmiiboDump.swift, compiled with amiibo_check.swift and run on macOS."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('swiftc'), 'needs swiftc on macOS')
class Amiibo(unittest.TestCase):
    def test_dump_checks_and_names(self):
        with tempfile.TemporaryDirectory() as t:
            exe = Path(t) / 'amiibo_check'
            subprocess.run(['swiftc', '-O', '-o', str(exe), str(HERE.parent / 'AmiiboDump.swift'), str(HERE / 'amiibo_check.swift')], check=True, capture_output=True)
            r = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn('0 failed', r.stdout)


if __name__ == '__main__':
    unittest.main()
