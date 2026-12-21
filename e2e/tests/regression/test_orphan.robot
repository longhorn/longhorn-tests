*** Settings ***
Documentation    Orphan Test Cases
...
...              Reference: /docs/content/manual/release-specific/v1.9.0/test-orphaned-instance.md

Test Tags    regression

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/orphan.resource
Resource    ../keywords/replica.resource
Resource    ../keywords/host.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Test Cases ***
Test Orphaned Engine Detection
    [Tags]    robot:skip
    [Documentation]    Test the orphaned engine instance detection
    ...
    ...    1. Given the cluster that the orphan-resource-auto-deletion setting is empty
    ...    2. And a ready volume attached on node A
    ...    3. And save the spec of engine on node A
    ...    4. When suspend node A to simulate the temporary network outage
    ...    5  And detach and delete the volume
    ...    6. And resume node A to simulate the network resume
    ...    7. Then an orphan CRs with orphanType "engine-instance" should be created
    ...    8. And the nodeID, and dataEngine, should be identical with the engine instance
    ...    9. And in the orphan CR's parameters, the InstanceName should be the instance's name
    ...    10. And in the orphan CR's parameters, the InstanceManager should be the instance manager's name
    ...    11. And in the orphan CR's parameters, the process UUID should be recorded
    ...    12. When delete the orphan engine CR
    ...    13. Then the orphaned engine instance should be deleted from instance manager CR
    Skip

Test Orphaned Replica Detection
    [Tags]    robot:skip
    [Documentation]    Test the orphaned replica instance detection
    ...
    ...    1. Given the cluster that the orphan-resource-auto-deletion setting is empty
    ...    2. And a ready volume attached on node A
    ...    3. And save the spec of replica on node A
    ...    4. When suspend node A to simulate the temporary network outage
    ...    5  And detach and delete the volume
    ...    6. And resume node A to simulate the network resume
    ...    7. Then an orphan CRs with orphanType "replica-instance" should be created
    ...    8. And the nodeID, and dataEngine, should be identical with the replica instance
    ...    9. And in the orphan CR's parameters, the InstanceName should be the instance's name
    ...    10. And in the orphan CR's parameters, the InstanceManager should be the instance manager's name
    ...    11. And in the orphan CR's parameters, the process UUID should be recorded
    ...    12. When delete the orphan replica CR
    ...    13. Then the orphaned replica instance should be deleted from instance manager CR
    Skip

Test Orphaned Instance Auto Deletion
    [Tags]    robot:skip
    [Documentation]    Test the orphaned instance can be deleted automatically
    ...
    ...    1. Given the cluster that the orphan-resource-auto-deletion setting is empty
    ...    2. And a ready volume attached on node A
    ...    3. When suspend node A to simulate the temporary network outage
    ...    4  And detach and delete the volume
    ...    5. And resume node A to simulate the network resume
    ...    6. And wait for engine-instance and replica-instance orphan CR creation
    ...    7. When modify the orphan-resource-auto-deletion setting to "engineInstance;replicaInstance"
    ...    8. Then both the created engine and replica instance should be deleted from instance manager in 90 second
    ...    9. And no engine-instance and replica-instance orphan CRs in the cluster
    ...    10. When create an orphaned engine instance with random name on instance manager without creating the engine CR
    ...    11. And create an orphaned replica instance with random name on instance manager without creating the replica CR
    ...    12. Then both the created engine and replica instance should be deleted from instance manager in 90 second
    ...    13. And no engine-instance and replica-instance orphan CRs in the cluster
    Skip

Test Orphaned Instance Deletion When Node Disconnect
    [Tags]    robot:skip
    [Documentation]    Test the orphan instance CRs should be removed when node disconnects from the cluster
    ...
    ...    1. Given the cluster that the orphan-resource-auto-deletion setting is empty
    ...    2. And a ready volume attached on node A
    ...    3. And suspend node A to simulate the temporary network outage
    ...    4  And detach and delete the volume
    ...    5. And resume node A to simulate the network resume
    ...    6. And wait for engine-instance and replica-instance orphan CR creation
    ...    7. When forcely shutdown the node A
    ...    8. And wait for Longhorn node A offline
    ...    9. Then both the engine and replica orphan CRs should be deleted in 90 second
    Skip

