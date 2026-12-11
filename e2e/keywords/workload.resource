*** Settings ***
Documentation    Workload Keywords

Library    Collections
Library    String
Library    DateTime
Library    ../libs/keywords/common_keywords.py
Library    ../libs/keywords/volume_keywords.py
Library    ../libs/keywords/workload_keywords.py
Library    ../libs/keywords/host_keywords.py
Library    ../libs/keywords/replica_keywords.py
Library    ../libs/keywords/instancemanager_keywords.py

*** Keywords ***
Wait for pod deleted
    [Arguments]    ${pod_name}    ${namespace}=default
    wait_until_pod_deleted    ${pod_name}    ${namespace}

Create pod ${pod_id} using volume ${volume_id}
    [Arguments]    &{config}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    ${claim_name} =    generate_name_with_suffix    volume    ${volume_id}
    create_pod    ${pod_name}    ${claim_name}    &{config}

Create pod ${pod_id} using persistentvolumeclaim ${claim_id}
    [Arguments]    &{config}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    ${claim_name} =    generate_name_with_suffix    claim    ${claim_id}
    create_pod    ${pod_name}    ${claim_name}    &{config}

Assert block device size in pod ${pod_id} is ${size}
    ${expected_bytes} =    convert_size_to_bytes    ${size}    to_str=True
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    wait_for_block_device_size_in_pod    ${pod_name}    ${expected_bytes}

Wait for pod ${pod_id} deleted
    [Documentation]    Wait for a pod to disappear
    [Arguments]    ${namespace}=default    ${timeout}=120s
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    execute_command    kubectl wait -n ${namespace} --for=delete pod/${pod_name} --timeout=${timeout}

Wait for pod ${pod_id} running
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    wait_for_workload_pods_running    ${pod_name}

Wait for ${workload_kind} ${workload_id} pods running
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_workload_pods_running    ${workload_name}

Delete pod of ${workload_kind} ${workload_id}
    [Arguments]    &{config}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    get_workload_pod_name    ${workload_name}
    delete_pod    ${pod_name}    &{config}

