*** Settings ***
Documentation    Settings Test Cases

Test Tags    regression    setting

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/node.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/backupstore.resource
Resource    ../keywords/sharemanager.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/snapshot.resource
Resource    ../keywords/engine_image.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/metrics.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Keywords ***
Verify data-engine-cpu-mask ${input} normalizes to ${expected}
    update_setting    data-engine-cpu-mask    ${input}    retry=False
    ${actual} =    get_setting    data-engine-cpu-mask
    Should Be Equal    ${actual}    ${expected}

Verify spdk_tgt cpu mask is ${mask} on all v2 instance manager pods
    ${worker_nodes} =    get_worker_nodes
    FOR    ${node_name}    IN    @{worker_nodes}
        ${im_pod} =    get_instance_manager_pod_on_node    ${node_name}    v2
        Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and wait for output
        ...    pgrep -af ^spdk_tgt
        ...    -m ${mask}
    END

Get host network interface command
    ${HOST_PROVIDER}=    Get Environment Variable    HOST_PROVIDER    aws
    IF    '${HOST_PROVIDER}' == 'harvester'
        ${cmd} =    Set Variable    cat /host/sys/class/net/enp1s0/queues/rx-*/rps_cpus 2>/dev/null || cat /host/sys/class/net/eth0/queues/rx-*/rps_cpus
    ELSE
        ${cmd} =    Set Variable    cat /host/sys/class/net/eth0/queues/rx-*/rps_cpus
    END
    RETURN    ${cmd}

Verify host rps_cpus isolation on all worker nodes
    [Arguments]    ${isolation_enabled}
    ${cmd} =    Get host network interface command
    ${worker_nodes} =    get_worker_nodes
    FOR    ${node_name}    IN    @{worker_nodes}
        ${im_pod} =    get_instance_manager_pod_on_node    ${node_name}    v2
        ${expected_regex} =    get_expected_rps_cpus_regex    ${node_name}    ${isolation_enabled}
        Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and wait for output
        ...    ${cmd} | sort -u
        ...    ${expected_regex}
    END

Verify TooManySnapshots Condition After Creating Snapshots
    [Documentation]    Create a volume, create snapshots up to the expected warning threshold,
    ...                verify TooManySnapshots condition becomes True with the expected threshold
    ...                in the message, then delete all snapshots and purge, and verify the
    ...                condition becomes False with an empty message.
    [Arguments]    ${snapshot_max_count}    ${warning_threshold}    ${volume_snapshot_max_count}    ${expected_warning_snapshot_count}
    Given Setting snapshot-max-count is set to ${snapshot_max_count}
    And Setting snapshot-count-warning-threshold is set to ${warning_threshold}

    ${volume_suffix} =    Generate new uuid
    ${volume_name} =    Set Variable    vol-${volume_suffix}
    When Create volume ${volume_name}    snapshotMaxCount=${volume_snapshot_max_count}
    And Attach volume ${volume_name}
    And Wait for volume ${volume_name} healthy

    And Create ${expected_warning_snapshot_count} snapshot for volume ${volume_name}
    Then Run command and wait for output
    ...    kubectl get volume -n ${LONGHORN_NAMESPACE} ${volume_name} -o jsonpath='{.status.conditions[?(@.type=="TooManySnapshots")].status}'
    ...    True
    And Run command and wait for output
    ...    kubectl get volume -n ${LONGHORN_NAMESPACE} ${volume_name} -o jsonpath='{.status.conditions[?(@.type=="TooManySnapshots")].message}'
    ...    at or over the warning threshold ${expected_warning_snapshot_count}

    # Remove all snapshots
    FOR    ${i}    IN RANGE    ${expected_warning_snapshot_count}
        Delete snapshot ${i} of volume ${volume_name}
    END
    And Purge volume ${volume_name} snapshot

    Then Run command and wait for output
    ...    kubectl get volume -n ${LONGHORN_NAMESPACE} ${volume_name} -o jsonpath='{.status.conditions[?(@.type=="TooManySnapshots")].status}'
    ...    False
    And Run command and not expect output
    ...    kubectl get volume -n ${LONGHORN_NAMESPACE} ${volume_name} -o jsonpath='{.status.conditions[?(@.type=="TooManySnapshots")].message}'
    ...    at or over the warning threshold

All engine image daemonset should have liveness probe settings
    [Arguments]    ${timeout}    ${period}    ${failure_threshold}
    ${count}=    Run Command
    ...    kubectl -n longhorn-system get ds -l longhorn.io/component=engine-image --no-headers | wc -l
    ${count}=    Convert To Integer    ${count}
    FOR    ${index}    IN RANGE    ${count}
        Run command and wait for output
        ...    kubectl -n longhorn-system get ds -l longhorn.io/component=engine-image -o jsonpath='{.items[${index}].spec.template.spec.containers[0].livenessProbe.timeoutSeconds}'
        ...    ${timeout}
        Run command and wait for output
        ...    kubectl -n longhorn-system get ds -l longhorn.io/component=engine-image -o jsonpath='{.items[${index}].spec.template.spec.containers[0].livenessProbe.periodSeconds}'
        ...    ${period}
        Run command and wait for output
        ...    kubectl -n longhorn-system get ds -l longhorn.io/component=engine-image -o jsonpath='{.items[${index}].spec.template.spec.containers[0].livenessProbe.failureThreshold}'
        ...    ${failure_threshold}
    END

