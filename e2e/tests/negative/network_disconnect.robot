*** Settings ***
Documentation    Negative Test Cases

Test Tags    network-disconnect    network    negative

Resource    ../keywords/variables.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/statefulset.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/sharemanager.resource
Resource    ../keywords/common.resource
Resource    ../keywords/network.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/node.resource
Resource    ../keywords/host.resource
Resource    ../keywords/engine.resource
Resource    ../keywords/replica.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Keywords ***
Disconnect Volume Node Network While Workload Heavy Writing
    [Arguments]    ${RWX_VOLUME_FAST_FAILOVER}
    Given Setting rwx-volume-fast-failover is set to ${RWX_VOLUME_FAST_FAILOVER}
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create statefulset 0 using RWO volume with longhorn-test storageclass
    And Create statefulset 1 using RWX volume with longhorn-test storageclass
    FOR    ${i}    IN RANGE    ${LOOP_COUNT}
        And Keep writing data to pod of statefulset 0
        And Keep writing data to pod of statefulset 1
        When Disconnect volume nodes network for 20 seconds    statefulset 0    statefulset 1
        And Wait for volume of statefulset 0 healthy
        And Wait for volume of statefulset 1 healthy
        And Wait for workloads pods stable    statefulset 0    statefulset 1
        Then Check statefulset 0 works
        And Check statefulset 1 works
    END

Disconnect Volume Node Network For More Than Pod Eviction Timeout While Workload Heavy Writing
    [Arguments]    ${RWX_VOLUME_FAST_FAILOVER}
    Given Setting rwx-volume-fast-failover is set to ${RWX_VOLUME_FAST_FAILOVER}
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create statefulset 0 using RWO volume with longhorn-test storageclass
    And Create statefulset 1 using RWX volume with longhorn-test storageclass
    FOR    ${i}    IN RANGE    ${LOOP_COUNT}
        And Keep writing data to pod of statefulset 0
        And Keep writing data to pod of statefulset 1
        When Disconnect volume nodes network for 360 seconds    statefulset 0    statefulset 1
        And Wait for volume of statefulset 0 healthy
        And Wait for volume of statefulset 1 healthy
        And Wait for workloads pods stable    statefulset 0    statefulset 1
        Then Check statefulset 0 works
        And Check statefulset 1 works
    END

Test Volume Expansion During Network Disconnect With Volume Type
    [Arguments]    ${VOLUME_TYPE}
    [Documentation]    Test volume expansion behavior when attached node network is disconnected during expansion.
    ...                Supports both RWO and RWX volume types.
    ...                Related Issue:
    ...                https://github.com/longhorn/longhorn/issues/1674
    ...                https://github.com/longhorn/longhorn/issues/5171
    ...
    ...                Test Steps:
    ...                - Create a volume with initial size 5Gi and attach it to a node.
    ...                - Create a workload using the volume and wait for it to be running.
    ...                - Write test data to the volume for data integrity verification.
    ...                - Trigger volume expansion to 10Gi by updating PVC size.
    ...                - Disconnect network on the node where volume is attached for 100 seconds.
    ...                - Reconnect network automatically after timeout.
    ...                - Wait for node to recover and become ready.
    ...                - Verify volume expansion completes successfully within timeout.
    ...                - Verify workload does not stuck in Creating state for more than 5 minutes.
    ...                - Verify volume size is updated to 10Gi.
    ...                - Verify workload recovers to Running state.
    ...                - Verify test data integrity is maintained.
    ...                - Verify filesystem size is expanded to 10Gi.
    ...
    ...                Expected Results:
    ...                - Volume expansion should complete successfully after network recovery.
    ...                - Workload should recover without getting stuck in Creating state.
    ...                - No data loss or corruption should occur.
    ...                - Filesystem should be properly expanded.

    Given Create storageclass longhorn-test with    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=${VOLUME_TYPE}    sc_name=longhorn-test    storage_size=5Gi
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Write 512 MB data to file data.txt in deployment 0

    When Expand deployment 0 volume to 10Gi
    And Disconnect volume node network of deployment 0 for 100 seconds
    And Wait for volume of deployment 0 attached
    And Wait for volume of deployment 0 healthy

    Then Wait for deployment 0 volume size expanded
    IF    '${VOLUME_TYPE}' == 'rwx'
        And Check no sharemanager pod of deployment 0 recreation
    END
    And Wait for workloads pods stable    deployment 0
    And Check deployment 0 data in file data.txt is intact
    And Assert filesystem size in deployment 0 is 10Gi

