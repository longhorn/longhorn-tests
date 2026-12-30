*** Settings ***
Documentation    v2 Data Engine Test Cases

Test Tags    regression    v2

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/backing_image.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/snapshot.resource
Resource    ../keywords/node.resource
Resource    ../keywords/host.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/orphan.resource
Resource    ../keywords/replica.resource
Resource    ../keywords/engine_frontend.resource
Resource    ../keywords/io.resource

Test Setup    Set up v2 test environment
Test Teardown    Cleanup test resources

*** Keywords ***
Set up v2 test environment
    Set up test environment
    Enable v2 data engine and add block disks

Cleanup engine frontend test on node ${node_id}
    Make enginefrontend metadata directory mutable on node ${node_id}
    Clean enginefrontend files on node ${node_id}
    Cleanup test resources

Cleanup mounted volume test
    ${volume_id} =    Get Variable Value    \${mounted_volume_id}    ${EMPTY}
    ${node_id} =    Get Variable Value    \${mounted_node_id}    ${EMPTY}
    TRY
        IF    $volume_id != ''
            Should Not Be Empty    ${node_id}
            Unmount volume ${volume_id} on node ${node_id}
            ...    require_mounted=${False}    remove_directory=${True}
        END
    FINALLY
        Cleanup test resources
    END

Mark dm device of volume ${volume_id} on node ${node_id} for deferred removal
    ${volume_name} =    Generate Name With Suffix    volume    ${volume_id}
    ${mount_path} =    Get mount path of volume ${volume_id}
    ${command} =    Catenate    SEPARATOR=${SPACE}
    ...    "findmnt -rn --mountpoint ${mount_path} &&
    ...    sudo -n dmsetup remove --deferred ${volume_name} &&
    ...    sudo -n dmsetup info ${volume_name}"
    ${dm_output} =    SSH into node ${node_id} and run command    ${command}
    Should Contain    ${dm_output}    ACTIVE (DEFERRED REMOVE)

Cleanup loop block disk test
    Cleanup test resources
    Detach loop block disk loop-block-disk on all worker nodes

*** Test Cases ***
Test V2 Volume Basic
    [Tags]    coretest
    [Documentation]    Test basic v2 volume operations
    ...                Continuously write data to v2 volume to verify write does not get stuck and data is intact.
    ...                - Issue: https://github.com/longhorn/longhorn/issues/13937
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    When Create volume 0 with    dataEngine=v2
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    FOR    ${i}    IN RANGE    3
        And Write data to volume 0
        Then Check volume 0 data is intact
    END
    And Detach volume 0
    And Wait for volume 0 detached
    And Delete volume 0

Test V2 Volume With UBLK Frontend
    [Documentation]    Test basic read/write on a v2 volume using the ublk frontend.
    ...                The ublk_drv kernel module must be loaded on the nodes, otherwise the test is skipped.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END
    ${ublk_status} =    Run command on node    0    test -d /sys/module/ublk_drv && echo enabled || echo disabled
    Skip If    $ublk_status.strip() != 'enabled'    ublk_drv is not enabled

    Given Create volume 0 with    dataEngine=v2    frontend=ublk
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy

    When Write data to volume 0
    Then Check volume 0 data is intact

    When Detach volume 0
    And Wait for volume 0 detached
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    Then Check volume 0 data is intact

    And Detach volume 0
    And Wait for volume 0 detached
    And Delete volume 0

Test V2 Snapshot
    [Tags]    coretest
    [Documentation]    Test snapshot operations
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Create volume 0 with    dataEngine=v2
    When Attach volume 0
    And Wait for volume 0 healthy

    And Create snapshot 0 of volume 0

    And Write data 1 to volume 0
    And Create snapshot 1 of volume 0

    And Write data 2 to volume 0
    And Create snapshot 2 of volume 0

    Then Validate snapshot 0 is parent of snapshot 1 in volume 0 snapshot list
    And Validate snapshot 1 is parent of snapshot 2 in volume 0 snapshot list
    And Validate snapshot 2 is parent of volume-head in volume 0 snapshot list

    When Delete snapshot 2 CR of volume 0
    Then Wait for snapshot 2 to not be in volume 0 snapshot list
    And Check volume 0 data is data 2

    When Detach volume 0
    And Wait for volume 0 detached
    And Attach volume 0 in maintenance mode
    And Wait for volume 0 healthy

    And Revert volume 0 to snapshot 1
    And Detach volume 0
    And Wait for volume 0 detached
    And Attach volume 0
    And Wait for volume 0 healthy
    Then Check volume 0 data is data 1
    And Validate snapshot 1 is parent of volume-head in volume 0 snapshot list

    When Delete snapshot 1 CR of volume 0
    And Delete snapshot 0 CR of volume 0

    # delete a snapshot won't mark the snapshot as removed
    # but directly remove it from the snapshot list without purge
    Then Validate snapshot 1 is not in volume 0 snapshot list
    And Validate snapshot 0 is not in volume 0 snapshot list

    And Check volume 0 data is data 1

Degraded Volume Replica Rebuilding
    [Tags]    coretest    replica
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Disable node 2 scheduling
    And Create storageclass longhorn-test with    dataEngine=v2
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 attached and degraded
    And Write 2048 MB data to file data.txt in deployment 0

    FOR    ${i}    IN RANGE    ${LOOP_COUNT}
        When Delete replica of deployment 0 volume on node 0
        And Wait until volume of deployment 0 replica rebuilding completed on node 0
        And Delete replica of deployment 0 volume on node 1
        And Wait until volume of deployment 0 replica rebuilding completed on node 1
        And Wait for volume of deployment 0 attached and degraded
        And Wait for deployment 0 pods stable
        Then Check deployment 0 data in file data.txt is intact
    END

V2 Volume Should Block Trim When Volume Is Degraded
    [Tags]    cluster
    [Documentation]    Issues:
    ...    https://github.com/longhorn/longhorn-tests/pull/2114
    ...    https://github.com/longhorn/longhorn/issues/8430
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Setting auto-salvage is set to true
    And Create storageclass longhorn-test with    dataEngine=v2
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0

    FOR    ${i}    IN RANGE    ${LOOP_COUNT}
        And Keep writing data to pod of deployment 0

        When Restart cluster
        And Wait for longhorn ready
        And Wait for volume of deployment 0 attached and degraded
        Then Trim deployment 0 volume should fail

        When Wait for workloads pods stable
        ...    deployment 0
        And Wait for volume of deployment 0 healthy
        And Check deployment 0 works
        Then Trim deployment 0 volume should pass
    END

V2 Volume Should Cleanup Resources When Instance Manager Is Deleted
    [Tags]    coretest
    [Documentation]    Verify that v2 volumes cleanup resources when their instance manager
    ...                is deleted. And ensure this process does not impact v1 volumes.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/9959

    When Create volume 0 with    dataEngine=v2
    And Create volume 1 with    dataEngine=v2
    And Create volume 2 with    dataEngine=v1
    And Attach volume 0 to node 0
    And Attach volume 1 to node 0
    And Attach volume 2 to node 0
    And Wait for volume 0 healthy
    And Wait for volume 1 healthy
    And Wait for volume 2 healthy
    And Write data to volume 0
    And Write data to volume 1
    And Write data to volume 2

    FOR    ${i}    IN RANGE    ${LOOP_COUNT}
        When Cordon node 0
        And Delete v2 instance manager of volume 0

        Then Assert DM device for volume 0 not exist on node 0
        And Assert DM device for volume 1 not exist on node 0
        And Assert device for volume 0 not exist on node 0
        And Assert device for volume 1 not exist on node 0
        And Assert device for volume 2 does exist on node 0

        When Uncordon node 0
        And Wait for volume 0 healthy
        And Wait for volume 1 healthy
        And Wait for volume 2 healthy

        Then Assert DM device for volume 0 does exist on node 0
        And Assert DM device for volume 1 does exist on node 0
        And Assert device for volume 0 does exist on node 0
        And Assert device for volume 1 does exist on node 0
        And Assert device for volume 2 does exist on node 0
        And Check volume 0 data is intact
        And Check volume 1 data is intact
        And Check volume 2 data is intact
    END

