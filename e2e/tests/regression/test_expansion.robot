*** Settings ***
Documentation    Volume Expansion Test Cases

Test Tags    regression    expansion

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/node.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/sharemanager.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/host.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/replica.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Keywords ***
Restore replica directories and cleanup test resources
    Restore replica directories
    Cleanup test resources

*** Test Cases ***
Test Volume Expansion When Node Disk Is Full
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12134
    ...    1. Prepare a new 10Gi Disk without any used data
    ...    2. Create a Volume with 1Gi
    ...    3. Expand the volume to 3Gi
    ...    4. IO to 3Gi, sudo dd if=/dev/zero of=/dev/sda bs=1G count=3
    ...    5. Expanding the volume to 8Gi will fail:
    ...       unable to expand volume: error while CheckReplicasSizeExpansion for volume: disk does not have enough actual space for expansion:
    ...       Physical free space would drop below minimal: left < minimal
    ${DISK0}=    Generate random disk name

    IF    "${DATA_ENGINE}" == "v1"
        Given Create 10 Gi filesystem type disk ${DISK0} on node 0
        And Disable node 0 default disk
    ELSE IF    "${DATA_ENGINE}" == "v2"
        And Create 10 Gi block type disk ${DISK0} on node 0
        And Disable disk block-disk scheduling on node 0
    END

    And Create volume 0 with    size=1Gi    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    When Expand volume 0 to 3Gi
    Then Wait for volume 0 size to be 3Gi

    When Write 3 GB data to volume 0
    And Sleep    30s    # Wait for node disk status to be updated
    Then Expand volume 0 to 8Gi should fail
    ...    error_pattern=*does not have sufficient physical space for expansion*
    And Wait for volume 0 size to be 3Gi
    And Delete volume 0

Test Volume Expansion During Volume Cloning
    [Tags]    coretest
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/11484
    ...    1. Create a source volume. Write some data to the volume
    ...    2. Create a target volume from the source volume
    ...    3. While data cloning is still in progress, expand the size of target volume.
    ...       Longhorn should block the expansion request. User can only expand the target volume after cloning finish
    ...    4. Data in the target volume is intact after the expansion
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim source-pvc    sc_name=longhorn-test    storage_size=2GiB
    And Wait for volume of persistentvolumeclaim source-pvc to be created
    And Wait for volume of persistentvolumeclaim source-pvc detached
    And Create pod source-pod using persistentvolumeclaim source-pvc
    And Wait for pod source-pod running
    And Wait for volume of persistentvolumeclaim source-pvc healthy
    And Write 1024 MB data to file data.txt in pod source-pod
    And Record file data.txt checksum in pod source-pod as checksum source-pvc

    FOR   ${i}    IN RANGE    5
        When Create persistentvolumeclaim cloned-pvc-${i} from persistentvolumeclaim source-pvc    sc_name=longhorn-test    storage_size=2GiB
        And Wait for volume of persistentvolumeclaim cloned-pvc-${i} to be created
        And Wait for volume of persistentvolumeclaim cloned-pvc-${i} degraded
        Then Expand persistentvolumeclaim cloned-pvc-${i} size to 3Gi
        And Wait for volume of persistentvolumeclaim cloned-pvc-${i} detached
        And Create pod cloned-pod-${i} using persistentvolumeclaim cloned-pvc-${i}
        And Wait for pod cloned-pod-${i} running
        And Wait for volume of persistentvolumeclaim cloned-pvc-${i} healthy
        And Check pod cloned-pod-${i} file data.txt checksum matches checksum source-pvc
    END

Test Volume Expansion Without Schedulable Nodes
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/11484
    ...    1. Disable scheduling for all nodes
    ...    2. Create a volume of 1 GiB. Notice that it will be unschedulale because all nodes are disabled
    ...    3. Try expand the volume. Note your have to use kubectl edit to change volume size
    ...    4. Verify that Longhorn block the expansion request
    Given Disable node 0 scheduling
    And Disable node 1 scheduling
    And Disable node 2 scheduling
    And Create volume vol with    size=2Gi    dataEngine=${DATA_ENGINE}

    When Run Keyword And Expect Error
    ...    *The request is invalid*
    ...    Run command
    ...    kubectl patch volume -n longhorn-system vol --type='merge' -p '{"spec": {"size": "3221225472"}}'
    Then Wait for volume vol size to be 2Gi