*** Test Cases ***
Disconnect Volume Node Network While Workload Heavy Writing With RWX Fast Failover Enabled
    Disconnect Volume Node Network While Workload Heavy Writing    RWX_VOLUME_FAST_FAILOVER=true

Disconnect Volume Node Network While Workload Heavy Writing With RWX Fast Failover Disabled
    Disconnect Volume Node Network While Workload Heavy Writing    RWX_VOLUME_FAST_FAILOVER=false

Disconnect Volume Node Network For More Than Pod Eviction Timeout While Workload Heavy Writing With RWX Fast Failover Enabled
    Disconnect Volume Node Network For More Than Pod Eviction Timeout While Workload Heavy Writing    RWX_VOLUME_FAST_FAILOVER=true

Disconnect Volume Node Network For More Than Pod Eviction Timeout While Workload Heavy Writing With RWX Fast Failover Disabled
    Disconnect Volume Node Network For More Than Pod Eviction Timeout While Workload Heavy Writing    RWX_VOLUME_FAST_FAILOVER=false

Node Disconnect And Keep Data Writing And No Replica On The Disconnected Node
    [Documentation]    -- Manual test plan --
    ...                Disable auto-salvage.
    ...                Create a volume with 2 replicas on the 1st and the 2nd node.
    ...                Attach the volume to the 3rd node.
    ...                Keep writing data directly to the volume. (sudo dd if=/dev/urandom of=/dev/longhorn/test-1 bs=2M count=2048)
    ...                Disconnect the network of the node that the volume attached to for 100 seconds during the data writing. (sudo nohup ./network_down.sh 100)
    ...                Wait for the node back.
    ...                The volume should remain detached, and all replicas remain in ERROR state.
    Given Setting auto-salvage is set to false

    When Create volume 0 with 10 GB and no replicas on the attached node    dataEngine=${DATA_ENGINE}
    And Keep writing data to volume 0
    And Disconnect volume 0 node network for 100 seconds without waiting for completion

    Then Wait for disconnected node back
    And Check volume 0 kept in detached
    And Check volume 0 kept in faulted

Node Disconnect And Keep Data Writing And Have Replica On The Disconnected Node
    [Documentation]    -- Manual test plan --
    ...                Disable auto-salvage.
    ...                Create a volume with 3 replicas.
    ...                Attach the volume to a node.
    ...                Keep writing data directly to the volume. (sudo dd if=/dev/urandom of=/dev/longhorn/test-1 bs=2M count=2048)
    ...                Disconnect the network of the node that the volume attached to for 100 seconds during the data writing. (sudo nohup ./network_down.sh 100)
    ...                Wait for the node back.
    ...                The volume will be in degraded state and then started the replica rebuilding process.
    ...                The volume become healthy.
    Given Setting auto-salvage is set to false

    When Create volume 0 with    size=10Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 1
    And Wait for volume 0 healthy

    When Keep writing data to volume 0
    And Disconnect volume 0 node network for 100 seconds without waiting for completion

    Then Wait for disconnected node back
    And Wait for volume 0 degraded
    And Wait for volume 0 healthy

Node Disconnect And No Replica On Disconnected Node
    [Documentation]    -- Manual test plan --
    ...                Disable auto-salvage.
    ...                Create a volume with 2 replicas on the 1st and the 2nd node.
    ...                Attach the volume to the 3rd node.
    ...                No need to write data to the volume. Directly disconnect the network of the node that the volume attached to for 100 seconds. (sudo nohup ./network_down.sh 100)
    ...                Wait for the node back.
    ...                The volume will be in an attached state with its robustness unknown at first, then the volume become healthy.
    Given Setting auto-salvage is set to false

    When Create volume 0 with 10 GB and no replicas on the attached node    dataEngine=${DATA_ENGINE}
    And Disconnect volume 0 node network for 100 seconds without waiting for completion

    Then Wait for disconnected node back
    And Wait for volume 0 attached
    And Wait for volume 0 healthy

