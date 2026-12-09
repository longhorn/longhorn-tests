*** Settings ***
Documentation    Snapshot Keywords

Library    ../libs/keywords/common_keywords.py
Library    ../libs/keywords/snapshot_keywords.py
Library    ../libs/keywords/csi_volume_snapshot_keywords.py

*** Keywords ***
Create snapshot CR with name ${snapshot_name} for volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    create_snapshot_cr    ${volume_name}    ${snapshot_name}

Wait for snapshot CR ${snapshot_name} ready
    wait_for_snapshot_cr_ready    ${snapshot_name}

Delete snapshot CR with name ${snapshot_name}
    delete_snapshot_cr_by_name    ${snapshot_name}

Wait for snapshot CR ${snapshot_name} deleted
    wait_for_snapshot_cr_deleted    ${snapshot_name}

Create snapshot ${snapshot_id} of volume ${volume_id}
    ${snapshot_id}=  Convert To String  ${snapshot_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    create_snapshot    ${volume_name}    ${snapshot_id}

Create snapshot ${snapshot_id} for ${workload_kind} ${workload_id} volume
    ${workload_name}=   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name}=    get_workload_volume_name    ${workload_name}
    create_snapshot    ${volume_name}    ${snapshot_id}

Delete snapshot ${snapshot_id} of volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    delete_snapshot    ${volume_name}    ${snapshot_id}

Remove snapshot ${snapshot_name} by name from volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    delete_snapshot_by_name    ${volume_name}    ${snapshot_name}

Get snapshot of volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${snapshot_name} =    get_snapshot_name    ${volume_name}
    RETURN    ${snapshot_name}

Delete snapshot ${snapshot_id} CR of volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    delete_snapshot_cr    ${volume_name}    ${snapshot_id}

Delete snapshot ${snapshot_id} of volume ${volume_id} will fail
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    Run Keyword And Expect Error    *    delete_snapshot    ${volume_name}    ${snapshot_id}

Delete snapshot ${snapshot_id} of ${workload_kind} ${workload_id} volume
    ${snapshot_id}=  Convert To String  ${snapshot_id}
    ${workload_name}=   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name}=    get_workload_volume_name    ${workload_name}
    delete_snapshot    ${volume_name}    ${snapshot_id}

