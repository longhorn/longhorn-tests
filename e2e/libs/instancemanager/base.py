import time
import re
import json
from kubernetes import client

from node import Node

from utility.utility import get_longhorn_client
from utility.utility import get_retry_count_and_interval
from utility.utility import logging
from utility.utility import subprocess_exec_cmd
import utility.constant as constant
from workload.pod import delete_pod
from workload.pod import list_pods
from datetime import datetime, timezone, timedelta


class Base:

    def __init__(self):
        self.node = Node()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def wait_for_all_instance_manager_running(self):
        longhorn_client = get_longhorn_client()
        worker_nodes = self.node.list_node_names_by_role("worker")

        for i in range(self.retry_count):
            try:
                instance_managers = longhorn_client.list_instance_manager()
                instance_manager_map = {}
                for im in instance_managers:
                    if im.currentState == "running":
                        instance_manager_map[im.nodeID] = im
                if len(instance_manager_map) == len(worker_nodes):
                    break
            except Exception as e:
                logging(f"Getting instance manager state error: {e}")

            logging(f"Waiting for all instance manager running, retry ({i}) ...")
            time.sleep(self.retry_interval)

        assert len(instance_manager_map) == len(worker_nodes), f"expect all instance managers running, instance_managers = {instance_managers}, instance_manager_map = {instance_manager_map}"

    def wait_for_all_instance_manager_running_with_default_image(self):
        longhorn_client = get_longhorn_client()
        worker_nodes = self.node.list_node_names_by_role("worker")
        default_instance_manager_image = longhorn_client.by_id_setting("default-instance-manager-image").value
        instance_managers = []
        instance_manager_map = {}

        for i in range(self.retry_count):
            try:
                instance_managers = longhorn_client.list_instance_manager()
                instance_manager_map = {}
                for im in instance_managers:
                    if im.currentState != "running":
                        continue
                    if im.image != default_instance_manager_image:
                        continue
                    instance_manager_map[im.nodeID] = im
                if len(instance_manager_map) == len(worker_nodes):
                    return
            except Exception as e:
                logging(f"Getting instance manager state/image error: {e}")

            logging(
                f"Waiting for all instance manager running with default image "
                f"{default_instance_manager_image}, retry ({i}) ..."
            )
            time.sleep(self.retry_interval)

        assert len(instance_manager_map) == len(worker_nodes), (
            f"expect all worker nodes to have running instance managers with "
            f"default image {default_instance_manager_image}, "
            f"instance_managers = {instance_managers}, "
            f"instance_manager_map = {instance_manager_map}"
        )

    def wait_for_all_instance_manager_upgrades_completed(self):
        worker_nodes = self.node.list_node_names_by_role("worker")
        expected_nodes = set(worker_nodes)
        instance_manager_upgrades = []
        completed_nodes = set()

        cmd = (
            f"kubectl get instancemanagerupgrades.longhorn.io "
            f"-n {constant.LONGHORN_NAMESPACE} -ojson"
        )

        for i in range(self.retry_count):
            try:
                instance_manager_upgrades = json.loads(subprocess_exec_cmd(cmd, verbose=False)).get("items", [])
                completed_nodes = set()
                active_upgrades = []

                for upgrade in instance_manager_upgrades:
                    node_id = upgrade.get("spec", {}).get("nodeID", "")
                    state = upgrade.get("status", {}).get("state", "")
                    if node_id not in expected_nodes:
                        continue
                    if state == "completed":
                        completed_nodes.add(node_id)
                    else:
                        active_upgrades.append({
                            "name": upgrade.get("metadata", {}).get("name", ""),
                            "nodeID": node_id,
                            "state": state,
                        })

                if completed_nodes == expected_nodes:
                    return

                if (i + 1) % 10 == 0:
                    logging(
                        f"Waiting for all instance manager upgrades completed, "
                        f"completed_nodes={sorted(completed_nodes)}, "
                        f"expected_nodes={sorted(expected_nodes)}, "
                        f"active_upgrades={active_upgrades}, retry ({i + 1}) ..."
                    )
            except Exception as e:
                logging(f"Getting instance manager upgrade state error: {e}")

            time.sleep(self.retry_interval)

        assert completed_nodes == expected_nodes, (
            f"expect all worker nodes to have completed instance manager upgrades, "
            f"completed_nodes={sorted(completed_nodes)}, "
            f"expected_nodes={sorted(expected_nodes)}, "
            f"instance_manager_upgrades={instance_manager_upgrades}"
        )

    def wait_for_all_instance_manager_removed(self):
        longhorn_client = get_longhorn_client()

        for i in range(self.retry_count):
            try:
                instance_managers = longhorn_client.list_instance_manager()
                if len(instance_managers) == 0:
                    logging(f"All instance managers have been removed")
                    return
            except Exception as e:
                logging(f"Getting instance manager state error: {e}")

            logging(f"Waiting for all instance managers to be removed, retry ({i}) ... current count: {len(instance_managers)}")
            time.sleep(self.retry_interval)

        assert False, f"Expected all instance managers to be removed, but still found {len(instance_managers)} instance managers: {instance_managers}"

    def wait_all_instance_managers_recreated(self, data_engine="v1"):
        retry_count, retry_interval = get_retry_count_and_interval()
        core_api = client.CoreV1Api()
        baseline_time = datetime.now(timezone.utc) - timedelta(seconds=10)

        for i in range(retry_count):
            ims = get_longhorn_client().list_instance_manager()
            im_names = [im.name for im in ims if im.dataEngine == data_engine]
            recreated = []
            logging(f"Checking {data_engine} instance managers {im_names} have recreated ({i})")

            for im_name in im_names:
                try:
                    pod = core_api.read_namespaced_pod(name=im_name, namespace=constant.LONGHORN_NAMESPACE)
                    creation_time = pod.metadata.creation_timestamp
                    if creation_time > baseline_time:
                        recreated.append(im_name)
                    else:
                        logging(f"Instance manager {im_name} not recreated")
                except Exception as e:
                    logging(f"Checking instance manager existence error: {e}")
                    continue

            if len(im_names) > 0 and len(recreated) == len(im_names):
                logging(f"All {data_engine} instance-manager pods have restarted: {recreated}")
                return
            time.sleep(retry_interval)

        assert False, f"{data_engine} instance managers never recreated after {retry_count} attempts"

    def check_all_instance_managers_not_restart(self, data_engine="v1"):

        ims = get_longhorn_client().list_instance_manager()
        im_names = [im.name for im in ims if im.dataEngine == data_engine]
        logging(f"Checking {data_engine} instance managers {im_names} didn't restart")

        core_api = client.CoreV1Api()
        for im_name in im_names:
            pod = core_api.read_namespaced_pod(name=im_name, namespace=constant.LONGHORN_NAMESPACE)
            if pod.status.container_statuses[0].restart_count != 0:
                logging(f"Unexpected instance manager restart: {pod}")
                time.sleep(self.retry_count)
                assert False, f"Unexpected instance manager restart: {pod}"

    def check_instance_manager_existence_on_node(self, node_name, engine_type="v1", exist=True):
        longhorn_client = get_longhorn_client()
        worker_nodes = self.node.list_node_names_by_role("worker")

        retry_count, retry_interval = get_retry_count_and_interval()
        for i in range(retry_count):
            logging(f"Waiting for {engine_type} instance manager {'running' if exist else 'not running'} on node {node_name} ... ({i})")
            try:
                label_selector = f"longhorn.io/component=instance-manager,longhorn.io/data-engine={engine_type},longhorn.io/node={node_name}"
                ims = list_pods(constant.LONGHORN_NAMESPACE, label_selector)
                if exist:
                    if len(ims) > 0:
                        logging(f"Got {engine_type} instance manager running on node {node_name}")
                        return
                else:
                    if len(ims) == 0:
                        logging(f"Found no {engine_type} instance manager running on node {node_name}")
                        return
            except Exception as e:
                logging(f"Checking instance manager existence error: {e}")
            time.sleep(retry_interval)

        assert False, f"Failed to check instance manager existence"

    def delete_instance_manager_on_node(self, node_name, engine_type="v1"):
        longhorn_client = get_longhorn_client()
        worker_nodes = self.node.list_node_names_by_role("worker")

        try:
            label_selector = f"longhorn.io/component=instance-manager,longhorn.io/data-engine={engine_type},longhorn.io/node={node_name}"
            ims = list_pods(constant.LONGHORN_NAMESPACE, label_selector)
            for im in ims:
                logging(f"Got {engine_type} instance manager running on node {node_name}: {im.metadata.name}")
                delete_pod(im.metadata.name, namespace=constant.LONGHORN_NAMESPACE, wait=False)
            return
        except Exception as e:
            logging(f"Deleting {engine_type} instance manager on node {node_name} error: {e}")

        assert False, f"Failed to delete {engine_type} instance manager on node {node_name}"

    def wait_for_instance_manager_cr_engine_instances_to_be_cleaned_up(self, node_name, engine_type="v1"):
        cmd = f"kubectl get instancemanager -l longhorn.io/node={node_name},longhorn.io/data-engine={engine_type} -n {constant.LONGHORN_NAMESPACE} -ojson"
        for i in range(self.retry_count):
            logging(f"Waiting for engine instances in {engine_type} instance manager on node {node_name} to be cleaned up ... ({i})")
            cr = json.loads(subprocess_exec_cmd(cmd, verbose=False))['items'][0]
            if "instanceEngines" in cr["status"] and cr['status']['instanceEngines']:
                time.sleep(self.retry_interval)
            else:
                return
        assert False, f"Failed to clean up engine instances in {engine_type} instance manager on node {node_name}: {cr}"

    def get_instance_manager_pod_on_node(self, node_name, engine_type):
        label_selector = f"longhorn.io/component=instance-manager,longhorn.io/data-engine={engine_type},longhorn.io/node={node_name}"
        for i in range(self.retry_count):
            try:
                ims = list_pods(constant.LONGHORN_NAMESPACE, label_selector)
                for pod in ims:
                    if pod.status.phase == "Running":
                        return pod.metadata.name
            except Exception as e:
                logging(f"Getting {engine_type} instance manager pod on node {node_name} error: {e} ... ({i})")
            time.sleep(self.retry_interval)
        assert False, f"Failed to get running {engine_type} instance manager pod on node {node_name} after {self.retry_count} attempts"

    # Node group settings resolve per node, so the checks below look at the
    # instance manager pod that is actually scheduled on a node (spec.nodeName)
    # instead of trusting the longhorn.io/node label only.
    def list_instance_manager_pods_on_node(self, node_name, engine_type="v2"):
        label_selector = f"longhorn.io/component=instance-manager,longhorn.io/data-engine={engine_type}"
        pods = list_pods(constant.LONGHORN_NAMESPACE, label_selector)
        return [pod for pod in pods if pod.spec.node_name == node_name]

    @staticmethod
    def _quantity_to_number(quantity):
        quantity = str(quantity).strip()
        suffixes = {
            "Ki": 1024, "Mi": 1024 ** 2, "Gi": 1024 ** 3, "Ti": 1024 ** 4,
            "k": 1000, "K": 1000, "M": 1000 ** 2, "G": 1000 ** 3, "T": 1000 ** 4,
        }
        for suffix, multiplier in suffixes.items():
            if quantity.endswith(suffix):
                return float(quantity[:-len(suffix)]) * multiplier
        if quantity.endswith("m"):
            return float(quantity[:-1]) / 1000
        return float(quantity)

    def _is_quantity_equal(self, actual, expected):
        if actual is None:
            return False
        if str(actual) == str(expected):
            return True
        try:
            return self._quantity_to_number(actual) == self._quantity_to_number(expected)
        except ValueError:
            return False

    @staticmethod
    def _get_container_env_value(container, env_name):
        for env in container.env or []:
            if env.name == env_name:
                return env.value if env.value is not None else ""
        return None

    @staticmethod
    def _get_spdk_cpumask_from_args(container):
        args = " ".join((container.command or []) + (container.args or []))
        match = re.search(r"--spdk-cpumask[=\s]+[\"']?(0x[0-9a-fA-F]+)", args)
        return match.group(1) if match else None

    def _wait_for_instance_manager_pods_on_node(self, node_name, engine_type, description, check):
        """Wait until every live instance manager pod of engine_type on
        node_name is Running and satisfies check(container) -> (ok, detail).

        Pods being terminated are ignored so a pod recreation triggered by a
        node group setting change does not fail the check while the old pod
        is still going away.
        """
        details = []
        for i in range(self.retry_count):
            details = []
            all_matched = False
            try:
                pods = self.list_instance_manager_pods_on_node(node_name, engine_type)
                live_pods = [pod for pod in pods if pod.metadata.deletion_timestamp is None]
                matched = 0
                for pod in live_pods:
                    container = pod.spec.containers[0]
                    ok, detail = check(container)
                    details.append(f"{pod.metadata.name}: phase={pod.status.phase}, {detail}")
                    if ok and pod.status.phase == "Running":
                        matched += 1
                all_matched = len(live_pods) > 0 and matched == len(live_pods)
            except Exception as e:
                details = [f"error: {e}"]
            if all_matched:
                logging(f"{engine_type} instance manager pod on node {node_name} has {description}: {details}")
                return
            logging(f"Waiting for {engine_type} instance manager pod on node {node_name} to have {description} ... ({i}) {details}")
            time.sleep(self.retry_interval)
        assert False, f"{engine_type} instance manager pod on node {node_name} does not have {description}: {details}"

    def wait_for_instance_manager_pod_spdk_cpumask(self, node_name, mask, engine_type="v2"):
        def check(container):
            actual = self._get_spdk_cpumask_from_args(container)
            return (actual is not None and actual.lower() == str(mask).lower(),
                    f"spdk-cpumask={actual}")
        self._wait_for_instance_manager_pods_on_node(node_name, engine_type, f"spdk cpumask {mask}", check)

    def wait_for_instance_manager_pod_resource_requests(self, node_name, cpu, memory, engine_type="v2"):
        def check(container):
            requests = (container.resources.requests if container.resources else None) or {}
            actual_cpu = requests.get("cpu")
            actual_memory = requests.get("memory")
            ok = self._is_quantity_equal(actual_cpu, cpu) and self._is_quantity_equal(actual_memory, memory)
            return ok, f"requests={requests}"
        self._wait_for_instance_manager_pods_on_node(
            node_name, engine_type, f"cpu request {cpu} and memory request {memory}", check)

    def wait_for_instance_manager_pod_env(self, node_name, env_name, contains=None, not_contains=None, engine_type="v2"):
        def check(container):
            value = self._get_container_env_value(container, env_name)
            if value is None:
                return False, f"env {env_name} is absent"
            ok = (contains is None or contains in value) and \
                 (not_contains is None or not_contains not in value)
            return ok, f"env {env_name}={value}"
        description = f"env {env_name}"
        if contains is not None:
            description += f" containing {contains}"
        if not_contains is not None:
            description += f" not containing {not_contains}"
        self._wait_for_instance_manager_pods_on_node(node_name, engine_type, description, check)

    def wait_for_instance_manager_pod_env_absent(self, node_name, env_name, engine_type="v2"):
        def check(container):
            value = self._get_container_env_value(container, env_name)
            return value is None, f"env {env_name}={value}"
        self._wait_for_instance_manager_pods_on_node(node_name, engine_type, f"no env {env_name}", check)