Delete pod ${pod_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    delete_pod    ${pod_name}

Delete pod ${pod_id} to detach volume ${volume_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    delete_pod    ${pod_name}

Keep writing data to pod of ${workload_kind} ${workload_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    keep_writing_workload_pod_data    ${workload_name}

Stop writing data to pod of ${workload_kind} ${workload_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    stop_writing_workload_pod_data    ${workload_name}

Keep writing data to pod ${pod_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    keep_writing_workload_pod_data    ${pod_name}

Write ${size} MB data to file ${file_name} in pod ${pod_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    write_workload_pod_random_data    ${pod_name}    ${size}    ${file_name}

Write ${size} GB large data to file ${file_name} in pod ${pod_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    write_workload_pod_large_data    ${pod_name}    ${size}    ${file_name}

Run commands in ${workload_kind} ${workload_id}
    [Arguments]    &{config}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    run_commands_workload_pod    ${workload_name}    &{config}

Check pod ${pod_id} data in file ${file_name} is intact
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    check_workload_pod_data_checksum    ${pod_name}    ${file_name}

Record file ${file_name} checksum in pod ${pod_id} as checksum ${checksum_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    ${checksum} =    get_workload_pod_data_checksum   ${pod_name}    ${file_name}
    Set To Dictionary    ${volume_checksums}    ${checksum_id}    ${checksum}

Record file ${file_name} checksum in ${workload_kind} ${workload_id} as checksum ${checksum_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${checksum} =    get_workload_pod_data_checksum   ${workload_name}    ${file_name}
    Set To Dictionary    ${volume_checksums}    ${checksum_id}    ${checksum}

Check pod ${pod_id} file ${file_name} checksum matches checksum ${checksum_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    ${expected_checksum} =    Get From Dictionary    ${volume_checksums}    ${checksum_id}
    check_workload_pod_data_checksum    ${pod_name}    ${file_name}    ${expected_checksum}

Check ${workload_kind} ${workload_id} file ${file_name} checksum matches checksum ${checksum_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${expected_checksum} =    Get From Dictionary    ${volume_checksums}    ${checksum_id}
    check_workload_pod_data_checksum    ${workload_name}    ${file_name}    ${expected_checksum}

Check pod ${pod_id} file ${file_name} has checksum ${expected_checksum}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    check_workload_pod_data_checksum    ${pod_name}    ${file_name}    ${expected_checksum}

Check file ${file_name} exists in pod ${pod_id}
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    ${result}=    check_workload_pod_data_exists    ${pod_name}    ${file_name}
    Should Be True    ${result}

Check pod ${pod_id} works
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    write_workload_pod_random_data    ${pod_name}    1024    random-data
    check_workload_pod_data_checksum    ${pod_name}    random-data

Check pod ${pod_id} did not restart
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    check_workload_pod_did_not_restart    ${pod_name}

Check ${workload_kind} ${workload_id} pods did not restart
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    check_workload_pod_did_not_restart    ${workload_name}

Power off volume node of ${workload_kind} ${workload_id} for ${duration} minutes
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_volume_node    ${volume_name}
    Append to list    ${powered_off_nodes}    ${node_name}
    reboot_node_by_name    ${node_name}    ${duration}
    Remove Values From List    ${powered_off_nodes}    ${node_name}

Power off volume node of ${workload_kind} ${workload_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${powered_off_node} =    get_volume_node    ${volume_name}
    Append to list      ${powered_off_nodes}     ${powered_off_node}
    ${last_volume_node} =    get_volume_node    ${volume_name}
    power_off_volume_node    ${volume_name}
    Set Test Variable    ${last_volume_node}

Power off volume node of ${workload_kind} ${workload_id} without waiting
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${powered_off_node} =    get_volume_node    ${volume_name}
    Append to list      ${powered_off_nodes}     ${powered_off_node}
    ${last_volume_node} =    get_volume_node    ${volume_name}
    power_off_volume_node    ${volume_name}    waiting=False
    Set Test Variable    ${last_volume_node}

Reboot volume node of ${workload_kind} ${workload_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_volume_node    ${volume_name}
    Append to list    ${powered_off_nodes}    ${node_name}
    reboot_node_by_name    ${node_name}
    Remove Values From List    ${powered_off_nodes}    ${node_name}

Get volume name of ${workload_kind} ${workload_id}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    RETURN    ${volume_name}

Get ${workload_kind} ${workload_id} pod node names
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${node_names} =    get_all_workload_node_names    ${workload_name}
    RETURN    ${node_names}

Get pod name of ${workload_kind} ${workload_id}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    get_workload_pod_name    ${workload_name}
    RETURN    ${pod_name}

Get pod names of ${workload_kind} ${workload_id}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_names} =    get_workload_pod_names    ${workload_name}
    RETURN    ${pod_names}

Get pod name of ${workload_kind} ${workload_id} not on node ${node_name}
    [Documentation]    Return a pod of the workload that is not scheduled on ${node_name}.
    ...    Useful for picking a pod that will survive powering off that node, e.g. to
    ...    keep an fsync writer running through a share-manager failover.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    get_workload_pod_name_not_on_node    ${workload_name}    ${node_name}
    RETURN    ${pod_name}

Wait for volume of ${workload_kind} ${workload_id} degraded
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_degraded    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} detached
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_detached    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} attached
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_attached    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} healthy
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_workload_volume_healthy    ${workload_name}

Wait for volume engine of ${workload_kind} ${workload_id} size to be ${size}
    [Documentation]    Wait for engine.spec.volumeSize and engine.status.currentSize to equal the size
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_expand_to_size    ${volume_name}    ${size}

Wait until volume of ${workload_kind} ${workload_id} replica rebuilding started on ${replica_locality}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_replica_rebuilding_to_start_on_node    ${volume_name}    ${replica_locality}

Wait until volume of ${workload_kind} ${workload_id} replica rebuilding completed on ${replica_locality}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_replica_rebuilding_to_complete_on_node    ${volume_name}    ${replica_locality}

Wait for volume of ${workload_kind} ${workload_id} attached and unknown
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_unknown    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} not healthy
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_robustness_not    ${volume_name}    healthy

Wait for volume of ${workload_kind} ${workload_id} faulted
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_faulted    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} attaching
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_attaching    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} stuck in state attaching
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_stuck_attaching    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} attached and degraded
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_degraded    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} attached and healthy
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_healthy    ${volume_name}

Wait for volume of ${workload_kind} ${workload_id} attached to the original node and degraded
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_degraded    ${volume_name}
    wait_for_volume_attached_to_node    ${volume_name}    ${last_volume_node}

Wait for volume of ${workload_kind} ${workload_id} attached to another node and degraded
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_degraded    ${volume_name}
    wait_for_volume_not_attached_to_node    ${volume_name}    ${last_volume_node}

Wait for volume of ${workload_kind} ${workload_id} attached to another node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_attached    ${volume_name}
    wait_for_volume_not_attached_to_node   ${volume_name}    ${last_volume_node}

Delete replica of ${workload_kind} ${workload_id} volume on ${replica_locality}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    delete_replica_on_node    ${volume_name}    ${replica_locality}

Wait for ${workload_kind} ${workload_id} pods container creating or running
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_workload_pods_container_creating_or_running    ${workload_name}

Wait for ${workload_kind} ${workload_id} pods recreated
    [Arguments]    ${namespace}=default
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_workload_pods_recreated    ${workload_name}    ${workload_kind}    ${namespace}

Wait for workloads pods stable
    [Arguments]    @{args}
    @{workload_list} =    Create List
    FOR    ${arg}    IN    @{args}
        @{workload} =    Split String    ${arg}
        ${workload_name} =    generate_name_with_suffix    ${workload}[0]    ${workload}[1]
        Append To List    ${workload_list}    ${workload_name}
    END
    wait_for_workloads_pods_stably_running    ${workload_list}

Delete replica of ${workload_kind} ${workload_id} volume on all ${replica_locality}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    delete_replica_on_nodes    ${volume_name}    ${replica_locality}

Update volume of ${workload_kind} ${workload_id} replica count to ${replica_count}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    update_volume_spec    ${volume_name}    numberOfReplicas    ${replica_count}

Wait for ${workload_kind} ${workload_id} pod stuck in ${expect_state} on the original node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_pod_kept_in_state    ${workload_name}    ${expect_state}
    wait_for_workload_pod_on_node    ${workload_name}    ${last_volume_node}

Wait for ${workload_kind} ${workload_id} pods restarted
    [Arguments]    ${timeout}=${None}
    [Documentation]    Return True if all pods restarted within the retries, False otherwise.
    ...    ${timeout} is the number of retries, the default retry count is used if it is not set.
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${restarted} =    wait_for_workload_pods_restarted    ${workload_name}    ${timeout}
    RETURN    ${restarted}

Wait for ${workload_kind} ${workload_id} pod stuck in ${expect_state}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_pod_kept_in_state    ${workload_name}    ${expect_state}

Wait for ${workload_kind} ${workload_id} pod stuck in ${expect_state} on another node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_pod_kept_in_state    ${workload_name}    ${expect_state}
    wait_for_workload_pod_not_on_node    ${workload_name}    ${last_volume_node}

Check ${workload_kind} ${workload_id} pod is ${expect_state} on the original node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_pod_kept_in_state    ${workload_name}    ${expect_state}
    wait_for_workload_pod_on_node    ${workload_name}    ${last_volume_node}

Wait for ${workload_kind} ${workload_id} pod is ${expect_state} on another node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_pod_kept_in_state    ${workload_name}    ${expect_state}
    wait_for_workload_pod_not_on_node    ${workload_name}    ${last_volume_node}

Trim ${workload_kind} ${workload_id} volume should ${condition}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}

    IF    $condition == "fail"
        trim_workload_volume_filesystem    ${workload_name}    is_expect_fail=True
    ELSE IF    $condition == "pass"
        trim_workload_volume_filesystem    ${workload_name}    is_expect_fail=False
    ELSE
        Fail    "Invalid condition value: ${condition}"
    END

Delete Longhorn ${workload_kind} ${workload_name} pod on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}

    IF    '${workload_name}' == 'engine-image'
        ${label_selector} =    Set Variable    longhorn.io/component=engine-image
    ELSE IF    '${workload_name}' == 'instance-manager'
        ${label_selector} =    Set Variable    longhorn.io/component=instance-manager
    ELSE
        ${label_selector} =    Set Variable    ${EMPTY}
    END
    ${longhorn_namespace} =    get_longhorn_namespace
    delete_workload_pod_on_node    ${workload_name}    ${node_name}    ${longhorn_namespace}    ${label_selector}

Wait for Longhorn ${workload_kind} ${workload_name} pod on node ${node_id} deleted
    ${node_name} =    get_node_by_index    ${node_id}
    ${longhorn_namespace} =    get_longhorn_namespace
    wait_for_workload_pod_deleted_on_node    ${workload_name}    ${node_name}    ${longhorn_namespace}

Delete Longhorn ${workload_kind} ${workload_name} pod on all nodes
    ${node_names} =    list_node_names_by_role    worker

    ${longhorn_namespace} =    get_longhorn_namespace
    FOR    ${node_name}    IN    @{node_names}
        delete_workload_pod_on_node    ${workload_name}    ${node_name}    ${longhorn_namespace}
    END

Delete Longhorn ${workload_kind} ${workload_name} pod on all nodes simultaneously
    ${node_names} =    list_node_names_by_role    worker

    ${longhorn_namespace} =    get_longhorn_namespace
    FOR    ${node_name}    IN    @{node_names}
        delete_workload_pod_on_node    ${workload_name}    ${node_name}    ${longhorn_namespace}    wait=${False}
    END

Delete Longhorn ${workload_kind} ${workload_name} pod
    ${longhorn_namespace} =    get_longhorn_namespace
    ${pod_name} =    get_workload_pod_name    ${workload_name}    ${longhorn_namespace}
    Log    ${pod_name}
    delete_pod    ${pod_name}     ${longhorn_namespace}

Record ${workload_kind} ${workload_id} Kubernetes VolumeAttachment
    [Documentation]    Record the attached Kubernetes CSI VolumeAttachment before node failure.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_attachment_name} =    get_workload_kubernetes_volume_attachment    ${workload_name}
    Set Test Variable    ${volume_attachment_name}

Kubernetes volume attachment should exist
    workload_keywords.kubernetes_volume_attachment_should_exist    ${volume_attachment_name}

Wait for Kubernetes volume attachment deleted
    workload_keywords.wait_for_kubernetes_volume_attachment_deleted    ${volume_attachment_name}

Force delete ${workload_kind} ${workload_id} pod on the original node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    delete_workload_pod_on_node    ${workload_name}    ${last_volume_node}    default

Check volume of ${workload_kind} ${workload_id} replica on node ${node_id} disk ${disk_name}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_node_by_index    ${node_id}
    ${disk_uuid} =    get_disk_uuid    ${node_name}    ${disk_name}
    wait_for_disk_replica_count    volume_name=${volume_name}    node_name=${node_name}    disk_uuid=${disk_uuid}

Expand ${workload_kind} ${workload_id} volume to ${size}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${new_size} =    convert_size_to_bytes    ${size}

    expand_workload_claim_size    ${workload_name}    ${new_size}

Expand ${workload_kind} ${workload_id} volume with additional ${size}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${new_size} =    convert_size_to_bytes    ${size}

    expand_workload_claim_size_with_additional_bytes    ${workload_name}    ${new_size}

Expand ${workload_kind} ${workload_id} volume more than storage maximum size should fail
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_volume_node    ${volume_name}
    ${max_size} =    get_volume_node_disk_storage_maximum    ${volume_name}    ${node_name}
    ${new_size} =    evaluate    ${max_size} + 1

    Run Keyword And Expect Error    Failed to expand*    expand_workload_claim_size    ${workload_name}    ${new_size}    skip_retry=True

Assert volume size of ${workload_kind} ${workload_id} remains ${size} for at least ${period} seconds
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    FOR    ${i}    IN RANGE    ${period}
        ${expected_size_byte} =    convert_size_to_bytes    ${size}    to_str=True
        ${current_size_byte} =    get_volume_size    ${volume_name}
        Should Be Equal    ${current_size_byte}    ${expected_size_byte}
        Sleep    1
    END

Upgrade volume ${workload_kind} ${workload_id} engine to ${custom_engine_image}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    upgrade_engine_image    ${volume_name}    ${custom_engine_image}
    wait_for_engine_image_upgrade_completed    ${volume_name}    ${custom_engine_image}

Record ${workload_kind} ${workload_id} pod uid
    [Arguments]    ${namespace}=default
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_uid} =    get_workload_pod_uid    ${workload_name}    ${namespace}
    Should Not Be Empty    ${pod_uid}
    RETURN    ${pod_uid}

