*** Settings ***
Documentation    Local data engine keywords

Library    OperatingSystem
Library    Collections
Library    ../libs/keywords/instancemanager_keywords.py
Library    ../libs/keywords/local_engine_keywords.py
Resource    common.resource
Resource    deployment.resource
Resource    node.resource
Resource    persistentvolumeclaim.resource
Resource    setting.resource
Resource    storageclass.resource
Resource    volume.resource

*** Keywords ***
Set up local engine test
    Skip If    '${DATA_ENGINE}' != 'local'    Local-engine tests require DATA_ENGINE=local
    ${node_name}=    Get Environment Variable    LOCAL_ENGINE_NODE
    ${disk_path}=    Get Environment Variable    LOCAL_ENGINE_DISK_PATH
    ${second_disk_path}=    Get Environment Variable    LOCAL_ENGINE_SECOND_DISK_PATH    ${EMPTY}
    Set Suite Variable    ${LOCAL_ENGINE_NODE}    ${node_name}
    Set Suite Variable    ${LOCAL_ENGINE_DISK_PATH}    ${disk_path}
    Set Suite Variable    ${LOCAL_ENGINE_DISK_NAME}    local-engine-e2e
    Set Suite Variable    ${LOCAL_ENGINE_SECOND_DISK_PATH}    ${second_disk_path}
    Set Suite Variable    ${LOCAL_ENGINE_SECOND_DISK_NAME}    local-engine-e2e-second
    ${auto_delete_setting}=    get_setting    auto-delete-pod-when-volume-detached-unexpectedly
    Set Suite Variable    ${ORIGINAL_AUTO_DELETE_POD_SETTING}    ${auto_delete_setting}
    ${capacity_tracking_setting}=    get_setting    csi-storage-capacity-tracking
    Set Suite Variable    ${ORIGINAL_CAPACITY_TRACKING_SETTING}    ${capacity_tracking_setting}
    ${local_data_engine_setting}=    get_setting    local-data-engine
    Set Suite Variable    ${ORIGINAL_LOCAL_DATA_ENGINE_SETTING}    ${local_data_engine_setting}
    Should Not Be Empty    ${node_name}    LOCAL_ENGINE_NODE must name the Kubernetes node used by the test
    Should Not Be Empty    ${disk_path}    LOCAL_ENGINE_DISK_PATH must identify a dedicated, disposable block device
    Clean up local engine test
    ${disk_names}=    Create List    ${LOCAL_ENGINE_DISK_NAME}
    ${disk_paths}=    Create List    ${LOCAL_ENGINE_DISK_PATH}
    IF    $second_disk_path
        Append To List    ${disk_names}    ${LOCAL_ENGINE_SECOND_DISK_NAME}
        Append To List    ${disk_paths}    ${LOCAL_ENGINE_SECOND_DISK_PATH}
    END
    assert_local_engine_disk_paths_available
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${disk_names}
    ...    ${disk_paths}
    update_setting    local-data-engine    true

Clean up local engine suite
    Clean up local engine test
    ${local_data_engine_setting}=    Get Variable Value    \${ORIGINAL_LOCAL_DATA_ENGINE_SETTING}    ${NONE}
    IF    $local_data_engine_setting is not None
        Run Keyword And Ignore Error
        ...    update_setting
        ...    local-data-engine
        ...    ${local_data_engine_setting}
    END

Clean up local engine test
    Run Keyword And Ignore Error    cleanup_deployments
    Run Keyword And Ignore Error    cleanup_persistentvolumeclaims
    Run Keyword And Ignore Error    cleanup_volumes
    Run Keyword And Ignore Error    cleanup_storageclasses
    ${node_name}=    Get Variable Value    \${LOCAL_ENGINE_NODE}    ${NONE}
    IF    $node_name
        Run Keyword And Ignore Error    Remove second local engine test disk
        Run Keyword And Ignore Error    Remove local engine test disk
    END
    Run Keyword And Ignore Error    cleanup_node_exec
    ${auto_delete_setting}=    Get Variable Value    \${ORIGINAL_AUTO_DELETE_POD_SETTING}    ${NONE}
    IF    $auto_delete_setting is not None
        Run Keyword And Ignore Error
        ...    update_setting
        ...    auto-delete-pod-when-volume-detached-unexpectedly
        ...    ${auto_delete_setting}
    END
    ${capacity_tracking_setting}=    Get Variable Value    \${ORIGINAL_CAPACITY_TRACKING_SETTING}    ${NONE}
    IF    $capacity_tracking_setting is not None
        Run Keyword And Ignore Error
        ...    update_setting
        ...    csi-storage-capacity-tracking
        ...    ${capacity_tracking_setting}
    END

