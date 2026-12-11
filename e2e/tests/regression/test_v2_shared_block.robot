*** Settings ***
Documentation    v2 Shared Block Volume Test Cases
...
...    A shared block volume is a v2 RWX volume with spec.sharedBlock that
...    exposes the raw NVMe/TCP block device on every attached node instead of
...    going through a share manager. Hosts coordinate writes with NVMe
...    reservations.

Test Tags    regression    v2    shared-block

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/snapshot.resource
Resource    ../keywords/backup.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/host.resource
Resource    ../keywords/node.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/shared_block.resource

Test Setup    Set up v2 test environment
Test Teardown    Cleanup test resources

*** Test Cases ***
Test Shared Block Volume Basic Multi-Node IO
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Create a shared block volume and attach it to node 0 and node 1.
    ...    2. Write data on each node and read it from the other node.
    ...    3. Detach node 1 and verify node 0 still serves the data.
    ...    4. Detach all, reattach both nodes and verify the data is intact.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    When Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy

    When Write 100 MB data to volume 0 at offset 0    node_id=0
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    Then Check 100 MB data of volume 0 at offset 0 is intact    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0

    When Detach shared block volume 0 from node 1
    Then Volume 0 should be attached to node 0
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=0
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0

    When Detach volume 0 from node 0
    And Wait for volume 0 detached
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    Then Check 100 MB data of volume 0 at offset 0 is intact    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0

Test Shared Block Volume Attached To Three Nodes
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0, node 1 and node 2.
    ...    2. Write data on each node and read it from the other nodes.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    When Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Attach shared block volume 0 to node 2
    And Wait for volume 0 healthy

    When Write 100 MB data to volume 0 at offset 0    node_id=0
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    And Write 100 MB data to volume 0 at offset 400    node_id=2
    Then Check 100 MB data of volume 0 at offset 0 is intact    node_id=1
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=2
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=2
    And Check 100 MB data of volume 0 at offset 400 is intact    node_id=0
    And Check 100 MB data of volume 0 at offset 400 is intact    node_id=1

Test Shared Block Volume Workload Expansion
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Create a RWX block PVC with a sharedBlock storageclass and
    ...       use it from pod 0 on node 0 and pod 1 on node 1.
    ...    2. Write data from each pod and read it from the other pod.
    ...    3. Expand the PVC and verify both pods see the new size.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create storageclass ${SHARED_BLOCK_STORAGECLASS} with    dataEngine=v2    sharedBlock=true
    And Create persistentvolumeclaim 0    volume_type=RWX    volumeMode=Block    sc_name=${SHARED_BLOCK_STORAGECLASS}    storage_size=2Gi
    And Create pod 0 using persistentvolumeclaim 0 on node 0    block_volume=${True}
    And Wait for pod 0 running
    And Create pod 1 using persistentvolumeclaim 0 on node 1    block_volume=${True}
    And Wait for pod 1 running
    And Wait for volume of persistentvolumeclaim 0 healthy

    When Write 100 MB data to block device in pod 0 at offset 0
    And Write 100 MB data to block device in pod 1 at offset 200
    Then Check 100 MB data of block device in pod 1 at offset 0 is intact
    And Check 100 MB data of block device in pod 0 at offset 200 is intact

    When Expand persistentvolumeclaim 0 size to 3Gi
    Then Wait for volume of persistentvolumeclaim 0 size to be 3Gi
    And Assert block device size in pod 0 is 3Gi
    And Assert block device size in pod 1 is 3Gi
    And Check 100 MB data of block device in pod 0 at offset 0 is intact
    And Check 100 MB data of block device in pod 1 at offset 200 is intact

