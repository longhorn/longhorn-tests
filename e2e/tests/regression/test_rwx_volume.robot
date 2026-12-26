*** Settings ***
Documentation    RWX Volume Test Cases

Test Tags    regression    rwx

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/daemonset.resource
Resource    ../keywords/statefulset.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/host.resource
Resource    ../keywords/io.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/sharemanager.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/metrics.resource
Resource    ../keywords/node.resource
Resource    ../keywords/utab.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Variables ***
${RWX_UNINTERRUPTIBLE_SLEEP_CHECK_DURATION}    30
${RWX_FAST_FAILOVER_MAX_OUTAGE_SECONDS}    300
${SHAREMANAGER_STARTUP_TIMEOUT}    10

*** Keywords ***
RWX Fast Failover IO Outage Duration
    [Arguments]    ${nfs_options}
    [Documentation]    Verify that when the node running the share-manager pod for a RWX
    ...    volume goes down, IO only hangs until the share-manager pod is recreated on
    ...    another node, and the total outage (including the NFS grace period) stays
    ...    under ${RWX_FAST_FAILOVER_MAX_OUTAGE_SECONDS} seconds.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6205
    ...
    ...    Steps:
    ...    1. Enable rwx-volume-fast-failover feature.
    ...    2. Create a daemonset with a RWX volume, so there is always a pod running on
    ...       a node other than the share-manager (volume) node. Start a background
    ...       fsync writer on that surviving pod that tracks the max per-write latency.
    ...    3. Power off the node running the share-manager. Wait for the share-manager
    ...       pod to be recreated on another node.
    ...    4. IO to the RWX volume hangs until the share-manager pod replacement is
    ...       successfully created on another node.
    ...    5. Outage, including grace period, should be less than a reasonable duration, i.e. the
    ...       fsync writer must not observe a single write taking more than a reasonable duration.
    Given Setting rwx-volume-fast-failover is set to true
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    nfsOptions=${nfs_options}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create daemonset 0 with persistentvolumeclaim 0
    And Wait for volume of daemonset 0 healthy
    And Wait for sharemanager pod of daemonset 0 running

    ${volume_node} =    Get daemonset 0 volume node
    ${pod_name} =    Start fsync writer on daemonset 0 pod not on node ${volume_node}

    TRY
        When Power off volume node of daemonset 0
        Then Wait for sharemanager pod of daemonset 0 running
        And Assert no IO stall on pod ${pod_name} greater than ${RWX_FAST_FAILOVER_MAX_OUTAGE_SECONDS} seconds
    FINALLY
        When Power on off nodes
        Then Wait for volume of daemonset 0 healthy
    END

RWX Fast Failover With DaemonSet And Auto Delete Pod Disabled
    [Arguments]    ${nfs_options}
    [Documentation]    Verify that when auto-delete-pod-when-volume-detached-unexpectedly
    ...    is disabled, a RWX volume's share-manager pod still fails over correctly, and
    ...    the other active daemonset pods (on nodes that were not powered off) do not
    ...    run into errors.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6205
    ...
    ...    Steps:
    ...    1. Enable rwx-volume-fast-failover feature.
    ...    2. Create a daemonset with a RWX volume, and disable Automatically Delete
    ...       Workload Pod when The Volume Is Detached Unexpectedly. Start a background
    ...       fsync writer on a pod that will survive the upcoming node outage.
    ...    3. Power off the node where share-manager is running. Once the share-manager
    ...       pod is recreated on a different node, check:
    ...       - The other active pods should not run into errors
    ...       - Outage, including grace period, should be less than a reasonable duration
    Given Setting rwx-volume-fast-failover is set to true
    And Setting auto-delete-pod-when-volume-detached-unexpectedly is set to false
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    nfsOptions=${nfs_options}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create daemonset 0 with persistentvolumeclaim 0
    And Wait for volume of daemonset 0 healthy
    And Wait for sharemanager pod of daemonset 0 running

    ${volume_node} =    Get daemonset 0 volume node
    ${pod_name} =    Start fsync writer on daemonset 0 pod not on node ${volume_node}

    TRY
        When Power off volume node of daemonset 0
        Then Wait for sharemanager pod of daemonset 0 running
        And Assert no IO stall on pod ${pod_name} greater than ${RWX_FAST_FAILOVER_MAX_OUTAGE_SECONDS} seconds
    FINALLY
        When Power on off nodes
        Then Wait for volume of daemonset 0 healthy
    END