Create local engine volume ${volume_id} should be rejected
    [Documentation]    Attempt to create a local data engine volume whose spec the
    ...    admission webhook must reject, and confirm the rejection names the
    ...    offending field.
    ...
    ...    The defaults describe a valid local volume, so each caller overrides
    ...    exactly the one field under test. retry=False surfaces the webhook
    ...    error instead of retrying a request that can never succeed.
    [Arguments]    ${reason}    ${numberOfReplicas}=${1}    ${dataLocality}=strict-local
    ...    ${accessMode}=RWO    ${migratable}=${False}    ${encrypted}=${False}
    ...    ${backingImage}=${EMPTY}    ${frontend}=blockdev
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${err} =    Run Keyword And Expect Error    *
    ...    create_volume    ${volume_name}    size=1Gi    dataEngine=local
    ...    numberOfReplicas=${numberOfReplicas}    dataLocality=${dataLocality}
    ...    accessMode=${accessMode}    migratable=${migratable}    encrypted=${encrypted}
    ...    backingImage=${backingImage}    frontend=${frontend}    retry=${False}
    Should Contain    ${err}    ${reason}

Add and verify local engine test disk
    [Documentation]    Register the test disk. The optional argument is the
    ...    disk's immutable provisioning mode; lvm disks default to thick.
    [Arguments]    ${provisioning_mode}=${EMPTY}
    add_disk
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_NODE}
    ...    lvm
    ...    ${LOCAL_ENGINE_DISK_PATH}
    ...    provisioning_mode=${provisioning_mode}
    wait_for_local_engine_disk_ready
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_DISK_PATH}
    wait_for_local_engine_disk_backend_initialized
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_DISK_PATH}

Use pre-created volume group ${vg_name} for local engine test disk
    [Documentation]    Create an empty volume group on the host from the test
    ...    device, as an administrator would, and register the disk by the
    ...    volume group's /dev/<vg> path for the rest of the test. Skips when
    ...    the host has no LVM tools.
    ${available}=    local_engine_host_lvm_available    ${LOCAL_ENGINE_NODE}
    Skip If    not ${available}
    ...    Host ${LOCAL_ENGINE_NODE} has no LVM tools to pre-create a volume group
    create_local_engine_host_volume_group
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${vg_name}
    ...    ${LOCAL_ENGINE_DISK_PATH}
    Set Test Variable    ${LOCAL_ENGINE_HOST_VG_NAME}    ${vg_name}
    Set Test Variable    ${LOCAL_ENGINE_HOST_VG_DEVICE}    ${LOCAL_ENGINE_DISK_PATH}
    Set Test Variable    ${LOCAL_ENGINE_DISK_PATH}    /dev/${vg_name}

Add and verify adopted local engine test disk
    [Documentation]    Register the disk by the volume group path and verify
    ...    Longhorn adopted the group: it is tagged, keeps the
    ...    administrator's name, and its UUID became the disk UUID.
    add_disk
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_NODE}
    ...    lvm
    ...    ${LOCAL_ENGINE_DISK_PATH}
    wait_for_local_engine_disk_ready
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_DISK_PATH}
    wait_for_local_engine_adopted_volume_group_initialized
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_HOST_VG_NAME}

Verify local engine test disk stays ready
    verify_local_engine_disk_stays_ready
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}

Clean up local engine test and remove host volume group
    [Documentation]    Teardown for the adoption test: a failure must not
    ...    leave the host-created volume group on the device for later tests.
    Run Keyword And Ignore Error    Clean up local engine test
    ${vg_name}=    Get Variable Value    \${LOCAL_ENGINE_HOST_VG_NAME}    ${NONE}
    ${device}=    Get Variable Value    \${LOCAL_ENGINE_HOST_VG_DEVICE}    ${NONE}
    IF    $vg_name and $device
        Run Keyword And Ignore Error    remove_local_engine_host_volume_group
        ...    ${LOCAL_ENGINE_NODE}
        ...    ${vg_name}
        ...    ${device}
    END

