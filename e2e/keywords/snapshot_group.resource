*** Settings ***
Documentation    Snapshot Group Keywords

*** Keywords ***
Enable CSI volume group snapshot
    Run command    kubectl -n ${LONGHORN_NAMESPACE} set env deployment/longhorn-driver-deployer CSI_VOLUME_GROUP_SNAPSHOT_ENABLED=true
    Run command    kubectl -n ${LONGHORN_NAMESPACE} rollout status deployment/longhorn-driver-deployer --timeout=300s
    Wait for Longhorn components all running

Create hooked snapshot group
    [Documentation]    Create the SnapshotGroup test-snapshot-group with hooks=command for the given Longhorn volumes.
    ...    The list order is the order in which the members are paused.
    [Arguments]    @{volume_names}
    ${volumes} =    Catenate    SEPARATOR=,${SPACE}    @{volume_names}
    Run command    sed 's/VOLUMES/${volumes}/' ./templates/snapshot_group/snapshotgroup.yaml | kubectl apply -f -

Wait for snapshot group ${group_name} to be ready
    # Dump the whole group, but keep only the lines of the field, so the failure message stays short.
    # Only the group itself has phase Ready (the hook phases are PreDone and PostDone).
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroup ${group_name} -ojson | grep '"phase"'
    ...    "phase": "Ready"
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroup ${group_name} -ojson | grep '"readyToUse"'
    ...    "readyToUse": true

Wait for snapshot group ${group_name} hooks to complete
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroup ${group_name} -ojson | grep '"phase"'
    ...    "phase": "Ready"
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroup ${group_name} -ojson | grep '"hookProgress"'
    ...    "hookProgress": "post done"

Wait for member snapshots of snapshot group ${group_name} to be ready
    [Arguments]    ${expected_count}=3
    ${snapshot_names} =    Run command
    ...    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroup ${group_name} -o jsonpath='{.status.members[*].snapshotName}'
    @{snapshot_names} =    Split String    ${snapshot_names}
    Length Should Be    ${snapshot_names}    ${expected_count}
    FOR    ${snapshot_name}    IN    @{snapshot_names}
        Wait for snapshot CR ${snapshot_name} ready
    END

Revert volumes to snapshot group ${group_name} members
    [Documentation]    Revert each volume to its member snapshot in the group. The volumes must not be in use.
    [Arguments]    @{volume_names}
    FOR    ${volume_name}    IN    @{volume_names}
        ${snapshot_name} =    Run command
        ...    kubectl -n ${LONGHORN_NAMESPACE} get snapshotgroup ${group_name} -o jsonpath='{.status.members[?(@.volumeName=="${volume_name}")].snapshotName}'
        Wait for volume ${volume_name} detached
        Attach volume ${volume_name} in maintenance mode
        Revert snapshot ${snapshot_name} of volume ${volume_name}
        Detach volume ${volume_name}
        Wait for volume ${volume_name} detached
    END
