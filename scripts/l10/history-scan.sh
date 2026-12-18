#!/usr/bin/env bash
# Read-only history scan of every ref GitHub holds for origin. Full values live only in a
# mktemp -d directory removed by the EXIT trap; OUT receives masked results only.
# Usage: history-scan.sh <source-clone> <out-dir>
set -euo pipefail
SRC=$1; OUT=$2; HERE=$(cd "$(dirname "$0")" && pwd)
PRIV=$(mktemp -d); trap 'rm -rf "$PRIV"' EXIT
R=$PRIV/mirror
mkdir -p "$OUT"
py() { python3 -I "$@"; }
mask() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from mask import mask_text; sys.stdout.write(mask_text(sys.stdin.read()))' "$HERE"; }

echo "== 0. mirror of GitHub refs"
git init -q "$R"
git -C "$R" remote add origin "$(git -C "$SRC" remote get-url origin)"
git -C "$R" fetch -q origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*' '+refs/pull/*:refs/remotes/pull/*' 2>&1 | mask
git -C "$R" ls-remote origin > "$PRIV/ls-remote.txt"

{
  echo "scan_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "origin: $(git -C "$SRC" remote get-url origin)"
  echo "gitleaks: $(gitleaks version)"; echo "git: $(git --version)"
  echo "refs advertised by GitHub (ls-remote): $(wc -l < "$PRIV/ls-remote.txt")"
  echo "  heads: $(grep -c $'\trefs/heads/' "$PRIV/ls-remote.txt" || true)"
  echo "  tags:  $(grep -c $'\trefs/tags/' "$PRIV/ls-remote.txt" || true)"
  echo "  pull:  $(grep -c $'\trefs/pull/' "$PRIV/ls-remote.txt" || true) (head: $(grep -c $'\trefs/pull/.*/head$' "$PRIV/ls-remote.txt" || true), merge: $(grep -c $'\trefs/pull/.*/merge$' "$PRIV/ls-remote.txt" || true))"
  echo "refs fetched into mirror:"
  echo "  branches: $(git -C "$R" for-each-ref refs/remotes/origin | wc -l)"
  echo "  tags:     $(git -C "$R" for-each-ref refs/tags | wc -l)"
  echo "  pull:     $(git -C "$R" for-each-ref refs/remotes/pull | wc -l)"
  echo "commits reachable from all refs: $(git -C "$R" rev-list --all | wc -l)"
  echo "  non-merge: $(git -C "$R" rev-list --all --no-merges | wc -l)"
  echo "  merge:     $(git -C "$R" rev-list --all --merges | wc -l)"
  echo "  only reachable from refs/remotes/pull/*: $(git -C "$R" rev-list --remotes=pull --not --remotes=origin --tags | wc -l)"
  echo "  of which merge: $(git -C "$R" rev-list --merges --remotes=pull --not --remotes=origin --tags | wc -l)"
  echo "commits reachable from origin/main: $(git -C "$R" rev-list origin/main | wc -l)"
  n=0; for m in $(git -C "$R" rev-list --all --merges); do
    [ -n "$(git -C "$R" show --cc --format= "$m")" ] && n=$((n+1)); done
  echo "merges with non-empty 'git show --cc': $n"
  e=0; for c in $(git -C "$R" rev-list --all --no-merges); do
    [ -z "$(git -C "$R" show --format= --name-only "$c")" ] && e=$((e+1)); done
  echo "non-merge commits with an empty diff: $e"
  echo "scripts/l10 in any ref: $(git -C "$R" log --all --format=%h -- scripts/l10 | wc -l) commit(s)"
  echo "gitleaks config/ignore files in any ref: $(git -C "$R" log --all --format=%h -- .gitleaks.toml .gitleaksignore | wc -l) commit(s)"
  echo "branch list:"; git -C "$R" for-each-ref --format='  %(refname:short)' refs/remotes/origin
  echo "tag list:"; git -C "$R" for-each-ref --format='  %(refname:short)' refs/tags
} 2>&1 | mask > "$OUT/coverage.txt"
cat "$OUT/coverage.txt" | sed -n '1,22p'

echo "== 1. gitleaks git (all refs, non-merge patches)"
set +e
gitleaks git "$R" --log-opts="--all" --redact --no-banner --report-format json \
  --report-path "$PRIV/gl-git.json" > "$PRIV/gl-git.log" 2>&1; rc1=$?
echo "== 1b. gitleaks stdin (merge --cc content)"
git -C "$R" log --all --merges -p --cc --no-color --format='commit %H' > "$PRIV/merges.patch"
gitleaks stdin --redact --no-banner --report-format json --report-path "$PRIV/gl-merges.json" \
  < "$PRIV/merges.patch" > "$PRIV/gl-merges.log" 2>&1; rc2=$?
echo "== 1c. gitleaks stdin (commit and tag messages)"
{ git -C "$R" log --all --format='commit %H%n%B'; git -C "$R" for-each-ref refs/tags --format='tag %(refname)%n%(contents)'; } > "$PRIV/messages.txt"
gitleaks stdin --redact --no-banner --report-format json --report-path "$PRIV/gl-msgs.json" \
  < "$PRIV/messages.txt" > "$PRIV/gl-msgs.log" 2>&1; rc3=$?
