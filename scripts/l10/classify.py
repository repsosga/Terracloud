"""Classify every GUID on its FULL value with read-only az commands. Full values and raw az
output stay in PRIV; only a structured result (still full values) is written to PRIV."""
import sys, os, json, subprocess, re

priv = sys.argv[1]
ex = json.load(open(os.path.join(priv, 'extract.json')))
guids = sorted(ex['items']['guid'])
NOTFOUND = re.compile(r'not found|does not exist|ResourceNotFound|NotFound|could not be found|'
                      r"Resource '.*' does not exist", re.I)


def az(*a):
    r = subprocess.run(['az', *a, '-o', 'json', '--only-show-errors'], capture_output=True, text=True)
    if r.returncode == 0:
        return 'found', json.loads(r.stdout or 'null')
    return ('notfound' if NOTFOUND.search(r.stderr) else 'error'), r.stderr.strip()[-400:]


log = []
st, acct = az('account', 'show')
assert st == 'found', 'az account show failed: ' + str(acct)
sub, tenant = acct['id'].lower(), acct['tenantId'].lower()
st, accts = az('account', 'list', '--all')
other_subs = {a['id'].lower() for a in accts} - {sub} if st == 'found' else set()
other_tenants = {a['tenantId'].lower() for a in accts} - {tenant} if st == 'found' else set()
st, roles = az('role', 'definition', 'list', '--query', '[].{n:name,t:roleType,r:roleName}')
assert st == 'found', 'az role definition list failed'
roles = {r['n'].lower(): r for r in roles}
log.append(f'az account show: ok; az account list --all: {len(other_subs)} other subscription(s); '
           f'az role definition list: {len(roles)} definitions '
           f'({sum(1 for r in roles.values() if r["t"]=="BuiltInRole")} built-in, '
           f'{sum(1 for r in roles.values() if r["t"]=="CustomRole")} custom)')

res = {}
for g in guids:
    r = {'checks': {}}
    if g == '00000000-0000-0000-0000-000000000000':
        r['class'] = 'nil GUID'
    elif g == sub:
        r['class'] = 'subscription ID (az account show)'
    elif g == tenant:
        r['class'] = 'tenant ID (az account show)'
    elif g in other_subs:
        r['class'] = 'subscription ID (other, az account list --all)'
    elif g in other_tenants:
        r['class'] = 'tenant ID (other, az account list --all)'
    elif g in roles:
        t = roles[g]['t']
        r['class'] = ('built-in role definition' if t == 'BuiltInRole' else 'custom role definition')
        r['detail'] = roles[g]['r'] if t == 'BuiltInRole' else '(custom role name withheld)'
    else:
        found = []
        for kind, cmd in [('policy definition', ['policy', 'definition', 'show', '--name', g]),
                          ('policy set definition', ['policy', 'set-definition', 'show', '--name', g]),
                          ('Entra application', ['ad', 'app', 'show', '--id', g]),
                          ('Entra service principal', ['ad', 'sp', 'show', '--id', g]),
                          ('Entra user', ['ad', 'user', 'show', '--id', g]),
                          ('Entra group (extra)', ['ad', 'group', 'show', '--group', g])]:
            st, out = az(*cmd)
            r['checks'][kind] = st if st != 'error' else 'error: ' + out
            if st == 'found':
                d = {}
                if kind.startswith('policy'):
                    d = {'policyType': out.get('policyType'), 'displayName': out.get('displayName')
                         if out.get('policyType') == 'BuiltIn' else '(custom, withheld)'}
                elif kind == 'Entra application':
                    d = {'matched': 'appId' if out.get('appId', '').lower() == g else 'objectId'}
                elif kind == 'Entra service principal':
                    d = {'matched': 'appId' if out.get('appId', '').lower() == g else 'objectId',
                         'servicePrincipalType': out.get('servicePrincipalType'),
                         'appOwnerOrganizationId_is_tenant': (out.get('appOwnerOrganizationId') or '').lower() == tenant,
                         'displayName': out.get('displayName') if (out.get('appOwnerOrganizationId') or '').lower() != tenant else '(own tenant, withheld)'}
                elif kind == 'Entra user':
                    d = {'userType': out.get('userType')}
                found.append((kind, d))
        if not found:
            st, out = az('rest', '--method', 'get', '--url',
                         f'https://graph.microsoft.com/v1.0/directory/deletedItems/{g}')
            r['checks']['Entra deleted object (extra, GET directory/deletedItems)'] = st if st != 'error' else 'error: ' + out
            if st == 'found':
                found.append(('deleted Entra object', {
                    'odata_type': out.get('@odata.type'), 'servicePrincipalType': out.get('servicePrincipalType'),
                    'deletedDateTime': out.get('deletedDateTime')}))
        if found:
            r['class'] = ' + '.join(k for k, _ in found)
            r['detail'] = [d for _, d in found]
        elif any(v.startswith('error') for v in r['checks'].values()):
            r['class'] = 'undetermined (tool error)'
        else:
            r['class'] = 'unresolved'
    res[g] = r
json.dump({'log': log, 'res': res}, open(os.path.join(priv, 'classify.json'), 'w'))
print('\n'.join(log))
print(f'classified {len(res)} GUIDs')
