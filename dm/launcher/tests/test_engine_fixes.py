# engine_fixes.py: which games a change names, for Health.swift's rebuild badge
import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import engine_fixes as ef

TABLE = '\n'.join([
    '| [The Legend of Zelda: Ocarina of Time](0400486024DEC000/README.md) | x |',
    '| [The Legend of Zelda: Tears of the Kingdom](0100F2C0115B6000/README.md) | x |',
    '| [Xenoblade Chronicles X: Definitive Edition – Nintendo Switch 2 Edition](0400453019AA8001/README.md) | x |',
    '| [Xenoblade Chronicles: Definitive Edition – Nintendo Switch 2 Edition](0400FF500E34A001/README.md) | x |',
])


class Named(unittest.TestCase):
    def setUp(self): self.g = ef.names(TABLE)

    def test_subtitle_names_one_game(self):
        self.assertEqual(ef.named('nvn/fstep: 40 fps (Ocarina of Time)', '', self.g), {'0400486024DEC000'})

    def test_shared_series_names_none(self):   # The Legend of Zelda is two games' series: it names neither
        self.assertEqual(ef.named('host: fix for The Legend of Zelda', '', self.g), set())

    def test_longest_name_wins(self):   # Xenoblade Chronicles X is not Xenoblade Chronicles
        self.assertEqual(ef.named('gfx: foliage flicker in Xenoblade Chronicles X', '', self.g), {'0400453019AA8001'})

    def test_body_prose_does_not_count(self):   # a game named as a measurement in the body is not a fix for it
        self.assertEqual(ef.named('packing: faster builds', 'Measured on Ocarina of Time: 11 min.', self.g), set())

    def test_players_line_and_title_id_count(self):
        self.assertEqual(ef.named('nvn: order writes', 'Body.\n\nPlayers: rebuild Ocarina of Time.', self.g), {'0400486024DEC000'})
        self.assertEqual(ef.named('nvn: order writes', 'Found on 0400453019aa8001.', self.g), {'0400453019AA8001'})

    def test_build_check_target_does_not_count(self):   # make -C dm/host GAME=<id>: the game a change was compiled for, not one it fixes
        self.assertEqual(ef.named('nvn/ndve: a third network', 'Checked: make -C dm/host GAME=0400486024DEC000.', self.g), set())

    def test_every_game(self):
        self.assertEqual(ef.named('chain: x', 'Players: rebuild every NVN game (the chain version changes).', self.g), {'*'})
        self.assertEqual(ef.named('chain: x', 'Body.\n\nGames: every', self.g), {'*'})
        self.assertEqual(ef.named('nvn: x', 'Body.\n\nGames: 0400486024DEC000, 0400453019AA8001', self.g), {'0400486024DEC000', '0400453019AA8001'})


class Skips(unittest.TestCase):
    def test_reads_commit_and_ids(self):
        import tempfile
        with tempfile.NamedTemporaryFile('w', suffix='.tsv', delete=False) as f:
            f.write('# comment\nbbe772bcb\t0400486024dec000, 0400453019AA8001\twhy\n')
        self.assertEqual(ef.skips(Path(f.name)), {'bbe772bcb': {'0400486024DEC000', '0400453019AA8001'}})

    def test_every_game_but_a_skipped_one(self):   # the real table: the hydrate default asks every game but Ocarina (built with it on)
        rows = [l.split('\t') for l in ef.table(limit=400).splitlines()]
        row = next(r for r in rows if r[0].startswith('bbe772bcb'))
        self.assertEqual(row[1], '*,-0400486024DEC000')

    def test_a_patch_found_another_way_is_no_fix(self):
        for t in ('game/legends-za: convert 60 fps mode patch to structural locator', 'game/time-stranger: convert rate patches to structural locators'): self.assertTrue(ef.REWRITE.search(t))
        self.assertFalse(ef.REWRITE.search('game/legends-za: fix the 60 fps mode patch'))


if __name__ == '__main__':
    unittest.main()
