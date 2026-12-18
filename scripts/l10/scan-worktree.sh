#!/usr/bin/env bash
# Read-only scan of the WORKING TREE (tracked and untracked, not ignored files) under the given
# paths: every GUID is classified on its full value with classify.py (read-only az calls), every
# IPv4 address is classified by range. Full values live only in a mktemp -d directory removed by
# the EXIT trap; the output is masked (GUID: 8 characters + "…", IPv4: 2 octets + ".x.x").
# Usage, from the repository root: scripts/l10/scan-worktree.sh <path> [<path>...]
# Exit code: 0 = no subscription/tenant/directory-object ID and no public IPv4 found, 3 = found.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
[ "$#" -gt 0 ] || { echo "usage: $0 <path> [<path>...]" >&2; exit 2; }
PRIV=$(mktemp -d); trap 'rm -rf "$PRIV"' EXIT

git ls-files -co --exclude-standard -z -- "$@" > "$PRIV/files"
python3 -I - "$HERE" "$PRIV" <<'EOF'
import sys, os, json, collections, ipaddress
sys.path.insert(0, sys.argv[1])
from mask import GUID_RE, IP_RE, valid_ip
priv = sys.argv[2]
files = [f for f in open(os.path.join(priv, 'files')).read().split('\0') if f]
g, ip = collections.defaultdict(set), collections.defaultdict(set)
for f in files:
    if not os.path.isfile(f):
        continue
    t = open(f, encoding='utf-8', errors='surrogateescape').read()
    for m in GUID_RE.finditer(t):
        g[m.group(0).lower()].add(f)
    for m in IP_RE.finditer(t):
        if valid_ip(m.group(1)):
            ip[m.group(1)].add(f)
json.dump({'items': {'guid': {k: {'locs': sorted(v)} for k, v in g.items()}},
           'ip': {k: sorted(v) for k, v in ip.items()}, 'n_files': len(files)},
          open(os.path.join(priv, 'extract.json'), 'w'))
print(f'files scanned: {len(files)}; distinct GUIDs: {len(g)}; distinct IPv4: {len(ip)}')
EOF
python3 -I "$HERE/classify.py" "$PRIV" > "$PRIV/classify.log"
python3 -I - "$HERE" "$PRIV" <<'EOF'
import sys, os, json, ipaddress
sys.path.insert(0, sys.argv[1])
from mask import m_guid, m_ip, mask_text
priv = sys.argv[2]
ex = json.load(open(os.path.join(priv, 'extract.json')))
cl = json.load(open(os.path.join(priv, 'classify.json')))
print(mask_text('\n'.join(cl['log'])))
BLOCK = ('subscription ID', 'tenant ID', 'Entra', 'deleted Entra object')
bad = 0
print('GUID\tclassification\tfiles')
for v, it in sorted(ex['items']['guid'].items()):
    c = cl['res'][v]['class']
    flag = any(c.startswith(b) or b in c for b in BLOCK) or c.startswith('undetermined')
    bad += flag
    print(f"{m_guid(v)}\t{c}{'  <-- FOUND' if flag else ''}\t{';'.join(it['locs'])}")
DOC = [ipaddress.ip_network(n) for n in ('192.0.2.0/24', '198.51.100.0/24', '203.0.113.0/24')]
print('IPv4\tclassification\tfiles')
for v, fs in sorted(ex['ip'].items()):
    a = ipaddress.ip_address(v)
    if v == '0.0.0.0': k = 'unspecified'
    elif any(a in n for n in DOC): k = 'documentation (RFC 5737)'
    elif a.is_private: k = 'private or special-purpose'
    elif a.is_global: k = 'PUBLIC  <-- FOUND'; bad += 1
    else: k = 'special-purpose (non-global)'
    print(f"{m_ip(v)}\t{k}\t{';'.join(fs)}")
print(f'RESULT: {bad} blocking value(s)')
sys.exit(3 if bad else 0)
EOF
