#!/usr/bin/env python3
"""Upstream features Cartridge does not show yet: reads the "Front-ends: new:" lines of upstream's commits (docs/frontends.md, Following main) and sorts each one.

    python3 dm/launcher/frontend_gaps.py <since>..<until>        # e.g. HEAD..upstream/main before a merge, or a release tag..HEAD
    python3 dm/launcher/frontend_gaps.py --since 2026-10-01      # every commit on upstream/main since a date

Each line is one of:
  game       a game added or updated: the library and the NSP script take it with no Cartridge change
  ios        inside the iPhone app: an IPA Cartridge builds has it, and the phone's own settings screen and in-game menu show it (Cartridge does not run games there)
  shown      every switch, option or call the line names is already reachable: a row of dm/games/settings.tsv (Cartridge shows each game's rows), Cartridge's
             code (dm/launcher), or the game window and controllers the host runs itself (dm/host/front_mac.m, pad_*, *_mac.h). Not dm/mac: that is the app's own
             settings window and launcher, which Cartridge starts with DM_LAUNCHER=0 (no window), so what only that window offers is a gap
  handled    listed in dm/launcher/frontend_gaps.tsv as handled: Cartridge does it in a way no name in the line shows (the reason says how)
  skipped    listed there as skipped: decided not to show, with the reason
  gap        none of the above: something a player cannot reach from Cartridge yet
Prints Markdown (the gaps first); --gaps-only prints only the gaps, and nothing when there are none (the follow-upstream workflow files them as an issue).
Exit status 0, 1 on an error (a bad range).
"""
import argparse, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
KNOWN = Path(__file__).with_name('frontend_gaps.tsv')

TOKEN = re.compile(r'(?<![\w-])(DM_[A-Z0-9_]+|--[a-z][a-z0-9-]+|(?:dm|front|mtl)_[a-z0-9_]+)\b(?!\.[hmc]\b)')   # a header's name (dm_input.h) is no call
GAME = re.compile(r'\((?:0[0-9A-Fa-f]{15})\)|is supported by the existing NSP build|has a tested Mac profile')
IOS = re.compile(r'\b(iOS|iPhone|iPad)\b')
MAC = re.compile(r'\b(Mac|macOS)\b')


