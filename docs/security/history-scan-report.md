# Git history scan before publication (L10)

| Item | Value |
|---|---|
| Scan date (UTC) | 2026-12-17T23:56Z |
| Repository | `repsosga/Terracloud` (public since 2026-12-19 ([section 6](#6-pre-publication-checks-and-publication-2026-12-19))) |
| Tools | gitleaks 8.30.1 (`gitleaks git`), git 2.43.0, Azure CLI (read-only calls), Python 3 |
| Evidence | `evidence/history-scan-report-20261217T235621Z/` (ignored by Git, sealed: `SHA256SUMS`, read-only) |
| Status | Findings only. No history rewrite, push, ref deletion or secret rotation was performed. |

Masking rules used everywhere in this report and in the evidence: GUID = first 8 characters + `…`; e-mail = first letter + `***@domain`; IPv4 = first two octets + `.x.x`; secrets are never shown. Full values only existed in a `mktemp -d` directory removed by an `EXIT` trap. The evidence folder was checked by a self-test that counts unmasked GUIDs, e-mails and IPv4 addresses: result `0` (end of the scan output).

## 1. Scope and coverage

The scope is what GitHub will publish, not the local clone. A fresh mirror was built in a temporary directory:

```bash
git init "$M"; git -C "$M" remote add origin "$(git remote get-url origin)"
git -C "$M" fetch origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*' '+refs/pull/*:refs/remotes/pull/*'
```

The whole scan is reproducible from the repository root with `scripts/l10/history-scan.sh "$PWD" evidence/history-scan-report-<UTC timestamp>` (the tools are versioned in `scripts/l10/`; the copy sealed with the evidence, `$E/tools/`, is byte-identical: `diff -r $E/tools scripts/l10` reports only the later `scan-worktree.sh`). In the rest of this report, `$M` is that mirror and `$E` is the evidence folder.

| Measure | Value | Proof (`$E/coverage.txt`) |
|---|---|---|
| Refs advertised by GitHub | 145 | `git -C "$M" ls-remote origin \| wc -l` |
| Branches | 55 | `git -C "$M" for-each-ref refs/remotes/origin \| wc -l` |
| Tags | 0 | `git -C "$M" for-each-ref refs/tags \| wc -l` |
| Pull-request refs | 89 (`refs/pull/*/head`: 89, `refs/pull/*/merge`: 0) | `git -C "$M" for-each-ref refs/remotes/pull \| wc -l` |
| Commits reachable from all refs | 225 (138 non-merge, 87 merge) | `git -C "$M" rev-list --all [--merges\|--no-merges] \| wc -l` |
| Commits reachable only from PR refs | 0 | `git -C "$M" rev-list --remotes=pull --not --remotes=origin --tags \| wc -l` |
| Commits reachable from `origin/main` | 224 | `git -C "$M" rev-list origin/main \| wc -l` |
| Merges whose `git show --cc` is non-empty | 0 of 87 | loop over `git -C "$M" show --cc --format= <merge>` |
| Blobs in history | 272 | `git -C "$M" rev-list --all --objects` + `cat-file --batch-check` (`$E/consistency.txt`) |

Notes:

- When the scan ran, no ref contained `scripts/l10/` (`git -C "$M" log --all -- scripts/l10` → 0 commits). The scan tools were written for it with the same safeguards and are now versioned in `scripts/l10/` (`history-scan.sh`, `mask.py`, `extract.py`, `classify.py`, `render.py`, `sensfiles.py`, plus `scan-worktree.sh` for the working tree, section 5).
- No `.gitleaks.toml` or `.gitleaksignore` ever existed in any ref (`git -C "$M" log --all -- .gitleaks.toml .gitleaksignore` → 0 commits), and the mirror has no working tree, so gitleaks ran with its default rules and no allowlist.
- Merges add no content of their own (0 of 87 non-empty `--cc` diffs). Their content was still scanned separately (section 2) as the brief requires.
- Content scanned for identifiers: every added line of every non-merge diff, the `--cc` diff of every merge, every commit message and every annotated tag message (none exist). Cross-check: every GUID, IPv4 and e-mail found in *any* blob of the history is also found in an added line (`$E/consistency.txt`: 0 / 0 / 0 blob-only values).
- Six binary paths (`*:Zone.Identifier`, NTFS alternate data streams copied from Windows, added in `0556fc338` and deleted in `6c5d3917e` / `4d200cf36`) are skipped by gitleaks and by text diffs. Each was opened: 25 bytes, keys `ZoneTransfer` and `ZoneId` only, no URL and no path (`$E/zone-identifier-audit.txt`). They hold no sensitive data. `.gitignore` now excludes `*:Zone.Identifier`.

## 2. Secrets (gitleaks)

| Scan | Command | Result |
|---|---|---|
| All refs, non-merge patches | `gitleaks git "$M" --log-opts="--all" --redact --report-format json` | exit 0, **134 commits scanned, no leaks found** |
| Merge content | `git -C "$M" log --all --merges -p --cc --format='commit %H' \| gitleaks stdin --redact` | exit 0, 174 patch lines, **no leaks found** |
| Commit and tag messages | `git -C "$M" log --all --format='commit %H%n%B' \| gitleaks stdin --redact` | exit 0, 772 lines, **no leaks found** |

Proof: `$E/gitleaks-summary.txt`, `$E/gitleaks-findings.tsv` (header only).

**Gap between 134 scanned and 138 non-merge commits.** Seven non-merge commits add no text line. Each was scanned on its own with `gitleaks git "$M" --log-opts="-1 <commit>"` (`$E/gitleaks-summary.txt`, last section). Gitleaks counts 3 of them (deletion-only changes) and skips 4, which have nothing to scan:

| Commit | Change | gitleaks count |
|---|---|---|
| `f9f9108bc` | file mode change only | 0 |
| `a7baed7d1` | rename at 100 % similarity | 0 |
| `79263d7ef` | rename at 100 % similarity | 0 |
| `b14af8555` | three empty `.gitkeep` files added | 0 |

138 − 4 = 134: the whole gap is explained. The 87 merges are not counted by `gitleaks git`; their content was scanned through `gitleaks stdin` (see above).

## 3. Findings

Severity scale: **Critical** = usable secret; **High** = credential or personal data that cannot be withdrawn after publication; **Medium** = personal data or breach of a project rule; **Low** = identifier that helps reconnaissance but grants no access; **None** = no exposure.

| # | Category | Masked value | Classification | Files (all commits) | In `main` today | Severity |
|---|---|---|---|---|---|---|
| F1 | Secret | – | No secret found by gitleaks (all refs, merges, messages) | – | – | None |
| F2 | E-mail (metadata) | `f***@epitech.eu` | Personal or professional address, author **and** committer of 138 commits (every non-merge commit) | commit metadata | yes (in `main` history) | **Medium** |
| F3 | E-mail (metadata) | `6***@users.noreply.github.com` | GitHub no-reply, author of the 87 merge commits | commit metadata | yes | None |
| F4 | E-mail (metadata) | `n***@github.com` | Technical (GitHub web-flow), committer of the 87 merge commits | commit metadata | yes | None |
| F5 | E-mail (content) | – | No e-mail address in any file, commit message or tag | – | – | None |
| F6 | IPv4 | `51.116.x.x` (I05) | **Public**; contained in Azure service tags `AppService`, `AppService.GermanyWestCentral`, `AzureCloud`, `AzureCloud.germanywc`. Text: one of the Web App possible outbound addresses | `docs/adr/0012-collect-key-vault-audit-logs-in-a-durable-log-analytics-workspace.md` (`6c5d3917e`) | yes | **Medium** (breach of the project rule) |
| F7 | GUID | `b74dd742…` (G008) | Subscription ID (`az account show`) | `bootstrap/terraform-{dev-plan-reader,dev-resource-manager,policy-manager,policy-plan-reader,rg-manager}.json`, `docs/runbooks/l8-purple-team-execution.md` (6 commits) | yes | Low |
| F8 | GUID | `6525b7a0…` (G009) | Tenant ID (`az account show`) | `docs/runbooks/l8-purple-team-execution.md`, `scripts/l8/create-twin.sh` (2 commits) | yes | Low |
| F9 | GUID | `8f9e8b9f…` (G001) | Entra service principal of the own tenant, matched on its object ID, type `Application` | `docs/runbooks/l8-purple-team-execution.md`, `scripts/l8/prove-equivalence.sh`, `scripts/l8/replicate-roles.sh` (3 commits) | yes | Low |
| F10 | GUID | `0bc237c1…` (G005) | Custom role definition (`az role definition list`) | `bootstrap/terraform-policy-plan-reader.json` (`fdc47ccab`) | yes | Low |
| F11 | GUID | `b6c89404…` (G006) | Deleted Entra object: service principal of type `ManagedIdentity`, deleted 2026-12-17T00:20:28Z. Used as `PrincipalId` in a role-assignment condition | `bootstrap/ci-dev-role-condition.txt` (`dc0b9dba3`) | **no** (removed from the file; still in `main` history) | Low |
| F12 | GUID | `3913510d…` (G002) | Built-in role definition *Monitoring Metrics Publisher* | `bootstrap/ci-dev-role-condition.txt` | yes | None |
| F13 | GUID | `4633458b…` (G003) | Built-in role definition *Key Vault Secrets User* | `bootstrap/ci-dev-role-condition.txt`, `bootstrap/terraform-dev-role-assignment-condition.txt` | yes | None |
| F14 | GUID | `7f951dda…` (G004) | Built-in role definition *AcrPull* | same as F13 | yes | None |
| F15 | GUID | `00000000…` (G007) | Nil GUID | `scripts/l9/export.sh`, `scripts/m5/m5-rebuild.sh` (2 commits) | yes (`scripts/l9/export.sh`) | None |
| F16 | IPv4 | `10.20.x.x` (I02, I03, I04: three distinct values, prefixes /24, /26, /27) | Private (RFC 1918) | `environments/dev/network.tf`; ADR 0012; `docs/security/vulnerability-exceptions/encryption.md` | yes | None |
| F17 | IPv4 | `203.0.x.x` (I06) | Documentation (RFC 5737) | `docs/security/purple-team-report.md`, `scripts/m4/m4-replay.sh`, `scripts/m4/s1b-ci-actions.sh` | yes | None |
| F18 | IPv4 | `0.0.x.x` (I01) | unspecified address (`0.0.x.x`, all four octets zero) | `app/Dockerfile`, `docs/exit-strategy/dependency-map.md` | yes | None |
| F19 | Sensitive file | `environments/dev/image.auto.tfvars` | Versioned on purpose (ADR 0006). 3 distinct versions across 156 commits; each has one comment line and one code line `image_tag = "<40-hex SHA>"`, and no GUID, e-mail or IP | itself | yes | None |
| F20 | Sensitive file | – | No other file matching `*.tfstate*`, `*.tfvars`, `*.tfvars.json`, `evidence/`, `.env`, `*.pem`, `*.key`, `*.pfx`, `*.p12`, `*.gpg`, `.terraform/` ever existed in any of the 225 commits | – | – | None |
| F21 | Local config | `f***@epitech.eu` | `git config user.email` of the local clone (set in `~/.gitconfig`): **not** a no-reply address. Every future commit will publish it | – | – | **Medium** (ongoing) |

### Proof commands

The commands below use the mirror `$M`. `<G00n>` and `<I0n>` stand for the full value, which is only held in the temporary directory.

- **F1**: section 2; `$E/gitleaks-summary.txt`, `$E/gitleaks-findings.tsv`.
- **F2–F4**: `git -C "$M" log --all --format='%H%x09%ae%x09%an%x09%ce%x09%cn'`, grouped by address (`$E/emails-metadata.tsv`: columns `n_commits_total`, `as_author`, `as_committer`). Author names are personal data too; they are masked (`f***`, `r***`, `G***`) in the evidence. Classification rule (`scripts/l10/render.py`, `eclass`): `*@users.noreply.github.com` → GitHub no-reply; `n***@github.com` (GitHub web-flow) → technical; `noreply@`/`no-reply@`/`git@` and reserved example domains → technical/documentation; anything else → personal or professional.
- **F5**: e-mail regex over every added line (including `--cc`), commit message and tag message (`scripts/l10/extract.py`) → `$E/emails-content.tsv` has a header only. Blob cross-check: 0 blob-only addresses (`$E/consistency.txt`).
- **F6**: `$E/ipv4.tsv`, row I05. Service tags: `az network list-service-tags --location germanywestcentral` (changeNumber 244, `$E/servicetags-meta.txt`), containment tested with Python `ipaddress`. Commit: `git -C "$M" log --all --format=%h -S<I05>` → `6c5d391`. Location in `main`: line 101 of ADR 0012. The rule "no public IP in a document" comes from the L10 brief; it is not written in the repository (`grep -rniE "public ip|RFC ?5737" --include=*.md .` finds no such rule).
- **F7, F8**: `az account show` (`id`, `tenantId`), compared to the full value (`scripts/l10/classify.py`); files and commits from `$E/guids.tsv`; `main` from `git -C "$M" ls-tree -r origin/main` + content search.
- **F9**: `az ad sp show --id <G001>` → found, matched on `id` (object ID), `servicePrincipalType=Application`, `appOwnerOrganizationId` = own tenant; `az ad app show`, `az ad user show`, `az ad group show`, `az policy definition show --name`, `az policy set-definition show --name` → not found (`$E/guids.tsv`, column `az_checks`).
- **F10, F12–F14**: `az role definition list --query "[].{n:name,t:roleType,r:roleName}"` (1,010 definitions: 1,005 built-in, 5 custom), compared to the full value (`$E/guids.tsv`).
- **F11**: every check of F9 → not found; then `az rest --method get --url https://graph.microsoft.com/v1.0/directory/deletedItems/<G006>` → found, `@odata.type=#microsoft.graph.servicePrincipal`, `servicePrincipalType=ManagedIdentity`. Context: `git -C "$M" show dc0b9dba3:bootstrap/ci-dev-role-condition.txt` (the GUID follows `roleAssignments:PrincipalId ... GuidEquals`). Not in `main` tree, in `main` history (`$E/guids.tsv`, `in_main_tree=no`, `in_main_history=yes`).
- **F15**: string comparison with the all-zero nil GUID (`00000000…`) (`scripts/l10/classify.py`).
- **F16–F18**: `$E/ipv4.tsv`; ranges checked with Python `ipaddress` (the three RFC 5737 TEST-NET blocks and the three RFC 1918 blocks, as listed in `scripts/l10/render.py`).
- **F19**: `git -C "$M" rev-parse <commit>:environments/dev/image.auto.tfvars` for each of the 225 commits → 3 distinct blobs; each blob checked against `^\s*image_tag\s*=\s*"[0-9a-f]{40}"\s*$` (`$E/image-auto-tfvars-audit.txt`, `VERDICT: only image_tag = <40-hex git SHA> in every version`).
- **F20**: `git -C "$M" ls-tree -r --name-only <commit>` for each of the 225 commits, matched against the patterns (`$E/sensitive-files.tsv`: one row, `image.auto.tfvars`). In the local clone, `bootstrap/ci.auto.tfvars` exists but is not tracked (`git ls-files` → empty; `git check-ignore -v` → `.gitignore:12:*.tfvars`).
- **F21**: `git config user.email` → `f***@epitech.eu`; `git config --show-origin user.email` → `file:/home/frank/.gitconfig`. No `.mailmap` exists.

### Limitations

- IPv6 addresses, hostnames, people's names in file content, commit dates and time-zone offsets were not in scope and were not analysed.
- Gitleaks ran with its default rule set; a secret in a format no rule covers would not be detected. Undetected is not the same as absent.
- The custom role name (F10) and the service principal display name (F9) are withheld on purpose; they are readable in Azure with the commands above.
- During an ad-hoc check for G006, made outside the scan script, the full value of this GUID (a principal ID, not a secret) was printed once in the operator's terminal because a label was not masked. It is not in this report or in the evidence.

## 4. Options before publication

None of these options has been executed. Two corrections apply to every option, because they concern the repository content or future commits, not the history:

- remove the public IP from ADR 0012 line 101 (for example: "one of the Web App possible outbound addresses, in the `AppService.GermanyWestCentral` service tag");
- set the no-reply address before any new commit: `git config --global user.email "<GitHub no-reply address of F3>"` (shown under *Settings → Emails* on GitHub), and turn on *Keep my email addresses private* and *Block command line pushes that expose my email* in the GitHub e-mail settings.

### (a) Publish as is

- **Fixes**: nothing in the history. Keeps commit SHAs, PRs, reviews and links to commits.
- **Does not fix**: F2 (`f***@epitech.eu` stays in 138 commits, readable through the GitHub UI, the API and `git log`, and copied by every clone and fork); F6 stays in the history of ADR 0012 even after the correction above. F7–F11 stay public; they are identifiers, not credentials.
- **Steps**: 1. apply the two corrections above through a normal PR; 2. re-run this scan and check that the only remaining items are F2 and the history of F6; 3. accept the residual risk in writing (owner of the address); 4. change the visibility to public.

### (b) Rewrite the history of the existing repository

- **Fixes**: F2 in every rewritten commit, through a mailmap to the no-reply address; F6 in every version of ADR 0012, through a text replacement. Keeps the repository ID, so the OIDC federated credentials stay valid.
- **Does not fix**:
  - the 89 `refs/pull/*/head` refs are read-only on GitHub: a force-push does not rewrite them, and they keep pointing to the old commits, with the old e-mail and the old ADR 0012;
  - commits stay reachable by their SHA (`/commit/<sha>`, cached views, links already shared) until GitHub runs garbage collection. Purging PR refs and cached views requires a request to GitHub Support;
  - every SHA changes: the `image_tag` values (ADR 0006: tag = full commit SHA) no longer point to an existing commit; images stay in the registry under their old tags, but the tag-to-commit link is lost for past versions. Open PRs and local clones must be rebuilt.
- **Steps**:
  1. freeze merges; back up a mirror (`git clone --mirror`);
  2. in a fresh clone: `git filter-repo --mailmap mailmap.txt --replace-text replace.txt` (`mailmap.txt`: the epitech address mapped to the no-reply address; `replace.txt`: the public IP mapped to a neutral text);
  3. re-run this scan on the rewritten clone: expect only no-reply addresses and no public IP;
  4. force-push every branch (`git push --force --all`), after removing branch protection if needed;
  5. contact GitHub Support to remove the PR refs and the cached views of the old commits, and to run garbage collection;
  6. re-run this scan on a new mirror of GitHub (including `refs/pull/*`) before changing the visibility;
  7. every collaborator deletes and re-clones the repository.

### (c) Publish a new repository; the old one stays private

Two variants: the new repository receives (c1) the history rewritten as in (b), or (c2) a single initial commit of the current tree (after the two corrections above).

- **Fixes**: everything that (b) fixes, without dependence on GitHub Support: the old PR refs and commits stay in the private repository, which nobody outside can reach. (c2) also removes F7–F11 from the history; only the values still present in the tree are published.
- **Does not fix**: the values still present in the tree (F7–F10 in `main` today) stay public in both variants. Issues, PRs, reviews and Actions history are not carried over; (c2) also loses the commit history, and with it the `image_tag` to commit link.
- **OIDC impact**: the subject template of this repository uses the immutable format `repo:repsosga@<owner id>/Terracloud@<repo id>:…`. A new repository has a new `<repo id>`, so no federated credential of the CI identities matches its tokens: every Azure login from the workflows fails until the credentials are updated. `bootstrap/create-github-config.py` (section 5, *OIDC subject prefix vs federated credentials*) reports this as `DRIFT`: the prefix read from the new repository differs from `GITHUB_SUBJECT_PREFIX` in `bootstrap/create-ci-identities.py`.
- **Steps**:
  1. create the new repository (private at first) and push the rewritten history (c1) or a single commit (c2);
  2. update `GITHUB_SUBJECT_PREFIX` in `bootstrap/create-ci-identities.py` with the new repository ID, then run `bootstrap/create-ci-identities.py --create` to update the federated credentials;
  3. run `bootstrap/create-github-config.py --create` on the new repository (environments, variables, secrets, Actions settings, OIDC subject template), then the check mode until it exits with 0;
  4. run one plan workflow to prove the Azure login;
  5. re-run this scan on a mirror of the new repository;
  6. archive the old repository (it stays private), then make the new one public.

## 5. Decision (2026-12-18)

**Option (a), publish as is after corrections, is retained.**

| Finding | Decision | Status |
|---|---|---|
| F2 | Accepted by its owner: the address is no longer used and its access is being closed. It stays in the metadata of 138 commits. | Accepted (Medium, residual) |
| F21 | `git config user.email` now holds the GitHub no-reply address of F3 (`6***@users.noreply.github.com`, set in `~/.gitconfig`). Future commits no longer publish F2. | Fixed |
| F6 | ADR 0012 line 101 now reads "one of the Web App's possible outbound addresses, in the `AppService.GermanyWestCentral` service tag". The IP stays in the history of ADR 0012 (commit `6c5d3917e`). | Fixed in the tree |
| F7–F9 in documents and scripts | `docs/runbooks/l8-purple-team-execution.md` uses `<SUB>`, `<TENANT_ID>` and `<SP_OBJECT_ID>`, each with the command that returns it. `scripts/l8/create-twin.sh` resolves the tenant with `az account show --query tenantId -o tsv`; `scripts/l8/prove-equivalence.sh` and `scripts/l8/replicate-roles.sh` resolve the CI principal by its exact display name (`az ad sp list --filter "displayName eq 'app-lp-tc-ci'"`), and abort unless exactly one principal matches. | Fixed in the tree |
| F7 in `bootstrap/*.json` | Kept: the subscription ID is the `assignableScopes` of the custom roles. It is code. | Accepted (Low) |
| F7–F11 in the history | Kept: they are identifiers, not credentials, and grant no access on their own. | Accepted (Low) |

Proof on the working tree (2026-12-18, branch `chore/l10-history-scan`, before commit):

| Check | Command | Result |
|---|---|---|
| No subscription, tenant or directory-object ID under `docs/` and `scripts/l8/`, and no public IPv4 under `docs/` | `scripts/l10/scan-worktree.sh docs/ scripts/l8/` | 39 files, 0 GUID; IPv4: `0.0.x.x` (unspecified), `10.20.x.x` (private), `203.0.x.x` (RFC 5737); `RESULT: 0 blocking value(s)`, exit 0 |
| The detector finds a known value (positive control) | `scripts/l10/scan-worktree.sh bootstrap/` | `b74dd742…` classified as subscription ID in `bootstrap/terraform-*.json` (accepted above); exit 3 |
| The runtime lookups return the values they replace | `az account show --query tenantId -o tsv` and `az ad sp list --filter "displayName eq 'app-lp-tc-ci'" --query "[].id" -o tsv`, compared to the former literals without printing them | equal; the `eq` filter returns 1 principal (the prefix filter `--display-name` returns 3, which is why it is not used) |
| Scripts parse | `bash -n scripts/l8/{create-twin,prove-equivalence,replicate-roles}.sh` | OK (the scripts were not run) |
| `user.email` is the no-reply address of F3 | `git config user.email`, compared to `git log origin/main --merges -1 --format=%ae` | equal |

Remaining truncated forms, not full values: `b74dd742...` in `docs/security/rules-of-engagement.md`, `8f9e8b9f…` in `docs/security/purple-team-report.md`, `b6c89404-…` in the runbook, and the masked values of this report. They follow the masking convention and identify nothing on their own.

Before changing the visibility to public: merge this change, then re-run `scripts/l10/history-scan.sh` on a new mirror of GitHub and check that the only items left are F2 and the history of F6–F11, as accepted above. *Update 2026-12-19: done, see [section 6](#6-pre-publication-checks-and-publication-2026-12-19).*

## 6. Pre-publication checks and publication (2026-12-19)

Four evidence folders, ignored by Git and sealed (`sha256sum -c SHA256SUMS` → OK for each, checked on 2026-12-19). Values are masked with the rules at the top of this report.

| Folder | Content |
|---|---|
| `evidence/history-scan-report-20261219T043940Z/` (`$E2`) | New history scan, same tools as sections 1–3 |
| `evidence/prepublication-20261219T043940Z/` (`$P`) | Actions settings, artifacts, logs of every run |
| `evidence/prepublication-text-20261219T154054Z/` (`$T`) | Texts of PRs and issues |
| `evidence/publication-20261219T200026Z/` (`$G`) | Settings after publication: read-only `gh api` calls, `$G/settings.txt` |

### 6.1 History scan: nothing new

Re-run on a new mirror of GitHub (`$E2/coverage.txt`, scan 2026-12-19T04:39:45Z, `main` = `ad9794e`): 153 refs, 59 branches, 0 tags, 93 PR refs, 235 commits (144 non-merge, 91 merge), 0 commit reachable only from PR refs, 0 non-empty `--cc` merge.

- gitleaks: 139 commits scanned, merges (182 patch lines) and messages (815 lines): **no leaks found** in all three passes (`$E2/gitleaks-summary.txt`).
- GUIDs: same values and classifications as on 2026-12-17 (`diff` of the masked value and classification columns of `guids.tsv`: identical).
- E-mails in metadata: the same three addresses; `f***@epitech.eu` is still in 138 commits, no new commit carries it (F2, F21). E-mails in content: one new row, `n***@github.com` (technical, GitHub web-flow), in `scripts/l10/render.py`.
- IPv4: seven new rows, all from `scripts/l10/` (`render.py`, `scan-worktree.sh`, PR #93): private (RFC 1918), shared (RFC 6598), documentation (RFC 5737) and unspecified ranges, used by the classifier. The only public address is still `51.116.x.x` (F6, in the history of ADR 0012).
- Sensitive files: unchanged (`image.auto.tfvars` only, `VERDICT: only image_tag = <40-hex git SHA> in every version`).

No finding was added to section 3.

### 6.2 Logs of the 180 Actions runs

Proof: `$P/04-summary.txt`, `$P/05-notes.txt`, tools in `$P/tools/`.

| Item | Result |
|---|---|
| Runs, log files | 180 runs, 380 log files. Run `47900743146` (cancelled) returns HTTP 404 on its logs: it has no job (`total_count 0`), so no log ever existed |
| gitleaks | 131 findings, rule `generic-api-key` only, **all false positives**: 128 are the 40-hex commit SHA used as the image tag (`git cat-file -t` → `commit`), 3 are the first 33 hex characters of the run's `head_sha` cut in the Trivy table (`$P/05-gitleaks-steps.tsv`); 0 untriaged |
| GUIDs | 1,003 distinct. Identifying ones (`$P/04-guids-identifying.tsv`): `c9686a16…` (appId of the plan app, a GitHub variable, not a secret), `8f9e8b9f…` (F9), `b6c89404…` (F11), `31d0603c…` (clientId of a user-assigned identity). 998 unresolved by the read-only `az`/`gh` lookups. No subscription ID or tenant ID (both are repository secrets, masked `***` by GitHub) |
| E-mails | 0 |
| IPv4 | 123: 118 in Azure service tags, 3 private, 1 documentation, and **1 personal public IP**, `176.191.x.x/32`, in run `39292419959` (*Terraform Dev - Apply*, 2026-10-19), job `terraform-dev`, step `terraform plan`, as a removed `scm_ip_restriction` of the web app |

`$P/05-unknown-public-ip.tsv` is empty because of a tool defect (it skipped the per-job files); the address was located by a targeted pass, recorded in `$P/05-notes.txt`.

**Run 39292419959: logs deleted, deletion verified.** `gh api -i repos/repsosga/Terracloud/actions/runs/39292419959/logs` → `HTTP/2.0 404 Not Found` (`$G/settings.txt`). The run's summary was checked: its only job's check run has an empty output (`gh api repos/repsosga/Terracloud/check-runs/118196215769`: `summary_len 0`, `text_len 0`). Its 2 annotations (Node.js 20 deprecation, runner label) contain no IPv4 address, and the workflow at the run's commit never writes to `GITHUB_STEP_SUMMARY`. Nothing to remove.

### 6.3 Artifacts

0 artifact (`gh api repos/repsosga/Terracloud/actions/artifacts --jq .total_count` → `0`; `$P/03-artifacts.json`, and again in `$G/settings.txt`).

### 6.4 Texts of PRs and issues

Proof: `$T/summary.txt`, `$T/notes.txt`. Scanned: 93 PR titles, 62 PR bodies (31 are empty), 1 issue title and body; 0 issue comment, 0 PR review comment, 0 review, 0 commit comment, 0 release; no wiki (`has_wiki=false`), no discussions. gitleaks: 0 findings. GUIDs 0, e-mails 0, IPv4 7, all **None** (RFC 1918 addresses already in `environments/dev/network.tf`, F16). `$T/above-none.tsv` holds its header only: **nothing above None**. Out of scope of that pass: Projects, labels, milestones, and the edit history of PR and issue texts.

### 6.5 Publication

The visibility reads `private` in `$T/summary.txt` (pass started 2026-12-19T15:40:54Z) and `public` in `$G/settings.txt` (2026-12-19T20:00:26Z):

```bash
gh api repos/repsosga/Terracloud --jq '{visibility, private}'
# {"private":false,"visibility":"public"}
```

The repository events show a PublicEvent at creation (2026-08-15); the date it was made private is not available from the API (`gh api repos/repsosga/Terracloud/events --paginate --jq '.[] | select(.type=="PublicEvent") | .created_at'` → `2026-08-15T21:42:41Z`, equal to the repository's `created_at`).

The owner states that the repository was made private before the first push, and that no branch was deleted and no history was force-pushed since. This statement cannot be proven from the API. It is consistent with the scan: no commit is reachable only from pull request refs, and every ref holds the full history (`evidence/history-roots-20261219T221647Z/roots.txt`, sealed: on a new mirror of GitHub, 152 refs, 235 commits, 0 reachable only from pull request refs, one root commit `18a1a38fc`, an ancestor of every ref by `git merge-base --is-ancestor`).

### 6.6 Settings in place after publication

Each row was read on 2026-12-19T20:00Z (`$G/settings.txt`).

| Setting | Value | Verification command |
|---|---|---|
| Approval of workflows from forks | `all_external_contributors` (the endpoint returned HTTP 422 while the repository was private, `$P/02-actions-settings.txt`) | `gh api repos/repsosga/Terracloud/actions/permissions/fork-pr-contributor-approval` |
| Ruleset `Protect Main` | `active` on `~DEFAULT_BRANCH`, no bypass actor; rules `deletion`, `non_fast_forward`, `pull_request` with `required_approving_review_count: 0`; no `required_status_checks` rule | `gh api repos/repsosga/Terracloud/rulesets/22121972` and `gh api repos/repsosga/Terracloud/rules/branches/main --jq '[.[].type]'` |
| Environment `Plan reviewer` | `required_reviewers`: one reviewer, the single maintainer (the only collaborator, role `admin`), `prevent_self_review: false`; `branch_policy`: protected branches only; `can_admins_bypass: true` | `gh api repos/repsosga/Terracloud/environments` and `gh api repos/repsosga/Terracloud/collaborators` |
| Environment `governance` | `branch_policy` only, limited to the branch `main`; no required reviewer; `can_admins_bypass: true` | `gh api repos/repsosga/Terracloud/environments/governance/deployment-branch-policies` |
| Secret scanning, push protection | both `enabled`; 0 alert | `gh api repos/repsosga/Terracloud --jq .security_and_analysis` and `gh api repos/repsosga/Terracloud/secret-scanning/alerts --jq length` |

Not changed: `allowed_actions: all`, `sha_pinning_required: false` (backlog, CI/CD). The environment `AZURE` still has no protection rule; it is used by no workflow (backlog, *Later phases*). The ruleset was created on 2026-09-02 (`created_at`); the API does not show when each environment rule was added, so only the state at 20:00Z is proven here.

Consequence: a deployment through `Plan reviewer` waits for a human approval that is recorded in the run history, but the only approver is also the only author of the changes (93 PRs, 1 distinct author, `$T/notes.txt`). With one maintainer, this is a deliberate, traced pause, not a four-eyes control. No status check is required, because the three PR workflows filter on paths ([backlog](../backlog.md#cicd)).
