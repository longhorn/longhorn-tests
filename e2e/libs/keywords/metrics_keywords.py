import json
import time

from node import Node
from metrics.metrics import get_metrics, get_node_metrics, check_longhorn_metric, find_longhorn_metric_samples
from metrics.metrics import get_longhorn_metric_value
from metrics.metrics import get_longhorn_components_memory_cpu_usage
from metrics.metrics import check_longhorn_components_memory_cpu_usage
from utility.utility import get_longhorn_client
from utility.utility import get_retry_count_and_interval
from utility.utility import logging


class metrics_keywords:

    def __init__(self):
        self.node = Node()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def get_metrics(self, metric_name, metric_label=None):
        return get_metrics(metric_name, metric_label)

    def get_node_total_memory_in_mi(self, node_name):
        total_memory = self.node.get_node_total_memory(node_name)
        if "Ki" in total_memory:
            total_memory = int(total_memory.replace("Ki", ""))
            total_memory = total_memory / 1024
        elif "Mi" in total_memory:
            total_memory = int(total_memory.replace("Mi", ""))
        logging(f'Got node {node_name} total memory: {total_memory} Mi')
        return total_memory

    def get_node_memory_usage_in_mi(self, node_name):
        memory_usage = get_node_metrics(node_name, 'memory')
        if "Ki" in memory_usage:
            memory_usage = int(memory_usage.replace("Ki", ""))
            memory_usage = memory_usage / 1024
        elif "Mi" in memory_usage:
            memory_usage = int(memory_usage.replace("Mi", ""))
        logging(f'Got node {node_name} memory usage: {memory_usage} Mi')
        return memory_usage

    def get_node_memory_usage_in_percentage(self, node_name):
        memory_usage_in_mi = self.get_node_memory_usage_in_mi(node_name)
        total_memory_in_mi = self.get_node_total_memory_in_mi(node_name)
        memory_usage_in_percentage = memory_usage_in_mi / total_memory_in_mi * 100
        logging(f'Got node {node_name} memory usage: {memory_usage_in_percentage} %')
        return memory_usage_in_percentage

    def check_if_node_under_memory_pressure(self, node_name):
        logging(f"Checking if node {node_name} is under memory pressure")
        condition_status = self.node.get_node_condition(node_name, "MemoryPressure")
        if condition_status == "True":
            logging(f"Node {node_name} is under memory pressure")
            time.sleep(self.retry_count)
            assert False, f"Node {node_name} is under memory pressure"

    def check_longhorn_metric(self, metric_name, node_name=None, metric_label=None, expected_value=None):
        check_longhorn_metric(metric_name, node_name, metric_label, expected_value)

    def wait_for_longhorn_metric_absent(self, metric_name, node_name=None):
        for i in range(self.retry_count):
            logging(f"Waiting for longhorn metric {metric_name} absent on node {node_name} ... ({i})")
            if not find_longhorn_metric_samples(metric_name, node_name):
                logging(f"Longhorn metric {metric_name} is absent on node {node_name}")
                return
            time.sleep(self.retry_interval)

    def wait_for_longhorn_metric_present(self, metric_name, node_name=None):
        for i in range(self.retry_count):
            logging(f"Waiting for longhorn metric {metric_name} present on node {node_name} ... ({i})")
            if find_longhorn_metric_samples(metric_name, node_name):
                logging(f"Longhorn metric {metric_name} is present on node {node_name}")
                return
            time.sleep(self.retry_interval)
        assert False, f"Longhorn metric {metric_name} is not present on node {node_name}"

    def wait_for_longhorn_metric_with_label_present(self, metric_name, node_name, metric_label):
        for i in range(self.retry_count):
            logging(f"Waiting for longhorn metric {metric_name}:{metric_label} present on node {node_name} ... ({i})")
            if get_longhorn_metric_value(metric_name, node_name, metric_label) is not None:
                return
            time.sleep(self.retry_interval)
        assert False, f"Longhorn metric {metric_name}:{metric_label} is not present on node {node_name}"

    def wait_for_longhorn_metric_positive(self, metric_name, node_name, metric_label):
        for i in range(self.retry_count):
            value = get_longhorn_metric_value(metric_name, node_name, metric_label)
            logging(f"Waiting for longhorn metric {metric_name}:{metric_label} on node {node_name} positive, currently it's {value} ... ({i})")
            if value is not None and value > 0:
                return
            time.sleep(self.retry_interval)
        assert False, f"Longhorn metric {metric_name}:{metric_label} on node {node_name} is not positive: {value}"

    def wait_for_disk_storage_metrics_match_node(self, node_name, disk_name):
        for i in range(self.retry_count):
            disk = get_longhorn_client().by_id_node(node_name)["disks"][disk_name]
            expected = {
                "longhorn_disk_capacity_bytes": disk["storageMaximum"],
                "longhorn_disk_usage_bytes": disk["storageMaximum"] - disk["storageAvailable"],
                "longhorn_disk_reservation_bytes": disk["storageReserved"],
            }
            metric_label = json.dumps({"disk": disk_name})
            actual = {name: get_longhorn_metric_value(name, node_name, metric_label) for name in expected}
            logging(f"Waiting for storage metrics of disk {disk_name} on node {node_name} {actual} to be {expected} ... ({i})")
            if expected["longhorn_disk_capacity_bytes"] > 0 and actual == expected:
                return
            time.sleep(self.retry_interval)
        assert False, f"Storage metrics of disk {disk_name} on node {node_name} are {actual}, expected {expected}"

    def get_longhorn_components_memory_cpu_usage(self):
        get_longhorn_components_memory_cpu_usage()

    def check_longhorn_components_memory_cpu_usage(self):
        # monitor the memory and cpu usage of longhorn components for 30 minutes
        # to see if the memory or cpu usage is stably high
        for i in range(30):
            logging(f"Checking longhorn components memory and cpu usage ... ({i})")
            high_usage = check_longhorn_components_memory_cpu_usage()
            if not high_usage:
                logging("Longhorn components memory and cpu usage are normal")
                return
            time.sleep(60)
        time.sleep(self.retry_count)
        assert False, "Longhorn components memory or cpu usage is high"
