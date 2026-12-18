"""Parse the full history (patches incl. merge --cc hunks, commit messages, tag messages,
commit metadata) of the temp mirror. Writes FULL values only into PRIV (the trap-deleted
temp dir) and nothing to stdout except counts."""
import sys, os, re, json, subprocess, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mask import GUID_RE, EMAIL_RE, IP_RE, valid_ip

repo, priv = sys.argv[1], sys.argv[2]


def git(*a, text=True):
    return subprocess.run(['git', '-C', repo, '-c', 'core.quotePath=false', *a],
                          check=True, capture_output=True, text=text,
                          errors='surrogateescape' if text else None).stdout


merges = set(git('rev-list', '--all', '--merges').split())
hits = {'guid': collections.defaultdict(set), 'ip': collections.defaultdict(set),
        'email': collections.defaultdict(set)}   # value -> {(commit, path)}
ip_cidr = collections.defaultdict(set)
binary = collections.defaultdict(set)


def scan(text, commit, path):
    for m in GUID_RE.finditer(text):
        hits['guid'][m.group(0).lower()].add((commit, path))
    for m in EMAIL_RE.finditer(text):
        hits['email'][m.group(0).lower()].add((commit, path))
    for m in IP_RE.finditer(text):
        if valid_ip(m.group(1)):
            hits['ip'][m.group(1)].add((commit, path))
            if m.group(2):
                ip_cidr[m.group(1)].add(m.group(2))


# 1. patch stream: non-merge diffs + combined (--cc) diffs of merges, root diffs included
p = subprocess.Popen(['git', '-C', repo, '-c', 'core.quotePath=false', 'log', '--all', '-p', '--cc',
                      '-U0', '--no-color', '--no-ext-diff', '--no-textconv', '--root',
                      '--format=%x00C %H'], stdout=subprocess.PIPE)
commit = path = None
inhunk = False
nparents = 1
merge_content = collections.Counter()
for raw in p.stdout:
    line = raw.decode('utf-8', 'surrogateescape').rstrip('\n')
    if line.startswith('\x00C '):
        commit, path, inhunk = line[3:], None, False
        continue
    if line.startswith('diff --git ') or line.startswith('diff --cc ') or line.startswith('diff --combined '):
        inhunk = False
        if line.startswith('diff --cc ') or line.startswith('diff --combined '):
            path = line.split(' ', 2)[2]
        else:
            path = None
        continue
    if not inhunk:
        if line.startswith('+++ ') and line != '+++ /dev/null':
            path = line[4:][2:] if line[4:].startswith('b/') else line[4:]
        elif line.startswith('--- ') and path is None and line != '--- /dev/null':
            path = line[4:][2:] if line[4:].startswith('a/') else line[4:]
        elif line.startswith('Binary files'):
            binary[path or line].add(commit)
        elif re.match(r'^@@+ ', line):
            nparents = len(re.match(r'^(@+)', line).group(1)) - 1
            inhunk = True
        continue
    if re.match(r'^@@+ ', line):
        nparents = len(re.match(r'^(@+)', line).group(1)) - 1
        continue
    pre = line[:nparents]
    if '+' in pre and '-' not in pre:
        if commit in merges:
            merge_content[commit] += 1
        scan(line[nparents:], commit, path)
p.wait()
assert p.returncode == 0, 'git log -p failed'

# 2. commit messages
for rec in git('log', '--all', '--format=%x00%H%x01%B').split('\x00')[1:]:
    c, _, body = rec.partition('\x01')
    scan(body, c, '<commit message>')

# 3. annotated tag messages
for rec in git('for-each-ref', 'refs/tags', '--format=%00%(refname)%01%(contents)').split('\x00')[1:]:
    r, _, body = rec.partition('\x01')
    scan(body, r, '<tag message>')

# 4. metadata
meta = []
for ln in git('log', '--all', '--format=%H%x09%ae%x09%an%x09%ce%x09%cn').splitlines():
    meta.append(ln.split('\t'))
tagmeta = [ln.split('\t') for ln in git('for-each-ref', 'refs/tags',
           '--format=%(refname)%09%(taggeremail:trim)%09%(taggername)').splitlines()]

# 5. blob cross-check: every GUID/IP/email found in any blob must be in the patch-derived set
blob_vals = {'guid': set(), 'ip': set(), 'email': set()}
objs = git('rev-list', '--all', '--objects').splitlines()
shas = [o.split(' ')[0] for o in objs]
types = git('cat-file', '--batch-check=%(objectname) %(objecttype)', text=True) if False else None
bc = subprocess.run(['git', '-C', repo, 'cat-file', '--batch-check=%(objectname) %(objecttype)'],
                    input='\n'.join(shas) + '\n', capture_output=True, text=True, check=True).stdout
blobs = [l.split()[0] for l in bc.splitlines() if l.endswith(' blob')]
for b in blobs:
    data = subprocess.run(['git', '-C', repo, 'cat-file', 'blob', b], capture_output=True, check=True).stdout
    t = data.decode('utf-8', 'surrogateescape')
    blob_vals['guid'] |= {m.group(0).lower() for m in GUID_RE.finditer(t)}
    blob_vals['email'] |= {m.group(0).lower() for m in EMAIL_RE.finditer(t)}
    blob_vals['ip'] |= {m.group(1) for m in IP_RE.finditer(t) if valid_ip(m.group(1))}

# 6. presence in main (tree of origin/main today)
main_text = {}
for l in git('ls-tree', '-r', 'origin/main').splitlines():
    meta_, pth = l.split('\t', 1)
    if meta_.split()[1] == 'blob':
        main_text[pth] = subprocess.run(['git', '-C', repo, 'cat-file', 'blob', meta_.split()[2]],
                                        capture_output=True, check=True).stdout.decode('utf-8', 'surrogateescape')
main_reach = set(git('rev-list', 'origin/main').split())


def in_main(v, kind):
    files = []
    for pth, t in main_text.items():
        if kind == 'guid':
            found = v in t.lower()
        elif kind == 'email':
            found = v in t.lower()
        else:
            found = any(m.group(1) == v for m in IP_RE.finditer(t))
        if found:
            files.append(pth)
    return files


out = {'merges': sorted(merges), 'merge_content': dict(merge_content),
       'blob_count': len(blobs), 'binary': {k: sorted(v) for k, v in binary.items()},
       'meta': meta, 'tagmeta': tagmeta, 'ip_cidr': {k: sorted(v) for k, v in ip_cidr.items()},
       'items': {}}
for kind in hits:
    out['items'][kind] = {}
    for v, locs in hits[kind].items():
        out['items'][kind][v] = {'locs': sorted(locs), 'main_files': in_main(v, kind),
                                 'in_main_history': sorted({c for c, _ in locs if c in main_reach})}
    missing = blob_vals[kind] - set(hits[kind])
    out['blob_only_' + kind] = sorted(missing)
json.dump(out, open(os.path.join(priv, 'extract.json'), 'w'))
print(f"extract: merges={len(merges)} merges_with_cc_content={len(merge_content)} blobs={len(blobs)} "
      f"guids={len(hits['guid'])} ips={len(hits['ip'])} emails_in_content={len(hits['email'])} "
      f"blob_only(guid/ip/email)={len(out['blob_only_guid'])}/{len(out['blob_only_ip'])}/{len(out['blob_only_email'])}")
