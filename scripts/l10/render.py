"""Turn PRIV/extract.json + PRIV/classify.json + service tags into MASKED evidence files in OUT."""
import sys, os, json, ipaddress, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from mask import m_guid, m_email, m_ip, m_name, mask_text

priv, out = sys.argv[1], sys.argv[2]
ex = json.load(open(os.path.join(priv, 'extract.json')))
cl = json.load(open(os.path.join(priv, 'classify.json')))
tags = json.load(open(os.path.join(priv, 'servicetags.json')))
nets = [(v['name'], ipaddress.ip_network(p)) for v in tags['values']
        for p in v['properties']['addressPrefixes'] if ':' not in p]
merges = set(ex['merges'])


def locs_summary(locs):
    files = sorted({p for _, p in locs})
    commits = sorted({c[:9] + ('(M)' if c in merges else '') for c, _ in locs})
    return files, commits


def w(name, header, rows):
    with open(os.path.join(out, name), 'w') as f:
        f.write('\t'.join(header) + '\n')
        for r in rows:
            f.write(mask_text('\t'.join(str(x) for x in r)) + '\n')


# ---- GUIDs
rows = []
for i, (g, it) in enumerate(sorted(ex['items']['guid'].items(), key=lambda kv: (cl['res'][kv[0]]['class'], kv[0])), 1):
    c = cl['res'][g]
    files, commits = locs_summary(it['locs'])
    det = c.get('detail', '')
    rows.append([f'G{i:03d}', m_guid(g), c['class'], json.dumps(det, ensure_ascii=False) if det else '',
                 json.dumps(c['checks']) if c['checks'] else '',
                 len(commits), ';'.join(files), ';'.join(commits),
                 'yes' if it['main_files'] else 'no', ';'.join(it['main_files']),
                 'yes' if it['in_main_history'] else 'no'])
w('guids.tsv', ['id', 'guid_masked', 'classification', 'detail', 'az_checks', 'n_commits', 'files',
                'commits(M=merge)', 'in_main_tree', 'main_files', 'in_main_history'], rows)

# ---- IPs
DOC = [ipaddress.ip_network(n) for n in ('192.0.2.0/24', '198.51.100.0/24', '203.0.113.0/24')]
PRIV1918 = [ipaddress.ip_network(n) for n in ('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16')]
rows = []
for i, (v, it) in enumerate(sorted(ex['items']['ip'].items(), key=lambda kv: tuple(int(x) for x in kv[0].split('.'))), 1):
    a = ipaddress.ip_address(v)
    tag = ''
    if v == '0.0.0.0':
        k = '0.0.0.0 (unspecified)'
    elif any(a in n for n in DOC):
        k = 'documentation (RFC 5737)'
    elif any(a in n for n in PRIV1918):
        k = 'private (RFC 1918)'
    elif a.is_loopback:
        k = 'loopback (RFC 1122)'
    elif a.is_link_local:
        k = 'link-local (RFC 3927)'
    elif a in ipaddress.ip_network('100.64.0.0/10'):
        k = 'shared CGNAT (RFC 6598)'
    elif a.is_multicast or a.is_reserved or not a.is_global:
        k = 'special-purpose (non-global)'
    else:
        k = 'PUBLIC'
        hit = sorted({n for n, net in nets if a in net})
        tag = ','.join(hit) if hit else 'none (no germanywestcentral service tag contains it)'
    files, commits = locs_summary(it['locs'])
    rows.append([f'I{i:02d}', m_ip(v), ','.join('/' + x for x in ex['ip_cidr'].get(v, [])), k, tag, len(commits),
                 ';'.join(files), ';'.join(commits), 'yes' if it['main_files'] else 'no', ';'.join(it['main_files'])])
w('ipv4.tsv', ['id', 'ip_masked', 'prefix_lengths_seen', 'classification', 'azure_service_tags', 'n_commits',
               'files', 'commits(M=merge)', 'in_main_tree', 'main_files'], rows)


# ---- e-mails
def eclass(e):
    loc, _, dom = e.partition('@')
    if dom == 'users.noreply.github.com':
        return 'GitHub no-reply' + (' (bot)' if '[bot]' in loc else '')
    if e == 'noreply@github.com':
        return 'technical (GitHub web-flow)'
    if loc in ('noreply', 'no-reply', 'donotreply', 'do-not-reply', 'git') or \
       dom in ('example.com', 'example.org', 'example.net') or dom.split('.')[-1] in ('example', 'invalid', 'test', 'local', 'localhost'):
        return 'technical / documentation'
    return 'personal or professional'


rows = []
for v, it in sorted(ex['items']['email'].items()):
    files, commits = locs_summary(it['locs'])
    rows.append([m_email(v), eclass(v), len(commits), ';'.join(files), ';'.join(commits),
                 'yes' if it['main_files'] else 'no', ';'.join(it['main_files'])])
w('emails-content.tsv', ['email_masked', 'classification', 'n_commits', 'files', 'commits(M=merge)',
                         'in_main_tree', 'main_files'], rows)

by = collections.defaultdict(lambda: {'author': set(), 'committer': set(), 'names': set()})
for h, ae, an, ce, cn in ex['meta']:
    by[ae.lower()]['author'].add(h); by[ae.lower()]['names'].add(an)
    by[ce.lower()]['committer'].add(h); by[ce.lower()]['names'].add(cn)
rows = []
for e, d in sorted(by.items()):
    rows.append([m_email(e), eclass(e), len(d['author'] | d['committer']), len(d['author']), len(d['committer']),
                 ';'.join(sorted({m_name(n) for n in d['names']}))])
for r, te, tn in ex['tagmeta']:
    if te:
        rows.append([m_email(te.strip('<>')), eclass(te.strip('<>').lower()), 'tag ' + r, '', '', m_name(tn)])
w('emails-metadata.tsv', ['email_masked', 'classification', 'n_commits_total', 'as_author', 'as_committer',
                          'names_masked'], rows)

with open(os.path.join(out, 'consistency.txt'), 'w') as f:
    f.write(f"blobs scanned: {ex['blob_count']}\n")
    for k in ('guid', 'ip', 'email'):
        f.write(f"values present in some blob but not in any added line ({k}): {len(ex['blob_only_' + k])}\n")
    f.write(f"merge commits: {len(merges)}; merges whose --cc diff adds lines: {len(ex['merge_content'])}\n")
    for c, n in sorted(ex['merge_content'].items()):
        f.write(f"  merge {c[:9]} adds {n} line(s) of its own\n")
    f.write(f"binary paths (content not text-scanned): {len(ex['binary'])}\n")
    for p, cs in sorted(ex['binary'].items()):
        f.write(f"  {mask_text(p)}\t{len(cs)} commit(s)\n")
    f.write('\n'.join(cl['log']) + '\n')
print('render: ok')