RWX Fast Failover With Multiple Simultaneous Deployments
    [Arguments]    ${nfs_options}
    [Documentation]    Verify RWX fast failover behavior when many RWX volumes are in use
    ...    simultaneously and only one worker node goes down.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6205
    ...
    ...    Steps:
    ...    1. Enable rwx-volume-fast-failover feature.
    ...    2. Create 33 deployments with 3 replicas using a RWX volume each.
    ...    3. Power off one of the nodes. That should cause about 1/3 of the pods
    ...       (share-manager pods) to relocate.
    ...    4. All affected share-manager pods should be recreated and become running again.
    ...    5. Outage, including grace period, for all affected volumes should be less
    ...       than ${RWX_FAST_FAILOVER_MAX_OUTAGE_SECONDS} seconds. This is verified by
    ...       running background fsync writers on the affected deployments' pods before
    ...       the outage, and asserting none of them observed a stalled write afterwards.
    Given Setting rwx-volume-fast-failover is set to true
    And Setting auto-delete-pod-when-volume-detached-unexpectedly is set to false
    And Create storageclass longhorn-test with
    ...    dataEngine=${DATA_ENGINE}
    ...    nfsOptions=${nfs_options}
    ...    numberOfReplicas=3

    FOR    ${i}    IN RANGE    33
        Create persistentvolumeclaim ${i}    volume_type=RWX    sc_name=longhorn-test    storage_size=512Mi
        Create deployment ${i} with persistentvolumeclaim ${i}    replicaset=3
    END

    FOR    ${i}    IN RANGE    33
        Wait for volume of deployment ${i} healthy
    END

    # Record which deployments are actually affected by the upcoming node outage,
    # i.e. whose share manager is currently running on the node that will be powered off.
    @{affected_deployment_ids} =    Create List
    FOR    ${i}    IN RANGE    33
        ${volume_node} =    Get deployment ${i} volume node
        IF    '${volume_node}' == '${NODE_0}'
            Append To List    ${affected_deployment_ids}    ${i}
        END
    END

    # Start a background fsync writer, on a surviving pod, for every affected
    # deployment before the outage begins.
    &{fsync_writer_pods} =    Create Dictionary
    FOR    ${i}    IN    @{affected_deployment_ids}
        ${pod_name} =    Start fsync writer on deployment ${i} pod not on node ${NODE_0}
        Set To Dictionary    ${fsync_writer_pods}    ${i}    ${pod_name}
    END

    TRY
        When Power off node 0
        # Every affected deployment's share manager pod should be recreated on a
        # remaining node and become running again.
        FOR    ${i}    IN    @{affected_deployment_ids}
            Then Wait for sharemanager pod of deployment ${i} running
        END

        # None of the affected deployments' fsync writers should have observed a
        # write stalled for longer than the outage threshold.
        FOR    ${i}    IN    @{affected_deployment_ids}
            ${pod_name} =    Get From Dictionary    ${fsync_writer_pods}    ${i}
            And Assert no IO stall on pod ${pod_name} greater than ${RWX_FAST_FAILOVER_MAX_OUTAGE_SECONDS} seconds
        END
    FINALLY
        When Power on off nodes
        FOR    ${i}    IN RANGE    33
            And Wait for volume of deployment ${i} healthy
        END
    END

*** Test Cases ***
RWX Fast Failover IO Outage Duration With Soft NFS Mount Options
    [Tags]    rwx-fast-failover
    RWX Fast Failover IO Outage Duration    nfs_options=soft,timeo=250,retrans=5

RWX Fast Failover IO Outage Duration With NFSv4 Mount Options
    [Tags]    rwx-fast-failover
    RWX Fast Failover IO Outage Duration    nfs_options=vers=4.0,noresvport,softerr,timeo=600,retrans=5

RWX Fast Failover IO Outage Duration With Hard NFS Mount Options
    [Tags]    rwx-fast-failover
    RWX Fast Failover IO Outage Duration    nfs_options=hard,timeo=50,retrans=1

RWX Fast Failover With DaemonSet And Auto Delete Pod Disabled With Soft NFS Mount Options
    [Tags]    rwx-fast-failover    daemonset
    RWX Fast Failover With DaemonSet And Auto Delete Pod Disabled    nfs_options=soft,timeo=250,retrans=5

