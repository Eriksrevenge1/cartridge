"""Execute the Switch 2 Edition's native-wide guest hooks without retail game files (as test_totk_screen_wide.py does for the Switch 1 version)."""
from importlib import import_module
from importlib.util import find_spec
from pathlib import Path
from runpy import run_path
import struct
import sys
from types import SimpleNamespace
import unittest

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))
patches = run_path(str(TOOLS.parent / 'games/0400F2C0115B6001/patches.py'))


@unittest.skipUnless(find_spec('unicorn'), 'optional ARM64 execution dependency: unicorn')
class ScreenWideSwitch2(unittest.TestCase):
    state, obj, stack, area = 0x4000000, 0x4001000, 0x4003000, 0x4004000
    dynamic_name, graphics_name = 0x4005000, 0x4005020

    @classmethod
    def setUpClass(cls):
        cls.uc = import_module('unicorn')
        cls.arm = import_module('unicorn.arm64_const')

    def setUp(self):
        self.u = self.uc.Uc(self.uc.UC_ARCH_ARM64, self.uc.UC_MODE_ARM)
        self.u.mem_map(self.state, 0x6000)
        self.u.mem_map(0x8000000, 0x10000)   # the display (x19, x11) and scratch objects
        self.u.mem_write(self.dynamic_name, b'DynamicTextureAllocatorMem\0')
        self.u.mem_write(self.graphics_name, b'Graphics\0')
        self.ends, self.caps = {}, set()
        pos = self.area

        def emit(word):
            nonlocal pos
            self.write(pos, 'I', word)
            pos += 4

        def site(at, original):
            data = bytes.fromhex(original)
            page = at & ~0xfff
            try:
                self.u.mem_map(page, 0x1000)
            except self.uc.UcError:
                pass
            self.u.mem_write(at, data)
            self.ends[at] = at + len(data)

        def put(at, words, _why):
            self.write(at, f'{len(words)}I', *words)

        addresses = {0xd5aae4: self.dynamic_name, 0x2c20c68: self.graphics_name}
        patches['screen_wide'](SimpleNamespace(state=self.state, here=lambda: pos, emit=emit, put=put, site=site,
                                               address=addresses.__getitem__, capabilities=self.caps))
        self.reg('SP', self.stack)

    def write(self, at, fmt, *v):
        self.u.mem_write(at, struct.pack('<' + fmt, *v))

    def read(self, at, fmt):
        return struct.unpack('<' + fmt, self.u.mem_read(at, struct.calcsize(fmt)))

    def reg(self, name, val=None):
        reg = getattr(self.arm, 'UC_ARM64_REG_' + name)
        if val is None:
            return self.u.reg_read(reg)
        self.u.reg_write(reg, val)

    def put_float(self, name, value):
        self.reg(name, struct.unpack('<I', struct.pack('<f', value))[0])

    def get_float(self, name):
        return struct.unpack('<f', struct.pack('<I', self.reg(name) & 0xffffffff))[0]

    def wide(self, on, w64=False):   # as loader.c writes 21:9 and 64:27
        if w64:
            self.write(self.state + 0xa0, '3I3f', 2560, 3414, 1706, 1280 * 4 / 3, 2560, 4 / 3)
            self.write(self.state + 0x58, 'f', 64 / 27)
        else:
            self.write(self.state + 0xa0, '3I3f', 2520 if on else 0, 3360, 1680, 1680, 2520, 21 / 16)
            self.write(self.state + 0x58, 'f', 21 / 9)

    def run_hook(self, at):
        end = self.ends[at]
        self.reg('X16', 0xabcd)
        self.reg('X17', 0x1234)
        self.u.emu_start(at, end, count=160)
        self.assertEqual(self.reg('PC'), end)
        self.assertEqual((self.reg('X16'), self.reg('X17')), (0xabcd, 0x1234), 'x16/x17 kept')

    def test_capabilities(self):
        self.assertEqual(self.caps, {'SCREEN_ASPECT_WIDE', 'SCREEN_ASPECT_WIDE_ONLY', 'SCREEN_ASPECT_WIDE64'})

    def test_swapchain_width(self):
        for on, w64, width in ((False, False, 3840), (True, False, 5040), (True, True, 5120)):
            self.wide(on, w64)
            self.run_hook(0xc0b22c)
            self.assertEqual(self.reg('X8'), width)

    def test_canvas_width_follows_height(self):
        x19 = 0x8000000
        for on, w64, h, w in ((False, False, 2160, 3840), (True, False, 2160, 5040), (True, False, 1440, 3360), (True, False, 1080, 2520), (True, False, 720, 1680),
                              (True, True, 2160, 5120), (True, True, 1080, 2560), (True, True, 1440, 3412), (True, True, 720, 1706)):
            self.wide(on, w64)
            self.write(x19 + 0x10, 'Q', 0)
            self.reg('X19', x19)
            self.reg('X3', h << 32 | 3840)
            self.run_hook(0x60f344)
            self.assertEqual(self.reg('X4'), h)
            self.assertEqual(self.read(x19 + 0x508, 'II'), (w, h))
            self.assertEqual(self.read(x19 + 0x10, 'II'), (w, h) if on else (0, 0))

    def test_scene_height_factor(self):
        x11 = 0x8001000
        for on, w64, factor in ((False, False, 1.5), (True, False, 1.5 / (21 / 16)), (True, True, 1.5 * 3 / 4)):
            self.wide(on, w64)
            self.reg('X11', x11)
            self.put_float('S0', 1.5)
            self.put_float('S17', 7.0)
            self.run_hook(0x6b6ed4)
            self.assertAlmostEqual(self.read(x11 + 0x3c34, 'f')[0], factor, places=5)
            self.assertEqual(self.get_float('S0'), 1.5)
            self.assertEqual(self.get_float('S17'), 7.0)

    def test_perspective_only_changes_16_9(self):
        x19 = 0x8002000
        for at, aspect_in in ((0x6e0748, None), (0x2085338, None)):
            for on, w64, value, expected in ((False, False, 16 / 9, 16 / 9), (True, False, 16 / 9, 21 / 9), (True, False, 4 / 3, 4 / 3), (True, True, 16 / 9, 64 / 27)):
                self.wide(on, w64)
                if at == 0x6e0748:
                    self.reg('X19', x19)
                    self.write(x19 + 0x140, 'f', value)
                else:
                    self.put_float('S0', value * 2)
                    self.put_float('S1', 2.0)
                self.run_hook(at)
                self.assertAlmostEqual(self.get_float('S0'), expected, places=5)

    def test_heap_growth(self):
        x20, x19 = 0x8003000, 0x8003100
        for name, on, grow in ((self.dynamic_name, True, 128 << 12), (self.graphics_name, True, 128 << 12),
                               (self.dynamic_name, False, 0), (self.graphics_name + 0x100, True, 0)):
            self.wide(on)
            if name == self.graphics_name + 0x100:
                self.u.mem_write(name, b'GraphicsX\0')
            self.write(x20, 'Q', name)
            self.reg('X20', x20)
            self.reg('X8', 1000)
            self.run_hook(0x99c8d8)
            self.assertEqual(self.reg('X8'), (1000 + grow) << 10)


if __name__ == '__main__':
    unittest.main()
