*** Settings ***
Documentation       Common keywords

Library             ../libs/keywords/network_keywords.py
Library             ../libs/keywords/workload_keywords.py
Library             ../libs/keywords/volume_keywords.py
Library             ../libs/keywords/engine_keywords.py

*** Variables ***


*** Keywords ***
Partition global manager ${pod_name} from API server
    partition_global_manager_from_api_server    ${pod_name}

Remove global manager API partition
    cleanup_global_manager_api_partition

Disconnect volume node network of ${workload_kind} ${workload_id} for ${duration} seconds
    [Documentation]    Disconnect network on the node where workload volume is attached.
    ...                Example: Disconnect volume node network of deployment 0 for 100 seconds
    ...                Example: Disconnect volume node network of statefulset 0 for 100 seconds
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_volume_node    ${volume_name}
    disconnect_node_network    ${node_name}    ${duration}

Disconnect volume nodes network for ${duration} seconds
    [Arguments]    @{args}
    @{node_list} =    Create List
    FOR    ${arg}    IN    @{args}
        @{workload} =    Split String    ${arg}
        ${workload_name} =    generate_name_with_suffix    ${workload}[0]    ${workload}[1]
        ${volume_name} =    get_workload_volume_name    ${workload_name}
        ${node_name} =    get_volume_node    ${volume_name}
        Append To List    ${node_list}    ${node_name}
    END
    disconnect_network_on_nodes    ${duration}    ${node_list}

Disconnect volume node network of ${workload_kind} ${workload_id} for ${duration} seconds without waiting for completion
    [Documentation]    Disconnect network on the node where workload volume is attached without waiting for completion.
    ...                Example: Disconnect volume node network of statefulset 0 for 100 seconds without waiting for completion
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_volume_node    ${volume_name}
    ${network_block_pod_name} =    disconnect_node_network    ${node_name}    ${duration}    wait=${False}
    Set Test Variable    ${network_block_pod_name}

Drop instance-manager egress traffic of statefulset ${statefulset_id} for ${duration} seconds without waiting for completion
    ${workload_name} =   generate_name_with_suffix    statefulset    ${statefulset_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${instance_manager_name} =    get_engine_instance_manager_name    ${volume_name}
    drop_pod_egress_traffic    ${instance_manager_name}   ${duration}

Disconnect volume ${volume_id} node network for ${duration} seconds without waiting for completion
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_volume_node    ${volume_name}
    ${network_block_pod_name} =    disconnect_node_network    ${node_name}    ${duration}    wait=${False}
    Set Test Variable    ${network_block_pod_name}

Wait for disconnected node back
    wait_for_block_network_pod_completed    ${network_block_pod_name}    Succeeded

Setup control plane network latency to ${latency_ms} ms
    [Documentation]    Set network latency on control plane nodes
    ...    ${latency_ms}: Latency in milliseconds (e.g., 1500 for 1.5 seconds)
    setup_control_plane_network_latency    ${latency_ms}

Reset control plane network latency
    cleanup_control_plane_network_latency

Disconnect network on node ${node_id} for ${duration} seconds
    [Documentation]    Disconnect network on node for specified duration.
    ...                Network will automatically reconnect after timeout.
    ...                Example: Disconnect network on node 0 for 100 seconds
    ${node_name} =    get_node_by_index    ${node_id}
    disconnect_node_network    ${node_name}    ${duration}

Disconnect network port ${port_number} on node ${node_id} for ${duration} seconds
    ${node_name} =    get_node_by_index    ${node_id}
    disconnect_node_network    ${node_name}    ${duration}    ${port_number}

Disconnect network of ${engine_type} instance manager on node ${node_id} for ${duration} seconds
    ${node_name} =    get_node_by_index    ${node_id}
    ${pod_name} =    get_instance_manager_pod_on_node    ${node_name}    ${engine_type}
    disconnect_pod_network    ${pod_name}    ${duration}

Disconnect network port ${port_number} of ${engine_type} instance manager network on node ${node_id} for ${duration} seconds
    ${node_name} =    get_node_by_index    ${node_id}
    ${pod_name} =    get_instance_manager_pod_on_node    ${node_name}    ${engine_type}
    disconnect_pod_network    ${pod_name}    ${duration}    ${port_number}

Disconnect network of ${engine_type} instance manager on node ${node_id} for ${duration} seconds without waiting
    [Documentation]    Drop all traffic of the instance manager pod in the background and return immediately.
    ${node_name} =    get_node_by_index    ${node_id}
    ${pod_name} =    get_instance_manager_pod_on_node    ${node_name}    ${engine_type}
    disconnect_pod_network    ${pod_name}    ${duration}    wait=${False}

Limit V1 volume ${volume_id} rebuild traffic from node ${source_node_id} to node ${target_node_id} to ${rate_in_mbit} Mbit
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${source_node_name} =    get_node_by_index    ${source_node_id}
    ${target_node_name} =    get_node_by_index    ${target_node_id}
    ${context} =    limit_v1_replica_rebuild_traffic
    ...    ${volume_name}
    ...    ${source_node_name}
    ...    ${target_node_name}
    ...    ${rate_in_mbit}
    RETURN    ${context}

Manipulate pod egress traffic
    [Documentation]    Run the given shell command (e.g. iptables rules) in the network namespace of the pod.
    ...                The keyword blocks until the command finishes and fails if the command fails.
    [Arguments]    ${pod_name}    ${command}
    manipulate_pod_egress    ${pod_name}    ${command}

Remove V1 replica rebuild traffic limit
    [Arguments]    ${context}
    cleanup_v1_replica_rebuild_traffic    ${context}

Wait for FileSend connection
    [Arguments]    ${context}
    ${connection} =    find_file_send_connection    ${context}
    RETURN    ${connection}

Drop replies to FileSend connection for ${duration} seconds
    [Arguments]    ${connection}
    drop_file_send_connection_replies    ${connection}    ${duration}

FileSend connection should remain established
    [Arguments]    ${connection}
    assert_file_send_connection_established    ${connection}

Inject NFS backup target latency ${latency_ms} ms toward ${nfs_ip}
    apply_nfs_backup_target_latency    ${nfs_ip}    ${latency_ms}

Cleanup NFS backup target latency toward ${nfs_ip}
    remove_nfs_backup_target_latency    ${nfs_ip}
