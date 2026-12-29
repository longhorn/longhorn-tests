*** Settings ***
Documentation    Replica Test Cases

Test Tags    regression    replica

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/node.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/snapshot.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/host.resource
Resource    ../keywords/replica.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Keywords ***
Recover crashed replica and cleanup test resources
    [Documentation]    Undo "Permanently crash volume replica on node" so
    ...    that Longhorn can delete the replica data, then clean up. A node
    ...    still deleted is added back first so that it is reachable over SSH.
    Add deleted node back
    ${replica_dir} =    Get Variable Value    \${crashed_replica_dir}
    IF    $replica_dir is not None
        Run Keyword And Ignore Error    ssh_exec_on_node    ${crashed_replica_node}
        ...    sudo chattr -R -i /var/lib/longhorn/replicas/${replica_dir}
    END
    Cleanup test resources

*** Test Cases ***
Test V1 Fast Replica Rebuild After Snapshot Purge
    [Tags]    snapshot-purge    v1
    [Documentation]    Test V1 fast replica rebuilding preserves data after snapshot purge.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14096
    ...
    ...    1. Enable V1 fast replica rebuilding and immediate snapshot checksum calculation with fast-check.
    ...    2. Set the replica replenishment wait interval to 600 seconds.
    ...    3. Create a 1 GiB block volume with replicas A/B/C on nodes 0/1/2 and a deployment on node 2.
    ...    4. Write 8 MiB at offset 16 MiB and record its MD5, then create snapshot S1.
    ...    5. Write 8 MiB at offset 32 MiB and record its MD5, then create snapshot S2 and wait for its checksum.
    ...    6. Disable scheduling on nodes 0/1 and mark replicas A/B failed, leaving only C in RW mode.
    ...    7. Delete and purge S1, then verify S1 is removed and S2 remains.
    ...    8. Enable scheduling on node 1 to rebuild B from C and verify the original replica names are reused.
    ...    9. Disable scheduling on node 2 and fail C, then enable node 0 to rebuild A from B and verify replica names.
    ...    10. Disable scheduling on node 1 and fail B, then verify both recorded MD5 checksums using A alone.
    ...    11. Enable scheduling on all nodes and wait for the volume to become healthy.
    ...    12. Verify the volume never detached from node 2 during the test.
    IF    '${DATA_ENGINE}' != 'v1'
        Skip    This regression requires the V1 data engine
    END

    When Setting fast-replica-rebuild-enabled is set to {"v1":"true","v2":"true"}
    And Setting snapshot-data-integrity is set to {"v1":"fast-check","v2":"fast-check"}
    And Setting snapshot-data-integrity-immediate-check-after-snapshot-creation is set to {"v1":"true","v2":"false"}
    And Setting replica-replenishment-wait-interval is set to 600

    When Create volume 0 with    size=1Gi    numberOfReplicas=3    dataEngine=v1
    And Update volume 0 replicaSoftAntiAffinity to disabled
    And Create persistentvolume for volume 0    volumeMode=Block
    And Create persistentvolumeclaim for volume 0    volumeMode=Block
    And Create deployment 0 using volume 0    num_replicaset=1
    ...    block_volume=${True}
    ...    node_selector={"kubernetes.io/hostname":"${NODE_2}"}
    Then Wait for volume 0 healthy
    And Volume 0 should be attached to node 2
    ${replica_a} =    Get volume 0 replica name on node 0
    ${replica_b} =    Get volume 0 replica name on node 1
    ${replica_c} =    Get volume 0 replica name on node 2
    And Mark volume monitoring start time for deployment 0
    And Write 8 MB data to deployment 0 at offset 16
    And Create snapshot S1 of volume 0
    And Write 8 MB data to deployment 0 at offset 32
    And Create snapshot S2 of volume 0
    And Wait for volume 0 snapshot S2 checksum to be calculated

    When Disable node 0 scheduling
    And Disable node 1 scheduling
    And Mark replica ${replica_a} failed
    And Mark replica ${replica_b} failed
    Then Volume 0 should have exactly RW replicas    ${replica_c}

    When Delete snapshot S1 of volume 0
    And Purge volume 0 snapshot
    Then Wait for snapshot purge for volume 0 completed
    And Wait for snapshot S1 to not be in volume 0 snapshot list
    And Validate snapshot S2 is in volume 0 snapshot list

    When Enable node 1 scheduling
    Then Wait until volume 0 replica rebuilding completed on node 1
    And Check volume 0 replica names are as recorded    ${replica_a}    ${replica_b}    ${replica_c}

    When Disable node 2 scheduling
    And Mark replica ${replica_c} failed
    Then Volume 0 should have exactly RW replicas    ${replica_b}
    When Enable node 0 scheduling
    Then Wait until volume 0 replica rebuilding completed on node 0
    And Check volume 0 replica names are as recorded    ${replica_a}    ${replica_b}    ${replica_c}

    When Disable node 1 scheduling
    And Mark replica ${replica_b} failed
    Then Volume 0 should have exactly RW replicas    ${replica_a}
    And Check 8 MB data of deployment 0 at offset 16 is intact
    And Check 8 MB data of deployment 0 at offset 32 is intact

    When Enable node 0 scheduling
    And Enable node 1 scheduling
    And Enable node 2 scheduling
    Then Wait for volume 0 healthy
    And Volume of deployment 0 should never have detached during test