Request volume remount for ${workload_kind} ${workload_id}
    [Documentation]    Patch the volume remount request and return the original pod name.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    request_workload_volume_remount    ${workload_name}
    RETURN    ${pod_name}

Record ${workload_kind} ${workload_id} pod UIDs
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_uids} =    get_workload_pod_uids    ${workload_name}
    # [Return]    ${pod_uids}
    Set Test Variable    ${recorded_pod_uids}    ${pod_uids}

Assert pod UIDs of ${workload_kind} ${workload_id} remain unchanged
    [Arguments]    ${num_checks}

    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    FOR    ${i}    IN RANGE    ${num_checks}
        Log To Console    Checking pod UIDs of ${workload_name} remain unchanged ...(${i + 1}/${num_checks})
        ${pod_uids} =    get_workload_pod_uids    ${workload_name}
        Should Be Equal As Strings    ${pod_uids}    ${recorded_pod_uids}
        Sleep    1
    END

Assert filesystem size in ${workload_kind} ${workload_id} is ${size}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${expected_size_byte} =    convert_size_to_bytes    ${size}    to_str=True
    wait_for_filesystem_size_in_workload    ${workload_name}    ${expected_size_byte}

Check ${workload_kind} ${workload_id} pods not restarted
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    check_workload_pods_not_restarted    ${workload_name}