Test Volume Expansion
    [Tags]    coretest
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/11484
    ...    1. Create a volume
    ...    2. Make sure all replicas are schedule
    ...    3. Expand the volume -> verify that it is ok
    ...    4. Attach the volume
    ...    5. Try to expand the volume again-> verify that it is ok
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    sc_name=longhorn-test    storage_size=2GiB
    And Wait for volume of persistentvolumeclaim 0 to be created
    And Wait for volume of persistentvolumeclaim 0 detached
    # offline expansion
    When Expand persistentvolumeclaim 0 size to 3Gi
    Then Wait for volume of persistentvolumeclaim 0 size to be 3Gi
    And Create pod 0 using persistentvolumeclaim 0
    And Wait for pod 0 running
    And Wait for volume of persistentvolumeclaim 0 healthy
    And Write 1024 MB data to file data.txt in pod 0

    # online expansion
    When Expand persistentvolumeclaim 0 size to 4Gi
    Then Wait for volume of persistentvolumeclaim 0 size to be 4Gi
    And Check pod 0 data in file data.txt is intact

Test Volume Expansion Without Fully Scheduled Replicas
    [Tags]    coretest
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12606
    ...    1. Disable a node scheduling
    ...    2. Create a PVC
    ...    3. Create a pod to use this PVC, and write some data
    ...    4. Wait for the volume of the PVC degraded
    ...    5. Wait for the volume of the PVC condition Scheduled to be false
    ...    6. Expand the PVC to a larger size
    ...    7. Wait for the volume of the PVC size to be the larger size
    ...    8. Check the data is intact
    Given Disable node 2 scheduling
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    sc_name=longhorn-test    storage_size=2GiB
    And Wait for volume of persistentvolumeclaim 0 to be created
    And Create pod 0 using persistentvolumeclaim 0
    And Wait for pod 0 running
    And Write 512 MB data to file data.txt in pod 0
    And Wait for volume of persistentvolumeclaim 0 degraded
    And Wait for volume of persistentvolumeclaim 0 condition Scheduled to be false

    When Expand persistentvolumeclaim 0 size to 3Gi
    Then Wait for volume of persistentvolumeclaim 0 size to be 3Gi
    And Check pod 0 data in file data.txt is intact

Test RWX Volume Automatic Online Expansion
    [Tags]    rwx    expansion    sharemanager
    [Documentation]    Test automatic online filesystem resize for RWX volumes
    ...                Ref: https://github.com/longhorn/longhorn/issues/8119
    ...                Related issues:
    ...                - https://github.com/longhorn/longhorn/issues/8118
    ...                - https://github.com/longhorn/longhorn/issues/9736
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test    storage_size=50MiB
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Write 10 MB data to file data.txt in deployment 0
    Then Check deployment 0 data in file data.txt is intact

    When Expand deployment 0 volume to 100MiB
    Then Wait for deployment 0 volume size expanded
    And Check deployment 0 pods did not restart
    And Check no sharemanager pod of deployment 0 recreation
    And Assert disk size in sharemanager pod for deployment 0 is 100MiB
    # Wait for filesystem to be expanded in the workload pod before writing new data
    And Assert filesystem size in deployment 0 is 100MiB
    # Write data that covers the newly expanded blocks to verify filesystem expansion
    And Write 60 MB data to file data2.txt in deployment 0
    Then Check deployment 0 data in file data.txt is intact
    And Check deployment 0 data in file data2.txt is intact

Test Volume Offline Expansion With Unscheduled Replica
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13355
    ...    Test offline expansion of direct volume (non-dynamic provisioning) with unscheduled replica
    ...    1. Disable node 0 scheduling
    ...    2. Create a 1Gi direct volume, support v1 and v2 data engine, do not attach it
    ...    3. Expand the detached volume to 2Gi
    ...    4. Wait for the volume expansion to complete
    ...    5. Attach the volume
    ...    6. Write 1.5 Gi data and check data
    Given Disable node 0 scheduling
    And Create volume 0 with    size=1Gi    dataEngine=${DATA_ENGINE}

    When Expand volume 0 to 2Gi
    Then Wait for volume 0 size to be 2Gi
    And Wait for volume 0 detached

    When Attach volume 0
    And Wait for volume 0 degraded
    And Write 1536 Mi data to volume 0
    Then Check volume 0 data is intact