set -e
{
  echo "gitleaks git exit=$rc1"; mask < "$PRIV/gl-git.log"
  echo "gitleaks stdin (merges, $(wc -l < "$PRIV/merges.patch") patch lines) exit=$rc2"; mask < "$PRIV/gl-merges.log"
  echo "gitleaks stdin (messages, $(wc -l < "$PRIV/messages.txt") lines) exit=$rc3"; mask < "$PRIV/gl-msgs.log"
  echo "--- commit-count gap: non-merge commits adding no text line, scanned one by one"
  for c in $(git -C "$R" rev-list --all --no-merges); do
    a=$(git -C "$R" show --format= --numstat "$c" | awk '$1!="-" && $1>0{s+=$1} END{print s+0}')
    [ "$a" = 0 ] || continue
    n=$(gitleaks git "$R" --log-opts="-1 $c" --no-banner --redact 2>&1 | grep -oE '[0-9]+ commits scanned' || echo 'no count line')
    echo "${c:0:9} $n | $(git -C "$R" show --format= --name-status -M "$c" | awk '{print $1}' | sort | uniq -c | tr -s ' \n' ' ')| mode-only: $(git -C "$R" show --format= --summary "$c" | grep -c 'mode change' || true)"
  done
} 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | mask > "$OUT/gitleaks-summary.txt"
# Zone.Identifier (binary for git, skipped by gitleaks): structure only
py - "$R" > "$OUT/zone-identifier-audit.txt" <<'EOF'
import subprocess, sys, re
r = sys.argv[1]
g = lambda *a: subprocess.run(['git','-C',r,'-c','core.quotePath=false',*a],capture_output=True,check=True).stdout
log = g('log','--all','--no-merges','--format=%x00%H','--raw','--no-abbrev','--',':(glob)**/*:Zone.Identifier').decode()
for rec in log.split('\x00')[1:]:
    lines = rec.strip().split('\n'); c = lines[0]
    for l in lines[1:]:
        if not l.startswith(':'): continue
        meta, path = l.split('\t', 1); f = meta.split()
        data = g('cat-file', 'blob', f[3] if f[4] != 'D' else f[2])
        keys = re.findall(rb'^\s*\[?([A-Za-z]+)\]?', data, re.M)
        print(f"{c[:9]} {f[4]} {path} size={len(data)} keys={[k.decode() for k in keys]} "
              f"url_like={bool(re.search(rb'(?i)https?:|file:|[a-z]:\\\\', data))}")
EOF
# keep only non-sensitive fields; map stdin line numbers back to commit/file
py - "$PRIV" "$OUT" <<'EOF'
import json, sys, os
priv, out = sys.argv[1], sys.argv[2]
def load(n):
    p = os.path.join(priv, n)
    return json.load(open(p)) if os.path.exists(p) and os.path.getsize(p) else None
rows = []
g = load('gl-git.json')
for f in (g or []):
    rows.append(['git', f['RuleID'], f['Commit'][:9], f['File'], f['StartLine']])
for name, src in (('gl-merges.json', 'merges.patch'), ('gl-msgs.json', 'messages.txt')):
    lines = open(os.path.join(priv, src), errors='replace').read().split('\n')
    for f in (load(name) or []):
        c = fl = '?'
        for l in lines[:f['StartLine']][::-1]:
            if fl == '?' and (l.startswith('diff --cc ') or l.startswith('+++ b/')):
                fl = l.split(' ', 2)[-1].removeprefix('b/')
            if l.startswith('commit ') or l.startswith('tag '):
                c = l.split(' ', 1)[1][:9]; break
        rows.append([name, f['RuleID'], c, fl, f['StartLine']])
with open(os.path.join(out, 'gitleaks-findings.tsv'), 'w') as o:
    o.write('source\trule\tcommit\tfile\tline\n')
    for r in rows: o.write('\t'.join(map(str, r)) + '\n')
print('gitleaks findings (git/merges/messages):', sum(1 for r in rows if r[0]=='git'),
      sum(1 for r in rows if r[0]=='gl-merges.json'), sum(1 for r in rows if r[0]=='gl-msgs.json'),
      '| reports parsed:', [n for n in ('gl-git.json','gl-merges.json','gl-msgs.json') if load(n) is not None])
EOF
cat "$OUT/gitleaks-summary.txt"

echo "== 2. extract GUID / IPv4 / e-mail (patches incl. --cc, messages, metadata)"
py "$HERE/extract.py" "$R" "$PRIV"
echo "== 3. classify GUIDs (read-only az)"
py "$HERE/classify.py" "$PRIV"
az network list-service-tags --location germanywestcentral -o json --only-show-errors > "$PRIV/servicetags.json"
echo "service tags: $(jq '.values|length' "$PRIV/servicetags.json") (changeNumber $(jq -r .changeNumber "$PRIV/servicetags.json"))" | tee "$OUT/servicetags-meta.txt"
py "$HERE/render.py" "$PRIV" "$OUT"
echo "== 4. sensitive files"
py "$HERE/sensfiles.py" "$R" "$OUT"
cp "$HERE"/*.py "$HERE/history-scan.sh" "$OUT/" 2>/dev/null || true
mkdir -p "$OUT/tools" && mv "$OUT"/*.py "$OUT"/history-scan.sh "$OUT/tools/"

echo "== 5. self-check: no unmasked value in OUT"
py - "$OUT" "$HERE" <<'EOF'
import sys, os
sys.path.insert(0, sys.argv[2])
from mask import GUID_RE, EMAIL_RE, IP_RE, valid_ip
bad = 0
for d, _, fs in os.walk(sys.argv[1]):
    if d.endswith('/tools'): continue
    for f in fs:
        t = open(os.path.join(d, f), errors='replace').read()
        n = len(GUID_RE.findall(t)) + len(EMAIL_RE.findall(t)) + sum(1 for m in IP_RE.finditer(t) if valid_ip(m.group(1)))
        if n: print('UNMASKED', f, n); bad += n
print('self-check unmasked values:', bad)
EOF