Test V2 Data Engine Selective Activation
    [Tags]    replica
    # create volumes with 2 replicas on node 0 and node 1
    # there is no replica on node 2
    Given Create volume 0 attached to node 0 with 2 replicas excluding node 2    dataEngine=v2
    And Create volume 1 attached to node 0 with 2 replicas excluding node 2    dataEngine=v1

    When Label node 2 with node.longhorn.io/disable-v2-data-engine=true
    Then Check v2 instance manager is not running on node 2
    And Check v1 instance manager is running on node 2

    When Label node 2 with node.longhorn.io/disable-v2-data-engine-
    Then Check v2 instance manager is running on node 2

    When Update volume 0 replica count to 3
    And Wait for volume 0 healthy
    Then Volume 0 should have running replicas on node 2

Test V2 Data Engine Selective Activation During Replica Rebuilding
    [Tags]    replica
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Create volume 0 attached to node 0 with 2 replicas excluding node 2    dataEngine=v2
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0

    When Label node 2 with node.longhorn.io/disable-v2-data-engine=true
    And Delete volume 0 replica on node 0
    And Wait until volume 0 replicas rebuilding completed
    And Delete volume 0 replica on node 1
    And Wait until volume 0 replicas rebuilding completed
    Then Volume 0 should have 0 replicas on node 2
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Test V2 Data Engine Selective Activation With Existing Engine And Replica
    [Tags]    replica
    # create a volume with replicas on node 0 and node 1
    # and attach it to node 2
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Create volume 0 attached to node 2 with 2 replicas excluding node 2    dataEngine=v2

    When Run command and expect output
    ...    kubectl label node ${NODE_0} node.longhorn.io/disable-v2-data-engine=true
    ...    cannot disable v2 data engine

    When Run command and expect output
    ...    kubectl label node ${NODE_2} node.longhorn.io/disable-v2-data-engine=true
    ...    cannot disable v2 data engine

Check Block Device Is Not In Use Before Creating Disk
    [Documentation]    Issue:
    ...    https://github.com/longhorn/longhorn/issues/12179
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    When Create 1 Gi block type device block-device-check on node 0
    And Run command on node    0
    ...    sudo mkfs.xfs ${mount_path}
    And Add block device block-device-check on node 0 should result in unschedulable state
    And Disable disk block-device-check scheduling without ready check on node 0
    And Delete disk block-device-check on node 0

    When Run command on node    0
    ...    sudo wipefs -a ${mount_path}
    And Add block device block-device-check on node 0 should success

Test Default Block Disks Delete And Re-add
    [Tags]    block-disk
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12637
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    # Run at least 3 loops to ensure stability when default block disks
    # are deleted and re-added multiple times
    IF    ${LOOP_COUNT} < 3
        ${loop_count}=    Set Variable    3
    ELSE
        ${loop_count}=    Set Variable    ${LOOP_COUNT}
    END

    FOR    ${i}    IN RANGE    ${loop_count}
        Given Disable default block disks on all worker nodes
        When Delete default block disks on all worker nodes
        Then Add default block disks on all worker nodes
    END
    Given Create volume 0 with    size=2Gi    numberOfReplicas=3    dataEngine=v2
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    When Write data to volume 0
    Then Check volume 0 data is intact

Test V2 Volume Engine Live Switchover
    [Tags]    v2
    [Documentation]    Test v2 volume cross-node initiator and target support with live switchover.
    ...                Verify data integrity is maintained when engine moves across nodes
    ...                while volume and enginefront remain on the original node.
    ...
    ...                Related issue:
    ...                https://github.com/longhorn/longhorn/issues/7124
    ...
    ...                Manual test steps:
    ...                https://github.com/longhorn/longhorn/issues/7124#issuecomment-4349501341
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Create storageclass longhorn-test with    dataEngine=v2
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    ...    args=apk add --no-cache fio && sleep infinity
    ...    node_selector={"kubernetes.io/hostname":"${NODE_0}"}
    And Wait for volume of deployment 0 healthy
    And Wait for workloads pods stable    deployment 0
    And Mark volume monitoring start time for deployment 0

    When Start fio write with crc32c verify in deployment 0
    Then Volume of deployment 0 engine CR and enginefrontend CR should be on same node

    # Test 1: Move engine to node 1
    When Update volume of deployment 0 engineNodeID to node 1
    Then Volume of deployment 0 should be attached to node 0
    And Volume of deployment 0 engine CR should be on node 1
    And Volume of deployment 0 enginefrontend CR should be on node 0
    # Sleep to test I/O stability after engine live switchover
    And Sleep    3 minutes

    # Test 2: Move engine to node 2
    When Update volume of deployment 0 engineNodeID to node 2
    Then Volume of deployment 0 should be attached to node 0
    And Volume of deployment 0 engine CR should be on node 2
    And Volume of deployment 0 enginefrontend CR should be on node 0
    # Sleep to test I/O stability after engine live switchover
    And Sleep    3 minutes

    # Test 3: Move engine back to node 0
    When Update volume of deployment 0 engineNodeID to node 0
    Then Volume of deployment 0 should be attached to node 0
    And Volume of deployment 0 engine CR should be on node 0
    And Volume of deployment 0 enginefrontend CR should be on node 0
    # Sleep to test I/O stability after engine live switchover
    And Sleep    3 minutes

    When Stop fio in deployment 0
    Then Verify fio crc32c data in deployment 0 have no errors
    And Check deployment 0 pods did not restart
    And Volume of deployment 0 should never have detached during test

Test V2 Instance Manager Pod Recreate Loop When Engine Frontend Recovery Blocks GRPC Startup
    [Documentation]    issue: https://github.com/longhorn/longhorn/issues/13185
    ...    Verify instance manager pod can recover from multiple stale enginefrontend.json
    ...    that blocks GRPC startup, preventing pod recreate loop.
    ...
    ...    Test Flow:
    ...    1. Create five v2 volumes
    ...    2. Attach them to node 0
    ...    3. Make node 0 enginefrontend directory immutable
    ...    4. Delete all v2 volumes
    ...    5. Restore directory to mutable
    ...    5. Delete the v2 instance manager on node 0
    ...    6. Verify instance manager on node 0 running well (with 5 stale files)
    ...    7. Create new v2 volume and verify it works
    [Teardown]    Cleanup engine frontend test on node 0
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    FOR    ${i}    IN RANGE    5
        Given Create volume ${i} with    dataEngine=v2
        And Attach volume ${i} to node 0
        And Wait for volume ${i} healthy
    END

    When Make enginefrontend metadata directory immutable on node 0
    FOR    ${i}    IN RANGE    5
        And Detach volume ${i}
        And Wait for volume ${i} detached
        And Delete volume ${i}
        And Wait for volume ${i} deleted
    END

    When Make enginefrontend metadata directory mutable on node 0
    Then Delete v2 instance manager on node 0
    And Wait for node 0 block disk unschedulable
    And Wait for node 0 block disk schedulable

    When Create volume test-vol with    dataEngine=v2
    And Attach volume test-vol to node 0
    And Wait for volume test-vol healthy
    And Write data to volume test-vol
    Then Check volume test-vol data is intact

