source pipelines/utilities/appco_env.sh

S3_BACKUP_STORE='s3://backupbucket@us-east-1/backupstore$rustfs-secret'
NFS_BACKUP_STORE='nfs://longhorn-test-nfs-svc.default:/opt/backupstore'
CIFS_BACKUP_STORE='cifs://longhorn-test-cifs-svc.default/backupstore$cifs-secret'
AZURITE_BACKUP_STORE='azblob://longhorn-test-azurite@core.windows.net/$azblob-secret'

# the node and the two dedicated disks for the local data engine tests, see terraform_setup.sh
LOCAL_ENGINE_ENV_NAMES=(LOCAL_ENGINE_NODE LOCAL_ENGINE_DISK_PATH LOCAL_ENGINE_SECOND_DISK_PATH)
LOCAL_ENGINE_ENV_VALUES=()

# Runs on the node in a privileged pod with the host /dev mounted at /host/dev. Arguments: <volume ID> <Xen device
# name> for each disk. A Nitro instance exposes an EBS volume as an NVMe device whose serial number is the volume
# ID, so its /dev/disk/by-id link identifies the disk; a Xen instance exposes it as /dev/<Xen device name>.
# Prints the path of each disk, and fails unless both are distinct, unused whole disks (no partition, no mount).
LOCAL_ENGINE_DISK_PROBE='
set -e
paths=""
devs=""
while [ $# -gt 0 ]; do
  link="/host/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_$(echo "$1" | tr -d -)"
  if [ -e "$link" ]; then path="${link#/host}"; else path="/dev/$2"; fi
  real=$(readlink -f "/host$path")
  [ -b "$real" ] || { echo "$path is not a block device" >&2; exit 1; }
  dev="${real#/host}"
  [ "$(nsenter -t 1 -m -- lsblk -rno NAME,MOUNTPOINT "$dev" | wc -l)" -eq 1 ] \
    && [ -z "$(nsenter -t 1 -m -- lsblk -rno MOUNTPOINT "$dev")" ] \
    || { echo "$path ($dev) has partitions or is in use" >&2; exit 1; }
  case " $devs " in *" $dev "*) echo "$path and another disk are the same device $dev" >&2; exit 1;; esac
  devs="$devs $dev"
  paths="$paths$path\n"
  shift 2
done
printf "$paths"
'

set_local_engine_env(){
  if [[ "${TF_VAR_extra_local_engine_disk}" != true ]]; then
    return 0
  fi

  local node image volume_ids overrides paths
  node=$(cat /tmp/local_engine_node)
  image=${LONGHORN_TESTS_CUSTOM_IMAGE:-"longhornio/longhorn-e2e-test:master-head"}
  volume_ids=($(cat /tmp/local_engine_volume_ids))
  overrides=$(jq -n --arg node "${node}" --arg image "${image}" --arg script "${LOCAL_ENGINE_DISK_PROBE}" \
    --arg id1 "${volume_ids[0]}" --arg id2 "${volume_ids[1]}" '{
      spec: {
        nodeName: $node,
        hostPID: true,
        containers: [{
          name: "local-engine-disk-probe",
          image: $image,
          command: ["sh", "-c", $script, "probe", $id1, "xvdh", $id2, "xvdi"],
          securityContext: {privileged: true},
          volumeMounts: [{name: "dev", mountPath: "/host/dev"}]
        }],
        volumes: [{name: "dev", hostPath: {path: "/dev"}}]
      }
    }')
  paths=$(kubectl run local-engine-disk-probe --rm -i --quiet --restart=Never --image="${image}" \
    --pod-running-timeout=5m --overrides="${overrides}") || return 1
  paths=($(echo "${paths}" | tail -n 2))
  if [[ "${#paths[@]}" -ne 2 ]]; then
    echo "failed to resolve the local engine disks on node ${node}: ${paths[*]}"
    return 1
  fi
  LOCAL_ENGINE_ENV_VALUES=("${node}" "${paths[0]}" "${paths[1]}")
}

