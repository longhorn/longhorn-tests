import time

from kubernetes import client
from kubernetes.client.rest import ApiException

from snapshot.base import Base
from utility.utility import get_longhorn_namespace
from utility.utility import get_retry_count_and_interval
from utility.utility import logging


class CRD(Base):

    def __init__(self):
        pass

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
