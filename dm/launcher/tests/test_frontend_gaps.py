"""dm/launcher/frontend_gaps.py: how an upstream "Front-ends: new:" line is sorted (gap, shown, handled, skipped, game, ios), and that the decisions file parses."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import frontend_gaps as fg  # noqa: E402

SETTINGS = {'DM_SW2', 'DM_HDR'}
CODE = 'setenv("DM_SAVE_SYNC_CHOICE", v); dm_joy_attach(p); args += ["--fallback-icon"]'


def kind(note, known=None, sha='00000000'):
    return fg.classify(note, SETTINGS, CODE, known or {}, sha)[0]


class FrontendGaps(unittest.TestCase):
    def test_settings_row_is_shown(self):
        self.assertEqual(kind('DM_SW2=1 (settings row, off by default) turns on Switch 2 controllers on the Mac'), 'shown')

    def test_name_in_code_is_shown(self):
        self.assertEqual(kind('DM_SAVE_SYNC_CHOICE (ask, offline): a front end sets it'), 'shown')
        self.assertEqual(kind('dm_joy_attach (dm_input.h) lets a front end report Joy-Cons'), 'shown')
        self.assertEqual(kind('--fallback-icon IMAGE gives an app an icon'), 'shown')

    def test_whole_names_only(self):   # DM_HDR shown does not make DM_HDR_PEAK shown
        self.assertEqual(kind('DM_HDR_PEAK sets the peak on the Mac'), 'gap')

    def test_unreached_name_is_a_gap(self):
        self.assertEqual(kind('an amiibo dump can be loaded via DM_AMIIBO=<file> or dm_amiibo_scan'), 'gap')
        self.assertEqual(kind('DM_HDR and DM_EVENTS on macOS'), 'gap')   # one of two names unreached

    def test_no_names_is_a_gap_to_read(self):
        k, why = fg.classify('a NUP with no base game is accepted', SETTINGS, CODE, {}, 'abcdef12')
        self.assertEqual((k, why), ('gap', 'names no switch or call: read the line'))

    def test_games_and_ios(self):
        self.assertEqual(kind('Mortal Kombat 11 (0100F2200C984000), update 1.0.26'), 'game')
        self.assertEqual(kind('DM_GAME_MENU_TEXT localizes the iOS in-game gear menu'), 'ios')
        self.assertEqual(kind('DM_EVENTS appends session events on macOS and iOS'), 'gap')   # names the Mac too

    def test_known_by_commit_or_name(self):
        known = {'cac1293b': ('skipped', 'no code mods'), 'DM_EVENTS': ('handled', 'Cartridge reads them')}
        self.assertEqual(kind('code plugins in DM_ROMFS_OVERLAY', known, 'cac1293b'), 'skipped')
        self.assertEqual(kind('DM_EVENTS appends session events on macOS', known), 'handled')

    def test_decisions_file_parses(self):
        known = fg.load_known()
        self.assertTrue(known)
        for key, (status, why) in known.items():
            self.assertIn(status, ('handled', 'skipped'), key)
            self.assertTrue(why, f'{key} has no reason')


if __name__ == '__main__':
    unittest.main()