Use stable device alias for local engine test disk
    [Documentation]    Register the test disk by a udev alias of its device
    ...    (/dev/disk/by-id, else /dev/disk/by-path) instead of the kernel
    ...    name, for the rest of the test only. Skips when the device has none.
    ${alias}=    get_local_engine_disk_stable_alias
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_PATH}
    Skip If    not $alias
    ...    Device ${LOCAL_ENGINE_DISK_PATH} on ${LOCAL_ENGINE_NODE} has no /dev/disk/by-id or by-path alias
    Set Test Variable    ${LOCAL_ENGINE_DISK_PATH}    ${alias}

Verify local engine test disk device is clean
    [Documentation]    Every device of the disk path (one, or several
    ...    separated by ";") carries no LVM signature and is no physical volume.
    [Arguments]    ${disk_path}=${LOCAL_ENGINE_DISK_PATH}
    verify_local_engine_disk_device_clean
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${disk_path}

Require second local engine test disk
    Skip If
    ...    not $LOCAL_ENGINE_SECOND_DISK_PATH
    ...    LOCAL_ENGINE_SECOND_DISK_PATH must identify a second dedicated, disposable block device
    Should Not Be Equal    ${LOCAL_ENGINE_DISK_PATH}    ${LOCAL_ENGINE_SECOND_DISK_PATH}

Add and verify multi-device local engine test disk
    [Documentation]    Register one LVM disk whose path lists both test
    ...    devices; the local engine turns them into one volume group.
    Set Test Variable    ${LOCAL_ENGINE_DISK_PATH}    ${LOCAL_ENGINE_DISK_PATH};${LOCAL_ENGINE_SECOND_DISK_PATH}
    Add and verify local engine test disk
    verify_local_engine_disk_spans_devices
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_DISK_PATH}

Verify local engine test disk path change is rejected
    [Arguments]    ${new_path}
    verify_local_engine_disk_path_change_rejected
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${new_path}

Verify registering local engine test disk device again is rejected
    verify_local_engine_duplicate_disk_device_rejected
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_SECOND_DISK_NAME}
    ...    ${LOCAL_ENGINE_DISK_PATH}
    ...    ${LOCAL_ENGINE_SECOND_DISK_PATH}

Clean up local engine test and wipe second test disk device
    [Documentation]    Teardown for a test that formats the second device: a
    ...    failure must not leave a filesystem on it for the next test.
    Run Keyword And Ignore Error    Clean up local engine test
    Run Keyword And Ignore Error    Wipe second local engine test disk device

Format second local engine test disk device
    format_local_engine_device    ${LOCAL_ENGINE_NODE}    ${LOCAL_ENGINE_SECOND_DISK_PATH}

Wipe second local engine test disk device
    wipe_local_engine_device    ${LOCAL_ENGINE_NODE}    ${LOCAL_ENGINE_SECOND_DISK_PATH}

Add second local engine test disk and expect it not ready
    [Arguments]    ${reason}
    # The disk never becomes ready, so do not wait for that here.
    add_disk
    ...    ${LOCAL_ENGINE_SECOND_DISK_NAME}
    ...    ${LOCAL_ENGINE_NODE}
    ...    lvm
    ...    ${LOCAL_ENGINE_SECOND_DISK_PATH}
    ...    wait=${False}
    wait_for_local_engine_disk_not_ready
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_SECOND_DISK_NAME}
    ...    ${reason}

Create local engine CSI workload
    Create storageclass longhorn-local-e2e with
    ...    dataEngine=local
    ...    numberOfReplicas=1
    ...    volumeBindingMode=WaitForFirstConsumer
    Create persistentvolumeclaim 0 without waiting for bound
    ...    sc_name=longhorn-local-e2e
    ...    storage_size=2Gi
    ${node_selector}=    Set Variable    {"kubernetes.io/hostname":"${LOCAL_ENGINE_NODE}"}
    Create deployment 0 with persistentvolumeclaim 0    node_selector=${node_selector}
    Wait for persistentvolumeclaim 0 status to be Bound
    Wait for volume of persistentvolumeclaim 0 healthy

