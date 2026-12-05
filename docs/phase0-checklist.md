# Phase 0 Checklist — ปิด loop GitOps ให้ครบ

## ✅ ทำใน repo แล้ว (commit + push เพื่อมีผล)

| รายการ | ไฟล์ | สถานะ |
|---|---|---|
| เปิด automated sync (prune + selfHeal) | `k8s/argocd-app.yaml` | ✅ |
| แก้ `writeBackTarget` → `kustomization:k8s` | `argocd/image-updater.yaml` | ✅ |
| เพิ่ม `k8s/**`, `argocd/**` ใน paths filter | `.github/workflows/build-and-push.yml` | ✅ |
| เพิ่ม `concurrency` + `timeout-minutes` ทุก job | `.github/workflows/build-and-push.yml` | ✅ |
| CODEOWNERS | `.github/CODEOWNERS` | ✅ |

## ⬜ งานฝั่ง GitHub (Settings) — ทำเองจากเบราว์เซอร์

### 1. Branch protection บน `main`
Settings → Branches → Add branch protection rule:
- ✅ Require a pull request before merging — **ระวัง:** ถ้าเปิดข้อนี้ bot ที่ push ด้วย `GITHUB_TOKEN` จะถูกบล็อก → merge-to-main job จะ fail ต้องเพิ่ม `github-actions[bot]` เข้า bypass list หรือใช้ PAT แทน
- ✅ Require status checks to pass → เลือก **Gitleaks Secret Scan** และ **Build and push image**
- ✅ Require branches to be up to date before merging (เลือกได้)
- ❌ Allow deletions / ❌ Allow force pushes

### 2. GHCR package visibility
- ไปที่ `github.com/users/traipoap/packages` → package → Package settings → Change visibility
- **แนะนำ: Public** — image เป็น demo app ไม่ secret และทำให้ image-updater list tags ได้โดยไม่ต้องมี credentials
- ถ้าเลือก Private ต้องทำข้อ 3

### 3. Registry credentials ให้ image-updater (เฉพาะกรณี Private)
```bash
# สร้าง PAT แบบ fine-grained: read-only สำหรับ packages ของ repo นี้
kubectl create secret docker-registry ghcr-creds -n argocd \
  --docker-server=ghcr.io \
  --docker-username=traipoap \
  --docker-password=<PAT>
```
แล้วอ้างอิง secret นี้ในการ config ของ argocd-image-updater controller (ดู docs ตามเวอร์ชันที่ลง — คีย์ `registries` ใน ConfigMap `argocd-image-updater-config`)

### 4. ตรวจสอบ image-updater controller ทำงานจริง
```bash
kubectl get pods -n argocd | grep image-updater
kubectl logs -n argocd deploy/argocd-image-updater --tail=50   # หา error write-back
kubectl get secret ssh-git-creds -n argocd                     # secret ที่ writeBackConfig อ้างถึง
kubectl apply --dry-run=server -f argocd/image-updater.yaml     # validate schema (commonUpdateSettings ระดับ spec)
```
ถ้า controller เป็นเวอร์ชันใหม่ (v0.16+) ที่ retire kind `ImageUpdater` แล้ว → ต้องย้ายไป `ImageUpdateStrategy`

## 🧪 End-to-end test หลัง push

1. แก้อะไรก็ได้ใน `app/` → commit → push `develop`
2. Actions run: gitleaks ✅ → merge-to-main ✅ → build ✅
3. เช็ค merge commit ปรากฏบน `main`
4. เช็ค tag ใหม่ (`git rev-parse --short=7` ของ commit บน main) ปรากฏใน GHCR packages
5. image-updater เขียน `k8s/kustomization.yaml` กลับ (ดู commit ใหม่ใน repo, branch main)
6. Argo CD sync อัตโนมัติ → `kubectl get pods -n ai-devops` เห็น pod ใหม่ใช้ image tag ตรงกับ GHCR