Test Dynamic Provisioned Volume Offline Expansion With Unscheduled Replica
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13355
    ...    Test offline expansion of dynamically provisioned volume with unscheduled replica
    ...    1. Disable node 0 scheduling
    ...    2. Create a 1Gi PVC, support v1 and v2 data engine
    ...    3. Wait for volume to be created and detached
    ...    4. Expand the PVC to 2Gi while volume is detached
    ...    5. Wait for the volume expansion to complete
    ...    6. Attach the volume by creating a pod
    ...    7. Write 1.5 Gi data and check data
    Given Disable node 0 scheduling
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    sc_name=longhorn-test    storage_size=1GiB
    And Wait for volume of persistentvolumeclaim 0 to be created
    And Wait for volume of persistentvolumeclaim 0 detached

    When Expand persistentvolumeclaim 0 size to 2Gi
    Then Wait for volume of persistentvolumeclaim 0 size to be 2Gi
    And Wait for volume of persistentvolumeclaim 0 detached

    When Create pod 0 using persistentvolumeclaim 0
    And Wait for pod 0 running
    And Wait for volume of persistentvolumeclaim 0 degraded
    And Write 1536 MB data to file data.txt in pod 0
    Then Check pod 0 data in file data.txt is intact

Test V2 Volume Expansion Race With Attach
    [Tags]    v2
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14521
    ...
    ...    Test V2 volume expansion when expand request races with attach.
    ...
    ...    - 1. Create a StorageClass with dataEngine=v2.
    ...    - 2. Create a 1Gi PVC and wait for volume to be created and detached.
    ...    - 3. Concurrently trigger Attach (create workload pod) and Expand (expand PVC to 2Gi).
    ...    - 4. Wait for pod to be running and volume size to reach 2Gi.
    ...    - 5. Verify the filesystem inside pod expands to 2Gi.
    ...    - 6. Write 1.5 GiB data (exceeding original 1GiB capacity) to verify backend expansion.
    ...    - 7. Verify data integrity.
    ...    - 8. Repeat across multiple iterations to stress test the race window.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Create storageclass longhorn-test with
    ...    dataEngine=v2
    ...    numberOfReplicas=1

    FOR    ${INDEX}    IN RANGE    10
        And Create persistentvolumeclaim 0    sc_name=longhorn-test    storage_size=1GiB
        And Wait for volume of persistentvolumeclaim 0 to be created
        And Wait for volume of persistentvolumeclaim 0 detached

        When Create pod 0 using persistentvolumeclaim 0
        And Expand persistentvolumeclaim 0 size to 2Gi

        Then Wait for pod 0 running
        And Wait for volume of persistentvolumeclaim 0 size to be 2Gi
        And Assert filesystem size in pod 0 is 2Gi
        And Write 1536 MB data to file data.txt in pod 0
        Then Check pod 0 data in file data.txt is intact

        And Delete pod 0
        And Wait for pod 0 deleted
        And Delete persistentvolumeclaim 0 and wait for its volume to be deleted
    END

