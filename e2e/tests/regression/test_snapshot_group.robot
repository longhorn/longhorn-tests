*** Settings ***
Documentation    Application consistent snapshot and backup through hooked snapshot groups.
...    Issue: https://github.com/longhorn/longhorn/issues/2128
...
...    The CSI test cases assume the CSI snapshotter, including the VolumeGroupSnapshot CRDs and the
...    CSIVolumeGroupSnapshot feature gate of the snapshot-controller, is installed in the test cluster.

Test Tags    regression    snapshot-group

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/persistentvolume.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/snapshot.resource
Resource    ../keywords/backup.resource
Resource    ../keywords/snapshot_group.resource
Resource    ../keywords/longhorn.resource

Test Setup    Set up test environment
Test Teardown    Cleanup snapshot group test resources

*** Variables ***
${TEMPLATE_DIR}    ./templates/snapshot_group
# e2e-test-pod-0 writes the time into /data/stamp every second, unless /data/quiesce exists
${WRITER_LOOP}    while true; do if [ ! -f /data/quiesce ]; then date +%s > /data/stamp.tmp && mv /data/stamp.tmp /data/stamp; fi; sleep 1; done

*** Keywords ***
Cleanup snapshot group test resources
    # Delete the groups first, while the writers still run, so that their post-commands can resume them.
    Run Keyword And Ignore Error    Run command    kubectl delete volumegroupsnapshot --all --timeout=300s
    Run Keyword And Ignore Error    Run command    kubectl delete volumegroupsnapshotclass --all --timeout=300s
    Run Keyword And Ignore Error    Run command    kubectl -n ${LONGHORN_NAMESPACE} delete snapshotgroup test-snapshot-group --timeout=300s
    Run Keyword And Ignore Error    Run command    kubectl delete volumehookpolicy writer-policy
    Run Keyword And Ignore Error    Run command    kubectl delete rolebinding longhorn-hook-executor
    Cleanup test resources

Create multi-volume writer pod
    [Documentation]    Create the StatefulSet writer, whose pod writer-0 mounts two volumes at /data/a and /data/b.
    ...
    ...    Why a pod with two volumes: a pod that mounts several member volumes of a group must stay paused until
    ...    every member snapshot is taken. One process writes both volumes, so after a revert the two volumes
    ...    must show the same stamp. A group that resumed the pod after the first member, or snapshotted the
    ...    volumes at different moments, would give different stamps.
    ...
    ...    Set the test variable @{WRITER_VOLUMES} to the two Longhorn volumes, in the order data-a, data-b.
    Run command    kubectl apply -f ${TEMPLATE_DIR}/writer.yaml
    Start multi-volume writer pod
    ${volume_a} =    Get volume name of persistentvolumeclaim data-a-writer-0
    ${volume_b} =    Get volume name of persistentvolumeclaim data-b-writer-0
    @{writer_volumes} =    Create List    ${volume_a}    ${volume_b}
    Set Test Variable    @{WRITER_VOLUMES}    @{writer_volumes}

Create single-volume writer pod
    [Documentation]    Create pod 0 (e2e-test-pod-0), which mounts one volume at /data and writes independently of writer-0.
    ...
    ...    Why a second pod: a group pauses its pods one after the other. Both pods write the time from the same
    ...    node clock, so after a revert the difference between their stamps is the gap between the two pauses.
    ...    Expect it to be within a few seconds, not zero.
    ...
    ...    Must run after Create multi-volume writer pod. Append its Longhorn volume to @{WRITER_VOLUMES}.
    Create persistentvolumeclaim 0    sc_name=longhorn-test
    Start single-volume writer pod
    ${volume_extra} =    Get volume name of persistentvolumeclaim 0
    Append To List    ${WRITER_VOLUMES}    ${volume_extra}

Start multi-volume writer pod
    Run command    kubectl scale statefulset writer --replicas=1
    Run command    kubectl rollout status statefulset/writer --timeout=300s

Stop multi-volume writer pod
    Run command    kubectl scale statefulset writer --replicas=0

Start single-volume writer pod
    Create pod 0 using persistentvolumeclaim 0    args=${WRITER_LOOP}
    Wait for pod 0 running

Stop single-volume writer pod
    Delete pod 0

Create hook policy for writer volumes
    Run command    kubectl apply -f ${TEMPLATE_DIR}/volumehookpolicy.yaml