run_longhorn_test(){

  set_local_engine_env || return 1

  LONGHORN_TESTS_CUSTOM_IMAGE=${LONGHORN_TESTS_CUSTOM_IMAGE:-"longhornio/longhorn-e2e-test:master-head"}
  LONGHORN_INSTALL_METHOD=${LONGHORN_INSTALL_METHOD:-"manifest"}

  LONGHORN_TESTS_MANIFEST_FILE_PATH="e2e/deploy/test.yaml"

  if [[ "${CUSTOM_TEST_OPTIONS}" == \"*\" ]]; then
    # Remove leading and trailing double quotes
    CUSTOM_TEST_OPTIONS="${CUSTOM_TEST_OPTIONS#\"}"
    CUSTOM_TEST_OPTIONS="${CUSTOM_TEST_OPTIONS%\"}"
  fi

  eval "ROBOT_COMMAND_ARGS=($CUSTOM_TEST_OPTIONS)"
  for OPT in "${ROBOT_COMMAND_ARGS[@]}"; do
    ROBOT_COMMAND_ARR="${ROBOT_COMMAND_ARR}\"${OPT}\", "
  done
  ROBOT_COMMAND_ARR=$(echo ${ROBOT_COMMAND_ARR} | sed 's/,$//g')

  ## generate test pod manifest
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].args=['"${ROBOT_COMMAND_ARR}"']' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].image="'${LONGHORN_TESTS_CUSTOM_IMAGE}'"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}

  if [[ $BACKUP_STORE_TYPE = "s3" ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[1].value="'${S3_BACKUP_STORE}'"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}
  elif [[ $BACKUP_STORE_TYPE = "nfs" ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[1].value="'${NFS_BACKUP_STORE}'"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}
  elif [[ $BACKUP_STORE_TYPE = "cifs" ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[1].value="'${CIFS_BACKUP_STORE}'"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}
  elif [[ $BACKUP_STORE_TYPE = "azurite" ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[1].value="'${AZURITE_BACKUP_STORE}'"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}
  fi

  if [[ "${TF_VAR_use_hdd}" == true ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[3].value="hdd"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}
  fi

  if [[ "${TF_VAR_k8s_distro_name}" == "eks" ]] || [[ "${TF_VAR_k8s_distro_name}" == "aks" ]] || [[ "${TF_VAR_k8s_distro_name}" == "gke" ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[5].value="true"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}
  fi

  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[6].value="'${LONGHORN_TEST_CLOUDPROVIDER}'"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env[7].value="'${TF_VAR_arch}'"' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}

  # environment variables for upgrade test
  # install method can be manifest, helm, rancher, flux, fleet and argocd
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_INSTALL_METHOD", "value": "'${LONGHORN_INSTALL_METHOD}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  # the stable version of Longhorn that to be installed first
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_STABLE_VERSION", "value": "'${LONGHORN_STABLE_VERSION}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  # (if provided) the transient version of Longhorn that to be install in a 2-stage upgrade test
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_TRANSIENT_VERSION", "value": "'${LONGHORN_TRANSIENT_VERSION}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"

  # registry secret might need to be recreated during uninstallation related test cases
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "REGISTRY_URL", "value": "'${REGISTRY_URL}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "REGISTRY_USERNAME", "value": "'${REGISTRY_USERNAME}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "REGISTRY_PASSWORD", "value": "'${REGISTRY_PASSWORD}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"

  # add k8s distro for kubelet restart
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "K8S_DISTRO", "value": "'${TF_VAR_k8s_distro_name}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  # add os distro for ssh
  yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "OS_DISTRO", "value": "'${DISTRO}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"

  # for appco test
  yq e -i 'select(.spec.containers[0].env != null).spec.containers[0].env += {"name": "APPCO_TEST", "value": "'${APPCO_TEST}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"

  # for v2 block device path
  yq e -i 'select(.spec.containers[0].env != null).spec.containers[0].env += {"name": "BLOCK_DEV_PATH", "value": "'${BLOCK_DEV_PATH}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  yq e -i 'select(.spec.containers[0].env != null).spec.containers[0].env += {"name": "RUN_V2_INTERRUPT_MODE", "value": "'${RUN_V2_INTERRUPT_MODE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"

  # for local data engine tests
  for i in "${!LOCAL_ENGINE_ENV_VALUES[@]}"; do
    yq e -i 'select(.spec.containers[0].env != null).spec.containers[0].env += {"name": "'${LOCAL_ENGINE_ENV_NAMES[$i]}'", "value": "'${LOCAL_ENGINE_ENV_VALUES[$i]}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  done

  # share instance mapping information between jenkins job agent and test pod for later use, e.g. power on/off nodes.
  if [[ -f /tmp/instance_mapping ]]; then
    kubectl create configmap instance-mapping --from-file=/tmp/instance_mapping
    yq -i '
select(.kind == "Pod").spec.volumes += [{
  "name": "instance-mapping",
  "configMap": {
    "name": "instance-mapping"
  }
}]
' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq -i '
select(.kind == "Pod").spec.containers[0].volumeMounts += [{
  "name": "instance-mapping",
  "mountPath": "/tmp/instance_mapping",
  "subPath": "instance_mapping",
  "readOnly": true
}]
' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  else
    echo "/tmp/instance_mapping not found, skipping instance mapping configmap setup"
  fi

  # Public IP mapping is generated dynamically in test setup via get_public_ip().

  # share ssh key with test pod for later use, e.g. ssh to nodes
  kubectl create secret generic ssh-key --from-file=$HOME/.ssh/id_rsa
  yq -i '
select(.kind == "Pod").spec.volumes += [{
  "name": "ssh-key",
  "secret": {
    "secretName": "ssh-key",
    "defaultMode": 384
  }
}]
' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  yq -i '
select(.kind == "Pod").spec.containers[0].volumeMounts += [{
  "name": "ssh-key",
  "mountPath": "/root/.ssh/id_rsa",
  "subPath": "id_rsa"
}]
' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"

  # upgrade test parameters
  if [[ "${LONGHORN_INSTALL_METHOD}" == "manifest" ]] || [[ "${LONGHORN_INSTALL_METHOD}" == "helm" ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_REPO_URI", "value": "'${LONGHORN_REPO_URI}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_REPO_BRANCH", "value": "'${LONGHORN_REPO_BRANCH}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_MANAGER_IMAGE", "value": "'${CUSTOM_LONGHORN_MANAGER_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_ENGINE_IMAGE", "value": "'${CUSTOM_LONGHORN_ENGINE_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_INSTANCE_MANAGER_IMAGE", "value": "'${CUSTOM_LONGHORN_INSTANCE_MANAGER_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_SHARE_MANAGER_IMAGE", "value": "'${CUSTOM_LONGHORN_SHARE_MANAGER_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_BACKING_IMAGE_MANAGER_IMAGE", "value": "'${CUSTOM_LONGHORN_BACKING_IMAGE_MANAGER_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    if [[ "${APPCO_TEST}" = "true" ]]; then
      inject_appco_env_vars "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    fi
  elif [[ "${LONGHORN_INSTALL_METHOD}" == "rancher" ]]; then
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "RANCHER_HOSTNAME", "value": "'${RANCHER_HOSTNAME}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "RANCHER_ACCESS_KEY", "value": "'${RANCHER_ACCESS_KEY}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "RANCHER_SECRET_KEY", "value": "'${RANCHER_SECRET_KEY}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "RANCHER_CHART_REPO_URI", "value": "'${RANCHER_CHART_REPO_URI}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "RANCHER_CHART_REPO_BRANCH", "value": "'${RANCHER_CHART_REPO_BRANCH}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    # e.g., 104.2.0+up1.7.1
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_INSTALL_VERSION", "value": "'${LONGHORN_INSTALL_VERSION}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    # rancher or longhorn. use rancher/mirrored-longhornio- or longhornio/ images
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_REPO", "value": "'${LONGHORN_REPO}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    # basically upgrading Longhorn rancher chart is done by upgrading it to LONGHORN_INSTALL_VERSION (e.g. 104.2.0+up1.7.1) without custom image version
    # but CUSTOM_LONGHORN_ENGINE_IMAGE is still needed to test engine image upgrading during the test
    # extract 1.4.2 from 102.2.1+up1.4.2
    RAW_VERSION=(${LONGHORN_INSTALL_VERSION/up/ })
    if [[ "${LONGHORN_REPO}" == "rancher" && "${RANCHER_PRIME}" == "true" ]]; then
      CUSTOM_LONGHORN_ENGINE_IMAGE="registry.rancher.com/rancher/mirrored-longhornio-longhorn-engine:v${RAW_VERSION[1]}"
    elif [[ "${LONGHORN_REPO}" == "rancher" ]]; then
      CUSTOM_LONGHORN_ENGINE_IMAGE="rancher/mirrored-longhornio-longhorn-engine:v${RAW_VERSION[1]}"
    else
      CUSTOM_LONGHORN_ENGINE_IMAGE="longhornio/longhorn-engine:v${RAW_VERSION[1]}"
    fi
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_ENGINE_IMAGE", "value": "'${CUSTOM_LONGHORN_ENGINE_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "APPCO_USERNAME", "value": "'${APPCO_USERNAME}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "APPCO_PASSWORD", "value": "'${APPCO_PASSWORD}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  elif [[ "${LONGHORN_INSTALL_METHOD}" == "flux" ]]; then
    # flux installs Longhorn by a "released" helm chart that can be found by command like helm search repo longhorn --versions
    # so the HELM_CHART_URL is not the Longhorn repo https://github.com/longhorn/longhorn.git
    # it should be https://charts.longhorn.io/ or your custom helm chart url
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "HELM_CHART_URL", "value": "'${HELM_CHART_URL}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_INSTALL_VERSION", "value": "'${LONGHORN_INSTALL_VERSION}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    CUSTOM_LONGHORN_ENGINE_IMAGE="longhornio/longhorn-engine:${LONGHORN_INSTALL_VERSION}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_ENGINE_IMAGE", "value": "'${CUSTOM_LONGHORN_ENGINE_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  elif [[ "${LONGHORN_INSTALL_METHOD}" == "argocd" ]]; then
    # just like flux, agrocd installs Longhorn by a "released" helm chart
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "HELM_CHART_URL", "value": "'${HELM_CHART_URL}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_INSTALL_VERSION", "value": "'${LONGHORN_INSTALL_VERSION}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    CUSTOM_LONGHORN_ENGINE_IMAGE="longhornio/longhorn-engine:${LONGHORN_INSTALL_VERSION}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_ENGINE_IMAGE", "value": "'${CUSTOM_LONGHORN_ENGINE_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  elif [[ "${LONGHORN_INSTALL_METHOD}" == "fleet" ]]; then
    # fleet uses a github repo contains "fleet.yaml" to install applications
    # see https://fleet.rancher.io/ref-fleet-yaml for more details
    # the fleet.yaml file defines what application you'd like to install and
    # how you'd like to configure this application
    # so it's an custom custom, not https://github.com/longhorn/longhorn.git or https://charts.longhorn.io/
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "FLEET_REPO_URI", "value": "'${FLEET_REPO_URI}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "LONGHORN_INSTALL_VERSION", "value": "'${LONGHORN_INSTALL_VERSION}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
    CUSTOM_LONGHORN_ENGINE_IMAGE="longhornio/longhorn-engine:${LONGHORN_INSTALL_VERSION}"
    yq e -i 'select(.spec.containers[0] != null).spec.containers[0].env += {"name": "CUSTOM_LONGHORN_ENGINE_IMAGE", "value": "'${CUSTOM_LONGHORN_ENGINE_IMAGE}'"}' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"
  fi

  LONGHORN_TEST_POD_NAME=`yq e 'select(.spec.containers[0] != null).metadata.name' ${LONGHORN_TESTS_MANIFEST_FILE_PATH}`

  yq e -i 'select(.kind == "Pod" and .metadata.name == "longhorn-test").spec.imagePullSecrets[0].name="docker-registry-secret"' "${LONGHORN_TESTS_MANIFEST_FILE_PATH}"

  kubectl apply -f ${LONGHORN_TESTS_MANIFEST_FILE_PATH}

  kubectl wait --for=condition=Ready pod/longhorn-test --timeout=10m

  if [[ "${LONGHORN_INSTALL_METHOD}" == "rancher" ]]; then
    # share terraform state between jenkins job container and test pod
    kubectl cp /src/longhorn-tests/pipelines/utilities/rancher longhorn-test:/e2e/pipelines/utilities/
  fi

  # wait longhorn tests to complete
  while true; do
    KUBECTL_ERR_LOG=$(mktemp)
    POD_STATE=$(kubectl get pod longhorn-test -o=jsonpath='{.status.containerStatuses[?(@.name=="longhorn-test")].state}' 2>"${KUBECTL_ERR_LOG}")
    if [[ -s "${KUBECTL_ERR_LOG}" ]]; then
      # only show the last (summary) line instead of the full repeated retry spam
      tail -n1 "${KUBECTL_ERR_LOG}"
      sleep 10
    fi
    rm -f "${KUBECTL_ERR_LOG}"

    if [[ "${POD_STATE}" == *"terminated"* ]]; then
      break
    fi

    kubectl logs ${LONGHORN_TEST_POD_NAME} -c longhorn-test --follow --since=10s
  done

  kubectl cp ${LONGHORN_TEST_POD_NAME}:/tmp/test-report/log.html "log.html" -c longhorn-test-report
  kubectl cp ${LONGHORN_TEST_POD_NAME}:/tmp/test-report/output.xml "output.xml" -c longhorn-test-report
  kubectl cp ${LONGHORN_TEST_POD_NAME}:/tmp/test-report/junit.xml "junit.xml" -c longhorn-test-report
  kubectl cp ${LONGHORN_TEST_POD_NAME}:/tmp/test-report/report.html "report.html" -c longhorn-test-report
}

run_longhorn_test_out_of_cluster(){

  set_local_engine_env || return 1

  if [[ ${BACKUP_STORE_TYPE} == "s3" ]]; then
    LONGHORN_BACKUPSTORES=${S3_BACKUP_STORE}
  elif [[ $BACKUP_STORE_TYPE = "nfs" ]]; then
    LONGHORN_BACKUPSTORES=${NFS_BACKUP_STORE}
  elif [[ $BACKUP_STORE_TYPE = "cifs" ]]; then
    LONGHORN_BACKUPSTORES=${CIFS_BACKUP_STORE}
  elif [[ $BACKUP_STORE_TYPE = "azurite" ]]; then
    LONGHORN_BACKUPSTORES=${AZURITE_BACKUP_STORE}
  fi
  LONGHORN_BACKUPSTORE_POLL_INTERVAL="30s"

  if [[ "${CUSTOM_TEST_OPTIONS}" == \"*\" ]]; then
    # Remove leading and trailing double quotes
    CUSTOM_TEST_OPTIONS="${CUSTOM_TEST_OPTIONS#\"}"
    CUSTOM_TEST_OPTIONS="${CUSTOM_TEST_OPTIONS%\"}"
  fi

  eval "ROBOT_COMMAND_ARGS=($CUSTOM_TEST_OPTIONS)"

  LOCAL_ENGINE_DOCKER_ARGS=()
  for i in "${!LOCAL_ENGINE_ENV_VALUES[@]}"; do
    LOCAL_ENGINE_DOCKER_ARGS+=(-e "${LOCAL_ENGINE_ENV_NAMES[$i]}=${LOCAL_ENGINE_ENV_VALUES[$i]}")
  done

  cat /tmp/instance_mapping
  cp "${KUBECONFIG}" /tmp/kubeconfig
  cp "$HOME/.ssh/id_rsa" /tmp/id_rsa
  CONTAINER_NAME="e2e-container-${IMAGE_NAME}"
  docker run --pull=always \
             --network=container:"${IMAGE_NAME}" \
             --name "${CONTAINER_NAME}" \
             -e LONGHORN_BACKUPSTORE="${LONGHORN_BACKUPSTORES}" \
             -e LONGHORN_BACKUPSTORE_POLL_INTERVAL="${LONGHORN_BACKUPSTORE_POLL_INTERVAL}" \
             -e AWS_ACCESS_KEY_ID="${TF_VAR_lh_aws_access_key}" \
             -e AWS_SECRET_ACCESS_KEY="${TF_VAR_lh_aws_secret_key}" \
             -e AWS_DEFAULT_REGION="${TF_VAR_aws_region}" \
             -e LONGHORN_CLIENT_URL="${LONGHORN_CLIENT_URL}" \
             -e KUBECONFIG="/tmp/kubeconfig" \
             -e HOST_PROVIDER="${LONGHORN_TEST_CLOUDPROVIDER}" \
             -e ARCH="${TF_VAR_arch}" \
             -e LAB_URL="${TF_VAR_lab_url}" \
             -e LAB_ACCESS_KEY="${TF_VAR_lab_access_key}" \
             -e LAB_SECRET_KEY="${TF_VAR_lab_secret_key}" \
             -e LAB_CLUSTER_ID="$(cat /tmp/cluster_id)" \
             -e LONGHORN_REPO_URI="${LONGHORN_REPO_URI}"\
             -e LONGHORN_REPO_BRANCH="${LONGHORN_REPO_BRANCH}"\
             -e CUSTOM_LONGHORN_MANAGER_IMAGE="${CUSTOM_LONGHORN_MANAGER_IMAGE}"\
             -e CUSTOM_LONGHORN_ENGINE_IMAGE="${CUSTOM_LONGHORN_ENGINE_IMAGE}"\
             -e CUSTOM_LONGHORN_INSTANCE_MANAGER_IMAGE="${CUSTOM_LONGHORN_INSTANCE_MANAGER_IMAGE}"\
             -e CUSTOM_LONGHORN_SHARE_MANAGER_IMAGE="${CUSTOM_LONGHORN_SHARE_MANAGER_IMAGE}"\
             -e CUSTOM_LONGHORN_BACKING_IMAGE_MANAGER_IMAGE="${CUSTOM_LONGHORN_BACKING_IMAGE_MANAGER_IMAGE}"\
             -e LONGHORN_INSTALL_METHOD="${LONGHORN_INSTALL_METHOD}"\
             -e LONGHORN_STABLE_VERSION="${LONGHORN_STABLE_VERSION}"\
             -e LONGHORN_TRANSIENT_VERSION="${LONGHORN_TRANSIENT_VERSION}"\
             -e K8S_DISTRO="${TF_VAR_k8s_distro_name}"\
             -e OS_DISTRO="${DISTRO}"\
             -e BLOCK_DEV_PATH="${BLOCK_DEV_PATH}"\
             -e RUN_V2_INTERRUPT_MODE="${RUN_V2_INTERRUPT_MODE}"\
             "${LOCAL_ENGINE_DOCKER_ARGS[@]}" \
             --mount source="vol-${IMAGE_NAME}",target=/tmp \
             --mount source="vol-${IMAGE_NAME}",target=/root/.ssh \
             "${LONGHORN_TESTS_CUSTOM_IMAGE}" "${ROBOT_COMMAND_ARGS[@]}"
  docker stop "${CONTAINER_NAME}"
  docker rm "${CONTAINER_NAME}"

  cp /tmp/test-report/log.html "${WORKSPACE}/log.html"
  cp /tmp/test-report/output.xml "${WORKSPACE}/output.xml"
  cp /tmp/test-report/junit.xml "${WORKSPACE}/junit.xml"
  cp /tmp/test-report/report.html "${WORKSPACE}/report.html"
}