Test Replica Rebuilding Per Volume Limit
    [Tags]    coretest
    [Documentation]    Test the volume always only have one replica scheduled for rebuild
    ...
    ...    1. Set soft anti-affinity to `true`.
    ...    2. Create a volume with 1 replica.
    ...    3. Attach the volume and write a few hundreds MB data to it.
    ...    4. Scale the volume replica to 5.
    ...    5. Monitor the volume replica list to make sure there should be only 1 replica in WO state.
    ...    6. Wait for the volume to complete rebuilding. Then remove 4 of the 5 replicas.
    ...    7. Monitoring the volume replica list again.
    ...    8. Once the rebuild was completed again, verify the data checksum.
    Given Setting replica-soft-anti-affinity is set to true
    And Create volume 0 with    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0

    When Update volume 0 replica count to 5
    Then Only one replica rebuilding will start at a time for volume 0
    And Monitor only one replica rebuilding will start at a time for volume 0
    And Wait until volume 0 replicas rebuilding completed

    When Delete 4 replicas of volume 0
    Then Only one replica rebuilding will start at a time for volume 0
    And Monitor only one replica rebuilding will start at a time for volume 0
    And Wait until volume 0 replicas rebuilding completed
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Test Offline Replica Rebuilding
    [Tags]    coretest    offline-rebuilding
    [Documentation]    Test offline replica rebuilding for a volume.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/8443
    Given Create volume 0 with    size=5Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 3 GB data to volume 0
    And Detach volume 0
    And Wait for volume 0 detached

    When Delete volume 0 replica on node 0
    Then Enable volume 0 offline replica rebuilding
    And Wait until volume 0 replica rebuilding started on node 0
    And Wait for volume 0 detached
    And Volume 0 should have 3 replicas when detached
    And Ignore volume 0 offline replica rebuilding

    When Delete volume 0 replica on node 0
    Then Setting offline-replica-rebuilding is set to true
    And Wait until volume 0 replica rebuilding started on node 0
    And Wait for volume 0 detached
    And Volume 0 should have 3 replicas when detached
    And Setting offline-replica-rebuilding is set to false

Test Preempt Offline Replica Rebuilding By A Workload
    [Tags]    coretest    offline-rebuilding
    [Documentation]    Test preempt offline replica rebuilding by a workload.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/8443
    Given Create volume 0 with    size=6Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Detach volume 0
    And Wait for volume 0 detached
    And Create deployment 0 with volume 0
    And Wait for volume 0 healthy
    And Write 5120 MB data to file data.txt in deployment 0
    And Scale down deployment 0 to detach volume
    And Wait for volume 0 detached

    # enable offline replica rebuilding.
    When Delete volume 0 replica on node 0
    And Enable volume 0 offline replica rebuilding
    # wait for offline rebuilding to start.
    Then Wait until volume 0 replica rebuilding started on node 0
    And Volume 0 should have 3 replicas

    # scale up the workload and it will preempt the offline rebuilding.
    When Scale up deployment 0 to attach volume
    # the volume might be detched or not so we only wait for volume becomes healthy.
    # we should try to check if offline rebuilding will be canceled and online rebuilding takes over.
    # then the volume becomes healthy without offline rebuilding.
    And Wait for volume 0 healthy
    # write some data with workload pod to check if the workload works.
    And Write 64 MB data to file data.txt in deployment 0
    Then Check deployment 0 data in file data.txt is intact

