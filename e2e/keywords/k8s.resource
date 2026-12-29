*** Settings ***
Documentation       K8s keywords

Library             ../libs/keywords/common_keywords.py
Library             ../libs/keywords/k8s_keywords.py
Library             ../libs/keywords/workload_keywords.py
Library             ../libs/keywords/volume_keywords.py
Library             ../libs/keywords/host_keywords.py
Library             ../libs/keywords/node_keywords.py

*** Keywords ***
Stop volume node kubelet of ${workload_kind} ${workload_id} for ${duration} seconds
    [Arguments]    ${wait}=True
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${node_name} =    get_volume_node    ${volume_name}
    restart_kubelet    ${node_name}    ${duration}    wait=${wait}

Stop volume nodes kubelet for ${duration} seconds
    [Arguments]    @{args}
    FOR    ${arg}    IN    @{args}
        @{workload} =    Split String    ${arg}
        ${workload_name} =    generate_name_with_suffix    ${workload}[0]    ${workload}[1]
        ${volume_name} =    get_workload_volume_name    ${workload_name}
        ${node_name} =    get_volume_node    ${volume_name}
        restart_kubelet    ${node_name}    ${duration}    wait=False
    END

Stop kubelet on node ${node_id} for ${duration} seconds
    [Arguments]    ${wait}=True
    ${node_name} =    get_node_by_index    ${node_id}
    restart_kubelet    ${node_name}    ${duration}   wait=${wait}

Restart control plane kubelet
    [Arguments]    ${wait}=True
    ${control_plane_node_name} =    get_control_plane_node
    restart_kubelet    ${control_plane_node_name}    0    wait=${wait}

Restart kubelet on node ${node_id}
    [Arguments]    ${wait}=True
    ${node_name} =    get_node_by_index    ${node_id}
    restart_kubelet    ${node_name}    0   wait=${wait}

Delete volume of ${workload_kind} ${workload_id} volume node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${deleted_node} =    delete_volume_node    ${volume_name}
    Append To List    ${deleted_nodes}    ${deleted_node}

Delete volume of ${workload_kind} ${workload_id} replica node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${deleted_node} =    delete_replica_node    ${volume_name}
    Append To List    ${deleted_nodes}    ${deleted_node}

Delete node ${node_id}
    ${deleted_node} =    get_node_by_index    ${node_id}
    delete_node    ${deleted_node}
    Append To List    ${deleted_nodes}    ${deleted_node}

Add deleted node back
    FOR    ${deleted_node}    IN    @{deleted_nodes}
        reboot_node_by_name    ${deleted_node}
        wait_for_node_ready    ${deleted_node}
        IF     "${DATA_ENGINE}" == "v2"
            ${block_disk_path}=    get_default_block_disk_path_on_node    ${deleted_node}    ${DISK_PATH}
            add_disk    block-disk    ${deleted_node}    block    ${block_disk_path}
        END
        Remove Values From List    ${deleted_nodes}    ${deleted_node}
    END

Set k8s node ${node_id} zone ${zone_name}
    ${node_name} =    get_node_by_index    ${node_id}
    set_node_zone    ${node_name}    ${zone_name}

Set k8s node ${node_id} region ${region_name}
    ${node_name} =    get_node_by_index    ${node_id}
    set_node_region    ${node_name}    ${region_name}

Force drain volume of ${workload_kind} ${workload_id} volume node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${drained_node} =    get_volume_node    ${volume_name}
    ${last_volume_node} =    get_volume_node    ${volume_name}
    force_drain_node    ${drained_node}
    wait_for_all_pods_evicted    ${drained_node}
    Set Test Variable    ${drained_node}
    Set Test Variable    ${last_volume_node}

Force drain volume of ${workload_kind} ${workload_id} replica node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${drained_node} =    get_replica_node    ${volume_name}
    ${last_volume_node} =    get_volume_node    ${volume_name}
    force_drain_node    ${drained_node}
    wait_for_all_pods_evicted    ${drained_node}
    Set Test Variable    ${drained_node}
    Set Test Variable    ${last_volume_node}

Force drain node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    force_drain_node    ${node_name}

Drain node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    drain_node    ${node_name}

Drain volume of ${workload_kind} ${workload_id} volume node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${drained_node} =    get_volume_node    ${volume_name}
    ${last_volume_node} =    get_volume_node    ${volume_name}
    drain_node    ${drained_node}
    wait_for_all_pods_evicted    ${drained_node}
    Set Test Variable    ${drained_node}
    Set Test Variable    ${last_volume_node}