def git(*args):
    r = subprocess.run(['git', *args], cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        sys.exit(f'git {" ".join(args)}: {r.stderr.strip()}')
    return r.stdout


def notes(rev_args):
    """(sha, subject, note) for each Front-ends: new: line in the commits rev_args lists, oldest first"""
    out = []
    for rec in git('log', '--reverse', '--format=%H%x1f%s%x1f%B%x1e', *rev_args).split('\x1e'):
        if '\x1f' not in rec: continue
        sha, subj, body = rec.strip('\n').split('\x1f', 2)
        for line in body.splitlines():
            if line.startswith('Front-ends: new:'):
                out.append((sha[:8], subj, line[len('Front-ends: new:'):].strip()))
    return out


def reachable_tokens(tree):
    """What a player can already reach: settings rows, and the names Cartridge's code and the host's own game window use (in the given tree)"""
    settings = {l.split('\t', 1)[0] for l in git('show', f'{tree}:dm/games/settings.tsv').splitlines() if l.startswith('DM_')}
    host_front = re.compile(r'dm/host/(front_mac\.m|controls\.h|pad_[^/]*|[^/]*_mac\.h)$')
    files = [f for f in git('ls-tree', '-r', '--name-only', tree, '--', 'dm/launcher', 'dm/host', 'scripts/build_launcher.py').splitlines()
             if f.endswith(('.swift', '.m', '.c', '.h', '.py')) and '/tests/' not in f and not f.endswith('frontend_gaps.py')
             and (not f.startswith('dm/host/') or host_front.search(f))]
    code = '\n'.join(git('show', f'{tree}:{f}') for f in files)
    return settings, code


WINDOW_INTERNAL = {'DM_LAUNCHER', 'DM_ENV_FILE_KEYS', 'DM_ENV_LAUNCH_KEYS', 'DM_SAVE', 'DM_SAVE_SYNC'}   # the window's own plumbing, not choices a player makes


def window_only(tree, settings, code, known):
    """What the app's own settings window (dm/mac/Launcher.swift) lets a player set that Cartridge does not: the DM_ variables it names, less the settings rows
    (Cartridge draws every row), the names Cartridge's code uses, the window's plumbing, and what frontend_gaps.tsv records. Upstream adds such choices with no
    Front-ends line (the user, the microphone, the LAN peers), so the commit lines alone miss them"""
    window = git('show', f'{tree}:dm/mac/Launcher.swift')
    names = sorted(set(re.findall(r'\bDM_[A-Z0-9_]+\b', window)) - settings - WINDOW_INTERNAL)
    return [n for n in names if not re.search(rf'\b{n}\b', code) and n not in known]


def load_known():
    """commit (8 hex digits) or a name the line uses -> (handled | skipped, reason)"""
    known = {}
    if KNOWN.is_file():
        for l in KNOWN.read_text(encoding='utf-8').splitlines():
            if l.strip() and not l.startswith('#'):
                key, status, why = (l.split('\t') + ['', ''])[:3]
                if status not in ('handled', 'skipped'): sys.exit(f'{KNOWN.name}: {key}: status {status!r} is not handled or skipped')
                known[key.strip()] = (status, why.strip())
    return known


def classify(note, settings, code, known, sha):
    for key in (sha, *TOKEN.findall(note)):
        if key in known: return known[key]
    if GAME.search(note): return 'game', ''
    if IOS.search(note) and not MAC.search(note): return 'ios', ''
    toks = sorted(set(TOKEN.findall(note)))
    if not toks: return 'gap', 'names no switch or call: read the line'
    missing = [t for t in toks if t not in settings and not re.search(r'(?<![A-Za-z0-9_])' + re.escape(t) + r'(?![A-Za-z0-9_])', code)]
    if not missing: return 'shown', ', '.join(toks)
    return 'gap', 'not reachable: ' + ', '.join(missing)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('range', nargs='?', help='a git range, e.g. HEAD..upstream/main')
    ap.add_argument('--since', help='every commit on --upstream since this date')
    ap.add_argument('--upstream', default='origin/main', help='upstream main for --since (default origin/main)')
    ap.add_argument('--tree', default='HEAD', help="the Cartridge tree whose settings and code count as shown (default HEAD)")
    ap.add_argument('--gaps-only', action='store_true')
    a = ap.parse_args(argv)
    if not a.range and not a.since: ap.error('give a range or --since')
    rev = [a.range] if a.range else [f'--since={a.since}', a.upstream]
    settings, code = reachable_tokens(a.tree)
    known = load_known()
    rows = [(sha, subj, note, *classify(note, settings, code, known, sha)) for sha, subj, note in notes(rev)]
    gaps = [r for r in rows if r[3] == 'gap']
    only = window_only(a.tree, settings, code, known)
    if a.gaps_only:
        for sha, subj, note, _, why in gaps: print(f'- [ ] `{sha}` {subj}\n  - {note}\n  - {why}')
        for n in only: print(f'- [ ] `{n}`: the app\'s own settings window sets it; Cartridge does not (dm/mac/Launcher.swift)')
        return 0
    print(f'{len(rows)} new front-end features, {len(gaps)} not in Cartridge yet; {len(only)} choices only the app\'s own window offers\n')
    if only:
        print(f'## window only ({len(only)})\n')
        for n in only: print(f'- `{n}`: the app\'s own settings window sets it (dm/mac/Launcher.swift); Cartridge starts games without that window')
        print()
    for kind in ('gap', 'shown', 'handled', 'skipped', 'game', 'ios'):
        group = [r for r in rows if r[3] == kind]
        if not group: continue
        print(f'## {kind} ({len(group)})\n')
        for sha, subj, note, _, why in group:
            print(f'- `{sha}` {subj}' + (f' ({why})' if why else ''))
            if kind in ('gap', 'skipped'): print(f'  - {note}')
        print()
    return 0


if __name__ == '__main__':
    sys.exit(main())
