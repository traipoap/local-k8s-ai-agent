# CI/CD Pipeline — Design & Optimizations

This document explains how `.github/workflows/build-and-push.yml` works **by design**:
what runs for which change, why each optimization exists, and the failure modes it
prevents. Read it before editing the workflow — most "obvious simplifications"
reintroduce a bug that is already guarded against.

## 1. What runs when (quick reference)

| Trigger | Jobs that run | Result |
|---|---|---|
| PR (same repo) | `changes`, `gitleaks`, + `test`/`audit`/`sonar` **only if `app/` changed** | Checks only — never builds or merges |
| PR (dependabot / fork) | `changes` only (all gates guarded) | Read-only token can't use secrets, so skip instead of fail |
| Push to `develop` — `app/` changed | `changes`, `gitleaks`, `test`, `audit`, `sonar`, `merge`, `build`, `sign` | Full pipeline → new image → deploy |
| Push to `develop` — only `k8s/`/`argocd/`/`docs/` | `changes`, `gitleaks`, `merge` | **Manifests reach `main`; ArgoCD auto-syncs them. No rebuild, no pod restart.** |
| Push to `main` (human hotfix) | full pipeline + `build` | Emergency path, always builds |
| `workflow_dispatch` (manual) | full pipeline + `build` | Force-build escape hatch |
| image-updater write-back commit | `changes` only (everything else skipped) | **No-op by design — this is what prevents the infinite build loop** |

## 2. Architecture

```mermaid
flowchart TD
    PR["PR to develop/main"] --> CH
    DEV["push develop (paths match)"] --> CH
    MAIN["push main (hotfix)"] --> CH
    DISP["workflow_dispatch"] --> CH
    IU["image-updater write-back<br/>(k8s/kustomization.yaml tag bump)"] --> CH

    CH["changes<br/>scope detection:<br/>code_changed / image_changed"] --> GL["gitleaks<br/>(always-on gate)"]
    CH -->|"app/ changed"| GATES["test + audit + sonar"]
    GL --> MG
    GATES --> MG["merge develop → main<br/>(records full merge SHA)"]
    MG -->|"image_changed = true"| BD["build<br/>checkout EXACT SHA → build → Trivy gate<br/>→ SARIF upload → push GHCR"]
    MG -->|"image_changed = false (manifest-only)"| ARGO["ArgoCD auto-syncs<br/>k8s/ from main ✅"]
    BD --> SG["sign (cosign keyless,<br/>by digest)"]
    SG --> GHCR[("GHCR")]
    GHCR --> IU2["ArgoCD Image-Updater<br/>newest-build + allowTags regex<br/>writes newTag into k8s/kustomization.yaml"]
    IU2 --> ARGO
    IU2 -. "write-back commit on main" .-> IU
```

## 3. Design decisions and the bugs they prevent

### 3.1 Scope detection (`changes` job)

A tiny first job diffs the incoming change against its base (`origin/main...HEAD`
for pushes, base branch for PRs) and classifies it:

- `code_changed` — anything under `app/` → pytest, ruff, pip-audit, SonarQube
- `image_changed` — `app/` **or** `Dockerfile` → Docker build/scan/push/sign

**Why:** the image is built from `app/ + Dockerfile` only. Manifests, docs, argocd
config, and policy files do not change the image. Before this, a one-line manifest
edit paid for a full test suite + a rebuild of a byte-identical image + a new tag —
which also made the Image-Updater bump the tag and **restart pods for nothing**.

**Rule of thumb:** pay for checks proportionally to what changed; gitleaks stays the
always-on gate because a secret can hide in *any* file.

**Note:** in GitHub Actions a needed job that was *skipped* auto-skips the
dependent job **by default**. The merge job therefore opts out with `always()`
and then explicitly allows each gate to be `success` *or* `skipped` (manifest-only
runs) — a *failed* gate still blocks the merge. The build job uses the same
`always() + (success || skipped)` pattern.