Restored volumes should show writers were paused consistently
    [Documentation]    Check the content of the volumes restored from the member snapshots or backups.
    ...    The arguments are pairs of a pod name and the mount path of one of its volumes.
    ...    The first two pairs must be the two volumes of the same pod (writer-0), the third pair the other pod.
    ...    The quiesce marker in each volume is created by the pre-command of the VolumeHookPolicy while the group
    ...    pauses the pod, and it is in the snapshot because the snapshot is taken during the pause.
    ...
    ...    Example: for the arguments
    ...    \ \ \ \ writer-0 /data/a writer-0 /data/b e2e-test-pod-0 /data
    ...    each volume must look like this, where the stamp is the same in both reads taken 10 seconds apart:
    ...    \ \ \ \ ls /data/a             -> lost+found quiesce stamp
    ...    \ \ \ \ cat /data/a/stamp      -> 1792654375
    ...    \ \ \ \ (10 seconds later) cat -> 1792654375
    ...    In addition, /data/a and /data/b of writer-0 must show the same stamp (1792654375),
    ...    and the stamp of e2e-test-pod-0 must differ from it by at most 10 seconds (for example 1792654376).
    [Arguments]    @{pod_and_path_pairs}
    @{stamps} =    Create List
    FOR    ${pod}    ${path}    IN    @{pod_and_path_pairs}
        # The quiesce marker was created by the pre-command of the VolumeHookPolicy, so it proves the snapshot
        # was taken after this pod was paused and before it was resumed.
        ${files} =    Run command in pod default/${pod}    ls ${path}
        Should Contain    ${files}    quiesce
        # The stamp must not change, because the writer skips a volume while its marker exists.
        ${output} =    Run command in pod default/${pod}    cat ${path}/stamp; sleep 10; cat ${path}/stamp
        @{lines} =    Split To Lines    ${output}
        # The stamp is a single integer. The writer writes it atomically (stamp.tmp then mv), so it is never torn.
        Should Match Regexp    ${lines}[0]    ^[0-9]+$
        Should Be Equal    ${lines}[0]    ${lines}[1]
        Append To List    ${stamps}    ${lines}[0]
    END
    # One process was paused once, so the two volumes of writer-0 must have the same stamp.
    Should Be Equal    ${stamps}[0]    ${stamps}[1]
    # The two pods were paused one after the other, so their stamps differ by a few seconds.
    ${gap} =    Evaluate    abs(int($stamps[0]) - int($stamps[2]))
    Should Be True    ${gap} <= 10

*** Test Cases ***
Test Hooked Snapshot Group Without Executor RoleBinding Is Rejected
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/2128
    ...    The admission webhook rejects a hooked SnapshotGroup if the hook executor is not allowed to
    ...    create pods/exec in the namespace of a member PVC, and the error carries the RoleBinding to apply.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create multi-volume writer pod
    And Create single-volume writer pod
    And Create hook policy for writer volumes

    # Retry, because the webhook first answers "no running pod to run its hooks in" until it sees the running pods
    ${error} =    Wait Until Keyword Succeeds    60s    3s
    ...    Run Keyword And Expect Error    *spec.hooks: the hook executor may not create*
    ...    Create hooked snapshot group    @{WRITER_VOLUMES}
    Then Should Contain    ${error}    spec.hooks: the hook executor may not create
    And Should Contain    ${error}    kind: RoleBinding
    And Should Contain    ${error}    name: longhorn-hook-executor
    And Run Keyword And Expect Error    *NotFound*    Run command    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroup test-snapshot-group

Test Hooked Snapshot Group Succeeds After Executor RoleBinding Is Added
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/2128
    ...    Applying the RoleBinding suggested by the rejection error makes the same group creatable.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create multi-volume writer pod
    And Create single-volume writer pod
    And Create hook policy for writer volumes
    ${error} =    Wait Until Keyword Succeeds    60s    3s
    ...    Run Keyword And Expect Error    *spec.hooks: the hook executor may not create*
    ...    Create hooked snapshot group    @{WRITER_VOLUMES}
    # Apply the RoleBinding manifest taken from the error message
    ${manifests} =    Get Regexp Matches    ${error}    (?s)apiVersion: rbac\\.authorization\\.k8s\\.io/v1.*?namespace: longhorn-system\\}
    Create File    /tmp/hook-executor-rolebinding.yaml    ${manifests}[0]\n
    Run command    kubectl apply -f /tmp/hook-executor-rolebinding.yaml

    When Create hooked snapshot group    @{WRITER_VOLUMES}
    Then Wait for snapshot group test-snapshot-group to be ready

