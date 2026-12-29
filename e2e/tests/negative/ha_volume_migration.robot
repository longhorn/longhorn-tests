*** Settings ***
Documentation    Negative Test Cases

Test Tags    ha-migration    negative    replica

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/host.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/migration.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/setting.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources


*** Test Cases ***
Migration Confirmation After Migration Node Down
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # power off migration node
    When Power off node 1
    # migration confirmation by detaching from the original node
    And Detach volume 0 from node 0

    # volume stuck in attaching status and waiting for migration node to come back
    Then Check volume 0 kept in attaching

    # power on migration node
    When Power on off nodes

    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Rollback After Migration Node Down
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # power off migration node
    When Power off node 1
    # migration rollback by detaching from the migration node
    And Detach volume 0 from node 1

    # migration rollback succeed
    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 degraded
    And Check volume 0 data is intact

Migration Confirmation After Original Node Down
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # power off original node
    When Power off node 0
    # migration confirmation by detaching from the original node
    And Detach volume 0 from node 0

    # migration is stuck until the Kubernetes pod eviction controller decides to
    # terminate the instance-manager pod that was running on the original node.
    # then Longhorn detaches the volume and cleanly reattaches it to the migration node.
    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 degraded
    And Check volume 0 data is intact

Migration Rollback After Original Node Down
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # power off original node
    When Power off node 0
    # migration rollback by detaching from the migration node
    And Detach volume 0 from node 1

    # migration is stuck until the Kubernetes pod eviction controller decides to
    # terminate the instance-manager pod that was running on the original node.
    # then Longhorn detaches the volume and attempts to cleanly reattach it to the original node,
    # but it is stuck in attaching until the node comes back.
    Then Check volume 0 kept in attaching

    # power on original node
    When Power on off nodes

    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Confirmation After Migration Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # crash the engine on the migration node by killing its instance-manager pod
    When Delete ${DATA_ENGINE} instance manager on node 1
    And Sleep    0.5
    # migration confirmation by detaching from the original node
    And Detach volume 0 from node 0

    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Confirmation Before Migration Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # migration confirmation by detaching from the original node
    When Detach volume 0 from node 0
    And Log To Console    "Sleep 0.5s after migration confirmation but before the migration engine crash"
    And Sleep    0.5
    # crash the engine on the migration node by killing its instance-manager pod
    And Delete ${DATA_ENGINE} instance manager on node 1

    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Rollback After Migration Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # crash the engine on the migration node by killing its instance-manager pod
    When Delete ${DATA_ENGINE} instance manager on node 1
    And Sleep    0.5
    # migration rollback by detaching from the migration node
    And Detach volume 0 from node 1

    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Rollback Before Migration Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # migration rollback by detaching from the migration node
    When Detach volume 0 from node 1
    And Log To Console    "Sleep 0.5s after migration rollback but before the migration engine crash"
    And Sleep    0.5
    # crash the engine on the migration node by killing its instance-manager pod
    And Delete ${DATA_ENGINE} instance manager on node 1

    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Confirmation After Original Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # crash the engine on the original node by killing its instance-manager pod
    When Delete ${DATA_ENGINE} instance manager on node 0
    And Sleep    0.5
    # migration confirmation by detaching from the original node
    And Detach volume 0 from node 0

    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Confirmation Before Original Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # migration confirmation by detaching from the original node
    When Detach volume 0 from node 0
    And Log To Console    "Sleep 0.5s after migration confirmation but before the original engine crash"
    And Sleep    0.5
    # crash the engine on the original node by killing its instance-manager pod
    And Delete ${DATA_ENGINE} instance manager on node 0

    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Rollback After Original Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # crash the engine on the original node by killing its instance-manager pod
    When Delete ${DATA_ENGINE} instance manager on node 0
    And Sleep    0.5
    # migration rollback by detaching from the migration node
    And Detach volume 0 from node 1

    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Migration Rollback Before Original Engine Crash
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # migration rollback by detaching from the migration node
    When Detach volume 0 from node 1
    And Log To Console    "Sleep 0.5s after migration rollback but before the original engine crash"
    And Sleep    0.5
    # crash the engine on the original node by killing its instance-manager pod
    And Delete ${DATA_ENGINE} instance manager on node 0

    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Original Engine Crash During Migration
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/6361
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # crash the engine on the original node by killing its instance-manager pod
    When Delete ${DATA_ENGINE} instance manager on node 0
    # longhorn keeps the volume in detached state waiting for user to delete one of the 2 attachments
    Then Wait for volume 0 detached

    # detach the volume from one of nodes should make it fully attach to the other nod
    When Detach volume 0 from node 0
    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Original Engine Crash Before Migration
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12311
    ...    1. Create a migratable volume
    ...    2. Attach it to a node
    ...    3. Crash one instance manager pod (so that there is one replica containing non-empty spec.lastFailedAt).
    ...    4. Wait for the failed replica recovery
    ...    5. Start migration by attachig it to the second node
    ...    6. The new replica in the restarted instance manager pod should not get stuck
    ...       All new replicas should be ready for migration
    ...    7. Detach the volume from the original node to confirm the migration
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    # crash the engine on the original node by killing its instance-manager pod
    When Delete ${DATA_ENGINE} instance manager on node 0
    And Wait for volume 0 degraded
    And Wait for volume 0 healthy

    Then Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready
    # there won't be additional replicas created during migration for v2 volumes
    IF     "${DATA_ENGINE}" == "v1"
        And Volume 0 should have 6 running replicas
    END

    And Detach volume 0 from node 0
    And Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Volume 0 should have 3 running replicas
    And Check volume 0 data is intact

