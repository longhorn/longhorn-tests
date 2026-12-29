*** Settings ***
Documentation       Metrics Keywords

Library             ../libs/keywords/metrics_keywords.py

*** Keywords ***
Check if nodes are under memory pressure
    ${worker_nodes} =    get_worker_nodes
    FOR    ${worker_node}    IN    @{worker_nodes}
        get_node_memory_usage_in_percentage    ${worker_node}
        check_if_node_under_memory_pressure    ${worker_node}
    END

Metric ${metric_name} value should be ${expected_value}
    check_longhorn_metric    metric_name=${metric_name}    expected_value=${expected_value}

Metric ${metric_name} value with label ${metric_label} should be ${expected_value}
    check_longhorn_metric    metric_name=${metric_name}    metric_label=${metric_label}    expected_value=${expected_value}

Metric ${metric_name} with label ${metric_label} on node ${node_id} should be positive
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_longhorn_metric_positive    ${metric_name}    ${node_name}    ${metric_label}

Metric ${metric_name} with label ${metric_label} on node ${node_id} should be present
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_longhorn_metric_with_label_present    ${metric_name}    ${node_name}    ${metric_label}

Storage metrics of disk ${disk_name} on node ${node_id} should match the node status
    ${node_name} =    get_node_by_index    ${node_id}
    wait_for_disk_storage_metrics_match_node    ${node_name}    ${disk_name}

There should be no ${metric_name} metric
    wait_for_longhorn_metric_absent    metric_name=${metric_name}

There should be ${metric_name} metric
    wait_for_longhorn_metric_present    metric_name=${metric_name}

Get Longhorn components resource usage
    get_longhorn_components_memory_cpu_usage

Check Longhorn components resource usage
    check_longhorn_components_memory_cpu_usage