Check ${workload_kind} ${workload_id} pods not recreated
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    check_workload_pods_not_recreated    ${workload_kind}    ${workload_name}

Rollout restart ${workload_kind} ${workload_id} in namespace ${namespace}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    rollout_restart_workload    ${workload_kind}    ${workload_name}    ${namespace}

Wait for rollout of ${workload_kind} ${workload_id} in namespace ${namespace} to complete
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    rollout_status_workload    ${workload_kind}    ${workload_name}    ${namespace}

Volume of ${workload_kind} ${workload_id} actual size should be less than ${size}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_actual_size_less_than    ${volume_name}    ${size}

Volume of ${workload_kind} ${workload_id} actual size should be greater than ${size}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_actual_size_greater_than    ${volume_name}    ${size}

Check volume of ${workload_kind} ${workload_id} kept in degraded
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    FOR    ${i}    IN RANGE    ${VOLUME_STATE_CHECK_TIMEOUT}
        wait_for_volume_degraded    ${volume_name}
        Sleep    ${RETRY_INTERVAL}
    END

Check volume of ${workload_kind} ${workload_id} kept in attaching
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    FOR    ${i}    IN RANGE    ${VOLUME_STATE_CHECK_TIMEOUT}
        wait_for_volume_attaching    ${volume_name}
        Sleep    ${RETRY_INTERVAL}
    END