Test Orphaned Instance Deletion During Node Eviction
    [Tags]    robot:skip
    [Documentation]    Test the orphaned instance should be deleted on evicted node
    ...
    ...    1. Given the cluster that the orphan-resource-auto-deletion setting is empty
    ...    2. And a ready volume attached on node A
    ...    3. And suspend node A to simulate the temporary network outage
    ...    4  And detach and delete the volume
    ...    5. And resume node A to simulate the network resume
    ...    6. And wait for engine-instance and replica-instance orphan CR creation
    ...    4. When enable the node's evictionRequested
    ...    5. Then both the created engine and replica instance should be deleted from instance manager in 90 second
    Skip

Test Orphaned Replica Cleanup After Node Power Cycle
    [Documentation]    Test orphaned replica cleanup
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/5827
    ...
    ...    1. Create a volume with 3 replicas and attach it to node 0
    ...    2. Record the replica name on node 2
    ...    3. For v1, verify it's on the host /var/lib/longhorn/replicas folder on node 2
    ...       For v2, verify it's in the lvol list on node 2
    ...    4. Power down node 2
    ...    5. Delete the node 2 replica CR
    ...    6. Power up node 2
    ...    7. An orphan resource will be created
    ...    8. Delete the orphan resource
    ...    9. Check the replica is also deleted on the host or in the spdk
    ...       For v1, verify it's not on the host /var/lib/longhorn/replicas folder on node 2
    ...       For v2, verify it's not in the lvol list on node 2 by executing go-spdk-helper lvol get
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    ${replica_name} =    Get volume 0 replica name on node 2
    And Wait for ${DATA_ENGINE} replica ${replica_name} present in instance manager on node 2

    When Power off node 2
    And Delete replica ${replica_name}
    And Power on node 2

    When Wait for orphan count to be 1
    Then Cleanup orphans
    And Wait for ${DATA_ENGINE} replica ${replica_name} deleted from instance manager on node 2

Test Orphaned Replica Is Kept After Node Power Cycle
    [Documentation]    Test that Longhorn does not remove an orphaned replica by itself after a node power cycle
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14539
    ...
    ...    1. Set the orphan-resource-auto-deletion setting to empty
    ...    2. Create a volume with 3 replicas
    ...    3. Attach the volume to node 0
    ...    4. Wait until the volume is healthy
    ...    5. Record the name of the replica on node 2
    ...    6. Wait until the replica data is on node 2
    ...    7. Record the data name of the replica
    ...       For v1, it is the replica directory name
    ...       For v2, it is the replica name
    ...    8. Power down node 2
    ...    9. Delete the replica CR of node 2
    ...    10. Power up node 2
    ...    11. Wait until the orphan count is 1
    ...    12. Verify that the orphan has the recorded data name
    ...    13. Verify that the orphan keeps the same UID for 60 seconds
    ...    14. Verify that the replica data stays on node 2 for 60 seconds
    ...        For v1, verify that it is in the host /var/lib/longhorn/replicas folder on node 2
    ...        For v2, verify that it is in the lvol list on node 2
    ...    15. Delete the orphan
    ...    16. Wait until the orphan count is 0
    ...    17. Verify that Longhorn deletes the replica data from the host or from SPDK
    Given Setting orphan-resource-auto-deletion is set to ${EMPTY}
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    ${replica_name} =    Get volume 0 replica name on node 2
    And Wait for ${DATA_ENGINE} replica ${replica_name} present in instance manager on node 2
    ${expected_data_name} =    Get ${DATA_ENGINE} replica ${replica_name} data name

    When Power off node 2
    And Delete replica ${replica_name}
    And Power on node 2
    And Wait for orphan count to be 1
    ${data_name} =    Get data name of orphaned replica
    Should Be Equal    ${data_name}    ${expected_data_name}

    Then Assert orphans remain unchanged for at least 60 seconds
    And Assert ${DATA_ENGINE} replica ${data_name} remains in instance manager on node 2 for at least 60 seconds

    When Cleanup orphans
    Then Wait for orphan count to be 0
    And Wait for ${DATA_ENGINE} replica ${data_name} deleted from instance manager on node 2

