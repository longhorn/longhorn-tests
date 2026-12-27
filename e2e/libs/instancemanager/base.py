import time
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

    def get_instance_manager_pod_resources(self, data_engine="v1"):
        label_selector = f"longhorn.io/component=instance-manager,longhorn.io/data-engine={data_engine}"
        resources = {}
        for pod in list_pods(constant.LONGHORN_NAMESPACE, label_selector):
            status = pod.status.container_statuses[0] if pod.status.container_statuses else None
            actual = None
            if status is not None and status.resources and status.resources.requests:
                actual = status.resources.requests.get("cpu")
            resources[pod.metadata.name] = {
                "uid": pod.metadata.uid,
                "restart_count": status.restart_count if status else None,
                "spec_cpu": pod.spec.containers[0].resources.requests.get("cpu"),
                "actual_cpu": actual,
            }
        return resources

    def record_instance_manager_pods(self, data_engine="v1"):
        if not hasattr(self, "recorded_instance_manager_pods"):
            self.recorded_instance_manager_pods = {}
        self.recorded_instance_manager_pods[data_engine] = self.get_instance_manager_pod_resources(data_engine)
        logging(f"Recorded {data_engine} instance manager pods: {self.recorded_instance_manager_pods[data_engine]}")

    def wait_for_instance_manager_cpu_resized_in_place(self, data_engine="v1"):
        # CPU request must change on every pod (spec and actual in status), while
        # the pod UID and restart count stay the same (no disruption).
        before = self.recorded_instance_manager_pods[data_engine]
        after = {}
        for i in range(self.retry_count):
            after = self.get_instance_manager_pod_resources(data_engine)
            assert set(after) == set(before), \
                f"{data_engine} instance manager pods were recreated: before={before}, after={after}"
            done = True
            for name, new in after.items():
                old = before[name]
                assert new["uid"] == old["uid"] and new["restart_count"] == old["restart_count"], \
                    f"{data_engine} instance manager {name} was disrupted: before={old}, after={new}"
                if new["spec_cpu"] == old["spec_cpu"] or new["spec_cpu"] != new["actual_cpu"]:
                    done = False
            if done:
                logging(f"{data_engine} instance managers resized in place: {after}")
                self.recorded_instance_manager_pods[data_engine] = after
                return
            logging(f"Waiting for {data_engine} instance managers resized in place, retry ({i}) ...")
            time.sleep(self.retry_interval)
        assert False, f"Timeout waiting for {data_engine} instance managers resized in place: {after}"

    def check_instance_manager_cpu_not_changed(self, data_engine="v1"):
        # Used while volumes are attached and a non-resizable change is pending.
        before = self.recorded_instance_manager_pods[data_engine]
        for i in range(self.retry_count):
            after = self.get_instance_manager_pod_resources(data_engine)
            assert after == before, \
                f"{data_engine} instance managers unexpectedly changed: before={before}, after={after}"
            time.sleep(self.retry_interval)

    def wait_for_instance_manager_cpu_resized_by_recreation(self, data_engine="v1"):
        before = self.recorded_instance_manager_pods[data_engine]
        old_uids = {p["uid"] for p in before.values()}
        after = {}
        for i in range(self.retry_count):
            after = self.get_instance_manager_pod_resources(data_engine)
            if len(after) == len(before) and all(
                    p["uid"] not in old_uids and p["spec_cpu"] == p["actual_cpu"] for p in after.values()):
                logging(f"{data_engine} instance managers recreated: {after}")
                self.recorded_instance_manager_pods[data_engine] = after
                return
            logging(f"Waiting for {data_engine} instance managers recreated, retry ({i}) ...")
            time.sleep(self.retry_interval)
        assert False, f"Timeout waiting for {data_engine} instance managers recreated: {after}"

    def wait_for_instance_manager_resizing_event(self, data_engine="v1", reason="Resizing"):
        core_api = client.CoreV1Api()
        names = set(self.get_instance_manager_pod_resources(data_engine))
        missing = names
        for i in range(self.retry_count):
            events = core_api.list_namespaced_event(
                constant.LONGHORN_NAMESPACE,
                field_selector="involvedObject.kind=InstanceManager").items
            seen = {e.involved_object.name for e in events if e.reason == reason}
            missing = names - seen
            if not missing:
                return
            logging(f"Waiting for {reason} events on {missing}, retry ({i}) ...")
            time.sleep(self.retry_interval)
        assert False, f"Timeout waiting for {reason} events on {missing}"

    def get_kubernetes_minor_version(self):
        info = client.VersionApi().get_code()
        return int("".join(ch for ch in info.minor if ch.isdigit()))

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
