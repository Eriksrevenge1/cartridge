#!/usr/bin/env bash
# The checks follow-upstream.yml runs on a merge of upstream nxnative into Cartridge's fork, before it is pushed and published (and that Claude, fixing a merge,
# runs until they pass): the tool, settings, docs and chain tests, the Markdown merge driver, Cartridge's Swift, the host's build, and the CPU-only display-link and pacing tests
# (GitHub's Macs have no Metal 4: the GPU tests stay local). GAME: any profile (the tests are about code); 010015100B514000 by default
set -euo pipefail
cd "$(dirname "$0")/.."
GAME=${GAME:-010015100B514000}
for t in test_docs test_settings test_launcher_settings test_nsp_chain test_md_merge; do echo "== $t"; python3 dm/tools/tests/$t.py; done
echo "== test_sources"; python3 dm/launcher/tests/test_sources.py   # Cartridge's readers of other launchers' games
echo "== test_amiibo"; python3 dm/launcher/tests/test_amiibo.py   # Cartridge's amiibo collection: the dump check and file names
echo "== test_aoc"; python3 dm/launcher/tests/test_aoc.py   # a .nup game's DLC folder (--aoc-dir): which folders the build takes
echo "== test_events"; python3 dm/launcher/tests/test_events.py   # session events: play time from the game's start, how it ended
echo "== test_frontend_gaps"; python3 dm/launcher/tests/test_frontend_gaps.py   # the check for upstream features Cartridge does not show
echo "== test_engine_fixes"; python3 dm/launcher/tests/test_engine_fixes.py   # which games each change names: the rebuild badge
echo "== Cartridge compiles"; python3 scripts/build_launcher.py --check   # the release builds it: a merge that breaks it is fixed here, before the push
echo "== host build"; make -C dm/host GAME="$GAME" -j3 > /dev/null
tests="t_link_ticks t_link_latch t_link_drain t_present_rescue t_pace t_fstep"   # the display link and pacing, where Cartridge's host changes are
make -C dm/gfx/tests GAME="$GAME" -j3 $tests > /dev/null
for t in $tests; do echo "== $t"; (cd dm/gfx/tests && ./$t | tail -1); done
echo "follow-upstream tests: all passed"