Create local engine CSI workload with provisioning mode
    [Arguments]    ${mode}
    Create storageclass longhorn-local-e2e with
    ...    dataEngine=local
    ...    provisioningMode=${mode}
    ...    numberOfReplicas=1
    ...    volumeBindingMode=WaitForFirstConsumer
    Create persistentvolumeclaim 0 without waiting for bound
    ...    sc_name=longhorn-local-e2e
    ...    storage_size=2Gi
    ${node_selector}=    Set Variable    {"kubernetes.io/hostname":"${LOCAL_ENGINE_NODE}"}
    Create deployment 0 with persistentvolumeclaim 0    node_selector=${node_selector}
    Wait for persistentvolumeclaim 0 status to be Bound
    Wait for volume of persistentvolumeclaim 0 healthy

Create second local engine CSI workload on test storageclass
    [Documentation]    A second workload (deployment 1, claim 1) on the
    ...    storageclass the first local engine CSI workload created, pinned
    ...    to the same node.
    Create persistentvolumeclaim 1 without waiting for bound
    ...    sc_name=longhorn-local-e2e
    ...    storage_size=2Gi
    ${node_selector}=    Set Variable    {"kubernetes.io/hostname":"${LOCAL_ENGINE_NODE}"}
    Create deployment 1 with persistentvolumeclaim 1    node_selector=${node_selector}
    Wait for persistentvolumeclaim 1 status to be Bound
    Wait for volume of persistentvolumeclaim 1 healthy

Verify second local engine CSI workload backend
    ${claim_name}=    generate_name_with_suffix    claim    1
    ${volume_name}=    get_volume_name_from_persistentvolumeclaim    ${claim_name}
    ${replica_name}=    wait_for_local_engine_volume_ready
    ...    ${volume_name}
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    Set Test Variable    ${LOCAL_ENGINE_SECOND_VOLUME_NAME}    ${volume_name}
    Set Test Variable    ${LOCAL_ENGINE_SECOND_REPLICA_NAME}    ${replica_name}

Delete second local engine CSI workload and verify backend cleanup
    Delete deployment 1
    Delete persistentvolumeclaim 1
    wait_for_volume_deleted    ${LOCAL_ENGINE_SECOND_VOLUME_NAME}
    wait_for_local_engine_logical_volume_deleted
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${LOCAL_ENGINE_SECOND_REPLICA_NAME}

Verify local engine replica logical volume ${replica_name} is active
    wait_for_local_engine_logical_volume_active_state
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${replica_name}
    ...    ${True}

Verify local engine replica logical volume ${replica_name} is inactive
    wait_for_local_engine_logical_volume_active_state
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${replica_name}
    ...    ${False}

Verify local engine disk accounts at least ${data_mb} MB used
    ${used_bytes}=    Evaluate    ${data_mb} * 1024 * 1024
    wait_for_local_engine_disk_used_storage
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${used_bytes}

# The name must not normalize to the library function's
# (deactivate_local_engine_thin_pool), or the call resolves to this
# keyword itself.
Deactivate local engine test disk thin pool
    deactivate_local_engine_thin_pool
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}

Verify local engine thin pool is active
    wait_for_local_engine_thin_pool_active_state
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    ...    ${True}

Verify registering part of multi-device local engine disk is rejected
    [Arguments]    ${device_path}
    verify_local_engine_partial_disk_path_rejected
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_SECOND_DISK_NAME}
    ...    ${device_path}

Create capacity-aware local engine CSI workload
    update_setting    csi-storage-capacity-tracking    true
    Wait Until Keyword Succeeds
    ...    2 min
    ...    2 sec
    ...    Check CSI Driver Storage Capacity
    ...    true
    Create storageclass longhorn-local-capacity-e2e with
    ...    dataEngine=local
    ...    numberOfReplicas=1
    ...    volumeBindingMode=WaitForFirstConsumer
    wait_for_local_engine_storage_capacity
    ...    longhorn-local-capacity-e2e
    ...    ${LOCAL_ENGINE_NODE}
    Create persistentvolumeclaim 0 without waiting for bound
    ...    sc_name=longhorn-local-capacity-e2e
    ...    storage_size=2Gi
    Create deployment 0 with persistentvolumeclaim 0
    Wait for persistentvolumeclaim 0 status to be Bound
    Wait for volume of persistentvolumeclaim 0 healthy
    Check deployment 0 pod is running on node ${LOCAL_ENGINE_NODE}

