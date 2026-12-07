"""compare_apps (scripts/build_ipa_from_nsp.py --check-against): what differs between two packs of a game's Mac app, by area"""
import importlib.util
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[3] / 'scripts/build_ipa_from_nsp.py'
spec = importlib.util.spec_from_file_location('build_ipa_from_nsp', SCRIPT)
nsp = importlib.util.module_from_spec(spec); spec.loader.exec_module(nsp)


def macho(uuid):   # a 64-bit Mach-O header with one LC_UUID and some code after it
    lc = (0x1b).to_bytes(4, 'little') + (24).to_bytes(4, 'little') + uuid
    return (0xfeedfacf).to_bytes(4, 'little') + bytes(12) + (1).to_bytes(4, 'little') + len(lc).to_bytes(4, 'little') + bytes(8) + lc + b'code'


class CompareApps(unittest.TestCase):
    def setUp(self):
        self.d = Path(tempfile.mkdtemp()); self.addCleanup(shutil.rmtree, self.d)
        a = self.d / 'old.app/Contents'
        for rel, data in {'MacOS/dmhost': macho(b'A' * 16), 'MacOS/nxnative': macho(b'B' * 16), 'Resources/dm/launcher.json': b'{}',
                          'Resources/dm/main.patched.bin': b'mod', 'PlugIns/ShaderLibraries.bundle/Contents/Resources/msl/b-1.img': b'shaders',
                          'PlugIns/PipelineArchive.bundle/Contents/Resources/pso/a.mtl4a': b'pipes', 'PlugIns/GameData.bundle/Contents/Resources/romfs.img': b'game' * 1000,
                          '_CodeSignature/CodeResources': b'sig1'}.items():
            (a / rel).parent.mkdir(parents=True, exist_ok=True); (a / rel).write_bytes(data)
        with open(a / 'Info.plist', 'wb') as f: plistlib.dump({'CFBundleName': 'G', 'DMCommit': 'aaa', 'DMChain': '111'}, f)
        self.old = self.d / 'old.app'
        self.new = self.d / 'new.app'
        subprocess.run(['cp', '-c', '-R', self.old, self.new], check=True)

    def put(self, rel, data): (self.new / 'Contents' / rel).write_bytes(data)

    def test_a_clone_is_the_same(self):
        self.assertEqual(nsp.compare_apps(self.new, self.old), [])

    def test_the_engine_naming_keys_and_signatures_do_not_count(self):
        with open(self.new / 'Contents/Info.plist', 'wb') as f: plistlib.dump({'CFBundleName': 'G', 'DMCommit': 'bbb', 'DMChain': '222'}, f)
        self.put('_CodeSignature/CodeResources', b'sig2')
        self.put('MacOS/nxnative', macho(b'B' * 16) + b'another signature')   # the same UUID: the same code
        self.assertEqual(nsp.compare_apps(self.new, self.old), [])

    def test_each_area_by_what_differs(self):
        self.put('MacOS/dmhost', macho(b'C' * 16))
        self.put('PlugIns/ShaderLibraries.bundle/Contents/Resources/msl/b-1.img', b'shaderz')
        self.put('PlugIns/GameData.bundle/Contents/Resources/romfs.img', b'game' * 1000)   # rewritten with the same bytes
        self.assertEqual(nsp.compare_apps(self.new, self.old), ['engine', 'shaders'])

    def test_a_file_one_has_and_the_other_not(self):
        (self.new / 'Contents/PlugIns/PipelineArchive.bundle/Contents/Resources/pso/a.mtl4a').unlink()
        self.put('Resources/dm/launcher.json', b'{"a": 1}')
        self.assertEqual(nsp.compare_apps(self.new, self.old), ['pipelines', 'settings'])

    def test_the_shader_library_compared_without_its_chain(self):
        lib = self.new / 'Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl'
        (self.old / 'Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl/b-1.img').unlink()
        body = lambda c: b''.join(b'{"chain": "%s"}' % c + bytes([65 + i % 26]) * 3000 for i in range(4000))   # entries across the 4 MB windows
        (self.old / 'Contents/PlugIns/ShaderLibraries.bundle/Contents/Resources/msl/b-111111111111.img').write_bytes(body(b'111111111111'))
        (lib / 'b-1.img').unlink(); (lib / 'b-222222222222.img').write_bytes(body(b'222222222222'))
        self.assertEqual(nsp.compare_apps(self.new, self.old), [])
        (lib / 'b-222222222222.img').write_bytes(body(b'222222222222')[:-1] + b'x')
        self.assertEqual(nsp.compare_apps(self.new, self.old), ['shaders'])

    def test_clones_share_their_blocks(self):
        f = self.old / 'Contents/PlugIns/GameData.bundle/Contents/Resources/romfs.img'
        g = self.new / 'Contents/PlugIns/GameData.bundle/Contents/Resources/romfs.img'
        self.assertEqual(nsp.same_blocks(f, g, f.stat().st_size), nsp.same_blocks(f, f, f.stat().st_size))


if __name__ == '__main__':
    unittest.main()