Test Evict Replicas Repeatedly
    [Documentation]    https://github.com/longhorn/longhorn/issues/9780
    ...    1. Create a pod that uses a v2 Longhorn volume.
    ...    2. Evict one of the replica nodes.
    ...    3. Repeat step 2.
    Given Create volume 0 attached to node 2 with 2 replicas excluding node 2    dataEngine=${DATA_ENGINE}
    And Wait for volume 0 healthy
    And Write data to volume 0

    FOR   ${i}    IN RANGE    10
        When Evict node ${{ ${i} % 2 }}
        # an extra replica will be created on the other node first
        Then Volume 0 should have 3 replicas
        # then the original replica will be evicted
        And Volume 0 should have 2 replicas
        And Wait for volume 0 healthy
        And Unevict evicted nodes
    END

    And Check volume 0 data is intact
    And Run command and not expect output
    ...    kubectl logs -n longhorn-system -l longhorn.io/component=instance-manager,longhorn.io/node=${NODE_0},longhorn.io/data-engine=${DATA_ENGINE}
    ...    write: broken pipe

Test Delete Instance Manager Of Single Replica Volume
    [Tags]    single-replica
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/11525
    ...    Create a v2 volume with 1 replica on node-a
    ...    Attach it to node-b
    ...    Crash all v2 IM pods by delete them (crashing the IM pod which has the only replica of the volume)
    ...    Volume should recover
    Given Create single replica volume 0 with replica on node 1    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    When Delete ${DATA_ENGINE} instance manager on node 1
    And Wait for volume 0 unknown
    And Wait for volume 0 healthy
    Then Check volume 0 data is intact

    When Delete ${DATA_ENGINE} instance manager on node 0
    And Wait for volume 0 unknown
    And Wait for volume 0 healthy
    Then Check volume 0 data is intact

Test Node Drain After Node Deletion
    [Documentation]    Test that draining a node succeeds after another node is deleted, and the
    ...    volume remains accessible (degraded) with data intact.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/10833
    ...
    ...    1. Set node-drain-policy to block-for-eviction-if-contains-last-replica
    ...    2. Create a volume with 3 replicas
    ...    3. Create PV/PVC for the volume, and create a pod on node 0 to use it
    ...    4. Write some data to the pod
    ...    5. Delete the pod to detach the volume
    ...    6. Delete node 1
    ...    7. Wait for node 1 to be not ready
    ...    8. Drain node 2
    ...    9. Recreate a pod on node 0 to use the volume
    ...    10. Wait for the pod running
    ...    11. Wait for the volume degraded
    ...    12. Check data integrity
    Given Setting node-drain-policy is set to block-for-eviction-if-contains-last-replica
    And Create volume 0 with    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Wait for volume 0 detached
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0 on node 0
    And Wait for pod 0 running
    And Write 100 MB data to file data.txt in pod 0

    When Delete pod 0
    And Wait for volume 0 detached
    And Delete node 1
    And Wait for Longhorn node 1 down
    And Force drain node 2

    Then Create pod 0 using volume 0 on node 0
    And Wait for pod 0 running
    And Wait for volume 0 degraded
    And Check pod 0 data in file data.txt is intact

Test Offline Replica Rebuilding Volume Status Condition
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/11246
    Given Setting offline-replica-rebuilding is set to true
    And Create volume vol with    dataEngine=${DATA_ENGINE}
    And Attach volume vol
    And Wait for volume vol healthy
    And Write 2 GB data to volume vol
    And Run command and not expect output
    ...    kubectl get volumes vol -n longhorn-system -oyaml
    ...    OfflineRebuildingInProgress
    And Detach volume vol
    And Wait for volume vol detached

    When Delete volume vol replica on replica node
    Then Run command and wait for output
    ...    kubectl get volumes vol -n longhorn-system -oyaml
    ...    OfflineRebuildingInProgress
    And Wait until volume vol replica rebuilding completed on replica node
    And Wait for volume vol detached
    And Run command and not expect output
    ...    kubectl get volumes vol -n longhorn-system -oyaml
    ...    OfflineRebuildingInProgress

