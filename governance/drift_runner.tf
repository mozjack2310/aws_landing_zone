# ==============================================================================
# Layer 2 Governance: Deterministic AWS CodeBuild Drift Runner (ADR-011)
# Replaces best-effort GitHub Actions `on: schedule` with ±1s EventBridge
# Scheduler -> CodeBuild Lambda compute ($0.00/mo Always Free, zero GitHub PAT).
# ==============================================================================

locals {
  drift_runner_name         = "forrad-platform-drift-runner"
  drift_runner_tfvar_prefix = "/forrad/governance/tf-vars"
  tf_state_bucket_name      = "corp-platform-tfstate-${data.aws_caller_identity.current.account_id}-us-east-1"
}

resource "aws_cloudwatch_log_group" "drift_runner" {
  # checkov:skip=CKV_AWS_158:Zero-Idle FinOps baseline (ADR-007) avoids $1.00/mo KMS CMK fee for non-sensitive drift plan logs
  name              = "/aws/codebuild/${local.drift_runner_name}"
  retention_in_days = 365
}

resource "aws_iam_role" "codebuild_drift_runner" {
  name        = "ForRadCodeBuildDriftRunnerRole"
  description = "Least-privilege execution role for daily deterministic 4-layer Terraform drift detection (ADR-011)"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowCodeBuildAssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "codebuild.amazonaws.com"
        }
        Action = "sts:AssumeRole"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "codebuild_drift_readonly" {
  role       = aws_iam_role.codebuild_drift_runner.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "codebuild_drift_execution" {
  name = "ForRadCodeBuildDriftExecution"
  role = aws_iam_role.codebuild_drift_runner.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowCodeBuildCloudWatchLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = [
          aws_cloudwatch_log_group.drift_runner.arn,
          "${aws_cloudwatch_log_group.drift_runner.arn}:*"
        ]
      },
      {
        Sid    = "AllowS3StateAndNativeLockfile"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::${local.tf_state_bucket_name}",
          "arn:aws:s3:::${local.tf_state_bucket_name}/*"
        ]
      },
      {
        Sid    = "AllowKMSDecryptForStateAndSSM"
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:DescribeKey"
        ]
        Resource = [
          "arn:aws:kms:${var.aws_region}:${data.aws_caller_identity.current.account_id}:key/*"
        ]
        Condition = {
          StringEquals = {
            "kms:ViaService" = [
              "s3.${var.aws_region}.amazonaws.com",
              "ssm.${var.aws_region}.amazonaws.com"
            ]
          }
        }
      },
      {
        Sid    = "AllowSSMHeartbeatWrite"
        Effect = "Allow"
        Action = [
          "ssm:PutParameter"
        ]
        Resource = [
          aws_ssm_parameter.drift_audit_heartbeat.arn
        ]
      },
      {
        Sid    = "AllowSSMTFVarsRead"
        Effect = "Allow"
        Action = [
          "ssm:GetParameter",
          "ssm:GetParameters"
        ]
        Resource = [
          "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter${local.drift_runner_tfvar_prefix}/budget-alert-email",
          "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter${local.drift_runner_tfvar_prefix}/allowed-edge-wan-cidrs"
        ]
      }
    ]
  })
}