Test Volume Expansion When Some Replicas Fail To Expand
    [Tags]    negative
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/11702
    ...    Some replicas fail during expansion, and the expansion still completes
    ...    using the remaining replicas.
    ...    1. Set replica-replenishment-wait-interval to 60 seconds and disable
    ...       fast-replica-rebuild-enabled for v2.
    ...    2. Create a 1Gi volume with 3 replicas and attach it to node 0.
    ...       The volume is used directly, without a filesystem, so no background
    ...       filesystem writes can fail the replicas before the expansion starts.
    ...    3. Write 256 MB data at offset 0 and record its checksum.
    ...    4. Inject a failure into the replica on node 0.
    ...       v1: make the replica directory immutable.
    ...       v2: set the replica head lvol to read-only.
    ...    5. Expand the volume to 2Gi.
    ...    6. A FailedExpansion event is recorded, and the expansion completes: the engine currentSize
    ...       is 2Gi, expansionRequired is false and the volume size is 2Gi.
    ...       The degraded state is not asserted because the rebuild may already be done.
    ...    7. The data is intact, and 256 MB data written at offset 1024 MB (beyond the original 1Gi)
    ...       is intact too.
    ...    8. Restore the replica directory (v1 only), then the volume becomes healthy again.
    ...       The injected v2 read-only lvol cannot be reverted.
    [Teardown]    Restore replica directories and cleanup test resources
    Given Setting replica-replenishment-wait-interval is set to 60
    And Setting fast-replica-rebuild-enabled is set to {"v1":"true","v2":"false"}
    And Create volume 0 with    size=1Gi    dataEngine=${DATA_ENGINE}    numberOfReplicas=3
    And Attach volume 0 to node 0
    And Wait for volume 0 attached
    And Wait for volume 0 healthy
    And Write 256 MB data to volume 0 at offset 0

    When Inject failures into volume 0 replicas on nodes    0
    And Expand volume 0 to 2Gi

    Then Wait for volume 0 to have at least 1 FailedExpansion events
    And Wait for volume 0 engine current size to be 2147483648
    And Wait for volume 0 expansionRequired to be false
    And Wait for volume 0 size to be 2Gi
    And Check 256 MB data of volume 0 at offset 0 is intact
    And Write 256 MB data to volume 0 at offset 1024
    And Check 256 MB data of volume 0 at offset 1024 is intact

    When Restore replica directories
    Then Wait for volume 0 healthy
    And Check 256 MB data of volume 0 at offset 0 is intact

Test Volume Expansion When All Replicas Fail To Expand
    [Tags]    negative
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/11702
    ...    All replicas fail during expansion.
    ...    1. Create a 1Gi volume with 3 replicas and attach it to node 0.
    ...       The volume is used directly, without a filesystem, so no background
    ...       filesystem writes can fail the replicas before the expansion starts.
    ...    2. Write 256 MB data at offset 0 and record its checksum.
    ...    3. Inject a failure into the replicas on all 3 nodes.
    ...       v1: make the replica directories immutable.
    ...       v2: set the replica head lvols to read-only.
    ...    4. Expand the volume to 2Gi. A FailedExpansion event is recorded and the expansion does not complete.
    ...    5. v1: at least 2 FailedExpansion events are recorded (automatic retry), Volume.spec.size is 2Gi,
    ...       the engine currentSize stays 1Gi and expansionRequired stays true.
    ...       After the replica directories are restored, the expansion completes and the data is intact.
    ...    6. v2: an EngineFrontend FailedExpansion event is recorded and the volume becomes faulted.
    ...       The injected read-only lvols cannot be reverted, so the volume is only cleaned up.
    [Teardown]    Restore replica directories and cleanup test resources
    Given Create volume 0 with    size=1Gi    dataEngine=${DATA_ENGINE}    numberOfReplicas=3
    And Attach volume 0 to node 0
    And Wait for volume 0 attached
    And Wait for volume 0 healthy
    And Write 256 MB data to volume 0 at offset 0

    # Inject failures concurrently on v2 to minimize the race window before expansion and reduce test flakiness.
    When Inject failures into volume 0 replicas on nodes    0    1    2
    And Expand volume 0 to 2Gi

    IF    '${DATA_ENGINE}' == 'v1'
        Then Wait for volume 0 to have at least 2 FailedExpansion events    kind=Engine
        And Wait for volume 0 spec size to be 2147483648
        And Wait for volume 0 engine current size to be 1073741824
        And Wait for volume 0 expansionRequired to be true

        When Restore replica directories
        Then Wait for volume 0 engine current size to be 2147483648
        And Wait for volume 0 expansionRequired to be false
        And Wait for volume 0 healthy
        And Wait for volume 0 size to be 2Gi
        And Check 256 MB data of volume 0 at offset 0 is intact
    ELSE
        Then Wait for volume 0 to have at least 1 FailedExpansion events    kind=EngineFrontend
        And Wait for volume 0 faulted
    END