RWX Fast Failover With DaemonSet And Auto Delete Pod Disabled With NFSv4 Mount Options
    [Tags]    rwx-fast-failover    daemonset
    RWX Fast Failover With DaemonSet And Auto Delete Pod Disabled    nfs_options=vers=4.0,noresvport,softerr,timeo=600,retrans=5

RWX Fast Failover With DaemonSet And Auto Delete Pod Disabled With Hard NFS Mount Options
    [Tags]    rwx-fast-failover    daemonset
    RWX Fast Failover With DaemonSet And Auto Delete Pod Disabled    nfs_options=hard,timeo=50,retrans=1

RWX Fast Failover With Multiple Simultaneous Deployments With Soft NFS Mount Options
    [Tags]    rwx-fast-failover
    RWX Fast Failover With Multiple Simultaneous Deployments    nfs_options=soft,timeo=250,retrans=5

RWX Fast Failover With Multiple Simultaneous Deployments With NFSv4 Mount Options
    [Tags]    rwx-fast-failover
    RWX Fast Failover With Multiple Simultaneous Deployments    nfs_options=vers=4.0,noresvport,softerr,timeo=600,retrans=5

RWX Fast Failover With Multiple Simultaneous Deployments With Hard NFS Mount Options
    [Tags]    rwx-fast-failover
    RWX Fast Failover With Multiple Simultaneous Deployments    nfs_options=hard,timeo=50,retrans=1

Test RWX Volume Does Not Cause Process Uninterruptible Sleep
    [Tags]    volume
    [Documentation]    Test that RWX volume with multiple pods writing to the same file
    ...                does not cause processes to get stuck in uninterruptible sleep state.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/11907
    ...
    ...                Steps:
    ...                1. Create a single node cluster (cordon nodes 0 and 1)
    ...                2. Create a RWX volume
    ...                3. Create a deployment with 6 replicas, all writing to the same file
    ...                4. Check every minute for 30 minutes that no processes are stuck in D state
    ...                   (A process is considered stuck if it remains in D state for 30+ seconds)
    ...                5. Verify that all replicas remain accessible and working

    # Create a single-node environment by cordoning nodes 0 and 1
    Given Cordon node 0
    And Cordon node 1
    
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    nfsOptions=vers=4.0,noresvport,softerr,timeo=600,retrans=5    numberOfReplicas=1
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0    replicaset=6    args=sleep 10; touch /data/index.html; while true; do echo "$(date) $(hostname)" >> /data/index.html; sleep 1; done;
    And Wait for volume of deployment 0 healthy

    # Continuously check for uninterruptible sleep processes every minute for the specified duration
    ${UNEXPECTED_D_STATE} =    Set Variable    ${False}
    ${i} =    Set Variable    ${0}
    WHILE    ${i} < ${RWX_UNINTERRUPTIBLE_SLEEP_CHECK_DURATION}
        ${current_check} =    Evaluate    ${i} + 1
        Log To Console    Checking for uninterruptible sleep processes (${current_check}/${RWX_UNINTERRUPTIBLE_SLEEP_CHECK_DURATION})...
        
        # Check node 2 (the only schedulable node) for processes in D state
        # We check for processes related to writing to /data/index.html
        ${d_state_output} =    Run command on node    2
        ...    pgrep -f 'echo.*/data/index.html' | xargs -r ps --no-headers -o pid,stat,command -p
        ${has_d_state} =    Run Keyword And Return Status    Should Contain    ${d_state_output}    D

        IF    ${has_d_state}
            Log To Console    D-state process detected, rechecking to see if stuck...
            ${UNEXPECTED_D_STATE} =    Set Variable    ${True}
            # Don't increment i, recheck on next iteration
        ELSE
            ${UNEXPECTED_D_STATE} =    Set Variable    ${False}
            ${i} =    Evaluate    ${i} + 1
        END
        
        # Wait 1 minute before next check
        Sleep    60
    END
    
    # If we found D-state in the last check, it's considered stuck
    IF    ${UNEXPECTED_D_STATE}
        ${error_output} =    Run command on node    2
        ...    pgrep -f 'echo.*/data/index.html' | xargs -r ps --no-headers -o pid,stat,command -p
        Log To Console    Process stuck in D-state detected: ${error_output}
        Sleep    ${RETRY_COUNT}
        Fail    Process stuck in uninterruptible sleep (D state) detected on node 2: ${error_output}
    END

    # Verify all replicas are still working properly
    Then Wait for deployment 0 pods stable
    And Check all deployment 0 replica pods are working
    And Check deployment 0 pods not restarted
    And Check deployment 0 pods not recreated