Test Application Consistency Via Snapshot Group
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/2128
    ...    A hooked group pauses writer-0 and e2e-test-pod-0 before the snapshots are taken and resumes them
    ...    afterwards. Reverting every volume to its member snapshot must show the pause marker in each volume.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create multi-volume writer pod
    And Create single-volume writer pod
    And Create hook policy for writer volumes
    And Run command    kubectl apply -f ${TEMPLATE_DIR}/rolebinding.yaml

    When Create hooked snapshot group    @{WRITER_VOLUMES}
    Then Wait for snapshot group test-snapshot-group hooks to complete
    # The writers resumed: no quiesce markers and the stamp changes again
    ${files} =    Run command in pod default/writer-0    ls /data/a /data/b
    Should Not Contain    ${files}    quiesce
    ${output} =    Run command in pod default/writer-0    cat /data/a/stamp; sleep 3; cat /data/a/stamp
    @{stamps} =    Split To Lines    ${output}
    Should Not Be Equal    ${stamps}[0]    ${stamps}[1]
    And Wait for member snapshots of snapshot group test-snapshot-group to be ready

    When Stop multi-volume writer pod
    And Stop single-volume writer pod
    And Revert volumes to snapshot group test-snapshot-group members    @{WRITER_VOLUMES}
    And Start multi-volume writer pod
    And Start single-volume writer pod
    Then Restored volumes should show writers were paused consistently
    ...    writer-0    /data/a
    ...    writer-0    /data/b
    ...    e2e-test-pod-0    /data

Test Application Consistency Via CSI Volume Group Snapshot
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/2128
    ...    A VolumeGroupSnapshot whose class sets hooks=command makes Longhorn create a hooked SnapshotGroup,
    ...    which runs the same hook phases as the SnapshotGroup test case.
    Given Enable CSI volume group snapshot
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create multi-volume writer pod
    And Create single-volume writer pod
    And Create hook policy for writer volumes
    And Run command    kubectl apply -f ${TEMPLATE_DIR}/rolebinding.yaml

    When Run command    kubectl apply -f ${TEMPLATE_DIR}/volumegroupsnapshot.yaml
    Then Run command and wait for output
    ...    kubectl get volumegroupsnapshot csi-group-snapshot -o jsonpath='{.status.readyToUse}'
    ...    ^true$
    # Longhorn creates a SnapshotGroup for the VolumeGroupSnapshot
    ${group_name} =    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroups -o jsonpath='{.items[0].metadata.name}'
    ...    .+
    And Wait for snapshot group ${group_name} hooks to complete
    And Wait for member snapshots of snapshot group ${group_name} to be ready

    When Stop multi-volume writer pod
    And Stop single-volume writer pod
    And Revert volumes to snapshot group ${group_name} members    @{WRITER_VOLUMES}
    And Start multi-volume writer pod
    And Start single-volume writer pod
    Then Restored volumes should show writers were paused consistently
    ...    writer-0    /data/a
    ...    writer-0    /data/b
    ...    e2e-test-pod-0    /data

Test Application Consistency Via CSI Volume Group Backup
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/2128
    ...    Same as the CSI volume group snapshot test case, but the class sets type=bak. Every member volume
    ...    gets a backup, and a volume restored from that backup must show the pause marker.
    Given Enable CSI volume group snapshot
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create multi-volume writer pod
    And Create single-volume writer pod
    And Create hook policy for writer volumes
    And Run command    kubectl apply -f ${TEMPLATE_DIR}/rolebinding.yaml

    # The template creates a snapshot class by default. Change its type to back up the volumes.
    When Run command    sed 's/type: snap/type: bak/' ${TEMPLATE_DIR}/volumegroupsnapshot.yaml | kubectl apply -f -
    Then Run command and wait for output
    ...    kubectl get volumegroupsnapshot csi-group-snapshot -o jsonpath='{.status.readyToUse}'
    ...    ^true$

    # Restore each writer volume from its latest backup as volume 1, 2 and 3, and mount it in pod 1, 2 and 3
    FOR    ${restored_id}    ${volume_name}    IN ENUMERATE    @{WRITER_VOLUMES}    start=1
        Wait for volume ${volume_name} backup to be created
        Create volume ${restored_id} from latest backup of volume ${volume_name}    size=1Gi    dataEngine=${DATA_ENGINE}
        Create persistentvolume for volume ${restored_id}
        Create persistentvolumeclaim for volume ${restored_id}
        Create pod ${restored_id} using volume ${restored_id}
        Wait for pod ${restored_id} running
    END
    ${pod_1} =    Get pod name of pod 1
    ${pod_2} =    Get pod name of pod 2
    ${pod_3} =    Get pod name of pod 3
    Then Restored volumes should show writers were paused consistently
    ...    ${pod_1}    /data
    ...    ${pod_2}    /data
    ...    ${pod_3}    /data