*** Test Cases ***
Test Guaranteed Instance Manager CPU Maximum Value
    [Documentation]    Verify the maximum instance manager CPU reservation for v1, and also for v2 when the selected data engine is v2.
    ...    Issue: https://github.com/longhorn/longhorn/issues/13641
    When Setting guaranteed-instance-manager-cpu is set to {"v1":"50","v2":"12"}
    Then Wait Until Keyword Succeeds    ${RETRY_COUNT}s    ${RETRY_INTERVAL}s
    ...    All v1 instance manager pods should request 50 percent of allocatable CPU
    And Set setting guaranteed-instance-manager-cpu to {"v1":"51","v2":"12"} will fail

    IF    '${DATA_ENGINE}' == 'v2'
        # Wait for v1 instance managers to release their CPU request, otherwise the
        # recreated v2 instance managers may not be schedulable.
        When Setting guaranteed-instance-manager-cpu is set to {"v1":"12","v2":"12"}
        And Wait Until Keyword Succeeds    ${RETRY_COUNT}s    ${RETRY_INTERVAL}s
        ...    All v1 instance manager pods should request 12 percent of allocatable CPU
        And Setting guaranteed-instance-manager-cpu is set to {"v1":"12","v2":"50"}
        And Wait for v2 instance manager pods restarted
        And Wait for longhorn ready
        Then Wait Until Keyword Succeeds    ${RETRY_COUNT}s    ${RETRY_INTERVAL}s
        ...    All v2 instance manager pods should request 50 percent of allocatable CPU
        And Set setting guaranteed-instance-manager-cpu to {"v1":"12","v2":"51"} will fail
    END

Test Setting Update With Valid Value
    [Documentation]    Test that valid setting updates are applied correctly.
    [Template]    Update Setting To Valid Value And Verify
    default-replica-count    1    {"v1":"1","v2":"1"}
    default-replica-count    {"v1":"5","v2":"10"}    {"v1":"5","v2":"10"}
    disable-revision-counter    {"v1":"false"}    {"v1":"false"}
    rwx-volume-number-of-connections    0    0
    rwx-volume-number-of-connections    1    1
    rwx-volume-number-of-connections    8    8

Test Setting Update With Invalid Value
    [Documentation]    Test that invalid setting updates are rejected and values remain unchanged.
    [Template]    Update Setting To Invalid Value And Verify
    disable-revision-counter    {"v2":"true"}
    disable-revision-counter    {"v3":"true"}
    default-replica-count    {}
    rwx-volume-number-of-connections    -1
    rwx-volume-number-of-connections    abc
    rwx-volume-number-of-connections    ${EMPTY}
    rwx-volume-number-of-connections    1.5
    # disable-revision-counter    {"v1":"true","v2":"true"}
    # unlike rest api, kubectl patch doesn't block the above invalid update,
    # it just ignores the invalid part and update the valid part,
    # so the setting will be updated to {"v1":"true"} instead of being rejected
    # $ kubectl patch settings.longhorn.io disable-revision-counter -n longhorn-system --type merge -p '{"value": "{\"v1\":\"true\",\"v2\":\"true\"}"}'
    # setting.longhorn.io/disable-revision-counter patched
    # $ curl -X PUT -H "Content-Type: application/json" -d '{"name":"disable-revision-counter","type":"setting","value":"{\"v1\":\"true\",\"v2\":\"true\"}"}' http://frontend-url/v1/settings/disable-revision-counter
    # {"actions":{},"code":"Internal Server Error","detail":"","links":{"self":"http://frontend-url/v1/settings/disable-revision-counter"},"message":"failed to validate setting disable-revision-counter with invalid value {\"v1\":\"false\",\"v2\":\"false\"}: value {\"v1\":\"true\",\"v2\":\"true\"} of settings disable-revision-counter is invalid: mismatched data engines for setting Disable Revision Counter","status":500,"type":"error"}