### 3.2 Merge, then build at the exact SHA

`merge-to-main` records the **full** merge SHA; `build` checks out that exact commit
(or `github.sha` for main hotfixes) instead of `ref: main`:

```
tag = first 7 chars of the exact commit that was checked out
```

(`workflow_dispatch` has neither a merge SHA nor a pushed SHA — it checks out the
current HEAD of `main`.)

**Why:** checking out a moving branch while tagging an older SHA is a race — with
interleaved pushes the image could carry a *different commit's* code than its tag
claims. Exact-SHA checkout makes tag ↔ content divergence impossible.

### 3.3 One build per change (no double build)

Merging to `main` itself triggers the workflow (push to `main`). The build `if`
therefore excludes pushes made by `github-actions[bot]` — the develop run already
built and pushed that exact content. Without this, every merge would build, scan,
push, and cosign-sign the same image **twice** (and the two runs don't share a
concurrency group, so they race).

### 3.4 Image-Updater loop guard

The CD loop ends with the ArgoCD Image-Updater committing a new tag to
`k8s/kustomization.yaml` on **`main`**. Since `k8s/**` is a trigger path, that
commit would start a run — and if that run built again, it would mint yet another
tag, which the updater would pick up again → **infinite build loop**.

Every job therefore recognizes updater write-backs and skips:

```
startsWith(message, 'image-updater')  ||
author.name == 'image-updater'        ||
contains(message, 'automatic update of')
```

(multiple signals on purpose — don't rely on a single commit-message format that
the upstream project can change)

### 3.5 Concurrency

```yaml
concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
```

Rapid pushes to the same branch serialize (no two runs racing on `main`); PR
re-pushes cancel the older run (no wasted minutes).

### 3.6 Trivy gate — exact semantics

| Setting | Value | Meaning |
|---|---|---|
| `severity` | `HIGH,CRITICAL` | gate threshold |
| `ignore-unfixed` | `true` | CVEs already fixed upstream don't block |
| `vuln-type` | `os,library` | gate only OS + language-package CVEs (not secrets/misconfigs) |
| `version` | `v0.77.0` | pinned scanner → reproducible results across runs |
| `exit-code` | `1` | fail the build on findings |
| **`limit-severities-for-sarif`** | **`true`** | ⚠️ **keep true** |

⚠️ **Do not set `limit-severities-for-sarif: false` to "see all CVEs in the
Security tab."** It broadens the gate scan to *all* severities, so the build fails
on harmless LOW/MEDIUM findings. The SARIF (and therefore the Security tab) contains
exactly the HIGH/CRITICAL set that gates the release — which is what you want to
see there. If a clean image shows no alerts, that is correct.

The SARIF is uploaded with `if: always()` so findings are visible in the Security
tab even when the gate fails; `success()` on the push step guarantees a failed
scan never publishes an image. Three supporting steps (each keyed on the SARIF
file existing):

- **Validate & normalize** — `jq 'del(.runs[].automationDetails.id)'`: GitHub
  rejects SARIF that still carries Trivy's `automationDetails` fields.
- **Summarize SARIF findings** — prints the result count + CVE list of the exact
  file being uploaded, so the job log always shows what the Security tab should
  display (and says so loudly if the SARIF is unexpectedly empty).
- **Print vulnerability table** — an informational Trivy re-scan (warm cache)
  rendering the blocking findings as a readable table. It deliberately has **no**
  `exit-code`, so it can never fail the run by itself.

### 3.7 Cosign (keyless OIDC) — and why the sign job has its own login

- `sign` runs on a **fresh runner** — the build job's `docker login` does not carry
  over. Keyless signing still needs registry credentials to *upload the signature
  manifest*, so the sign job does its own `docker login` and declares
  `packages: write`.
- Signing is done **by digest**, not by tag — cosign warns that tag-based signing
  can sign a different image than intended. The digest comes from
  `docker inspect` → `RepoDigests`, captured **after** the push (the registry
  assigns it) and passed to `sign` as the `digest_ref` output of the build job.
