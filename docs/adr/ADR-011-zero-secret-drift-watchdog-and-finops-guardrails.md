# ADR-011: Zero-Secret Drift Heartbeat Watchdog, Blast-Radius FinOps Limiter & Local Pre-Commit OPSEC Gate

| Field                          | Specification                                                                                                                                                                                                                       |
| :----------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **ADR ID**                     | `ADR-011`                                                                                                                                                                                                                           |
| **Title**                      | Zero-Secret Drift Heartbeat Watchdog, Blast-Radius FinOps Limiter & Local Pre-Commit OPSEC Gate                                                                                                                                     |
| **Status**                     | **Accepted**                                                                                                                                                                                                                        |
| **Date Decided**               | 2026-12-05                                                                                                                                                                                                                          |
| **Deciders**                   | Principal Cloud Platform Architect / Enterprise Security Engineering                                                                                                                                                                |
| **Technical Scope**            | Layer 2 (`governance/drift_watchdog.tf`, `governance/drift_alerts.tf`), Layer 4 (`spoke-vending/main.tf`), CI/CD (`.github/workflows/drift-detection.yml`), Local Git Gate (`scripts/git-hooks/pre-commit`)                         |
| **FinOps Impact**              | **`$0.00 / month` added idle & active run-cost** (SSM Standard, Scheduler 30/14M Free, Lambda arm64 30/1M Free, SQS DLQ 1M Free, CloudWatch Alarm 1/10 Always Free, DynamoDB `on_demand_throughput` `$0.00`)                        |
| **Well-Architected Alignment** | `OPS05-BP02`, `OPS05-BP09`, `OPS07-BP03`, `OPS08-BP04`, `OPS10-BP02`, `REL05-BP02`, `REL06-BP03`, `REL12-BP04`, `SEC02-BP03`, `SEC11-BP02`, `COST09-BP02`                                                                           |
| **Primary Codebase Binding**   | `governance/drift_watchdog.tf`, `governance/lambda/drift_watchdog.py`, `governance/drift_alerts.tf`, `spoke-vending/main.tf`, `spoke-vending/variables.tf`, `.github/workflows/drift-detection.yml`, `scripts/git-hooks/pre-commit` |

---

## 1. Context

Empirical operational monitoring during November–December 2026 surfaced four concrete reliability, FinOps, and human-error gaps across the Landing Zone control plane and Hot Path data plane:

1. **Silent GitHub Actions Cron Jitter & 60-Day Pause Risk:** Scheduled `drift-detection.yml` runs on public/free-tier runners experienced `8.5–9.3 hour` upstream GitHub scheduler delays (`0 3 * * *` and even off-minute `23 10 * * *`), lacked a `concurrency:` lock guard against overlapping manual/delayed runs, emitted Node.js 20 deprecation shims, and carried GitHub's silent 60-day inactivity cron suspension with no out-of-band AWS alert.
2. **Watchdog Silent-Failure Blind Spot:** Deploying an EventBridge Scheduler + Lambda watchdog with an SQS DLQ (`forrad-drift-heartbeat-watchdog-dlq`) still left an unobserved failure mode if an invocation crashed or hit IAM denial before reaching SNS.
3. **Uncapped DynamoDB On-Demand Blast Radius:** `forrad-hybrid-telemetry-state-dev` runs `PAY_PER_REQUEST` (`$0.00/mo` idle, `~$0.11/mo` active at `~5.6k WRUs/day`), which defaults to an uncapped `40,000 WRU/s` ceiling (`$90/hour` worst-case if an edge container ever entered a tight write loop).
4. **Manual Pre-Commit Human Error:** Relying on ad-hoc bash checks before `git commit` exposed the repository to unformatted HCL, skipped Checkov scans, or accidental staging of local `.tfvars`, `backend.hcl`, or literal 12-digit AWS account identifiers.

---

## 2. Decision Drivers

- **Zero Long-Lived Secrets (`SEC02-BP03`):** Never store static GitHub PATs inside AWS to trigger workflows; keep GitHub Actions authentication strictly OIDC-based.
- **True `$0.00/month` Added Idle Cost (`ADR-004` / `ADR-007`):** Eliminate silent blind spots and runaway write loops without introducing paid CloudWatch alarms, KMS CMK retainers, or fixed Provisioned DynamoDB throttle ceilings that sacrifice storm elasticity.
- **Alert-by-Exception (`OPS10-BP02`):** Avoid daily "all-clear" inbox noise while guaranteeing actionable escalation on stale heartbeats (`> 30h`), failed drift plans, or DLQ message deposits.
- **Fail-Closed Shift-Left Discipline (`OPS05-BP02`):** Enforce OPSEC, HCL formatting, YAML validation, and Checkov PaC locally before commits ever reach `origin/master`.

---

## 3. Considered Options

### A. Drift Schedule Reliability & Dead-Man's-Switch

1. **Option A1 — EventBridge Scheduler Calling GitHub `workflow_dispatch` API Directly**
   - _Pros:_ Minute-exact scheduling immune to GitHub cron jitter and 60-day auto-pause.
   - _Cons:_ Requires provisioning, storing, and rotating a static GitHub PAT in AWS—violating zero-static-secret hygiene (`ADR-002`).