Verify local engine CSI workload backend
    ${claim_name}=    generate_name_with_suffix    claim    0
    ${volume_name}=    get_volume_name_from_persistentvolumeclaim    ${claim_name}
    ${replica_name}=    wait_for_local_engine_volume_ready
    ...    ${volume_name}
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}
    Set Test Variable    ${LOCAL_ENGINE_VOLUME_NAME}    ${volume_name}
    Set Test Variable    ${LOCAL_ENGINE_REPLICA_NAME}    ${replica_name}
    Set Test Variable    ${LOCAL_ENGINE_VOLUME_DISK_NAME}    ${LOCAL_ENGINE_DISK_NAME}

Expand local engine CSI workload to 3Gi
    Expand persistentvolumeclaim 0 size to 3Gi
    Wait for deployment 0 volume size expanded
    ${expected_size}=    convert_size_to_bytes    3Gi
    wait_for_local_engine_logical_volume_size
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_VOLUME_DISK_NAME}
    ...    ${LOCAL_ENGINE_REPLICA_NAME}
    ...    ${expected_size}
    # Some kubelets complete filesystem expansion only on the next mount.
    Scale down deployment 0 to detach volume
    Scale up deployment 0 to attach volume
    Wait for volume of persistentvolumeclaim 0 healthy
    ${deployment_name}=    generate_name_with_suffix    deployment    0
    wait_for_filesystem_size_in_workload    ${deployment_name}    ${expected_size}

Restart local instance manager during sustained I/O
    update_setting    auto-delete-pod-when-volume-detached-unexpectedly    true
    ${deployment_name}=    generate_name_with_suffix    deployment    0
    verify_local_instance_manager_restart_during_io
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${deployment_name}

Verify local engine capacity and I/O metrics
    ${deployment_name}=    generate_name_with_suffix    deployment    0
    verify_local_engine_capacity_and_io_metrics
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_VOLUME_DISK_NAME}
    ...    ${LOCAL_ENGINE_VOLUME_NAME}
    ...    ${deployment_name}

Verify local engine provisioning backend
    [Arguments]    ${mode}
    verify_local_engine_provisioning_mode
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_VOLUME_DISK_NAME}
    ...    ${LOCAL_ENGINE_VOLUME_NAME}
    ...    ${LOCAL_ENGINE_REPLICA_NAME}
    ...    ${mode}

Verify local engine thin pool is absent
    wait_for_local_engine_thin_pool_absent
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_VOLUME_DISK_NAME}

Verify local engine thin pool is present
    wait_for_local_engine_thin_pool_present
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_DISK_NAME}

Delete local engine CSI workload and verify backend cleanup
    Delete deployment 0
    Delete persistentvolumeclaim 0
    wait_for_volume_deleted    ${LOCAL_ENGINE_VOLUME_NAME}
    wait_for_local_engine_logical_volume_deleted
    ...    ${LOCAL_ENGINE_NODE}
    ...    ${LOCAL_ENGINE_VOLUME_DISK_NAME}
    ...    ${LOCAL_ENGINE_REPLICA_NAME}

Delete and verify local engine test disk
    Remove local engine test disk

Remove local engine test disk
    Remove local engine disk    ${LOCAL_ENGINE_DISK_NAME}

Remove second local engine test disk
    Remove local engine disk    ${LOCAL_ENGINE_SECOND_DISK_NAME}

Remove local engine disk
    [Documentation]    Disable and delete a disk of the test node if it exists.
    ...    The disk may never have become ready, so disabling does not wait
    ...    for a disk UUID.
    [Arguments]    ${disk_name}
    ${exists}=    local_engine_disk_exists    ${LOCAL_ENGINE_NODE}    ${disk_name}
    IF    $exists
        disable_disk    ${LOCAL_ENGINE_NODE}    ${disk_name}    wait=${False}
        delete_disk    ${disk_name}    ${LOCAL_ENGINE_NODE}
    END
    wait_for_local_engine_disk_removed    ${LOCAL_ENGINE_NODE}    ${disk_name}

Check local instance manager is running on local engine test node
    check_instance_manager_existence_on_node    ${LOCAL_ENGINE_NODE}    local    ${True}

Check local instance manager is absent on local engine test node
    check_instance_manager_existence_on_node    ${LOCAL_ENGINE_NODE}    local    ${False}

Check local instance managers follow LVM disks on all worker nodes
    wait_for_local_instance_managers_to_follow_lvm_disks
