*** Settings ***
Documentation    Local Data Engine Test Cases
...
...    The tests need a node and a dedicated, disposable block device on it, given by
...    LOCAL_ENGINE_NODE and LOCAL_ENGINE_DISK_PATH. The tests of several devices also need
...    LOCAL_ENGINE_SECOND_DISK_PATH and are skipped without it.

Test Tags    regression    coretest    local-engine

Resource    ../../keywords/variables.resource
Resource    ../../keywords/common.resource
Resource    ../../keywords/deployment.resource
Resource    ../../keywords/host.resource
Resource    ../../keywords/io.resource
Resource    ../../keywords/k8s.resource
Resource    ../../keywords/longhorn.resource
Resource    ../../keywords/lvm.resource
Resource    ../../keywords/metrics.resource
Resource    ../../keywords/node.resource
Resource    ../../keywords/persistentvolumeclaim.resource
Resource    ../../keywords/replica.resource
Resource    ../../keywords/setting.resource
Resource    ../../keywords/storageclass.resource
Resource    ../../keywords/volume.resource
Resource    ../../keywords/workload.resource

Suite Setup    Set up local engine test suite
Test Setup    Set up test environment
Test Teardown    Clean up local engine test
Test Timeout    15 minutes

*** Variables ***
${LVM_DISK}    lvm-disk
${SECOND_LVM_DISK}    second-lvm-disk
${THIN_POOL}    longhorn-thin-pool

*** Keywords ***
Set up local engine test suite
    Skip If    '${DATA_ENGINE}' != 'local'    Local data engine tests require DATA_ENGINE=local
    ${node_name} =    Get Environment Variable    LOCAL_ENGINE_NODE
    ${disk_path} =    Get Environment Variable    LOCAL_ENGINE_DISK_PATH
    ${second_disk_path} =    Get Environment Variable    LOCAL_ENGINE_SECOND_DISK_PATH    ${EMPTY}
    Set Suite Variable    ${NODE}    ${node_name}
    Set Suite Variable    ${LVM_DISK_PATH}    ${disk_path}
    Set Suite Variable    ${SECOND_LVM_DISK_PATH}    ${second_disk_path}

Clean up local engine test
    [Documentation]    The common cleanup waits for every disk to have a UUID, so first delete a disk that
    ...    never got one. Other disks may still have volumes and are left to the common cleanup.
    FOR    ${disk_name}    IN    ${LVM_DISK}    ${SECOND_LVM_DISK}
        ${status}    ${disk_uuid} =    Run Keyword And Ignore Error    get_disk_uuid    ${NODE}    ${disk_name}
        IF    $status == 'PASS' and not $disk_uuid
            Run Keyword And Ignore Error    Delete lvm disk ${disk_name}
        END
    END
    Cleanup test resources

Require second disk
    Skip If    not $SECOND_LVM_DISK_PATH    LOCAL_ENGINE_SECOND_DISK_PATH is not set

Create storageclass for local volumes
    [Arguments]    &{config}
    Create storageclass longhorn-test with    dataEngine=local    numberOfReplicas=1
    ...    volumeBindingMode=WaitForFirstConsumer    &{config}

Create workload ${workload_id} on lvm disk
    [Documentation]    Create a deployment with a local volume on the test node.
    ...    Returns the name of the logical volume behind it.
    Create persistentvolumeclaim ${workload_id} without waiting for bound    sc_name=longhorn-test    storage_size=2Gi
    Create deployment ${workload_id} with persistentvolumeclaim ${workload_id}
    ...    node_selector={"kubernetes.io/hostname":"${NODE}"}
    ${lv_name} =    Get logical volume of workload ${workload_id}
    RETURN    ${lv_name}

Get logical volume of workload ${workload_id}
    [Documentation]    A local replica is a logical volume of the same name.
    Wait for volume of persistentvolumeclaim ${workload_id} healthy
    There should be running replicas on node ${NODE} disk ${LVM_DISK}
    ${volume_name} =    Get volume name of persistentvolumeclaim ${workload_id}
    ${lv_name} =    get_replica_name_on_node    ${volume_name}    ${NODE}
    Wait for logical volume ${lv_name} of disk ${LVM_DISK} on node ${NODE} to be active
    RETURN    ${lv_name}

Delete workload ${workload_id} with logical volume ${lv_name}
    Delete deployment ${workload_id}
    Delete persistentvolumeclaim ${workload_id} and wait for its volume to be deleted
    Wait for logical volume ${lv_name} of disk ${LVM_DISK} on node ${NODE} to be absent