Test Replica Rebuild Performance With Concurrent Sync Limit
    [Tags]    performance
    [Documentation]    Test to verify that increasing concurrent sync limit improves rebuild speed.
    ...
    ...                - Issue: https://github.com/longhorn/longhorn/issues/11331
    ...
    ...                - 1. Create a 5Gi volume with 3 replicas and attach it to a node.
    ...                - 2. Prefill volume with 2G sequential data and take snapshot 0.
    ...                - 3. Write 2G scattered data (4k blocks, 20% ratio) and take snapshot 1.
    ...                - 4. Write 2G scattered data (4k blocks, 20% ratio) again and take snapshot 2.
    ...                - 5. Delete one replica and measure the 1st baseline rebuild time.
    ...                - 6. Set replica-rebuild-concurrent-sync-limit to 5.
    ...                - 7. Delete another replica and measure the 2nd rebuild time.
    ...                - 8. Verify the 2nd rebuild time is less than the 1st baseline time.
    IF    '${DATA_ENGINE}' == 'v2'
        Skip    v2 volumes doesn't support ReplicaRebuildConcurrentSyncLimit, v1 volumes doesn't support ReplicaRebuildingBandwidthLimit
    END

    Given Create volume 0 with    size=5Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy

    # Prefill volume with sequential data
    When Prefill volume 0 with fio    size=2G
    And Create snapshot 0 of volume 0
    # Write scattered tiny chunks and take snapshots
    And Write scattered data to volume 0 with fio    size=2G    bs=4k    ratio=0.2
    And Create snapshot 1 of volume 0
    And Write scattered data to volume 0 with fio    size=2G    bs=4k    ratio=0.2
    And Create snapshot 2 of volume 0

    # Measure 1st baseline rebuild time
    And Delete volume 0 replica on node 0
    And Wait until volume 0 replica rebuilding started on node 0
    ${rebuild_time}=    Wait until volume 0 replica rebuilding completed on node 0
    And Wait for volume 0 healthy

    # Set concurrent sync limit and measure 2nd rebuild time
    When Setting replica-rebuild-concurrent-sync-limit is set to 5
    And Delete volume 0 replica on node 1
    And Wait until volume 0 replica rebuilding started on node 1
    ${2nd_rebuild_time}=    Wait until volume 0 replica rebuilding completed on node 1
    And Wait for volume 0 healthy

    # Verify improvement
    Then Should Be True    ${2nd_rebuild_time} < ${rebuild_time}
    ...    msg=The 2nd replica rebuilding time (${2nd_rebuild_time}s) should be faster than 1st (${rebuild_time}s)

