import time
from datetime import datetime

from kubernetes import client

from lvm import LVM
from node import Node

from utility.utility import logging
from utility.utility import get_longhorn_namespace
from utility.utility import get_retry_count_and_interval
from utility.constant import DISK_UNSCHEDULABLE_KEEP_ROUNDS

class node_keywords:

    def __init__(self):
        self.node = Node()
        self.lvm = LVM()

    def _get_nodes_periodic_snapshot_check_timestamps(self):
        nodes = client.CustomObjectsApi().list_namespaced_custom_object(
            "longhorn.io", "v1beta2", get_longhorn_namespace(), "nodes"
        )["items"]
        timestamps = {}
        for node in nodes:
            timestamp = node.get("status", {}).get("snapshotCheckStatus", {}).get("lastPeriodicCheckedAt")
            timestamps[node["metadata"]["name"]] = (
                datetime.fromisoformat(timestamp.replace("Z", "+00:00")) if timestamp else None
            )
        assert timestamps, "No Longhorn nodes found"
        return timestamps

    def wait_all_nodes_have_periodic_snapshot_check_timestamp(self):
        previous_timestamps = self._get_nodes_periodic_snapshot_check_timestamps()
        retry_count, retry_interval = get_retry_count_and_interval()
        for i in range(retry_count):
            timestamps = self._get_nodes_periodic_snapshot_check_timestamps()
            if all(
                timestamps.get(name) and (
                    previous is None or timestamps[name] > previous
                )
                for name, previous in previous_timestamps.items()
            ):
                return
            logging(f"Waiting for all Longhorn nodes to have a newer periodic snapshot check timestamp ... ({i})")
            time.sleep(retry_interval)
        assert False, "Not all Longhorn nodes have a newer periodic snapshot check timestamp"

    def list_node_names_by_role(self, role):
        return self.node.list_node_names_by_role(role)

    def get_node_label_value(self, node_name, label_key):
        return self.node.get_node_label_value(node_name, label_key)

    def mount_disk(self, disk_name, node_name):
        logging(f"Mount device /dev/longhorn/{disk_name} on node {node_name}")
        return self.node.mount_disk(disk_name, node_name)

    def add_disk(self, disk_name, node_name, type, path, wait=True, provisioning_mode=None):
        logging(f"Adding {type} type disk {disk_name} {path} to node {node_name}")
        disk = {
            f"{disk_name}": {
                "diskType": type,
                "path": path,
                "allowScheduling": True
            }
        }
        if provisioning_mode:
            disk[disk_name]["provisioningMode"] = provisioning_mode
        self.node.add_disk(node_name, disk, wait)
        if type == "lvm" and wait:
            self.node.wait_for_disk_schedulable(node_name, disk_name)
            self.lvm.wait_for_volume_group(node_name, disk_name, path)

    def get_default_block_disk_path_on_node(self, node_name, disk_path):
        return self.node.get_default_block_disk_path(node_name, disk_path)

    def cleanup_disks(self, data_engine, default_block_disk_path=None):
        nodes = self.node.list_node_names_by_role("worker")
        for node_name in nodes:
            logging(f"Resetting node {node_name} disks to default")
            block_disk_path = default_block_disk_path
            if data_engine == "v2":
                block_disk_path = self.node.get_default_block_disk_path(node_name, default_block_disk_path)
            self.node.reset_disks(node_name, data_engine, block_disk_path)

    def reset_node_disks_tags(self):
        nodes = self.node.list_node_names_by_role("worker")
        for node_name in nodes:
            logging(f"Resetting node {node_name} disks tags")
            self.set_node_disks_tags(node_name)

    def disable_default_disk(self, node_name):
        self.node.set_default_disk_scheduling(node_name, allowScheduling=False)

    def enable_default_disk(self, node_name):
        self.node.set_default_disk_scheduling(node_name, allowScheduling=True)

    def set_node(self, node_name, allowScheduling=True, evictionRequested=False):
        logging(f"Setting node {node_name}; scheduling={allowScheduling}; evictionRequested={evictionRequested}")
        self.node.set_node(node_name, allowScheduling, evictionRequested)

    def set_node_tags(self, node_name, *tags):
        self.node.set_node_tags(node_name, tags)

    def set_node_disks_tags(self, node_name, *tags):
        self.node.set_node_disks_tags(node_name, tags)

    def set_disk_tags(self, node_name, disk_name, *tags):
        self.node.set_disk_tags(node_name, disk_name, tags)

    def get_default_disk_name(self, node_name, data_engine="v1"):
        return self.node.get_default_disk_name(node_name, data_engine)

    def label_node(self, node_name, label):
        self.node.label_node(node_name, label)

    def taint_node(self, node_name, taint):
        self.node.taint_node(node_name, taint)

    def cleanup_node_labels(self):
        self.node.cleanup_node_labels()

    def cleanup_node_taints(self):
        self.node.cleanup_node_taints()


    def disable_disk(self, node_name, disk_name, wait=True):
        self.node.set_disk_scheduling(node_name, disk_name, allowScheduling=False, wait=wait)

    def enable_disk(self, node_name, disk_name):
        self.node.set_disk_scheduling(node_name, disk_name, allowScheduling=True)

    def request_eviction_on_default_disk(self, node_name):
        self.node.set_default_disk_eviction_requested(node_name, evictionRequested=True)

    def cancel_eviction_on_default_disk(self, node_name):
        self.node.set_default_disk_eviction_requested(node_name, evictionRequested=False)

    def request_eviction_on_disk(self, node_name, disk_name):
        self.node.set_disk_eviction_requested(node_name, disk_name, evictionRequested=True)

    def cancel_eviction_on_disk(self, node_name, disk_name):
        self.node.set_disk_eviction_requested(node_name, disk_name, evictionRequested=False)

    def disable_node_scheduling(self, node_name):
        self.node.set_node_scheduling(node_name, allowScheduling=False)

    def enable_node_scheduling(self, node_name):
        self.node.set_node_scheduling(node_name, allowScheduling=True)

    def evict_node(self, node_name):
        self.node.evict_node(node_name)

    def unevict_node(self, node_name):
        self.node.unevict_node(node_name)

    def reset_disk_eviction_and_scheduling(self):
        nodes = self.node.list_node_names_by_role("worker")
        for node_name in nodes:
            disks = self.node.list_disks_by_node_name(node_name)
            for disk_name in disks:
                self.node.set_disk_eviction_requested(node_name, disk_name, evictionRequested=False)
                self.node.set_disk_scheduling(node_name, disk_name, allowScheduling=True)

    def reset_node_scheduling(self):
        nodes = self.node.list_node_names_by_role("worker")
        for node_name in nodes:
            self.enable_node_scheduling(node_name)

    def reset_node_tags(self):
        nodes = self.node.list_node_names_by_role("worker")
        for node_name in nodes:
            logging(f"Resetting node {node_name} tags")
            self.set_node_tags(node_name)

    def check_node_is_not_schedulable(self, node_name):
        self.node.check_node_schedulable(node_name, schedulable="False")

    def is_disk_in_pressure(self, node_name, disk_name):
        return self.node.is_disk_in_pressure(node_name, disk_name)

    def wait_for_disk_in_pressure(self, node_name, disk_name):
        self.node.wait_for_disk_in_pressure(node_name, disk_name)

    def wait_for_disk_not_in_pressure(self, node_name, disk_name):
        self.node.wait_for_disk_not_in_pressure(node_name, disk_name)

    def get_disk_uuid(self, node_name, disk_name):
        return self.node.get_disk_uuid(node_name, disk_name)

    def list_dm_devices_on_node(self, node_name):
        return self.node.list_dm_devices(node_name)

    def list_volume_devices_on_node(self, node_name):
        return self.node.list_volume_devices(node_name)

    def remove_backing_image_files_on_node(self, bi_name, node_name):
        return self.node.remove_backing_image_files_on_node(bi_name, node_name)

    def set_backing_image_folder_immutable_on_node(self, bi_name, node_name):
        return self.node.set_backing_image_folder_immutable_on_node(bi_name, node_name)

    def set_backing_image_folder_mutable_on_node(self, bi_name, node_name):
        return self.node.set_backing_image_folder_mutable_on_node(bi_name, node_name)

    def wait_default_disk_file_system_changed(self, node_name):
        return self.node.wait_default_disk_file_system_changed(node_name)

    def wait_default_disk_unschedulable(self, node_name):
        return self.node.wait_default_disk_unschedulable(node_name)

    def delete_default_disk(self, node_name):
        self.node.delete_default_disk(node_name)

    def get_default_disk_uuid_on_node(self, node_name):
        return self.node.get_default_disk_uuid_on_node(node_name)

    def wait_for_longhorn_node_down(self, node_name):
        self.node.wait_for_longhorn_node_down(node_name)

    def wait_for_longhorn_node_up(self, node_name):
        self.node.wait_for_longhorn_node_up(node_name)

    def delete_disk(self, disk_name, node_name):
        return self.node.delete_disk(disk_name, node_name)

    def wait_disk_kept_unschedulable(self, disk_name, node_name, keep_rounds=DISK_UNSCHEDULABLE_KEEP_ROUNDS):
        return self.node.wait_disk_kept_unschedulable(disk_name, node_name, keep_rounds)

    def wait_for_node_disks_schedulable(self, node_name, disk_type=None, expected_schedulable=True):
        state_name = "schedulable" if expected_schedulable else "unschedulable"
        logging(f"Waiting for disks on node {node_name} to be {state_name} (disk_type filter: {disk_type})")
        self.node.wait_for_node_disks_schedulable(node_name, disk_type, expected_schedulable)

    def remove_dir(self, dir_path, node_name):
        self.node.remove_dir(dir_path, node_name)

    def is_bdf_disk_path(self, disk_path):
        return self.node.is_bdf_disk_path(disk_path)

    def get_disk_device_driver(self, node_name, bdf):
        return self.node.get_disk_device_driver(node_name, bdf)

    def bind_disk_device_to_userspace_driver(self, node_name, bdf):
        self.node.bind_disk_device_to_userspace_driver(node_name, bdf)

    def unbind_disk_device_from_userspace_driver(self, node_name, bdf):
        self.node.unbind_disk_device_from_userspace_driver(node_name, bdf)

    def wait_for_disk_device_released(self, node_name, bdf):
        self.node.wait_for_disk_device_released(node_name, bdf)

    def wait_for_disk_condition(self, node_name, disk_name, condition_type, status, reason=None, message=""):
        self.node.wait_for_disk_condition(node_name, disk_name, condition_type, status, reason or None, message)

    def wait_for_disk_used_storage(self, node_name, disk_name, used_size):
        self.node.wait_for_disk_used_storage(node_name, disk_name, used_size)

    def check_disk_uuid_unchanged(self, node_name, disk_name, expected_uuid):
        self.node.check_disk_uuid_unchanged(node_name, disk_name, expected_uuid)

    def wait_for_disk_path_kept_empty(self, node_name, disk_path):
        self.node.wait_for_disk_path_kept_empty(node_name, disk_path)

    def wait_for_disk_schedulable(self, node_name, disk_name):
        self.node.wait_for_disk_schedulable(node_name, disk_name)

    def delete_longhorn_node(self, node_name):
        self.node.delete_node(node_name)