Test Configuring SPDK Iobuf Small Pool Size
    [Tags]    setting    uninstall
    [Documentation]    Verify that data-engine-iobuf-small-pool-size (dataEngineIobufSmallPoolSize)
    ...    can be configured at Longhorn install time via Helm/manifest, and can be updated
    ...    afterwards, triggering v2 instance manager recreation with the new
    ...    --spdk-iobuf-small-pool-size argument.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/13674
    ...
    ...    Test steps:
    ...    1. Uninstall Longhorn.
    ...    2. Install Longhorn with dataEngineIobufSmallPoolSize set to {"v2":"16384"}.
    ...       For helm, set defaultSettings.dataEngineIobufSmallPoolSize.
    ...       For manifest, append data-engine-iobuf-small-pool-size to default-setting.yaml.
    ...    3. Enable v2 data engine and add block disks.
    ...    4. Verify longhorn-manager pod logs contain
    ...       ".*Creating instance manager pod instance-manager.*with args.* --spdk-iobuf-small-pool-size 16384.*"
    ...    5. Create a v2 workload and write some data.
    ...    6. Update setting data-engine-iobuf-small-pool-size to {"v2":"65536"}.
    ...    7. Scale down the v2 workload to detach the v2 volume.
    ...    8. Wait for v2 instance manager pods to be recreated.
    ...    9. Verify longhorn-manager pod logs contain
    ...       ".*Creating instance manager pod instance-manager.*with args.* --spdk-iobuf-small-pool-size 65536.*"
    ...    10. Scale up the v2 workload to attach the v2 volume.
    ...    11. Check the data integrity.
    ...    12. Write some more data to the workload.
    ...    13. Uninstall and reinstall Longhorn to recover the environment.

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' == 'helm'
        When Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.dataEngineIobufSmallPoolSize = "{\\"v2\\": \\"16384\\"}"' values.yaml
    ELSE
        When Install Longhorn
        ...    custom_cmd=sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}data-engine-iobuf-small-pool-size: '{\\"v2\\":\\"16384\\"}'" longhorn.yaml
    END

    And Wait for longhorn ready
    And Enable v2 data engine and add block disks
    Then Setting data-engine-iobuf-small-pool-size should be {"v2":"16384"}
    And Run command and expect output
    ...    kubectl logs -l app=longhorn-manager -n longhorn-system --tail=-1 --prefix --since=5m
    ...    .*Creating instance manager pod instance-manager.*with args.* --spdk-iobuf-small-pool-size 16384.*

    And Create storageclass longhorn-test with    dataEngine=v2
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Write 128 MB data to file data.txt in deployment 0

    Given Setting data-engine-iobuf-small-pool-size is set to {"v2":"65536"}
    When Scale down deployment 0 to detach volume
    Then Check v2 instance manager pods recreated
    And Run command and expect output
    ...    kubectl logs -l app=longhorn-manager -n longhorn-system --tail=-1 --prefix --since=5m
    ...    .*Creating instance manager pod instance-manager.*with args.* --spdk-iobuf-small-pool-size 65536.*

    And Scale up deployment 0 to attach volume
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact
    And Write 128 MB data to file data2.txt in deployment 0
    And Check deployment 0 data in file data2.txt is intact

    And Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed
    And Install Longhorn
    And Wait for longhorn ready

V2 Replica Migration Should Not Cause IO Stall
    [Documentation]    issue: https://github.com/longhorn/longhorn/issues/13309
    ...    Test steps:
    ...    1. Create v2 SC with dataLocality: best-effort, numberOfReplicas: 2
    ...    2. Create deployment using the volume, running an fsync writer logging per-write timing
    ...    3. Cordon volume attached node
    ...    4. Delete replica on volume attached node
    ...    5. Wait for volume healthy
    ...    6. Check no IO stall observed (max latency < 3 sec)
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Create storageclass longhorn-test with
    ...    dataEngine=v2
    ...    dataLocality=best-effort
    ...    numberOfReplicas=2
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy

    When Start fsync writer on deployment 0
    And Cordon deployment 0 volume node
    Then Delete replica of deployment 0 volume on volume node
    And Wait for volume of deployment 0 attached and degraded
    And Wait for volume of deployment 0 healthy
    And Assert no IO stall on deployment 0 greater than 3 seconds

