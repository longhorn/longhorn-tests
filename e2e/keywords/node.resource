*** Settings ***
Documentation    Node Keywords

Library    String
Library    ../libs/keywords/common_keywords.py
Library    ../libs/keywords/node_keywords.py
Library    ../libs/keywords/volume_keywords.py

*** Keywords ***
Wait for all nodes to have updated periodic snapshot check timestamps
    wait_all_nodes_have_periodic_snapshot_check_timestamp

Add ${disk_type} type disk ${disk_path} for all worker nodes
    ${worker_nodes}=    get_worker_nodes
    FOR    ${worker_node}    IN    @{worker_nodes}
        add_disk    ${disk_type}-disk    ${worker_node}    ${disk_type}    ${disk_path}
    END

Disable default block disks on all worker nodes
    ${worker_nodes}=    get_worker_nodes
    ${worker_count}=    Get Length    ${worker_nodes}
    FOR    ${node_id}    IN RANGE    ${worker_count}
        Disable disk ${DEFAULT_BLOCK_DISK_NAME} scheduling on node ${node_id}
    END

Delete default block disks on all worker nodes
    ${worker_nodes}=    get_worker_nodes
    ${worker_count}=    Get Length    ${worker_nodes}
    FOR    ${node_id}    IN RANGE    ${worker_count}
        Delete disk ${DEFAULT_BLOCK_DISK_NAME} on node ${node_id}
    END

Delete default block disk on node ${node_id}
    Delete disk ${DEFAULT_BLOCK_DISK_NAME} on node ${node_id}

Disable default block disk on node ${node_id}
    Disable disk ${DEFAULT_BLOCK_DISK_NAME} scheduling on node ${node_id}

Add default block disks on all worker nodes
    Add block type disk ${DISK_PATH} for all worker nodes

Set node ${node_id} with
    [Arguments]    &{config}
    ${node_name} =    get_node_by_index    ${node_id}
    set_node   ${node_name}    &{config}

Get node ${node_id} zone
    ${node_name} =    get_node_by_index    ${node_id}
    ${zone} =    get_node_label_value    ${node_name}    topology.kubernetes.io/zone
    RETURN    ${zone}

Get node ${node_id} region
    ${node_name} =    get_node_by_index    ${node_id}
    ${region} =    get_node_label_value    ${node_name}    topology.kubernetes.io/region
    RETURN    ${region}

Set node ${node_id} tags
    [Arguments]    @{tags}
    ${node_name} =    get_node_by_index    ${node_id}
    set_node_tags   ${node_name}    @{tags}

Set node ${node_id} disks tags
    [Arguments]    @{tags}
    ${node_name} =    get_node_by_index    ${node_id}
    set_node_disks_tags   ${node_name}    @{tags}

Set disk ${disk_name} tags on node ${node_id}
    [Arguments]    @{tags}
    ${node_name} =    get_node_by_index    ${node_id}
    set_disk_tags   ${node_name}    ${disk_name}    @{tags}

Get default disk name on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${disk_name} =    get_default_disk_name    ${node_name}    ${DATA_ENGINE}
    RETURN    ${disk_name}

Label node ${node_id} with ${label}
    ${node_name} =    get_node_by_index    ${node_id}
    label_node   ${node_name}    ${label}

Taint node ${node_id} with ${taint}
    ${node_name} =    get_node_by_index    ${node_id}
    taint_node   ${node_name}    ${taint}

Disable node ${node_id} scheduling
    ${node_name} =    get_node_by_index    ${node_id}
    disable_node_scheduling    ${node_name}

Enable node ${node_id} scheduling
    ${node_name} =    get_node_by_index    ${node_id}
    enable_node_scheduling    ${node_name}

Evict node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${evicted_node} =    Set Variable    ${node_name}
    Append to list    ${evicted_nodes}    ${evicted_node}
    evict_node    ${node_name}

Unevict evicted nodes
    FOR    ${evicted_node}    IN    @{evicted_nodes}
        Run keyword And Ignore Error    unevict_node    ${evicted_node}
        Remove Values From List    ${evicted_nodes}    ${evicted_node}
    END

