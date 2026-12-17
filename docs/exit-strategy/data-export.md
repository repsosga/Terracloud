# TerraCloud data export

- Status: accepted (L9 MUST 3 — real export of the data and of the secret inventory, verified)
- Date of the export: 2026-12-15
- Script: `scripts/l9/export.sh` — evidence: `evidence/l9-export-20261215T223436Z` (outside the repository, sealed)

## 1. What was exported, and how completeness was proven

| Data | Content | Format | Proof of completeness |
|---|---|---|---|
| Application images | 4 tags of `terracloud-api`: 4 manifests, 35 blobs, 137 MB | OCI image layout (`skopeo copy --all --preserve-digests`), tar archive | Digest of each tag equal to the registry's; every blob referenced by every manifest present with the right SHA-256 (0 missing, 0 corrupt) |
| Terraform states | `bootstrap` (serial 5, 12 resources), `environments/dev` (serial 98, 24 resources), governance (serial 14, 18 resources) | Terraform state JSON | Valid state (version, serial, lineage); Content-MD5 equal to the blob's for all three |
| Log Analytics | 8 tables over a fixed 30-day window (3,921 rows) | JSON | Row count of each table equal to a `count` query over the same window |
| Secret inventory | 1 secret: `app-demo-secret` (one version) | Exact value | Read through the Key Vault API with a break-glass access (section 3) |

States, logs and the secret are packed into one archive encrypted with a passphrase (GPG, AES-256): the states hold `sensitive` values in clear text, the logs hold personal data (Key Vault caller identities). The archive was decrypted again right after its creation and checked file by file against its manifest. The image archive is not encrypted: the images contain no secret by design.

The Key Vault backup format was deliberately not used: it can only be restored into a key vault of the same subscription and the same Azure geography, so it is not an exit format.

## 2. How to restore, outside Azure or into a rebuilt platform

| Data | Restoration |
|---|---|
| Archive | `gpg --decrypt export.tar.gz.gpg \| tar -xz -C <dir>` (passphrase kept in the administrator's password manager) |
| Images | `scripts/m5/push-oci-layout.py images-oci <registry> <repository>`: pushes every blob and every manifest byte for byte through the registry HTTP API, so the digests are those of the export. Not `skopeo copy oci:…`: skopeo refuses to read back this layout (section 4). Proven during M5 on 2026-12-17 |
| Secret | `az keyvault secret set --vault-name <vault> -n app-demo-secret --file secrets/app-demo-secret --encoding utf-8`, or the equivalent command of any secret manager. Proven during M5 on 2026-12-17 |
| States | Specification of what existed. Pushed into a new backend (`terraform state push`) only when the resources they describe still exist; otherwise the rebuild creates new state |
| Logs | Plain JSON, readable by any tool |

## 3. Break-glass accesses used, and their closure

| Access | Why | Closure, verified at the end of the script |
|---|---|---|
| Temporary `Storage Blob Data Reader` at subscription scope | The administrator has no data role on the governance state container | Removed; assigned at subscription scope because the state resource group is locked, which would block the revocation |
| Temporary `Key Vault Secrets User` at the scope of the dev resource group | The administrator has no data role on the vault | Removed; assigned above the vault because the vault carries its own lock |
| Vault public network access, for the administrator's IP only | The vault is reachable through its private endpoint only | Open from 22:36:17 to 22:36:22 UTC (5 seconds); network configuration compared with the one captured before: identical, so Terraform sees no drift |

Before acting, the script checks that the scopes it uses are not locked themselves.

## 4. Findings

- **A digest check does not prove completeness.** The first attempt used `docker save` through Docker Desktop from WSL: the archive held the four image manifests, with digests equal to the registry's, but no layer (20 KB instead of 131 MB). The check only proved the images were the right ones, not that they were restorable. The completeness check now walks every manifest and hashes every blob.
- **Complete is not restorable.** The image layout was written by `skopeo copy --preserve-digests`, which kept the Docker v2 manifests byte for byte inside an OCI layout; skopeo's own `oci:` transport then refused to read them back (unsupported manifest media type). The completeness check could not see it: it proved every blob was present, not that a tool could push them back. Found during M5 (2026-12-17); the images are restored through the registry HTTP API instead.
- **The vault carries its own `CanNotDelete` lock**, restored by hand on 2026-12-08 after the F7 incident and rebuilt by no versioned file. On the first attempt it blocked the revocation of the temporary role; the role was removed by lifting the lock for 7 seconds and recreating it identically (`scripts/l9/remove-vault-break-glass-role.sh`, `evidence/l9-vault-role-removal-20261215T221755Z`).
- **A failed revocation must not discard an export already read.** On the first attempt, the revocation failure stopped the script before the archive was written. Revocation failures are now reported as alerts, checked again at exit, and the export is still packaged.
- **The export is a single copy on the administrator's workstation.** A copy outside Azure and outside this workstation is part of the exit strategy (L9 MUST 5).

## 5. Detection of the break-glass accesses

Measured with `scripts/l9/detection-delays.py` over the whole session (2026-12-15, 21:45 to 23:29 UTC), which reads the real condition of every Activity Log alert rule and pairs each matching event with the first alert of that rule fired after it. Evidence: `evidence/detection-delays-20261215T232956Z`.

| Rule | Events | Detected | Time to detect |
|---|---|---|---|
| `rbac-write` (role assignment created) | 4 | 4 | 2 min 10 s to 5 min 55 s |
| `rbac-delete` (role assignment deleted) | 4 | 4 | 3 min 28 s to 6 min 57 s |
| `kv-001` (vault configuration changed) | 8 | 8 | 3 min 32 s to 5 min 48 s |
| `lock-delete` (lock deleted) | 1 | 1 | 6 min 59 s |
| **Total** | **17** | **17** | **2 min 10 s to 6 min 59 s** |

Every break-glass action was detected, including those of the failed first attempt. The delays match the batching already observed in T6 and M4: alerts fire in batches about every five minutes. The revocation refused with `ScopeLocked` raised no alert: the rules only match `Succeeded` operations.

**Detection gap found:** the recreation of the vault lock (`Microsoft.Authorization/locks/write`, 22:18:03) is covered by no rule. An alert therefore reports the lock deletion, but nothing reports that a lock was created or changed; added to the backlog.