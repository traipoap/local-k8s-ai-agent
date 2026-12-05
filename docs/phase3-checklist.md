# Phase 3 Checklist — Delivery Gates & Progressive Delivery

## ✅ ทำใน repo แล้ว

| รายการ | ไฟล์ | หมายเหตุ |
|---|---|---|
| Rego policies (4 ข้อ: privileged, latest tag, resource limits, non-root) | `policy/k8s.rego` | WARN mode ก่อน — ดูข้อควรระวังด้านล่าง |
| `policy` job ใน CI (conftest + kubectl kustomize render) | `.github/workflows/build-and-push.yml` | ติดตั้ง conftest ผ่าน `go install @latest` (ไม่ต้องเดาเวอร์ชัน) |
| `policy/**` ใน paths filter | `.github/workflows/build-and-push.yml` | แก้ rego แล้ว CI รัน policy job ทันที |

## ⬜ งานฝั่ง GitHub (Settings/UI)

### 1. Environment protection (delivery gate จริง)
Settings → Environments → New environment `production` → Required reviewers เพิ่มตัวเอง
- ยังไม่มีผลอะไรจนกว่าจะ setting ใน UI — workflow ยังไม่ได้อ้าง environment (ตั้งใจ: homelab auto-CD ไม่ควรติด approval ทุกครั้ง)
- ถ้าอยาก gate: เพิ่ม `environment: production` ใน job `merge-to-main`

### 2. flip conftest เป็น FAIL mode
หลังแก้ findings ทั้งหมด ( ollama `:latest` tag, ollama ไม่มี securityContext ):
1. เปลี่ยน `--on-fail warn` → `--on-fail fail` ใน policy job
2. เพิ่ม `policy` ใน `needs` ของ `merge-to-main` และ `build`

## ⬜ งานฝั่ง cluster (ต้องติดตั้ง controller ก่อน)

### 3. Kyverno verifyImages (signature enforcement ที่แท้จริง)
- image ที่ sign ด้วย cosign (Phase 1) จะถูก **บล็อกตอน admission** ถ้าไม่ผ่าน policy
- ต้องติดตั้ง Kyverno ก่อน: `helm install kyverno kyverno/kyverno -n kyverno --create-namespace`
- policy ตัวอย่าง: verifyImages ด้วย certificate identity `https://github.com/traipoap/local-k8s-ai-agent/...` + issuer `https://token.actions.githubusercontent.com`
- ทำเมื่อพร้อม — ยังไม่ใส่ใน kustomization (จะ apply ไม่ผ่านถ้าไม่มี CRD)

### 4. Argo Rollouts canary —ข้ามไว้ก่อน (มีเหตุผล)
- ต้องติดตั้ง rollouts-controller ใน cluster ก่อน
- app นี้ replicas=1, cluster เดียว, มี Istio gateway อยู่แล้ว — canary มี value ต่ำมากสำหรับ homelab
- ค่อยทำเมื่อมี multi-cluster / จริงจังเรื่อง progressive delivery

### 5. Alert เมื่อ sync fail (observability)
- Argo CD notifications controller + secret (Slack/Telegram/email) — ทำเมื่อมี channel จริง
-ขั้นต่ำตอนนี้: ดูผ่าน `argocd app get local-k8s-ai-agent` หรือ UI

## ⚠️ ข้อควรระวังของ policy job (รันครั้งแรกบน CI)
1. **conftest default query** — เขียน policy ด้วย `deny` rule ใน `package main` (รูปแบบมาตรฐาน) ถ้า conftest เวอร์ชันที่ CI ติดตั้งมี default query ไม่ตรง จะไม่เห็น findings → เช็ค log first run
2. **`--on-fail warn` flag** — ถ้าเวอร์ชัน conftest ที่ CI ติดตั้งไม่มี flag นี้ job จะ fail ทันที → ลบออกหรือเปลี่ยนเป็น default (fail) ได้ทันที
3. **findings ที่ expected**: ollama ใช้ `:latest` + ไม่มี securityContext → policy ข้อ 2, 4 จะ warn (ตั้งใจให้เห็น — ตัดสินใจเองว่าจะ harden ollama หรือรับไว้)
4. Rego เขียนด้วย future keywords (`contains`, `if`) → parse ได้ทุกเวอร์ชัน OPA
