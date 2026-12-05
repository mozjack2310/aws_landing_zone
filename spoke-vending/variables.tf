variable "aws_region" {
  type        = string
  description = "Target AWS deployment region"
  default     = "us-east-1"

  validation {
    condition     = contains(["us-east-1", "us-east-2"], var.aws_region)
    error_message = "Deployment restricted to us-east-1 or us-east-2 per SCP-01."
  }
}

variable "environment" {
  type        = string
  description = "Workload environment tier"
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod", "sandbox"], var.environment)
    error_message = "Environment must be dev, staging, prod, or sandbox."
  }
}

variable "vpc_cidr" {
  type        = string
  description = "Spoke VPC CIDR block from corporate supernet 10.100.0.0/16"
  default     = "10.100.16.0/20"
}

variable "enable_tgw_attachment" {
  type        = bool
  description = "Controls active TGW attachment. Default false to prevent $36/mo idle charge in Phase 1."
  default     = false
}

variable "transit_gateway_id" {
  type        = string
  description = "Transit Gateway ID when enable_tgw_attachment is true"
  default     = ""
}

variable "enable_flow_logs" {
  type        = bool
  description = "Controls VPC Flow Logs to S3. Default false until Log Archive bucket is active."
  default     = false
}

variable "log_archive_s3_bucket_arn" {
  type        = string
  description = "Centralized S3 Log Archive bucket ARN (ADR-003)"
  default     = "arn:aws:s3:::corp-platform-central-logs-logarchive"
}


variable "allowed_edge_wan_cidrs" {
  description = "Approved public WAN egress CIDR blocks permitted to assume and execute ForRadEdgeBrokerRole-dev"
  type        = list(string)
  validation {
    condition     = length(var.allowed_edge_wan_cidrs) > 0 && alltrue([for cidr in var.allowed_edge_wan_cidrs : can(cidrhost(cidr, 0))])
    error_message = "allowed_edge_wan_cidrs must contain at least one valid IPv4 CIDR notation block (e.g., x.x.x.x/32)."
  }
}


variable "target_account_role_arn" {
  type        = string
  description = "Optional cross-account IAM Role ARN (e.g., OrganizationAccountAccessRole) to assume when deploying into a vended member account. Defaults to empty string for local canary execution."
  default     = ""

  validation {
    condition     = var.target_account_role_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:role/.+$", var.target_account_role_arn))
    error_message = "target_account_role_arn must be empty or a valid IAM Role ARN (arn:aws:iam::<12-digit-id>:role/<name>)."
  }
}

variable "create_local_trust_anchor" {
  type        = bool
  description = "Provision an account-local IAM Roles Anywhere Trust Anchor from certs/forrad-root-ca.pem (required for vended member accounts; false in management canary to reuse governance anchor)."
  default     = false
}

variable "governance_state_bucket" {
  description = "Optional override for the Layer 2 governance remote state S3 bucket (set explicitly in Stage 4 member accounts)."
  type        = string
  default     = ""
  nullable    = false
}

variable "dynamodb_max_write_request_units" {
  description = "On-Demand WRU/sec blast-radius circuit breaker for hybrid_telemetry (-1 removes limit)"
  type        = number
  default     = 50 # 770x current load; caps a 24h runaway write loop at $2.70 ($0.00/mo idle)

  validation {
    condition     = var.dynamodb_max_write_request_units == -1 || (var.dynamodb_max_write_request_units >= 1 && var.dynamodb_max_write_request_units <= 1000)
    error_message = "Must be -1 (unlimited) or between 1 and 1000 WRU/s for dev blast-radius control."
  }
}

variable "dynamodb_max_read_request_units" {
  description = "On-Demand RRU/sec blast-radius circuit breaker for hybrid_telemetry (-1 removes limit)"
  type        = number
  default     = 100 # Caps a 24h runaway read loop at $1.08 ($0.00/mo idle)

  validation {
    condition     = var.dynamodb_max_read_request_units == -1 || (var.dynamodb_max_read_request_units >= 1 && var.dynamodb_max_read_request_units <= 2000)
    error_message = "Must be -1 (unlimited) or between 1 and 2000 RRU/s for dev blast-radius control."
  }
}