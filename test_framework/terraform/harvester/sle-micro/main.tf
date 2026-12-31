terraform {
  required_providers {
    rancher2 = {
      source  = "rancher/rancher2"
      version = "~> 8.5.0"
    }
  }
}

provider "rancher2" {
  api_url    = var.lab_url
  insecure   = true
  access_key = var.lab_access_key
  secret_key = var.lab_secret_key
}

resource "random_string" "random_suffix" {
  length  = 8
  special = false
  lower   = true
  upper   = false
}

data "rancher2_cluster_v2" "hal-cluster" {
  name = "hal"
}

resource "rancher2_cloud_credential" "e2e-credential" {
  name = "e2e-credential-${random_string.random_suffix.id}"
  harvester_credential_config {
    cluster_id         = data.rancher2_cluster_v2.hal-cluster.cluster_v1_id
    cluster_type       = "imported"
    kubeconfig_content = data.rancher2_cluster_v2.hal-cluster.kube_config
  }
}

resource "rancher2_machine_config_v2" "e2e-machine-config-controlplane" {

  generate_name = "e2e-machine-config-controlplane-${random_string.random_suffix.id}"

  depends_on = [rancher2_cloud_credential.e2e-credential]

  harvester_config {

    vm_namespace = "longhorn-qa"

    cpu_count   = "4"
    memory_size = "16"

    vm_affinity = length(var.harvester_affinity_nodes) > 0 ? base64encode(jsonencode({
      nodeAffinity = {
        requiredDuringSchedulingIgnoredDuringExecution = {
          nodeSelectorTerms = [
            {
              matchExpressions = [
                {
                  key      = "kubernetes.io/hostname"
                  operator = "In"
                  values   = var.harvester_affinity_nodes
                }
              ]
            }
          ]
        }
      }
    })) : null

    disk_info = <<EOF
    {
        "disks": [{
            "imageName": "longhorn-qa/image-77r6c",
            "size": ${var.block_device_size_controlplane},
            "bootOrder": 1
        }]
    }
    EOF

    network_info = <<EOF
    {
        "interfaces": [{
            "networkName": "longhorn-qa/vlan-2011"
        }]
    }
    EOF

    ssh_user = "sles"

    user_data = <<EOF
#cloud-config
ssh_authorized_keys:
  - >-
    ${file(var.ssh_public_key_file_path)}
  - ${var.custom_ssh_public_key}
runcmd:
  - - systemctl
    - enable
    - '--now'
    - qemu-guest-agent.service
EOF
  }
}

resource "rancher2_machine_config_v2" "e2e-machine-config-worker" {

  generate_name = "e2e-machine-config-worker-${random_string.random_suffix.id}"

  depends_on = [rancher2_cloud_credential.e2e-credential]

  harvester_config {

    vm_namespace = "longhorn-qa"

    cpu_count   = "4"
    memory_size = "16"

    vm_affinity = length(var.harvester_affinity_nodes) > 0 ? base64encode(jsonencode({
      nodeAffinity = {
        requiredDuringSchedulingIgnoredDuringExecution = {
          nodeSelectorTerms = [
            {
              matchExpressions = [
                {
                  key      = "kubernetes.io/hostname"
                  operator = "In"
                  values   = var.harvester_affinity_nodes
                }
              ]
            }
          ]
        }
      }
    })) : null

    disk_info = <<EOF
    {
        "disks": [{
            "imageName": "longhorn-qa/image-77r6c",
            "size": ${var.block_device_size_worker},
            "bootOrder": 1
        },
        {
            "storageClassName": "harvester-longhorn",
            "size": ${var.block_device_size_worker},
            "bootOrder": 2
        }%{ if var.extra_local_engine_disk },
        {
            "storageClassName": "harvester-longhorn",
            "size": ${var.block_device_size_worker},
            "bootOrder": 3
        }%{ endif }]
    }
    EOF

    network_info = <<EOF
    {
        "interfaces": [{
            "networkName": "longhorn-qa/vlan-2011"
        }]
    }
    EOF

    ssh_user = "sles"

    user_data = <<EOF
#cloud-config
ssh_authorized_keys:
  - >-
    ${file(var.ssh_public_key_file_path)}
  - ${var.custom_ssh_public_key}
runcmd:
  - transactional-update register -r ${var.registration_code}
  - transactional-update pkg install -y qemu-guest-agent iptables open-iscsi nfs-client cryptsetup device-mapper
  - - systemctl
    - enable
    - '--now'
    - qemu-guest-agent.service
  - modprobe uio
  - modprobe uio_pci_generic
  - modprobe vfio_pci
  - modprobe nvme-tcp
  - modprobe ublk_drv || echo "ublk_drv is not available on $(uname -r), skipping"
  - modprobe dm_crypt
  - touch /etc/modules-load.d/modules.conf
  - echo uio >> /etc/modules-load.d/modules.conf
  - echo uio_pci_generic >> /etc/modules-load.d/modules.conf
  - echo vfio_pci >> /etc/modules-load.d/modules.conf
  - echo nvme-tcp >> /etc/modules-load.d/modules.conf
  - echo ublk_drv >> /etc/modules-load.d/modules.conf
  - echo dm_crypt >> /etc/modules-load.d/modules.conf
  - echo 1024 > /sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
  - echo "vm.nr_hugepages=1024" >> /etc/sysctl.conf
  - shutdown -r +1
EOF
  }
}

