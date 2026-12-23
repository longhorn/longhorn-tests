variable "lab_url" {
  type        = string
  description = "LAB URL"
  sensitive   = true
}

variable "lab_access_key" {
  type        = string
  description = "LAB ACCESS_KEY"
  sensitive   = true
}

variable "lab_secret_key" {
  type        = string
  description = "LAB SECRET_KEY"
  sensitive   = true
}

variable "ssh_public_key_file_path" {
  type    = string
  default = "~/.ssh/id_rsa.pub"
}

variable "arch" {
  type        = string
  description = "available values (amd64, arm64)"
  default     = "amd64"
}

variable "os_distro_version" {
  type    = string
  default = "6.0"
}

variable "k8s_distro_name" {
  type        = string
  default     = "rke2"
  description = "kubernetes distro version to install [rke2, k3s]  (default: rke2)"
}

variable "k8s_distro_version" {
  type        = string
  default     = "v1.32.11+rke2r1"
  description = <<-EOT
    kubernetes version that will be deployed
    k3s: (default: v1.32.11+k3s1)
    rke2: (default: v1.32.11+rke2r1)
  EOT
}

variable "registration_code" {
  type      = string
  sensitive = true
}

variable "custom_ssh_public_key" {
  type      = string
  default   = ""
  sensitive = true
}

variable "block_device_size_controlplane" {
  type    = number
  default = 80
}

variable "block_device_size_worker" {
  type    = number
  default = 40
}

variable "harvester_affinity_nodes" {
  type        = list(string)
  default     = []
  description = "Harvester nodes where VMs can be scheduled (leave empty [] for default unconstrained scheduling)"
}

variable "extra_local_engine_disk" {
  type    = bool
  default = false
}
