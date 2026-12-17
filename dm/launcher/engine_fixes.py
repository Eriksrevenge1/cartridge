#!/usr/bin/env python3
"""ENGINE_FIXES, the engine's list of which games each change names (scripts/build_launcher.py packs it beside ENGINE_COMMIT; Health.swift reads it).

An app carries its own engine, so it keeps working after any Cartridge update; a rebuild is worth asking for when a change since the app's build is meant for
this game. The branch's first-parent history, newest first (an app's DMCommit is one of them): for each commit, one line per change it brings in that names games
(a merge brings in every commit of the merged side), or one line with the last two fields empty when none does:
    <commit, 12 digits> TAB <the change's title IDs, comma separated; * for every game> TAB <the change's title> A change names a game when its title does (the games table's
name, or a name only that game has: its subtitle, its series without the edition), a "Players:" or "Games:" line does, or its message holds the title ID; a
"Players:" line about every game ("rebuild every game", "all games") names them all. Only changes to what a game's build takes in (the engine paths) count.
Matching the body's prose was measured too noisy (a game named as a measurement): over 387 engine commits, Ocarina 14 by the first paragraph against 4 this way.

    python3 dm/launcher/engine_fixes.py [--limit N]     print the table for HEAD (tests: dm/launcher/tests/test_engine_fixes.py)
"""
import argparse, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATHS = ['dm/host', 'dm/gfx', 'dm/mac', 'dm/tools', 'dm/third_party', 'dm/games', 'scripts/build_ipa_from_nsp.py']
TID = re.compile(r'\b0[14]00[0-9A-Fa-f]{12}\b')
EVERY = re.compile(r'^Players:.*\b(every|all|each)\b[^.\n]*\bgames?\b|^Games:\s*(every|all)\b', re.I | re.M)
LINE = re.compile(r'^(Players|Games):.*$', re.I | re.M)
BUILT = re.compile(r'\bGAME=0[14]00[0-9A-Fa-f]{12}\b')   # a build check's target (make -C dm/host GAME=<id>): the game it was compiled for, not one it fixes
EDITION = re.compile(r'\s*(,.*|\s[–-]\s.*Edition.*|\s\(.*\))$')


def git(*a, root=ROOT):
    return subprocess.run(['git', '-C', str(root), *a], capture_output=True, text=True, check=True).stdout


def names(table):
    """lower-cased name -> title IDs: each game's name in the games table, and the shorter names only one game has"""
    out, alias = {}, {}
    for name, tid in re.findall(r'^\| \[([^\]]+)\]\(([0-9A-Fa-f]{16})/README\.md\)', table, re.M):
        tid = tid.upper(); out.setdefault(name.lower(), set()).add(tid)
        core = EDITION.sub('', name).strip()   # without an edition or a release's suffix
        for n in {core, *(core.split(': ', 1) if ': ' in core else [])}:   # and its subtitle (Ocarina of Time), its series (Xenoblade Chronicles X)
            if len(n) >= 8: alias.setdefault(n.lower(), {}).setdefault(core.lower(), set()).add(tid)
    for n, cores in alias.items():
        if len(cores) == 1: out.setdefault(n, set()).update(*cores.values())
    return out


def matcher(games):
    """One pattern for every name, the longest first, so that a longer name wins where two overlap (Xenoblade Chronicles X is not Xenoblade Chronicles)"""
    return re.compile(r'(?<![a-z0-9])(' + '|'.join(re.escape(n) for n in sorted(games, key=len, reverse=True)) + r')(?![a-z0-9])')


def named(subject, body, games, pattern=None):
    """The title IDs a change names (see the top), {'*'} for every game"""
    if EVERY.search(body): return {'*'}
    text = (subject + '\n' + '\n'.join(m[0] for m in LINE.finditer(body))).lower()
    ids = set()
    for m in (pattern or matcher(games)).finditer(text): ids |= games[m[1]]
    return ids | {t.upper() for t in TID.findall(BUILT.sub('', subject + '\n' + body))}


def reaches(files):
    """whether a change touches what a game runs: not only notes (.md), tests, the harness's route files, or a recorded-shader list (pso_manifest.tsv.gz, which
    only prepares shaders ahead; a newer one is no fix)"""
    return any(f and '/tests/' not in f and not f.endswith(('.md', '/smoke.tsv', '/bench.tsv', '/validated.tsv', '/pso_manifest.tsv.gz')) for f in files)


SKIP = ROOT / 'dm/launcher/engine_fixes_skip.tsv'


def skips(path=SKIP):
    """commit prefix -> the title IDs a change asks no rebuild of after all (engine_fixes_skip.tsv: commit TAB title IDs TAB why; a game whose build already has it)"""
    out = {}
    for line in (path.read_text().splitlines() if path.exists() else []):
        f = line.split('\t')
        if len(f) >= 2 and not line.startswith('#'): out[f[0].strip().lower()] = {t.strip().upper() for t in f[1].split(',') if t.strip()}
    return out


REWRITE = re.compile(r'\bto (?:a )?structural locators?\b', re.I)   # a patch found another way, the patched code the same: no fix
BULK = 8   # a change naming more games than this is bookkeeping (a regenerated table, a sweep over every profile), not a fix for each


def table(limit=1500, root=ROOT):
    games = names(git('show', 'HEAD:dm/games/README.md', root=root))
    rows = [l.split() for l in git('rev-list', '--first-parent', '--parents', f'--max-count={limit}', 'HEAD', root=root).splitlines()]
    if not rows: return ''
    fp, parents_of = [r[0] for r in rows], {r[0]: r[1:] for r in rows}
    oldest = parents_of[fp[-1]]
    rng = [f'{oldest[0]}..HEAD'] if oldest else ['HEAD']
    pattern = matcher(games)
    per = {}   # commit -> (title IDs, subject), the changes to the engine paths that name games
    for c in git('log', '--no-merges', '--format=%H%x01%s%x01%B%x02', *rng, '--', *PATHS, root=root).split('\x02'):
        if '\x01' not in c: continue
        h, subject, body = c.strip('\n').split('\x01', 2)
        if REWRITE.search(subject) and not LINE.search(body): continue   # a Players: or Games: line still counts
        n = named(subject, body, games, pattern)
        if n and ('*' in n or len(n) <= BULK) and reaches(git('show', '--name-only', '--format=', h, '--', *PATHS, root=root).split('\n')): per[h] = (n, subject)
    lines, skip = [], skips(root / 'dm/launcher/engine_fixes_skip.tsv')
    for p in fp:
        parents = parents_of[p]
        members = git('rev-list', f'{parents[0]}..{p}', root=root).split() if len(parents) > 1 else [p]   # a merge: what it brings in
        rows = []
        for m in members:
            if m not in per: continue
            ids, title = per[m]
            out = {t for k, v in skip.items() if m.startswith(k) for t in v}   # games its change already reached (their build has it another way)
            if '*' in ids: ids = {'*'} | {'-' + t for t in out}   # every game but those: Health.swift reads -<id>
            else: ids = ids - out
            if ids: rows.append((ids, title))
        for ids, title in rows or [(set(), '')]:
            lines.append(f'{p[:12]}\t{"*" + "".join("," + t for t in sorted(ids - {"*"})) if "*" in ids else ",".join(sorted(ids))}\t{title.replace(chr(9), " ")}')
    return '\n'.join(lines) + '\n'


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--limit', type=int, default=1500)
    sys.stdout.write(table(ap.parse_args().limit))
