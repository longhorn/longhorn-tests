output "load_balancer_url" {
  depends_on = [
    aws_lb.lh_aws_lb
  ]

  value = var.create_load_balancer ? aws_lb.lh_aws_lb[0].dns_name : null
}

output "instance_mapping" {
  value = jsonencode(
    concat(
      [
        for controlplane_instance in aws_instance.lh_aws_instance_controlplane : {
          "name" = controlplane_instance.private_dns,
          "id"   = controlplane_instance.id
        }
      ],
      [
        for worker_instance in aws_instance.lh_aws_instance_worker : {
          "name" = worker_instance.private_dns,
          "id"   = worker_instance.id
        }
      ]
    )
  )
}

output "local_engine_node" {
  depends_on = [
    aws_volume_attachment.lh_aws_local_engine_volume_att
  ]

  # the Kubernetes node name, same as the keys of instance_mapping
  value = var.extra_local_engine_disk ? split(".", aws_instance.lh_aws_instance_worker[0].private_dns)[0] : ""
}

data "aws_ec2_instance_type" "worker" {
  count         = var.extra_local_engine_disk ? 1 : 0
  instance_type = var.lh_aws_instance_type_worker
}

# the paths of the two EBS volumes attached to the local engine node as /dev/xvdh and /dev/xvdi. A Nitro instance
# exposes a volume as an NVMe device with the volume ID as its serial number, so use the stable by-id link. A Xen
# instance (e.g. t2) exposes it as /dev/xvd*.
output "local_engine_disk_paths" {
  depends_on = [
    aws_volume_attachment.lh_aws_ssd_volume_att,
    aws_volume_attachment.lh_aws_local_engine_volume_att
  ]

  value = !var.extra_local_engine_disk ? [] : (
    data.aws_ec2_instance_type.worker[0].hypervisor == "nitro"
    ? [for v in [aws_ebs_volume.lh_aws_ssd_volume[0], aws_ebs_volume.lh_aws_local_engine_volume[0]] : "/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${replace(v.id, "-", "")}"]
    : ["/dev/xvdh", "/dev/xvdi"]
  )
}

output "controlplane_public_ip" {
  depends_on = [
    aws_eip.lh_aws_eip_controlplane
  ]
  value = contains(["ipv6", "dual-stack-ipv6-first"], var.network_stack) ? "[${aws_instance.lh_aws_instance_controlplane[0].ipv6_addresses[0]}]" : aws_eip.lh_aws_eip_controlplane[0].public_ip
}

output "resource_suffix" {
  depends_on = [
    random_string.random_suffix
  ]

  value = random_string.random_suffix.id
}

output "registry_url" {
  depends_on = [
    null_resource.registry_post_setup
  ]

  value = local.registry_ip
}

output "registry_username" {
  value = var.airgap ? local.registry_username : ""
}

output "registry_password" {
  value     = var.airgap ? random_string.registry_password.id : ""
  sensitive = true
}

output "registry_ca" {
  value = var.airgap ? tls_self_signed_cert.registry_ca[0].cert_pem : ""
}
