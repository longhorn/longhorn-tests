import multiprocessing
import asyncio
import time

from kubernetes import client
from kubernetes.client.rest import ApiException

from node import Node

from persistentvolumeclaim import PersistentVolumeClaim

from utility.utility import get_retry_count_and_interval
from utility.utility import pod_exec
from utility.utility import get_longhorn_namespace

from workload.pod import get_volume_name_by_pod
from workload.pod import new_pvc_pod_manifest
from workload.pod import create_pod
from workload.pod import delete_pod
from workload.pod import wait_delete_pod
from workload.pod import list_pods
from workload.pod import cleanup_pods
from workload.pod import check_pod_did_not_restart
from workload.pod import wait_for_pod_status
from workload.workload import get_workload_pod_data_checksum
from workload.workload import check_workload_pod_data_checksum
from workload.workload import check_pod_data_checksum
from workload.workload import check_workload_pod_data_exists
from workload.workload import get_workload_pods
from workload.workload import get_workload_pod_names
from workload.workload import get_workload_persistent_volume_claim_name
from workload.workload import get_workload_volume_name
from workload.workload import is_workload_pods_has_annotations
from workload.workload import is_workload_pods_has_cni_interface
from workload.workload import keep_writing_pod_data, stop_writing_pod_data
from workload.workload import make_block_device_filesystem_in_workload_pod
from workload.workload import mount_block_device_in_workload_pod
from workload.workload import write_pod_random_data
from workload.workload import write_pod_large_data
from workload.workload import wait_for_workload_pods_container_creating_or_running
from workload.workload import wait_for_workload_pods_running
from workload.workload import wait_for_workload_pods_stable
from workload.workload import wait_for_workload_pods_recreated
from workload.workload import wait_for_workload_pod_kept_in_state
from workload.workload import run_commands_in_pod
from workload.workload import get_workload_node_name
from workload.workload import get_all_workload_node_names
from workload.workload import check_workload_pods_not_restarted
from workload.workload import wait_for_workload_pods_restarted
from workload.workload import check_workload_pods_not_recreated
from workload.workload import rollout_restart_workload
from workload.workload import rollout_status_workload
from workload.workload import get_workload_pod_name_not_on_node

from utility.constant import ANNOT_CHECKSUM
from utility.constant import ANNOT_EXPANDED_SIZE
from utility.constant import LABEL_LONGHORN_COMPONENT
from utility.constant import BLOCK_PVC_VOLUME_DEVICE_PATH
from utility.constant import CONTINUOUS_FIO_COMPLETION_TIMEOUT
from utility.constant import CONTINUOUS_FIO_DONE_FILE
from utility.constant import CONTINUOUS_FIO_FAILED_FILE
from utility.constant import CONTINUOUS_FIO_FILE_PREFIX
from utility.constant import CONTINUOUS_FIO_JOBS
from utility.constant import CONTINUOUS_FIO_LOG_FILE
from utility.constant import CONTINUOUS_FIO_POLL_INTERVAL
from utility.constant import CONTINUOUS_FIO_SIZE
from utility.constant import CONTINUOUS_FIO_VERIFY_BACKLOG
import utility.constant as constant
from utility.utility import convert_size_to_bytes
from utility.utility import logging
from utility.utility import list_namespaced_pod
from utility.utility import get_retry_count_and_interval

from volume import Volume
from datetime import datetime, timezone