Test Orphaned Replica Creation And Deletion
    [Documentation]
    ...    Verify that manually creating an orphaned replica is detected as an
    ...    orphan CR and that deleting the orphan CR also removes the underlying
    ...    replica from the instance manager.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/8642
    ...
    ...    Steps:
    ...    1. Create and attach a volume.
    ...    2. Create an orphaned replica on a replica node and record its name.
    ...       For v1, create a replica folder under /var/lib/longhorn/replicas with the same format as the real replica name on node 2
    ...       For v2, create an lvol with the same format as the real replica
    ...    3. Wait for orphan count to be 1.
    ...    4. Delete orphans.
    ...    5. Wait for orphan count to be 0.
    ...    6. Wait for the orphaned replica to be deleted from the instance manager.
    ...       For v1, verify it's not on the host /var/lib/longhorn/replicas folder on node 2
    ...       For v2, verify it's not in the lvol list on node 2 by executing go-spdk-helper lvol get
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy

    ${orphaned_replica_name} =    Create ${DATA_ENGINE} orphaned replica for volume 0 on node 2
    Then Wait for orphan count to be 1

    When Cleanup orphans
    Then Wait for orphan count to be 0
    And Wait for ${DATA_ENGINE} replica ${orphaned_replica_name} deleted from instance manager on node 2

Test Orphaned Replica Data And Instance Detection And Deletion
    [Documentation]    Verify that replica data orphans, an orphaned engine instance,
    ...    and an orphaned replica instance can all be detected as orphan CRs and
    ...    removed by deleting the orphan CRs.
    ...
    ...    Note: this test only applies to the v1 data engine. According to
    ...    https://github.com/longhorn/longhorn/wiki/V1-and-V2-Feature-Parities,
    ...    orphaned engine instance and orphaned replica instance detection are
    ...    not supported yet for the v2 data engine.
    ...
    ...    Manual test steps:
    ...    1. Create a volume, and ssh into the instance manager pod on the replica's node.
    ...       $ kubectl exec -it <instance-manager-pod> -n longhorn-system -- /bin/sh
    ...    2. Under /host/var/lib/longhorn/replicas/, copy the existing replica folder
    ...       with 3 different random names to create 3 replica data orphans.
    ...       $ cp -r <replica-dir> <replica-dir>-copy-1
    ...       $ cp -r <replica-dir> <replica-dir>-copy-2
    ...       $ cp -r <replica-dir> <replica-dir>-copy-3
    ...    3. Create an orphan engine instance directly on the instance manager,
    ...       without creating an Engine CR, via:
    ...       $ instance-manager process create --name orphan-engine-01-e-0 \
    ...            --binary /engine-binaries/longhornio-longhorn-engine-master-head/longhorn \
    ...            -- --engine-instance-name orphan-engine-01-e-0 controller orphan-engine-01-e-0 \
    ...            --frontend tgt-blockdev --disableRevCounter --size 10485760 --current-size 10485760
    ...    4. Create an orphan replica instance directly on the instance manager,
    ...       without creating a Replica CR, via:
    ...       $ mkdir -p /host/var/lib/longhorn/replicas/orphan-replica-01-r-0
    ...       $ instance-manager process create --name orphan-replica-01-r-0 \
    ...            --binary /engine-binaries/longhornio-longhorn-engine-master-head/longhorn \
    ...            -- --volume-name orphan-test-01 replica /host/var/lib/longhorn/replicas/orphan-replica-01-r-0
    ...    5. Verify the orphan CRs can be retrieved and deleted as expected.
    IF    '${DATA_ENGINE}' == 'v2'
        Skip    Orphaned engine instance and orphaned replica instance are not supported yet for the v2 data engine
    END

    Given Create volume 0 with    dataEngine=v1
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy

    When Create v1 orphaned replica for volume 0 on node 2
    And Create v1 orphaned replica for volume 0 on node 2
    And Create v1 orphaned replica for volume 0 on node 2
    And Create orphaned engine instance on node 2
    And Create orphaned replica instance on node 2
    Then Wait for orphan count to be 5

    When Cleanup orphans
    Then Wait for orphan count to be 0