Test ShareManager Status Current Image After Fresh Install
    [Tags]    sharemanager
    [Documentation]    Verify that status.currentImage in the ShareManager CR is correctly set
    ...                after a fresh Longhorn installation.
    ...
    ...                - Issue: https://github.com/longhorn/longhorn/issues/11203
    ...                Steps:
    ...                - 1. Create a RWX storage class and PVC
    ...                - 2. Create a deployment consuming the RWX PVC
    ...                - 3. Wait for the volume to become healthy and the share manager pod to be running
    ...                - 4. Assert that the ShareManager CR status.currentImage matches spec.image
    ...                - 5. Assert that the share manager pod container image matches spec.image
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    When Wait for sharemanager pod of deployment 0 running
    Then Assert sharemanager current image of deployment 0 matches spec image
    And Assert sharemanager pod container image of deployment 0 matches spec image

Test ShareManager Status Current Image After Upgrade
    [Tags]    upgrade    sharemanager
    [Documentation]    Verify that status.currentImage is preserved after a Longhorn upgrade
    ...                and is updated only once the share manager pod is restarted.
    ...
    ...                - Issue: https://github.com/longhorn/longhorn/issues/11203
    ...
    ...                - 1. Uninstall Longhorn and install the stable version
    ...                - 2. Create a RWX PVC and a deployment consuming it
    ...                - 3. Wait for the volume to become healthy and the share manager pod to be running
    ...                - 4. Record the pre-upgrade ShareManager spec.image as the old image
    ...                - 5. Upgrade Longhorn to the custom version
    ...                - 6. Assert that status.currentImage still reflects the old image
    ...                     (share manager pod has not been restarted yet)
    ...                - 7. Scale down the deployment to trigger share manager pod termination
    ...                - 8. Wait for the share manager pod to be fully deleted
    ...                - 9. Scale up the deployment to trigger share manager pod recreation
    ...                - 10. Wait for the new share manager pod to be running
    ...                - 11. Assert that status.currentImage now matches spec.image (new version)
    ...                - 12. Assert that the share manager pod container image matches spec.image
    IF    '${DATA_ENGINE}' == 'v2'
        Skip    v2 volume doesn't support live upgrade
    END

    ${LONGHORN_STABLE_VERSION}=    Get Environment Variable    LONGHORN_STABLE_VERSION    default=''
    IF    '${LONGHORN_STABLE_VERSION}' == ''
        Skip    LONGHORN_STABLE_VERSION not set - required for upgrade test
    END

    Given setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed

    When Install Longhorn stable version
    And Create storageclass longhorn-test with    dataEngine=v1
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Wait for sharemanager pod of deployment 0 running

    # Record the pre-upgrade image — status.currentImage and spec.image are equal
    # on a freshly installed system; recording spec.image captures the stable-version image.
    ${old_sharemanager_image} =    get sharemanager spec image of deployment 0

    When Upgrade Longhorn to custom version

    # The share manager pod has not been restarted yet, so status.currentImage must
    # still reflect the pre-upgrade (old) image.
    Then Assert sharemanager current image of deployment 0 is ${old_sharemanager_image}

    # Restart the share manager pod by cycling the workload.
    When Scale down deployment 0 to detach volume
    And Wait for sharemanager pod of deployment 0 deleted
    And Scale up deployment 0 to attach volume
    And Wait for sharemanager pod of deployment 0 running

    # After the pod is recreated with the new image, status.currentImage must reflect
    # spec.image (the post-upgrade image).
    Then Assert sharemanager current image of deployment 0 matches spec image
    And Assert sharemanager pod container image of deployment 0 matches spec image