- `id-token: write` is what enables keyless Fulcio OIDC; cosign itself is pinned
  (`sigstore/cosign-installer@v4.1.4`).
- `sign` needs `build` **without** `always()` — a skipped build auto-skips the
  signing, which is exactly what we want (no signature without a new image).

## 4. The ArgoCD Image-Updater CD loop

`argocd/image-updater.yaml`:

- `updateStrategy: newest-build` — picks the most recently *built* image (works
  with SHA tags; no semver needed)
- `allowTags: "regexp:^[0-9a-f]{7,40}$"` — accepts exactly our 7-hex SHA tags and
  rejects legacy tags like `v3`/`latest`
- `writeBackConfig` → writes the new tag into `kustomization:k8s` (i.e.
  `k8s/kustomization.yaml`'s `images` entry) and commits to `main`
- `manifestTargets.kustomize.name` **must match the kustomization's
  `metadata.name`** — `k8s/kustomization.yaml` declares it deliberately

```
new image on GHCR
  → updater (every ~5 min) rewrites k8s/kustomization.yaml newTag
  → commit on main  (skipped by the pipeline — §3.4)
  → ArgoCD app (path: k8s, targetRevision: main, auto-sync + selfHeal) deploys
```

If the GHCR image is ever made **private**, the updater needs
`commonUpdateSettings.pullSecret` (secret in the `argocd` namespace) to list tags.

## 5. Operations cheat-sheet

| I want to… | Do this |
|---|---|
| Force a build now | Actions → workflow → **Run workflow** (dispatch = full scope) |
| Hotfix `main` directly | Push to `main` (full pipeline + build, no merge) |
| Let a specific CVE pass | add it to `.trivyignore` with a reason — don't lower `severity` |
| See what's gating a red build | job log → `Print vulnerability table` step (informational, no exit code) |
| Check uploaded findings | Security → Code scanning, or the `Upload Trivy results…` check run |
| See the classified scope of a run | `changes` job log → "Changed paths" |

## 6. Disabled jobs — how to re-enable

Both are parked with `if: false` on purpose. When re-enabling — follow the
checklist exactly, a missing `success || skipped` clause reproduces the
"skipped gate auto-skips the merge" bug:

**`iac-and-k8s-check`** (Dockerfile + Kustomize Trivy config scan)
1. Remove `if: false`
2. Add `needs: [changes]` and gate with `needs.changes.outputs.image_changed == 'true'`
   (it scans `Dockerfile` + `k8s/`; manifest-only runs will *skip* it)
3. Add to `merge-to-main.needs` **and** add to its `if`:
   `(needs.iac-and-k8s-check.result == 'success' || needs.iac-and-k8s-check.result == 'skipped')`
4. Add to `build.needs` **and** add `needs.iac-and-k8s-check.result == 'success'`
   to the build `if` (strict — the build only runs when `image_changed = true`,
   so the job must have actually run and passed)

**`policy`** (conftest policy-as-code, currently `--on-fail warn`)
1. Remove `if: false`
2. Flip `--on-fail warn` → `--on-fail fail` once the existing findings (e.g. ollama
   `:latest` tag) are addressed
3. It evaluates `k8s/` manifests, which the `changes` job does not classify
   separately — either run it unconditionally (with the standard updater/PR
   guards), or add a `manifest_changed` output to `changes` and gate on that
4. Wire it into `merge-to-main` and `build` exactly like `iac-and-k8s-check` above

## 7. Change-trigger paths

`push` fires only for (see `on.push.paths`): `app/**`, `argocd/**`, `k8s/**`,
`policy/**`, `Dockerfile`, and this workflow file. `pull_request` has no path
filter (checks apply to every PR). `workflow_dispatch` is always available.

---
*Companion docs: `README.md` (setup + GitOps workflow) · `argocd/image-updater.yaml` ·
`k8s/kustomization.yaml` · `.github/workflows/build-and-push.yml`*