Revert volume ${volume_id} to snapshot ${snapshot_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    revert_snapshot    ${volume_name}    ${snapshot_id}

Purge volume ${volume_id} snapshot
    [Arguments]    &{config}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    purge_snapshot    ${volume_name}    &{config}

Purge volume ${volume_id} snapshot should fail
    [Arguments]    ${expected_error_message}=None
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${err} =    Run Keyword And Expect Error    *    purge_snapshot    ${volume_name}
    Run Keyword If    '${expected_error_message}' != 'None'
    ...    Should Contain    ${err}    ${expected_error_message}

Wait for snapshot purge for volume ${volume_id} start
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_snapshot_purge_start    ${volume_name}

Wait for snapshot purge for volume ${volume_id} completed
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_snapshot_purge_completed    ${volume_name}

Validate snapshot ${parent_id} is parent of snapshot ${child_id} in volume ${volume_id} snapshot list
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    is_parent_of   ${volume_name}    ${parent_id}    ${child_id}

Validate snapshot ${parent_id} is parent of volume-head in volume ${volume_id} snapshot list
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    is_parent_of_volume_head   ${volume_name}    ${parent_id}

Validate snapshot ${snapshot_id} is marked as removed in volume ${volume_id} snapshot list
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    is_marked_as_removed    ${volume_name}    ${snapshot_id}

Wait for snapshot ${snapshot_id} to not be in volume ${volume_id} snapshot list
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_snapshot_to_be_not_existing    ${volume_name}    ${snapshot_id}

Validate snapshot ${snapshot_id} is not marked as removed in volume ${volume_id} snapshot list
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    is_not_marked_as_removed    ${volume_name}    ${snapshot_id}

Validate snapshot ${snapshot_id} is not in volume ${volume_id} snapshot list
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    is_not_existing    ${volume_name}    ${snapshot_id}

Validate snapshot ${snapshot_id} is in volume ${volume_id} snapshot list
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    is_existing    ${volume_name}    ${snapshot_id}

Volume ${volume_id} snapshot ${snapshot_id} size should be greater than ${size}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    snapshot_size_should_be_greater_than    ${volume_name}    ${snapshot_id}    ${size}

Volume ${volume_id} snapshot ${snapshot_id} size should be less than ${size}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    snapshot_size_should_be_less_than    ${volume_name}    ${snapshot_id}    ${size}

Volume ${volume_id} volume head size should be greater than ${size}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    volume_head_size_should_be_greater_than    ${volume_name}    ${size}

Volume ${volume_id} volume head size should be less than ${size}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    volume_head_size_should_be_less_than    ${volume_name}    ${size}

Create snapshot ${snapshot_id} of volume ${volume_id} will fail
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    Run Keyword And Expect Error    *    create_snapshot    ${volume_name}    ${snapshot_id}    waiting=False

Create ${snapshot_count} snapshot for volume ${volume_id}
    FOR    ${i}    IN RANGE    ${snapshot_count}
        Create snapshot ${i} of volume ${volume_id}
    END

Create snapshots of volume ${volume_id} every ${interval} seconds for ${duration} seconds
    [Documentation]    Snapshots that fail to be created are skipped. The
    ...    names of the snapshots that became ready are saved in
    ...    \${ready_snapshots}. Each call overwrites the saved names.
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${ready_snapshots} =    create_snapshots_periodically    ${volume_name}    ${interval}    ${duration}
    Should Not Be Empty    ${ready_snapshots}    no snapshot of volume ${volume_name} became ready
    Set Test Variable    ${ready_snapshots}

Ready snapshots of volume ${volume_id} should still exist
    [Documentation]    Checks the snapshots saved in \${ready_snapshots}.
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    snapshots_should_exist    ${volume_name}    ${ready_snapshots}

Validate snapshot ${snapshot_id} checksum of volume ${volume_id} is skipped for ${timeout} seconds
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    FOR    ${i}    IN RANGE    ${timeout}
        ${checksum} =    get_checksum    ${volume_name}    ${snapshot_id}
        Run Keyword If    '${checksum}' != ''    Fail    Snapshot ${snapshot_id} checksum should be skipped but was calculated at ${i} seconds.
        Sleep    1
    END

Wait for volume ${volume_id} snapshot ${snapshot_id} checksum to be calculated
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_snapshot_checksum_to_be_created    ${volume_name}    ${snapshot_id}

Wait for volume ${volume_id} to have ${count} system generated snapshots
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_volume_system_generated_snapshot_count    ${volume_name}    ${count}

<<<<<<< HEAD
=======
Wait for volume ${volume_id} to have ${count} active snapshots with prefix ${prefix}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_volume_active_snapshot_count_with_prefix    ${volume_name}    ${prefix}    ${count}

Wait for ${workload_kind} ${workload_id} volume to have ${count} system generated snapshots
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_volume_system_generated_snapshot_cr_count    ${volume_name}    ${count}

>>>>>>> 580398d (test(robot): add test cases Test Snapshot Cleanup Recurring Job With Detached Volume and Test Filesystem Trim Recurring Job With Detached Volume)
Wait for snapshot ${snapshot_id} of ${workload_kind} ${workload_id} volume ready
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_ready    ${volume_name}    ${snapshot_id}

Wait for snapshot ${snapshot_id} of ${workload_kind} ${workload_id} volume checksum to be calculated
    ${workload_name}=    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name}=    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_checksum_to_be_created    ${volume_name}    ${snapshot_id}

Get snapshot name of ${snapshot_id} for ${workload_kind} ${workload_id} volume
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${snapshot_name} =    get_snapshot_name    ${volume_name}    ${snapshot_id}
    [Return]    ${snapshot_name}

Longhorn snapshot associated with csi volume snapshot ${csi_volume_snapshot_id} of ${workload_kind} ${workload_id} should be created
    ${csi_volume_snapshot_name} =    generate_name_with_suffix    csi-volume-snapshot    ${csi_volume_snapshot_id}
    ${longhorn_snapshot_name} =    get_longhorn_snapshot_name_associated_with_csi_volume_snapshot    ${csi_volume_snapshot_name}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_to_be_created    ${volume_name}    ${longhorn_snapshot_name}

Longhorn snapshot associated with csi volume snapshot ${csi_volume_snapshot_id} of ${workload_kind} ${workload_id} should be deleted
    ${csi_volume_snapshot_name} =    generate_name_with_suffix    csi-volume-snapshot    ${csi_volume_snapshot_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_to_be_deleted    ${volume_name}    ${longhorn_snapshot_name}

Longhorn snapshot associated with csi volume snapshot ${csi_volume_snapshot_id} of ${workload_kind} ${workload_id} should still exist
    ${csi_volume_snapshot_name} =    generate_name_with_suffix    csi-volume-snapshot    ${csi_volume_snapshot_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_to_be_created    ${volume_name}    ${longhorn_snapshot_name}