Replica Deleted During Migration
    [Tags]    v2
    [Documentation]    Verify that a volume can finish migrating to another node
    ...    after one of its replicas is deleted during the migration.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14578
    ...
    ...    When a replica is deleted during a migration, Longhorn restarts the
    ...    migration engine, and the restarted engine can use a different port.
    ...    The engine frontend on the migration node must connect to the
    ...    restarted engine.
    ...
    ...    Note: If the engine restarts on the same address, the test passes
    ...    without exercising the issue. The test log shows the engine address
    ...    before and after the restart.
    Skip If    "${DATA_ENGINE}" == "v1"    v1 volume has no engine frontend
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready
    And Wait for volume 0 migration engine frontend to be connected
    And Record volume 0 migration engine address

    When Delete volume 0 replica on node 1

    Then Wait for volume 0 migration engine to be restarted with 2 replicas
    And Wait for volume 0 migration engine frontend to be connected
    # migration confirmation by detaching from the original node
    And Detach volume 0 from node 0
    And Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Second Workload Pod On Migration Node After Migration Engine Restart
    [Tags]    v2
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14740
    ...
    ...    A pod is already running on the migration node when the migration
    ...    engine restarts. A second pod using the same volume must still be
    ...    able to start on that node.
    ...
    ...    Deleting a replica during a V2 migration restarts the migration
    ...    engine and its frontend. When the frontend restarts, Longhorn
    ...    removes the volume's block device and creates a new one. The
    ...    staging mount that kubelet created for the first pod still refers
    ...    to the removed device. Before the second pod can use the volume,
    ...    the CSI node server has to detect the removed device and stage
    ...    the volume again.
    ...
    ...    Skipped when a storage network is configured. RWX volumes are then
    ...    restaged on every publish, so the test would pass without hitting
    ...    the issue.
    Skip If    "${DATA_ENGINE}" == "v1"    v1 volume has no engine frontend
    ${storage_network} =    get_setting    storage-network
    ${endpoint_network} =    get_setting    endpoint-network-for-rwx-volume
    Skip If    "${storage_network}" != "" or "${endpoint_network}" != ""
    ...    RWX volumes are restaged on every publish when a storage network is configured

    Given Create storageclass longhorn-test with
    ...    migratable=true
    ...    numberOfReplicas=3
    ...    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    volumeMode=Block    sc_name=longhorn-test
    ${volume_name} =    Get volume name of persistentvolumeclaim 0
    And Create pod 0 using persistentvolumeclaim 0 on node 0    block_volume=${True}
    And Wait for pod 0 running
    And Write data to volume ${volume_name}

    # attaching from a second node through CSI starts the migration
    # and makes kubelet stage the block device on node 1
    And Create pod 1 using persistentvolumeclaim 0 on node 1    block_volume=${True}
    And Wait for pod 1 running
    And Wait for volume ${volume_name} migration to be ready
    And Wait for volume ${volume_name} migration engine frontend to be connected
    And Record volume ${volume_name} migration engine address

    When Delete volume ${volume_name} replica on node 1
    And Wait for volume ${volume_name} migration engine to be restarted with 2 replicas
    And Wait for volume ${volume_name} migration engine frontend to be connected

    # node 1 is already staged, so this pod only goes through NodePublishVolume
    Then Create pod 2 using persistentvolumeclaim 0 on node 1    block_volume=${True}
    And Wait for pod 2 running
    And Check pod 1 did not restart

    # migration confirmation by removing the pod on the original node
    And Delete pod 0
    And Wait for volume ${volume_name} to migrate to node 1
    And Wait for volume ${volume_name} healthy
    And Check volume ${volume_name} data is intact

