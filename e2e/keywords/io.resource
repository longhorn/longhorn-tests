*** Settings ***
Library             ../libs/keywords/io_keywords.py
Library             ../libs/keywords/instancemanager_keywords.py
Library             ../libs/keywords/common_keywords.py
Library             ../libs/keywords/node_keywords.py
Library             ../libs/keywords/workload_keywords.py

*** Keywords ***
Create dm linear device from block device ${block_disk_path} as ${dm_device_name} on node ${node_id}
    [Documentation]    Create a dm linear device from a raw block device (without formatting/mounting).
    ${node_name} =    get_node_by_index    ${node_id}
    ${result} =    setup_dm_linear_device_from_block_disk    ${block_disk_path}    ${dm_device_name}    ${node_name}
    Set Test Variable    ${dm_sectors}    ${result}[sectors]
    RETURN    ${result}

Create and mount dm disk from block device ${block_disk_path} as ${dm_device_name} on node ${node_id} to ${mount_point}
    [Documentation]    Create a dm linear device from a raw block device, format it as ext4, and mount it.
    ${node_name} =    get_node_by_index    ${node_id}
    ${result} =    setup_dm_linear_device_from_block_disk    ${block_disk_path}    ${dm_device_name}    ${node_name}
    Set Test Variable    ${dm_sectors}    ${result}[sectors]
    format_and_mount_dm_device    ${dm_device_name}    ${mount_point}    ${node_name}
    RETURN    ${result}

Switch dm device to error mode
    [Documentation]    Switch the dm device to the error target to simulate disk I/O errors.
    [Arguments]    ${dm_device_name}    ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    switch_dm_device_to_error    ${dm_device_name}    ${dm_sectors}    ${node_name}

Switch dm device to linear mode
    [Documentation]    Switch the dm device to linear mode
    [Arguments]    ${dm_device_name}    ${node_id}    ${block_device_path}
    ${node_name} =    get_node_by_index    ${node_id}
    switch_dm_device_to_linear    ${dm_device_name}    ${block_device_path}    ${dm_sectors}    ${node_name}

Force unmount dm disk at ${mount_point} on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    force_unmount_dm_device    ${mount_point}    ${node_name}

Cleanup dm disk ${dm_device_name} on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    cleanup_dm_device    ${dm_device_name}    ${node_name}

Wipe block device ${block_device_path} on node ${node_id}
    [Documentation]    Wipe filesystem and partition signatures from a block device.
    ${node_name} =    get_node_by_index    ${node_id}
    wipe_block_device_signatures    ${block_device_path}    ${node_name}

Start fsync writer on ${workload_kind} ${workload_id}
    [Documentation]    Start a background fsync writer that tracks max per-write latency in memory.
    ...    Returns the pod name the writer was started on, to be passed to
    ...    "Assert no IO stall on pod ... greater than ... seconds" later.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    get_workload_pod_name    ${workload_name}
    start_fsync_writer    ${pod_name}
    RETURN    ${pod_name}

Start fsync writer on ${workload_kind} ${workload_id} pod not on node ${node_name}
    [Documentation]    Start a background fsync writer on a pod of the workload that is
    ...    not scheduled on ${node_name}, so the writer keeps running even after that
    ...    node is powered off (e.g. to observe a share-manager failover outage).
    ...    Returns the pod name the writer was started on.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    get_workload_pod_name_not_on_node    ${workload_name}    ${node_name}
    start_fsync_writer    ${pod_name}
    RETURN    ${pod_name}

Start fsync writer on all ${workload_kind} ${workload_id} pods
    [Documentation]    Start a background fsync writer on every pod of the workload.
    ...    Returns the list of pod names the writers were started on, to be passed to
    ...    "Assert no IO stall on pod ... greater than ... seconds" for each pod.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_names} =    get_workload_pod_names    ${workload_name}
    FOR    ${pod_name}    IN    @{pod_names}
        start_fsync_writer    ${pod_name}
    END
    RETURN    ${pod_names}

Assert no IO stall on pod ${pod_name} greater than ${threshold_sec} seconds
    assert_no_io_stall    ${pod_name}    ${threshold_sec}

Assert no IO stall on ${workload_kind} ${workload_id} greater than ${threshold_sec} seconds
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    get_workload_pod_name    ${workload_name}
    assert_no_io_stall    ${pod_name}    ${threshold_sec}

Create loop block disk ${disk_name} on all worker nodes
    [Documentation]    Create a file-backed loop device on every worker node and add it to
    ...    Longhorn as block disk ${disk_name}. A loop device reports a write back cache,
    ...    so the FLUSH requests it receives are counted in /sys/block, which the node's
    ...    real disk may not do.
    ${worker_nodes} =    get_worker_nodes
    FOR    ${node_name}    IN    @{worker_nodes}
        ${loop_path} =    setup_loop_block_device    ${node_name}    ${disk_name}
        add_disk    ${disk_name}    ${node_name}    block    ${loop_path}
    END

Detach loop block disk ${disk_name} on all worker nodes
    [Documentation]    Detach the loop devices created by "Create loop block disk" and
    ...    remove their backing files. The Longhorn disk must already be deleted.
    ${worker_nodes} =    get_worker_nodes
    FOR    ${node_name}    IN    @{worker_nodes}
        cleanup_loop_block_device    ${node_name}    ${disk_name}
    END

Get replica disk flush counts of ${workload_kind} ${workload_id} volume
    [Documentation]    Return {node: flush count} read from /sys/block for the disk
    ...    behind each replica of the workload's volume.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${counts} =    get_replica_disk_flush_counts    ${volume_name}
    RETURN    ${counts}

Run fdatasync fio in ${workload_kind} ${workload_id} for ${runtime_sec} seconds
    [Documentation]    Run 4k random writes with one fdatasync per write against the
    ...    block volume of the workload pod. Returns the number of fdatasyncs issued.
    ${workload_name} =    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${pod_name} =    get_workload_pod_name    ${workload_name}
    ${fdatasyncs} =    run_fdatasync_fio_in_pod    ${pod_name}    ${runtime_sec}
    RETURN    ${fdatasyncs}

Replica disk flush counts should follow fdatasyncs
    [Arguments]    ${before}    ${after}    ${fdatasyncs}
    assert_flush_counts_follow_fdatasyncs    ${before}    ${after}    ${fdatasyncs}