Test Shared Block Volume Primary Handover
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Use a RWX block PVC with a sharedBlock storageclass from pod 0
    ...       on node 0, where the engine runs, and pod 1 on node 1. Both
    ...       nodes register, and node 0 acquires a Write Exclusive All
    ...       Registrants reservation, so both nodes can write.
    ...    2. Keep writing from pod 1 while deleting pod 0, and verify the
    ...       primary frontend is handed over to node 1 with the engine staying
    ...       on node 0, no write fails and the reservation is kept.
    ...    3. Create pod 2 on node 0, and verify node 0 joins as a secondary
    ...       frontend with the primary staying on node 1.
    ...    4. Keep writing from pod 2 while deleting pod 1, and verify the
    ...       primary frontend is handed back to node 0, no write fails and
    ...       the reservation is kept.
    ...    5. Delete pod 2 to detach the volume, create pod 3 on node 1, and
    ...       verify the engine starts on node 1 with the reservation restored
    ...       and the data intact.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create storageclass ${SHARED_BLOCK_STORAGECLASS} with    dataEngine=v2    sharedBlock=true
    And Create persistentvolumeclaim 0    volume_type=RWX    volumeMode=Block    sc_name=${SHARED_BLOCK_STORAGECLASS}    storage_size=2Gi
    And Create pod 0 using persistentvolumeclaim 0 on node 0    block_volume=${True}
    And Wait for pod 0 running
    And Create pod 1 using persistentvolumeclaim 0 on node 1    block_volume=${True}
    And Wait for pod 1 running
    And Wait for volume of persistentvolumeclaim 0 healthy
    ${volume_name} =    Get volume name of persistentvolumeclaim 0
    And Volume ${volume_name} engine should be on node 0
    And Write 100 MB data to block device in pod 0 at offset 0
    And Write 100 MB data to block device in pod 1 at offset 200
    And Run nvme resv-register for volume ${volume_name} on node 0    --nrkey=0x1 --rrega=0 --cptpl=3
    And Run nvme resv-register for volume ${volume_name} on node 1    --nrkey=0x2 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume ${volume_name} on node 0    --crkey=0x1 --racqa=0 --rtype=5
    And Wait for volume ${volume_name} reservation holder key to be 0x1

    When Keep writing to block device in pod 1 in background
    And Delete pod 0
    Then Wait for volume ${volume_name} primary frontend on node 1
    And Wait for volume ${volume_name} frontend not on node 0
    And Wait for volume of persistentvolumeclaim 0 healthy
    And Stop background writes in pod 1 and check they succeeded
    And Volume ${volume_name} engine should be on node 0
    And Wait for volume ${volume_name} reservation holder key to be 0x1
    And Check 100 MB data of block device in pod 1 at offset 0 is intact

    When Create pod 2 using persistentvolumeclaim 0 on node 0    block_volume=${True}
    And Wait for pod 2 running
    Then Wait for volume ${volume_name} frontend on node 0
    And Wait for volume ${volume_name} primary frontend on node 1
    And Check 100 MB data of block device in pod 2 at offset 200 is intact

    When Keep writing to block device in pod 2 in background
    And Delete pod 1
    Then Wait for volume ${volume_name} primary frontend on node 0
    And Wait for volume ${volume_name} frontend not on node 1
    And Wait for volume of persistentvolumeclaim 0 healthy
    And Stop background writes in pod 2 and check they succeeded
    And Volume ${volume_name} engine should be on node 0
    And Wait for volume ${volume_name} reservation holder key to be 0x1

    When Delete pod 2
    And Wait for volume of persistentvolumeclaim 0 detached
    And Create pod 3 using persistentvolumeclaim 0 on node 1    block_volume=${True}
    And Wait for pod 3 running
    Then Wait for volume of persistentvolumeclaim 0 healthy
    And Volume ${volume_name} engine should be on node 1
    And Wait for volume ${volume_name} reservation reported by node 1
    And Wait for volume ${volume_name} reservation holder key to be 0x1
    And Check 100 MB data of block device in pod 3 at offset 0 is intact
    And Check 100 MB data of block device in pod 3 at offset 200 is intact

Test Shared Block Volume Expansion
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0 and node 1.
    ...    2. Expand the volume while it is attached to both nodes.
    ...    3. Write beyond the original size on each node and verify the
    ...       data from the other node.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0    size=2Gi
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Write 100 MB data to volume 0 at offset 0    node_id=0

    When Expand volume 0 to 3Gi
    Then Wait for volume 0 size to be 3Gi
    And Wait for volume 0 healthy

    When Write 100 MB data to volume 0 at offset 2148    node_id=0
    And Write 100 MB data to volume 0 at offset 2348    node_id=1
    Then Check 100 MB data of volume 0 at offset 2148 is intact    node_id=1
    And Check 100 MB data of volume 0 at offset 2348 is intact    node_id=0
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=1

Test Shared Block Volume Snapshot Revert And Full Copy Clone
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Write data to a shared block volume attached to two nodes and
    ...       take a snapshot.
    ...    2. Full-copy clone a shared block volume from the snapshot and
    ...       verify the data from two nodes.
    ...    3. Overwrite the data, revert the volume to the snapshot and
    ...       verify it matches the clone again from two nodes.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Write 100 MB data to volume 0 at offset 0    node_id=0
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    And Create snapshot 0 of volume 0

    When Create volume 1 from snapshot 0 of volume 0    dataEngine=v2    accessMode=RWX    sharedBlock=True    cloneMode=full-copy
    And Wait for volume 1 cloning to complete
    And Attach shared block volume 1 to node 0
    And Attach shared block volume 1 to node 1
    And Wait for volume 1 healthy
    Then Check 100 MB data of volume 1 at offset 0 matches recorded data of volume 0    node_id=1
    And Check 100 MB data of volume 1 at offset 200 matches recorded data of volume 0    node_id=0

    When Write 100 MB data to volume 0 at offset 0    node_id=1
    And Detach volume 0 from node 1
    And Detach volume 0 from node 0
    And Wait for volume 0 detached
    And Attach volume 0 in maintenance mode
    And Wait for volume 0 healthy
    And Revert volume 0 to snapshot 0
    And Detach volume 0
    And Wait for volume 0 detached
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    Then Check 100 MB data of volume 0 at offset 0 matches volume 1    node_id=1
    And Check 100 MB data of volume 0 at offset 200 matches volume 1    node_id=0