class workload_keywords:

    def __init__(self):
        self.node = Node()
        self.persistentvolumeclaim = PersistentVolumeClaim()
        self.volume = Volume()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def create_pod(self, pod_name, claim_name, block_volume=False, image=None, args=None):
        logging(f'Creating pod {pod_name} using pvc {claim_name}')
        create_pod(new_pvc_pod_manifest(pod_name, claim_name, block_volume=block_volume, image=image, args=args))

    def delete_pod(self, pod_name, namespace='default', wait=True):
        logging(f'Deleting pod {pod_name} in namespace {namespace}')
        delete_pod(pod_name, namespace, wait)

    def wait_until_pod_deleted(self, pod_name, namespace='default'):
        logging(f'Waiting for pod {pod_name} in namespace {namespace} to be deleted')
        wait_delete_pod(pod_name, namespace)

    def list_pods(self, namespace, label_selector):
        logging(f'Listing pods with label {label_selector} in namespace {namespace}')
        pods = list_pods(namespace, label_selector)
        return [pod.metadata.name for pod in pods]

    def cleanup_pods(self):
        cleanup_pods()

    def get_workload_pod_data_checksum(self, workload_name, file_name):
        logging(f'Getting checksum for file {file_name} in workload {workload_name}')
        return get_workload_pod_data_checksum(workload_name, file_name)

    def check_workload_pod_data_exists(self, workload_name, file_name):
        return check_workload_pod_data_exists(workload_name, file_name)

    def delete_workload_pod_on_node(self, workload_name, node_name, namespace="default", label_selector="", wait=True):
        pods = get_workload_pods(workload_name, namespace=namespace, label_selector=label_selector)
        for pod in pods:
            if pod.spec.node_name == node_name:
                logging(f'Deleting pod {pod.metadata.name} on node {node_name}')
                delete_pod(pod.metadata.name, namespace=namespace, wait=wait)

    def get_workload_pod_name(self, workload_name, namespace="default"):
        return get_workload_pod_names(workload_name, namespace)[0]

    def get_workload_kubernetes_volume_attachment(self, workload_name):
        pv_name = get_workload_volume_name(workload_name)
        node_name = self.get_workload_pod_node_name(workload_name)
        attachments = [
            attachment
            for attachment in client.StorageV1Api().list_volume_attachment().items
            if attachment.spec.source.persistent_volume_name == pv_name
            and attachment.spec.node_name == node_name
            and attachment.spec.attacher == "driver.longhorn.io"
        ]
        assert len(attachments) == 1, (
            f'Expected one Kubernetes VolumeAttachment for PV {pv_name} '
            f'on node {node_name}, found {len(attachments)}')
        attachment = attachments[0]
        assert attachment.status.attached, (
            f'Kubernetes VolumeAttachment {attachment.metadata.name} is not attached')
        assert attachment.metadata.deletion_timestamp is None, (
            f'Kubernetes VolumeAttachment {attachment.metadata.name} is being deleted')
        logging(f'Recorded Kubernetes VolumeAttachment {attachment.metadata.name} '
                f'for PV {pv_name} on node {node_name}')
        return attachment.metadata.name

    def kubernetes_volume_attachment_should_exist(self, attachment_name):
        logging(f'Checking Kubernetes VolumeAttachment {attachment_name} exists')
        client.StorageV1Api().read_volume_attachment(attachment_name)

    def wait_for_kubernetes_volume_attachment_deleted(self, attachment_name):
        api = client.StorageV1Api()
        for i in range(self.retry_count):
            logging(f'Waiting for Kubernetes VolumeAttachment {attachment_name} '
                    f'to be deleted ... ({i})')
            try:
                api.read_volume_attachment(attachment_name)
            except ApiException as exc:
                if exc.status == 404:
                    return
                raise
            time.sleep(self.retry_interval)
        raise AssertionError(
            f'Kubernetes VolumeAttachment {attachment_name} was not deleted')

    def get_workload_pod_uid(self, workload_name, namespace="default"):
        pods = get_workload_pods(workload_name, namespace=namespace)
        assert pods, f"No pods found for workload {workload_name} in namespace {namespace}"
        return pods[0].metadata.uid

    def request_workload_volume_remount(self, workload_name):
        volume_name = get_workload_volume_name(workload_name)
        pod_name = self.get_workload_pod_name(workload_name)
        # Use the pod's clock and ensure the request is later than its start
        # time, which has second precision.
        time.sleep(2)
        remount_requested_at = pod_exec(
            pod_name, "default", "date -u +%Y-%m-%dT%H:%M:%SZ").strip()
        datetime.strptime(remount_requested_at, "%Y-%m-%dT%H:%M:%SZ")
        logging(f"Requesting remount of volume {volume_name} for pod {pod_name} "
                f"at {remount_requested_at}")
        client.CustomObjectsApi().patch_namespaced_custom_object_status(
            group="longhorn.io",
            version="v1beta2",
            namespace=get_longhorn_namespace(),
            plural="volumes",
            name=volume_name,
            body={"status": {"remountRequestedAt": remount_requested_at}},
        )
        return pod_name

    def get_workload_pod_names(self, workload_name, namespace="default"):
        return get_workload_pod_names(workload_name, namespace)

    def get_workload_pod_node_name(self, workload_name, namespace="default"):
        pods = get_workload_pods(workload_name, namespace=namespace)
        assert len(pods) > 0, f"No pods found for workload {workload_name} in namespace {namespace}"
        return pods[0].spec.node_name

    def get_all_workload_node_names(self, workload_name, namespace="default"):
        return get_all_workload_node_names(workload_name, namespace=namespace)

    def get_workload_pod_name_not_on_node(self, workload_name, node_name, namespace="default"):
        return get_workload_pod_name_not_on_node(workload_name, node_name, namespace=namespace)

    def get_workload_persistent_volume_claim_name(self, workload_name):
        return get_workload_persistent_volume_claim_name(workload_name)

    def get_workload_volume_name(self, workload_name):
        return get_workload_volume_name(workload_name)

    def make_block_device_filesystem_in_workload_pod(self, workload_name):
        pod_name = get_workload_pod_names(workload_name)[0]

        logging(f'Making file system on block device in pod {pod_name}')
        make_block_device_filesystem_in_workload_pod(pod_name)

    def mount_block_device_in_workload_pod(self, workload_name, mount_point):
        pod_name = get_workload_pod_names(workload_name)[0]

        logging(f'Mounting block device on {mount_point} in pod {pod_name}')
        mount_block_device_in_workload_pod(pod_name, mount_point)

    def write_workload_pod_random_data(self, workload_name, size_in_mb, file_name):
        pod_name = get_workload_pod_names(workload_name)[0]

        logging(f'Writing {size_in_mb} MB random data to pod {pod_name} file {file_name}')
        checksum = write_pod_random_data(pod_name, size_in_mb, file_name)

        logging(f"Storing pod {pod_name} file {file_name} checksum = {checksum}")

        volume_name = get_volume_name_by_pod(pod_name)
        self.volume.set_data_checksum(volume_name, file_name, checksum)
        self.volume.set_last_data_checksum(volume_name, checksum)

    def write_and_check_all_workload_pod_random_data(self, workload_name, size_in_mb, file_name):
        """
        Write random data to all pods in the workload and verify checksums.
        This is used to test that all replicas are working correctly.
        """
        pod_names = get_workload_pod_names(workload_name)
        
        if not pod_names:
            raise Exception(f"No pods found for workload {workload_name}")
        
        logging(f'Writing and checking {size_in_mb} MB random data to all {len(pod_names)} pods in workload {workload_name}')
        
        for pod_name in pod_names:
            logging(f'Writing {size_in_mb} MB random data to pod {pod_name} file {file_name}')
            checksum = write_pod_random_data(pod_name, size_in_mb, file_name)
            
            logging(f'Checking pod {pod_name} file {file_name} checksum = {checksum}')
            check_pod_data_checksum(pod_name, file_name, checksum)

    def write_workload_pod_large_data(self, workload_name, size_in_gb, file_name):
        pod_name = get_workload_pod_names(workload_name)[0]

        logging(f'Writing {size_in_gb} GB large data to pod {pod_name} file {file_name}')
        checksum = write_pod_large_data(pod_name, size_in_gb, file_name)

        logging(f"Storing pod {pod_name} file {file_name} checksum = {checksum}")

        volume_name = get_volume_name_by_pod(pod_name)
        self.volume.set_data_checksum(volume_name, file_name, checksum)
        self.volume.set_last_data_checksum(volume_name, checksum)

    def check_workload_pod_data_checksum(self, workload_name, file_name, expected_checksum=""):
        pod_name = get_workload_pod_names(workload_name)[0]
        volume_name = get_volume_name_by_pod(pod_name)
        if not expected_checksum:
            expected_checksum = self.volume.get_data_checksum(volume_name, file_name)

        logging(f'Checking checksum for file {file_name} in workload {workload_name}')
        check_workload_pod_data_checksum(expected_checksum, workload_name, file_name)

    def keep_writing_workload_pod_data(self, workload_name):
        pod_name = get_workload_pod_names(workload_name)[0]

        logging(f'Keep writing data to pod {pod_name}')
        keep_writing_pod_data(pod_name)

    def stop_writing_workload_pod_data(self, workload_name):
        pod_name = get_workload_pod_names(workload_name)[0]

        logging(f'Stopping writing data to pod {pod_name}')
        stop_writing_pod_data(pod_name)

    def run_commands_workload_pod(self, workload_name, commands):
        pod_name = get_workload_pod_names(workload_name)[0]
        logging(f'Running commands {commands} in pod {pod_name}')
        run_commands_in_pod(pod_name, commands)

    def wait_for_workload_pods_container_creating_or_running(self, workload_name, namespace="default"):
        logging(f'Waiting for {namespace} workload {workload_name} pods container creating or running')
        wait_for_workload_pods_container_creating_or_running(workload_name, namespace=namespace)

    def wait_for_workload_pods_running(self, workload_name, namespace="default"):
        logging(f'Waiting for {namespace} workload {workload_name} pods running')
        wait_for_workload_pods_running(workload_name, namespace=namespace)

    def wait_for_workloads_pods_running(self, workload_names, namespace="default"):
        logging(f'Waiting for {namespace} workloads {workload_names} pods running')
        with multiprocessing.Pool(processes=len(workload_names)) as pool:
            pool.starmap(wait_for_workload_pods_running, [(name, namespace) for name in workload_names])

        pool.join()

    async def wait_for_workloads_pods_stably_running(self, workloads, namespace="default"):
        logging(f'Waiting for workloads {workloads} pods stable')

        async def wait_for_workloads_tasks():
            tasks = []
            for workload_name in workloads:
                tasks.append(
                    asyncio.create_task(wait_for_workload_pods_stable(workload_name, namespace=namespace), name=workload_name)
                )

            done, pending = await asyncio.wait(tasks, return_when=asyncio.ALL_COMPLETED)
            for task in done:
                if task.exception():
                    assert False, task.exception()
            logging(f"All workloads {workloads} pods are stably running now")

        await wait_for_workloads_tasks()

    async def wait_for_workload_pods_stable(self, workload_name, namespace="default"):
        logging(f'Waiting for {namespace} workload {workload_name} pod stable')
        await wait_for_workload_pods_stable(workload_name, namespace=namespace)

    def wait_for_workload_pods_recreated(self, workload_name, workload_kind, namespace="default"):
        logging(f'Waiting for {namespace} {workload_kind} {workload_name} pods to be recreated')
        wait_for_workload_pods_recreated(workload_name, workload_kind, namespace=namespace)

    def wait_for_workload_volume_healthy(self, workload_name):
        volume_name = get_workload_volume_name(workload_name)

        logging(f'Waiting for workload {workload_name} volume {volume_name} to be healthy')
        self.volume.wait_for_volume_healthy(volume_name)

    def wait_for_workload_volume_attached(self, workload_name):
        volume_name = get_workload_volume_name(workload_name)

        logging(f'Waiting for workload {workload_name} volume {volume_name} to be attached')
        self.volume.wait_for_volume_attached(volume_name)

    def wait_for_workload_volume_detached(self, workload_name):
        volume_name = get_workload_volume_name(workload_name)

        logging(f'Waiting for {workload_name} volume {volume_name} to be detached')
        self.volume.wait_for_volume_detached(volume_name)

    def expand_workload_claim_size(self, workload_name, size_in_byte, claim_index=0, skip_retry=False):
        claim_name = get_workload_persistent_volume_claim_name(workload_name, index=claim_index)
        current_size = self.persistentvolumeclaim.get(claim_name).spec.resources.requests['storage']
        current_size_byte = convert_size_to_bytes(current_size)

        logging(f'Expanding {workload_name} persistentvolumeclaim {claim_name} from {current_size_byte} to {size_in_byte}')
        self.persistentvolumeclaim.expand(claim_name, size_in_byte, skip_retry=skip_retry)

    def expand_workload_claim_size_with_additional_bytes(self, workload_name, size_in_byte, claim_index=0, skip_retry=False):
        claim_name = get_workload_persistent_volume_claim_name(workload_name, index=claim_index)
        current_size = self.persistentvolumeclaim.get(claim_name).spec.resources.requests['storage']
        current_size_byte = convert_size_to_bytes(current_size)

        logging(f'Expanding {workload_name} persistentvolumeclaim {claim_name} current size {current_size_byte} with additional {size_in_byte}')
        self.persistentvolumeclaim.expand_with_additional_bytes(claim_name, size_in_byte, skip_retry=skip_retry)

    def wait_for_workload_claim_size_expanded(self, workload_name, claim_index=0):
        claim_name = get_workload_persistent_volume_claim_name(workload_name, index=claim_index)
        expanded_size = self.persistentvolumeclaim.get_annotation_value(claim_name, ANNOT_EXPANDED_SIZE)
        volume_name = self.persistentvolumeclaim.get_volume_name(claim_name)

        logging(f'Waiting for {workload_name} volume {volume_name} to expand to {expanded_size}')
        self.volume.wait_for_volume_expand_to_size(volume_name, expanded_size)

    def wait_for_workload_pods_restarted(self, workload_name, timeout=None, namespace="default"):
        logging(f"Waiting for workload {workload_name} pods to restart")
        return wait_for_workload_pods_restarted(workload_name, namespace=namespace, timeout=timeout)

    def wait_for_pod_kept_in_state(self, workload_name, expect_state, namespace="default"):
        assert expect_state in ["Terminating", "ContainerCreating", "Running", "CrashLoopBackOff"], f"Unknown expected pod state: {expect_state}: "
        return wait_for_workload_pod_kept_in_state(workload_name, expect_state, namespace=namespace)

    def wait_for_workload_pod_on_node(self, workload_name, node_name, namespace="default"):
        logging(f"Waiting for workload {workload_name} pod on node {node_name} in namespace {namespace}")
        for i in range(self.retry_count):
            logging(f"Waiting for workload {workload_name} pod on node {node_name} ... ({i})")
            pods = get_workload_pods(workload_name, namespace=namespace)
            for pod in pods:
                if pod.spec.node_name == node_name:
                    logging(f"Workload {workload_name} pod {pod.metadata.name} is on node {node_name}")
                    return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for workload {workload_name} pod on node {node_name}"

    def wait_for_workload_pod_deleted_on_node(self, workload_name, node_name, namespace="default", label_selector=""):
        """
        Wait until no pod of the workload is left on the node, regardless of the pods on other nodes.
        """
        for i in range(self.retry_count):
            pods = get_workload_pods(workload_name, namespace=namespace, label_selector=label_selector)
            pods_on_node = [pod.metadata.name for pod in pods if pod.spec.node_name == node_name]
            logging(f"Waiting for workload {workload_name} pods on node {node_name} deleted, remaining: {pods_on_node} ... ({i})")
            if not pods_on_node:
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for workload {workload_name} pods on node {node_name} deleted, remaining: {pods_on_node}"

    def wait_for_workload_pod_not_on_node(self, workload_name, node_name, namespace="default"):
        logging(f"Waiting for workload {workload_name} pod not on node {node_name} in namespace {namespace}")
        for i in range(self.retry_count):
            logging(f"Waiting for workload {workload_name} pod not on node {node_name} ... ({i})")
            pods = get_workload_pods(workload_name, namespace=namespace)
            for pod in pods:
                if pod.spec.node_name != node_name:
                    logging(f"Workload {workload_name} pod {pod.metadata.name} is not on node {node_name}")
                    return
                time.sleep(self.retry_interval)
        assert False, f"Failed to wait for workload {workload_name} pod not on node {node_name}"

    def is_workloads_pods_has_annotations(self, workload_names, annotation_key, namespace=constant.LONGHORN_NAMESPACE):
        for workload_name in workload_names:

            label_selector = ""
            if workload_name == "longhorn-share-manager":
                label_selector = f"{LABEL_LONGHORN_COMPONENT}=share-manager"

            if not is_workload_pods_has_annotations(workload_name, annotation_key, namespace=namespace, label_selector=label_selector):
                return False
        return True

    def is_workloads_pods_has_cni_interface(self, workload_names, interface_name, namespace=constant.LONGHORN_NAMESPACE):
        for workload_name in workload_names:

            label_selector = ""
            if workload_name == "longhorn-share-manager":
                label_selector = f"{LABEL_LONGHORN_COMPONENT}=share-manager"

            if not is_workload_pods_has_cni_interface(workload_name, interface_name, namespace=namespace, label_selector=label_selector):
                return False
        return True

    def trim_workload_volume_filesystem(self, workload_name, is_expect_fail=False):
        volume_name = get_workload_volume_name(workload_name)
        self.volume.trim_filesystem(volume_name, is_expect_fail=is_expect_fail)

    def check_workload_pod_did_not_restart(self, workload_name):
        pod_name = get_workload_pod_names(workload_name)[0]
        logging(f"Checking workload {workload_name} pod {pod_name} did not restart")
        check_pod_did_not_restart(pod_name)

    def get_workload_pod_uids(self, workload_name):
        pod_list = get_workload_pods(workload_name)
        return {pod.metadata.name: pod.metadata.uid for pod in pod_list}

    def check_pod_not_restart_after_specific_time(self, namespace, label, time):        
        pods = list_namespaced_pod(namespace, label)

        # Ensure time is in UTC (converts naive local time or aware datetime to UTC)
        time = time.astimezone(timezone.utc)

        for pod in pods:
            creation_time = pod.metadata.creation_timestamp
            logging(f"Comparing pod creation: {creation_time} < {time}")
            assert creation_time < time, f"{pod.metadata.name} restarted after test started"
            for cs in pod.status.container_statuses or []:
                if cs.last_state and cs.last_state.terminated:
                    finished_at = cs.last_state.terminated.finished_at
                    if finished_at and finished_at >= time:
                        assert False, (
                            f"{pod.metadata.name} container {cs.name} "
                            f"terminated at {finished_at} after {time}"
                        )
                if cs.state and cs.state.running:
                    started_at = cs.state.running.started_at
                    if started_at and started_at >= time and cs.restart_count > 0:
                        assert False, (
                            f"{pod.metadata.name} container {cs.name} "
                            f"restarted at {started_at} after {time}"
                        )

    def wait_for_filesystem_size_in_workload(self, workload_name, expected_size_in_bytes):
        """
        Wait for the filesystem in the workload pod to reflect the expanded size.
        This accounts for filesystem overhead - the actual filesystem size will be
        smaller than the PVC size.
        
        Args:
            workload_name: Name of the workload
            expected_size_in_bytes: Expected filesystem size in bytes (as string)
        """
        from utility.utility import get_retry_count_and_interval
        from workload.workload import get_workload_pod_names
        import time
        
        retry_count, retry_interval = get_retry_count_and_interval()
        pod_names = get_workload_pod_names(workload_name)
        
        if not pod_names:
            assert False, f"No pods found for workload {workload_name}"
        
        pod_name = pod_names[0]
        
        # Convert expected size to an approximate minimum filesystem size
        # Accounting for ~10-15% filesystem overhead
        expected_size_bytes = int(expected_size_in_bytes)
        min_acceptable_size = int(expected_size_bytes * 0.85)  # Allow 15% overhead
        
        for i in range(retry_count):
            logging(f"Waiting for filesystem size in workload {workload_name} to be at least {min_acceptable_size} bytes ... ({i})")
            time.sleep(retry_interval)
            
            # df -P -B1 output format (one filesystem per line):
            # Filesystem 1B-blocks Used Available Use% Mounted
            # /dev/xxx total_size used_size available_size percentage /mount
            # NR==2 skips the header, $2 is the total size in bytes
            cmd = "df -P -B1 /data | awk 'NR==2 {print $2}'"
            try:
                result = run_commands_in_pod(pod_name, cmd)
                actual_size = int(result.strip())
                logging(f"Current filesystem size in workload {workload_name}: {actual_size} bytes, minimum expected: {min_acceptable_size} bytes")
                
                if actual_size >= min_acceptable_size:
                    logging(f"Filesystem size {actual_size} bytes meets requirement (>= {min_acceptable_size} bytes)")
                    return
            except Exception as e:
                logging(f"Error checking filesystem size in workload {workload_name}: {e}")
                continue
        
        assert False, f"Filesystem size in workload {workload_name} did not reach minimum size {min_acceptable_size} bytes"

    def check_workload_pods_not_restarted(self, workload_name, namespace="default"):
        """
        Check that all pods in the workload have not been restarted.
        This verifies that the pods have not crashed due to I/O errors.
        
        Args:
            workload_name: Name of the workload
            namespace: Kubernetes namespace (default: "default")
        """
        logging(f"Checking that workload {workload_name} pods have not been restarted in namespace {namespace}")
        check_workload_pods_not_restarted(workload_name, namespace)

    def check_workload_pods_not_recreated(self, workload_name, workload_kind, namespace="default"):
        """
        Check that the workload has not been recreated (no rolling update).
        This verifies that the deployment has only one revision.
        
        Args:
            workload_name: Name of the workload
            workload_kind: Kind of workload (e.g., "deployment", "statefulset")
            namespace: Kubernetes namespace (default: "default")
        """
        logging(f"Checking that {workload_kind} {workload_name} has not been recreated in namespace {namespace}")
        check_workload_pods_not_recreated(workload_name, workload_kind, namespace)

    def rollout_restart_workload(self, workload_name, workload_kind, namespace="default"):
        logging(f"Triggering rollout restart of {workload_kind} {workload_name} in namespace {namespace}")
        rollout_restart_workload(workload_name, workload_kind, namespace)

    def rollout_status_workload(self, workload_name, workload_kind, namespace="default", timeout="300s"):
        logging(f"Waiting for rollout of {workload_kind} {workload_name} in namespace {namespace} to complete")
        rollout_status_workload(workload_name, workload_kind, namespace, timeout)

    def start_fio_write_with_verify_in_workload(self, workload_name, namespace="default"):
        """
        Start fio with sequential write and crc32c verification in workload pod.
        This runs fio in the background for data integrity testing.
        """
        logging(f"Starting fio write with crc32c verification in workload {workload_name}")
        pod_name = get_workload_pod_names(workload_name, namespace)[0]

        fio_cmd = (
            "rm -f /tmp/fio_write.done; nohup sh -c 'fio --name=mytest "
            "--filename=/data/testfile.dat "
            "--size=1400M "
            "--rw=write "
            "--bs=4k "
            "--ioengine=libaio "
            "--iodepth=32 "
            "--direct=1 "
            "--verify=crc32c "
            "--time_based "
            "--runtime=999999 "
            "--verify_state_save=1 & wait; touch /tmp/fio_write.done' "
            "> /data/fio_write.log 2>&1 &"
        )

        resp = pod_exec(pod_name, namespace, fio_cmd)
        logging(f"Started fio in workload {workload_name}: {resp}")

    def stop_fio_in_workload(self, workload_name, namespace="default"):
        """
        Stop fio writer in workload pod and wait for it to exit.
        This waits for pending I/O and verify state saving before verification.
        """
        logging(f"Stopping fio in workload {workload_name}")
        pod_name = get_workload_pod_names(workload_name, namespace)[0]

        resp = pod_exec(pod_name, namespace, "pkill -SIGTERM fio || true")
        for _ in range(self.retry_count):
            status = pod_exec(pod_name, namespace, "test -f /tmp/fio_write.done && echo done")
            if status.strip() == "done":
                break
            time.sleep(self.retry_interval)
        else:
            raise AssertionError("Timed out waiting for fio writer to exit")
        logging(f"Stopped fio in workload {workload_name}: {resp}")

    def verify_fio_data_integrity_in_workload(self, workload_name, namespace="default"):
        """
        Verify fio data integrity by running fio read with crc32c verification.
        Should return err=0 if data is intact.
        """
        logging(f"Verifying fio data integrity in workload {workload_name}")
        pod_name = get_workload_pod_names(workload_name, namespace)[0]

        verify_cmd = (
            "fio --name=mytest "
            "--filename=/data/testfile.dat "
            "--rw=read "
            "--bs=4k "
            "--ioengine=libaio "
            "--iodepth=32 "
            "--direct=1 "
            "--verify=crc32c "
            "--verify_state_load=1"
        )

        resp = pod_exec(pod_name, namespace, verify_cmd)
        logging(f"FIO verification output: {resp}")

        if "err= 0" not in resp and "err=0" not in resp:
            raise AssertionError(f"FIO verification failed with errors: {resp}")

        logging(f"FIO data integrity verification passed")

    def _get_continuous_fio_pod_names(self, workload_name, namespace="default", all_pods=False):
        pod_names = get_workload_pod_names(workload_name, namespace)
        return pod_names if all_pods else [pod_names[0]]

    def _get_continuous_fio_runtime_seconds(self, runtime):
        runtime = str(runtime).strip()
        units = {"h": 60 * 60, "m": 60, "s": 1}
        if runtime[-1] in units:
            return int(runtime[:-1]) * units[runtime[-1]]
        return int(runtime)

    def _get_continuous_fio_command(self, pod_name, runtime, block_device=False):
        runtime_in_second = self._get_continuous_fio_runtime_seconds(runtime)

        if block_device:
            # Give each job its own region of the device so they never overlap.
            target_options = f"--filename={BLOCK_PVC_VOLUME_DEVICE_PATH} --offset_increment={CONTINUOUS_FIO_SIZE} "
            cleanup_cmd = ""
        else:
            # Pods of the same RWX volume share one filesystem, so the file name
            # includes the pod name to keep each pod writing its own files.
            file_prefix = f"{CONTINUOUS_FIO_FILE_PREFIX}_{pod_name.replace('-', '_')}"
            target_options = f"--directory=/data --filename_format={file_prefix}_\\$jobnum.dat "
            cleanup_cmd = f"rm -f /data/{file_prefix}_*.dat; "

        return (
            f"rm -f {CONTINUOUS_FIO_DONE_FILE} {CONTINUOUS_FIO_FAILED_FILE} {CONTINUOUS_FIO_LOG_FILE}; "
            f"{cleanup_cmd}"
            "nohup sh -c 'fio --name=continuous-fio "
            f"{target_options}"
            f"--size={CONTINUOUS_FIO_SIZE} "
            f"--numjobs={CONTINUOUS_FIO_JOBS} "
            "--rw=write --bs=4k --ioengine=libaio --iodepth=32 --direct=1 "
            "--thread=1 --verify=crc32c --verify_fatal=1 "
            f"--verify_backlog={CONTINUOUS_FIO_VERIFY_BACKLOG} "
            f"--time_based --runtime={runtime_in_second} "
            f"--status-interval={CONTINUOUS_FIO_POLL_INTERVAL} --eta=never --group_reporting; "
            "rc=$?; "
            f"if [ $rc -ne 0 ]; then echo $rc > {CONTINUOUS_FIO_FAILED_FILE}; exit $rc; fi; "
            f"touch {CONTINUOUS_FIO_DONE_FILE}' "
            f"> {CONTINUOUS_FIO_LOG_FILE} 2>&1 &"
        )

    def _get_continuous_fio_progress(self, pod_name, namespace="default"):
        # fio reports the verify reads and the writes on adjacent lines
        output = pod_exec(pod_name, namespace,
                          f"if [ -f {CONTINUOUS_FIO_FAILED_FILE} ]; then echo failed; "
                          f"elif [ -f {CONTINUOUS_FIO_DONE_FILE} ]; then echo done; "
                          "else echo running; fi; "
                          f"grep 'IOPS=' {CONTINUOUS_FIO_LOG_FILE} 2>/dev/null | tail -n 2 | tr -s ' ' | tr '\\n' ' '")
        state, _, fio_status = output.strip().partition("\n")
        return state.strip(), fio_status.strip()

    def _get_continuous_fio_log(self, pod_name, namespace="default"):
        return pod_exec(pod_name, namespace, f"tail -n 100 {CONTINUOUS_FIO_LOG_FILE} || true")

    def start_continuous_fio_write_with_verify_in_workload(self, workload_name, runtime, namespace="default", all_pods=False, block_device=False):
        """
        Start a background fio that keeps writing the same target with multiple
        jobs for the whole runtime, reading blocks back as it goes so a crc32c
        mismatch fails the run instead of waiting for the final check.
        """
        logging(f"Starting continuous fio in workload {workload_name} for {runtime}")
        pod_names = self._get_continuous_fio_pod_names(workload_name, namespace, all_pods)

        for pod_name in pod_names:
            fio_cmd = self._get_continuous_fio_command(pod_name, runtime, block_device)
            resp = pod_exec(pod_name, namespace, fio_cmd)
            logging(f"Started continuous fio in pod {pod_name}: {resp}")

    def wait_for_continuous_fio_completed_in_workload(self, workload_name, runtime, namespace="default", all_pods=False):
        """
        Wait until fio of every pod exits, reporting its latest throughput while
        waiting, and fail as soon as a pod reports a crc32c error.
        """
        timeout = self._get_continuous_fio_runtime_seconds(runtime) + CONTINUOUS_FIO_COMPLETION_TIMEOUT
        logging(f"Waiting for continuous fio in workload {workload_name} to complete in {timeout} seconds")
        pod_names = self._get_continuous_fio_pod_names(workload_name, namespace, all_pods)

        for pod_name in pod_names:
            start_time = time.time()
            while True:
                state, fio_status = self._get_continuous_fio_progress(pod_name, namespace)
                elapsed = int(time.time() - start_time)
                logging(f"Waiting for continuous fio in pod {pod_name} to complete, "
                        f"state = {state}, fio status = {fio_status} ... ({elapsed}/{timeout})")

                if state == "failed":
                    log = self._get_continuous_fio_log(pod_name, namespace)
                    assert False, f"Continuous fio failed in pod {pod_name}: {log}"
                if state == "done":
                    break
                if elapsed >= timeout:
                    log = self._get_continuous_fio_log(pod_name, namespace)
                    pod_exec(pod_name, namespace, "pkill -SIGTERM fio || true")
                    assert False, f"Timed out waiting for continuous fio in pod {pod_name}: {log}"

                time.sleep(CONTINUOUS_FIO_POLL_INTERVAL)

    def verify_continuous_fio_data_integrity_in_workload(self, workload_name, namespace="default", all_pods=False):
        """
        Verify fio of every pod finished without crc32c errors.
        """
        logging(f"Verifying continuous fio data integrity in workload {workload_name}")
        pod_names = self._get_continuous_fio_pod_names(workload_name, namespace, all_pods)

        for pod_name in pod_names:
            state, _ = self._get_continuous_fio_progress(pod_name, namespace)
            log = self._get_continuous_fio_log(pod_name, namespace)
            assert state == "done", f"Continuous fio in pod {pod_name} state = {state}: {log}"
            logging(f"Continuous fio in pod {pod_name} completed without crc32c errors")

    def wait_for_block_device_size_in_pod(self, pod_name, expected_size, namespace="default"):
        for i in range(self.retry_count):
            logging(f"Waiting for block device size in pod {pod_name} to be {expected_size} ... ({i})")
            time.sleep(self.retry_interval)
            cmd = f"blockdev --getsize64 {BLOCK_PVC_VOLUME_DEVICE_PATH}"
            try:
                result = pod_exec(pod_name, namespace, cmd)
                actual_size = result.strip()
                logging(f"Current block device size in pod {pod_name}: {actual_size}, expected: {expected_size}")
                if actual_size == expected_size:
                    return
            except Exception as e:
                logging(f"Error checking block device size in pod {pod_name}: {e}")
                continue

        assert False, f"Block device size in pod {pod_name} is not {expected_size}"
