*** Settings ***
Documentation    Backup Keywords

Library    ../libs/keywords/common_keywords.py
Library    ../libs/keywords/backup_keywords.py

*** Keywords ***
Create backup ${backup_id} for volume ${volume_id}
    [Arguments]    &{config}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    create_backup    ${volume_name}    ${backup_id}    &{config}

Create backup ${backup_id} for ${workload_kind} ${workload_id} volume
    [Arguments]    &{config}
    ${backup_id}=  Convert To String  ${backup_id}
    ${workload_name}=   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name}=    get_workload_volume_name    ${workload_name}
    create_backup  ${volume_name}  ${backup_id}  &{config}

Create backup ${backup_id} for volume ${volume_id} should fail
    [Arguments]    &{config}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    create_backup_should_fail    ${volume_name}    ${backup_id}    &{config}

Assert backup ${backup_id} of volume ${volume_id} encryption secret is ${expected_secret}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    assert_backup_encryption_secret    ${volume_name}    ${backup_id}    ${expected_secret}

Assert latest backup of volume ${volume_id} encryption secret is ${expected_secret}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    assert_latest_backup_encryption_secret    ${volume_name}    ${expected_secret}

Assert backup ${backup_id} of ${workload_kind} ${workload_id} volume encryption secret is ${expected_secret}
    ${backup_id} =    Convert To String    ${backup_id}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    assert_backup_encryption_secret    ${volume_name}    ${backup_id}    ${expected_secret}

Verify backup list contains errors for volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    verify_errors    ${volume_name}

Verify backup list contains no error for volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    verify_no_error    ${volume_name}

Verify backup list contains backup no error for ${workload_kind} ${workload_id} volume 
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    verify_no_error    ${volume_name}

Wait for backup ${backup_id} of volume ${volume_id} to exist in backup list
    ${backup_id} =  Convert To String  ${backup_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_backup_to_exist_in_backup_list    ${backup_id}    ${volume_name}

Wait for backup ${backup_id} of ${workload_kind} ${workload_id} volume to exist in backup list
    ${backup_id} =  Convert To String  ${backup_id}
    ${workload_name}=   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name}=    get_workload_volume_name    ${workload_name}
    wait_for_backup_to_exist_in_backup_list    ${backup_id}    ${volume_name}

Delete backup volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    delete_backup_volume    ${volume_name}

Delete backup ${backup_id} of volume ${volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    delete_backup    ${volume_name}    ${backup_id}

Delete backup ${backup_id} of ${workload_kind} ${workload_id} volume
    ${backup_id} =    Convert To String    ${backup_id}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    delete_backup    ${volume_name}    ${backup_id}

Check volume ${volume_id} data is backup ${backup_id} of volume ${source_volume_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${source_volume_name} =    generate_name_with_suffix    volume    ${source_volume_id}
    ${backup_name} =    get_backup_name    ${backup_id}    ${source_volume_name}
    check_restored_volume_checksum    ${volume_name}    ${backup_name}

Check backup synced from backupstore
    assert_all_backups_before_uninstall_exist    ${backups_before_uninstall}

Volume ${volume_id} backup ${backup_id} should be able to create
    Create backup ${backup_id} for volume ${volume_id}
    Verify backup list contains no error for volume ${volume_id}
    Wait for backup ${backup_id} of volume ${volume_id} to exist in backup list

Check snapshot for backup ${backup_id} of volume ${volume_id} exists
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    check_snapshot_exists_for_backup    ${volume_name}    ${backup_id}    ${True}

Check snapshot for backup ${backup_id} of volume ${volume_id} not exist
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    check_snapshot_exists_for_backup    ${volume_name}    ${backup_id}    ${False}

Wait for backup associated with csi volume snapshot ${csi_volume_snapshot_id} of ${workload_kind} ${workload_id} to be created
    ${csi_volume_snapshot_name} =    generate_name_with_suffix    csi-volume-snapshot    ${csi_volume_snapshot_id}
    ${longhorn_snapshot_name} =    get_longhorn_snapshot_name_associated_with_csi_volume_snapshot    ${csi_volume_snapshot_name}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_backup_to_be_created    ${volume_name}    ${longhorn_snapshot_name}

Wait for backup associated with csi volume snapshot ${csi_volume_snapshot_id} of ${workload_kind} ${workload_id} to be deleted
    ${csi_volume_snapshot_name} =    generate_name_with_suffix    csi-volume-snapshot    ${csi_volume_snapshot_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_backup_to_be_deleted    ${volume_name}    ${longhorn_snapshot_name}

Wait for backup ${backup_name} ready
    wait_for_backup_ready    ${backup_name}

Wait for volume ${volume_id} backup to be created
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_volume_backup_created    ${volume_name}

Check ${workload_kind} ${workload_id} volume has created backup
    [Documentation]    Return True if a created (completed) backup of the workload volume already exists, False otherwise.
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${created} =    is_volume_backup_created    ${volume_name}
    RETURN    ${created}

Wait for volume ${volume_id} backup to be in progress
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    wait_for_backup_in_progress    ${volume_name}

Backup associated with csi volume snapshot ${csi_volume_snapshot_id} of ${workload_kind} ${workload_id} should still exist
    ${csi_volume_snapshot_name} =    generate_name_with_suffix    csi-volume-snapshot    ${csi_volume_snapshot_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    wait_for_snapshot_backup_to_be_created    ${volume_name}    ${longhorn_snapshot_name}

Verify no backup created
    wait_for_backup_count    ${0}

Verify no new backup created
    [Arguments]    ${expected_count}=${1}
    wait_for_backup_count    ${expected_count}

Delete all backups
    cleanup_backups

Verify volume ${volume_id} has ${count} backups
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    verify_backup_count    ${volume_name}    ${{int($count)}}