Node Disconnect And Have Replica On Disconnected Node
    [Documentation]    -- Manual test plan --
    ...                Disable auto-salvage.
    ...                Create a volume with 3 replicas.
    ...                Attach the volume to a node.
    ...                No need to write data to the volume. Directly disconnect the network of the node that the volume attached to for 100 seconds. (sudo nohup ./network_down.sh 100)
    ...                Wait for the node back.
    ...                The volume will be in an attached state with its robustness unknown at first, then the volume become healthy.
    Given Setting auto-salvage is set to false

    When Create volume 0 with    size=10Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 1
    And Wait for volume 0 healthy
    And Disconnect volume 0 node network for 100 seconds without waiting for completion

    Then Wait for disconnected node back
    And Wait for volume 0 attached
    And Wait for volume 0 healthy

Node Disconnect With Statefulset
    [Documentation]    -- Manual test plan --
    ...                Launch Longhorn.
    ...                Use statefulset launch a pod with the volume and write some data.
    ...                Run command 'sync' in pod, make sure data fulshed.
    ...                Disconnect the node that the volume attached to for 100 seconds.
    ...                Wait for the node back and the volume reattachment.
    ...                The volume will be in an attached state with its robustness unknown at first, then the volume become healthy
    ...                Verify the data and the pod still works fine.
    ...                Repeat step 2~6 for 3 times.
    ...                Create, Attach, and detach other volumes to the recovered node. All volumes should work fine.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create statefulset 0 using RWO volume with longhorn-test storageclass

    FOR    ${i}    IN RANGE    ${LOOP_COUNT}
        And Write 100 MB data to file data in statefulset 0

        When Disconnect volume node network of statefulset 0 for 100 seconds without waiting for completion
        And Wait for volume of statefulset 0 attached
        And Wait for disconnected node back
        And Wait for volume of statefulset 0 healthy
        And Wait for statefulset 0 pods stable

        Then Check statefulset 0 data in file data is intact
    END

    When Create volume 0 with    size=1Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to statefulset 0 node
    And Wait for volume 0 healthy

    And Detach volume 0 from attached node
    And Wait for volume 0 detached
    Then Wait for volume 0 detached

Test Volume Expansion During Network Disconnect With RWO Volume
    [Tags]    expansion    rwo
    [Documentation]    Test RWO volume expansion behavior when attached node network is disconnected during expansion.
    Test Volume Expansion During Network Disconnect With Volume Type    RWO

Test Volume Expansion During Network Disconnect With RWX Volume
    [Tags]    expansion    rwx
    [Documentation]    Test RWX volume expansion behavior when share-manager node network is disconnected during expansion.
    Test Volume Expansion During Network Disconnect With Volume Type    RWX

