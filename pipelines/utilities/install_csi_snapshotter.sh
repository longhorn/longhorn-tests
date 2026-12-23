install_csi_snapshotter(){
  CSI_SNAPSHOTTER_REPO_URL="https://github.com/longhorn/csi-snapshotter.git"
  CSI_SNAPSHOTTER_REPO_DIR="${TMPDIR}/k8s-csi-external-snapshotter"

  if [[ "${APPCO_TEST}" = "true" ]]; then
    LONGHORN_REPO_URI="https://github.com/longhorn/longhorn.git"
    [[ "${LONGHORN_REPO_URI}" =~ https://([^/]+)/([^/]+)/([^/.]+)(.git)? ]]
    wget "https://raw.githubusercontent.com/${BASH_REMATCH[2]}/${BASH_REMATCH[3]}/v${LONGHORN_REPO_BRANCH}/deploy/longhorn-images.txt" -O "/tmp/longhorn-images.txt"
  else
    [[ "${LONGHORN_REPO_URI}" =~ https://([^/]+)/([^/]+)/([^/.]+)(.git)? ]]
    wget "https://raw.githubusercontent.com/${BASH_REMATCH[2]}/${BASH_REMATCH[3]}/${LONGHORN_REPO_BRANCH}/deploy/longhorn-images.txt" -O "/tmp/longhorn-images.txt"
  fi

  IFS=: read -ra IMAGE_TAG_PAIR <<< $(grep csi-snapshotter /tmp/longhorn-images.txt)
  CSI_SNAPSHOTTER_REPO_BRANCH="${IMAGE_TAG_PAIR[1]}"

  git clone --single-branch \
            --branch "${CSI_SNAPSHOTTER_REPO_BRANCH}" \
            "${CSI_SNAPSHOTTER_REPO_URL}" \
            "${CSI_SNAPSHOTTER_REPO_DIR}"

  kubectl apply -f ${CSI_SNAPSHOTTER_REPO_DIR}/client/config/crd \
                -f ${CSI_SNAPSHOTTER_REPO_DIR}/deploy/kubernetes/snapshot-controller

  # Without this gate the snapshot-controller ignores VolumeGroupSnapshot objects
  # (their .status stays empty), which the application consistent snapshot tests need.
  if ! kubectl -n kube-system get deployment snapshot-controller -o jsonpath='{.spec.template.spec.containers[0].args}' | grep -q "CSIVolumeGroupSnapshot=true"; then
    kubectl -n kube-system patch deployment snapshot-controller --type=json \
      -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--feature-gates=CSIVolumeGroupSnapshot=true"}]'
    kubectl -n kube-system rollout status deployment/snapshot-controller --timeout=300s
  fi
}