Delete lvm disk ${disk_name}
    Disable disk ${disk_name} scheduling without ready check on node ${NODE}
    Delete disk ${disk_name} on node ${NODE}

I/O of deployment ${deployment_id} should survive local instance manager restart
    Record deployment ${deployment_id} pod UIDs
    Start fsync writer on deployment ${deployment_id}
    Delete local instance manager on node ${NODE}
    Check local instance manager pods recreated
    Wait for volume of persistentvolumeclaim ${deployment_id} healthy
    Check fsync writer on deployment ${deployment_id} is making progress
    Assert no IO stall on deployment ${deployment_id} greater than 10 seconds
    Assert pod UIDs of deployment ${deployment_id} remain unchanged    num_checks=5
    Check deployment ${deployment_id} pods not restarted

Local instance manager should run only on nodes with lvm disk
    [Arguments]    @{nodes_with_lvm_disk}
    ${worker_nodes} =    get_worker_nodes
    FOR    ${worker_node}    IN    @{worker_nodes}
        IF    $worker_node in $nodes_with_lvm_disk
            Check local instance manager is running on node ${worker_node}
        ELSE
            Check local instance manager is not running on node ${worker_node}
        END
    END

Setting lvm disk ${disk_name} path to ${disk_path} should be rejected
    [Documentation]    Adds the disk when it does not exist.
    [Arguments]    ${expected_error}
    Run Keyword And Expect Error    *${expected_error}*    Run command
    ...    kubectl patch nodes.longhorn.io ${NODE} -n ${LONGHORN_NAMESPACE} --type merge -p '{"spec":{"disks":{"${disk_name}":{"diskType":"lvm","path":"${disk_path}","allowScheduling":true}}}}'

Creating local volume should be rejected
    [Documentation]    The defaults make a valid local volume, so ${config} is the only fault.
    [Arguments]    ${expected_error}    &{config}
    &{volume} =    Create Dictionary    size=1Gi    dataEngine=local    numberOfReplicas=${1}    dataLocality=strict-local    &{config}
    Create volume 0 with should fail    expected_error=*${expected_error}*    retry=${False}    &{volume}

Attached ${mode} volume should survive node reboot
    Given Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}    provisioning_mode=${mode}
    And Create storageclass for local volumes    provisioningMode=${mode}
    And Create workload 0 on lvm disk
    And Write 64 MB data to file before-reboot in deployment 0

    When Reboot volume node of deployment 0
    And Check local instance manager is running on node ${NODE}
    And Wait for volume of persistentvolumeclaim 0 healthy
    And Wait for deployment 0 pods stable
    Then Check deployment 0 data in file before-reboot is intact

    When Write 64 MB data to file after-reboot in deployment 0
    Then Check deployment 0 data in file after-reboot is intact

*** Test Cases ***
Test Local Engine CSI Volume Lifecycle
    [Documentation]    Verify the life of a local volume, from adding its lvm disk to deleting it.
    ...    1. Adding an lvm disk turns its device into a volume group.
    ...    2. CSI provisions and attaches a one-replica local volume on that disk.
    ...    3. I/O continues in the same pod while the local instance manager restarts.
    ...    4. Data stays intact across detach and reattach.
    ...    5. Deleting the PVC removes the logical volume, and the disk can be deleted.
    Given Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}
    And Create storageclass for local volumes
    ${lv_name} =    And Create workload 0 on lvm disk
    And Write 64 MB data to file data in deployment 0

    Then I/O of deployment 0 should survive local instance manager restart
    And Check deployment 0 data in file data is intact

    When Scale down deployment 0 to detach volume
    Then Wait for logical volume ${lv_name} of disk ${LVM_DISK} on node ${NODE} to be inactive

    When Scale up deployment 0 to attach volume
    And Wait for volume of persistentvolumeclaim 0 healthy
    Then Check deployment 0 data in file data is intact

    When Delete workload 0 with logical volume ${lv_name}
    Then Delete lvm disk ${LVM_DISK}