Test Large Volume Replica Rebuilding Resilience
    [Tags]    replica-rebuilding
    [Documentation]    Test large volume replica rebuilding resilience during network disconnection.
    ...                Issue: https://github.com/longhorn/longhorn/issues/9626
    ...                       https://github.com/longhorn/longhorn/issues/12949#issuecomment-4293381186
    ...
    ...                Test Steps:
    ...                1. Cordon node 2 to create a 2-nodes cluster environment.
    ...                2. Create a 12 GiB volume with 2 replicas.
    ...                3. Attach the volume to node 0.
    ...                4. Prefill 10 GiB data to the volume.
    ...                5. Delete replica on node 1 to trigger replica rebuilding.
    ...                6. While replica rebuilding is not completed:
    ...                   6.1 Disconnect network port 10003:10050 of instance manager pod on node 1 for 30 seconds.
    ...                   6.2 Sleep 30 seconds to let the rebuilding continue.
    ...                7. Replica rebuilding should eventually complete successfully.
    Given Cordon node 2
    And Create volume 0    size=12Gi    numberOfReplicas=2    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy

    ANd Prefill volume 0 with fio    size=10G
    And Delete volume 0 replica on node 1
    And Wait until volume 0 replica rebuilding started on node 1

    ${progress} =    Get volume 0 replica rebuilding progress on node 1
    ${progress} =    Convert To Integer    ${progress}
    WHILE    ${progress} != 100
        When Disconnect network port 10003:10050 of ${DATA_ENGINE} instance manager network on node 1 for 30 seconds
        ${progress} =    Get volume 0 replica rebuilding progress on node 1
        ${progress} =    Convert To Integer    ${progress}
        Then Should Be True    ${progress} <= 100    msg=Replica rebuilding progress should not go over 100%, but current progress is ${progress}%

        When Sleep    30
        ${progress} =    Get volume 0 replica rebuilding progress on node 1
        ${progress} =    Convert To Integer    ${progress}
        Then Should Be True    ${progress} <= 100    msg=Replica rebuilding progress should not go over 100%, but current progress is ${progress}%
    END

    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Test NodeStageVolume Does Not Format Existing Volume During Data Path Failure
    [Tags]    csi    xfs
    [Documentation]    Test that NodeStageVolume does not run mkfs on an existing volume
    ...                when its data path is temporarily unavailable.
    ...                Issue: https://github.com/longhorn/longhorn/issues/14042
    ...
    ...                Test Steps:
    ...                1. Create an XFS volume, attach it to a deployment and write data.
    ...                2. Disconnect the network of the instance managers on all nodes
    ...                   so that the engine loses all replicas and the volume keeps
    ...                   going through the fault -> salvage -> reattach cycle.
    ...                3. While the data path is broken, repeatedly delete the workload
    ...                   pod so kubelet keeps retrying NodeStageVolume.
    ...                4. After the network is recovered, the volume should become healthy
    ...                   and the workload should run again.
    ...                5. The workload pod events should never contain a filesystem format
    ...                   attempt (format of disk / mkfs), and the data should be intact.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    fsType=xfs
    And Create persistentvolumeclaim 0    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Write 100 MB data to file data.txt in deployment 0

    When Disconnect network of ${DATA_ENGINE} instance manager on node 0 for 240 seconds without waiting
    And Disconnect network of ${DATA_ENGINE} instance manager on node 1 for 240 seconds without waiting
    And Disconnect network of ${DATA_ENGINE} instance manager on node 2 for 240 seconds without waiting
    FOR    ${i}    IN RANGE    5
        And Delete pod of deployment 0    wait=${False}
        And Sleep    30
    END
    And Sleep    60

    Then Wait for volume of deployment 0 healthy
    And Wait for deployment 0 pods stable
    And Pod events of deployment 0 should not contain    format of disk    mkfs
    And Check deployment 0 data in file data.txt is intact

Test Replica Rebuild Survives Lost TCP Keepalive Response
    [Tags]    replica-rebuilding    v1
    [Documentation]    Test that losing replies on an idle FileSend connection does not cancel an active replica rebuild.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/13703
    ...                The affected listener resets this connection after one unanswered TCP keepalive,
    ...                canceling the independent ssync HTTP transfer.
    ...
    ...                Test Steps:
    ...                1. Cordon node 2 and create a V1 volume with replicas on nodes 0 and 1.
    ...                2. Attach the volume to node 0 and write 512 MiB of allocated data.
    ...                3. Limit source-to-target rebuild traffic to 50 Mbit so the rebuild lasts over 40 seconds.
    ...                   Traffic from the source sync-agent port is exempt from the limit.
    ...                4. Delete the replica on node 1, making node 0 the source and node 1 the rebuild target.
    ...                5. Find the established FileSend connection from the target to the source sync-agent.
    ...                6. Drop replies on only that connection for 45 seconds. The ssync HTTP data connections remain active.
    ...                7. After 40 seconds, verify that the original FileSend connection is still established.
    ...                8. Verify that rebuilding completes and the data is intact.
    IF    '${DATA_ENGINE}' != 'v1'
        Skip    This test only applies to the V1 data engine
    END

    Given Cordon node 2
    And Create volume 0    size=1Gi    numberOfReplicas=2    dataEngine=v1
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Prefill volume 0 with fio    size=512M

    ${rebuild_network} =    Limit V1 volume 0 rebuild traffic from node 0 to node 1 to 50 Mbit
    TRY
        When Delete volume 0 replica on node 1
        And Wait until volume 0 replica rebuilding started on node 1
        ${file_send_connection} =    Wait for FileSend connection    ${rebuild_network}

        When Drop replies to FileSend connection for 45 seconds    ${file_send_connection}
        And Sleep    40
        Then FileSend connection should remain established    ${file_send_connection}

        And Wait for volume 0 healthy
        And Check volume 0 data is intact
    FINALLY
        Remove V1 replica rebuild traffic limit    ${rebuild_network}
    END