Test CPU Manager Policy And Data Engine Number Of CPU Cores
    [Documentation]    Verify that Longhorn v2 data engine respects the Kubernetes CPU manager policy.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/13248
    ...
    ...                When the cluster CPU manager policy is `none` (default):
    ...                - Setting data-engine-number-of-cpu-cores must be rejected.
    ...                - data-engine-cpu-mask (e.g. 0x3) is accepted and spdk_tgt honours it.
    ...                - /proc/self/status Cpus_allowed_list is unrestricted (a range like 0-N).
    ...
    ...                When the cluster CPU manager policy is `static`:
    ...                - data-engine-number-of-cpu-cores can be set to 1.
    ...                - spdk_tgt no longer shows the explicit cpu-mask 0x3.
    ...                - Cpus_allowed_list becomes a single CPU index (not a range).
    ...
    ...                When reverting back to `none` policy:
    ...                - v2 instance manager pods should not unexpectedly restart.
    ...                - The v2 deployment should remain healthy.
    ...                - data-engine-number-of-cpu-cores persists and still takes effect after
    ...                  v2 data engine disable/re-enable cycle.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only runs on v2 data engine
    END

    # --- Phase 1: cpu-manager-policy=none (default) ---

    # Step 2: data-engine-number-of-cpu-cores must be rejected when policy is none
    Then Set setting data-engine-number-of-cpu-cores to 1 will fail

    # Step 3: data-engine-cpu-mask is accepted
    And Setting data-engine-cpu-mask is set to 0x3

    # Step 4 & 5: check spdk_tgt cpu-mask and Cpus_allowed_list via a v2 instance manager pod
    ${im_pod} =    Get v2 instance manager pod name on node 0

    # Step 4: spdk_tgt should be started with the cpu-mask 0x3
    And Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and wait for output
    ...    pgrep -af ^spdk_tgt
    ...    0x3

    # Step 5: Cpus_allowed_list should be unrestricted (range like 0-N) since cpu-manager-policy=none
    And Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and wait for output
    ...    awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status
    ...    ^[0-9]+-[0-9]+$

    # --- Phase 2: switch cluster to cpu-manager-policy=static ---

    # Step 6: SSH into each worker node and set cpu-manager-policy=static, then restart the agent
    When Set cpu-manager-policy to static on all worker nodes

    # Step 7: Wait for the Kubernetes cluster to recover
    Then Wait for k8s cluster ready

    # Step 8: Wait for Longhorn to be fully operational again
    And Wait for longhorn ready

    # Step 9: Now data-engine-number-of-cpu-cores can be set to 1
    And Setting data-engine-number-of-cpu-cores is set to 1

    # Step 10: Wait for the v2 instance managers to restart after the setting change
    And Wait for v2 instance manager pods restarted

    # Step 11 & 12: re-resolve the pod name after the restart, then check cpu pinning
    ${im_pod} =    Get v2 instance manager pod name on node 0

    # Step 11: spdk_tgt should no longer carry the explicit 0x3 cpu-mask
    Then Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and not expect output
    ...    pgrep -af ^spdk_tgt
    ...    0x3

    # Step 12: Cpus_allowed_list should now be a single CPU index (not a range, not a list)
    # because data-engine-number-of-cpu-cores=1 pins the process to exactly one CPU
    And Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and not expect output
    ...    awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status
    ...    ^[0-9]+-[0-9]+$
    # Also verify it is not a comma-separated list of CPUs (e.g. 1,3 or 0,1)
    And Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and not expect output
    ...    awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status
    ...    ^[0-9]+(,[0-9]+)+$

    # Step 13: v2 workload I/O must still work correctly
    And Create storageclass longhorn-test with    dataEngine=v2
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    Then Check deployment 0 works

    # --- Phase 3: revert cluster to cpu-manager-policy=none ---

    # Step 14: Revert cpu-manager-policy to none on all worker nodes
    When Set cpu-manager-policy to none on all worker nodes

    # Step 15: Wait for k8s cluster and longhorn ready
    # v2 instance manager pods should not have unexpected restarts after the policy revert
    Then Wait for k8s cluster ready
    And Wait for longhorn ready
    And Check instance manager pods of data engine v2 did not restart

    # Step 16: Check the v2 deployment still works after policy revert
    And Check deployment 0 works

    # Step 17: Check data-engine-number-of-cpu-cores still takes effect
    ${im_pod} =    Get v2 instance manager pod name on node 0
    Then Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and not expect output
    ...    pgrep -af ^spdk_tgt
    ...    0x3
    And Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and not expect output
    ...    awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status
    ...    ^[0-9]+-[0-9]+$
    And Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and not expect output
    ...    awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status
    ...    ^[0-9]+(,[0-9]+)+$

    # Step 18: Delete the v2 deployment, block disks and disable v2 data engine
    When Delete deployment 0
    And Delete persistentvolumeclaim 0
    And Disable default block disks on all worker nodes
    And Delete default block disks on all worker nodes
    And Setting v2-data-engine is set to false

    # Step 19: Re-enable v2 data engine, add block disks back, and create a new v2 deployment
    And Enable v2 data engine and add block disks
    And Wait for longhorn ready
    And Create persistentvolumeclaim 1    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 1 with persistentvolumeclaim 1
    And Wait for volume of deployment 1 healthy

    # Step 20: Check the deployment works
    Then Check deployment 1 works

    # Step 21: Check data-engine-number-of-cpu-cores still takes effect after disable/re-enable cycle
    ${im_pod} =    Get v2 instance manager pod name on node 0
    Then Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and not expect output
    ...    pgrep -af ^spdk_tgt
    ...    0x3
    # Because cpu-manager-policy is no longer static,
    # it will not pin the CPU for the instance manager pod even though
    # the setting data-engine-number-of-cpu-cores is set to a positive value.
    # Therefore, the Cpus_allowed_list will remain 0-3.
    # ref: https://github.com/longhorn/longhorn/issues/13248#issuecomment-4888635428
    And Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and wait for output
    ...    awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status
    ...    ^[0-9]+-[0-9]+$

Test V2 Block Disk Recovery After Interrupted Provisioning
    [Tags]    node-disk-mgmt
    [Documentation]    Regression for longhorn/longhorn#13893.
    ...    A disk creation interrupted after the device was bound leaves the NVMe device
    ...    on vfio-pci and records neither diskDriver, diskPath nor diskUUID. Removing and
    ...    re-adding the disk must still recover it instead of keeping it Ready=False and
    ...    Schedulable=False with "unsupported disk driver vfio-pci for disk path".
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END
    Skip test if disk path ${DISK_PATH} is not a PCI BDF

    Given Disable disk ${DEFAULT_BLOCK_DISK_NAME} scheduling without ready check on node 0
    And Delete disk ${DEFAULT_BLOCK_DISK_NAME} on node 0
    And Wait for device ${DISK_PATH} on node 0 released from userspace driver

    # Simulate a provisioning that failed after binding the device.
    When Bind device ${DISK_PATH} on node 0 to userspace driver
    And Add block disk ${DEFAULT_BLOCK_DISK_NAME} to node 0 with path ${DISK_PATH}
    Then Wait for disk ${DEFAULT_BLOCK_DISK_NAME} on node 0 schedulable

    # Unprovisioning must hand the device back so that it can be provisioned again.
    When Disable disk ${DEFAULT_BLOCK_DISK_NAME} scheduling without ready check on node 0
    And Delete disk ${DEFAULT_BLOCK_DISK_NAME} on node 0
    Then Wait for device ${DISK_PATH} on node 0 released from userspace driver

    When Add block disk ${DEFAULT_BLOCK_DISK_NAME} to node 0 with path ${DISK_PATH}
    Then Wait for disk ${DEFAULT_BLOCK_DISK_NAME} on node 0 schedulable
    And Create volume 0 with    dataEngine=v2
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    And Check volume 0 data is intact

Test V2 Block Disk Health Data Collection For By-Id Symlink Path
    [Documentation]    Verify that health data is collected for a v2 block disk (AIO driver)
    ...    whose path is a /dev/disk/by-id/... symlink, instead of failing to resolve the
    ...    symlink because the container lacks a /dev/disk directory in its own mount namespace.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/12910
    ...
    ...    Manual test steps:
    ...    1. Check /dev/disk/by-id/ device path on the node.
    ...    2. Add a v2 block disk using the /dev/disk/by-id/... device path.
    ...    3. Verify node.status.diskStatus[*].healthData is populated for the disk
    ...       with healthStatus PASSED and other SMART/NVMe attributes.
    ...    4. Create a volume on the disk, write and verify data integrity.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    ${by_id_path} =    Get by-id device path for ${DISK_PATH} on node 0
    IF    "${by_id_path}" == "${EMPTY}"
        Skip    No /dev/disk/by-id symlink found for ${DISK_PATH} on node 0
    END

    Given Disable disk ${DEFAULT_BLOCK_DISK_NAME} scheduling on node 0
    And Delete disk ${DEFAULT_BLOCK_DISK_NAME} on node 0

    TRY
        When Add block disk block-disk-byid to node 0 with path ${by_id_path}
        Then Wait for disk block-disk-byid on node 0 schedulable
        And Run command and wait for output
        ...    kubectl get nodes.longhorn.io ${NODE_0} -n ${LONGHORN_NAMESPACE} -o jsonpath={.status.diskStatus.block-disk-byid.healthData}
        ...    healthStatus

        And Run command and wait for output
        ...    kubectl get nodes.longhorn.io ${NODE_0} -n ${LONGHORN_NAMESPACE} -o jsonpath={.status.diskStatus.block-disk-byid.healthData.block-disk-byid.healthStatus}
        ...    PASSED

        # randomly check some health data fields are present
        And Run command and expect output
        ...    kubectl get nodes.longhorn.io ${NODE_0} -n ${LONGHORN_NAMESPACE} -o jsonpath={.status.diskStatus.block-disk-byid.healthData.block-disk-byid.attributes[*].name}
        ...    MediaErrors
        And Run command and expect output
        ...    kubectl get nodes.longhorn.io ${NODE_0} -n ${LONGHORN_NAMESPACE} -o jsonpath={.status.diskStatus.block-disk-byid.healthData.block-disk-byid.attributes[*].name}
        ...    PercentageUsed

        And Create volume 0 with    dataEngine=v2
        And Attach volume 0 to node 0
        And Wait for volume 0 healthy
        And Write data to volume 0
        Then Check volume 0 data is intact
        And Detach volume 0
        And Wait for volume 0 detached
        And Delete volume 0
    FINALLY
        # restore the default block disk with the original device path for teardown
        And Disable disk block-disk-byid scheduling on node 0
        And Delete disk block-disk-byid on node 0
        And Add block disk ${DEFAULT_BLOCK_DISK_NAME} to node 0 with path ${DISK_PATH}
        And Wait for disk ${DEFAULT_BLOCK_DISK_NAME} on node 0 schedulable
    END