Test Volume Level Replica Rebuild Concurrent Sync Limit
    [Tags]    performance
    [Documentation]    Test to verify volume-level rebuildConcurrentSyncLimit setting effect.
    ...
    ...                - Issue: https://github.com/longhorn/longhorn/issues/11331
    ...
    ...                - 1. Create a 5Gi volume with rebuildConcurrentSyncLimit=5 and 3 replicas.
    ...                - 2. Prefill volume with 2G sequential data and take snapshot 0.
    ...                - 3. Write 2G scattered data (4k blocks, 20% ratio) and take snapshot 1.
    ...                - 4. Write 2G scattered data (4k blocks, 20% ratio) again and take snapshot 2.
    ...                - 5. Delete one replica and measure the 1st optimized rebuild time (with limit=5).
    ...                - 6. Update volume rebuildConcurrentSyncLimit to 0 (use global default).
    ...                - 7. Delete another replica and measure the 2nd baseline rebuild time (with default limit).
    ...                - 8. Verify the 1st optimized rebuild time is less than the 2nd baseline time.
    IF    '${DATA_ENGINE}' == 'v2'
        Skip    v2 volumes doesn't support ReplicaRebuildConcurrentSyncLimit, v1 volumes doesn't support ReplicaRebuildingBandwidthLimit
    END

    Given Create volume 0 with    size=5Gi    numberOfReplicas=3    rebuildConcurrentSyncLimit=5    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    # Prefill volume with sequential data
    When Prefill volume 0 with fio    size=2G
    And Create snapshot 0 of volume 0
    # Write scattered tiny chunks and take snapshots
    And Write scattered data to volume 0 with fio    size=2G    bs=4k    ratio=0.2
    And Create snapshot 1 of volume 0
    And Write scattered data to volume 0 with fio    size=2G    bs=4k    ratio=0.2
    And Create snapshot 2 of volume 0
    # Measure 1st optimized rebuild time with volume-level limit=5
    And Delete volume 0 replica on node 0
    And Wait until volume 0 replica rebuilding started on node 0
    ${rebuild_time}=    Wait until volume 0 replica rebuilding completed on node 0
    And Wait for volume 0 healthy

    # Update volume to use global default (0) and measure baseline rebuild time
    When Update volume 0 rebuild concurrent sync limit to 0
    And Delete volume 0 replica on node 1
    And Wait until volume 0 replica rebuilding started on node 1
    ${2nd_rebuild_time}=    Wait until volume 0 replica rebuilding completed on node 1
    And Wait for volume 0 healthy

    # Verify improvement
    Then Should Be True    ${rebuild_time} < ${2nd_rebuild_time}
    ...    msg=The 1st replica rebuilding time (${rebuild_time}s) should be faster than 2nd (${2nd_rebuild_time}s)

Test Reusing Failed Replica After Node Back
    [Tags]    coretest
    [Documentation]
    ...    Verify that when a Kubernetes node is removed and then added back
    ...    to the cluster, Longhorn reuses the existing failed replica on that
    ...    node instead of creating a brand-new one.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/11657
    ...
    ...    Steps:
    ...    1. Create and attach a volume, then write data to the volume.
    ...    2. Record the replica name on a replica node, then directly remove
    ...       that Kubernetes node.
    ...    3. Wait for the related replica failure (volume becomes degraded).
    ...    4. Reboot the removed node to add it back to the cluster.
    ...    5. Wait for the volume to become healthy again.
    ...    6. Verify the failed replica on the returned node was reused
    ...       (same replica name, not a fresh replacement).
    ...    7. Verify the data of the volume is intact.
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    And Record volume 0 replica name on node 1

    When Delete node 1
    Then Wait for volume 0 degraded

    When Reboot node 1
    Then Wait for volume 0 healthy
    And Check volume 0 replica reused on node 1
    And Check volume 0 data is intact

Test Crashed Replica Not Reused After Node Back
    [Documentation]
    ...    Issue: https://github.com/longhorn/longhorn/issues/11657
    ...
    ...    Verify that Longhorn fails to reuse the permanently crashed
    ...    replica. Instead, after the replica-replenishment-wait-interval
    ...    elapses, Longhorn creates a new replica and rebuilds it, and
    ...    the volume recovers to healthy.
    ...
    ...    For v1 volumes, the replica is crashed by SSH-ing directly to the
    ...    node and making the replica's data directory immutable:
    ...        $ chattr -R +i /var/lib/longhorn/replicas/test-1-7099acd8
    ...    For v2 volumes, replicas are backed by SPDK lvols.
    ...    `go-spdk-helper lvol delete block-disk/e2e-test-volume-0-r-ccc27cb`
    ...    only temporarily crashes it: the lvol
    ...    is eventually recreated with the same replica name/alias but a
    ...    different uuid, so from Longhorn's perspective the replica looks like
    ...    it's being reused). This test case is therefore skipped for v2.
    ...
    ...    Steps:
    ...    1. Create and attach a volume, then write data to the volume.
    ...    2. Record the replica name on a replica node, then crash that
    ...       replica on the node so it can never be reused (chattr immutable
    ...       directory for v1),
    ...    3. Directly remove that Kubernetes node.
    ...    4. Wait for the related replica failure (volume becomes degraded).
    ...    5. Add the removed node back to the cluster.
    ...    6. Longhorn tries to reuse the failed replica, but fails since it
    ...       was crashed.
    ...    7. After the replica-replenishment-wait-interval, a new replica is
    ...       created and rebuilt. The volume recovers to healthy.
    ...    8. Verify the replica on the returned node was NOT reused (a new
    ...       replica was created instead of the original one).
    ...    9. Verify the data of the volume is intact.
    [Teardown]    Recover crashed replica and cleanup test resources
    IF    '${DATA_ENGINE}' == 'v2'
        Skip    permanently crashing a v2 replica is not currently supported
    END

    Given Setting replica-replenishment-wait-interval is set to 300
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    And Record volume 0 replica name on node 1
    And Permanently crash volume 0 replica on node 1

    When Delete node 1
    Then Wait for volume 0 degraded

    When Add deleted node back
    Then Wait for volume 0 healthy
    And Check volume 0 replica not reused on node 1
    And Check volume 0 data is intact

