#!/usr/bin/env bash

set -x

if [[ ${TF_VAR_arch} == "amd64" ]]; then
  terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} init
  terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} apply -auto-approve -no-color
  if [[ ${TF_VAR_k8s_distro_name} == "rke" ]]; then
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} apply -auto-approve -no-color -refresh-only
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw rke_config > test_framework/rke.yml
    sleep 30
    rke up --config test_framework/rke.yml
  fi
else
  terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} init
  terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} apply -auto-approve -no-color
fi

if [[ ${LONGHORN_TEST_CLOUDPROVIDER} == "aws" ]]; then
  if [[ "${TF_VAR_create_load_balancer}" == true ]]; then
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw load_balancer_url > test_framework/load_balancer_url
  fi
  if [[ "${TF_VAR_k8s_distro_name}" == "k3s" || "${TF_VAR_k8s_distro_name}" == "rke2" ]]; then
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw instance_mapping | jq 'map({(.name | split(".")[0]): .id}) | add' | jq -s add > /tmp/instance_mapping
  fi
  terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw controlplane_public_ip > /tmp/controlplane_public_ip
  # the local data engine tests use two dedicated disks of one worker node. Only the node and the EBS volume IDs
  # are known here: the device paths depend on the instance type (Xen or Nitro) and are resolved on the node by
  # run_longhorn_e2e_test.sh once the cluster is up.
  if [[ "${TF_VAR_extra_local_engine_disk}" == true ]]; then
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw local_engine_node > /tmp/local_engine_node
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -json local_engine_volume_ids | jq -r '.[]' > /tmp/local_engine_volume_ids
    if [[ ! -s /tmp/local_engine_node ]] || [[ "$(wc -l < /tmp/local_engine_volume_ids)" -ne 2 ]]; then
      echo "failed to get the local engine node and its two volumes from terraform"
      exit 1
    fi
  fi
  # the airgap registry is created in the cluster's VPC, so its address is only known after apply
  if [[ "${TF_VAR_airgap}" == true && "${DISTRO}" == "sles" ]]; then
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw registry_url > test_framework/registry_url
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw registry_username > test_framework/registry_username
    terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw registry_password > test_framework/registry_password
  fi
elif [[ ${LONGHORN_TEST_CLOUDPROVIDER} == "harvester" ]]; then
  terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw kube_config > test_framework/kube_config.yaml
  terraform -chdir=test_framework/terraform/${LONGHORN_TEST_CLOUDPROVIDER}/${DISTRO} output -raw cluster_id > /tmp/cluster_id
  until [ "$(KUBECONFIG=${PWD}/test_framework/kube_config.yaml kubectl get nodes -o jsonpath='{.items[*].status.conditions}' | jq '.[] | select(.type  == "Ready").status' | grep -ci true)" -ge 4 ]; do
    echo "waiting for harvester cluster nodes to be running"
    sleep 2
  done
  KUBECONFIG=${PWD}/test_framework/kube_config.yaml kubectl get nodes --no-headers --selector=node-role.kubernetes.io/control-plane -owide | awk '{print $6}' > /tmp/controlplane_public_ip
  KUBECONFIG=${PWD}/test_framework/kube_config.yaml kubectl get nodes --no-headers -ojson | jq '.items[].metadata.name' | tr -d '"' > /tmp/instance_mapping
  jq -Rn 'reduce inputs as $line ({}; .[$line] = $line)' /tmp/instance_mapping | sponge /tmp/instance_mapping
  KUBECONFIG=${PWD}/test_framework/kube_config.yaml kubectl get nodes -o json | jq '
  .items
  | map({
      (.spec.providerID | split("/")[-1]):
      (
        .status.addresses[]
        | select(.type=="InternalIP")
        | .address
      )
    })
  | add
' > /tmp/public_ip_mapping
fi

exit $?
