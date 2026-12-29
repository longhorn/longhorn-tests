from lvm import LVM

from utility.utility import logging


class lvm_keywords:

    def __init__(self):
        self.lvm = LVM()

    def wait_for_logical_volume_state(self, node_name, disk_name, lv_name, state):
        self.lvm.wait_for_logical_volume_state(node_name, disk_name, lv_name, state)

    def wait_for_logical_volume_size(self, node_name, disk_name, lv_name, expected_size):
        self.lvm.wait_for_logical_volume_size(node_name, disk_name, lv_name, expected_size)

    def check_logical_volume_provisioning_mode(self, node_name, disk_name, lv_name, mode):
        logging(f"Checking logical volume {lv_name} of disk {disk_name} on node {node_name} is {mode} provisioned")
        self.lvm.check_logical_volume_provisioning_mode(node_name, disk_name, lv_name, mode)

    def check_logical_volume_spans_devices(self, node_name, disk_name, lv_name, device_count):
        logging(f"Checking logical volume {lv_name} of disk {disk_name} on node {node_name} spans {device_count} devices")
        self.lvm.check_logical_volume_spans_devices(node_name, disk_name, lv_name, device_count)

    def deactivate_thin_pool(self, node_name, disk_name):
        logging(f"Deactivating thin pool of disk {disk_name} on node {node_name}")
        self.lvm.deactivate_thin_pool(node_name, disk_name)