Test Large Volume Fast Replica Rebuilding Performance
    [Tags]    snapshot-purge
    [Documentation]
    ...    Issue: https://github.com/longhorn/longhorn/issues/4210
    ...           https://github.com/longhorn/longhorn/issues/10711
    ...    1. Create a 50 Gi volume. write around 30 Gi data into it.
    ...    2. Fail one of the replica (node down or network partition) and wait for the replica becomes failed.
    ...    3. Power on node (or recover network)
    ...    4. Rebuilding (record rebuild time)
    ...    5. Enable `Snapshot Data Integrity` and `Immediate Snapshot Data Integrity Check After Creating a Snapshot`
    ...    6. Take a snapshot
    ...    7. Wait for N minutes. Or check if the snapshot checksum file is generated
    ...    8. Fail one of the replica (node down or network partition) and wait for the replica becomes failed.
    ...    9. Power on node (or recover network)
    ...    10. Rebuilding (expect faster than without the two settings enabled)
    Given Create volume 0 with    size=50Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write 30 GB data to volume 0
    When Power off node 1 for 4 mins

    Then Wait for longhorn ready
    And Wait until volume 0 replica rebuilding started on node 1
    ${rebuild_time}=    Wait until volume 0 replica rebuilding completed on node 1
    And Wait for volume 0 healthy

    When Setting snapshot-data-integrity is set to enabled
    And Setting snapshot-data-integrity-immediate-check-after-snapshot-creation is set to true
    And Create snapshot 0 of volume 0
    And Validate snapshot 0 is in volume 0 snapshot list
    # Longhorn creates a snapshot A (data size 30 GiB) without a checksum during the first rebuild.
    # After creating snapshot 0 for volume 0, the snapshot A must be purged.
    # Once purged, snapshot 0 for volume 0 will generate a new checksum.
    IF    "${DATA_ENGINE}" == "v1"
        And Purge volume 0 snapshot
    ELSE
        # v2 volume purge status is always null
        # so we can't monitor the purge status of a v2 volume to ensure the purge is completed
        And Purge volume 0 snapshot    wait=False
    END
    # Since this test involves writing 30 GB of data to the volume.
    # Based on observations on AWS, generating the snapshot checksum
    # in such cases can take up to approximately 18 minutes.
    # Make sure to set RETRY_COUNT to a sufficiently large value
    # to wait until the checksum is calculated
    And Wait for volume 0 snapshot 0 checksum to be calculated
    And Power off node 1 for 4 mins

    Then Wait for longhorn ready
    ${2nd_rebuild_time}=    Wait until volume 0 replica rebuilding completed on node 1
    And Wait for volume 0 healthy
    ${status}=    Evaluate    ${2nd_rebuild_time} <= ${rebuild_time}
    Run Keyword If    not ${status}
    ...    Fail    The 2nd replica rebuilding time ${2nd_rebuild_time}s > 1st ${rebuild_time}s