Test Setting Concurrent Rebuild Limit
    [Documentation]    Test if setting Concurrent Replica Rebuild Per Node Limit works correctly.
    Given Setting concurrent-replica-rebuild-per-node-limit is set to 1

    When Create volume 0 with    size=5Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Create volume 1 with    size=5Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 1
    And Wait for volume 1 healthy

    # Write a large amount of data into both volumes, so the rebuilding will take a while.
    And Write 4 GB data to volume 0
    And Write 4 GB data to volume 1

    # Delete replica of volume 1 and replica on the same node of volume 2 to trigger (concurrent) rebuilding.
    And Delete volume 0 replica on replica node
    And Delete volume 1 replica on replica node
    Then Only one replica rebuilding on replica node will start at a time, either for volume 0 or volume 1
    And Wait until volume 0 replica rebuilding completed on replica node
    And Wait until volume 1 replica rebuilding completed on replica node

    Given Setting concurrent-replica-rebuild-per-node-limit is set to 2
    When Delete volume 0 replica on replica node
    And Delete volume 1 replica on replica node
    Then Both volume 0 and volume 1 replica rebuilding on replica node will start at the same time
    And Wait until volume 0 replica rebuilding completed on replica node
    And Wait until volume 1 replica rebuilding completed on replica node

    Given Setting concurrent-replica-rebuild-per-node-limit is set to 1
    When Delete volume 0 replica on replica node
    And Wait until volume 0 replica rebuilding started on replica node
    And Delete volume 1 replica on replica node
    And Delete volume 0 replica on replica node
    And Wait until volume 0 replica rebuilding stopped on replica node
    Then Only one replica rebuilding on replica node will start at a time, either for volume 0 or volume 1
    And Wait until volume 0 replica rebuilding completed on replica node
    And Wait until volume 1 replica rebuilding completed on replica node

    # Test the setting won't intervene normal attachment.
    Given Setting concurrent-replica-rebuild-per-node-limit is set to 1
    When Detach volume 1
    And Wait for volume 1 detached
    And Delete volume 0 replica on replica node
    And Wait until volume 0 replica rebuilding started on replica node
    And Attach volume 1
    And Wait for volume 1 healthy
    And Wait until volume 0 replica rebuilding completed on replica node
    And Wait for volume 0 healthy
    Then Check volume 0 data is intact
    And Check volume 1 data is intact

Test Setting Network For RWX Volume Endpoint
    [Tags]    volume    rwx    storage-network    sharemanager
    [Documentation]    Test if setting endpoint-network-for-rwx-volume works correctly.
    ...
    ...                Issues:
    ...                    - https://github.com/longhorn/longhorn/issues/10269
    ...                    - https://github.com/longhorn/longhorn/issues/8184
    ...
    ...                Precondition: NAD network configured.

    Given Setting endpoint-network-for-rwx-volume is set to ${EMPTY}
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    numberOfReplicas=3
    When Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0 with max replicaset
    Then Check Longhorn workload pods not running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Check sharemanager not using headless service

    And Delete deployment 0
    And Delete persistentvolumeclaim 0
    And Wait for all sharemanager to be deleted

    When Setting endpoint-network-for-rwx-volume is set to kube-system/demo-172-16-0-0
    And Create persistentvolumeclaim 1    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 1 with persistentvolumeclaim 1 with max replicaset
    Then Check Longhorn workload pods is running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Check sharemanager is using headless service

Test Setting Csi Components Resource Limits
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12224
    When Setting system-managed-csi-components-resource-limits is set to {"csi-attacher":{"requests":{"cpu":"100m","memory":"128Mi"},"limits":{"cpu":"200m","memory":"256Mi"}},"node-driver-registrar":{"requests":{"cpu":"100m","memory":"128Mi"},"limits":{"cpu":"200m","memory":"256Mi"}},"longhorn-csi-plugin":{"requests":{"cpu":"150m","memory":"128Mi"},"limits":{"cpu":"250m","memory":"256Mi"}}}
    And Wait for Longhorn components all running
    Then Run command and wait for output
    ...    kubectl get pod -l app=csi-attacher -o jsonpath='{.items[0].spec.containers[*].resources.requests}' -n longhorn-system
    ...    {"cpu":"100m","memory":"128Mi"}
    And Run command and wait for output
    ...    kubectl get pod -l app=csi-attacher -o jsonpath='{.items[0].spec.containers[*].resources.limits}' -n longhorn-system
    ...    {"cpu":"200m","memory":"256Mi"}
    And Run command and wait for output
    ...    kubectl get pod -l app=longhorn-csi-plugin -o jsonpath='{.items[0].spec.containers[0].resources.requests}' -n longhorn-system
    ...    {"cpu":"100m","memory":"128Mi"}
    And Run command and wait for output
    ...    kubectl get pod -l app=longhorn-csi-plugin -o jsonpath='{.items[0].spec.containers[0].resources.limits}' -n longhorn-system
    ...    {"cpu":"200m","memory":"256Mi"}
    And Run command and wait for output
    ...    kubectl get pod -l app=longhorn-csi-plugin -o jsonpath='{.items[0].spec.containers[2].resources.requests}' -n longhorn-system
    ...    {"cpu":"150m","memory":"128Mi"}
    And Run command and wait for output
    ...    kubectl get pod -l app=longhorn-csi-plugin -o jsonpath='{.items[0].spec.containers[2].resources.limits}' -n longhorn-system
    ...    {"cpu":"250m","memory":"256Mi"}

