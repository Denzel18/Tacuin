variable "project_id" {
  description = "Google Cloud project ID (e.g. tacuin-123456)"
  type        = string
}

variable "region" {
  description = "Region: europe-west8 = Milan"
  type        = string
  default     = "europe-west8"
}

variable "zone" {
  description = "Zone within the region"
  type        = string
  default     = "europe-west8-a"
}

variable "name" {
  description = "VM name and resource prefix"
  type        = string
  default     = "tacuin"
}

variable "machine_type" {
  description = "e2-small (2 GB) is enough for Tacuìn + receipt scanning; e2-micro (1 GB) only without receipts"
  type        = string
  default     = "e2-small"
}

variable "disk_size_gb" {
  description = "System and data disk (GB)"
  type        = number
  default     = 20
}

variable "image" {
  description = "Operating system image"
  type        = string
  default     = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
}

variable "admin_members" {
  description = "Who can SSH in (via IAP), e.g. [\"user:you@gmail.com\"]. Project owners already can."
  type        = list(string)
  default     = []
}

variable "backup_retention_days" {
  description = "After how many days the backups in the bucket are deleted (0 = never)"
  type        = number
  default     = 365
}

variable "snapshot_retention_days" {
  description = "How many days to keep the automatic disk snapshots"
  type        = number
  default     = 14
}

variable "deletion_protection" {
  description = "Prevents deleting the VM by mistake (even with terraform destroy)"
  type        = bool
  default     = true
}

variable "billing_account" {
  description = "Optional: billing account ID (XXXXXX-XXXXXX-XXXXXX) to create a spending alert"
  type        = string
  default     = ""
}

variable "budget_amount" {
  description = "Monthly spending alert (in the billing account currency)"
  type        = number
  default     = 30
}