Test Create Default Disk On Labeled Nodes With V2 Data Engine
    [Tags]    setting    uninstall    block-disk
    [Documentation]    Verify that labeling and annotating a node with
    ...    node.longhorn.io/create-default-disk=config and
    ...    node.longhorn.io/default-disks-config allows Longhorn to create a
    ...    default v2 block disk on that node automatically when
    ...    createDefaultDiskLabeledNodes and v2DataEngine are enabled at
    ...    install time.
    ...
    ...    Manual test steps:
    ...    1. Label each worker node with
    ...       node.longhorn.io/create-default-disk=config
    ...    2. Annotate each worker node with
    ...       node.longhorn.io/default-disks-config='[{"name":"block-disk","path":"<disk-path>","diskType":"block","allowScheduling":true}]'
    ...    3. Install Longhorn with defaultSettings.createDefaultDiskLabeledNodes=true
    ...       and defaultSettings.v2DataEngine=true
    ...    4. Verify a default disk named block-disk with path "<disk-path> and
    ...       diskType block is created on each node
    ...    5. Create a v2 volume, write data and verify data integrity
    ...    6. Uninstall and reinstall Longhorn to recover the default environment

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    FOR    ${node_name}    IN    ${NODE_0}    ${NODE_1}    ${NODE_2}
        Run command
        ...    kubectl label node ${node_name} node.longhorn.io/create-default-disk=config --overwrite
        Run command
        ...    kubectl annotate node ${node_name} node.longhorn.io/default-disks-config='[{"name":"block-disk","path":"${DISK_PATH}","diskType":"block","allowScheduling":true}]' --overwrite
    END

    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' == 'helm'
        When Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.createDefaultDiskLabeledNodes = true | .defaultSettings.v2DataEngine = true' values.yaml
    ELSE
        When Install Longhorn
        ...    custom_cmd=sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}create-default-disk-labeled-nodes: true\\n${SPACE * 4}v2-data-engine: true" longhorn.yaml
    END

    Then Wait for longhorn ready

    FOR    ${node_name}    IN    ${NODE_0}    ${NODE_1}    ${NODE_2}
        Run command and wait for output
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o yaml
        ...    block-disk:
        Run command and wait for output
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o yaml
        ...    path: ${DISK_PATH}
        Run command and wait for output
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o yaml
        ...    diskType: block
    END

    Given Create volume 0 with    dataEngine=v2
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    When Write data to volume 0
    Then Check volume 0 data is intact
    And Detach volume 0
    And Wait for volume 0 detached
    And Delete volume 0

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed
    And Install Longhorn
    And Wait for longhorn ready

