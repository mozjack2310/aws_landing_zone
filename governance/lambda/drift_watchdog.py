import json
import os
from datetime import datetime, timezone
import boto3
from botocore.exceptions import ClientError

ssm = boto3.client("ssm")
sns = boto3.client("sns")

PARAM_NAME = os.environ["HEARTBEAT_PARAM_NAME"]
SNS_TOPIC_ARN = os.environ["SNS_TOPIC_ARN"]
MAX_STALE_HOURS = float(os.environ.get("MAX_STALE_HOURS", "30"))


def lambda_handler(event, context):
    now = datetime.now(timezone.utc)
    simulate_fault = isinstance(event, dict) and bool(event.get("simulate_fault", False))

    try:
        param = ssm.get_parameter(Name=PARAM_NAME)["Parameter"]
        last_mod = param["LastModifiedDate"].astimezone(timezone.utc)
        age_hours = round((now - last_mod).total_seconds() / 3600.0, 2)
        raw_val = param["Value"]
    except ClientError as exc:
        msg = f"CRITICAL: Unable to read SSM heartbeat {PARAM_NAME}: {exc}"
        sns.publish(TopicArn=SNS_TOPIC_ARN, Subject="[CRITICAL] ForRadWX Drift Watchdog Error", Message=msg)
        return {"status": "ALERT_SENT", "reason": "ssm_read_error"}

    try:
        payload = json.loads(raw_val)
    except json.JSONDecodeError:
        payload = {"result": "invalid_json", "raw": raw_val}

    result = payload.get("result", "unknown")
    reasons = []
    if simulate_fault:
        reasons.append("CONTROLLED_CHAOS_DRILL (REL12-BP04 simulate_fault=true)")
    if age_hours > MAX_STALE_HOURS:
        reasons.append(f"STALE_HEARTBEAT ({age_hours}h > {MAX_STALE_HOURS}h threshold; GitHub cron dropped or 60-day paused)")
    if result not in ("success", "bootstrap"):
        reasons.append(f"AUDIT_FAILED (last detect-drift result={result})")

    summary = {
        "checked_at_utc": now.isoformat(),
        "parameter": PARAM_NAME,
        "last_modified_utc": last_mod.isoformat(),
        "age_hours": age_hours,
        "max_stale_hours": MAX_STALE_HOURS,
        "last_payload": payload,
    }

    if reasons:
        alert_body = (
            "ForRadWX Zero-Secret Drift Watchdog triggered an alert.\n\n"
            f"Reasons:\n- " + "\n- ".join(reasons) + "\n\n"
            f"Details:\n{json.dumps(summary, indent=2)}\n\n"
            "Remediation: Inspect GitHub Actions (drift-detection.yml) and run `gh workflow run drift-detection.yml`."
        )
        sns.publish(
            TopicArn=SNS_TOPIC_ARN,
            Subject="[CRITICAL] ForRadWX Drift Audit Heartbeat Alert",
            Message=alert_body,
        )
        print(json.dumps({"status": "ALERT_SENT", "reasons": reasons, **summary}))
        return {"status": "ALERT_SENT", "reasons": reasons, **summary}

    print(json.dumps({"status": "HEALTHY", **summary}))
    return {"status": "HEALTHY", **summary}
