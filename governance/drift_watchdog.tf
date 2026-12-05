# --- 8. Zero-Secret Drift Audit Heartbeat Watchdog (Pattern 2 — $0.00/mo Idle) ---

locals {
  drift_heartbeat_param_name = "/forrad/governance/drift-audit-heartbeat"
  drift_watchdog_name        = "forrad-drift-heartbeat-watchdog"
}

# 1. Authoritative AWS Server-Timestamped Heartbeat ($0.00/mo Standard Parameter)
resource "aws_ssm_parameter" "drift_audit_heartbeat" {
  #checkov:skip=CKV2_AWS_34:Non-sensitive operational heartbeat metadata (ADR-007); avoids KMS permissions/cost for public CI status
  name        = local.drift_heartbeat_param_name
  description = "Latest GitHub Actions OIDC drift audit heartbeat (managed out-of-band by CI)"
  type        = "String"
  tier        = "Standard"
  value       = jsonencode({ result = "bootstrap", run_id = "0", run_number = "0", sha = "init", event = "terraform" })

  lifecycle {
    ignore_changes = [value]
  }
}

# Least-privilege single-ARN write grant for existing GitHub OIDC Auditor Role
resource "aws_iam_role_policy" "github_oidc_drift_heartbeat" {
  name = "GitHubActionsDriftHeartbeatWrite"
  role = aws_iam_role.github_actions_pac_drift.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "AllowDriftHeartbeatPutOnly"
        Effect   = "Allow"
        Action   = ["ssm:PutParameter"]
        Resource = aws_ssm_parameter.drift_audit_heartbeat.arn
      }
    ]
  })
}

# 2. Shared SQS Standard DLQ ($0.00/mo Free Tier, SSE-SQS encrypted)
resource "aws_sqs_queue" "drift_watchdog_dlq" {
  name                      = "${local.drift_watchdog_name}-dlq"
  message_retention_seconds = 1209600 # 14 days
  sqs_managed_sse_enabled   = true
}

# 3. Watchdog Lambda Execution Role & 365-Day Log Group ($0.00/mo)
resource "aws_cloudwatch_log_group" "drift_watchdog" {
  #checkov:skip=CKV_AWS_158:Zero-Idle FinOps baseline (ADR-003) avoids $1.00/mo KMS CMK fee for non-sensitive heartbeat logs
  name              = "/aws/lambda/${local.drift_watchdog_name}"
  retention_in_days = 365
}

resource "aws_iam_role" "drift_watchdog_lambda" {
  name = "${local.drift_watchdog_name}-lambda-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "drift_watchdog_xray" {
  role       = aws_iam_role.drift_watchdog_lambda.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

resource "aws_iam_role_policy" "drift_watchdog_lambda" {
  name = "${local.drift_watchdog_name}-least-privilege"
  role = aws_iam_role.drift_watchdog_lambda.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadHeartbeatParam"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = aws_ssm_parameter.drift_audit_heartbeat.arn
      },
      {
        Sid      = "PublishGovernanceAlert"
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = aws_sns_topic.security_governance_alerts.arn
      },
      {
        Sid      = "WriteFailedEventToDLQ"
        Effect   = "Allow"
        Action   = ["sqs:SendMessage"]
        Resource = aws_sqs_queue.drift_watchdog_dlq.arn
      },
      {
        Sid      = "WriteWatchdogLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.drift_watchdog.arn}:*"
      }
    ]
  })
}

data "archive_file" "drift_watchdog_zip" {
  type        = "zip"
  output_path = "${path.module}/.build/drift_watchdog.zip"

  source {
    content  = file("${path.module}/lambda/drift_watchdog.py")
    filename = "drift_watchdog.py"
  }
}