Test Setting Blacklist For Auto Delete Pod
    [Documentation]    Test if setting blacklist-for-auto-delete-pod-when-volume-detached-unexpectedly works correctly.
    ...                Issues:
    ...                    - https://github.com/longhorn/longhorn/issues/12120
    ...                    - https://github.com/longhorn/longhorn/issues/12121
    Given Setting blacklist-for-auto-delete-pod-when-volume-detached-unexpectedly is set to apps/ReplicaSet;apps/DaemonSet
    When Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0 and liveness probe

    # Retry the instance manager deletion until the deployment pods are restarted by the disruption,
    # since a single deletion might not make the pods restart reliably.
    FOR    ${i}    IN RANGE    5
        When Delete ${DATA_ENGINE} instance manager of deployment 0 volume
        ${restarted} =    Wait for deployment 0 pods restarted    timeout=60
        IF    ${restarted}    BREAK
    END
    And Wait for deployment 0 pod stuck in CrashLoopBackOff

    When Setting blacklist-for-auto-delete-pod-when-volume-detached-unexpectedly is set to apps/DaemonSet
    And Wait for deployment 0 pods stable

Test Install With Different Format Settings
    [Tags]    uninstall    helm
    [Documentation]    Verify that Longhorn correctly handles values with different formats (
    ...                quotes, no quotes, engine specific setting) in default
    ...                settings during installation, for both helm and manifest install methods.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/11854
    ...                       https://github.com/longhorn/longhorn/issues/11810
    ...
    ...                Test steps:
    ...                1. Uninstall Longhorn.
    ...                2. If install method is helm, patch values.yaml with:
    ...                       defaultSettings.defaultReplicaCount: '{"v1":"4","v2":"2"}' (with quotes)
    ...                       defaultSettings.deletingConfirmationFlag: true (no quotes)
    ...                       defaultSettings.dataEngineHugepageEnabled: '{"v2": "false"}' (engine specific setting)
    ...                   If install method is manifest, append to default-setting.yaml section of
    ...                   longhorn.yaml:
    ...                       default-replica-count: '{"v1":"4","v2":"2"}'
    ...                       deleting-confirmation-flag: true
    ...                       data-engine-hugepage-enabled: '{"v2": "false"}'
    ...                   then install Longhorn.
    ...                3. Wait for Longhorn to be running.
    ...                4. Check that default-replica-count is {"v1":"4","v2":"2"},
    ...                   deleting-confirmation-flag is true, and data-engine-hugepage-enabled is {"v2": "false"}.
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' == 'helm'
        # Patch values.yaml: defaultReplicaCount with a quoted JSON string, deletingConfirmationFlag without quotes.
        Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.defaultReplicaCount = "{\\"v1\\": \\"4\\", \\"v2\\": \\"2\\"}" | .defaultSettings.deletingConfirmationFlag = true | .defaultSettings.dataEngineHugepageEnabled = "{\\"v2\\": \\"false\\"}"' values.yaml
    ELSE
        # Append two settings lines after the "default-setting.yaml" key in the longhorn.yaml ConfigMap,
        # using sed append. Second sed inserts default-replica-count first so it appears before
        # deleting-confirmation-flag in the block (sed /pattern/a inserts immediately after the match).
        ${manifest_cmd} =    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}deleting-confirmation-flag: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}default-replica-count: '{\\"v1\\":\\"4\\",\\"v2\\":\\"2\\"}'" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}data-engine-hugepage-enabled: '{\\"v2\\":\\"false\\"}'" longhorn.yaml
        Install Longhorn    custom_cmd=${manifest_cmd}
    END

    Then Wait for longhorn ready
    And Setting default-replica-count should be {"v1":"4","v2":"2"}
    And Setting deleting-confirmation-flag should be true
    And Setting data-engine-hugepage-enabled should be {"v2":"false"}

Test TooManySnapshots Volume Condition
    [Tags]    snapshot
    [Documentation]    Test TooManySnapshots volume condition when snapshot count reaches warning threshold.
    ...    Issue: https://github.com/longhorn/longhorn/issues/12396
    ...    1. Set snapshot-max-count to 10
    ...    2. Set snapshot-count-warning-threshold to 5
    ...    3. Create a volume without setting snapshotMaxCount
    ...    4. Create 5 snapshots for the volume
    ...    5. Check TooManySnapshots volume condition is True
    ...    6. Check TooManySnapshots volume condition message contains
    ...       "at or over the warning threshold 5"
    ...    7. Remove all snapshots
    ...    8. Check TooManySnapshots volume condition is False
    ...    9. Check TooManySnapshots volume condition message is empty
    ...
    ...    Repeat the above steps with different combinations
    [Template]    Verify TooManySnapshots Condition After Creating Snapshots
    # snapshot-max-count    warning-threshold    volume snapshotMaxCount    expected warning snapshot count
    # warning at min(10, 5, -) (5)
    snapshot_max_count=10    warning_threshold=5    volume_snapshot_max_count=0    expected_warning_snapshot_count=5
    # warning at min(10, 5, 15) (5)
    snapshot_max_count=10    warning_threshold=5    volume_snapshot_max_count=15    expected_warning_snapshot_count=5
    # warning at min(10, 5, 5) (5)
    snapshot_max_count=10    warning_threshold=5    volume_snapshot_max_count=5    expected_warning_snapshot_count=5
    # warning at min(10, 5, 3) (3)
    snapshot_max_count=10    warning_threshold=5    volume_snapshot_max_count=3    expected_warning_snapshot_count=3
    # warning at min(3, 5, -) (3)
    snapshot_max_count=3    warning_threshold=5    volume_snapshot_max_count=0    expected_warning_snapshot_count=3
    # warning at min(10, 15, -) (10)
    snapshot_max_count=10    warning_threshold=15    volume_snapshot_max_count=0    expected_warning_snapshot_count=10