2. **Option A2 — Off-Minute Cron (`23 10 * * *`) + `concurrency:` + AWS EventBridge Scheduler Dead-Man's-Switch (`Selected`)**
   - _Pros:_ Zero GitHub PATs in AWS; downstream `publish-heartbeat` fan-in job writes aggregate status via existing OIDC role to a single-ARN SSM Standard Parameter (`/forrad/governance/drift-audit-heartbeat`); EventBridge Scheduler (`cron(0 7 * * ? *)`, `America/Chicago`) + `arm64` Lambda (`128 MB`, `15s`) + SQS DLQ + Always Free CloudWatch Alarm (`1/10`) detect both silent drops (`> 30h`) and failed audits at **`$0.00/month`**.
   - _Cons:_ Retains best-effort GitHub cron timing (mitigated cleanly by the `30h` staleness window).

### B. DynamoDB Hot-Path Cost Protection

1. **Option B1 — Switch `forrad-hybrid-telemetry-state-dev` to Fixed `PROVISIONED` (`10 WCU / 5 RCU`)**
   - _Pros:_ Drops active 24/7 DynamoDB bill from `~$0.11/mo` to `$0.00/mo` inside the 25 WCU/RCU Always Free pool.
   - _Cons:_ Trades away instant serverless storm/IoT burst elasticity to save `$0.11/month`, or risks cost overruns if Application Auto Scaling scales above 25 WCUs.
2. **Option B2 — Retain `PAY_PER_REQUEST` + Native `on_demand_throughput` Circuit Breaker (`Selected`)**
   - _Pros:_ Keeps `$0.00/mo` idle and instant elastic scaling, matches `telemetry_sync.py`'s `50 WRU/s` backlog burst pace (`770×` nominal `0.065 WRU/s` load), caps a 24-hour infinite-loop bug at **`$2.70`** writes / **`$1.08`** reads (well inside the `$5.00` org cap), applies in-place with zero downtime, and adds **`$0.00/mo`**.
   - _Cons:_ Retains `~$0.11/mo` steady active spend at current 4-station telemetry volume.

### C. Local Human-Error Prevention

1. **Option C1 — Rely Solely on Post-Push GitHub Actions (`shift-left-pac.yml`)**
   - _Pros:_ Zero local workstation setup.
   - _Cons:_ Leaked secrets or account IDs enter public Git history before CI rejects them.
2. **Option C2 — Version-Controlled `scripts/git-hooks/pre-commit` + Untracked `.git/opsec-denylist` (`Selected`)**
   - _Pros:_ Blocks forbidden artifacts (`.tfstate`, `tfplan.bin`, `.tfvars`, `backend.hcl`, `.key`), structural private keys/12-digit ARNs, personal denylist strings, unformatted `.tf`, broken workflow YAML, and Checkov failures _before_ commit creation—at **`$0.00/month`** with zero secrets committed inside the hook itself.
   - _Cons:_ Requires a one-time 2-line local bootstrap on fresh clones (`core.hooksPath` is not replicated by `git clone`).

---

## 4. Decision Outcome & Implemented Controls

1. **CI/CD Supply-Chain & Concurrency Hardening (`5c0fd4c`, `3ce7dd2`):**
   - Shifted `.github/workflows/drift-detection.yml` off `:00` to `23 10 * * *`, added `concurrency: { group: platform-drift-detection, cancel-in-progress: false }`, and re-pinned `actions/checkout@v6`, `hashicorp/setup-terraform@v4`, and `aws-actions/configure-aws-credentials@v6` to immutable Node 24-native 40-char commit SHAs.
2. **Zero-Secret EventBridge Scheduler Drift Watchdog & Free DLQ Alarm (`62bda87`, `dfc04f9`):**
   - Provisioned `/forrad/governance/drift-audit-heartbeat` (SSM Standard Parameter with `lifecycle { ignore_changes = [value] }`) and scoped `GitHubActionsLandingZoneRole` to single-ARN `ssm:PutParameter`.
   - Deployed `forrad-drift-heartbeat-watchdog` (`python3.13`, `arm64`, `128 MB`, `15s`, `365`-day log retention, X-Ray Active, SQS Standard DLQ) triggered daily at `07:00 America/Chicago`.
   - Added `forrad-drift-heartbeat-watchdog-dlq-nonempty` (`AWS/SQS ApproximateNumberOfMessagesVisible >= 1`, `period = 300`, `treat_missing_data = "notBreaching"`, `1/10` Always Free alarms) and hardened `aws_sns_topic_policy.allow_eventbridge_publish` with dual confused-deputy-protected statements (`AllowEventBridgePublish` + `AllowCloudWatchDLQAlarmPublish`).
3. **DynamoDB On-Demand Blast-Radius Circuit Breaker (`dfc04f9`):**
   - Parameterized `dynamodb_max_write_request_units = 50` and `dynamodb_max_read_request_units = 100` in `spoke-vending/variables.tf` and attached `on_demand_throughput` in-place to `aws_dynamodb_table.hybrid_telemetry` (leaving `warm_throughput` omitted to prevent provider drift).
4. **Version-Controlled Fail-Closed Pre-Commit Gate (`d095536`):**
   - Committed `scripts/git-hooks/pre-commit` enforcing artifact denylists, structural secret/ARN regexes, local `.git/opsec-denylist`, `terraform fmt -check`, PyYAML syntax checks, and targeted Checkov scans (with `--external-checks-dir governance/policies` on `spoke-vending/`).

### Fresh-Clone Workstation Bootstrap (`OPS05-BP02`)

Run once after cloning on any new workstation to arm the fail-closed hook and seed your private local denylist (never committed to Git):

```bash
git config core.hooksPath scripts/git-hooks
printf '# Local-only OPSEC denylist (untracked)\n%s\n' "$(aws sts get-caller-identity --query Account --output text)" > .git/opsec-denylist
```
