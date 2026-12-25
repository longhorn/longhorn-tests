variable "lh_aws_access_key" {
  type        = string
  description = "AWS ACCESS_KEY"
}

variable "lh_aws_secret_key" {
  type        = string
  description = "AWS SECRET_KEY"
}

variable "aws_region" {
  type        = string
  default     = "us-east-1"
}

variable "aws_availability_zone" {
  type        = string
  default     = "us-east-1a"
}

variable "lh_aws_vpc_name" {
  type        = string
  default     = "vpc-lh-tests"
}

variable "arch" {
  type        = string
  description = "available values (amd64, arm64)"
  default     = "amd64"
}

variable "os_distro_version" {
  type        = string
  default     = "16-1"
}

variable "aws_ami_sles_account_number" {
  type        = string
  default     = "amazon"
}

variable "lh_aws_instance_count_controlplane" {
  type        = number
  default     = 1
}

variable "lh_aws_instance_count_worker" {
  type        = number
  default     = 3
}

variable "lh_aws_instance_name_controlplane" {
  type        = string
  default     = "lh-tests-controlplane"
}

variable "lh_aws_instance_type_controlplane" {
  type        = string
  description = "Recommended instance types t2.xlarge for amd64 & a1.2xlarge for arm64"
  default     = "t2.xlarge"
}

variable "lh_aws_instance_type_worker" {
  type        = string
  description = "Recommended instance types t2.xlarge for amd64 & a1.2xlarge for arm64"
  default     = "t2.xlarge"
}

variable "lh_aws_instance_cpu_credits" {
  type        = string
  description = "CPU credit option for the instance, available values (unlimited, standard)"
  default     = "unlimited"

  validation {
    condition     = contains(["unlimited", "standard"], var.lh_aws_instance_cpu_credits)
    error_message = "lh_aws_instance_cpu_credits must be either \"unlimited\" or \"standard\"."
  }
}

variable "block_device_size_controlplane" {
  type        = number
  default     = 64
}

variable "aws_ssh_public_key_file_path" {
  type        = string
  default     = "~/.ssh/id_rsa.pub"
}

variable "aws_ssh_private_key_file_path" {
  type        = string
  default     = "~/.ssh/id_rsa"
}

variable "lh_aws_instance_name_worker" {
  type        = string
  default     = "lh-tests-worker"
}

variable "block_device_size_worker" {
  type        = number
  default     = 40
}

variable "k8s_distro_name" {
  type        = string
  default     = "k3s"
  description = "kubernetes distro version to install [k3s, rke2]  (default: k3s)"
}

variable "k8s_distro_version" {
  type        = string
  default     = "v1.34.2+k3s1"
  description = <<-EOT
    kubernetes version that will be deployed
    k3s: (default: v1.34.2+k3s1)
    rke2: (default: v1.34.2+rke2r1)
  EOT
}

variable "use_hdd" {
  type    = bool
  default = false
}

variable "create_load_balancer" {
  type    = bool
  default = false
}

variable "cis_hardening" {
  type    = bool
  default = false
}

variable "resources_owner" {
  type        = string
  default     = "longhorn-infra"
}

variable "custom_ssh_public_key" {
  type      = string
  default   = ""
  sensitive = true
}

variable "extra_block_device" {
  type = bool
  default = true
}

variable "extra_local_engine_disk" {
  type    = bool
  default = false
}

variable "network_stack" {
  type      = string
  default   = "ipv4"
  validation {
    condition     = contains(["ipv4", "ipv6", "dual-stack-ipv4-first", "dual-stack-ipv6-first"], var.network_stack)
    error_message = "network_stack must be one of ipv4, ipv6, dual-stack-ipv4-first or dual-stack-ipv6-first"
  }
}

variable "cni" {
  type      = string
  default   = "default"
}

variable "debug_cidr" {
  type        = string
  description = "Extra CIDR range (IPv4 or IPv6) allowed to access the test resources for debugging, 0.0.0.0/0 and ::/0 are rejected"
  default     = ""

  validation {
    condition     = var.debug_cidr == "" || (can(cidrhost(var.debug_cidr, 0)) && !contains(["0.0.0.0/0", "::/0"], var.debug_cidr))
    error_message = "The debug_cidr value must be a single valid CIDR and must not be 0.0.0.0/0 or ::/0."
  }
}

variable "airgap" {
  type        = bool
  description = "Create a private registry inside the cluster's VPC for airgap tests"
  default     = false
}

variable "registry_aws_instance_type" {
  type        = string
  description = "Instance type of the private registry"
  default     = "t2.micro"
}

variable "docker_hub_username" {
  type      = string
  sensitive = true
  default   = ""
}

variable "docker_hub_password" {
  type      = string
  sensitive = true
  default   = ""
}

variable "longhorn_version" {
  type        = string
  description = "Longhorn branch or tag whose images are loaded into the private registry"
  default     = "master"
}
