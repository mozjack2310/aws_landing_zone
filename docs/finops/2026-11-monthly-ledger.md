# FinOps Monthly Ledger — November 2026 (Finalized)

| Field | Specification |
| :--- | :--- |
| **Billing Period** | November 1 – November 30, 2026 |
| **Invoice Status** | Issued (`2026-12-01`) |
| **Account Scope** | `<AWS_MGMT_ACCOUNT_ID>` (Single-Account Canary prior to Stage 4 eviction) |
| **Primary Region** | `us-east-1` (`100%` of billable activity; `SCP-01` verified) |
| **Grand Total / Pre-Tax** | **`$0.68 USD`** (`$0.67` pre-tax service subtotal + `$0.01` AWS sub-cent invoice rounding; `$0.00` tax) |
| **Guardrail Utilization** | `68%` of `$1.00` `WXDash-Dollar-Tripwire` · `45%` of `$1.50/mo` Architectural Cap · `13.6%` of `$5.00` Org Cap |
| **Well-Architected Alignment** | `COST01-BP04`, `COST01-BP09`, `COST02-BP02`, `COST03-BP01`, `SUS04-BP03` |

---

## 1. Finalized Service-Level Breakdown (`us-east-1`)

| AWS Service | Usage Detail | Nov Actual | % Pre-Tax | Root Cause & Remediation Status |
| :--- | :--- | :---: | :---: | :--- |
| **Amazon S3 — Tier-1 Requests** | `43,684` PUT/COPY/POST/LIST (`$0.005/1k`) | **`$0.22`** | 32.8% | Early `rows=1` micro-batching created `40,863` shards. Remediated via hourly watermark (`500 frames / 3600s` + `ExecStartPre --force`). |
| **Amazon S3 — Tier-2 Requests** | `433,994` GET & other (`$0.004/10k`) | **`$0.17`** | 25.4% | **Small-file read amplification** from Athena/compaction scanning `40,863` shards. Remediated by compacting `40,863 -> 88` objects (`-99.78%`). |
| **Amazon S3 — Storage** | `0.093 GB-Mo` (`$0.023/GB-Mo`) | **`$0.00`** | 0.0% | Compaction shrank lakehouse from `125.05 MB` to `5.93 MB` (`-95.25%`); `athena-results/` scoped to 7-day lifecycle expiration. |
| **Amazon DynamoDB** | `PAY_PER_REQUEST` hot state + TF locks | **`$0.11`** | 16.4% | Active 4-station telemetry sync (`forrad-hybrid-telemetry-state-dev`) and backlog drain. Zero idle floor. |
| **AWS KMS** | `alias/aws/dynamodb` API requests | **`$0.10`** | 14.9% | Remediated by reverting `forrad-hybrid-telemetry-state-dev` to the free **AWS-Owned Key** (`SSE: null`, `ADR-007`). |
| **AWS Cost Explorer** | `6` paginated API calls (`$0.01/req`) | **`$0.06`** | 9.0% | Standardized on AWS Budgets alerts and free Billing Console UI instead of CLI polling. |
| **Amazon Athena** | `0.002 TB` (`2 GB`) scanned (`$5.00/TB`) | **`$0.01`** | 1.5% | Serverless drift audits (`storm_drift_detector.py`) over Snappy Parquet with `10 MB` minimum scan floor. |
| **AWS Glue / Data Transfer / CloudWatch / SNS** | Partition Projection, Gateway Endpoints, Drift Alerts | **`$0.00`** | 0.0% | Confirmed zero NAT Gateway (`$32+/mo`), TGW (`$36+/mo`), Glue Crawler (`$0.44/DPU-hr`), or Private CA (`$400/mo`) leakage. |
| **Total (Pre-Tax / Issued Grand Total)** | **9 Active Services (`$0.00` Tax)** | **`$0.67 / $0.68`** | **100%** | **Idle baseline confirmed at `$0.00/mo`.** |

---

## 2. Key Architectural Takeaway: Small-File Read Amplification

Storage volume (`0.093 GB-Mo`) and Athena data scanned (`0.002 TB`) were negligible (`$0.00` and `$0.01`), yet S3 API request fees totaled **`$0.39` (`58.2%` of the invoice)**. Beyond Tier-1 write velocity (`43,684` PUT/LIST calls), uncompacted Parquet micro-shards triggered **`433,994` Tier-2 GET requests** (`$0.17`) during analytical reads and compaction sweeps.

### Verified Remediations Applied for December 2026
1. **Lakehouse Compaction:** Consolidated `40,863` tiny Parquet shards into **`88` dense objects** (`125.05 MB -> 5.93 MB`, `-99.78%` objects / `-95.25%` bytes).
2. **Hourly Compactor Alignment:** Tuned `forrad-edge` cold flushes to **`500 frames / 3600s`** (with `ExecStartPre --force` on service start) and applied a **7-day S3 lifecycle rule** to `athena-results/`.
3. **KMS Elimination (`ADR-007`):** Reverted `forrad-hybrid-telemetry-state-dev` from `alias/aws/dynamodb` to the free AWS-Owned encryption key (`SSE: null`), projecting December KMS spend at **`$0.00`**.
