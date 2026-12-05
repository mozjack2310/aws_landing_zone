# Runbook: NEXRAD Radar Telemetry & Sensor Drift Remediation

## Runbook Info
| Runbook ID | Description | Tools Used | Special Permissions | Runbook Author | Last Updated | Escalation POC |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| RUN001 | Triage, calibrate, and remediate radar telemetry drift across NEXRAD Level III stations (KBMX, KHTX, KMOB, KMXX) and IoT Edge nodes | Podman, AWS Athena, Redis 7 ACLs, AWS SNS, Python 3.12 | AWS IAM `ForRadEdgeBrokerRole-dev` (X.509 mTLS) / Local Rootless Podman | Platform Engineering | 2026-12-05 | Principal Cloud Architect |

---

## 1. Trigger Conditions & Blast Radius
* **In-Band Trigger:** Tactical HUD status changes to `ANDON: DRIFT_DETECTED` when station latency or telemetry delta breaches Golden Storm thresholds over the 15-minute Athena sliding window (`analytics/storm_drift_detector.py`).
* **Out-of-Band Trigger:** Amazon SNS alert published to `arn:aws:sns:us-east-1:<AWS_MGMT_ACCOUNT_ID>:forrad-security-governance-alerts`.
* **Affected Scope:** Real-time Tactical HUD accuracy (`https://forradwx.app`), DynamoDB hot-path state (`forrad-hybrid-telemetry-state-dev`), and S3 Snappy Parquet Lakehouse analytics.

---

## 2. Diagnostic Procedure (Phase 1: Triage)

1. **Inspect the 15-Minute Drift Audit Systemd Status & Journal:**
   ~~~bash
   systemctl --user status forrad-drift-audit.service -l --no-pager
   journalctl --user -u forrad-drift-audit.service -n 50 --no-pager
   ~~~

2. **Query Real-Time Redis Stream Backlog (Zero Hardcoded Secrets — `SEC02-BP03`):**
   ~~~bash
   set -a && source ~/.config/containers/systemd/forrad-redis.env && set +a
   ~/aws_landing_zone/.venv/bin/python3 -c "import os, redis; r = redis.Redis(host='127.0.0.1', port=6379, username=os.environ['REDIS_USERNAME'], password=os.environ['REDIS_PASSWORD'], decode_responses=True); print('Stream Length:', r.xlen('telemetry:stream')); print('Latest Entries:', r.xrevrange('telemetry:stream', count=3))"
   ~~~

3. **Check Hot DynamoDB & Cold S3 Parquet Consumer Group Lag:**
   ~~~bash
   podman logs forrad-edge --tail 30 | grep -E "ColdDrain|CloudDrain|BackplaneHealth"
   ~~~

---

## 3. Mitigation & Remediation Steps (Phase 2: Recovery)

1. **Scenario A — Stale Poller Lock or Edge Worker Hang:**
   Release the distributed poller lock and restart `forrad-edge.service`:
   ~~~bash
   set -a && source ~/.config/containers/systemd/forrad-redis.env && set +a
   ~/aws_landing_zone/.venv/bin/python3 -c "import os, redis; r = redis.Redis(host='127.0.0.1', port=6379, username=os.environ['REDIS_USERNAME'], password=os.environ['REDIS_PASSWORD']); r.delete('lock:nws_poller')"
   systemctl --user restart forrad-edge.service
   ~~~

2. **Scenario B — Re-Verify Baseline After Chaos Injection (`OPS07-BP03`):**
   Trigger an immediate on-demand 15-minute sliding-window audit via systemd to verify all 4 stations return to `NOMINAL` and automatically clear the Tactical HUD Andon banner:
   ~~~bash
   systemctl --user start forrad-drift-audit.service
   systemctl --user status forrad-drift-audit.service -l --no-pager
   ~~~

---

## 4. Control-Plane Drift Watchdog & SQS DLQ Triage (`ADR-011`)

### 4.1 Trigger Conditions
* **Watchdog SNS Alert (`[CRITICAL] ForRadWX Drift Audit Heartbeat Alert`):** Emitted by `forrad-drift-heartbeat-watchdog` (`cron(0 7 * * ? *)`, `America/Chicago`) if `/forrad/governance/drift-audit-heartbeat` is older than `30.0` hours (`STALE_HEARTBEAT`) or records `result != "success"` (`AUDIT_FAILED`).
* **DLQ CloudWatch Alarm (`forrad-drift-heartbeat-watchdog-dlq-nonempty`):** Fires if EventBridge Scheduler or Lambda exhausts retries and deposits a failed event into `forrad-drift-heartbeat-watchdog-dlq`.

### 4.2 Triage & Verification (`$0.00` Read-Only)
~~~bash
aws ssm get-parameter --region us-east-1 --name "/forrad/governance/drift-audit-heartbeat" \
  --query 'Parameter.{LastModifiedLocal:LastModifiedDate,Value:Value}' --output json \
  | jq '{LastModifiedLocal, Payload: (.Value | fromjson)}'
gh run list --workflow=drift-detection.yml --limit 5
aws logs tail /aws/lambda/forrad-drift-heartbeat-watchdog --region us-east-1 --since 48h
aws sqs get-queue-attributes --region us-east-1 \
  --queue-url "$(aws sqs get-queue-url --region us-east-1 --queue-name forrad-drift-heartbeat-watchdog-dlq --query QueueUrl --output text)" \
  --attribute-names ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible --output table
~~~

### 4.3 Remediation Steps
1. **Stale Heartbeat (`STALE_HEARTBEAT`):** Re-enable if GitHub auto-paused (`gh workflow enable drift-detection.yml`), dispatch `gh workflow run drift-detection.yml`, and confirm SSM `LastModifiedLocal` refreshes.
2. **Failed Drift Audit (`AUDIT_FAILED`):** Inspect `gh run view <RUN_ID> --log-failed`, reconcile via Terraform (no Console click-patching), apply locally, push converged IaC, and re-run `drift-detection.yml`.
3. **DLQ Alarm Triggered:** Peek the failed payload (`aws sqs receive-message`), fix the IAM/Lambda fault in `governance/drift_watchdog.tf`, verify `HEALTHY`, and delete the resolved DLQ message so the alarm returns to `OK`.