resource "aws_lambda_function" "drift_watchdog" {
  #checkov:skip=CKV_AWS_115:Single daily scheduled execution; avoids unreserved concurrency quota errors on low-quota accounts
  #checkov:skip=CKV_AWS_117:Zero-Idle FinOps baseline (ADR-003) avoids $32/mo NAT Gateway or $7.20/mo VPC Endpoints for AWS API calls
  #checkov:skip=CKV_AWS_173:Non-secret operational configuration only; avoids $1.00/mo KMS CMK fee
  #checkov:skip=CKV_AWS_272:Git-tracked single-file watchdog; AWS Signer profile deferred for dev FinOps baseline
  function_name    = local.drift_watchdog_name
  description      = "Zero-secret dead-man's switch alerting via SNS if GitHub Actions drift audit goes stale (>30h) or fails"
  role             = aws_iam_role.drift_watchdog_lambda.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "drift_watchdog.lambda_handler"
  filename         = data.archive_file.drift_watchdog_zip.output_path
  source_code_hash = data.archive_file.drift_watchdog_zip.output_base64sha256
  memory_size      = 128
  timeout          = 15

  dead_letter_config {
    target_arn = aws_sqs_queue.drift_watchdog_dlq.arn
  }

  tracing_config {
    mode = "Active"
  }

  environment {
    variables = {
      HEARTBEAT_PARAM_NAME = aws_ssm_parameter.drift_audit_heartbeat.name
      SNS_TOPIC_ARN        = aws_sns_topic.security_governance_alerts.arn
      MAX_STALE_HOURS      = "30"
    }
  }

  depends_on = [aws_cloudwatch_log_group.drift_watchdog]
}

# 4. EventBridge Scheduler (Daily 07:00 America/Chicago — 14M Free Invocations/mo)
resource "aws_iam_role" "drift_watchdog_scheduler" {
  name = "${local.drift_watchdog_name}-scheduler-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = {
          "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          "aws:SourceArn"     = "arn:aws:scheduler:${var.aws_region}:${data.aws_caller_identity.current.account_id}:schedule-group/default"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "drift_watchdog_scheduler" {
  name = "${local.drift_watchdog_name}-invoke-lambda"
  role = aws_iam_role.drift_watchdog_scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "InvokeWatchdogLambda"
        Effect   = "Allow"
        Action   = ["lambda:InvokeFunction"]
        Resource = aws_lambda_function.drift_watchdog.arn
      },
      {
        Sid      = "SendScheduleFailuresToDLQ"
        Effect   = "Allow"
        Action   = ["sqs:SendMessage"]
        Resource = aws_sqs_queue.drift_watchdog_dlq.arn
      }
    ]
  })
}

resource "aws_scheduler_schedule" "drift_watchdog_daily" {
  #checkov:skip=CKV_AWS_297:Zero-Idle FinOps baseline (ADR-003) avoids $1.00/mo KMS CMK fee for non-sensitive daily heartbeat schedule
  name                         = local.drift_watchdog_name
  group_name                   = "default"
  description                  = "Daily 07:00 America/Chicago check verifying GitHub Actions OIDC drift audit heartbeat freshness"
  schedule_expression          = "cron(0 7 * * ? *)"
  schedule_expression_timezone = "America/Chicago"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.drift_watchdog.arn
    role_arn = aws_iam_role.drift_watchdog_scheduler.arn

    dead_letter_config {
      arn = aws_sqs_queue.drift_watchdog_dlq.arn
    }

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 3
    }
  }

  depends_on = [aws_iam_role_policy.drift_watchdog_scheduler]
}

# 5. SQS DLQ Visibility Alarm (1/10 Always Free Standard CloudWatch Alarms — $0.00/mo)
resource "aws_cloudwatch_metric_alarm" "drift_watchdog_dlq" {
  alarm_name          = "${local.drift_watchdog_name}-dlq-nonempty"
  alarm_description   = "Alerts via SNS if EventBridge Scheduler or Lambda deposits a failed watchdog invocation into the SQS DLQ"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  datapoints_to_alarm = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.security_governance_alerts.arn]

  dimensions = {
    QueueName = aws_sqs_queue.drift_watchdog_dlq.name
  }
}

output "drift_watchdog_lambda_arn" {
  value = aws_lambda_function.drift_watchdog.arn
}

output "drift_heartbeat_ssm_parameter" {
  value = aws_ssm_parameter.drift_audit_heartbeat.name
}

output "drift_watchdog_dlq_alarm_arn" {
  value = aws_cloudwatch_metric_alarm.drift_watchdog_dlq.arn
}