Test Snapshot Max Count And Snapshot Count Warning Threshold Setting
    [Tags]    snapshot    upgrade
    [Documentation]    Test snapshot-max-count and snapshot-count-warning-threshold settings,
    ...    including upgrade scenario when LONGHORN_STABLE_VERSION is defined.
    ...    Issue: https://github.com/longhorn/longhorn/issues/12934
    ...
    ...    1. Set snapshot-max-count to 5
    ...    2. Create and attach a volume
    ...    3. Create 5 snapshots for the volume
    ...    4. Check TooManySnapshots volume condition is True
    ...    5. Check TooManySnapshots volume condition message contains
    ...       "at or over the warning threshold 5"
    ...    6. Creating one more snapshot for the volume will fail
    Skip    Known issue: https://github.com/longhorn/longhorn/issues/12934

    ${LONGHORN_STABLE_VERSION} =    Get Environment Variable    LONGHORN_STABLE_VERSION    default=''
    IF    '${LONGHORN_STABLE_VERSION}' != ''
        Given Setting deleting-confirmation-flag is set to true
        And Uninstall Longhorn
        And Check all Longhorn CRD removed
        And Install Longhorn stable version    longhorn_namespace=${LONGHORN_NAMESPACE}
    END

    And Setting snapshot-max-count is set to 5

    And Create volume vol
    And Attach volume vol
    And Wait for volume vol healthy

    IF    '${LONGHORN_STABLE_VERSION}' != ''
        And Upgrade Longhorn to custom version
    END

    When Create 5 snapshot for volume vol
    Then Run command and wait for output
    ...    kubectl get volume -n ${LONGHORN_NAMESPACE} vol -o jsonpath='{.status.conditions[?(@.type=="TooManySnapshots")].status}'
    ...    True
    And Run command and wait for output
    ...    kubectl get volume -n ${LONGHORN_NAMESPACE} vol -o jsonpath='{.status.conditions[?(@.type=="TooManySnapshots")].message}'
    ...    at or over the warning threshold 5

    Then Create snapshot snap of volume vol will fail

Test Setting Read Only Setting Should Fail
    [Documentation]    Test that modifying a read-only setting should fail.
    ...                Issue: https://github.com/longhorn/longhorn/issues/5989
    ...                1. Modified setting current-longhorn-version to v1.12.0-invalid should fail
    When Set setting current-longhorn-version to v1.12.0-invalid will fail

Test Engine Image Liveness Probe Default Values
    [Tags]    setting    engine-image
    [Documentation]    Verify engine-image liveness probe settings exist with correct default values.
    ...                Issue: https://github.com/longhorn/longhorn/issues/12846
    When Setting engine-image-pod-liveness-probe-timeout should be 4
    And Setting engine-image-pod-liveness-probe-period should be 5
    And Setting engine-image-pod-liveness-probe-failure-threshold should be 3
    Then All engine image daemonset should have liveness probe settings
    ...    timeout=4
    ...    period=5
    ...    failure_threshold=3

Test Engine Image Liveness Probe DaemonSet Auto Update
    [Tags]    setting    engine-image
    [Documentation]    Verify DaemonSet liveness probe values are updated after patching settings.
    ...                Issue: https://github.com/longhorn/longhorn/issues/12846
    When Setting engine-image-pod-liveness-probe-timeout is set to 15
    And Setting engine-image-pod-liveness-probe-period is set to 30
    And Setting engine-image-pod-liveness-probe-failure-threshold is set to 10
    And Wait for engine image daemonset pods recreated and running
    Then All engine image daemonset should have liveness probe settings
    ...    timeout=15
    ...    period=30
    ...    failure_threshold=10
    And Run command and not expect output
    ...    kubectl -n longhorn-system get pod -l longhorn.io/component=engine-image -o jsonpath='{range .items[*]}{.status.containerStatuses[0].restartCount}{"\\n"}{end}' | grep -qv '^0$' && echo "non-zero restart count" || echo "zero restart count"
    ...    non-zero restart count