Test Shared Block Volume Backup Restore And DR Volume
    [Tags]    backup
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Write data to a shared block volume attached to two nodes and
    ...       back it up.
    ...    2. Restore a shared block volume from the backup and verify the
    ...       data from two nodes.
    ...    3. Create a shared block DR volume from the backup, activate it
    ...       and verify the data from two nodes.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Write 100 MB data to volume 0 at offset 0    node_id=0
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    And Create backup 0 for volume 0

    When Create volume 1 from backup 0 of volume 0    dataEngine=v2    accessMode=RWX    sharedBlock=True
    And Wait for volume 1 restoration from backup 0 of volume 0 completed
    And Wait for volume 1 detached
    And Attach shared block volume 1 to node 0
    And Attach shared block volume 1 to node 1
    And Wait for volume 1 healthy
    Then Check 100 MB data of volume 1 at offset 0 matches recorded data of volume 0    node_id=1
    And Check 100 MB data of volume 1 at offset 200 matches recorded data of volume 0    node_id=0

    When Create DR volume 2 from backup 0 of volume 0    dataEngine=v2    accessMode=RWX    sharedBlock=True
    And Wait for volume 2 restoration from backup 0 of volume 0 completed
    And Activate DR volume 2
    And Attach shared block volume 2 to node 0
    And Attach shared block volume 2 to node 1
    And Wait for volume 2 healthy
    Then Check 100 MB data of volume 2 at offset 0 matches recorded data of volume 0    node_id=1
    And Check 100 MB data of volume 2 at offset 200 matches recorded data of volume 0    node_id=0

Test Shared Block Volume Replica Rebuilding
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0 and node 1 and write data.
    ...    2. Delete a replica and write more data from node 1 while it rebuilds.
    ...    3. Wait for the rebuilding and verify all data from both nodes.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Write 100 MB data to volume 0 at offset 0    node_id=0

    And Record volume 0 replica name on node 1

    When Delete volume 0 replica on node 1
    And Check volume 0 replica not reused on node 1
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    Then Wait until volume 0 replica rebuilding completed on node 1
    And Wait for volume 0 healthy
    And Check volume 0 replica not reused on node 1
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0

Test Shared Block Volume Instance Manager Restart
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0 (engine) and node 1.
    ...    2. Restart the instance manager on node 1 and verify node 0 keeps
    ...       serving I/O and node 1 recovers its frontend.
    ...    3. Restart the instance manager of the engine and verify the volume
    ...       recovers on both nodes with the data intact.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Write 100 MB data to volume 0 at offset 0    node_id=0

    When Delete v2 instance manager on node 1
    And Wait volume 0 replica on node 1 stopped
    Then Write 100 MB data to volume 0 at offset 200    node_id=0
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=0
    And Wait for volume 0 healthy
    And Wait for volume 0 frontend on node 1
    And Wait for volume 0 block device ready on node 1
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=1

    When Delete v2 instance manager of volume 0
    And Wait volume 0 replica on node 0 stopped
    # The volume status is healthy until the engine failure is detected, so
    # wait for the volume to be reattached with the replica on node 0 rebuilding.
    And Wait for volume 0 degraded
    Then Wait for volume 0 healthy
    And Wait for volume 0 frontend on node 0
    And Wait for volume 0 frontend on node 1
    And Wait for volume 0 block device ready on node 0
    And Wait for volume 0 block device ready on node 1
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0

Test Shared Block Volume Reservation Preempt Fences Node
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0 and node 1.
    ...    2. Node 0 registers key 0x1 and acquires a Write Exclusive reservation.
    ...    3. Node 1 registers key 0x2 and preempts node 0.
    ...    4. Verify the holder in the volume status is updated, node 1 can
    ...       write, node 0 is fenced from writing but can still read.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy

    When Run nvme resv-register for volume 0 on node 0    --nrkey=0x1 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 0    --crkey=0x1 --racqa=0 --rtype=1
    Then Wait for volume 0 reservation holder key to be 0x1

    When Run nvme resv-register for volume 0 on node 1    --nrkey=0x2 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 1    --crkey=0x2 --prkey=0x1 --racqa=1 --rtype=1
    Then Wait for volume 0 reservation holder key to be 0x2
    And Write 100 MB data to volume 0 at offset 0    node_id=1
    And Write to volume 0 on node 0 should be fenced
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=0