Disable node ${node_id} default disk
    ${node_name} =    get_node_by_index    ${node_id}
    disable_default_disk    ${node_name}

Enable node ${node_id} default disk
    ${node_name} =    get_node_by_index    ${node_id}
    enable_default_disk    ${node_name}

Disable disk ${disk_name} scheduling on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    disable_disk    ${node_name}    ${disk_name}

Disable disk ${disk_name} scheduling without ready check on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    disable_disk    ${node_name}    ${disk_name}    wait=False

Enable disk ${disk_name} scheduling on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    enable_disk    ${node_name}    ${disk_name}

Request eviction on default disk of node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    request_eviction_on_default_disk    ${node_name}

Cancel eviction on default disk of node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    cancel_eviction_on_default_disk    ${node_name}

Request eviction on disk ${disk_name} of node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    request_eviction_on_disk    ${node_name}    ${disk_name}

Cancel eviction on disk ${disk_name} of node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    cancel_eviction_on_disk    ${node_name}    ${disk_name}

Check node ${node_id} disk ${disk_name} is in pressure
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_disk_in_pressure    ${node_name}    ${disk_name}

Check node ${node_id} disk ${disk_name} is not in pressure
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_disk_not_in_pressure    ${node_name}    ${disk_name}

Create ${disk_size} Gi ${disk_type} type disk ${disk_name} on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    create_volume   ${disk_name}    size=${disk_size}Gi    numberOfReplicas=1    dataEngine=v1
    attach_volume    ${disk_name}    ${node_name}
    wait_for_volume_healthy    ${disk_name}
    IF    "${disk_type}" == "filesystem"
        ${mount_path} =    mount_disk    ${disk_name}    ${node_name}
    ELSE IF    "${disk_type}" == "block"
        ${mount_path} =    Set Variable    /dev/longhorn/${disk_name}
    END
    add_disk    ${disk_name}    ${node_name}    ${disk_type}    ${mount_path}

Get Mount Path For Device
    [Arguments]    ${disk_name}    ${disk_type}    ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    IF    "${disk_type}" == "filesystem"
        ${mount_path} =    mount_disk    ${disk_name}    ${node_name}
    ELSE IF    "${disk_type}" == "block"
        ${mount_path} =    Set Variable    /dev/longhorn/${disk_name}
    END
    [Return]    ${mount_path}

Create ${disk_size} Gi ${disk_type} type device ${disk_name} on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    create_volume   ${disk_name}    size=${disk_size}Gi    numberOfReplicas=1    dataEngine=${DATA_ENGINE}
    attach_volume    ${disk_name}    ${node_name}
    wait_for_volume_healthy    ${disk_name}
    ${mount_path} =    Get Mount Path For Device    ${disk_name}    ${disk_type}    ${node_id}
    Set Test Variable    ${mount_path}

Add ${disk_type} device ${disk_name} on node ${node_id} should result in unschedulable state
    ${node_name} =    get_node_by_index    ${node_id}
    ${mount_path} =    Get Mount Path For Device    ${disk_name}    ${disk_type}    ${node_id}
    add_disk    ${disk_name}    ${node_name}    ${disk_type}    ${mount_path}    wait=False
    wait_disk_kept_unschedulable    ${disk_name}    ${node_name}

Add ${disk_type} device ${disk_name} on node ${node_id} should success
    ${node_name} =    get_node_by_index    ${node_id}
    ${mount_path} =    Get Mount Path For Device    ${disk_name}    ${disk_type}    ${node_id}
    add_disk    ${disk_name}    ${node_name}    ${disk_type}    ${mount_path}

Delete disk ${disk_name} on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    delete_disk    ${disk_name}    ${node_name}

Wait for node ${node_id} default disk broken
    ${node_name} =    get_node_by_index    ${node_id}
    wait_default_disk_file_system_changed    ${node_name}
    wait_default_disk_unschedulable    ${node_name}

