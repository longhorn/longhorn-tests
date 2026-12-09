import time
import uuid

from kubernetes import client
from kubernetes.client.rest import ApiException

from snapshot.base import Base
from utility.utility import get_longhorn_namespace
from utility.utility import get_retry_count_and_interval
from utility.utility import logging

from utility.utility import filter_cr
from utility.utility import get_cr
from utility.utility import get_retry_count_and_interval
from utility.utility import logging
import utility.constant as constant


class CRD(Base):

    def __init__(self):
        self.obj_api = client.CustomObjectsApi()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    @staticmethod
    def create_snapshot_cr(volume_name, snapshot_name):
        logging(f"Creating snapshot CR {snapshot_name} for volume {volume_name}")
        namespace = get_longhorn_namespace()
        body = {
            "apiVersion": "longhorn.io/v1beta2",
            "kind": "Snapshot",
            "metadata": {"name": snapshot_name, "namespace": namespace},
            "spec": {"volume": volume_name, "createSnapshot": True},
        }
        client.CustomObjectsApi().create_namespaced_custom_object(
            "longhorn.io", "v1beta2", namespace, "snapshots", body)

    @staticmethod
    def wait_for_snapshot_cr_ready(snapshot_name):
        api = client.CustomObjectsApi()
        namespace = get_longhorn_namespace()
        _, interval = get_retry_count_and_interval()
        deadline = time.monotonic() + 180
        i = 0
        while time.monotonic() < deadline:
            logging(f"Waiting for snapshot CR {snapshot_name} ready ... ({i})")
            snapshot = api.get_namespaced_custom_object(
                "longhorn.io", "v1beta2", namespace, "snapshots", snapshot_name)
            if snapshot.get("status", {}).get("readyToUse") is True:
                return
            time.sleep(min(interval, max(0, deadline - time.monotonic())))
            i += 1
        assert False, f"Timed out waiting for snapshot CR {snapshot_name} to be ready"

    @staticmethod
    def delete_snapshot_cr_by_name(snapshot_name):
        logging(f"Deleting snapshot CR {snapshot_name}")
        client.CustomObjectsApi().delete_namespaced_custom_object(
            "longhorn.io", "v1beta2", get_longhorn_namespace(), "snapshots", snapshot_name)

    @staticmethod
    def wait_for_snapshot_cr_deleted(snapshot_name):
        api = client.CustomObjectsApi()
        namespace = get_longhorn_namespace()
        _, interval = get_retry_count_and_interval()
        deadline = time.monotonic() + 180
        i = 0
        while time.monotonic() < deadline:
            logging(f"Waiting for snapshot CR {snapshot_name} deleted ... ({i})")
            try:
                api.get_namespaced_custom_object(
                    "longhorn.io", "v1beta2", namespace, "snapshots", snapshot_name)
            except ApiException as e:
                if e.status == 404:
                    return
                raise
            time.sleep(min(interval, max(0, deadline - time.monotonic())))
            i += 1
        assert False, f"Timed out waiting for snapshot CR {snapshot_name} to be deleted" 

    def create(self, volume_name):
        """Create a snapshot CR of the volume and return its name."""
        snapshot_name = str(uuid.uuid4())
        self.obj_api.create_namespaced_custom_object(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="snapshots",
            body={
                "apiVersion": "longhorn.io/v1beta2",
                "kind": "Snapshot",
                "metadata": {
                    "name": snapshot_name,
                    "labels": {"longhornvolume": volume_name},
                },
                "spec": {
                    "volume": volume_name,
                    "createSnapshot": True,
                },
            }
        )
        return snapshot_name

    def create_periodically(self, volume_name, interval, duration):
        """Create a snapshot every `interval` seconds for `duration` seconds.

        Return the names of the snapshots that became ready to use.

        Each snapshot is recorded as soon as it becomes ready, so it is
        still returned if Longhorn deletes it later. After the last
        snapshot is created, wait up to 60 seconds for the remaining ones
        to become ready. A snapshot that cannot be created is logged and
        skipped.
        """
        pending = {}
        ready = []

        def collect_ready():
            for snap_name in list(pending):
                cr = self.get_snapshot_cr(snap_name)
                if cr is None:
                    logging(f"Volume {volume_name} snapshot {snap_name} CR is gone before it was seen ready")
                    del pending[snap_name]
                elif cr.get("status", {}).get("readyToUse"):
                    logging(f"Volume {volume_name} snapshot {snap_name} created at {pending[snap_name]:.1f}s is ready")
                    ready.append(snap_name)
                    del pending[snap_name]

        start = time.time()
        while (elapsed := time.time() - start) < duration:
            try:
                snap_name = self.create(volume_name)
                pending[snap_name] = elapsed
                logging(f"Created volume {volume_name} snapshot {snap_name} at {elapsed:.1f}s")
            except Exception as e:
                logging(f"Failed to create volume {volume_name} snapshot at {elapsed:.1f}s: {e}")
            collect_ready()
            time.sleep(max(0, interval - (time.time() - start - elapsed)))

        deadline = time.time() + 60
        collect_ready()
        while pending and time.time() < deadline:
            time.sleep(self.retry_interval)
            collect_ready()
        if pending:
            logging(f"Volume {volume_name} snapshots {list(pending)} did not become ready")
        return ready

    def get_snapshot_cr(self, snapshot_name):
        return get_cr(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="snapshots",
            name=snapshot_name,
            wait=False
        )

    def list(self, volume_name):
        """List the snapshot CRs of the volume. Unlike listing through the volume API,
        it also works when the volume is detached."""
        snapshot_list = filter_cr(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="snapshots",
            label_selector=f"longhornvolume={volume_name}"
        )
        return snapshot_list["items"]