Migration Engine Crash During Migration
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/6361
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # crash the engine on the migration node by killing its instance-manager pod
    When Delete ${DATA_ENGINE} instance manager on node 1
    # longhorn retries migration and the volume is attached to both nodes eventually
    Then Wait for volume 0 migration to be ready

All Engines Crash During Migration
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/6361
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # crash all engines by killing their instance-manager pods
    When Delete ${DATA_ENGINE} instance manager on node 0
    And Delete ${DATA_ENGINE} instance manager on node 1
    And Delete ${DATA_ENGINE} instance manager on node 2
    # longhorn keeps the volume in detached state waiting for user to delete one of the 2 attachments
    Then Wait for volume 0 detached

    # detach the volume from one of nodes should make it fully attach to the other nod
    When Detach volume 0 from node 1
    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Volume Degraded Before Migration And Confirmation
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/6361
    Given Cordon node 2
    And Delete ${DATA_ENGINE} instance manager on node 2
    And Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 degraded
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # migration confirmation by detaching from the original node
    When Detach volume 0 from node 0

    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 degraded
    And Check volume 0 data is intact

Volume Degraded Before Migration And Rollback
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/6361
    Given Cordon node 2
    And Delete ${DATA_ENGINE} instance manager on node 2
    And Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 degraded
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    # migration rollback by detaching from the migration node
    When Detach volume 0 from node 1

    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 degraded
    And Check volume 0 data is intact

Volume Degraded Between Migration And Confirmation
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/6361
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    When Cordon node 2
    And Delete ${DATA_ENGINE} instance manager on node 2
    # migration confirmation by detaching from the original node
    And Detach volume 0 from node 0

    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 degraded
    And Check volume 0 data is intact

Volume Degraded Between Migration And Rollback
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/6361
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    When Cordon node 2
    And Delete ${DATA_ENGINE} instance manager on node 2
    # migration rollback by detaching from the migration node
    And Detach volume 0 from node 1

    Then Wait for volume 0 to stay on node 0
    And Wait for volume 0 degraded
    And Check volume 0 data is intact

Attempt To Attach To Three Nodes
    [Documentation]    Issue: https://github.com/longhorn/longhorn-tests/pull/1948/
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    When Attach volume 0 to node 0
    And Volume 0 should be attached to node 0
    When Attach volume 0 to node 1
    And Volume 0 should be attached to node 1
    When Attach volume 0 to node 2 should fail

Heavy Writing Between Migration And Confirmation
    [Documentation]    https://github.com/longhorn/longhorn/issues/9905#issuecomment-2529676284
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Keep writing data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    When Detach volume 0 from node 0
    Then Wait for volume 0 to migrate to node 1
    And Check volume 0 works

Heavy Writing Between Migration And Rollback
    [Documentation]    https://github.com/longhorn/longhorn/issues/9905#issuecomment-2529676284
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Keep writing data to volume 0

    And Attach volume 0 to node 1
    And Wait for volume 0 migration to be ready

    When Detach volume 0 from node 1
    Then Wait for volume 0 to stay on node 0
    And Check volume 0 works

Node Down Between Migration And Confirmation
    [Documentation]    Verify that when a node is powered off before volume migration is
    ...                triggered, Longhorn correctly defers setting migrationNodeID until
    ...                the target node is back online and the migration can proceed.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/13109
    ...
    ...                Steps:
    ...                1.  Create a migratable volume and attach to node 0.
    ...                2.  Write some data.
    ...                3.  Power off node 1 and wait until it is down.
    ...                4.  Trigger volume migration to node 1 by also attaching to node 1.
    ...                5.  While node 1 is still down, migrationNodeID must remain empty.
    ...                6.  Power on node 1 and wait for it to be ready.
    ...                7.  After node 1 comes back, migrationNodeID should be set to node 1.
    ...                8.  Detach volume from node 0 to confirm the migration.
    ...                9.  Wait for the volume to migrate to node 1.
    ...                10. Wait for the volume to be healthy.
    ...                11. Check data integrity.
    Given Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    When Power off node 1
    And Wait for node 1 down
    And Attach volume 0 to node 1

    Then Volume 0 migrationNodeID should remain empty

    When Power on off nodes
    And Wait for node 1 ready
    Then Volume 0 migrationNodeID should be set to node 1

    When Detach volume 0 from node 0
    Then Wait for volume 0 to migrate to node 1
    And Wait for volume 0 healthy
    And Check volume 0 data is intact