resource "rancher2_cluster_v2" "e2e-cluster" {

  name = "e2e-sle-micro-cluster-${random_string.random_suffix.id}"

  depends_on = [
    rancher2_cloud_credential.e2e-credential,
    rancher2_machine_config_v2.e2e-machine-config-controlplane,
    rancher2_machine_config_v2.e2e-machine-config-worker
  ]

  timeouts {
    create = "90m"
  }

  kubernetes_version = var.k8s_distro_version

  rke_config {
    machine_pools {
      name                         = "control-plane-pool"
      cloud_credential_secret_name = rancher2_cloud_credential.e2e-credential.id
      control_plane_role           = true
      etcd_role                    = true
      worker_role                  = false
      quantity                     = 1
      machine_config {
        kind = rancher2_machine_config_v2.e2e-machine-config-controlplane.kind
        name = rancher2_machine_config_v2.e2e-machine-config-controlplane.name
      }
    }
    machine_pools {
      name                         = "worker-pool"
      cloud_credential_secret_name = rancher2_cloud_credential.e2e-credential.id
      control_plane_role           = false
      etcd_role                    = false
      worker_role                  = true
      quantity                     = 3
      machine_config {
        kind = rancher2_machine_config_v2.e2e-machine-config-worker.kind
        name = rancher2_machine_config_v2.e2e-machine-config-worker.name
      }
    }
    machine_selector_config {
      config = <<EOF
        cloud-provider-name: ""
EOF
    }
    machine_global_config = <<EOF
cni: "calico"
disable-kube-proxy: false
etcd-expose-metrics: false
EOF
    upgrade_strategy {
      control_plane_concurrency = "10%"
      worker_concurrency        = "10%"
    }
    etcd {
      disable_snapshots = true
    }
    chart_values = ""
  }
}

resource "rancher2_cluster_role_template_binding" "dev-longhorn" {
  name               = "dev-longhorn-binding"
  cluster_id         = rancher2_cluster_v2.e2e-cluster.cluster_v1_id
  role_template_id   = "cluster-owner"
  group_principal_id = "github_team://3300040"
}

resource "rancher2_cluster_role_template_binding" "qa-longhorn" {
  name               = "qa-longhorn-binding"
  cluster_id         = rancher2_cluster_v2.e2e-cluster.cluster_v1_id
  role_template_id   = "cluster-owner"
  group_principal_id = "github_team://10714512"
}

output "kube_config" {
  value     = rancher2_cluster_v2.e2e-cluster.kube_config
  sensitive = true
}

output "cluster_id" {
  value = data.rancher2_cluster_v2.hal-cluster.cluster_v1_id
}
