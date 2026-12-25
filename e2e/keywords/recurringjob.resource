*** Settings ***
Documentation    RecurringJob Keywords

Library    Collections
Library    ../libs/keywords/common_keywords.py
Library    ../libs/keywords/recurringjob_keywords.py
Library    ../libs/keywords/volume_keywords.py
Library    ../libs/keywords/workload_keywords.py

*** Keywords ***
Create ${job_task} recurringjob ${job_id}
    [Arguments]    &{args}
    ${job_name} =   generate_name_with_suffix    ${job_task}    ${job_id}
    create_recurringjob    ${job_name}    ${job_task}    &{args}

Create snapshot and backup recurringjob for volume ${volume_id}
    Create recurringjob for volume ${volume_id} with    task=snapshot
    Create recurringjob for volume ${volume_id} with    task=backup

Create recurringjob for volume ${volume_id} with
    [Arguments]    &{config}
    ${volume_name} =   generate_name_with_suffix    volume    ${volume_id}
    create_recurringjob_for_volume    ${volume_name}    &{config}

Create recurringjob with task ${job_task} for ${workload_kind} ${workload_id} volume
    [Arguments]    &{config}
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    # the job name is limited to 40 characters, so don't use the pvc-xxx volume name
    ${job_name} =    generate_name_with_suffix    ${job_task}    ${workload_id}
    create_recurringjob_for_volume    ${volume_name}    task=${job_task}    job_name=${job_name}    &{config}

Wait for recurringjob ${job_task} of ${workload_kind} ${workload_id} volume to finish without error
    ${job_name} =    generate_name_with_suffix    ${job_task}    ${workload_id}
    wait_for_recurringjob_pod_completion_without_error    ${job_name}

Check recurringjobs for volume ${volume_id} work
    ${volume_name} =   generate_name_with_suffix    volume    ${volume_id}
    check_recurringjobs_work    ${volume_name}

Check volume of ${workload_kind} ${workload_id} has recurringjob ${job_name}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    check_volume_has_recurringjob    ${volume_name}    ${job_name}

Check volume of ${workload_kind} ${workload_id} has recurringjob group ${job_group_name}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    check_volume_has_recurringjob_group    ${volume_name}    ${job_group_name}

Check ${job_task} recurringjob ${job_name} work for volume of ${workload_kind} ${workload_id}
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    check_recurringjob_work_for_volume    ${job_name}    ${job_task}    ${volume_name}

Create system-backup recurringjob ${job_id}
    [Arguments]    &{config}

    ${job_name} =   generate_name_with_suffix    system-backup    ${job_id}
    create_system_backup_recurringjob    ${job_name}    &{config}

Wait for recurringjob ${job_id} created systembackup to reach ${expected_state} state
    ${job_name} =   generate_name_with_suffix    system-backup    ${job_id}
    wait_for_recurringjob_created_systembackup_state    ${job_name}    ${expected_state}

Assert recurringjob ${job_id} ${created_condition} backup for volume ${volume_id}
    [Arguments]    &{args}

    ${job_name} =   generate_name_with_suffix    system-backup    ${job_id}
    ${volume_name} =   generate_name_with_suffix    volume    ${volume_id}
    IF    "${created_condition}" == "created"
        assert_recurringjob_created_backup_for_volume    ${volume_name}    ${job_name}
    ELSE IF    "${created_condition}" == "not created"
        Run Keyword And Expect Error    *    assert_recurringjob_created_backup_for_volume    ${volume_name}    ${job_name}    retry_count=60
    ELSE
        Fail    Invalid created_condition: ${created_condition}
    END

Wait for ${job_task} recurringjob ${job_id} to complete without error
    ${job_name} =   generate_name_with_suffix    ${job_task}    ${job_id}
    wait_for_recurringjob_pod_completion_without_error    ${job_name}

Wait for ${job_task} recurringjob ${job_id} complete
    ${job_name} =   generate_name_with_suffix    ${job_task}    ${job_id}
    wait_for_recurringjob_pod_completion    ${job_name}

There should be ${concurrency} jobs created concurrently for ${job_task} recurringjob ${job_id}
    ${job_name} =   generate_name_with_suffix    ${job_task}    ${job_id}
    check_recurringjob_concurrency    ${job_name}    ${concurrency}

Update ${job_task} recurringjob ${job_id}
    [Arguments]    &{args}
    ${job_name} =   generate_name_with_suffix    ${job_task}    ${job_id}
    update_recurringjob    ${job_name}    &{args}
Wait for ${job_task} recurringjob ${job_id} started
    ${job_name} =   generate_name_with_suffix    ${job_task}    ${job_id}
    ${job_pod_name} =   wait_for_recurringjob_pod_create    ${job_name}

Wait until new pod for ${job_task} recurringjob ${job_id} is created
    ${job_name} =   generate_name_with_suffix    ${job_task}    ${job_id}
    wait_for_recurringjob_pod_create    ${job_name}

Wait for recurringjob ${job_id} to have ${count} systembackups in ${state} state
    ${job_name} =    generate_name_with_suffix    system-backup    ${job_id}
    ${backup_names} =    wait_for_recurringjob_systembackups    ${job_name}    ${count}    ${state}
    RETURN    ${backup_names}

Wait for next systembackup created by recurringjob ${job_id}
    ${job_name} =    generate_name_with_suffix    system-backup    ${job_id}
    ${backup_name} =    wait_for_next_recurringjob_systembackup    ${job_name}
    RETURN    ${backup_name}

Verify recurringjob ${job_id} retains systembackups
    [Arguments]    @{backup_names}
    ${job_name} =    generate_name_with_suffix    system-backup    ${job_id}
    wait_for_recurringjob_retained_systembackups    ${job_name}    @{backup_names}

Wait for recurringjob ${job_id} systembackup ${backup_name} to reach ${state} state
    ${job_name} =    generate_name_with_suffix    system-backup    ${job_id}
    wait_for_recurringjob_systembackup_state    ${job_name}    ${backup_name}    ${state}