resource "aws_codebuild_project" "platform_drift_runner" {
  # checkov:skip=CKV_AWS_147:Zero-Idle FinOps baseline (ADR-007) uses NO_ARTIFACTS and AWS-managed encryption to avoid $1.00/mo KMS CMK fee
  name                   = local.drift_runner_name
  description            = "Deterministic daily Terraform drift auditor across bootstrap, governance, network-hub, and spoke-vending (ADR-011)"
  service_role           = aws_iam_role.codebuild_drift_runner.arn
  source_version         = "master"
  concurrent_build_limit = 1

  artifacts {
    type = "NO_ARTIFACTS"
  }

  environment {
    compute_type                = "BUILD_LAMBDA_1GB"
    image                       = "aws/codebuild/amazonlinux-aarch64-lambda-standard:python3.12"
    type                        = "ARM_LAMBDA_CONTAINER"
    image_pull_credentials_type = "CODEBUILD"
    privileged_mode             = false

    environment_variable {
      name  = "AWS_REGION"
      value = var.aws_region
      type  = "PLAINTEXT"
    }

    environment_variable {
      name  = "TF_STATE_BUCKET"
      value = local.tf_state_bucket_name
      type  = "PLAINTEXT"
    }

    environment_variable {
      name  = "HEARTBEAT_PARAM_NAME"
      value = aws_ssm_parameter.drift_audit_heartbeat.name
      type  = "PLAINTEXT"
    }

    environment_variable {
      name  = "TRIGGER_EVENT"
      value = "codebuild_manual"
      type  = "PLAINTEXT"
    }

    environment_variable {
      name  = "TF_VAR_budget_alert_email"
      value = "${local.drift_runner_tfvar_prefix}/budget-alert-email"
      type  = "PARAMETER_STORE"
    }

    environment_variable {
      name  = "TF_VAR_allowed_edge_wan_cidrs"
      value = "${local.drift_runner_tfvar_prefix}/allowed-edge-wan-cidrs"
      type  = "PARAMETER_STORE"
    }
  }

  logs_config {
    cloudwatch_logs {
      status     = "ENABLED"
      group_name = aws_cloudwatch_log_group.drift_runner.name
    }
  }

  source {
    type            = "GITHUB"
    location        = "https://github.com/${var.github_repo}.git"
    git_clone_depth = 1
    buildspec       = "buildspec-drift.yml"
  }
}

resource "aws_iam_role" "drift_runner_scheduler" {
  name        = "ForRadDriftRunnerSchedulerRole"
  description = "Allows EventBridge Scheduler to start the daily CodeBuild drift audit and route failures to the shared SQS DLQ"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowEventBridgeSchedulerAssume"
        Effect = "Allow"
        Principal = {
          Service = "scheduler.amazonaws.com"
        }
        Action = "sts:AssumeRole"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "drift_runner_scheduler_invoke" {
  name = "ForRadDriftRunnerSchedulerInvoke"
  role = aws_iam_role.drift_runner_scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "AllowStartDriftCodeBuild"
        Effect   = "Allow"
        Action   = ["codebuild:StartBuild"]
        Resource = [aws_codebuild_project.platform_drift_runner.arn]
      },
      {
        Sid      = "AllowSendToSharedWatchdogDLQ"
        Effect   = "Allow"
        Action   = ["sqs:SendMessage"]
        Resource = [aws_sqs_queue.drift_watchdog_dlq.arn]
      }
    ]
  })
}

resource "aws_scheduler_schedule" "drift_runner_daily" {
  # checkov:skip=CKV_AWS_297:Zero-Idle FinOps baseline (ADR-007) avoids $1.00/mo KMS CMK fee for non-sensitive daily drift runner schedule
  name                         = "forrad-platform-drift-runner-daily"
  description                  = "Daily 04:23 America/Chicago deterministic Terraform drift audit via AWS CodeBuild Lambda compute (ADR-011)"
  schedule_expression          = "cron(23 4 * * ? *)"
  schedule_expression_timezone = "America/Chicago"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:codebuild:startBuild"
    role_arn = aws_iam_role.drift_runner_scheduler.arn

    input = jsonencode({
      ProjectName = aws_codebuild_project.platform_drift_runner.name
      EnvironmentVariablesOverride = [
        {
          Name  = "TRIGGER_EVENT"
          Value = "aws_eventbridge_schedule"
          Type  = "PLAINTEXT"
        }
      ]
    })

    dead_letter_config {
      arn = aws_sqs_queue.drift_watchdog_dlq.arn
    }

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 2
    }
  }
}

output "drift_runner_project_name" {
  value = aws_codebuild_project.platform_drift_runner.name
}

output "drift_runner_schedule_arn" {
  value = aws_scheduler_schedule.drift_runner_daily.arn
}