Uncordon the drained node
    uncordon_node    ${drained_node}

Uncordon node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    uncordon_node    ${node_name}

Cordon node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    cordon_node    ${node_name}
    check_node_is_not_schedulable    ${node_name}

Cordon ${workload_kind} ${workload_id} volume node
    ${workload_name} =   generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name} =    get_workload_volume_name    ${workload_name}
    ${volume_node} =    get_volume_node    ${volume_name}
    cordon_node    ${volume_node}
    check_node_is_not_schedulable    ${volume_node}

Cordon all other nodes beside ${workload_kind} ${workload_id} volume node
    ${workload_name}=    generate_name_with_suffix    ${workload_kind}    ${workload_id}
    ${volume_name}=      get_workload_volume_name    ${workload_name}
    ${volume_node}=      get_volume_node    ${volume_name}
    FOR    ${node_id}    IN RANGE    0    3
        ${node_name}=    get_node_by_index    ${node_id}
        Run Keyword Unless    '${node_name}' == '${volume_node}'    cordon_node    ${node_name}
    END

Uncordon nodes
    uncordon_all_nodes

Force drain all nodes
    FOR    ${node_id}    IN RANGE    0    3
        ${node_name} =    get_node_by_index    ${node_id}
        force_drain_node    ${node_name}
        wait_for_all_pods_evicted    ${node_name}
    END

Check node ${node_id} cordoned
    ${node_name} =    get_node_by_index    ${node_id}
    check_node_cordoned    ${node_name}

Get node ${node_id} status
    ${node_id}=  Convert To String  ${node_id}
    ${node_name}=  get_node_by_index  ${node_id}
    ${is_ready}=  is_node_ready  ${node_name}
    Log    Node ${node_name} ready status is ${is_ready}
    ${node_status}=  Create Dictionary    node_id=${node_id}    node_name=${node_name}    node_ready=${is_ready}
    [Return]  ${node_status}

Get healthy node names
    @{healthy_node_names}=    Create List
    FOR    ${i}    IN RANGE    0    3
        ${node_status}=    Get node ${i} status
        Run Keyword If    ${node_status["node_ready"]} == True
        ...    Append To List    ${healthy_node_names}    ${node_status["node_name"]}
    END
    [Return]    ${healthy_node_names}

Force drain node ${node_id} and expect failure
    [Arguments]    ${expected_error}=*
    ${drained_node} =    get_node_by_index    ${node_id}
    ${instance_manager_name} =     get_instance_manager_on_node    ${drained_node}
    Run Keyword And Expect Error    ${expected_error}    force_drain_node    ${drained_node}    timeout=600
    Set Test Variable    ${instance_manager_name}
    Set Test Variable    ${drained_node}

Force drain node ${node_id} and expect success
    ${drained_node} =    get_node_by_index    ${node_id}
    ${instance_manager_name} =     get_instance_manager_on_node    ${drained_node}
    force_drain_node    ${drained_node}
    Set Test Variable    ${instance_manager_name}
    Set Test Variable    ${drained_node}


The drain process not completed
    check_drain_process_not_completed    ${drain_process}

The drain process completed
    wait_for_all_pods_evicted    ${drained_node}
    check_drain_process_completed    ${drain_process}

Wait for node ${node_id} ready
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_node_ready    ${node_name}

Wait for node ${node_id} down
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_node_down    ${node_name}

Wait for k8s cluster ready
    wait_for_cluster_ready

Check PDB not exist
    [Arguments]    ${instance_manager}
    check_instance_manager_pdb_not_exist    ${instance_manager}

Install system upgrade controller
    deploy_system_upgrade_controller

Upgrade kubernetes to latest version
    [Arguments]    &{config}
    upgrade_k8s_to_latest_version    &{config}

Is Longhorn components all running
    ${all_running}=    is_namespaced_pods_all_running    ${LONGHORN_NAMESPACE}
    [Return]    ${all_running}

Get Pod By Label Selector
    [Arguments]    ${label_selector}    ${namespace}
    ${pods}=    get_pods_by_label_selector    ${label_selector}    ${namespace}
    RETURN    ${pods}

Wait for storageclass ${storageclass_name} to advertise capacity on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_csi_storage_capacity    ${storageclass_name}    ${node_name}

Check CSI driver storage capacity is ${expected_value}
    check_csi_driver_storage_capacity    ${expected_value}

Verify ControllerPublishVolume of volume ${volume_name} on node ${node_name} completes within ${seconds} seconds
    verify_csi_controller_publish_volume_latency    ${volume_name}    ${node_name}    ${seconds}