Test Local Engine Disk Registration By Device Alias
    [Tags]    disk
    [Documentation]    Verify an lvm disk can be added by a stable link of its device.
    ...    1. Add the disk by the /dev/disk/by-id or by-path link of the device.
    ...    2. A volume works on it and holds data.
    ...    3. Deleting the disk by the link leaves no LVM signature on the device.
    ${alias} =    Given Get by-id device path for ${LVM_DISK_PATH} on node ${NODE}    links=/dev/disk/by-id/* /dev/disk/by-path/*
    Skip If    not $alias    ${LVM_DISK_PATH} on node ${NODE} has no by-id or by-path link
    And Add lvm disk ${LVM_DISK} to node ${NODE} with path ${alias}
    And Create storageclass for local volumes
    ${lv_name} =    And Create workload 0 on lvm disk

    When Write 64 MB data to file data in deployment 0
    Then Check deployment 0 data in file data is intact

    When Delete workload 0 with logical volume ${lv_name}
    And Delete lvm disk ${LVM_DISK}
    Then Wait for block devices ${LVM_DISK_PATH} on node ${NODE} to have no signature

Test Local Engine Volume Resize
    [Tags]    resize
    [Documentation]    Verify a local volume expands without losing data, and still survives an
    ...    instance manager restart afterwards.
    Given Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}
    And Create storageclass for local volumes
    ${lv_name} =    And Create workload 0 on lvm disk
    And Write 64 MB data to file data in deployment 0

    When Expand persistentvolumeclaim 0 size to 3Gi
    And Wait for deployment 0 volume size expanded
    Then Wait for logical volume ${lv_name} of disk ${LVM_DISK} on node ${NODE} to reach 3Gi

    # Some kubelets finish the filesystem expansion only on the next mount.
    When Scale down deployment 0 to detach volume
    And Scale up deployment 0 to attach volume
    And Wait for volume of persistentvolumeclaim 0 healthy
    Then Assert filesystem size in deployment 0 is 3Gi
    And Check deployment 0 data in file data is intact
    And I/O of deployment 0 should survive local instance manager restart
    And Check deployment 0 data in file data is intact

Test Local Engine Multi-Device Volume Group
    [Tags]    disk    multi-device
    [Documentation]    Verify an lvm disk whose path lists several devices.
    ...    1. The devices form one volume group.
    ...    2. No other disk can take one of the devices.
    ...    3. A volume larger than either device is on both of them and holds data at both ends.
    ...    4. Deleting the disk leaves no LVM signature on the devices.
    Given Require second disk
    ${disk_path} =    Set Variable    ${LVM_DISK_PATH};${SECOND_LVM_DISK_PATH}
    ${device_sizes} =    Run command on node    ${NODE}    blockdev --getsize64 ${LVM_DISK_PATH} ${SECOND_LVM_DISK_PATH}
    ${size_gb} =    Evaluate    max(int(size) for size in $device_sizes.split()) // 1024**3 + 1
    ${last_offset_mb} =    Evaluate    ${size_gb} * 1024 - 64
    When Add lvm disk ${LVM_DISK} to node ${NODE} with path ${disk_path}
    Then Setting lvm disk ${SECOND_LVM_DISK} path to ${SECOND_LVM_DISK_PATH} should be rejected    a device belongs to one volume group

    When Create storageclass for local volumes
    And Create persistentvolumeclaim 0 without waiting for bound
    ...    sc_name=longhorn-test    storage_size=${size_gb}Gi    volumeMode=Block
    And Create deployment 0 with persistentvolumeclaim 0
    ...    block_volume=${True}    node_selector={"kubernetes.io/hostname":"${NODE}"}
    ${lv_name} =    And Get logical volume of workload 0
    Then Check logical volume ${lv_name} of disk ${LVM_DISK} on node ${NODE} spans 2 devices

    When Write 64 MB data to deployment 0 at offset 0
    And Write 64 MB data to deployment 0 at offset ${last_offset_mb}
    Then Check 64 MB data of deployment 0 at offset 0 is intact
    And Check 64 MB data of deployment 0 at offset ${last_offset_mb} is intact

    When Delete workload 0 with logical volume ${lv_name}
    And Delete lvm disk ${LVM_DISK}
    Then Wait for block devices ${disk_path} on node ${NODE} to have no signature

Test Local Engine Disk Path Validation
    [Tags]    disk    validation
    [Documentation]    Verify the lvm disk paths the admission webhook rejects.
    ...    1. The path of an existing disk cannot change, because devices cannot be added to or
    ...    removed from its volume group.
    ...    2. A device can be listed only once, by one disk.
    Given Require second disk
    When Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}
    Then Setting lvm disk ${LVM_DISK} path to ${SECOND_LVM_DISK_PATH} should be rejected    cannot change
    And Setting lvm disk ${LVM_DISK} path to ${LVM_DISK_PATH};${SECOND_LVM_DISK_PATH} should be rejected    cannot change
    And Setting lvm disk ${SECOND_LVM_DISK} path to ${LVM_DISK_PATH} should be rejected    duplicate disk paths
    And Setting lvm disk ${SECOND_LVM_DISK} path to ${SECOND_LVM_DISK_PATH};${SECOND_LVM_DISK_PATH} should be rejected    twice

Test Local Engine Rejects Non-Empty Device
    [Tags]    disk    validation
    [Documentation]    Verify a device that has a filesystem is not turned into a volume group.
    [Teardown]    Run Keywords    Clean up local engine test
    ...    AND    Run Keyword And Ignore Error    Wipe block device ${SECOND_LVM_DISK_PATH} on node ${NODE}
    Given Require second disk
    And Run command on node    ${NODE}    mkfs.ext4 -F -q ${SECOND_LVM_DISK_PATH}
    When Add lvm disk ${SECOND_LVM_DISK} to node ${NODE} with path ${SECOND_LVM_DISK_PATH}    wait=${False}
    Then Wait for disk ${SECOND_LVM_DISK} on node ${NODE} Ready condition to be False    message=existing filesystem or partition table

    When Delete lvm disk ${SECOND_LVM_DISK}
    And Wipe block device ${SECOND_LVM_DISK_PATH} on node ${NODE}
    Then Wait for block devices ${SECOND_LVM_DISK_PATH} on node ${NODE} to have no signature

Test Local Engine Capacity Scheduling And Metrics
    [Tags]    capacity    metrics
    [Documentation]    Verify capacity-aware scheduling and the storage metrics.
    ...    1. The CSI provisioner advertises the capacity of the lvm disk for its node.
    ...    2. Kubernetes schedules a pod without node selector to that node, the only one with capacity.
    ...    3. The disk and volume metrics are exported.
    Given Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}
    And Setting csi-storage-capacity-tracking is set to true
    And Wait Until Keyword Succeeds    2 min    2 sec    Check CSI driver storage capacity is true
    And Create storageclass for local volumes
    And Wait for storageclass longhorn-test to advertise capacity on node ${NODE}

    When Create persistentvolumeclaim 0 without waiting for bound    sc_name=longhorn-test    storage_size=2Gi
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of persistentvolumeclaim 0 healthy
    Then Check deployment 0 pod is running on node ${NODE}
    And Storage metrics of disk ${LVM_DISK} on node ${NODE} should match the node status

    When Start fsync writer on deployment 0
    ${volume_name} =    And Get volume name of persistentvolumeclaim 0
    FOR    ${metric}    IN    write_throughput    write_iops    write_latency
        Then Metric longhorn_volume_${metric} with label {"volume":"${volume_name}"} on node ${NODE} should be positive
        And Metric longhorn_disk_${metric} with label {"disk":"${LVM_DISK}"} on node ${NODE} should be positive
    END
    FOR    ${metric}    IN    read_throughput    read_iops    read_latency
        And Metric longhorn_volume_${metric} with label {"volume":"${volume_name}"} on node ${NODE} should be present
    END

Test Local Engine Thick Provisioning
    [Tags]    provisioning-mode    thick
    [Documentation]    Verify disks and volumes are thick provisioned by default, without a thin pool.
    Given Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}
    And Create storageclass for local volumes

    ${lv_name} =    When Create workload 0 on lvm disk
    Then Check logical volume ${lv_name} of disk ${LVM_DISK} on node ${NODE} is thick provisioned
    And Wait for volume of deployment 0 actual size to be 2Gi

Test Local Engine Thin Provisioning
    [Tags]    provisioning-mode    thin
    [Documentation]    Verify a thin disk has its thin pool as long as the disk exists, and only
    ...    serves thin volumes.
    Given Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}    provisioning_mode=thin
    Then Wait for logical volume ${THIN_POOL} of disk ${LVM_DISK} on node ${NODE} to be present

    # A thick volume must not be scheduled to the thin disk.
    When Create volume 0 with    size=1Gi    numberOfReplicas=1    dataLocality=strict-local    dataEngine=local
    Then Wait for volume 0 condition Scheduled to be False
    And Delete volume 0

    When Create storageclass for local volumes    provisioningMode=thin
    ${lv_name} =    And Create workload 0 on lvm disk
    And Write 64 MB data to file data in deployment 0
    Then Check logical volume ${lv_name} of disk ${LVM_DISK} on node ${NODE} is thin provisioned
    And Check deployment 0 data in file data is intact

    When Delete workload 0 with logical volume ${lv_name}
    Then Wait for logical volume ${THIN_POOL} of disk ${LVM_DISK} on node ${NODE} to be present

Test Local Engine Volume Spec Validation
    [Tags]    validation
    [Documentation]    Verify the admission webhook rejects the volume specs the local data engine
    ...    cannot serve. No disk is needed.
    Creating local volume should be rejected    exactly one replica    numberOfReplicas=${3}
    Creating local volume should be rejected    strict-local    dataLocality=disabled
    Creating local volume should be rejected    shared access or migration    accessMode=RWX
    Creating local volume should be rejected    shared access or migration    migratable=${True}
    Creating local volume should be rejected    do not support encryption    encrypted=${True}
    Creating local volume should be rejected    do not support backing images    backingImage=no-such-image
    Creating local volume should be rejected    blockdev    frontend=iscsi

Test Local Engine Node Reboot With Attached Thick Volume
    [Tags]    reboot    provisioning-mode    thick
    [Timeout]    30 minutes
    [Documentation]    Verify an attached thick volume comes back with its data after its node
    ...    reboots. The host does not activate the logical volume at boot, the instance manager does.
    Attached thick volume should survive node reboot

Test Local Engine Node Reboot With Attached Thin Volume
    [Tags]    reboot    provisioning-mode    thin
    [Timeout]    30 minutes
    [Documentation]    Verify an attached thin volume comes back with its data after its node reboots.
    Attached thin volume should survive node reboot

Test Local Engine Node Reboot With Detached Thin Volume
    [Tags]    reboot    provisioning-mode    thin
    [Timeout]    30 minutes
    [Documentation]    Verify a node reboot brings back only the volumes that were attached.
    ...    1. Of two thin volumes with data on one disk, one is attached and one detached during the reboot.
    ...    2. After the reboot, the attached volume is healthy, the detached one stays inactive, and
    ...    the disk usage still includes their data.
    ...    3. An inactive thin pool is activated again by the next disk refresh, which reads its usage.
    ...    4. Both volumes attach with their data intact.
    Given Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}    provisioning_mode=thin
    And Create storageclass for local volumes    provisioningMode=thin
    ${attached_lv} =    And Create workload 0 on lvm disk
    ${detached_lv} =    And Create workload 1 on lvm disk
    And Write 64 MB data to file data in deployment 0
    # More than the attached volume uses, so the disk usage tells whether it is included.
    And Write 512 MB data to file data in deployment 1
    And Scale down deployment 1 to detach volume
    And Wait for logical volume ${detached_lv} of disk ${LVM_DISK} on node ${NODE} to be inactive

    When Reboot volume node of deployment 0
    And Check local instance manager is running on node ${NODE}
    And Wait for volume of persistentvolumeclaim 0 healthy
    And Wait for deployment 0 pods stable
    Then Check deployment 0 data in file data is intact
    And Wait for logical volume ${detached_lv} of disk ${LVM_DISK} on node ${NODE} to be inactive
    And Wait for disk ${LVM_DISK} on node ${NODE} to have at least 512Mi used

    When Scale down deployment 0 to detach volume
    And Wait for logical volume ${attached_lv} of disk ${LVM_DISK} on node ${NODE} to be inactive
    And Deactivate the thin pool of disk ${LVM_DISK} on node ${NODE}
    Then Wait for logical volume ${THIN_POOL} of disk ${LVM_DISK} on node ${NODE} to be active
    # Longer than the 30 seconds between disk refreshes, so the usage is not from before the deactivation.
    And Sleep    60
    And Wait for disk ${LVM_DISK} on node ${NODE} to have at least 512Mi used
    And Wait for logical volume ${attached_lv} of disk ${LVM_DISK} on node ${NODE} to be inactive
    And Wait for logical volume ${detached_lv} of disk ${LVM_DISK} on node ${NODE} to be inactive

    When Scale up deployment 0 to attach volume
    And Scale up deployment 1 to attach volume
    And Wait for volume of persistentvolumeclaim 0 healthy
    And Wait for volume of persistentvolumeclaim 1 healthy
    Then Check deployment 0 data in file data is intact
    And Check deployment 1 data in file data is intact

Test Local Engine Instance Manager Follows LVM Disk
    [Tags]    instance-manager
    [Documentation]    Verify a node runs a local instance manager only while it has an lvm disk.
    Given Local instance manager should run only on nodes with lvm disk

    When Add lvm disk ${LVM_DISK} to node ${NODE} with path ${LVM_DISK_PATH}
    Then Local instance manager should run only on nodes with lvm disk    ${NODE}

    When Delete lvm disk ${LVM_DISK}
    Then Local instance manager should run only on nodes with lvm disk
