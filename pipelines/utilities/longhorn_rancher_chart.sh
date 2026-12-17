#!/bin/bash

set -x

source pipelines/utilities/longhorn_status.sh
source pipelines/utilities/create_network_policies.sh

install_rancher() {

  RANCHER_HOSTNAME=`cat "test_framework/load_balancer_url"`
  RANCHER_BOOTSTRAP_PASSWORD='p@ssw0rd'

  kubectl apply --validate=false -f https://github.com/jetstack/cert-manager/releases/download/v1.12.2/cert-manager.crds.yaml
  kubectl create namespace cert-manager
  helm repo add jetstack https://charts.jetstack.io
  helm repo update
  helm install cert-manager jetstack/cert-manager --namespace cert-manager --version v1.12.2
  kubectl rollout status deployment cert-manager -n cert-manager
  kubectl get pods --namespace cert-manager

  helm repo add rancher-latest https://releases.rancher.com/server-charts/latest
  helm repo add rancher-prime "${RANCHER_PRIME_CHART_URL}"
  helm repo add rancher-alpha https://releases.rancher.com/server-charts/alpha
  helm repo update
  kubectl create namespace cattle-system
  if [[ "${RANCHER_PRIME}" == true ]]; then
    RANCHER_TYPE="prime"
  elif [[ "${RANCHER_VERSION}" == *"alpha"* ]]; then
    RANCHER_TYPE="alpha"
  else
    RANCHER_TYPE="latest"
  fi
  if [[ -z "${RANCHER_VERSION}" ]]; then
    RANCHER_VERSION=$(helm search repo "rancher-${RANCHER_TYPE}/rancher" -o yaml | yq .[0].version)
  fi
  helm install rancher "rancher-${RANCHER_TYPE}/rancher" --devel --version "${RANCHER_VERSION}" --namespace cattle-system --set bootstrapPassword="${RANCHER_BOOTSTRAP_PASSWORD}" --set hostname="${RANCHER_HOSTNAME}" --set replicas=3 --set ingress.tls.source=letsEncrypt --set letsEncrypt.email=yang.chiu@suse.com
  kubectl -n cattle-system rollout status deploy/rancher
}

