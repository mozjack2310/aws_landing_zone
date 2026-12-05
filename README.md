# Enterprise AWS Landing Zone & Hybrid Distributed Event Fabric (ForRad)

Production-grade, multi-account AWS Landing Zone and Hybrid Edge Telemetry Fabric engineered with **Terraform**, **AWS Organizations (SCPs & Stage 4 Account Factory)**, **AWS IAM Roles Anywhere (X.509 mTLS)**, **Rootless Podman Systemd Quadlets**, and **SHA-Pinned Shift-Left Policy-as-Code (Checkov + GitHub OIDC)**.

* **Live Production Tactical HUD:** [https://forradwx.app](https://forradwx.app)
* **Current Release Baseline:** `v0.7.0-watchdog-finops-hardening`

---

## 1. Architecture & State Blast-Radius Isolation

![ForRad Hybrid Landing Zone Architecture](docs/diagrams/forrad_hybrid_landing_zone.png)

```mermaid
flowchart TD
    subgraph L1["Layer 1: bootstrap/ (Remote State Foundation)"]
        S3State["S3 State Bucket<br/>(SSE-S3 + TLS 1.2+ + Versioning)"]
        DDBLock["DynamoDB State Lock Table<br/>(PAY_PER_REQUEST)"]
    end

    subgraph L2["Layer 2: governance/ (Zero-Trust Control Plane & Account Factory)"]
        SCPs["Preventive SCPs:<br/>SCP-01 (us-east-1 Lock)<br/>SCP-02 (Audit Lock)<br/>SCP-03 (Zero Static Keys)"]
        OrgRoot["AWS Organizations Root (r-56g0)<br/>OUs: Security | Infrastructure | Workloads | Sandbox"]
        AcctFactory["Stage 4 Account Factory (accounts.tf)<br/>Vends Member Accounts + OrganizationAccountAccessRole"]
        RolesAnywhere["IAM Roles Anywhere Trust Anchor<br/>(Offline 4096-bit X.509 Root CA)"]
        GitHubOIDC["GitHub Actions OIDC Provider +<br/>SHA-Pinned Drift & Checkov Gates"]
    end

    subgraph L3["Layer 3: network-hub/ (IPAM Supernet)"]
        Supernet["Corporate Supernet<br/>10.100.0.0/16"]
    end

    subgraph L4["Layer 4: spoke-vending/ (Zero-Idle Hybrid Telemetry Spoke)"]
        SpokeVPC["Spoke VPC 10.100.16.0/20<br/>(App /22, DB /24, TGW /28)"]
        Endpoints["Free S3 & DynamoDB<br/>Gateway VPC Endpoints"]
        HotDDB["Hot Path: DynamoDB<br/>forrad-hybrid-telemetry-state-dev"]
        ColdS3["Cold Path: S3 Snappy Parquet Lakehouse<br/>+ Glue/Athena Partition Projection"]
    end

    subgraph L5["Layer 5: Hybrid Edge Runtime (RHEL 10 WSL2 + Rootless Podman Quadlets)"]
        EdgeQuadlets["forrad-redis.service (Redis 7 ACL + AOF)<br/>forrad-edge.service (FastAPI SSE v2.2 + UDP :20777)<br/>forrad-cloudflared.service (QUIC -> forradwx.app)"]
        DriftTimer["forrad-drift-audit.timer (Every 15m)<br/>Athena Sliding-Window Audit + RUN001 Runbook"]
    end

    L1 --> L2 --> L3 --> L4
    L5 -- "X.509 mTLS (aws_signing_helper)" --> RolesAnywhere
    L5 -- "Hot & Cold Telemetry Drain" --> HotDDB
    L5 -- "Snappy Parquet Compaction" --> ColdS3
    DriftTimer -- "15m SLA Query & SNS Alert" --> ColdS3
```

---

## 2. FinOps Zero-Idle Cost Ledger (< $1.50/Month Cap | $0.00/Mo Idle | $0.68 Nov 2026 Final)

| Architectural Layer | Prohibited Cloud Cost Trap | Avoided Cost | Implemented Zero-Idle Pattern | Idle Run-Cost |
| :--- | :--- | :--- | :--- | :--- |
| **1. Bootstrap (`bootstrap/`)** | Unencrypted Local State / Idle KMS CMKs | `$1.00+ / mo` | S3 Versioning + TLS 1.2+ + `PAY_PER_REQUEST` DynamoDB Lock | **~$0.03 / mo** |
| **2. Governance & Account Factory (`governance/`)** | AWS Private CA (`$400/mo`) & Paid Control Plane Add-ons | `$400.00 / mo` | Offline X.509 Root CA + IAM Roles Anywhere + Organizations Account Factory (`accounts.tf`) | **$0.00 / mo** |
| **3. Network Hub (`network-hub/`)** | Idle Transit Gateway Attachments | `$36.00 / mo` | Pre-staged `/28` TGW Subnets (`enable_tgw_attachment = false`) | **$0.00 / mo** |
| **4. Spoke & Lakehouse (`spoke-vending/`)** | Managed NAT Gateways (`$32/mo`) & ALBs (`$16/mo`) | `$85.00+ / mo` | S3/DynamoDB Gateway VPC Endpoints + `PAY_PER_REQUEST` DynamoDB + S3 Snappy Parquet + Athena Projection | **$0.00 / mo** |
| **5. Hybrid Edge & CI/CD (`edge-broker/`, `deploy/quadlets/`)** | Always-On Cloud Compute (ECS/EC2) & Static IAM Keys | `$35.00+ / mo` | Rootless Podman Quadlets + Cloudflare Anycast QUIC Tunnel + 15m Systemd Drift Timer + GitHub OIDC | **$0.00 / mo** |


### 2.1 Empirical FinOps Telemetry — Finalized November 2026 Invoice (`COST01-BP09` / `COST03-BP01`)

While the infrastructure's **idle baseline is `$0.00/month`** (zero NAT Gateways, zero ALBs, zero Transit Gateway attachments, and zero KMS CMK retainers via `ADR-007`), full-month active NEXRAD telemetry ingestion, lakehouse compaction, and chaos drift testing closed at **`$0.68 USD` grand total** (`$0.67` pre-tax + `$0.01` AWS sub-cent rounding; `$0.00` tax; `100%` in `us-east-1`, Account `<AWS_MGMT_ACCOUNT_ID>`):

| Service (`us-east-1`) | Usage Metric | Nov Actual | Engineering Cause & Verified Remediation |
| :--- | :--- | :---: | :--- |
| **Amazon S3 (Tier-1)** | `43,684` PUT/COPY/POST/LIST | **`$0.22`** | Pre-compaction `rows=1` shards (`40,863` files). Tuned to hourly flushes (`500 frames / 3600s` + `ExecStartPre --force`). |
| **Amazon S3 (Tier-2)** | `433,994` GET & other (`0.093 GB-Mo` = `$0.00`) | **`$0.17`** | Small-file read amplification across `40,863` shards. Compacted **`40,863 -> 88` objects** (`125.05 MB -> 5.93 MB`, `-99.78%` objects / `-95.25%` bytes). |
| **Amazon DynamoDB** | `PAY_PER_REQUEST` hot state + TF locks | **`$0.11`** | Continuous 4-station telemetry sync and backlog drain (`$0.00` idle floor). |
| **AWS KMS** | `alias/aws/dynamodb` API calls | **`$0.10`** | Reverted `forrad-hybrid-telemetry-state-dev` to free AWS-Owned encryption (`SSE: null`, `ADR-007`). |
| **AWS Cost Explorer** | `6` API calls (`$0.01/request`) | **`$0.06`** | Standardized on AWS Budgets tripwires and free Console UI instead of CLI polling. |
| **Amazon Athena** | `0.002 TB` (`2 GB`) scanned | **`$0.01`** | Serverless Parquet drift audits (`10 MB` min/query); `athena-results/` scoped to 7-day lifecycle expiration. |
| **Glue / Data Transfer / CloudWatch / SNS** | Partition Projection & Gateway Endpoints | **`$0.00`** | Confirmed zero NAT/TGW/Glue Crawler/Private CA cost leakage. |

*Full forensic breakdown:* [`docs/finops/2026-11-monthly-ledger.md`](docs/finops/2026-11-monthly-ledger.md) & [`COE-001`](docs/postmortems/COE-001-s3-tier1-put-compaction.md).

---

## 3. Empirical Verification Artifacts & Operational Runbooks

* [ADR-011: Zero-Secret Drift Watchdog, DynamoDB Limiter & Pre-Commit OPSEC Gate](docs/adr/ADR-011-zero-secret-drift-watchdog-and-finops-guardrails.md)
* [Architecture Decision Records — Complete Chronological Register (`ADR-001` to `ADR-011`)](docs/adr/ADR_INDEX.md)
* [ADR-010: Stage 4 Multi-Account Vending Factory & SHA-Pinned CI/CD Supply Chain](docs/adr/ADR-010-multi-account-vending-and-supply-chain.md)
* [Correction of Error `COE-001`: S3 Tier-1 `PUT` Micro-Batch Exhaustion & `v2.3` Watermark Compaction (`COST01-BP09`)](docs/postmortems/COE-001-s3-tier1-put-compaction.md)
* [Correction of Error `COE-002`: WSL2 ACPI Sleep Recovery, Split-Horizon DNS & SSE Anti-Buffering (`REL12-BP02`)](docs/postmortems/COE-002-wsl2-acpi-sleep-and-sse-buffering.md)
* [Security Incident Playbook `PLAY001`: Edge X.509 mTLS Compromise & Control-Plane Drift Containment (`SEC10-BP04`)](docs/playbooks/PLAY001-edge-identity-and-oidc-containment.md)
* [Operational Readiness Review `ORR-001`: Data Lifecycle, RTO/RPO Targets & Safe Decommissioning (`REL13-BP01`)](docs/operations/ORR-data-lifecycle-and-rto.md)
* [Phase 1: Zero-Trust X.509 mTLS & Blast-Radius Canary Proof](docs/verification/phase1_mtls_canary_proof.md)
* [Phase 2B: Queue-First Redis Streams Backplane & Silent-Failure Guardrails Proof](docs/verification/phase2b_redis_streams_proof.md)
* [Phase 3.2: Edge Caching, CI/CD Secret Injection, & Zero-Drift Validation Proof](docs/verification/phase3_2_edge_cache_proof.md)
* [Phase 4 & 5: Cloudflare Anycast QUIC Ingress, HSTS Preload, & SSE Anti-Buffering Proof](docs/verification/phase4_production_ingress_proof.md)
* [Phase 3 Track A: S3 Snappy Parquet Cold Lakehouse & Athena Partition Projection Proof](docs/verification/sprint2_track_a_lakehouse_proof.md)
* [Phase 3 Track B: FastAPI Multiplexed SSE Broadcaster & Last-Event-ID Replay Proof](docs/verification/sprint2_track_b_sse_proof.md)
* [Phase 3 Track C: Closed-Loop Golden Storm Athena Drift Detector & SNS Andon Proof](docs/verification/sprint3_drift_engine_proof.md)
* [Operational Incident Runbook: `RUN001-drift-remediation.md` (`OPS07-BP03`)](docs/runbooks/RUN001-drift-remediation.md)

---

## 4. Zero-Trust Split-Domain Edge Ingress (`forradwx.app` & `forradwx.com`)

* **Primary Telemetry Gateway ([https://forradwx.app](https://forradwx.app)):** Enforces strict `.app` HSTS preload transport security, terminating public client traffic at the Cloudflare Anycast edge and routing via outbound-only `cloudflared` QUIC tunnels into the local rootless Podman `forrad-edge` broker (`X-Accel-Buffering: no`, `<1ms` SSE preamble flush, and 15-second keepalive heartbeats with zero open WAN firewall ports).
* **Discovery & Canonical Redirect (`https://forradwx.com`):** Executes an edge-level `HTTP 301 Moved Permanently` redirect to `https://forradwx.app` to preserve single-origin CORS pinning and cache locality.

---

## 5. Stage 4 Multi-Account Vending Factory (`governance/accounts.tf`)

Member accounts (`forrad-log-archive`, `forrad-security-tooling`, `forrad-network-hub`, `forrad-workloads-prod`) are codified in `governance/accounts.tf` (`SEC01-BP01`, `SEC01-BP02`, `REL01-BP03`) with `default = {}` to preserve zero cloud drift during hold periods. To preview or vend a member account into its target OU with serialized control-plane safety (`-parallelism=1`):

```bash
terraform -chdir=governance plan -parallelism=1 \
  -var='vended_accounts={"workloads_prod":{"name":"forrad-workloads-prod","email":"admin+forrad-prod@forradwx.com","ou_key":"workloads","environment":"prod"}}'
```

### Developer Pre-Commit OPSEC & PaC Gate (Fresh-Clone Bootstrap)
```bash
git config core.hooksPath scripts/git-hooks
printf '# Local-only OPSEC denylist (untracked)\n%s\n' "$(aws sts get-caller-identity --query Account --output text)" > .git/opsec-denylist
```