Test NVMe TCP IO Queue Count
    [Documentation]    https://github.com/longhorn/longhorn/issues/13706
    ...
    ...                Test Setup:
    ...                    Create a v2 StorageClass, PVC, and Deployment; wait for the volume to be healthy.
    ...
    ...                Step 1 - Record kernel-default queue count:
    ...                    Read /sys/class/nvme/<ctrl>/queue_count from the volume's instance-manager pod.
    ...                    Set default-nvme-tcp-nr-io-queues to {"v2":"0"} before the volume is attached
    ...                    (the setting default is {"v2":"2"} since longhorn/longhorn#14707), then read
    ...                    /sys/class/nvme/<ctrl>/queue_count from the volume's instance-manager pod.
    ...
    ...                Step 2 - Global setting:
    ...                    Set default-nvme-tcp-nr-io-queues to {"v2":"2"}, detach and reattach the volume,
    ...                    verify queue_count is 3 (2 I/O + 1 admin), and write data.
    ...
    ...                Step 3 - StorageClass per-volume override:
    ...                    Create a StorageClass with nvmeTcpNrIoQueues=4, provision a new volume,
    ...                    verify Volume.spec.nvmeTcpNrIoQueues is 4 and queue_count is 5, and write data.
    ...
    ...                Step 4 - Volume spec per-volume override:
    ...                    Set Volume.spec.nvmeTcpNrIoQueues to 3, detach/reattach, verify queue_count is 4.
    ...                    Reset to 0, detach/reattach, verify queue_count falls back to the global setting of 3.
    ...
    ...                Step 5 - Validation:
    ...                    Verify that nvmeTcpNrIoQueues values 129 and -1 are rejected by the API.
    ...
    ...                Step 6 - Persistence across instance-manager restart:
    ...                    Set nvmeTcpNrIoQueues=3, detach and reattach the volume, verify queue_count is 4,
    ...                    delete the instance-manager pod, wait for recovery, and verify queue_count is still 4.
    ...
    ...                Step 7 - Maintenance attach:
    ...                    Detach, attach in maintenance mode, enable the frontend,
    ...                    and verify queue_count matches the configured value of 4.
    ...
    ...                Step 8 - Restore kernel default:
    ...                    Reset default-nvme-tcp-nr-io-queues to {"v2":"0"}, detach and reattach deployment 0
    ...                    (spec never changed from 0), and verify queue_count matches the default recorded in Step 1.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates on v2 data engine
    END

    Given Setting default-nvme-tcp-nr-io-queues is set to {"v2":"0"}
    And Create storageclass longhorn-test with    dataEngine=v2
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy

    # Step 1: Record the kernel-default NVMe-TCP queue count
    ${default_queue_count} =    Get NVMe queue count of deployment 0 volume
    Log    Default NVMe queue count: ${default_queue_count}

    # Step 2: Verify the global NVMe-TCP I/O queue count setting
    When Setting default-nvme-tcp-nr-io-queues is set to {"v2":"2"}
    And Scale down deployment 0 to detach volume
    And Wait for volume of deployment 0 detached
    And Scale up deployment 0 to attach volume
    And Wait for volume of deployment 0 healthy
    # extra one queue for admin queue
    And Wait for NVMe queue count of deployment 0 volume to be 3
    And Write 100 MB data to file data.txt in deployment 0
    And Check deployment 0 data in file data.txt is intact

    # Step 3: Verify per-volume override through StorageClass
    When Create storageclass longhorn-test-4q with    dataEngine=v2    nvmeTcpNrIoQueues=4
    And Create persistentvolumeclaim 1    volume_type=RWO    sc_name=longhorn-test-4q
    And Create deployment 1 with persistentvolumeclaim 1
    And Wait for volume of deployment 1 healthy
    And Validate volume spec nvmeTcpNrIoQueues of deployment 1 is 4
    And Wait for NVMe queue count of deployment 1 volume to be 5
    And Write 100 MB data to file data.txt in deployment 1
    And Check deployment 1 data in file data.txt is intact

    # Step 4: Verify per-volume override on an existing volume
    When Update volume spec nvmeTcpNrIoQueues of deployment 1 to 3
    And Scale down deployment 1 to detach volume
    And Wait for volume of deployment 1 detached
    And Scale up deployment 1 to attach volume
    And Wait for volume of deployment 1 healthy
    And Wait for NVMe queue count of deployment 1 volume to be 4

    When Update volume spec nvmeTcpNrIoQueues of deployment 1 to 0
    And Scale down deployment 1 to detach volume
    And Wait for volume of deployment 1 detached
    And Scale up deployment 1 to attach volume
    And Wait for volume of deployment 1 healthy
    And Wait for NVMe queue count of deployment 1 volume to be 3

    # Step 5: Verify NVMe-TCP I/O queue count validation
    Run Keyword And Expect Error    *    Update volume spec nvmeTcpNrIoQueues of deployment 1 to 129
    Run Keyword And Expect Error    *    Update volume spec nvmeTcpNrIoQueues of deployment 1 to -1

    # Step 6: Verify queue count persists across instance-manager restart
    When Update volume spec nvmeTcpNrIoQueues of deployment 1 to 3
    And Scale down deployment 1 to detach volume
    And Wait for volume of deployment 1 detached
    And Scale up deployment 1 to attach volume
    And Wait for volume of deployment 1 healthy
    And Wait for NVMe queue count of deployment 1 volume to be 4
    And Delete v2 instance manager of deployment 1 volume
    And Wait for volume of deployment 1 degraded
    And Wait for volume of deployment 1 healthy
    And Wait for NVMe queue count of deployment 1 volume to be 4

    # Step 7: Verify queue count for maintenance attach
    When Scale down deployment 1 to detach volume
    And Wait for volume of deployment 1 detached
    And Attach deployment 1 volume in maintenance mode
    And Wait for volume of deployment 1 healthy
    And Enable frontend of deployment 1 volume
    And Wait for volume of deployment 1 healthy
    And Wait for NVMe queue count of deployment 1 volume to be 4
    And Detach deployment 1 volume
    And Wait for volume of deployment 1 detached

    # Step 8: Verify kernel-default queue count is restored
    When Setting default-nvme-tcp-nr-io-queues is set to {"v2":"0"}
    And Scale down deployment 0 to detach volume
    And Wait for volume of deployment 0 detached
    And Scale up deployment 0 to attach volume
    And Wait for volume of deployment 0 healthy
    And Wait for NVMe queue count of deployment 0 volume to be ${default_queue_count}

Test V2 Sharded Volume Storageclass Webhook Rejects Invalid Data Layout Parameters
    [Documentation]    Verify that the Longhorn webhook rejects a StorageClass with
    ...    malformed dataLayout parameters and reports Invalid errors only for the
    ...    parameters that are actually incorrectly formatted.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/13792
    ...
    ...    Manual test steps:
    ...    Create a storageClass with:
    ...      type: "sharded" (should be dataLayout.type)
    ...      dataLayout.dataChunks: "2" (correct format)
    ...      parityChunks: "1" (should be dataLayout.parityChunks)
    ...      stripSizeKB: "64" (should be dataLayout.stripSizeKB)
    ...      dataLayout.random: "foo" (unknown dataLayout key)
    ...    The creation should fail, with the webhook reporting Invalid errors for
    ...    type, parityChunks, stripSizeKB and dataLayout.random, but not for
    ...    dataLayout.dataChunks or dataEngine.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    ${yaml}=    Catenate    SEPARATOR=\n
    ...    apiVersion: storage.k8s.io/v1
    ...    kind: StorageClass
    ...    metadata:
    ...    ${SPACE * 2}name: longhorn-v2-sharded-invalid
    ...    ${SPACE * 2}labels:
    ...    ${SPACE * 4}test.longhorn.io: e2e
    ...    provisioner: driver.longhorn.io
    ...    allowVolumeExpansion: true
    ...    reclaimPolicy: Delete
    ...    volumeBindingMode: Immediate
    ...    parameters:
    ...    ${SPACE * 2}dataEngine: "v2"
    ...    ${SPACE * 2}type: "sharded"
    ...    ${SPACE * 2}dataLayout.dataChunks: "2"
    ...    ${SPACE * 2}parityChunks: "1"
    ...    ${SPACE * 2}stripSizeKB: "64"
    ...    ${SPACE * 2}dataLayout.random: "foo"

    Create File    /tmp/longhorn-v2-sharded-invalid.yaml    ${yaml}

    Run Keyword And Expect Error    *Invalid value*    Run command    kubectl apply -f /tmp/longhorn-v2-sharded-invalid.yaml
    Remove File    /tmp/longhorn-v2-sharded-invalid.yaml

Test V2 Sharded Volume Concurrent Writes And Deletion
    [Tags]    sharding
    [Documentation]    https://github.com/longhorn/longhorn/issues/13789
    ...
    ...    1. Set data-engine-iobuf-large-pool-size to {"v2":"2048"} and restart v2 instance managers.
    ...    2. Create a 30 GiB v2 EC volume with 2 data chunks, 1 parity chunk and 64 KiB strips.
    ...    3. Attach it to a pod as a raw block device.
    ...    4. Run ten 30-second fio sequential-write rounds with 4 concurrent jobs,
    ...       1 MiB blocks and queue depth 32 per job.
    ...    5. Verify every fio run succeeds and the pod and volume can be deleted.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    ${dataLayout} =    Create Dictionary
    ...    type=sharded
    ...    mode=erasureCoding
    ...    dataChunks=2
    ...    parityChunks=1
    ...    stripSizeKB=64
    ${pod_name} =    Generate Name With Suffix    pod    0

    Given Setting data-engine-iobuf-large-pool-size is set to {"v2":"2048"}
    And Check v2 instance manager pods recreated
    And Wait for Longhorn components all running

    When Create volume 0 with
    ...    size=30Gi
    ...    dataEngine=v2
    ...    numberOfReplicas=1
    ...    dataLayout=${dataLayout}
    And Create persistentvolume for volume 0    volumeMode=Block
    And Create persistentvolumeclaim for volume 0    volumeMode=Block
    And Create pod 0 using volume 0
    ...    block_volume=${True}
    ...    image=alpine:3.22
    ...    args=apk add --no-cache fio && sleep infinity
    And Wait for pod 0 running
    And Wait for volume 0 healthy
    Then Assert block device size in pod 0 is 30Gi

    When Run command and wait for output
    ...    kubectl exec -n default ${pod_name} -- fio --version
    ...    fio-
    FOR    ${i}    IN RANGE    10
        And Run command
        ...    kubectl exec -n default ${pod_name} -- fio --name=ec-write --filename=/dev/longhorn/longhorn-testblk --direct=1 --ioengine=libaio --rw=write --bs=1M --iodepth=32 --numjobs=4 --runtime=30 --time_based --group_reporting
    END

    When Delete pod 0
    Then Wait for pod ${pod_name} deleted
    And Delete volume 0
    And Wait for volume 0 deleted

Test V2 Sharded Volume CR Lifecycle Attach Snapshot And Revert
    [Documentation]    Verify a v2 sharded (erasure coding) Volume CR can be created
    ...    directly, statically bound to a pod via PV/PVC, attached, and that
    ...    snapshot/revert works as expected.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/1061
    ...
    ...    Manual test steps:
    ...    1. Create a sharded volume (dataLayout type=sharded, mode=erasureCoding).
    ...    2. Create PV and PVC for the volume.
    ...    3. Volume CR should be created and detached; ShardGroup CR healthy;
    ...       Shard CRs normal; Engine CR stopped.
    ...    4. Attach the volume via a pod; volume becomes attached/healthy;
    ...       data can be written and read; data survives pod recreation
    ...       (detach/reattach).
    ...    5. Create a snapshot, overwrite the data, revert to the snapshot, and
    ...       verify the original data is restored.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    ${dataLayout} =    Create Dictionary
    ...    type=sharded
    ...    mode=erasureCoding
    ...    dataChunks=2
    ...    parityChunks=1
    ...    stripSizeKB=64

    ${volume_name} =    Generate Name With Suffix    volume    0

    Given Create volume 0 with
    ...    dataEngine=v2
    ...    size=1Gi
    ...    numberOfReplicas=1
    ...    dataLocality=disabled
    ...    dataLayout=${dataLayout}
    And Wait for volume 0 to be created
    And Wait for volume 0 detached

    Then Run command and wait for output
    ...    kubectl get shardgroups.longhorn.io -n ${LONGHORN_NAMESPACE} ${volume_name} -o jsonpath={.status.state}
    ...    healthy
    And Run command and wait for output
    ...    kubectl get shards.longhorn.io -n ${LONGHORN_NAMESPACE} -l longhornvolume=${volume_name} -o jsonpath={.items[*].status.state}
    ...    normal
    And Run command and wait for output
    ...    kubectl get engines.longhorn.io -n ${LONGHORN_NAMESPACE} -l longhornvolume=${volume_name} -o jsonpath={.items[*].status.currentState}
    ...    stopped

    When Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    And Wait for volume 0 healthy

    And Write 100 MB data to file data.txt in pod 0
    And Record file data.txt checksum in pod 0 as checksum data
    Then Check pod 0 file data.txt checksum matches checksum data

    # delete the pod to detach the volume, then recreate the pod to reattach it
    When Delete pod 0
    And Wait for volume 0 detached
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    And Wait for volume 0 healthy

    # snapshot, overwrite data, then revert and verify the original data is restored
    Then Create snapshot 0 of volume 0
    And Write 100 MB data to file data.txt in pod 0
    And Delete pod 0
    And Wait for volume 0 detached
    And Attach volume 0 in maintenance mode
    And Wait for volume 0 healthy
    And Revert volume 0 to snapshot 0
    And Detach volume 0
    And Wait for volume 0 detached
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    And Wait for volume 0 healthy
    Then Check pod 0 file data.txt checksum matches checksum data

Test V2 Sharded Volume Dynamic Provisioning With Expansion
    [Documentation]    Verify a v2 sharded (erasure coding) volume can be
    ...    dynamically provisioned via a StorageClass, attached, and expanded
    ...    while preserving data integrity.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/1061
    ...
    ...    Manual test steps:
    ...    1. Create a StorageClass with dataLayout parameters for erasure coding.
    ...    2. Create a PVC and attach it via a workload pod.
    ...    3. Write data, record the volume size.
    ...    4. Expand the PVC and verify the volume/filesystem is expanded.
    ...    5. Verify data written before expansion is intact and new data can be
    ...       written and read after expansion.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    ${dataLayout} =    Create Dictionary
    ...    type=sharded
    ...    mode=erasureCoding
    ...    dataChunks=2
    ...    parityChunks=1
    ...    stripSizeKB=64

    Given Create storageclass longhorn-test with
    ...    dataEngine=v2
    ...    numberOfReplicas=1
    ...    dataLocality=disabled
    ...    fsType=ext4
    ...    dataLayout=${dataLayout}
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test    storage_size=1Gi
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Write 100 MB data to file data.txt in deployment 0
    Then Check deployment 0 data in file data.txt is intact

    When Expand persistentvolumeclaim 0 size to 2Gi
    And Wait for volume of persistentvolumeclaim 0 size to be 2Gi
    And Wait for deployment 0 volume size expanded
    Then Check deployment 0 data in file data.txt is intact

    # write at least 1.5Gi of data (more than the original 1Gi size) to verify
    # the volume can actually hold data beyond its pre-expansion capacity
    When Write 1536 MB data to file data-after-expansion.txt in deployment 0

Test V2 Sharded Volume Repeated Create And Attach
    [Documentation]    Verify a new v2 sharded volume attaches and becomes healthy every time,
    ...    with no shard failing on the way. A failed shard can recover before the volume
    ...    is healthy, so the case watches the shards during the attach, and repeats it.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14853
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    ${dataLayout} =    Create Dictionary
    ...    type=sharded
    ...    mode=erasureCoding
    ...    dataChunks=2
    ...    parityChunks=1
    ...    stripSizeKB=64

    FOR    ${i}    IN RANGE    30
        Given Create volume 0 with
        ...    dataEngine=v2
        ...    size=1Gi
        ...    numberOfReplicas=1
        ...    dataLayout=${dataLayout}
        When Start watching volume 0 shards
        And Attach volume 0 to node 0
        Then Wait for volume 0 healthy
        And Volume 0 shards should not have failed
        And Detach volume 0 from attached node
        And Wait for volume 0 detached
        And Delete volume 0
        And Wait for volume 0 deleted
    END

Test V2 Data Engine Disable Uninstall And Reinstall Longhorn
    [Tags]    uninstall    block-disk
    [Documentation]    Verify Longhorn with block disks can be uninstalled after disabling v2 data engine,
    ...    reinstalled, and v2 volumes work again after re-enabling v2 data engine.
    ...
    ...    Test steps:
    ...    1. Disable v2 data engine.
    ...    2. Uninstall Longhorn.
    ...    3. Reinstall Longhorn, wait for Longhorn ready, enable v2 data engine and add block disks.
    ...    4. Create and attach a v2 volume, write data and check data integrity.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    Given Setting v2-data-engine is set to false
    When Setting deleting-confirmation-flag is set to true
    Then Uninstall Longhorn
    And Check all Longhorn CRD removed

    When Install Longhorn
    And Wait for longhorn ready
    Then Enable v2 data engine and add block disks
    And Create volume 0 with    dataEngine=v2
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    And Check volume 0 data is intact

Test V2 Volume Reattach With Stale Mount
    [Tags]    volume    attach-detach
    [Documentation]    Verify a reattached v2 volume remains attached after a stale filesystem is unmounted.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/13314
    ...
    ...    1. Attach the volume, create a filesystem, mount it, and write data.
    ...    2. Detach without unmounting, then reattach to the same node.
    ...    3. Unmount the stale filesystem.
    ...    4. Confirm the volume is attached to the same node, then stays attached for 60 seconds.
    ...    5. Remount the reattached device and verify filesystem data integrity.
    [Teardown]    Cleanup mounted volume test
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates the v2 data engine
    END

    Given Create volume 0 with    dataEngine=v2
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    Set Test Variable    ${mounted_volume_id}    0
    Set Test Variable    ${mounted_node_id}    0
    And Format filesystem of volume 0 on node 0
    And Mount volume 0 on node 0
    And Write filesystem data to volume 0 on node 0

    When Detach volume 0 from node 0
    And Wait for volume 0 detached
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Unmount volume 0 on node 0

    Then Volume 0 should be attached to node 0
    And Assert volume 0 remains attached for at least 60 seconds
    And Mount volume 0 on node 0
    And Check volume 0 filesystem data on node 0 is intact

Test V2 Instance Manager Does Not Use Hugepages Of Other Pods
    [Documentation]    Verify the v2 instance manager spdk_tgt only allocates hugepages from its own
    ...    hugetlbfs mount and not from the hugepages emptyDir of another pod, which is also visible
    ...    through the /host mount, and that such a pod can still be deleted.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14340
    ...
    ...    Test steps:
    ...    1. Create a single-node environment: delete the block disks, disable v2 data engine
    ...       and disable v2 on node 1 and node 2.
    ...    2. Allocate enough 2Mi hugepages (1100) on node 0 for the v2 instance manager and the
    ...       dummy pod, then restart kubelet to pick up the new allocatable.
    ...    3. Create the dummy pod hugepage-holder with a HugePages-2Mi emptyDir on node 0,
    ...       before any v2 instance manager starts.
    ...    4. Enable v2 data engine and wait until the v2 instance manager pod is running.
    ...    5. Check spdk_tgt maps its hugepage files from the instance manager's own /hugepages.
    ...    6. Add a block disk to node 0, create and attach a single-replica v2 volume and test read/write.
    ...    7. Delete hugepage-holder.
    ...    8. Recover the environment.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validate on v2 data engine
    END

    TRY
        # Step 1: single-node environment without block disks and v2 data engine
        Given Disable default block disks on all worker nodes
        And Delete default block disks on all worker nodes
        And Setting v2-data-engine is set to false
        And Label node 1 with node.longhorn.io/disable-v2-data-engine=true
        And Label node 2 with node.longhorn.io/disable-v2-data-engine=true

        # Step 2: allocate enough 2Mi hugepages
        ${command} =    Catenate    SEPARATOR=${SPACE}
        ...    "sudo sed -i 's/^vm.nr_hugepages.*/vm.nr_hugepages=1100/' /etc/sysctl.conf &&
        ...    sudo sysctl -p && grep HugePages_Total /proc/meminfo"
        SSH into node 0 and run command and wait for output
        ...    ${command}
        ...    HugePages_Total:\\s+1100
        When Restart kubelet on node 0
        And Wait for k8s cluster ready

        # Step 3: create the dummy pod holding a HugePages-2Mi emptyDir before any v2 instance manager starts
        When Run command
        ...    sed 's/NODE_NAME/${NODE_0}/' ./templates/workload/hugepage_holder.yaml | kubectl apply -f -
        Then Wait for pod hugepage-holder running

        # Step 4: enable v2 data engine and wait for the v2 instance manager pod running
        When Setting v2-data-engine is set to true
        Then Check v2 instance manager is running on node 0

        # Step 5: spdk_tgt must map its hugepage files from its own /hugepages mount,
        # not from the emptyDir of hugepage-holder visible through /host
        ${im_pod} =    Get v2 instance manager pod name on node 0
        Then Run command in pod ${LONGHORN_NAMESPACE}/${im_pod} and wait for output
        ...    grep hugepages /proc/$(pgrep -f ^spdk_tgt | head -1)/maps | awk '{print $6}' | sed 's/map_[0-9]*//' | sort | uniq -c
        ...    ${SPACE}/hugepages/

        # Step 6: add a block disk to node 0, create a single-replica v2 volume and test read/write
        When Add block disk ${DEFAULT_BLOCK_DISK_NAME} to node 0 with path ${DISK_PATH}
        And Create volume 0 with    size=2Gi    numberOfReplicas=1    dataEngine=v2
        And Attach volume 0 to node 0
        And Wait for volume 0 healthy
        And Write data to volume 0
        Then Check volume 0 data is intact

        # Step 7: delete hugepage-holder, it wouldn't be stuck in Terminating
        And Run command    kubectl delete pod hugepage-holder -n default --timeout=180s
    FINALLY
        # Step 8: recover the environment
        And Delete volume 0
        And Disable default block disk on node 0
        And Delete default block disk on node 0
        And Setting v2-data-engine is set to false
        ${command} =    Catenate    SEPARATOR=${SPACE}
        ...    "sudo sed -i 's/^vm.nr_hugepages.*/vm.nr_hugepages=1024/' /etc/sysctl.conf &&
        ...    sudo sysctl -p && grep HugePages_Total /proc/meminfo"
        And SSH into node 0 and run command    ${command}
        And Restart kubelet on node 0
        And Wait for k8s cluster ready
    END

Test V2 Volume Reattach With Deferred Remove DM Device
    [Tags]    volume    attach-detach
    [Documentation]    Verify the volume returns to healthy after reusing a dm device marked for deferred removal.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/13314
    ...
    ...    1. Attach a v2 volume, create a filesystem, mount it, and write data.
    ...    2. Detach without unmounting the stale filesystem.
    ...    3. Mark the dm device for deferred removal and confirm it is ACTIVE (DEFERRED REMOVE).
    ...    4. Reattach to the same node and verify the instance manager reuse warning.
    ...    5. Unmount the stale filesystem and wait for volume robustness to become unknown.
    ...    6. Confirm the volume returns to attached and healthy on the same node.
    ...    7. Remount the recovered device and verify filesystem data integrity.
    [Teardown]    Cleanup mounted volume test
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates the v2 data engine
    END

    Given Create volume deferred-remove with    dataEngine=v2
    And Attach volume deferred-remove to node 0
    And Wait for volume deferred-remove healthy
    Set Test Variable    ${mounted_volume_id}    deferred-remove
    Set Test Variable    ${mounted_node_id}    0
    And Format filesystem of volume deferred-remove on node 0
    And Mount volume deferred-remove on node 0
    And Write filesystem data to volume deferred-remove on node 0

    When Detach volume deferred-remove from node 0
    And Wait for volume deferred-remove detached
    And Mark dm device of volume deferred-remove on node 0 for deferred removal

    And Get test start time
    And Attach volume deferred-remove to node 0
    And Wait for volume deferred-remove healthy
    And Verify v2 instance manager log on node 0 contain Trying to reuse the linear dm device that has deferred-remove flag set after test start
    And Unmount volume deferred-remove on node 0
    Then Wait for volume deferred-remove unknown
    And Wait for volume deferred-remove healthy
    And Volume deferred-remove should be attached to node 0
    And Mount volume deferred-remove on node 0
    And Check volume deferred-remove filesystem data on node 0 is intact

Test V2 Volume Workload Flush Reaches Replica Disks
    [Tags]    volume
    [Documentation]    Verify a FLUSH issued by the workload reaches the disk of every replica.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14816
    ...
    ...    The test runs fio with one fdatasync per write and checks each replica disk's
    ...    flush counter. Replicas use file-backed loop devices because the kernel only
    ...    sends flushes to devices reporting a write back cache; some cloud disks, such as
    ...    AWS EBS, report write through and their counters would not reflect the workload.
    ...
    ...    1. Disable the default block disks and add a loop block disk on every worker.
    ...    2. Create a 3-replica v2 block volume and a pod with fio.
    ...    3. Read each replica disk's flush counter.
    ...    4. Run fio: 4k random writes, queue depth 1, one fdatasync per write.
    ...    5. Read the counters again. Verify each replica disk recorded at least as many
    ...    flushes as fio issued fdatasyncs.
    [Teardown]    Cleanup loop block disk test
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates the v2 data engine
    END

    Given Disable default block disks on all worker nodes
    And Create loop block disk loop-block-disk on all worker nodes
    And Create storageclass longhorn-test with    dataEngine=v2    numberOfReplicas=3
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test    volumeMode=Block    storage_size=1Gi
    And Create deployment 0 with persistentvolumeclaim 0
    ...    block_volume=True
    ...    args=apk add --no-cache fio && sleep infinity
    And Wait for volume of deployment 0 healthy
    And Wait for workloads pods stable    deployment 0

    ${flush_counts_before} =    Get replica disk flush counts of deployment 0 volume
    ${fdatasyncs} =    Run fdatasync fio in deployment 0 for 30 seconds
    ${flush_counts_after} =    Get replica disk flush counts of deployment 0 volume
    Then Replica disk flush counts should follow fdatasyncs    ${flush_counts_before}    ${flush_counts_after}    ${fdatasyncs}