Delete node ${node_id} default disk
    ${node_name} =    get_node_by_index    ${node_id}
    delete_default_disk    ${node_name}

Record node ${node_id} default disk uuid
    ${node_name} =    get_node_by_index    ${node_id}
    ${recorded_disk_uuid} =    get_default_disk_uuid_on_node    ${node_name}
    Set Test Variable    ${recorded_disk_uuid}

Wait for Longhorn node ${node_id} up
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_longhorn_node_up    ${node_name}

Wait for node ${node_id} ${disk_type} disk schedulable
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_node_disks_schedulable    ${node_name}    disk_type=${disk_type}    expected_schedulable=${True}

Wait for node ${node_id} ${disk_type} disk unschedulable
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_node_disks_schedulable    ${node_name}    disk_type=${disk_type}    expected_schedulable=${False}

Add ${disk_type} disk ${disk_name} to node ${node_id} with path ${mount_path}
   [Arguments]    &{config}
   ${node_name} =    get_node_by_index    ${node_id}
   add_disk    ${disk_name}    ${node_name}    ${disk_type}    ${mount_path}    &{config}

Remove dir ${dir_path} on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    remove_dir    ${dir_path}    ${node_name}

Wait for Longhorn node ${node_id} down
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_longhorn_node_down    ${node_name}

Skip test if disk path ${disk_path} is not a PCI BDF
    ${is_bdf} =    is_bdf_disk_path    ${disk_path}
    IF    not ${is_bdf}
        Skip    Test requires a block disk provisioned by PCI BDF, got ${disk_path}
    END

Bind device ${disk_path} on node ${node_id} to userspace driver
    ${node_name} =    get_node_by_index    ${node_id}
    bind_disk_device_to_userspace_driver    ${node_name}    ${disk_path}

Unbind device ${disk_path} on node ${node_id} from userspace driver
    ${node_name} =    get_node_by_index    ${node_id}
    unbind_disk_device_from_userspace_driver    ${node_name}    ${disk_path}

Wait for device ${disk_path} on node ${node_id} released from userspace driver
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_disk_device_released    ${node_name}    ${disk_path}

Wait for disk ${disk_name} on node ${node_id} schedulable
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_disk_schedulable    ${node_name}    ${disk_name}

Get by-id device path for ${disk_path} on node ${node_id}
    [Documentation]    To fall back to another kind of stable links, list them after the by-id ones in ${links}.
    ...    lvm-pv-uuid links are not stable: they exist only while the device is a physical volume.
    [Arguments]    ${links}=/dev/disk/by-id/*
    ${by_id_path} =    Run command on node    ${node_id}
    ...    printf '%s' "$(for f in ${links}; do case "$f" in */lvm-pv-uuid-*) continue;; esac; [ "$(readlink -f "$f")" = "$(readlink -f ${disk_path})" ] && echo "$f" && break; done)"
    RETURN    ${by_id_path}

Record disk ${disk_name} uuid on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${recorded_disk_uuid} =    get_disk_uuid    ${node_name}    ${disk_name}
    Set Test Variable    ${recorded_disk_uuid}

Wait for disk ${disk_name} on node ${node_id} ${condition_type} condition to be ${status}
    [Arguments]    ${reason}=${EMPTY}    ${message}=${EMPTY}
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_disk_condition    ${node_name}    ${disk_name}    ${condition_type}    ${status}    ${reason}    ${message}

Wait for disk ${disk_name} on node ${node_id} to have at least ${size} used
    ${node_name} =    get_node_by_index    ${node_id}
    ${used_size} =    convert_size_to_bytes    ${size}
    wait_for_disk_used_storage    ${node_name}    ${disk_name}    ${used_size}

Check disk ${disk_name} on node ${node_id} still has the recorded uuid
    ${node_name} =    get_node_by_index    ${node_id}
    check_disk_uuid_unchanged    ${node_name}    ${disk_name}    ${recorded_disk_uuid}

Check unmounted disk path ${disk_path} on node ${node_id} stays empty
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_disk_path_kept_empty    ${node_name}    ${disk_path}
