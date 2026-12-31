*** Settings ***
Documentation       Longhorn replica related keywords

Library             Collections
Library             ../libs/keywords/common_keywords.py
Library             ../libs/keywords/replica_keywords.py
Library             ../libs/keywords/instancemanager_keywords.py
Library             ../libs/keywords/node_keywords.py
Library             ../libs/keywords/workload_keywords.py
Library             ../libs/keywords/volume_keywords.py

*** Keywords ***
Mark replica ${replica_name} failed
    mark_replica_failed    ${replica_name}

Volume ${volume_id} should have exactly RW replicas
    [Arguments]    @{replica_names}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    Wait Until Keyword Succeeds    120s    1s    check_volume_rw_replicas    ${volume_name}    @{replica_names}

Volume ${volume_id} replica ${setting_name} should be ${setting_value}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    validate_replica_setting    ${volume_name}    ${setting_name}    ${setting_value}

There should be running replicas on node ${node_id} disk ${disk_name}
    ${node_name} =    get_node_by_index    ${node_id}
    ${disk_uuid} =    get_disk_uuid    ${node_name}    ${disk_name}
    wait_for_disk_replica_count    volume_name=    node_name=${node_name}    disk_uuid=${disk_uuid}

There should be no replica on node ${node_id} disk ${disk_name}
    ${node_name} =    get_node_by_index    ${node_id}
    ${disk_uuid} =    get_disk_uuid    ${node_name}    ${disk_name}
    wait_for_disk_replica_count    volume_name=    node_name=${node_name}    disk_uuid=${disk_uuid}    count=0

There should be ${replica_count} replicas of volume ${volume_id} on node ${node_id} disk ${disk_name}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${disk_uuid} =    get_disk_uuid    ${node_name}    ${disk_name}
    wait_for_disk_replica_count    volume_name=${volume_name}    node_name=${node_name}    disk_uuid=${disk_uuid}    count=${replica_count}

There should be no replica of volume ${volume_id} on node ${node_id} disk ${disk_name}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${disk_uuid} =    get_disk_uuid    ${node_name}    ${disk_name}
    wait_for_disk_replica_count    volume_name=${volume_name}    node_name=${node_name}    disk_uuid=${disk_uuid}    count=0

Delete replica ${replica_name}
    delete_replica_by_name    ${replica_name}

Wait for ${engine_type} replica ${replica_name} deleted from instance manager on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_replica_deleted    ${node_name}    ${replica_name}    ${engine_type}

Wait for ${engine_type} replica ${replica_name} present in instance manager on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_replica_present    ${node_name}    ${replica_name}    ${engine_type}

Get ${engine_type} replica ${replica_name} data name
    # The orphan of v1 replica data has the replica directory name, and the
    # orphan of v2 replica data has the replica name.
    IF    '${engine_type}' == 'v1'
        ${data_name} =    get_replica_directory_name    ${replica_name}
    ELSE
        ${data_name} =    Set Variable    ${replica_name}
    END
    RETURN    ${data_name}

Assert ${engine_type} replica ${replica_name} remains in instance manager on node ${node_id} for at least ${period} seconds
    ${node_name} =    get_node_by_index    ${node_id}
    # Sample after each sleep, so that the last sample is at the end of the period.
    wait_for_replica_present    ${node_name}    ${replica_name}    ${engine_type}
    FOR    ${i}    IN RANGE    ${period}
        Sleep    1
        wait_for_replica_present    ${node_name}    ${replica_name}    ${engine_type}
    END

Assert replica file size of ${resource_kind} ${resource_id} is ${expected_size}
    ${expected_bytes} =    convert_size_to_bytes    ${expected_size}    to_str=True
    ${resource_name}=    generate_name_with_suffix    ${resource_kind}    ${resource_id}
    ${volume_name}=    Run Keyword If    '${resource_kind}' == 'volume'
    ...        Set Variable    ${resource_name}
    ...    ELSE
    ...        get_workload_volume_name    ${resource_name}
    wait_for_replica_file_size    ${volume_name}    ${expected_bytes}

Wait for volume ${volume_id} replica on node ${node_id} failed
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_replica_failed    ${volume_name}    ${node_name}

Permanently crash volume ${volume_id} replica on node ${node_id}
    [Documentation]    Permanently crash the replica previously recorded by
    ...    "Record volume ${volume_id} replica name on node ${node_id}" so it
    ...    can never be reused. For v1, the replica's data directory on the
    ...    host is made immutable with `chattr -R +i`. For v2, this is not
    ...    currently implemented since there is no known way to permanently
    ...    crash a v2 replica (see `permanently_crash_replica` in
    ...    `v2_instancemanager.py`).
    ...    The node and data directory are saved as test variables first, so
    ...    that the test teardown can make the directory mutable again.
    ${node_name} =    get_node_by_index    ${node_id}
    ${replica_dir} =    get_replica_directory_name    ${original_replica_name}
    Set Test Variable    ${crashed_replica_node}    ${node_name}
    Set Test Variable    ${crashed_replica_dir}    ${replica_dir}
    permanently_crash_replica    ${node_name}    ${original_replica_name}    ${DATA_ENGINE}

Get volume ${volume_id} replica IP on node ${node_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${replica_ip} =    get_volume_replica_ip    ${volume_name}    ${node_name}
    RETURN    ${replica_ip}

Get volume ${volume_id} replica port on node ${node_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${replica_port} =    get_volume_replica_port    ${volume_name}    ${node_name}
    RETURN    ${replica_port}

Inject failures into volume ${volume_id} replicas on nodes
    [Documentation]    Inject a storage fault into the volume replicas on the nodes.
    ...    The replicas are resolved first and then failed back to back.
    ...    v1: make the replica directories immutable, which can be undone by "Restore replica directories".
    ...    v2: set the replica head lvols to read-only concurrently, which cannot be reverted. Use a disposable volume.
    [Arguments]    @{node_ids}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    @{node_names} =    Create List
    @{replica_names} =    Create List
    FOR    ${node_id}    IN    @{node_ids}
        ${node_name} =    get_node_by_index    ${node_id}
        ${replica_name} =    get_replica_name_on_node    ${volume_name}    ${node_name}
        Append To List    ${node_names}    ${node_name}
        Append To List    ${replica_names}    ${replica_name}
    END
    inject_replica_failures    ${node_names}    ${replica_names}    ${DATA_ENGINE}

Restore replica directories
    [Documentation]    Only v1 can be restored. Fails if a directory cannot be restored; the
    ...    failed ones are kept so the teardown can retry.
    restore_injected_replica_directories
