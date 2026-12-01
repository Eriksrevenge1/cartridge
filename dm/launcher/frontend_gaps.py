#!/usr/bin/env python3
"""Upstream features Cartridge does not show yet: reads the "Front-ends: new:" lines of upstream's commits (docs/frontends.md, Following main) and sorts each one.

    python3 dm/launcher/frontend_gaps.py <since>..<until>        # e.g. HEAD..upstream/main before a merge, or a release tag..HEAD
    python3 dm/launcher/frontend_gaps.py --since 2026-10-01      # every commit on upstream/main since a date

Each line is one of:
  game       a game added or updated: the library and the NSP script take it with no Cartridge change
  ios        for iOS front ends only (Cartridge is a Mac app)
  shown      every switch, option or call the line names is already reachable: a row of dm/games/settings.tsv (Cartridge shows each game's rows), Cartridge's
             code (dm/launcher, dm/mac), or the game window and controllers the host runs itself (dm/host/front_mac.m, pad_*, *_mac.h)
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
    files = [f for f in git('ls-tree', '-r', '--name-only', tree, '--', 'dm/launcher', 'dm/mac', 'dm/host', 'scripts/build_launcher.py').splitlines()
             if f.endswith(('.swift', '.m', '.c', '.h', '.py')) and '/tests/' not in f and not f.endswith('frontend_gaps.py')
             and (not f.startswith('dm/host/') or host_front.search(f))]
    code = '\n'.join(git('show', f'{tree}:{f}') for f in files)
    return settings, code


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
    if a.gaps_only:
        for sha, subj, note, _, why in gaps: print(f'- [ ] `{sha}` {subj}\n  - {note}\n  - {why}')
        return 0
    print(f'{len(rows)} new front-end features, {len(gaps)} not in Cartridge yet\n')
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