Test Engine Image Liveness Probe Invalid Value Rejection
    [Tags]    setting    engine-image
    [Documentation]    Verify that invalid values for liveness probe settings are rejected.
    ...                Issue: https://github.com/longhorn/longhorn/issues/12846
    When Set setting engine-image-pod-liveness-probe-period to -1 will fail
    And Set setting engine-image-pod-liveness-probe-timeout to 0 will fail
    And Set setting engine-image-pod-liveness-probe-failure-threshold to abc will fail
    Then All engine image daemonset should have liveness probe settings
    ...    timeout=4
    ...    period=5
    ...    failure_threshold=3

Test Engine Image Liveness Probe Multiple Engine Images
    [Tags]    setting    engine-image
    [Documentation]    Verify all engine-image DaemonSets are updated consistently when probe settings change.
    ...                Issue: https://github.com/longhorn/longhorn/issues/12846
    Given Create compatible engine image
    When Setting engine-image-pod-liveness-probe-timeout is set to 15
    And Setting engine-image-pod-liveness-probe-period is set to 30
    And Setting engine-image-pod-liveness-probe-failure-threshold is set to 10
    And Wait for engine image daemonset pods recreated and running
    Then All engine image daemonset should have liveness probe settings
    ...    timeout=15
    ...    period=30
    ...    failure_threshold=10

Test Storageclass Annotations
    [Tags]    upgrade    uninstall    helm
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13137
    ...    Verify that Longhorn storageclass has the annotations configured via
    ...    helm chart persistence.annotations during fresh install and upgrade.
    ...
    ...    This test case is only applicable for helm installation method.
    ...
    ...    Test steps:
    ...    1. Install Longhorn with persistence.annotations set to
    ...       e2e-test-annotation-key: e2e-test-annotation-value.
    ...    2. Verify the longhorn storageclass has that annotation.
    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' != 'helm'
        Skip    Test case only applicable for helm installation method
    END

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed

    ${LONGHORN_STABLE_VERSION}=    Get Environment Variable    LONGHORN_STABLE_VERSION    default=''
    IF    '${LONGHORN_STABLE_VERSION}' != ''
        And Install Longhorn stable version    longhorn_namespace=${LONGHORN_NAMESPACE}
        And Wait for longhorn ready
        When Upgrade Longhorn to custom version
        ...    custom_cmd=yq -i '.persistence.annotations.e2e-test-annotation-key = "e2e-test-annotation-value"' values.yaml
        And Wait for longhorn ready
    ELSE
        When Install Longhorn
        ...    custom_cmd=yq -i '.persistence.annotations.e2e-test-annotation-key = "e2e-test-annotation-value"' values.yaml
        And Wait for longhorn ready
    END

    Then Run command and expect output
    ...    kubectl get storageclass longhorn -o jsonpath='{.metadata.annotations.e2e-test-annotation-key}'
    ...    e2e-test-annotation-value

Test Engine Image Liveness Probe Install With Custom Values
    [Tags]    setting    engine-image    uninstall    helm
    [Documentation]    - Verify that engine-image liveness probe settings can be configured
    ...                  via Helm chart defaultSettings or manifest default-setting.yaml at install time.
    ...                - Issue: https://github.com/longhorn/longhorn/issues/12846
    ...                - Test steps:
    ...                - 1. Uninstall Longhorn and verify all CRDs removed.
    ...                - 2. Install Longhorn with custom probe values (timeout=15, period=30, failureThreshold=10).
    ...                  For helm: set via defaultSettings.engineImagePodLivenessProbeTimeout/Period/FailureThreshold.
    ...                  For manifest: append to default-setting.yaml in longhorn.yaml ConfigMap.
    ...                - 3. Wait for Longhorn ready.
    ...                - 4. Assert setting values = 15, 30, 10.
    ...                - 5. Assert DaemonSet liveness probe values = 15, 30, 10.

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' == 'helm'
        Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.engineImagePodLivenessProbeTimeout = 15 | .defaultSettings.engineImagePodLivenessProbePeriod = 30 | .defaultSettings.engineImagePodLivenessProbeFailureThreshold = 10' values.yaml
    ELSE
        ${manifest_cmd} =    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}engine-image-pod-liveness-probe-failure-threshold: 10" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}engine-image-pod-liveness-probe-period: 30" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}engine-image-pod-liveness-probe-timeout: 15" longhorn.yaml
        Install Longhorn    custom_cmd=${manifest_cmd}
    END

    Then Wait for longhorn ready
    And Setting engine-image-pod-liveness-probe-timeout should be 15
    And Setting engine-image-pod-liveness-probe-period should be 30
    And Setting engine-image-pod-liveness-probe-failure-threshold should be 10
    And All engine image daemonset should have liveness probe settings
    ...    timeout=15
    ...    period=30
    ...    failure_threshold=10