Test Large Volume Delta Replica Rebuilding Performance
    [Documentation]
    ...    Issue: https://github.com/longhorn/longhorn/issues/11113
    ...
    ...    1. Set replica-replenishment-wait-interval to a very large value to make the failed replica
    ...       to be reused later
    ...    2. Disable snapshot-data-integrity and snapshot-data-integrity-immediate-check-after-snapshot-creation
    ...       to prevent fast rebuilding since we are testing snapshot-based delta rebuilding here.
    ...       Ref: https://longhorn.io/docs/1.12.0/advanced-resources/rebuilding/#replica-rebuilding-workflow
    ...    3. Create a 50 Gi volume. Write around 30 Gi data into it.
    ...    4. Delete volume replica on node 1
    ...    5. Wait for replica rebuilding started on node 1. A full rebuilding will be triggered
    ...       since there is no snapshot or checksum.
    ...    6. Wait for replica rebuilding completed and record the rebuild time
    ...    7. Wait for volume healthy
    ...    8. Take a snapshot to ensure the snapshot file exists in the target replica's data directory
    ...    9. Power off node 1
    ...    10. Wait for the replica on node 1 to be failed
    ...    11. Power on node 1
    ...    12. Wait for replica rebuilding started on node 1. A delta rebuilding will be triggered
    ...        since there is a snapshot existing.
    ...    13. Wait for replica rebuilding completed and record the rebuild time
    ...    14. Compare the rebuild times. The delta rebuild time should be less than the full rebuild time.
    Skip    skip this test case due to the known issue: https://github.com/longhorn/longhorn/issues/11113
    IF    '${DATA_ENGINE}' == 'v2'
        Skip    v2 volumes don't support delta rebuilding, only support fast rebuilding
    END

    Given Setting replica-replenishment-wait-interval is set to 86400
    And Setting fast-replica-rebuild-enabled is set to false
    And Setting snapshot-data-integrity is set to disabled
    And Setting snapshot-data-integrity-immediate-check-after-snapshot-creation is set to false
    And Create volume 0 with    size=50Gi    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write 30 GB data to volume 0

    # First cycle: full rebuild
    When Delete volume 0 replica on node 1
    Then Wait until volume 0 replica rebuilding started on node 1
    ${full_rebuild_time} =    Wait until volume 0 replica rebuilding completed on node 1
    And Wait for volume 0 healthy

    # Create a snapshot so the replica has a checkpoint for delta rebuilding
    And Create snapshot 0 of volume 0
    And Validate snapshot 0 is in volume 0 snapshot list

    # Second cycle: delta rebuild (snapshot exists)
    When Power off node 1
    And Wait for volume 0 replica on node 1 failed
    And Record volume 0 replica name on node 1
    And Power on node 1
    Then Wait until volume 0 replica rebuilding started on node 1
    ${delta_rebuild_time} =    Wait until volume 0 replica rebuilding completed on node 1
    And Wait for volume 0 healthy
    And Check volume 0 replica reused on node 1
    And Check volume 0 data is intact
    ${status}=    Evaluate    ${delta_rebuild_time} <= ${full_rebuild_time}
    Run Keyword If    not ${status}
    ...    Fail    The delta rebuild time ${delta_rebuild_time}s > full rebuild time ${full_rebuild_time}s

Test Snapshot Not Deleted During Replica Rebuilding
    [Documentation]    Test that a snapshot created around the start of a
    ...    replica rebuild is not deleted by Longhorn.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14596
    ...
    ...    Longhorn used to delete a snapshot that was created just before a
    ...    replica rebuild started. The exact timing is hard to hit, so this
    ...    test creates one snapshot per second right after deleting a
    ...    replica.
    ...
    ...    1. Enable auto-cleanup-system-generated-snapshot.
    ...    2. Create a volume with 3 replicas, attach it and write data to it.
    ...    3. Delete one replica to trigger a rebuild.
    ...    4. Create one snapshot per second for 30 seconds. Keep the names of
    ...       the snapshots that became ready.
    ...    5. Wait for the rebuild to complete and the volume to be healthy.
    ...    6. Every kept snapshot should still have its CR, without a deletion
    ...       timestamp, and be in the volume snapshot list.
    ...    7. Repeat steps 3 to 6 for the replica on each node.
    ...    8. Check the volume data is intact.
    Given Setting auto-cleanup-system-generated-snapshot is set to true
    And Create volume 0 with    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0

    FOR    ${node_id}    IN RANGE    3
        When Delete volume 0 replica on node ${node_id}
        And Create snapshots of volume 0 every 1 seconds for 30 seconds
        And Wait until volume 0 replica rebuilding completed on node ${node_id}
        And Wait for volume 0 healthy

        Then Ready snapshots of volume 0 should still exist
    END

    And Check volume 0 data is intact
