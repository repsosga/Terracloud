"""List every sensitive-pattern path that existed in ANY commit, and audit every version of
environments/dev/image.auto.tfvars. Output is masked."""
import sys, os, re, subprocess, fnmatch
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mask import mask_text, GUID_RE, EMAIL_RE, IP_RE

repo, out = sys.argv[1], sys.argv[2]


def git(*a):
    return subprocess.run(['git', '-C', repo, '-c', 'core.quotePath=false', *a],
                          check=True, capture_output=True, text=True).stdout


PATS = ['*.tfstate*', '*.tfvars', '*.tfvars.json', '.env', '*.pem', '*.key', '*.pfx', '*.p12', '*.gpg']
DIRS = ['evidence/', '.terraform/']


def sensitive(p):
    base = p.rsplit('/', 1)[-1]
    if any(fnmatch.fnmatch(base, x) for x in PATS):
        return True
    return any(p.startswith(d) or ('/' + d) in p for d in DIRS)


commits = git('rev-list', '--all').split()
main = set(git('rev-list', 'origin/main').split())
main_tree = set(git('ls-tree', '-r', '--name-only', 'origin/main').splitlines())
seen = {}
for c in commits:
    for p in git('ls-tree', '-r', '--name-only', c).splitlines():
        if sensitive(p):
            seen.setdefault(p, set()).add(c)
with open(os.path.join(out, 'sensitive-files.tsv'), 'w') as f:
    f.write('path\tn_commits_containing\tin_main_history\tin_main_tree\tsample_commits\n')
    for p, cs in sorted(seen.items()):
        f.write(mask_text(f"{p}\t{len(cs)}\t{'yes' if cs & main else 'no'}\t{'yes' if p in main_tree else 'no'}\t"
                          f"{';'.join(sorted(c[:9] for c in cs)[:5])}") + '\n')
    f.write(f'# patterns: {PATS + DIRS}; commits walked: {len(commits)}\n')

P = 'environments/dev/image.auto.tfvars'
blobs = {}
for c in commits:
    r = subprocess.run(['git', '-C', repo, 'rev-parse', '-q', '--verify', f'{c}:{P}'], capture_output=True, text=True)
    if r.returncode == 0:
        blobs.setdefault(r.stdout.strip(), set()).add(c)
OK = re.compile(r'^\s*image_tag\s*=\s*"[0-9a-f]{40}"\s*$')
with open(os.path.join(out, 'image-auto-tfvars-audit.txt'), 'w') as f:
    f.write(f'{P}: {len(blobs)} distinct blob version(s) across {sum(len(v) for v in blobs.values())} commit(s)\n')
    allok = True
    for b, cs in sorted(blobs.items()):
        t = git('cat-file', 'blob', b)
        lines = t.splitlines()
        code = [l for l in lines if l.strip() and not l.strip().startswith('#')]
        bad = [i for i, l in enumerate(code) if not OK.match(l)]
        keys = sorted({l.split('=')[0].strip() for l in code if '=' in l})
        ids = len(GUID_RE.findall(t)) + len(EMAIL_RE.findall(t)) + len(IP_RE.findall(t))
        allok &= not bad and ids == 0
        f.write(f'blob {b[:9]}: commits={len(cs)} lines={len(lines)} comment_lines={len(lines)-len(code)} '
                f'code_lines={len(code)} keys={keys} lines_not_matching_image_tag_sha40={len(bad)} '
                f'guid/email/ip_matches={ids}\n')
    f.write(f'VERDICT: {"only image_tag = <40-hex git SHA> in every version" if allok else "NON-CONFORMING version(s) found"}\n')
print(f'sensfiles: {len(seen)} sensitive path(s); image.auto.tfvars versions: {len(blobs)}')