get_rancher_api_key() {
  while [[ -z "${TOKEN}" ]]; do
    TOKEN=$(curl -X POST -s -k "https://${RANCHER_HOSTNAME}/v3-public/localproviders/local?action=login" -H 'Content-Type: application/json' -d "{\"username\":\"admin\", \"password\":\"${RANCHER_BOOTSTRAP_PASSWORD}\", \"responseType\": \"json\"}" | jq -r '.token // empty' | tr -d '"')
    ARR=(${TOKEN//:/ })
    RANCHER_ACCESS_KEY=${ARR[0]}
    RANCHER_SECRET_KEY=${ARR[1]}
    sleep 3s
  done
}

create_and_wait_catalog() {
  local repo_name="longhorn-repo"
  echo "Creating ClusterRepo ${repo_name} for ${RANCHER_CHART_REPO_URI} (${RANCHER_CHART_REPO_BRANCH})..."
  kubectl apply -f - <<EOF
apiVersion: catalog.cattle.io/v1
kind: ClusterRepo
metadata:
  name: ${repo_name}
spec:
  gitRepo: ${RANCHER_CHART_REPO_URI}
  gitBranch: ${RANCHER_CHART_REPO_BRANCH}
EOF

  echo "Waiting for ClusterRepo ${repo_name} to finish downloading..."
  kubectl wait --for=condition=Downloaded "clusterrepo/${repo_name}" --timeout=300s
}

wait_rancher_chart_info() {
  local version="${1}"
  local need=6
  local timeout=180
  local elapsed=0 ok=0 code

  echo "Waiting for Longhorn chart info to be available across all Rancher replicas..."
  while true; do
    code=$(curl -s -k -o /dev/null -w '%{http_code}' -u "${RANCHER_ACCESS_KEY}:${RANCHER_SECRET_KEY}" \
      "https://${RANCHER_HOSTNAME}/v1/catalog.cattle.io.clusterrepos/longhorn-repo?link=info&chartName=longhorn&version=${version//+/%2B}" 2>/dev/null)

    if [[ "${code}" == "200" ]]; then
      ok=$(( ok + 1 ))
      if (( ok >= need )); then
        echo "Catalog longhorn-repo is ready on all replicas (${ok} consecutive 200 OK)."
        return 0
      fi
      sleep 1
      continue
    fi

    ok=0
    if (( elapsed >= timeout )); then
      echo "ERROR: Timed out waiting for chart info on all replicas after ${elapsed}s (HTTP ${code})" >&2
      return 1
    fi
    echo "Waiting for chart info across all replicas (${elapsed}s/${timeout}s, HTTP ${code})..."
    sleep 5
    elapsed=$(( elapsed + 5 ))
  done
}

install_longhorn() {
  LONGHORN_NAMESPACE="longhorn-system"
  CHART_VERSION="${1:-${LONGHORN_INSTALL_VERSION}}"

  # ensure catalog exists if install_longhorn is called standalone (e.g. from robot tests)
  kubectl get clusterrepo longhorn-repo >/dev/null 2>&1 || create_and_wait_catalog
  wait_rancher_chart_info "${CHART_VERSION}" || exit 1

  terraform -chdir="pipelines/utilities/rancher/terraform_install" init
  terraform -chdir="pipelines/utilities/rancher/terraform_install" apply \
            -var="api_url=https://${RANCHER_HOSTNAME}" \
            -var="access_key=${RANCHER_ACCESS_KEY}" \
            -var="secret_key=${RANCHER_SECRET_KEY}" \
            -var="rancher_chart_git_repo=${RANCHER_CHART_REPO_URI}" \
            -var="rancher_chart_git_branch=${RANCHER_CHART_REPO_BRANCH}" \
            -var="rancher_chart_install_version=${CHART_VERSION}" \
            -var="longhorn_repo=${LONGHORN_REPO}" \
            -var="registry_url=${REGISTRY_URL}" \
            -var="registry_secret=docker-registry-secret" \
            -auto-approve -no-color || exit 1

  echo "Validating Longhorn App deployment status..."
  local app_status="" elapsed=0 timeout=180
  while true; do
    app_status=$(kubectl get app.catalog.cattle.io -n "${LONGHORN_NAMESPACE}" longhorn -o jsonpath='{.status.summary.state}' 2>/dev/null)
    if [[ "${app_status}" == "deployed" ]]; then
      echo "Longhorn App V2 release is deployed."
      break
    elif [[ "${app_status}" == "failed" ]]; then
      echo "ERROR: Longhorn App V2 deployment failed." >&2
      kubectl describe app.catalog.cattle.io -n "${LONGHORN_NAMESPACE}" longhorn >&2
      exit 1
    fi
    if (( elapsed >= timeout )); then
      echo "WARN: App V2 state is still '${app_status:-pending}' after ${elapsed}s, checking pod status directly..."
      break
    fi
    sleep 5
    elapsed=$(( elapsed + 5 ))
  done
  wait_longhorn_status_running
  setup_longhorn_manager_networkpolicy
}

install_longhorn_stable() {
  install_longhorn "${LONGHORN_STABLE_VERSION}"
}

install_longhorn_custom() {
  install_longhorn
}

upgrade_longhorn() {
  TERRAFORM_UPGRADE_FOLDER="pipelines/utilities/rancher/terraform_upgrade"
  # rm terraform state files if they exist
  # otherwise when it is applied at the 2nd time during upgrading Longhorn from transient version to latest version
  # it will try to uninstall Longhorn first due to the state is overwritten
  rm -rf "${TERRAFORM_UPGRADE_FOLDER}/.terraform.lock.hcl" "${TERRAFORM_UPGRADE_FOLDER}/terraform.tfstate" "${TERRAFORM_UPGRADE_FOLDER}/.terraform"
  LONGHORN_NAMESPACE="longhorn-system"
  CHART_VERSION="${1:-${LONGHORN_INSTALL_VERSION}}"
  terraform -chdir="${TERRAFORM_UPGRADE_FOLDER}" init
  terraform -chdir="${TERRAFORM_UPGRADE_FOLDER}" apply \
            -var="api_url=https://${RANCHER_HOSTNAME}" \
            -var="access_key=${RANCHER_ACCESS_KEY}" \
            -var="secret_key=${RANCHER_SECRET_KEY}" \
            -var="rancher_chart_install_version=${CHART_VERSION}" \
            -var="longhorn_repo=${LONGHORN_REPO}" \
            -var="registry_url=${REGISTRY_URL}" \
            -var="registry_secret=docker-registry-secret" \
            -auto-approve -no-color
  wait_longhorn_status_running
  setup_longhorn_manager_networkpolicy
}

upgrade_longhorn_transient() {
  upgrade_longhorn "${LONGHORN_TRANSIENT_VERSION}"
}

upgrade_longhorn_custom() {
  upgrade_longhorn
}

uninstall_longhorn() {
  kubectl -n longhorn-system patch -p '{"value": "true"}' --type=merge setting.longhorn.io/deleting-confirmation-flag

  TERRAFORM_INSTALL_FOLDER="pipelines/utilities/rancher/terraform_install"
  TERRAFORM_UPGRADE_FOLDER="pipelines/utilities/rancher/terraform_upgrade"
  if [[ -e "${TERRAFORM_UPGRADE_FOLDER}/terraform.tfstate" ]]; then
    terraform -chdir="${TERRAFORM_UPGRADE_FOLDER}" destroy \
              -var="api_url=https://${RANCHER_HOSTNAME}" \
              -var="access_key=${RANCHER_ACCESS_KEY}" \
              -var="secret_key=${RANCHER_SECRET_KEY}" \
              -var="rancher_chart_install_version=${CHART_VERSION}" \
              -var="longhorn_repo=${LONGHORN_REPO}" \
              -var="registry_url=${REGISTRY_URL}" \
              -var="registry_secret=docker-registry-secret" \
              -auto-approve -no-color
  else
    terraform -chdir="${TERRAFORM_INSTALL_FOLDER}" destroy \
              -var="api_url=https://${RANCHER_HOSTNAME}" \
              -var="access_key=${RANCHER_ACCESS_KEY}" \
              -var="secret_key=${RANCHER_SECRET_KEY}" \
              -var="rancher_chart_git_repo=${RANCHER_CHART_REPO_URI}" \
              -var="rancher_chart_git_branch=${RANCHER_CHART_REPO_BRANCH}" \
              -var="rancher_chart_install_version=${CHART_VERSION}" \
              -var="longhorn_repo=${LONGHORN_REPO}" \
              -var="registry_url=${REGISTRY_URL}" \
              -var="registry_secret=docker-registry-secret" \
              -auto-approve -no-color
  fi
}

uninstall_longhorn_crd(){
  helm uninstall --namespace=longhorn-system longhorn-crd
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  if declare -f "$1" > /dev/null; then
    "$@"
  else
    echo "Function '$1' not found"
    exit 1
  fi
fi
