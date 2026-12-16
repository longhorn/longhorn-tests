import json
import time
import re
import os

from kubernetes import client
from robot.libraries.BuiltIn import BuiltIn

from utility.constant import DISK_BEING_SYNCING
from utility.constant import NODE_UPDATE_RETRY_INTERVAL
from utility.constant import DEFAULT_BLOCK_DISK_NAME
import utility.constant as constant
from utility.utility import get_longhorn_client
from utility.utility import get_retry_count_and_interval
from utility.utility import logging
from utility.utility import subprocess_exec_cmd
from utility.utility import pod_exec
from workload.pod import list_pods
from node_exec import NodeExec

class Node:

    DEFAULT_DISK_PATH = "/var/lib/longhorn/"
    DEFAULT_VOLUME_PATH = "/dev/longhorn/"

    all_nodes = None
    control_plane_nodes = None
    worker_nodes = None

    # node name -> resolved block disk path, shared across Node instances so
    # the path is resolved only once per node for the whole test run
    block_disk_paths = {}

    def __init__(self):
        if not Node.all_nodes:
            self.init_node_list()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    @staticmethod
    def _normalize_path(path):
        # Disk paths may or may not have a trailing slash (e.g. "/var/lib/longhorn"
        # vs "/var/lib/longhorn/"). Normalize by stripping any trailing slash(es)
        # so path comparisons are reliable regardless of formatting.
        if not path:
            return path
        return path.rstrip('/')

    def _is_default_disk_path(self, path):
        return self._normalize_path(path) == self._normalize_path(self.DEFAULT_DISK_PATH)

    def mount_disk(self, disk_name, node_name):
        mount_path = os.path.join(self.DEFAULT_DISK_PATH, disk_name)
        device_path = os.path.join(self.DEFAULT_VOLUME_PATH, disk_name)
        cmd = f"mkdir -p {mount_path}"
        res = NodeExec(node_name).issue_cmd(cmd)
        cmd = f"mkfs.ext4 {device_path}"
        res = NodeExec(node_name).issue_cmd(cmd)
        cmd = f"mount {device_path} {mount_path}"
        res = NodeExec(node_name).issue_cmd(cmd)
        return mount_path

    def update_disks(self, node_name, disks, wait=True):
        logging(f"Updating node {node_name} disks")
        for _ in range(self.retry_count):
            try:
                node = get_longhorn_client().by_id_node(node_name)
                node = node.diskUpdate(disks=disks)
                self.wait_for_disk_update(node_name, len(disks), wait)
                return node
            except AssertionError:
                # wait_for_disk_update already retried internally for the
                # full retry budget, so retrying it again here would just
                # multiply the total wait time without any benefit.
                raise
            except Exception as e:
                if "duplicate disk paths" in str(e):
                    # A disk with the same path is already present on the
                    # node, so the intended disk is effectively already added.
                    # Treat this as success instead of retrying or failing.
                    logging(f"Disk path already exists on node {node_name}: {e}")
                    return get_longhorn_client().by_id_node(node_name)
                logging(f"Failed to update node {node_name} disk {disks}: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to update node {node_name} disk {disks}"

    def wait_for_disk_update(self, node_name, disk_num, wait=True):
        for i in range(self.retry_count):
            node = get_longhorn_client().by_id_node(node_name)
            if len(node.disks) == disk_num:
                all_updated = True
                disks = node.disks
                for d in disks:
                    if not wait and disks[d]["diskUUID"] == "":
                        # If wait is not True and the disk has no UUID yet,
                        # only verify that the 'allowScheduling' field exists.
                        # NOT wait for the disk to become Ready.
                        if "allowScheduling" not in disks[d]:
                            logging(f"Waiting for node {node_name} disk {d} field ... ({i})")
                            all_updated = False
                            break
                        continue

                    if disks[d]["diskUUID"] == "" or \
                        (disks[d]["allowScheduling"] and
                        (not disks[d]["conditions"] or
                        disks[d]["conditions"]["Ready"]["status"] != "True")):
                        logging(f"Waiting for node {node_name} disk {d} updated ... ({i})")
                        all_updated = False
                        break
                if all_updated:
                    break
            time.sleep(self.retry_interval)
        assert len(node.disks) == disk_num and all_updated, f"Waiting for node {node_name} disk updated to {disk_num} failed: {disks}"

    def add_disk(self, node_name, disk, wait=True):
        added = False
        for i in range(self.retry_count):
            logging(f"Adding disk {disk} to node {node_name} ... ({i})")
            try:
                node = get_longhorn_client().by_id_node(node_name)
                disks = node.disks
                disks.update(disk)
                self.update_disks(node_name, disks, wait)
                added = True
                break
            except AssertionError:
                # update_disks/wait_for_disk_update already retried
                # internally for the full retry budget, so retrying again
                # here would just multiply the total wait time.
                raise
            except Exception as e:
                logging(f"Adding disk {disk} to node {node_name} error: {e}")
            time.sleep(self.retry_interval)
        assert added, f"Adding disk {disk} to node {node_name} failed"

    def _disks_already_default(self, node, data_engine, default_block_disk_path):
        if not node.disks:
            return False
        has_default_fs = False
        has_block = False
        for disk_name, disk in node.disks.items():
            is_default_fs = self._is_default_disk_path(disk.path)
            is_default_block = data_engine == "v2" and disk_name == DEFAULT_BLOCK_DISK_NAME \
                and disk.path == default_block_disk_path
            if not (is_default_fs or is_default_block):
                return False
            if not disk.allowScheduling or disk.evictionRequested:
                return False
            has_default_fs = has_default_fs or is_default_fs
            has_block = has_block or is_default_block
        if not has_default_fs:
            return False
        if data_engine == "v2" and not has_block:
            return False
        return True

    def reset_disks(self, node_name, data_engine="v1", default_block_disk_path=None):
        client = get_longhorn_client()
        node = client.by_id_node(node_name)

        # Skip the reset when the node already has exactly the expected disks
        # (default filesystem disk, plus the default block disk for v2), all
        # schedulable and not under eviction. Each update_disks call waits for
        # the disks to become ready, so a no-op reset is expensive.
        if self._disks_already_default(node, data_engine, default_block_disk_path):
            logging(f"Node {node_name} disks are already default, skip resetting")
            return

        disks = {}
        # copy Longhorn RestObject into a normal Python dict
        # otherwise we got TypeError: 'RestObject' object does not support item assignment
        for disk_name, disk in node.disks.items():
            allow_sched = self._is_default_disk_path(disk.path) or disk_name == DEFAULT_BLOCK_DISK_NAME
            disks[disk_name] = {
                "path": disk.path,
                "diskType": disk.diskType,
                "allowScheduling": allow_sched,
            }

        # add default back if not exist
        if not any(self._is_default_disk_path(disk.get("path")) for disk in disks.values()):
            logging(f"Default disk with path {self.DEFAULT_DISK_PATH} not found on node {node_name}, re-adding it")

            disks["default-disk"] = {
                "path": self.DEFAULT_DISK_PATH,
                "diskType": "filesystem",
                "allowScheduling": True
            }

        # add block disk back if not exist
        if data_engine == "v2" and not any(disk.get("path") == default_block_disk_path for disk in disks.values()):
            setting = client.by_id_setting("v2-data-engine")
            client.update(setting, value="true")
            logging(f"Block disk {DEFAULT_BLOCK_DISK_NAME} not found on node {node_name}, re-adding it for v2")

            disks[DEFAULT_BLOCK_DISK_NAME] = {
                "diskType": "block",
                "path": default_block_disk_path,
                "allowScheduling": True,
            }

        if disks:
            # update all disks at once
            logging(f"Updating node {node_name} with disks: {disks}")
            node = self.update_disks(node_name, disks)

        for disk_name, disk in iter(node.disks.items()):
            # do not disable block-disk if v2 data engine enabled
            if not self._is_default_disk_path(disk.path) and not (data_engine == "v2" and disk_name == DEFAULT_BLOCK_DISK_NAME):
                disk.allowScheduling = False
                logging(f"Disabling scheduling disk {disk_name} on node {node_name}")
            else:
                disk.allowScheduling = True
                logging(f"Enabling scheduling disk {disk_name} on node {node_name}")
        self.update_disks(node_name, node.disks)

        block_disk_deleted = False
        disks = {}
        for disk_name, disk in iter(node.disks.items()):
            # do not delete block-disk if v2 data engine enabled
            if self._is_default_disk_path(disk.path) or (data_engine == "v2" and disk_name == DEFAULT_BLOCK_DISK_NAME):
                disks[disk_name] = disk
                disk.allowScheduling = True
                logging(f"Keeping disk {disk_name} on node {node_name}")
            else:
                if disk.diskType == "block":
                    block_disk_deleted = True
                logging(f"Removing disk {disk_name} from node {node_name}")
        self.update_disks(node_name, disks)

        # for block type disks added by bdf (nvme disk driver)
        # disk deletion takes some time, wait the device show up on the host
        # normally less than 30 seconds
        # ref: https://github.com/longhorn/longhorn/issues/11860
        if block_disk_deleted:
            time.sleep(30)

    def set_disk_tags(self, node_name, disk_name=None, tags=None):
        if tags is None:
            tags = []
        node = get_longhorn_client().by_id_node(node_name)
        disk_found = False
        changed = False
        for name, disk in iter(node.disks.items()):
            if disk_name is None or name == disk_name or disk.path == disk_name:
                logging(f"Setting tags {tags} to node {node_name} disk {name}")
                if sorted(disk.tags or []) != sorted(tags):
                    changed = True
                disk.tags = list(tags)
                disk_found = True
                if disk_name is not None:
                    break
        if disk_name is not None:
            assert disk_found, f"Disk {disk_name} not found on node {node_name}: {list(node.disks.keys())}"
        if not changed:
            # tags are already as requested, skip the slow disk update
            return
        self.update_disks(node_name, node.disks)

    def set_node_disks_tags(self, node_name, tags=None):
        self.set_disk_tags(node_name, disk_name=None, tags=tags)

    def get_default_block_disk_name(self, node_name):
        node = get_longhorn_client().by_id_node(node_name)
        if DEFAULT_BLOCK_DISK_NAME in node.disks and node.disks[DEFAULT_BLOCK_DISK_NAME].diskType == "block":
            return DEFAULT_BLOCK_DISK_NAME
        for disk_name, disk in node.disks.items():
            if disk.diskType == "block" and not disk.path.startswith("/dev/longhorn"):
                return disk_name
        assert False, f"No default block disk found on node {node_name}"

    def get_default_disk_name(self, node_name, data_engine="v1"):
        if data_engine == "v2":
            return self.get_default_block_disk_name(node_name)
        return self.get_default_file_system_disk_name(node_name)

    def is_accessing_node_by_index(self, node):
        p = re.compile(r'node (\d)')
        if m := p.match(node):
            return m.group(1)
        else:
            return None

    def get_node_by_index(self, index, role="worker"):
        # If the index is not numeric, it is already a node name, return it directly.
        if not str(index).isdigit():
            return index
        nodes = self.list_node_names_by_role(role)
        return nodes[int(index)]

    def get_node_by_name(self, node_name, namespace="kube-system"):
        logging(f"Getting node by name {node_name} in namespace {namespace}")
        try:
            if namespace == constant.LONGHORN_NAMESPACE:
                return get_longhorn_client().by_id_node(node_name)
            else:
                core_api = client.CoreV1Api()
                return core_api.read_node(node_name)
        except Exception as e:
            logging(f"Getting node by name {node_name} in namespace {namespace} failed: {e}")
            return None

    def get_node_cpu_cores(self, node_name):
        node = self.get_node_by_name(node_name)
        return node.status.capacity['cpu']

    def get_node_label_value(self, node_name, label_key):
        core_api = client.CoreV1Api()
        node = core_api.read_node(node_name)
        node_labels = node.metadata.labels or {}
        return node_labels.get(label_key, '')

    def get_node_total_memory(self, node_name):
        node = self.get_node_by_name(node_name)
        return node.status.capacity['memory']

    def get_node_condition(self, node_name, condition_type):
        node = self.get_node_by_name(node_name)
        for condition in node.status.conditions:
            if condition.type == condition_type:
                logging(f"Got node {node_name} condition {condition_type}: {condition}")
                return condition.status
        assert False, f"Failed to get node {node_name} condition {condition_type}: {node}"

    def list_node_names_by_volumes(self, volume_names):
        volume_keywords = BuiltIn().get_library_instance('volume_keywords')
        volume_nodes = {}
        for volume_name in volume_names:
            volume_node = volume_keywords.get_node_id_by_replica_locality(volume_name, "volume node")
            if volume_node not in volume_nodes:
                volume_nodes[volume_node] = True
        return list(volume_nodes.keys())

    def list_node_names_by_role(self, role="all"):
        if role not in ["all", "control-plane", "worker"]:
            raise ValueError("Role must be one of 'all', 'master' or 'worker'")

        if role == "all":
            return Node.all_nodes
        elif role == "control-plane":
            return Node.control_plane_nodes
        elif role == "worker":
            return Node.worker_nodes

    def init_node_list(self):

        def filter_nodes(nodes, condition):
            return [node.metadata.name for node in nodes if condition(node)]

        core_api = client.CoreV1Api()
        nodes = core_api.list_node().items
        Node.all_nodes = sorted(filter_nodes(nodes, lambda node: True))

        control_plane_labels = {
            "node-role.kubernetes.io/control-plane": ["true", ""],
            "talos.dev/owned-labels": ["[\"node-role.kubernetes.io/control-plane\"]"]
        }

        condition = lambda node: any(
            label in node.metadata.labels and node.metadata.labels[label] in values
            for label, values in control_plane_labels.items()
        )
        Node.control_plane_nodes = sorted(filter_nodes(nodes, condition))

        ROLE_TAINT_KEYS = {
            "node-role.kubernetes.io/etcd",
            "node-role.kubernetes.io/control-plane",
        }

        def has_role_taint(node):
            return any(taint.key in ROLE_TAINT_KEYS for taint in (node.spec.taints or []))

        Node.worker_nodes = sorted([node.metadata.name for node in nodes if not has_role_taint(node)])

    def set_node(self, node_name: str, allowScheduling: bool, evictionRequested: bool) -> object:
        for _ in range(self.retry_count):
            try:
                node = get_longhorn_client().by_id_node(node_name)

                get_longhorn_client().update(
                    node,
                    allowScheduling=allowScheduling,
                    evictionRequested=evictionRequested
                )

                node = get_longhorn_client().by_id_node(node_name)
                assert node.allowScheduling == allowScheduling
                assert node.evictionRequested == evictionRequested
                return node
            except Exception as e:
                logging(f"Updating node {node_name} error: {e}")

            time.sleep(self.retry_interval)

        raise AssertionError(f"Updating node {node_name} failed")

    def set_node_tags(self, node_name, tags):
        for i in range(self.retry_count):
            logging(f"Setting tags {tags} to node {node_name} .. ({i})")
            try:
                node = get_longhorn_client().by_id_node(node_name)
                if sorted(node.tags or []) == sorted(tags) and node.allowScheduling:
                    # already as requested, nothing to update
                    return
                get_longhorn_client().update(node, tags=list(tags))
                self.set_node_scheduling(node_name)
                return
            except Exception as e:
                logging(f"Setting tags {tags} to node {node_name} failed: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Setting tags {tags} to node {node_name} failed"

    def set_node_scheduling(self, node_name, allowScheduling=True, retry=True):
        node = get_longhorn_client().by_id_node(node_name)

        if node.tags is None:
           node.tags = []

        if not retry:
            get_longhorn_client().update(node, allowScheduling=allowScheduling)

        # Retry if "too many retries error" happened.
        for i in range(self.retry_count):
            logging(f"Setting node {node_name} allowScheduling to {allowScheduling} ... ({i})")
            try:
                return get_longhorn_client().update(node, allowScheduling=allowScheduling, tags=node.tags)
            except Exception as e:
                logging(f"Setting node {node_name} allowScheduling to {allowScheduling} failed: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Setting node {node_name} allowScheduling to {allowScheduling} failed"

    def evict_node(self, node_name):
        logging(f"Evicting node {node_name}")
        exec_cmd = f"""
            kubectl patch nodes.longhorn.io {node_name} -n {constant.LONGHORN_NAMESPACE} --type=merge -p '{{
                \"spec\": {{
                    \"evictionRequested\": true,
                    \"allowScheduling\": false
                }}
            }}'
        """
        subprocess_exec_cmd(exec_cmd)

    def delete_node(self, node_name):
        logging(f"Deleting longhorn node CR: {node_name}")
        exec_cmd = [
            "kubectl", "delete", "nodes.longhorn.io", node_name,
            "-n", constant.LONGHORN_NAMESPACE
        ]
        return subprocess_exec_cmd(exec_cmd)

    def unevict_node(self, node_name):
        logging(f"Unevicting node {node_name}")
        exec_cmd = f"""
            kubectl patch nodes.longhorn.io {node_name} -n {constant.LONGHORN_NAMESPACE} --type=merge -p '{{
                \"spec\": {{
                    \"evictionRequested\": false,
                    \"allowScheduling\": true
                }}
            }}'
        """
        subprocess_exec_cmd(exec_cmd)

    def set_default_disk_scheduling(self, node_name, allowScheduling):
        node = get_longhorn_client().by_id_node(node_name)

        for disk_name, disk in iter(node.disks.items()):
            if self._is_default_disk_path(disk.path):
                disk.allowScheduling = allowScheduling
        self.update_disks(node_name, node.disks)

    def set_default_disk_eviction_requested(self, node_name, evictionRequested):
        node = get_longhorn_client().by_id_node(node_name)

        for disk_name, disk in iter(node.disks.items()):
            if self._is_default_disk_path(disk.path):
                disk.evictionRequested = evictionRequested
        self.update_disks(node_name, node.disks)

    def set_disk_scheduling(self, node_name, disk_name, allowScheduling, wait=True):
        logging(f"Setting node {node_name} disk {disk_name} allowScheduling to {allowScheduling}")
        node = get_longhorn_client().by_id_node(node_name)

        for name, disk in iter(node.disks.items()):
            if name == disk_name:
                disk.allowScheduling = allowScheduling
        self.update_disks(node_name, node.disks, wait)

    def set_disk_eviction_requested(self, node_name, disk_name, evictionRequested):
        logging(f"Setting node {node_name} disk {disk_name} evictionRequested to {evictionRequested}")
        node = get_longhorn_client().by_id_node(node_name)

        for name, disk in iter(node.disks.items()):
            if name == disk_name:
                disk.evictionRequested = evictionRequested
        self.update_disks(node_name, node.disks)

    def label_node(self, node_name, label):
        logging(f"Labeling node {node_name} with {label}")
        exec_cmd = ["kubectl", "label", "node", node_name, label]
        res = subprocess_exec_cmd(exec_cmd)

    def taint_node(self, node_name, taint):
        logging(f"Tainting node {node_name} with {taint}")
        exec_cmd = ["kubectl", "taint", "node", node_name, taint, "--overwrite"]
        res = subprocess_exec_cmd(exec_cmd)

    def cleanup_node_labels(self):
        nodes = self.list_node_names_by_role("worker")
        for node_name in nodes:
            logging(f"Cleaning up node {node_name} labels")
            # we can't blindly clean up all labels since there are some k8s default labels
            exec_cmd = ["kubectl", "label", "node", node_name, "node.longhorn.io/disable-v2-data-engine-"]
            res = subprocess_exec_cmd(exec_cmd)

    def cleanup_node_taints(self):
        nodes = self.list_node_names_by_role("worker")
        for node_name in nodes:
            logging(f"Cleaning up node {node_name} taints")
            exec_cmd = f"kubectl taint nodes {node_name} node-role.kubernetes.io/worker=true:NoExecute- || true"
            subprocess_exec_cmd(exec_cmd)
            self.check_node_schedulable(node_name, "True")

    def check_node_schedulable(self, node_name, schedulable):
        for i in range(self.retry_count):
            try:
                logging(f"Waiting for node {node_name} schedulable={schedulable} ... ({i})")
                node = get_longhorn_client().by_id_node(node_name)
                if node["conditions"]["Schedulable"]["status"] == schedulable:
                    break
            except Exception as e:
                logging(f"Waiting for node {node_name} schedulable={schedulable} error: {e}")
            time.sleep(self.retry_interval)
        assert node["conditions"]["Schedulable"]["status"] == schedulable

    def is_node_schedulable(self, node_name):
        node = get_longhorn_client().by_id_node(node_name)
        return node["conditions"]["Schedulable"]["status"]

    def is_disk_in_pressure(self, node_name, disk_name):
        node = get_longhorn_client().by_id_node(node_name)
        return node["disks"][disk_name]["conditions"]["Schedulable"]["reason"] == "DiskPressure"

    def wait_for_disk_in_pressure(self, node_name, disk_name):
        for i in range(self.retry_count):
            is_in_pressure = self.is_disk_in_pressure(node_name, disk_name)
            logging(f"Waiting for disk {disk_name} on node {node_name} in pressure ... ({i})")
            if is_in_pressure:
                break
            time.sleep(self.retry_interval)
        assert self.is_disk_in_pressure(node_name, disk_name), f"Waiting for node {node_name} disk {disk_name} in pressure failed: {get_longhorn_client().by_id_node(node_name)}"

    def wait_for_disk_not_in_pressure(self, node_name, disk_name):
        for i in range(self.retry_count):
            is_in_pressure = self.is_disk_in_pressure(node_name, disk_name)
            logging(f"Waiting for disk {disk_name} on node {node_name} not in pressure ... ({i})")
            if not is_in_pressure:
                break
            time.sleep(self.retry_interval)
        assert not self.is_disk_in_pressure(node_name, disk_name), f"Waiting for node {node_name} disk {disk_name} not in pressure failed: {get_longhorn_client().by_id_node(node_name)}"

    def get_disk_uuid(self, node_name, disk_name):
        node = get_longhorn_client().by_id_node(node_name)
        if disk_name == "default":
            for key, value in node["disks"].items():
                if "default" in key:
                    disk_name = key
                    break
        uuid = node["disks"][disk_name]["diskUUID"]
        logging(f"Got node {node_name} disk {disk_name} uuid = {uuid}")
        return uuid

    def list_disks_by_node_name(self, node_name):
        node = get_longhorn_client().by_id_node(node_name)
        return [key for key in node["disks"].keys()]

    def get_disks_by_node_name(self, node_name):
        node = get_longhorn_client().by_id_node(node_name)
        return dict(node["disks"].items())

    def wait_for_node_down(self, node_name):
        for i in range(self.retry_count):
            logging(f"Waiting for k8s node {node_name} down ... ({i})")
            node = self.get_node_by_name(node_name)
            if not node:
                return
            else:
                for condition in node.status.conditions:
                    if condition.type == "Ready" and condition.status != "True":
                        return
            time.sleep(self.retry_interval)
        assert False, f"Waiting for node {node_name} down failed: {node}"

    def wait_for_longhorn_node_down(self, node_name):
        for i in range(self.retry_count):
            logging(f"Waiting for longhorn node {node_name} down ... ({i})")
            try:
                node = get_longhorn_client().by_id_node(node_name)
            except Exception as e:
                logging(f"Get node {node_name} failed (will retry): {e}")
                time.sleep(self.retry_interval)
                continue

            if not node:
                return
            else:
                ready_condition = node.get("conditions", {}).get("Ready", {})

                if ready_condition.get("status") == "False":
                    logging(f"Node {node_name} is down (Ready: False)")
                    return
            time.sleep(self.retry_interval)

        assert False, f"Waiting for node {node_name} down failed: {node}"

    def wait_for_longhorn_node_up(self, node_name):
        for i in range(self.retry_count):
            logging(f"Waiting for longhorn node {node_name} up ... ({i})")
            node = get_longhorn_client().by_id_node(node_name)

            if node:
                ready_condition = node.get("conditions", {}).get("Ready", {})
                if ready_condition.get("status") == "True":
                    logging(f"Node {node_name} is up and ready (Ready: True)")
                    return

            time.sleep(self.retry_interval)

        assert False, f"Waiting for node {node_name} up failed. Last state: {node}"

    def wait_for_node_up(self, node_name):
        up = False
        for i in range(self.retry_count):
            logging(f"Waiting for k8s node {node_name} up ... ({i})")
            node = self.get_node_by_name(node_name)
            if node:
                for condition in node.status.conditions:
                    if condition.type == "Ready" and condition.status == "True":
                        return
            time.sleep(self.retry_interval)
        assert False, f"Waiting for node {node_name} up failed: {node}"

    def list_dm_devices(self, node_name):
        cmd = "dmsetup ls | awk '{print $1}'"
        res = NodeExec(node_name).issue_cmd(cmd)
        return res

    def list_volume_devices(self, node_name):
        cmd = "ls /dev/longhorn/"
        res = NodeExec(node_name).issue_cmd(cmd)
        return res

    def remove_backing_image_files_on_node(self, bi_name, node_name):
        cmd = f"rm /var/lib/longhorn/backing-images/{bi_name}-*/backing*"
        res = NodeExec(node_name).issue_cmd(cmd)
        return res

    def set_backing_image_folder_immutable_on_node(self, bi_name, node_name):
        cmd = f"chattr +i /var/lib/longhorn/backing-images/{bi_name}-*/"
        res = NodeExec(node_name).issue_cmd(cmd)
        return res

    def set_backing_image_folder_mutable_on_node(self, bi_name, node_name):
        cmd = f"chattr -i /var/lib/longhorn/backing-images/{bi_name}-*/"
        res = NodeExec(node_name).issue_cmd(cmd)
        return res

    def get_default_file_system_disk_name(self, node_name):
        node = get_longhorn_client().by_id_node(node_name)
        for disk_name, disk in iter(node.disks.items()):
            if self._is_default_disk_path(disk.path):
                return disk_name
        assert False, f"no disk no {node_name} use disk path {self.DEFAULT_DISK_PATH}"

    def wait_default_disk_file_system_changed(self, node_name):
        disk_name = self.get_default_file_system_disk_name(node_name)
        for i in range(self.retry_count):
            is_disk_file_system_changed = self.is_disk_file_system_changed(node_name, disk_name)
            logging(f"Waiting for disk {disk_name} on node {node_name} in file system changed ... ({i})")
            if is_disk_file_system_changed:
                break
            time.sleep(self.retry_interval)
        assert self.is_disk_file_system_changed(node_name, disk_name), f"Waiting for node {node_name} disk {disk_name} file system change failed: {get_longhorn_client().by_id_node(node_name)}"

    def wait_default_disk_unschedulable(self, node_name):
        disk_name = self.get_default_file_system_disk_name(node_name)

        for i in range(self.retry_count):
            is_disk_unschedulable = self.is_disk_unschedulable(node_name, disk_name)
            logging(f"Waiting for disk {disk_name} on node {node_name} unschedulable ... ({i})")
            if is_disk_unschedulable:
                break
            time.sleep(self.retry_interval)
        assert self.is_disk_unschedulable(node_name, disk_name), f"Waiting for node {node_name} disk {disk_name} unschedulable failed: {get_longhorn_client().by_id_node(node_name)}"

    def wait_disk_kept_unschedulable(self, disk_name, node_name, keep_rounds=constant.DISK_UNSCHEDULABLE_KEEP_ROUNDS):
        consecutive = 0
        for i in range(self.retry_count):
            try:
                is_unschedulable = self.is_disk_unschedulable(node_name, disk_name)
            except Exception as e:
                logging(f"Get disk {disk_name} on node {node_name} failed {e} ... ({i})")
                time.sleep(self.retry_interval)
                continue

            logging(f"Checking disk {disk_name} on node {node_name} unschedulable ... ({i}), consecutive={consecutive}")
            if is_unschedulable:
                consecutive += 1
                if consecutive >= keep_rounds:
                    logging(
                        f"Disk {disk_name} on node {node_name} kept Unschedulable for {keep_rounds} consecutive rounds"
                    )
                    return
            else:
                consecutive = 0
            time.sleep(self.retry_interval)

        raise AssertionError(
            f"Disk {disk_name} on node {node_name} did not stay Unschedulable for "
            f"{keep_rounds} consecutive rounds within {self.retry_count} retries"
        )

    def is_disk_file_system_changed(self, node_name, disk_name):
        node = get_longhorn_client().by_id_node(node_name)
        return node["disks"][disk_name]["conditions"]["Ready"]["reason"] == "DiskFilesystemChanged"

    def get_disk_condition(self, node_name, disk_name, condition_type):
        node = get_longhorn_client().by_id_node(node_name)
        return node["disks"][disk_name]["conditions"][condition_type]

    def wait_for_disk_condition(self, node_name, disk_name, condition_type, status, reason=None):
        condition = None
        for i in range(self.retry_count):
            try:
                condition = self.get_disk_condition(node_name, disk_name, condition_type)
                if condition["status"] == status and (reason is None or condition["reason"] == reason):
                    return
            except Exception as e:
                logging(f"Getting disk {disk_name} {condition_type} condition on node {node_name} failed: {e}")
            logging(f"Waiting for disk {disk_name} on node {node_name} {condition_type} condition to be {status} "
                    f"with reason {reason} ... ({i}), current condition: {condition}")
            time.sleep(self.retry_interval)
        assert False, f"Disk {disk_name} on node {node_name} {condition_type} condition did not become {status} with reason {reason}: {condition}"

    def check_disk_uuid_unchanged(self, node_name, disk_name, expected_uuid):
        uuid = self.get_disk_uuid(node_name, disk_name)
        assert uuid == expected_uuid, f"Disk {disk_name} on node {node_name} uuid changed from {expected_uuid} to {uuid}"

    def wait_for_disk_path_kept_empty(self, node_name, disk_path, keep_rounds=constant.DISK_UNSCHEDULABLE_KEEP_ROUNDS):
        """Longhorn must not write a disk config or replicas directory into an unmounted data path."""
        for i in range(keep_rounds):
            content = NodeExec(node_name).issue_cmd(f"ls -A {disk_path}")
            logging(f"Checking disk path {disk_path} on node {node_name} stays empty ... ({i}), content: '{content}'")
            assert not content.strip(), f"Unexpected content in unmounted disk path {disk_path} on node {node_name}: {content}"
            time.sleep(self.retry_interval)

    def is_disk_unschedulable(self, node_name, disk_name):
        node = get_longhorn_client().by_id_node(node_name)
        return node["disks"][disk_name]["conditions"]["Schedulable"]["status"] == "False"

    def delete_default_disk(self, node_name):
        node = get_longhorn_client().by_id_node(node_name)

        disks = {}
        for disk_name, disk in iter(node.disks.items()):
            if self._is_default_disk_path(disk.path):
                logging(f"Deleting disk {disk_name} (path={disk.path}) from node {node_name}")
                continue
            logging(f"Keeping disk {disk_name} (path={disk.path}) on node {node_name}")
            disks[disk_name] = disk
        self.update_disks(node_name, disks)

    def get_default_disk_uuid_on_node(self, node_name):
        node = get_longhorn_client().by_id_node(node_name)
        for disk_name, disk in iter(node.disks.items()):
            if self._is_default_disk_path(disk.path):
                return self.get_disk_uuid(node_name, disk_name)
        assert False, f"No disk is using path {self.DEFAULT_DISK_PATH}"

    def delete_disk(self, disk_name, node_name):
        logging(f"Deleting disk {disk_name} from node {node_name}")
        node = get_longhorn_client().by_id_node(node_name)
        disks = {}
        target_disk_found = False

        for name, disk in node.disks.items():
            if name == disk_name:
                target_disk_found = True
                logging(f"Disk {disk_name} (path={disk.path}) found and will be removed from update list")
                continue

            disks[name] = {
                "path": disk.path,
                "diskType": disk.diskType,
                "allowScheduling": disk.allowScheduling,
                "evictionRequested": disk.evictionRequested,
                "storageReserved": disk.storageReserved,
                "tags": disk.tags
            }

        if not target_disk_found:
            logging(f"Disk {disk_name} not found on node {node_name}, no deletion performed")
            return node

        return self.update_disks(node_name, disks)

    def wait_for_node_disks_schedulable(self, node_name, disk_type=None, expected_schedulable=True):
        """
        Wait for all disks on a specific node to reach the expected schedulable state.
        - disk_type: "block" or "filesystem", set to None for all types
        - expected_schedulable: True to wait for schedulable, False to wait for unschedulable
        """
        client = get_longhorn_client()
        expected_status = "True" if expected_schedulable else "False"
        state_name = "schedulable" if expected_schedulable else "unschedulable"

        for i in range(self.retry_count):
            node = client.by_id_node(node_name)
            all_disks_match = True
            disk_statuses = getattr(node, "disks", {})
            for disk_name, disk_status in disk_statuses.items():
                # When waiting for schedulable state, skip disks with allowScheduling=False
                if expected_schedulable:
                    allow_scheduling = getattr(disk_status, "allowScheduling", None) or \
                        disk_status.get("allowScheduling", None)
                    if not allow_scheduling:
                        continue

                if disk_type is not None:
                    dt = getattr(disk_status, "diskType", None) or \
                        disk_status.get("diskType", None)
                    if dt != disk_type:
                        continue

                conditions = disk_status.get("conditions", {})
                sched_status = conditions.get("Schedulable", {}).get("status")

                if sched_status != expected_status:
                    logging(f"Disk '{disk_name}' on node '{node_name}' is not {state_name} (iteration {i})")
                    all_disks_match = False

            if all_disks_match:
                logging(f"All disks on node '{node_name}' are {state_name}")
                return
            time.sleep(self.retry_interval)

        assert False, f"Not all disks on node '{node_name}' reached Schedulable={expected_status} after {self.retry_count * self.retry_interval}s"

    def remove_dir(self, dir_path, node_name):
        logging(f"Removing directory {dir_path} on node {node_name}")
        cmd = f"rm -rf {dir_path}"
        NodeExec(node_name).issue_cmd(cmd)

    def get_default_block_disk_path(self, node_name, disk_path):
        # Prefer the /dev/disk/by-id symlink of the block device since it is stable.
        # A BDF path is used as is. Fall back to disk_path if no valid symlink can be found.
        if self.is_bdf_disk_path(disk_path):
            return disk_path

        cached_path = Node.block_disk_paths.get(node_name)
        if cached_path:
            logging(f"Using cached block disk path {cached_path} for node {node_name}")
            return cached_path

        disk_path = self.get_unused_disk_path(node_name) or disk_path

        cmd = (f'[ -d /dev/disk/by-id ] && for f in /dev/disk/by-id/*; do '
               f'[ "$(readlink -f "$f")" = "$(readlink -f {disk_path})" ] && echo "$f" && break; done; true')
        try:
            by_id_path = str(NodeExec(node_name).issue_cmd(cmd)).strip()
        except Exception as e:
            logging(f"Failed to get by-id path of {disk_path} on node {node_name}: {e}")
            by_id_path = ""

        if not re.fullmatch(r"/dev/disk/by-id/\S+", by_id_path):
            return disk_path
        Node.block_disk_paths[node_name] = by_id_path
        return by_id_path

    def get_unused_disk_path(self, node_name):
        """
        Return the path of a whole disk on the node that is not in use (no
        partitions, no filesystem and not mounted), or "" if there is none.

        Device names such as /dev/nvme1n1 are not stable across boots, the
        root disk can be enumerated as nvme1n1 and the extra data disk as
        nvme0n1. Therefore, look for the unused disk instead of trusting a
        hardcoded name, so the root disk is never used as a block disk.
        """
        cmd = (
            'for d in $(lsblk -dnpr -o NAME,TYPE | awk \'$2=="disk"{print $1}\'); do '
            '[ "$(lsblk -nr -o NAME "$d" | wc -l)" -eq 1 ] || continue; '
            '[ "$(lsblk -nr -o FSTYPE,MOUNTPOINT "$d" | tr -d "[:space:]")" = "" ] || continue; '
            'echo "$d"; break; done; true'
        )
        try:
            path = str(NodeExec(node_name).issue_cmd(cmd)).strip()
        except Exception as e:
            logging(f"Failed to find an unused disk on node {node_name}: {e}")
            return ""

        if not re.fullmatch(r"/dev/\S+", path):
            return ""
        return path

    def is_bdf_disk_path(self, disk_path):
        return re.match(constant.BDF_PATTERN, str(disk_path)) is not None

    def get_v2_instance_manager_pod_name(self, node_name):
        label_selector = f"longhorn.io/component=instance-manager,longhorn.io/data-engine=v2,longhorn.io/node={node_name}"
        pods = list_pods(constant.LONGHORN_NAMESPACE, label_selector)
        running_pods = [pod for pod in pods if pod.status.phase == "Running" and pod.metadata.deletion_timestamp is None]
        assert len(running_pods) > 0, f"Failed to find a running v2 instance manager pod on node {node_name}"
        return running_pods[0].metadata.name

    def get_disk_device_driver(self, node_name, bdf):
        """Return the PCI driver the device is currently bound to, e.g. nvme or vfio-pci."""
        pod_name = self.get_v2_instance_manager_pod_name(node_name)
        output = pod_exec(pod_name, constant.LONGHORN_NAMESPACE, f"{constant.SPDK_SETUP_SCRIPT} disk-status {bdf}")
        matched = re.search(r"\{.*\}", output, re.S)
        assert matched, f"Failed to get the disk status of {bdf} on node {node_name}: {output}"
        return json.loads(matched.group(0)).get("driver", "")

    def is_disk_device_detached_from_kernel_driver(self, node_name, bdf):
        """An interrupted bind leaves the device on a userspace driver, or on no
        driver at all when the userspace bind failed after the kernel driver was
        already released. Both states hide the block device from the kernel."""
        driver = self.get_disk_device_driver(node_name, bdf)
        return driver.replace("-", "_") in constant.USERSPACE_PCI_DRIVERS or \
            driver in ("", constant.NO_PCI_DRIVER)

    def bind_disk_device_to_userspace_driver(self, node_name, bdf):
        """Simulate a disk creation that was interrupted after binding the device."""
        pod_name = self.get_v2_instance_manager_pod_name(node_name)
        logging(f"Binding device {bdf} on node {node_name} to a userspace PCI driver")
        # The bind mode only rebinds the device, unlike the default config mode which
        # also reallocates hugepages underneath the running SPDK target.
        pod_exec(pod_name, constant.LONGHORN_NAMESPACE,
                 f"PCI_ALLOWED={bdf} DRIVER_OVERRIDE=vfio-pci {constant.SPDK_SETUP_SCRIPT} bind")
        self.wait_for_disk_device_detached_from_kernel_driver(node_name, bdf)

    def unbind_disk_device_from_userspace_driver(self, node_name, bdf):
        pod_name = self.get_v2_instance_manager_pod_name(node_name)
        logging(f"Unbinding device {bdf} on node {node_name} from its userspace PCI driver")
        pod_exec(pod_name, constant.LONGHORN_NAMESPACE, f"{constant.SPDK_SETUP_SCRIPT} unbind {bdf}")

    def wait_for_disk_device_detached_from_kernel_driver(self, node_name, bdf):
        for i in range(self.retry_count):
            logging(f"Waiting for device {bdf} on node {node_name} detached from its kernel driver ... ({i})")
            if self.is_disk_device_detached_from_kernel_driver(node_name, bdf):
                return
            time.sleep(self.retry_interval)
        assert False, f"Device {bdf} on node {node_name} is still driven by the kernel: {self.get_disk_device_driver(node_name, bdf)}"

    def wait_for_disk_device_released(self, node_name, bdf):
        for i in range(self.retry_count):
            driver = self.get_disk_device_driver(node_name, bdf)
            logging(f"Waiting for device {bdf} on node {node_name} released back to its kernel driver, current driver = {driver} ... ({i})")
            if not self.is_disk_device_detached_from_kernel_driver(node_name, bdf):
                return
            time.sleep(self.retry_interval)
        assert False, f"Device {bdf} on node {node_name} is not driven by the kernel, current driver {self.get_disk_device_driver(node_name, bdf)}"

    def is_disk_schedulable(self, node_name, disk_name):
        node = get_longhorn_client().by_id_node(node_name)
        disk = node["disks"].get(disk_name)
        if disk is None:
            return False
        conditions = disk["conditions"]
        return conditions["Ready"]["status"] == "True" and conditions["Schedulable"]["status"] == "True"

    def wait_for_disk_schedulable(self, node_name, disk_name):
        for i in range(self.retry_count):
            logging(f"Waiting for disk {disk_name} on node {node_name} ready and schedulable ... ({i})")
            try:
                if self.is_disk_schedulable(node_name, disk_name):
                    return
            except Exception as e:
                logging(f"Getting disk {disk_name} on node {node_name} failed: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Disk {disk_name} on node {node_name} is not ready and schedulable: {get_longhorn_client().by_id_node(node_name)['disks']}"