Test RWX Failover And Auto Salvage When Volume Is Faulted
    [Tags]    rwx-fast-failover    node-down
    [Documentation]    If the volume is faulted, we don't need to have RWX fast failover
    ...    Issue: https://github.com/longhorn/longhorn/issues/9089
    ...
    ...    1. Enable RWX fast failover setting
    ...    2. Deploy a workload which uses a RWX PVC
    ...    3. Reduce the number of replicas to 1. Delete 2 replicas not on the same node as the share manager pod
    ...    4. Record the CPU usage
    ...    5. Turn off the node of the share manager pod
    ...    6. Volume stay in faulted. Share manager pod is recreated but then error and deleted. the CPU usage is still small
    ...    7. Turn on the node of the share-manager pod
    ...    8. Volume is salvaged and should not be stuck in auto-salvage loop forever. Share manager pod is recreated and become running. CPU usage still is small
    Given Setting rwx-volume-fast-failover is set to true
    And Setting auto-salvage is set to true
    And Create storageclass longhorn-test with    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Create statefulset 0     volume_type=RWX    sc_name=longhorn-test
    And Wait for volume of statefulset 0 healthy
    And Update volume of statefulset 0 replica count to 1
    And Delete replica of statefulset 0 volume on all replica node
    And Write 1 MB data to file data.bin in statefulset 0
    And Get Longhorn components resource usage

    When Power off volume node of statefulset 0
    Then Check volume of statefulset 0 kept in faulted
    And Check Longhorn components resource usage

    When Power on off nodes
    Then Wait for volume of statefulset 0 healthy
    And Check statefulset 0 data in file data.bin is intact
    And Wait for sharemanager pod of statefulset 0 running
    And Check Longhorn components resource usage

Test ShareManager NodeSelector Helm Chart Parameter
    [Tags]    sharemanager    uninstall
    [Documentation]    Verify that the persistence.shareManagerNodeSelector helm chart value
    ...                is propagated to the default "longhorn" storage class, and that it
    ...                causes the share manager pod to be scheduled only onto the labelled node.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/9324
    ...
    ...                Manual test steps:
    ...                1. Install Longhorn via Helm with the following values:
    ...                   persistence.shareManagerNodeSelector.enable=true
    ...                   persistence.shareManagerNodeSelector.selector="storage:true"
    ...                2. Check the setting is applied to the default storage class "longhorn":
    ...                   parameters.shareManagerNodeSelector should be "storage:true"
    ...                3. Label a node with storage=true
    ...                4. Create a workload using RWX PVC
    ...                5. Check share manager pod is running on the labelled node
    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' != 'helm'
        Skip    This test only runs when LONGHORN_INSTALL_METHOD is helm
    END

    Given setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed

    When Install Longhorn
    ...    custom_cmd=yq -i '.persistence.shareManagerNodeSelector.enable = true | .persistence.shareManagerNodeSelector.selector = "storage:true"' values.yaml

    Then Run command and expect output
    ...    kubectl get storageclass longhorn -o jsonpath='{.parameters.shareManagerNodeSelector}'
    ...    storage:true

    Given Label node 2 with storage=true
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy

    Then Wait for sharemanager pod of deployment 0 to be running on node ${NODE_2}

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed
    And Install Longhorn