Test Transient Replica Status RPC Failure Does Not Fail Healthy Replica
    [Tags]    v1    replica
    [Documentation]    Test that a transient failure of the replica status (sync agent) RPC does not mark a
    ...                healthy replica as failed or fault the volume.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/13943
    ...
    ...                Test Steps:
    ...                1. Disable auto-salvage setting so a failed replica is not hidden by auto-salvage.
    ...                2. Create a V1 strict-local volume with 1 replica and attach it to node 0.
    ...                   The engine and the replica are both in the same instance manager pod.
    ...                3. Write some data to the volume.
    ...                4. In the engine instance manager pod, reject (TCP RST) only the traffic to the
    ...                   replica sync agent port (replica port + 2) for 1.5 seconds, repeated 12 times
    ...                   with 2.6 seconds interval (the replica status is polled every 5 seconds,
    ...                   so the polls are hit). The replica control and data ports remain reachable.
    ...                5. The volume should be kept in healthy (the replica is not marked failed).
    ...                6. The data should be intact.
    IF    '${DATA_ENGINE}' != 'v1'
        Skip    This test only applies to the V1 data engine
    END

    Given Setting auto-salvage is set to false
    And Create volume 0    size=2Gi    numberOfReplicas=1    dataLocality=strict-local    dataEngine=v1
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    ${pod_name} =    Get volume 0 engine instance manager name
    ${target_ip} =    Get volume 0 replica IP on node 0
    ${replica_port} =    Get volume 0 replica port on node 0
    # The replica's control (replica port) and data (replica port + 1) ports stay reachable throughout.
    # Only the sync agent (replica port + 2) port is rejected.
    ${target_port} =    Evaluate    ${replica_port} + 2
    ${rule} =    Set Variable    -p tcp -d ${target_ip} --dport ${target_port} -j REJECT --reject-with tcp-reset
    ${command} =    Set Variable
    ...    for i in $(seq 12); do iptables -w -I OUTPUT 1 ${rule}; sleep 1.5; iptables -w -D OUTPUT ${rule}; sleep 2.6; done
    When Manipulate pod egress traffic    ${pod_name}    ${command}
    Then Check volume 0 kept in healthy
    And Check volume 0 data is intact

Disrupt Data Plane Traffic While Workload Heavy Writing
    [Documentation]    Disrupt the data plane traffic of a workload while it is heavily writing data.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13452
    ...                Test Steps:
    ...                1. Create a statefulset.
    ...                2. Keep writing data to the statefulset.
    ...                3. Disrupt the data plane traffic of the statefulset for a few minutes.
    ...                4. Wait for the volume's globalmount show emergency_ro by running
    ...                   `grep emergency_ro /proc/mounts` on the volume node.
    ...                5. After the data plane traffic recovered, wait for the statefulset pod stable,
    ...                   it should still be able to read/write data without problems.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create statefulset 0 using RWO volume with longhorn-test storageclass

    And Keep writing data to pod of statefulset 0
    ${volume_node} =    Get statefulset 0 volume node
    When Drop instance-manager egress traffic of statefulset 0 for 180 seconds without waiting for completion
    Then Run command on node ${volume_node} and wait for output
    ...    grep emergency_ro /proc/mounts
    ...    emergency_ro
    # to ensure the data plane traffic has been recovered
    And Sleep    180

    And Wait for volume of statefulset 0 healthy
    And Wait for statefulset 0 pods stable
    And Check statefulset 0 works