Test Engine Image Liveness Probe Upgrade With Custom Values
    [Tags]    setting    engine-image    uninstall    helm
    [Documentation]    - Verify that engine-image liveness probe settings can be configured
    ...                  via Helm chart defaultSettings or manifest default-setting.yaml at upgrade time.
    ...                - Issue: https://github.com/longhorn/longhorn/issues/12846
    ...                - Test steps:
    ...                - 1. Uninstall Longhorn and install stable version (without liveness probe settings).
    ...                - 2. Upgrade Longhorn with custom probe values (timeout=15, period=30, failureThreshold=10).
    ...                  For helm: set via defaultSettings.engineImagePodLivenessProbeTimeout/Period/FailureThreshold.
    ...                  For manifest: append to default-setting.yaml in longhorn.yaml ConfigMap.
    ...                - 3. Wait for Longhorn ready.
    ...                - 4. Assert setting values = 15, 30, 10.
    ...                - 5. Assert DaemonSet liveness probe values = 15, 30, 10.

    ${LONGHORN_STABLE_VERSION}=    Get Environment Variable    LONGHORN_STABLE_VERSION    default=''
    IF    '${LONGHORN_STABLE_VERSION}' == ''
        Skip    LONGHORN_STABLE_VERSION not set - required for upgrade test
    END

    # Precondition: Set up environment and install Longhorn
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed

    When Install Longhorn stable version
    And Set default backupstore
    And Enable v2 data engine and add block disks

    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' == 'helm'
        Upgrade Longhorn to custom version
        ...    custom_cmd=yq -i '.defaultSettings.engineImagePodLivenessProbeTimeout = 15 | .defaultSettings.engineImagePodLivenessProbePeriod = 30 | .defaultSettings.engineImagePodLivenessProbeFailureThreshold = 10' values.yaml
    ELSE
        ${manifest_cmd} =    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}engine-image-pod-liveness-probe-failure-threshold: 10" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}engine-image-pod-liveness-probe-period: 30" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}engine-image-pod-liveness-probe-timeout: 15" longhorn.yaml
        Upgrade Longhorn to custom version    custom_cmd=${manifest_cmd}
    END

    Then Wait for longhorn ready
    And Setting engine-image-pod-liveness-probe-timeout should be 15
    And Setting engine-image-pod-liveness-probe-period should be 30
    And Setting engine-image-pod-liveness-probe-failure-threshold should be 10
    Then All engine image daemonset should have liveness probe settings
    ...    timeout=15
    ...    period=30
    ...    failure_threshold=10

Test Data Engine Cpu Mask Setting
    [Documentation]    Verify that data-engine-cpu-mask accepts valid CPU specifications and
    ...                normalizes them to hex bitmask format, and that invalid values are rejected.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/13166
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates on v2 data engine
    END

    # Below values not verified in v2 instance manager pods 
    # Because v2 IM may in error state due to CPU mask exceeding available CPUs
    Given Verify data-engine-cpu-mask 0xff normalizes to {"v2":"0xff"}
    And Verify data-engine-cpu-mask 0-3 normalizes to {"v2":"0xf"}
    And Verify data-engine-cpu-mask 1-3,5,7 normalizes to {"v2":"0xae"}
    And Verify data-engine-cpu-mask (0-7) normalizes to {"v2":"0xff"}
    And Verify data-engine-cpu-mask (1-3),(5) normalizes to {"v2":"0x2e"}

    Then Set setting data-engine-cpu-mask to abc will fail
    And Set setting data-engine-cpu-mask to 1-3-5 will fail
    And Set setting data-engine-cpu-mask to ${SPACE * 3} will fail

    When Verify data-engine-cpu-mask 0 normalizes to {"v2":"0x1"}
    And Wait for v2 instance manager pods restarted
    And Wait for longhorn ready
    And Verify spdk_tgt cpu mask is 0x1 on all v2 instance manager pods
    When Verify data-engine-cpu-mask 0-1 normalizes to {"v2":"0x3"}
    And Wait for v2 instance manager pods restarted
    And Wait for longhorn ready
    And Verify spdk_tgt cpu mask is 0x3 on all v2 instance manager pods

Test Data Engine Cpu Isolation Enabled Setting
    [Documentation]    Verify that data-engine-cpu-isolation-enabled is enabled by default for v2 data engine,
    ...                and host RPS mask steers RX processing away from SPDK reactor cores.
    ...                Also verify toggling the setting updates host RPS bitmask according to CPU core rules.
    ...
    ...                - Issue: https://github.com/longhorn/longhorn/issues/13724
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates on v2 data engine
    END

    # Step 1: Verify data-engine-cpu-isolation-enabled is enabled by default
    Given Setting data-engine-cpu-isolation-enabled should be {"v2":"true"}

    # Step 2: Verify host RPS on all worker nodes steers away from SPDK cores
    And Verify host rps_cpus isolation on all worker nodes    isolation_enabled=${True}

    # Step 3: Verify invalid values are rejected
    Then Set setting data-engine-cpu-isolation-enabled to invalid will fail
    And Set setting data-engine-cpu-isolation-enabled to {"v2":"invalid"} will fail

    # Step 4: Disable CPU isolation and verify host RPS includes all online CPUs
    When Setting data-engine-cpu-isolation-enabled is set to {"v2":"false"}
    And Wait for v2 instance manager pods restarted
    And Wait for longhorn ready
    Then Verify host rps_cpus isolation on all worker nodes    isolation_enabled=${False}

    # Step 5: Re-enable CPU isolation and verify host RPS steers away from SPDK cores again
    When Setting data-engine-cpu-isolation-enabled is set to {"v2":"true"}
    And Wait for v2 instance manager pods restarted
    And Wait for longhorn ready
    Then Verify host rps_cpus isolation on all worker nodes    isolation_enabled=${True}