Test ShareManager Tolerations Helm Chart Parameter
    [Tags]    sharemanager    uninstall
    [Documentation]    Verify that the persistence.shareManagerTolerations helm chart value
    ...                is propagated to the default "longhorn" storage class, and that it
    ...                causes the share manager pod to only tolerate the taint on the node
    ...                that has a matching toleration, and not be scheduled onto other
    ...                tainted nodes.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/9324
    ...
    ...                Manual test steps:
    ...                1. Install Longhorn via Helm with the following values:
    ...                   persistence.shareManagerTolerations.enable=true
    ...                   persistence.shareManagerTolerations.tolerations="lh-share-manager=allowed:NoSchedule"
    ...                2. Check the setting is applied to the default storage class "longhorn":
    ...                   parameters.shareManagerTolerations should be "lh-share-manager=allowed:NoSchedule"
    ...                3. Taint NODE_0 and NODE_1 with lh-share-manager=blocked:NoSchedule
    ...                4. Taint NODE_2 with lh-share-manager=allowed:NoSchedule
    ...                5. Create a workload using RWX PVC
    ...                6. Check share manager pod is running on NODE_2, and not on NODE_0 or NODE_1
    ${LONGHORN_INSTALL_METHOD} =    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${LONGHORN_INSTALL_METHOD}' != 'helm'
        Skip    This test only runs when LONGHORN_INSTALL_METHOD is helm
    END

    Given setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed

    When Install Longhorn
    ...    custom_cmd=yq -i '.persistence.shareManagerTolerations.enable = true | .persistence.shareManagerTolerations.tolerations = "lh-share-manager=allowed:NoSchedule"' values.yaml

    Then Run command and expect output
    ...    kubectl get storageclass longhorn -o jsonpath='{.parameters.shareManagerTolerations}'
    ...    lh-share-manager=allowed:NoSchedule

    TRY
        Given Taint node 0 with lh-share-manager=blocked:NoSchedule
        And Taint node 1 with lh-share-manager=blocked:NoSchedule
        And Taint node 2 with lh-share-manager=allowed:NoSchedule

        And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn
        And Create deployment 0 with persistentvolumeclaim 0
        ...    tolerations=[{"key": "lh-share-manager", "operator": "Equal", "value": "allowed", "effect": "NoSchedule"}]
        And Wait for volume of deployment 0 healthy

        Then Wait for sharemanager pod of deployment 0 to be running on node ${NODE_2}
    FINALLY
        # Clean up the lh-share-manager taints added by this test, otherwise the
        # longhorn-uninstall helm pre-delete hook job pod (which has no
        # toleration for the lh-share-manager taint) would be stuck Pending
        # forever since all worker nodes are tainted.
        And Taint node 0 with lh-share-manager=blocked:NoSchedule-
        And Taint node 1 with lh-share-manager=blocked:NoSchedule-
        And Taint node 2 with lh-share-manager=allowed:NoSchedule-
        And Setting deleting-confirmation-flag is set to true
        And Uninstall Longhorn
        And Check Longhorn CRD removed
        And Install Longhorn
    END

Test Share Manager Starts Promptly After CSI Attacher Ticket Is Created
    [Tags]    sharemanager
    [Documentation]    Regression for https://github.com/longhorn/longhorn/issues/14157
    ...    On five fresh RWX volumes, require Share Manager pod creation within
    ...    10 seconds of the first Longhorn CSI attacher ticket, before waiting
    ...    for workload readiness. Timing uses a conservative latency upper bound
    ...    from the last ticket-absent request to the first pod observation.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    FOR    ${i}    IN RANGE    5
        Given Create persistentvolumeclaim ${i}    volume_type=RWX    sc_name=longhorn-test
        And Wait for volume of persistentvolumeclaim ${i} detached
        ${ticket_absent_since} =    Check no CSI attacher ticket or sharemanager pod exists for persistentvolumeclaim ${i}
        When Create deployment ${i} with persistentvolumeclaim ${i}    wait=${False}
        Then Verify sharemanager of persistentvolumeclaim ${i} starts within ${SHAREMANAGER_STARTUP_TIMEOUT} seconds after first CSI attacher ticket
        ...    ${ticket_absent_since}
        And Wait for sharemanager pod of deployment ${i} running
        And Wait for deployment ${i} pods running
        And Write 1 MB data to file data.bin in deployment ${i}
        And Check deployment ${i} data in file data.bin is intact
        And Delete deployment ${i}
        And Delete persistentvolumeclaim ${i} and wait for its volume to be deleted
    END

Test RWX Warm Mount ControllerPublishVolume Latency
    [Documentation]     Verify that ControllerPublishVolume completes in less than two seconds
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/14181
    ...
    ...                Steps:
    ...                1. Create a 2Gi RWX PVC and Pod A on Node A using the PVC
    ...                2. Wait for Pod A to be running, the volume to be healthy, and the share manager to be running
    ...                3. Write a test file from Pod A and record its checksum
    ...                4. Create Pod B on Node B using the same PVC
    ...                5. Wait for Pod B to be running and verify the test file checksum matches
    ...                6. Verify the share manager is still running
    ...                7. Retrieve recent CSI plugin logs and verify the successful ControllerPublishVolume call
    ...                   for the volume and Node B completes in less than two seconds
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test    storage_size=2Gi
    And Create pod 0 using persistentvolumeclaim 0    node_name=${NODE_0}
    And Wait for pod 0 running
    And Wait for volume of persistentvolumeclaim 0 healthy
    ${volume_name} =    Get volume name of persistentvolumeclaim 0
    And Wait for sharemanager of volume ${volume_name} running
    And Write 1 MB data to file warm-mount.bin in pod 0
    And Record file warm-mount.bin checksum in pod 0 as checksum 0

    When Create pod 1 using persistentvolumeclaim 0    node_name=${NODE_1}
    Then Wait for pod 1 running
    And Check pod 1 file warm-mount.bin checksum matches checksum 0
    And Wait for sharemanager of volume ${volume_name} running
    And Verify ControllerPublishVolume of volume ${volume_name} on node ${NODE_1} completes within 2 seconds

