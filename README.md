# agentgateway, vLLM Semantic Router and Valkey Self-Hosted Setup (`garvik.dev`)

A complete, 100% open-source reference stack for deploying **[agentgateway](https://github.com/agentgateway/agentgateway)** with **[vLLM Semantic Router](https://github.com/vllm-project/semantic-router)** (`extProc`) and **[Valkey](https://valkey.io/)** (`valkey-bundle` with `valkey-search`, BSD-3-Clause) — no proprietary routing APIs or SaaS lock-in.

This is the hands-on companion repository for the **[garvik.dev](https://www.garvik.dev)** series on self-hosting open-source AI gateway infrastructure.

**[agentgateway](https://github.com/agentgateway/agentgateway)** with
**[vLLM Semantic Router](https://github.com/vllm-project/semantic-router)** (`extProc`) and
**[Valkey](https://valkey.io/)** (`valkey-bundle` with `valkey-search`, BSD-3-Clause).

All three containers share a single network namespace and talk over `localhost` — the exact same config files run
locally via **Docker Compose**, on **Google Cloud Run** (multi-container), or on **Kubernetes** (native sidecars).

## Companion Guides

- **Part 1 — Architecture:** [Three-Plane agentgateway Architecture](https://www.garvik.dev/library/agentgateway/agw-architecture)
- **Part 2 — Enterprise Blueprint:** [Enterprise Blueprint: Routing, 4-Tier Caching & A2A](https://www.garvik.dev/library/agentgateway/agw-inpractice)
- **Part 3 — Deployment Guide:** [Self-Hosted Sidecar Setup](https://www.garvik.dev/library/agentgateway/agw-sidecar-setup)
- **Companion — Mental Model:** [Agent Harness vs. AI Gateway](https://www.garvik.dev/library/agentgateway/agent-harness-architecture)

---

## Architecture at a Glance

```text
Client (curl / app / agent harness)
  POST /v1/chat/completions
  model: chat-router | agent-router
  headers: x-entitlement-tier, x-request-id, [Authorization]
                                 │
┌────────────────────────────────┼──────────────────────────────────────────┐
│ Shared Network Namespace       ▼                                          │
│  [1] agentgateway :8080 (ingress)                                         │
│      • CEL authz (fail-closed tier gate before classifier/LLM spend)      │
│      • extProc gRPC ───────────────────┐ localhost:50051                  │
│      • llm.models[] → Vertex AI / etc. │                                  │
│                                        ▼                                  │
│                          [2] vLLM Semantic Router :50051                  │
│                              • jailbreak (Vela-2.0-0.8B) & PII blocks     │
│                              • intent + ML complexity routing             │
│                              • rewrites `model` to target name            │
│                              • semantic cache ──────────┐ localhost:6379  │
│                                                         ▼                 │
│                                           [3] Valkey bundle :6379         │
│                                               • valkey-search (HNSW/768d) │
└───────────────────────────────────────────────────────────────────────────┘
```

**Startup order (enforced on every platform):** `valkey` → `semantic-router` → `agentgateway`.

## Pinned Versions

| Component              | Version        | Role                                                                                                     |
| ---------------------- | -------------- | -------------------------------------------------------------------------------------------------------- |
| `agentgateway`         | `v1.8.1`       | Stateless AI gateway & data plane (ingress on `:8080`)                                                   |
| `vllm-sr`              | `v0.5.0`       | Decision & guardrail sidecar on `:50051` (pre-baked `Vela-1.0-Encoder-307M-Embedding` + `Vela-2.0-0.8B`) |
| `valkey/valkey-bundle` | `9.2.2-alpine` | In-memory vector cache on `:6379` (ships `valkey-search 1.3.0`, BSD-3-Clause)                            |

## Repository Layout

```text
.
├── docker-compose.yml                        # Local fast path (shared pause net namespace)
├── Makefile                                  # Shortcuts: up, down, logs, verify, bench, valkey-info, validate
├── .env.example                              # Template for local env vars (copy to .env)
├── config/
│   ├── agentgateway/
│   │   ├── Dockerfile                        # Pinned agentgateway binary (ARG AGW_VERSION)
│   │   └── config.yaml                       # File-only default (Vertex AI) + commented hybrid/UI/MCP blocks
│   └── semantic-router/
│       ├── Dockerfile.vsr                    # Pre-bakes Vela model weights before config COPY
│       └── semantic-router-config.yaml       # vSR v0.5 recipes (user_specific 220 > generic_faq 200)
├── deploy/
│   ├── cloud-run/
│   │   ├── infra-setup.sh                    # Enables APIs, creates Artifact Registry repo & runtime SA
│   │   ├── cloud-run-service.yaml            # 6 vCPU (1+4+1) / 14 GiB multi-container manifest
│   │   └── cloudbuild.yaml                   # Builds immutable tags, stamps manifest, deploys service
│   └── kubernetes/
│       └── deployment.yaml                   # Native sidecar Deployment + Service (K8s >= 1.29)
├── scripts/
│   ├── verify.sh                             # 8-test JSON verification suite (incl. tool calls & 403)
│   └── benchmark.sh                          # Warm p50/p95 cache-hit latency benchmark
└── .github/workflows/validate.yml            # CI: bash -n, shellcheck, YAML parse, compose config
```

---

## Prerequisites

### Common Tools

- `git`, `curl`, `jq` (`brew install jq` or `sudo apt-get install -y jq`), `make`
- A GCP project with Vertex AI enabled and access to Gemini 4 models on multi-region `us` — **or** credentials for another provider if you edit `llm.providers` / `llm.models[]` in `config/agentgateway/config.yaml`

### Additional Requirements by Platform

- **Path A (Local Docker Compose):** Docker Desktop / Colima / Linux Docker Engine with **at least 14–16 GiB RAM** allocated and ~15 GiB free disk space (for the pre-baked Vela image). Local GCP credentials via `gcloud auth application-default login`.
- **Path B (Cloud Run):** `gcloud` CLI authenticated with permission to enable APIs, create IAM bindings, and submit Cloud Build jobs.
- **Path C (Kubernetes):** Kubernetes **≥ 1.29** cluster (for native `initContainers` with `restartPolicy: Always`), `kubectl`, `envsubst`, and nodes with **≥ 14 GiB allocatable memory / 6 vCPU** free per pod.

---

## Path A: Local Sandbox (Docker Compose)

Fastest way to verify routing, caching, guardrails, and tool-calling behavior before touching cloud IAM.

### Step 1 — Configure `.env`

```bash
cp .env.example .env
```

Edit `.env` and set at minimum:

```bash
GCP_PROJECT_ID=your-gcp-project-id
```

If using Vertex AI from your laptop, refresh Application Default Credentials (ADC) so the mounted file exists:

```bash
gcloud auth application-default login
```

Check that `~/.config/gcloud/application_default_credentials.json` exists (or update `GOOGLE_APPLICATION_CREDENTIALS` in `.env` to point to your key/ADC file).

### Step 2 — Build & Start the Stack

First build downloads ~8 GiB of Vela model weights into the `vllm-sr` image layer. Subsequent config-only changes rebuild in seconds.

```bash
make up
```

_(Equivalent to `docker compose up --build -d`.)_

### Step 3 — Wait for Startup to Complete

Follow container logs:

```bash
make logs
```

Watch for this sequence:

1. **`valkey`** passes its `valkey-cli ping` healthcheck (~3–5 seconds).
2. **`semantic-router`** loads `Vela-1.0-Encoder-307M-Embedding` and `Vela-2.0-0.8B` into CPU RAM, creates `semantic_cache_idx` in Valkey, and opens gRPC port **`50051`**. **Expect 3–6 minutes on CPU** (the healthcheck allows up to ~8 minutes). Do not restart it while it looks quiet.
3. **`agentgateway`** starts once `semantic-router` is healthy and opens HTTP port **`8080`**.

Confirm all containers are healthy:

```bash
docker compose ps
```

### Step 4 — Run End-to-End Verification

```bash
make verify
```

See [Expected Verification Output](#expected-verification-output) below for what each of the 8 tests proves.

### Step 5 — Inspect the Valkey Semantic Cache Index

```bash
make valkey-info
```

You should see `num_docs` ≥ `1` and at least one `semantic-cache:*` key after running `make verify`.

### Step 6 — Benchmark Cache-Hit Latency on Your Hardware

```bash
make bench
# Override sample size:
RUNS=25 make bench
```

Outputs `min / p50 / p95 / max` end-to-end HTTP latency (including local CPU embedding + classification).

### Step 7 — Clean Up

```bash
make down
```

To remove downloaded images/build cache later, run `docker image rm` / `docker builder prune`.

---

## Path B: Google Cloud Run (Multi-Container)

Deploys all three containers in one Cloud Run gen2 instance (**6 vCPU** = `1 + 4 + 1`, **14 GiB RAM** = `1Gi + 12Gi + 1Gi`, `minScale: 1`, `maxScale: 1`).

### Step 1 — Export Environment Variables

```bash
export PROJECT_ID="your-gcp-project-id"
export REGION="us-central1"
export REPO="ai-gateway"
```

### Step 2 — Run One-Time Infrastructure Setup

Creates the Artifact Registry Docker repo, enables required APIs, creates the `agentgateway-runtime` service account, and grants `roles/aiplatform.user` + `roles/secretmanager.secretAccessor`:

```bash
./deploy/cloud-run/infra-setup.sh
```

### Step 3 — Grant Cloud Build Deploy Permissions

Cloud Build needs permission to deploy Cloud Run services and act as `agentgateway-runtime`:

```bash
PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID}" --format='value(projectNumber)')"
CB_SA="${PROJECT_NUMBER}@cloudbuild.gserviceaccount.com"
RT_SA="agentgateway-runtime@${PROJECT_ID}.iam.gserviceaccount.com"

gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${CB_SA}" \
  --role="roles/run.admin" \
  --condition=None

gcloud iam service-accounts add-iam-policy-binding "${RT_SA}" \
  --member="serviceAccount:${CB_SA}" \
  --role="roles/iam.serviceAccountUser"
```

> **Note:** On newer GCP projects using the default Compute Engine service account for Cloud Build (`${PROJECT_NUMBER}-compute@developer.gserviceaccount.com`), grant those same two roles to the service account your build actually runs as.

### Step 4 — Build Immutable Images & Deploy

`cloudbuild.yaml` builds both images with `${VERSION}-${BUILD_ID}` tags (so config-only edits never overwrite an existing tag), stamps `deploy/cloud-run/cloud-run-service.yaml`, and runs `gcloud run services replace`:

```bash
gcloud builds submit . \
  --config deploy/cloud-run/cloudbuild.yaml \
  --project "${PROJECT_ID}" \
  --substitutions _REGION="${REGION}",_REPO="${REPO}",_AGW_VERSION=v1.8.1,_VSR_VERSION=v0.5.0
```

_First build takes ~10–15 minutes_ (downloading Vela weights inside `E2_HIGHCPU_8`, pushing the large router image, and waiting up to ~8 minutes for the new Cloud Run revision health check).

### Step 5 — Watch Revision Startup & Get the Service URL

```bash
gcloud run services describe agentgateway \
  --region "${REGION}" --project "${PROJECT_ID}" \
  --format='value(status.conditions)'

gcloud logging read \
  'resource.type="cloud_run_revision" AND resource.labels.service_name="agentgateway"' \
  --project "${PROJECT_ID}" --limit 40 --freshness 15m

export GW="$(gcloud run services describe agentgateway \
  --region "${REGION}" --project "${PROJECT_ID}" \
  --format='value(status.url)')"
echo "Gateway URL: ${GW}"
```

### Step 6 — Run Verification Against Cloud Run

If Cloud Run IAM authentication is enforced (recommended for private/internal services), pass an identity token:

```bash
export TOKEN="$(gcloud auth print-identity-token)"
./scripts/verify.sh
```

If you explicitly allowed unauthenticated invocations (`--allow-unauthenticated` / public IAM binding), leave `TOKEN` empty — **and ensure `agentgateway`'s own JWT/authorization rules fail closed before real traffic.**

> **Inspecting Valkey on Cloud Run:** Cloud Run does not support interactive container `exec`. Confirm cache behavior via Test 1 vs Test 2 latency, `x-vsr-*` response headers (if enabled by your vSR build), and router logs in Cloud Logging. Use Path A (Docker Compose) or Path C (Kubernetes) to run `valkey-cli FT.INFO semantic_cache_idx`.

### Step 7 — Clean Up Cloud Run Resources

```bash
gcloud run services delete agentgateway --region "${REGION}" --project "${PROJECT_ID}"
```

_(Remember: `minScale: 1` bills continuously while deployed because the warm 6 vCPU / 14 GiB instance stays running.)_

---

## Path C: Kubernetes (Native Sidecars, K8s ≥ 1.29)

### Step 1 — Build & Push Both Images

```bash
export REGISTRY="us-central1-docker.pkg.dev/${PROJECT_ID}/${REPO}"
export AGW_TAG="v1.8.1-1"
export VSR_TAG="v0.5.0-1"
export GCP_PROJECT_ID="${PROJECT_ID}"

docker build --build-arg AGW_VERSION=v1.8.1 -t "${REGISTRY}/agentgateway:${AGW_TAG}" ./config/agentgateway
docker push "${REGISTRY}/agentgateway:${AGW_TAG}"

docker build --build-arg VSR_VERSION=v0.5.0 -f ./config/semantic-router/Dockerfile.vsr \
  -t "${REGISTRY}/vllm-sr:${VSR_TAG}" ./config/semantic-router
docker push "${REGISTRY}/vllm-sr:${VSR_TAG}"
```

### Step 2 — Ensure Provider Identity

Attach Workload Identity / IRSA / Azure Workload Identity (or mount provider credentials) to the pod's ServiceAccount so `agentgateway` can call Vertex AI (or your chosen LLM provider).

### Step 3 — Substitute Variables & Apply

```bash
envsubst '${REGISTRY} ${AGW_TAG} ${VSR_TAG} ${GCP_PROJECT_ID}' \
  < deploy/kubernetes/deployment.yaml | kubectl apply -f -

kubectl rollout status deployment/agentgateway --timeout=10m
```

### Step 4 — Port-Forward, Verify & Inspect Valkey

```bash
kubectl port-forward svc/agentgateway 8080:8080 &
export GW="http://localhost:8080"
./scripts/verify.sh

# Inspect Valkey HNSW index directly inside the sidecar
kubectl exec -it deploy/agentgateway -c valkey -- \
  valkey-cli FT.INFO semantic_cache_idx | grep -A1 num_docs
kubectl exec -it deploy/agentgateway -c valkey -- \
  valkey-cli --scan --pattern 'semantic-cache:*' | head
```

---

## Expected Verification Output

Running `./scripts/verify.sh` executes 8 targeted checks:

| #   | Test                         | Expected Status | What to Look For                                                                           | Proves                                                                       |
| --- | ---------------------------- | :-------------: | ------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------- |
| 1   | FAQ Cache Miss               |      `200`      | Fast model (`gemini-flash` / `gemini-4-hydrogen`), LLM latency (seconds), non-zero `usage` | `chat-router` routes and writes cache entry (with `x-request-id`)            |
| 2   | FAQ Semantic Cache Hit       |      `200`      | Paraphrase returns drastically faster than Test 1 (typically tens of ms once warm)         | 768-dim Valkey HNSW semantic hit works end-to-end                            |
| 3   | Cache-Safety Bypass          |      `200`      | Mixed prompt (`refund policy` + `my order`) returns fresh LLM latency, NOT cached FAQ      | `user_specific_query` (priority `220`) outranks `generic_faq_cached` (`200`) |
| 4   | Complex Reasoning Escalation |      `200`      | `model` switches to frontier target (`gemini-pro-intent` / `gemini-4-carbon`)              | Keyword / `Vela-2.0-0.8B` complexity escalation works                        |
| 5   | PII Guardrail Block          |      `200`      | Returns redaction guidance message; sub-second; zero provider token usage                  | `block_pii` `fast_response` fires before LLM                                 |
| 6   | Jailbreak Guardrail Block    |      `200`      | Returns `"This request cannot be processed."`; zero provider token usage                   | `Vela-2.0-0.8B` jailbreak signal fires before LLM                            |
| 7   | Agent Router Tool Call       |      `200`      | Valid `tool_calls` object or assistant answer — **not `502`**                              | `agent-router` recipe stays cache-free for tool-calling loops                |
| 8   | Missing Entitlement Header   |      `403`      | Script exits `0` confirming `HTTP 403`                                                     | CEL `llm.policies.authorization` rejects before classifier/LLM spend         |

---

## Optional Customizations

- **Swap LLM provider (OpenAI / Anthropic / Bedrock / Azure):** Edit `llm.providers` and `llm.models[]` in `config/agentgateway/config.yaml`. Keep entrypoint names (`chat-router`, `agent-router`) and target names (`gemini-flash`, `gemini-pro-intent`, etc.) matching `providers.models[].provider_model_id` in `semantic-router-config.yaml` — the router only sees `agentgateway` model names.
- **Enable Admin UI with OIDC:** Uncomment the `ui:` block in `config/agentgateway/config.yaml` and uncomment the `OIDC_*` env vars / secrets in `deploy/cloud-run/cloud-run-service.yaml`. Pass real values via `--substitutions _OIDC_ISSUER=...,_GATEWAY_PUBLIC_URL=...`.
- **Enable Postgres hybrid storage:** Uncomment `config:` in `config/agentgateway/config.yaml` **and** wire `DATABASE_URL` in your deployment manifest. Pick **one** owner per resource ID (file OR UI/DB) — declaring the same ID in both crash-loops `agentgateway`.
- **Enable single-endpoint MCP multiplexing + CEL:** Uncomment the `mcp.policies.mcpAuthorization` block in `config/agentgateway/config.yaml` alongside a `jwtAuth` policy so `jwt.*` claims are verified before `tools/list` filtering and `tools/call` enforcement.
- **Validate configs locally before pushing:**
  ```bash
  make validate
  ```

---

## Troubleshooting

| Symptom                                                              | Likely Cause                                                             | Fix                                                                                                                                                                            |
| -------------------------------------------------------------------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `semantic-router` crash-loops silently during startup                | Container OOM (< ~12 GiB RAM)                                            | Ensure Docker / Cloud Run / K8s gives `semantic-router` **12 GiB** memory.                                                                                                     |
| `agentgateway` won't open `:8080` for several minutes                | Intentionally waiting on `semantic-router` `:50051`                      | Normal on CPU (~3–6 min). Check `semantic-router` logs; probe allows ~8 min.                                                                                                   |
| Test 2 is as slow as Test 1 (cache always misses)                    | Missing `x-request-id`, `enabled: true` removed, or Valkey index missing | Confirm caller sends unique `x-request-id`, `response_cache.configuration.enabled: true` is set, and `valkey-bundle` (not plain `valkey`) is running.                          |
| `502` on `agent-router` tool calls                                   | A `global` `response_cache` was added                                    | Keep caching strictly per-decision on `default` (`chat-router`) — never global.                                                                                                |
| Direct call to `gemini-flash` skips guardrails & cache               | Target names bypass router recipes                                       | Call `chat-router` / `agent-router` only; restrict direct caller access to targets in production.                                                                              |
| `agentgateway` crash-loops with `conflicts with file-owned resource` | Same resource ID exists in both `config.yaml` and DB (hybrid mode)       | Remove duplicate from `config.yaml` or manage solely via UI/API.                                                                                                               |
| Cloud Run returns `403` even with `x-entitlement-tier: standard`     | Cloud Run IAM rejected unauthenticated request                           | Export `TOKEN="$(gcloud auth print-identity-token)"` before running `./scripts/verify.sh`.                                                                                     |
| Config edit didn't appear on Cloud Run                               | Rebuilt using a mutable tag or stale layer cache                         | Keep immutable `${_VSR_VERSION}-${BUILD_ID}` tags (default in `cloudbuild.yaml`). To force re-downloading HF weights, temporarily add `--no-cache` to the `docker build` step. |

---

## Production Hardening & FinOps Notes

This repo is a **working reference sandbox**. Close these gaps before serving real user or regulated traffic:

1. **Bind entitlements to verified JWT claims:** `x-entitlement-tier` is a demo header. Strip caller-supplied tier headers and derive entitlements from validated `jwt.*` claims in `agentgateway` before `extProc` runs.
2. **Partition the semantic cache:** `scope: global` is safe **only** for public, non-tenant-specific FAQs. Key caches by `(tenant_id, segment, intent)` for multi-tenant workloads.
3. **Understand `failOpen` mid-stream behavior:** In `agentgateway`, `failureMode: failOpen` bypasses `extProc` only when the request body has **not** started streaming yet. Under `fullDuplexStreamed`, mid-stream errors/timeouts **fail closed**.
4. **Upgrade PII detection beyond keywords:** Explicit keyword lists are a baseline floor — add classifier-based PII detection (and evaluate `failClosed` safety routing) before regulated workloads.
5. **Apply the FinOps Break-Even Rule:** A warm **6 vCPU / 14 GiB** sidecar stack carries a fixed monthly infra cost. At low QPS or low FAQ repetition, native provider `promptCaching` + CEL conditional routing can yield higher net savings (`Avoided Token Spend − Fixed Sidecar Infra`) than an always-on local semantic router.
6. **Promote Valkey first when scaling out:** Beyond 1 replica, move Valkey to a managed TLS+AUTH cluster (`Memorystore`, `ElastiCache`, or HA Valkey with `valkey-search`) so all gateway replicas share one cache, then promote `semantic-router` to a separate shared service.

## License

Adapt freely for evaluation and architecture prototyping. Note that upstream components carry their own licenses (`agentgateway`: Apache-2.0, `vLLM Semantic Router` / Vela models: Apache-2.0, `Valkey`: BSD-3-Clause).
