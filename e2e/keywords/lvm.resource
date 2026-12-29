*** Settings ***
Documentation    Keywords for the LVM objects behind the lvm type disks of the local data engine

Library    ../libs/keywords/common_keywords.py
Library    ../libs/keywords/lvm_keywords.py

*** Keywords ***
Wait for logical volume ${lv_name} of disk ${disk_name} on node ${node_id} to be ${state}
    [Documentation]    ${state} is present, absent, active or inactive.
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_logical_volume_state    ${node_name}    ${disk_name}    ${lv_name}    ${state}

Wait for logical volume ${lv_name} of disk ${disk_name} on node ${node_id} to reach ${size}
    ${node_name} =    get_node_by_index    ${node_id}
    ${size_in_bytes} =    convert_size_to_bytes    ${size}
    wait_for_logical_volume_size    ${node_name}    ${disk_name}    ${lv_name}    ${size_in_bytes}

Check logical volume ${lv_name} of disk ${disk_name} on node ${node_id} is ${mode} provisioned
    ${node_name} =    get_node_by_index    ${node_id}
    check_logical_volume_provisioning_mode    ${node_name}    ${disk_name}    ${lv_name}    ${mode}

Check logical volume ${lv_name} of disk ${disk_name} on node ${node_id} spans ${device_count} devices
    ${node_name} =    get_node_by_index    ${node_id}
    check_logical_volume_spans_devices    ${node_name}    ${disk_name}    ${lv_name}    ${device_count}

Deactivate the thin pool of disk ${disk_name} on node ${node_id}
    ${node_name} =    get_node_by_index    ${node_id}
    deactivate_thin_pool    ${node_name}    ${disk_name}
