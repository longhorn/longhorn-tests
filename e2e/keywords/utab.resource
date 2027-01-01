*** Settings ***
Documentation    Host mount table (/run/mount/utab) Keywords

Resource    common.resource
Resource    host.resource
Resource    persistentvolumeclaim.resource
Resource    workload.resource

*** Keywords ***
Get host utab line count on node ${node_id}
    ${output} =    Run command on node    ${node_id}    cat /run/mount/utab 2>/dev/null | wc -l
    ${count} =    Convert To Integer    ${output.strip()}
    RETURN    ${count}

Get host utab line count of volume ${volume_name} on node ${node_id}
    ${output} =    Run command on node    ${node_id}    cat /run/mount/utab 2>/dev/null | grep -c ${volume_name} || true
    ${count} =    Convert To Integer    ${output.strip()}
    RETURN    ${count}

Get host mount count of volume ${volume_name} on node ${node_id}
    ${output} =    Run command on node    ${node_id}    grep -c ${volume_name} /proc/mounts || true
    ${count} =    Convert To Integer    ${output.strip()}
    RETURN    ${count}

Wait for volume ${volume_name} unmounted on node ${node_id}
    Wait Until Keyword Succeeds    120x    2s
    ...    Host mount count of volume ${volume_name} on node ${node_id} should be 0

Host mount count of volume ${volume_name} on node ${node_id} should be 0
    ${count} =    Get host mount count of volume ${volume_name} on node ${node_id}
    Should Be Equal As Integers    ${count}    0

Run RWX stage and unstage cycles for persistentvolumeclaim ${claim_id} on node ${node_id}
    [Documentation]    Create and delete a pod using the RWX volume on the node ${cycles} times,
    ...    and verify the host /run/mount/utab does not leak a line per stage.
    ...
    ...    ${utab_lines_while_mounted} is the number of lines expected for the volume in
    ...    the host utab while the pod is running: 1 when the NFS mount is made in the host
    ...    mount namespace, 0 when it is made in the CSI plugin container (endpoint
    ...    network is set).
    [Arguments]    ${cycles}=5    ${utab_lines_while_mounted}=1
    ${volume_name} =    Get volume name of persistentvolumeclaim ${claim_id}
    ${baseline_total} =    Get host utab line count on node ${node_id}
    ${baseline_volume} =    Get host utab line count of volume ${volume_name} on node ${node_id}
    Should Be Equal As Integers    ${baseline_volume}    0
    FOR    ${cycle}    IN RANGE    ${cycles}
        Log To Console    RWX stage/unstage cycle ${cycle}
        Create pod 0 using persistentvolumeclaim ${claim_id} on node ${node_id}
        Wait for pod 0 running
        ${mounted} =    Get host utab line count of volume ${volume_name} on node ${node_id}
        Should Be Equal As Integers    ${mounted}    ${utab_lines_while_mounted}
        Delete pod 0
        Wait for volume ${volume_name} unmounted on node ${node_id}
        ${total} =    Get host utab line count on node ${node_id}
        ${leaked} =    Get host utab line count of volume ${volume_name} on node ${node_id}
        Should Be Equal As Integers    ${leaked}    0
        Should Be Equal As Integers    ${total}    ${baseline_total}
    END