Check volume of ${workload_kind} ${workload_id} kept in detached
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    FOR    ${i}    IN RANGE    ${VOLUME_STATE_CHECK_TIMEOUT}
        wait_for_volume_detached    ${volume_name}
        Sleep    ${RETRY_INTERVAL}
    END

Check volume of ${workload_kind} ${workload_id} kept in faulted
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    FOR    ${i}    IN RANGE    ${VOLUME_STATE_CHECK_TIMEOUT}
        wait_for_volume_faulted    ${volume_name}
        Sleep    ${RETRY_INTERVAL}
    END

Start fio write with crc32c verify in ${workload_kind} ${workload_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    start_fio_write_with_verify_in_workload    ${workload_name}
    Wait Until Keyword Succeeds    1 minute    2 seconds    Check fio running in ${workload_kind} ${workload_id}

Check fio running in ${workload_kind} ${workload_id}
    ${workload_name}=    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pods}=    get_workload_pod_names    ${workload_name}
    Run command and expect output
    ...    kubectl exec ${pods}[0] -- sh -c 'pgrep -x fio >/dev/null && echo fio-running'
    ...    fio-running

Stop fio in ${workload_kind} ${workload_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    stop_fio_in_workload    ${workload_name}

Verify fio crc32c data in ${workload_kind} ${workload_id} have no errors
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    verify_fio_data_integrity_in_workload    ${workload_name}

Start continuous fio write with crc32c verify in ${workload_kind} ${workload_id} for ${runtime}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    start_continuous_fio_write_with_verify_in_workload    ${workload_name}    ${runtime}

Start continuous fio write with crc32c verify in all pods of ${workload_kind} ${workload_id} for ${runtime}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    start_continuous_fio_write_with_verify_in_workload    ${workload_name}    ${runtime}    all_pods=${TRUE}

Start continuous fio write with crc32c verify on block device in ${workload_kind} ${workload_id} for ${runtime}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    start_continuous_fio_write_with_verify_in_workload    ${workload_name}    ${runtime}    block_device=${TRUE}

Wait for continuous fio in ${workload_kind} ${workload_id} to complete
    [Arguments]    ${runtime}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_continuous_fio_completed_in_workload    ${workload_name}    ${runtime}

Wait for continuous fio in all pods of ${workload_kind} ${workload_id} to complete
    [Arguments]    ${runtime}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    wait_for_continuous_fio_completed_in_workload    ${workload_name}    ${runtime}    all_pods=${TRUE}

Verify continuous fio crc32c data in ${workload_kind} ${workload_id} have no errors
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    verify_continuous_fio_data_integrity_in_workload    ${workload_name}

Verify continuous fio crc32c data in all pods of ${workload_kind} ${workload_id} have no errors
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    verify_continuous_fio_data_integrity_in_workload    ${workload_name}    all_pods=${TRUE}

Update volume of ${workload_kind} ${workload_id} engineNodeID to node ${node_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_node_by_index    ${node_id}
    update_volume_spec    ${volume_name}    engineNodeID    ${node_name}

Volume of ${workload_kind} ${workload_id} should be attached to node ${node_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${expected_node_name} =    get_node_by_index    ${node_id}
    ${expected_node_name} =    get_node_by_index    ${node_id}
    wait_for_volume_attached_to_node    ${volume_name}    ${expected_node_name}

Volume of ${workload_kind} ${workload_id} engine CR and enginefrontend CR should be on same node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_engine_and_enginefrontend_same_node    ${volume_name}

Volume of ${workload_kind} ${workload_id} engine CR should be on node ${node_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${expected_node_name} =    get_node_by_index    ${node_id}
    wait_for_volume_engine_node    ${volume_name}    ${expected_node_name}

Volume of ${workload_kind} ${workload_id} enginefrontend CR should be on node ${node_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${expected_node_name} =    get_node_by_index    ${node_id}
    wait_for_volume_enginefrontend_node    ${volume_name}    ${expected_node_name}

Mark volume monitoring start time for ${workload_kind} ${workload_id}
    ${monitoring_start_time}=    Get Current Date    result_format=datetime
    Log    Volume monitoring started at ${monitoring_start_time}
    Set Test Variable    ${volume_monitoring_start_time}    ${monitoring_start_time}

Volume of ${workload_kind} ${workload_id} should never have detached during test
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    verify_volume_never_detached_during_test    ${volume_name}    ${volume_monitoring_start_time}

Volume of ${workload_kind} ${workload_id} ${field_name} should be ${field_value}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_status    ${volume_name}    ${field_name}    ${field_value}
