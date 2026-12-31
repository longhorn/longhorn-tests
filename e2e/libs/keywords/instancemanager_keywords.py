import time
from concurrent.futures import ThreadPoolExecutor

from instancemanager import V1_InstanceManager
from instancemanager import V2_InstanceManager

from utility.utility import logging
from utility.utility import get_retry_count_and_interval
from utility.utility import pod_exec
import utility.constant as constant

class instancemanager_keywords:

    def __init__(self):
        self.instancemanager = V1_InstanceManager()
        self.v2_instancemanager = V2_InstanceManager()
        self.injected_replicas = []
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def wait_for_all_instance_manager_running(self):
        logging(f'Waiting for all instance manager running')
        self.instancemanager.wait_for_all_instance_manager_running()

    def wait_for_all_instance_manager_running_with_default_image(self):
        logging("Waiting for all instance manager running with default image")
        self.v2_instancemanager.wait_for_all_instance_manager_running_with_default_image()

    def wait_for_all_instance_manager_upgrades_completed(self):
        logging("Waiting for all instance manager upgrades completed")
        self.v2_instancemanager.wait_for_all_instance_manager_upgrades_completed()

    def wait_for_instance_manager_upgrade_state_on_node(self, node_name, expected_state):
        logging(f"Waiting for instance manager upgrade on node {node_name} to be {expected_state}")
        self.v2_instancemanager.wait_for_instance_manager_upgrade_state_on_node(node_name, expected_state)

    def wait_for_instance_manager_upgrade_to_start(self, node_name=None, timeout=None):
        logging(f"Waiting for instance manager upgrade to start on node {node_name}")
        return self.v2_instancemanager.wait_for_instance_manager_upgrade_to_start(node_name, timeout)

    def wait_for_v2_instance_manager_image_on_node(self, node_name, expected_image):
        logging(f"Waiting for v2 instance manager on node {node_name} to use image {expected_image}")
        self.v2_instancemanager.wait_for_instance_manager_image_on_node(node_name, expected_image)

    def get_v2_instance_manager_image_on_node(self, node_name):
        return self.v2_instancemanager.get_instance_manager_image_on_node(node_name)

    def wait_for_all_instance_manager_removed(self):
        logging(f'Waiting for all instance manager removed')
        self.instancemanager.wait_for_all_instance_manager_removed()

    def check_all_instance_managers_not_restart(self, data_engine="v1"):
        self.instancemanager.check_all_instance_managers_not_restart(data_engine)

    def wait_all_instance_managers_recreated(self, data_engine="v1"):
        self.instancemanager.wait_all_instance_managers_recreated(data_engine)

    def check_instance_manager_existence_on_node(self, node_name, engine_type, exist):
        logging(f"Checking {engine_type} instance manager exist = {exist} on node {node_name}")
        self.instancemanager.check_instance_manager_existence_on_node(node_name, engine_type, exist)

    def delete_instance_manager_on_node(self, node_name, engine_type):
        self.instancemanager.delete_instance_manager_on_node(node_name, engine_type)

    def wait_for_instance_manager_cr_engine_instances_to_be_cleaned_up(self, node_name, engine_type):
        self.instancemanager.wait_for_instance_manager_cr_engine_instances_to_be_cleaned_up(node_name, engine_type)

    def get_instance_manager_pod_on_node(self, node_name, engine_type):
        return self.instancemanager.get_instance_manager_pod_on_node(node_name, engine_type)

    def create_stale_stopped_engine_process(self, node_name, engine_name):
        self.instancemanager.create_stale_stopped_engine_process(node_name, engine_name)

    def is_engine_process_present(self, node_name, engine_name):
        return self.instancemanager.is_engine_process_present(node_name, engine_name)

    def create_orphaned_engine_instance(self, node_name, name=None):
        return self.instancemanager.create_orphaned_engine_instance(node_name, name)

    def create_orphaned_replica_instance(self, node_name, name=None):
        return self.instancemanager.create_orphaned_replica_instance(node_name, name)

    def create_orphaned_replica(self, node_name, volume_name, engine_type):
        if engine_type == "v1":
            return self.instancemanager.create_orphaned_replica(node_name, volume_name)
        elif engine_type == "v2":
            return self.v2_instancemanager.create_orphaned_replica(node_name, volume_name)

    def wait_for_replica_deleted(self, node_name, replica_name, engine_type):
        if engine_type == "v1":
            self.instancemanager.wait_for_replica_deleted(node_name, replica_name)
        elif engine_type == "v2":
            self.v2_instancemanager.wait_for_replica_deleted(node_name, replica_name)

    def wait_for_replica_present(self, node_name, replica_name, engine_type):
        if engine_type == "v1":
            self.instancemanager.wait_for_replica_present(node_name, replica_name)
        elif engine_type == "v2":
            self.v2_instancemanager.wait_for_replica_present(node_name, replica_name)

    def permanently_crash_replica(self, node_name, replica_name, engine_type):
        logging(f"Permanently crashing replica {replica_name} on node {node_name} for engine type {engine_type}")
        if engine_type == "v1":
            self.instancemanager.permanently_crash_replica(node_name, replica_name)
        elif engine_type == "v2":
            self.v2_instancemanager.permanently_crash_replica(node_name, replica_name)

    def inject_replica_failures(self, node_names, replica_names, engine_type):
        """v1: make the replica directories immutable one by one and remember them so they can be restored.
        v2: set the replica head lvols read-only (cannot be restored, use a disposable volume).
        All lvols are resolved first, then the RPCs run concurrently to keep the failures close together."""
        targets = list(zip(node_names, replica_names))
        if engine_type == "v1":
            for node_name, replica_name in targets:
                replica_dir = self.instancemanager.make_replica_directory_immutable(node_name, replica_name)
                self.injected_replicas.append((node_name, replica_dir))
        else:
            lvols = [self.v2_instancemanager.get_replica_head_lvol(node_name, replica_name)
                     for node_name, replica_name in targets]
            with ThreadPoolExecutor(max_workers=len(lvols)) as executor:
                futures = [executor.submit(self.v2_instancemanager.set_lvol_read_only, im_pod_name, lvol_name)
                           for im_pod_name, lvol_name in lvols]
            for future in futures:
                future.result()

    def restore_injected_replica_directories(self):
        """Restore the v1 replica directories. Restored entries are dropped, failed ones are
        kept for a retry (e.g. from the teardown), and the call fails if any is left."""
        remaining = []
        for node_name, replica_dir in self.injected_replicas:
            try:
                self.instancemanager.make_replica_directory_mutable(node_name, replica_dir)
            except Exception as e:
                logging(f"Failed to restore replica directory {replica_dir} on node {node_name}: {e}")
                remaining.append((node_name, replica_dir))
        self.injected_replicas = remaining
        assert not remaining, f"Failed to restore replica directories: {remaining}"

    def get_replica_directory_name(self, replica_name):
        return self.instancemanager.get_replica_directory_name(replica_name)

    def verify_replica_lvol_exists_in_spdk_lvol(self, node_name, replica_name):
        logging(f"Verifying replica {replica_name} exists in SPDK on node {node_name}")
        self.instancemanager.verify_replica_lvol_exists_in_spdk_lvol(node_name, replica_name)

    def wait_for_disk_size_in_instance_manager_pod(self, instance_manager_name, device_name, expected_size):
        for i in range(self.retry_count):
            logging(f"Waiting for disk size in instance manager pod {instance_manager_name} to be {expected_size} ... ({i})")
            time.sleep(self.retry_interval)
            cmd = f"fdisk -l /dev/mapper/{device_name}"
            try:
                result = pod_exec(instance_manager_name, constant.LONGHORN_NAMESPACE, cmd)
                logging(f"Current disk info in instance manager pod {instance_manager_name}: {result}")
                if expected_size in result:
                    return
            except Exception as e:
                logging(f"Error checking disk size in instance manager pod {instance_manager_name}: {e}")
                continue

        assert False, f"Disk size in instance manager pod {instance_manager_name} does not contain {expected_size}"