Test RWX Volume Stage And Unstage Does Not Leak Host utab Lines
    [Tags]    csi    utab
    [Documentation]    Verify NodeUnstageVolume of a RWX volume unmounts in the host mount
    ...    namespace, so the host /run/mount/utab does not leak a line per stage.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14501
    ...
    ...    Precondition: endpoint-network-for-rwx-volume is empty (the default).
    ...
    ...    1. Create a RWX PVC.
    ...    2. Record the line count of the host /run/mount/utab on node 0.
    ...    3. Repeat 5 times:
    ...       - Create a pod using the PVC on node 0, wait for it running. The host utab
    ...         has exactly 1 line for the volume.
    ...       - Delete the pod and wait for the volume to be unmounted from the host.
    ...       - The host utab has no line for the volume and the line count is the
    ...         same as the baseline.
    ...    4. The longhorn-csi-plugin logs have no unmount failure.
    Given Setting endpoint-network-for-rwx-volume is set to ${EMPTY}
    And Get test start time
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test

    When Run RWX stage and unstage cycles for persistentvolumeclaim 0 on node 0    cycles=5

    Then Any app=longhorn-csi-plugin Pods Log Should Not Have Failed to unmount In Container longhorn-csi-plugin After Test Start

Test RWO Volume Stage And Unstage Is Not Affected
    [Tags]    csi    utab
    [Documentation]    Verify the RWO volume workflow and the host /run/mount/utab are not
    ...    affected by the RWX NodeUnstageVolume unmount change.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14501
    ...
    ...    1. Create a RWO PVC and a pod using it on node 0. Write data to the volume.
    ...    2. Delete the pod and wait for the volume to be detached.
    ...    3. Create the pod again. The data is intact.
    ...    4. The line count of the host /run/mount/utab on node 0 is not changed.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    ${baseline_total} =    Get host utab line count on node 0

    When Create pod 0 using persistentvolumeclaim 0 on node 0
    And Wait for pod 0 running
    And Write 100 MB data to file data.txt in pod 0
    And Delete pod 0
    And Wait for volume of persistentvolumeclaim 0 detached
    And Create pod 0 using persistentvolumeclaim 0 on node 0
    And Wait for pod 0 running

    Then Check pod 0 data in file data.txt is intact
    ${total} =    Get host utab line count on node 0
    Should Be Equal As Integers    ${total}    ${baseline_total}

Test RWX Volume Unstage After Share Manager Pod Is Replaced
    [Tags]    csi    utab
    [Documentation]    Verify the RWX volume can be unstaged after the share-manager pod is
    ...    replaced, and no host /run/mount/utab line is leaked.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14501
    ...
    ...    1. Create a RWX PVC and a pod using it on node 0, wait for it running.
    ...    2. Delete the share-manager pod and wait for it running again.
    ...    3. Delete the workload pod and wait for the volume to be unmounted from the host.
    ...    4. The workload pod is terminated and the volume is detached.
    ...    5. The host utab has no line for the volume.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    ${volume_name} =    Get volume name of persistentvolumeclaim 0
    And Create pod 0 using persistentvolumeclaim 0 on node 0
    And Wait for pod 0 running

    When Delete sharemanager pod of persistentvolumeclaim 0
    And Wait for sharemanager pod of persistentvolumeclaim 0 recreation
    And Wait for sharemanager of volume ${volume_name} running
    And Delete pod 0

    Then Wait for pod 0 deleted
    And Wait for volume ${volume_name} unmounted on node 0
    And Wait for volume of persistentvolumeclaim 0 detached
    ${leaked} =    Get host utab line count of volume ${volume_name} on node 0
    Should Be Equal As Integers    ${leaked}    0