Test Longhorn UI PodDisruptionBudget
    [Tags]    setting    uninstall    helm
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13466
    ...
    ...                Verify that the longhorn-ui PodDisruptionBudget is created
    ...                when longhornUI.podDisruptionBudget.enabled is set via the
    ...                Helm chart, and that it prevents eviction of the longhorn-ui
    ...                pod when a node is drained.
    ...
    ...                This test case is only applicable for helm installation method.
    ...
    ...                Test steps:
    ...                1. Uninstall Longhorn.
    ...                2. Drain node 0.
    ...                3. Install Longhorn helm chart with custom settings:
    ...                   longhornUI.podDisruptionBudget.enabled = true
    ...                   longhornUI.podDisruptionBudget.minAvailable = 2
    ...                4. After Longhorn installed, check longhorn-ui pdb exists
    ...                   with minAvailable = 2.
    ...                5. Force drain node 1 should fail with error messages
    ...                   *error when evicting pods*longhorn-ui*
    ...                6. Uninstall Longhorn, uncordon node 0, then re-install Longhorn
    ...                   without custom settings to restore the environment.
    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' != 'helm'
        Skip    Test case only applicable for helm installation method
    END

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed
    And Force drain node 0

    When Install Longhorn
    ...    custom_cmd=yq -i '.longhornUI.podDisruptionBudget.enabled = true | .longhornUI.podDisruptionBudget.minAvailable = 2' values.yaml

    Then Run command and expect output
    ...    kubectl get pdb longhorn-ui -n ${LONGHORN_NAMESPACE}
    ...    longhorn-ui
    And Run command and expect output
    ...    kubectl get pdb longhorn-ui -n ${LONGHORN_NAMESPACE} -o jsonpath='{.spec.minAvailable}'
    ...    2

    And Force drain node 1 and expect failure
    ...    *error when evicting pods*longhorn-ui*

    And Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed
    And Uncordon node 0
    And Uncordon node 1
    And Install Longhorn
    And Wait for longhorn ready

Test Node Status Should Not Be Updated When Unchanged
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14062
    ...    1. Set snapshot-data-integrity to {"v1":"fast-check","v2":"fast-check"}.
    ...    2. Enable the 1-minute cronjob to ensure that lastPeriodicCheckedAt (LAST_CHECK) is updated on all Longhorn nodes.
    ...    3. Record each node's lastPeriodicCheckedAt and wait until it is newer, or populated if initially missing.
    ...    4. Set snapshot-data-integrity-cronjob to {"v1":"0 0 1 1 *","v2":"0 0 1 1 *"} to prevent further checks.
    ...    5. Wait 30 seconds for pending node status updates to settle.
    ...    6. Record the sum of apiserver_request_total from the API server /metrics endpoint,
    ...       filtered by group="longhorn.io", resource="nodes", and verb="PUT".
    ...       Fail if metrics retrieval fails or no matching counter is available.
    ...    7. Wait 60 seconds, then retrieve the same PUT request count again.
    ...    8. Verify AFTER - BEFORE <= 3 for v1 or <= 6 for v2 to allow periodic disk health updates.
    Given Setting snapshot-data-integrity is set to {"v1":"fast-check","v2":"fast-check"}
    And Setting snapshot-data-integrity-cronjob is set to {"v1":"*/1 * * * *","v2":"*/1 * * * *"}
    Then Wait for all nodes to have updated periodic snapshot check timestamps

    When Setting snapshot-data-integrity-cronjob is set to {"v1":"0 0 1 1 *","v2":"0 0 1 1 *"}
    # Wait for pending node status updates to complete before measuring PUT requests.
    Sleep    30s
    ${before}=    Get Metrics    apiserver_request_total    {"group": "longhorn.io", "resource": "nodes", "verb": "PUT"}
    Sleep    60s
    ${after}=    Get Metrics    apiserver_request_total    {"group": "longhorn.io", "resource": "nodes", "verb": "PUT"}
    ${delta}=    Evaluate    $after - $before
    # Periodic disk health checks may trigger legitimate Node status PUT requests every 10 minutes.
    # Allow up to one PUT per disk in a 3-node cluster (v1: 3 filesystem disks; v2: 3 filesystem + 3 block disks).
    ${allowed_delta}=    Set Variable If    '${DATA_ENGINE}' == 'v1'    ${3}    ${6}
    Should Be True    ${delta} <= ${allowed_delta}    Longhorn Node PUT requests exceeded the allowance for periodic disk health updates
