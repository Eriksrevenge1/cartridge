"""Cartridge's session events (dm/launcher/SessionEventLog.swift, Library.play): reading the log and the exit messages, compiled with events_check.swift and run on macOS."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('swiftc'), 'needs swiftc on macOS')
class Events(unittest.TestCase):
    def test_read_and_messages(self):
        with tempfile.TemporaryDirectory() as t:
            exe = Path(t) / 'events_check'
            subprocess.run(['swiftc', '-O', '-o', str(exe), str(HERE.parent / 'SessionEventLog.swift'), str(HERE / 'events_check.swift')], check=True, capture_output=True)
            r = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn('0 failed', r.stdout)


if __name__ == '__main__':
    unittest.main()
