*** Settings ***
Documentation    v2 Shared Block Volume Negative Test Cases

Test Tags    negative    v2    shared-block

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/host.resource
Resource    ../keywords/shared_block.resource

Test Setup    Set up v2 test environment
Test Teardown    Cleanup test resources

*** Test Cases ***
Test Shared Block Volume Reservation Persists After Engine Node Power Off
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0 (engine) and node 1.
    ...    2. Node 1 preempts the Write Exclusive reservation of node 0, so
    ...       node 0 is fenced from writing.
    ...    3. Power off node 0 and power it on again.
    ...    4. Verify the volume recovers on both nodes, the reservation
    ...       persisted through power loss still fences node 0, and the data
    ...       is intact. The engine may restart on either node, so both the
    ...       state persisted on node 0 and the one recorded in the volume
    ...       status are valid paths to restore the reservation.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Volume 0 engine should be on node 0
    And Run nvme resv-register for volume 0 on node 0    --nrkey=0x1 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 0    --crkey=0x1 --racqa=0 --rtype=1
    And Run nvme resv-register for volume 0 on node 1    --nrkey=0x2 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 1    --crkey=0x2 --prkey=0x1 --racqa=1 --rtype=1
    And Wait for volume 0 reservation holder key to be 0x2
    And Write 100 MB data to volume 0 at offset 0    node_id=1
    And Write to volume 0 on node 0 should be fenced

    When Power off node 0 for 2 mins
    And Wait for longhorn ready
    Then Wait for volume 0 healthy
    And Wait for volume 0 frontend on node 0
    And Wait for volume 0 frontend on node 1
    And Wait for volume 0 block device ready on node 0
    And Wait for volume 0 block device ready on node 1
    And Wait for volume 0 reservation holder key to be 0x2
    And Write to volume 0 on node 0 should be fenced
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=0
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0

Test Shared Block Volume Primary Handover With Longhorn Manager Restart
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Use a RWX block PVC with a sharedBlock storageclass from pod 0
    ...       on node 0, where the engine runs, and pod 1 on node 1.
    ...    2. Keep writing from pod 1, delete pod 0 to hand over the primary
    ...       frontend, and restart longhorn-manager on all nodes right away.
    ...    3. Verify the handover completes with only the engine frontend on
    ...       node 1 active, the engine staying on node 0, no write fails and
    ...       the data is intact.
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

    When Keep writing to block device in pod 1 in background
    And Delete pod 0
    And Delete Longhorn DaemonSet longhorn-manager pod on all nodes simultaneously
    And Wait for Longhorn components all running
    Then Wait for volume ${volume_name} primary frontend on node 1
    And Wait for volume ${volume_name} frontend not on node 0
    And Volume ${volume_name} active engine frontend should be on node 1
    And Wait for volume of persistentvolumeclaim 0 healthy
    And Stop background writes in pod 1 and check they succeeded
    And Volume ${volume_name} engine should be on node 0
    And Check 100 MB data of block device in pod 1 at offset 0 is intact

Test Shared Block Volume Recovery After All Instance Managers Deleted
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0 (engine) and node 1.
    ...    2. Node 1 preempts the Write Exclusive reservation of node 0, so
    ...       node 0 is fenced from writing.
    ...    3. Delete the v2 instance managers on all nodes at once, so the
    ...       engine and all replicas fail while the hosts keep their NVMe
    ...       connections.
    ...    4. Verify the volume is auto-salvaged and serves I/O again on
    ...       both nodes, the reservation still fences node 0, and the data
    ...       is intact.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Volume 0 engine should be on node 0
    And Run nvme resv-register for volume 0 on node 0    --nrkey=0x1 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 0    --crkey=0x1 --racqa=0 --rtype=1
    And Run nvme resv-register for volume 0 on node 1    --nrkey=0x2 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 1    --crkey=0x2 --prkey=0x1 --racqa=1 --rtype=1
    And Wait for volume 0 reservation holder key to be 0x2
    And Write 100 MB data to volume 0 at offset 0    node_id=1
    And Write to volume 0 on node 0 should be fenced

    When Delete v2 instance manager on node 0
    And Delete v2 instance manager on node 1
    And Delete v2 instance manager on node 2
    # The volume is faulted only for a few seconds before auto-salvage, too
    # short to poll reliably. Wait for the instance managers to be recreated
    # instead, by which time the failure has been detected.
    And Wait for v2 instance manager pods restarted
    Then Wait for volume 0 healthy
    And Wait for volume 0 block device ready on node 0
    And Wait for volume 0 block device ready on node 1
    And Wait for volume 0 reservation holder key to be 0x2
    And Write to volume 0 on node 0 should be fenced
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=0
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0

Test Shared Block Volume Recovery After All Worker Nodes Restart
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14274
    ...    1. Attach a shared block volume to node 0 (engine) and node 1.
    ...    2. Node 1 preempts the Write Exclusive reservation of node 0, so
    ...       node 0 is fenced from writing.
    ...    3. Restart all worker nodes, so the engine, the replicas and the
    ...       host NVMe connections are all gone.
    ...    4. Verify the volume serves I/O again on both nodes, the
    ...       reservation persisted through power loss still fences node 0,
    ...       and the data is intact.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Shared block volume is only supported by the v2 data engine
    END

    Given Create shared block volume 0
    And Attach shared block volume 0 to node 0
    And Attach shared block volume 0 to node 1
    And Wait for volume 0 healthy
    And Run nvme resv-register for volume 0 on node 0    --nrkey=0x1 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 0    --crkey=0x1 --racqa=0 --rtype=1
    And Run nvme resv-register for volume 0 on node 1    --nrkey=0x2 --rrega=0 --cptpl=3
    And Run nvme resv-acquire for volume 0 on node 1    --crkey=0x2 --prkey=0x1 --racqa=1 --rtype=1
    And Wait for volume 0 reservation holder key to be 0x2
    And Write 100 MB data to volume 0 at offset 0    node_id=1
    And Write to volume 0 on node 0 should be fenced

    When Restart all worker nodes
    And Wait for longhorn ready
    # The volume status can still be the one before the restart, so wait for
    # the block devices, which are gone after the restart, to serve I/O again.
    Then Wait for volume 0 block device ready on node 0
    And Wait for volume 0 block device ready on node 1
    And Wait for volume 0 healthy
    And Wait for volume 0 reservation holder key to be 0x2
    And Write to volume 0 on node 0 should be fenced
    And Check 100 MB data of volume 0 at offset 0 is intact    node_id=0
    And Write 100 MB data to volume 0 at offset 200    node_id=1
    And Check 100 MB data of volume 0 at offset 200 is intact    node_id=0
