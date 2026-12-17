import time
import yaml

from kubernetes import client
from kubernetes.client.rest import ApiException

from node_exec import NodeExec

from utility.constant import LABEL_TEST
from utility.constant import LABEL_TEST_VALUE
import utility.constant as constant
from utility.utility import logging
from utility.utility import get_cr
from utility.utility import convert_size_to_bytes
from utility.utility import get_longhorn_client
from utility.utility import subprocess_exec_cmd
from utility.utility import is_valid_iso8601

from volume.base import Base
from volume.constant import GIBIBYTE, MEBIBYTE
from volume.rest import Rest

from event.event import get_events


class CRD(Base):

    def __init__(self):
        super().__init__()
        self.core_api = client.CoreV1Api()
        self.obj_api = client.CustomObjectsApi()

    def create(self, volume_name, size, numberOfReplicas, frontend, migratable, dataLocality, accessMode, dataEngine, backingImage, Standby, fromBackup, encrypted, nodeSelector, diskSelector, backupBlockSize, rebuildConcurrentSyncLimit, snapshotMaxCount, replicaAutoBalance, dataSource="", cloneMode="", retry=True, dataLayout=None, wait=True, sharedBlock=False):
        longhorn_version = get_longhorn_client().by_id_setting('current-longhorn-version').value
        version_doesnt_support_block_backup_size_setting = ['v1.7', 'v1.8', 'v1.9']
        size = str(convert_size_to_bytes(size))
        backupBlockSize = str(convert_size_to_bytes(backupBlockSize))
        accessMode = accessMode.lower()
        body = {
            "apiVersion": "longhorn.io/v1beta2",
            "kind": "Volume",
            "metadata": {
                "name": volume_name,
                "labels": {
                    LABEL_TEST: LABEL_TEST_VALUE
                }
            },
            "spec": {
                "encrypted": encrypted,
                "frontend": frontend,
                "replicaAutoBalance": "ignored",
                "numberOfReplicas": int(numberOfReplicas),
                "migratable": migratable,
                "dataLocality": dataLocality,
                "accessMode": accessMode,
                "dataEngine": dataEngine,
                "backingImage": backingImage,
                "Standby": Standby,
                "fromBackup": fromBackup,
                "rebuildConcurrentSyncLimit": int(rebuildConcurrentSyncLimit),
                "snapshotMaxCount": int(snapshotMaxCount),
                # disable revision counter by default from v1.7.0
                "revisionCounterDisabled": True,
                "nodeSelector": nodeSelector,
                "diskSelector": diskSelector,
                "replicaAutoBalance": replicaAutoBalance
            }
        }

        if not fromBackup:
            body["spec"]["size"] = size

        if dataSource:
            body["spec"]["dataSource"] = dataSource

        if cloneMode:
            body["spec"]["cloneMode"] = cloneMode

        if sharedBlock:
            body["spec"]["sharedBlock"] = True

        if dataLayout:
            layout = dict(dataLayout)
            for int_field in ("dataChunks", "parityChunks", "stripSizeKB"):
                if int_field in layout:
                    layout[int_field] = int(layout[int_field])
            body["spec"]["dataLayout"] = layout

        if not Standby and not any(ver in longhorn_version for ver in version_doesnt_support_block_backup_size_setting):
            body["spec"]["backupBlockSize"] = backupBlockSize

        if not retry:
            self.obj_api.create_namespaced_custom_object(
                group="longhorn.io",
                version="v1beta2",
                namespace=constant.LONGHORN_NAMESPACE,
                plural="volumes",
                body=body
            )
        else:
            for i in range(self.retry_count):
                try:
                    self.obj_api.create_namespaced_custom_object(
                        group="longhorn.io",
                        version="v1beta2",
                        namespace=constant.LONGHORN_NAMESPACE,
                        plural="volumes",
                        body=body
                    )
                    break
                except Exception as e:
                    logging(f"Failed to create volume {volume_name} with parameters {body}: {e}")
                    time.sleep(self.retry_interval)

        # wait=False leaves the waiting to the caller. Longhorn attaches a full-copy
        # clone right away to copy its data, so it may never be seen detached.
        if wait:
            if fromBackup or Standby:
                self.wait_for_volume_state(volume_name, "attached")
                self.wait_for_restore_required_status(volume_name, True)
            else:
                self.wait_for_volume_state(volume_name, "detached")
                self.wait_for_restore_required_status(volume_name, False)

        volume = self.get(volume_name)
        assert volume['metadata']['name'] == volume_name, f"expect volume name is {volume_name}, but it's {volume['metadata']['name']}"
        if not Standby and not fromBackup:
            assert volume['spec']['size'] == size, f"expect volume size is {size}, but it's {volume['spec']['size']}"
            if not any(ver in longhorn_version for ver in version_doesnt_support_block_backup_size_setting):
                assert volume['spec']['backupBlockSize'] == backupBlockSize, f"expect volume backupBlockSize is {backupBlockSize}, but it's {volume['spec']['backupBlockSize']}"
        assert volume['spec']['numberOfReplicas'] == int(numberOfReplicas), f"expect volume numberOfReplicas is {numberOfReplicas}, but it's {volume['spec']['numberOfReplicas']}"
        assert volume['spec']['frontend'] == frontend, f"expect volume frontend is {frontend}, but it's {volume['spec']['frontend']}"
        assert volume['spec']['migratable'] == migratable, f"expect volume migratable is {migratable}, but it's {volume['spec']['migratable']}"
        assert volume['spec']['dataLocality'] == dataLocality, f"expect volume dataLocality is {dataLocality}, but it's {volume['spec']['dataLocality']}"
        assert volume['spec']['accessMode'] == accessMode, f"expect volume accessMode is {accessMode}, but it's {volume['spec']['accessMode']}"
        assert volume['spec']['backingImage'] == backingImage, f"expect volume backingImage is {backingImage}, but it's {volume['spec']['backingImage']}"
        assert volume['spec']['Standby'] == Standby, f"expect volume Standby is {Standby}, but it's {volume['spec']['Standby']}"
        assert volume['spec']['fromBackup'] == fromBackup, f"expect volume fromBackup is {fromBackup}, but it's {volume['spec']['fromBackup']}"
        assert volume['spec']['encrypted'] == encrypted, f"expect volume encrypted is {encrypted}, but it's {volume['spec']['encrypted']}"
        assert volume['spec']['nodeSelector'] == nodeSelector, f"expect volume nodeSelector is {nodeSelector}, but it's {volume['spec']['nodeSelector']}"
        assert volume['spec']['diskSelector'] == diskSelector, f"expect volume diskSelector is {diskSelector}, but it's {volume['spec']['diskSelector']}"
        if sharedBlock:
            assert volume['spec'].get('sharedBlock') is True, f"expect volume sharedBlock is True, but it's {volume['spec'].get('sharedBlock')}"

    def delete(self, volume_name, wait):
        try:
            self.obj_api.patch_namespaced_custom_object(
                group="longhorn.io",
                version="v1beta2",
                namespace=constant.LONGHORN_NAMESPACE,
                plural="volumes",
                name=volume_name,
                body={
                    "metadata": {
                        "finalizers": []
                    }
                }
            )
            self.obj_api.delete_namespaced_custom_object(
                group="longhorn.io",
                version="v1beta2",
                namespace=constant.LONGHORN_NAMESPACE,
                plural="volumes",
                name=volume_name
            )
            if wait:
                self.wait_for_volume_deleted(volume_name)
        except Exception as e:
            logging(f"Deleting volume error: {e}")

    def attach(self, volume_name, node_name, disable_frontend, wait, retry):

        migratable = self.get(volume_name)['spec']['migratable']
        type = "longhorn-api" if not migratable else "csi-attacher"

        patched = False
        retry_count = self.retry_count if retry else 1
        for i in range(retry_count):
            logging(f"Attaching volume {volume_name} to node {node_name} ... ({i})")
            try:
                body = get_cr(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumeattachments",
                    name=volume_name
                )
                body['spec']['attachmentTickets'][node_name] = {
                    "id": node_name,
                    "nodeID": node_name,
                    "parameters": {
                        "disableFrontend": "true" if disable_frontend else "false",
                        "lastAttachedBy": ""
                    },
                    "type": type
                }

                self.obj_api.patch_namespaced_custom_object(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumeattachments",
                    name=volume_name,
                    body=body
                )
                patched = True
                break
            except Exception as e:
                logging(f"Failed to attach volume {volume_name} to node {node_name}: {e}")
            time.sleep(self.retry_interval)
        assert patched, f"Failed to attach volume {volume_name} to node {node_name}"

        if wait:
            self.wait_for_volume_state(volume_name, "attached")
            self.wait_for_volume_status(volume_name, "frontendDisabled", disable_frontend)

    def is_attached_to(self, volume_name, node_name):
        return Rest().is_attached_to(volume_name, node_name)

    def detach(self, volume_name, node_name):
        for i in range(self.retry_count):
            logging(f"Detaching volume {volume_name} from node {node_name} ... ({i})")
            deleted = False
            try:
                body = get_cr(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumeattachments",
                    name=volume_name
                )
                try:
                    del body['spec']['attachmentTickets'][node_name]
                    deleted = True
                except Exception as e:
                    logging(f"Failed to delete attachment ticket {node_name}: {e}")
                    logging(f"Trying to delete attachment ticket with nodeID {node_name} ...")
                    for ticket in body['spec']['attachmentTickets']:
                        if body['spec']['attachmentTickets'][ticket]['nodeID'] == node_name:
                            del body['spec']['attachmentTickets'][ticket]
                            deleted = True
                            break

                if not deleted:
                    raise RuntimeError(f"Failed to find attachment ticket for {node_name} from volume {volume_name}")

                self.obj_api.replace_namespaced_custom_object(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumeattachments",
                    name=volume_name,
                    body=body
                )
                return
            except Exception as e:
                logging(f"Failed to detach volume {volume_name} from node {node_name}: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to detach volume {volume_name} from node {node_name}"

    def get(self, volume_name):
        return self.obj_api.get_namespaced_custom_object(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="volumes",
            name=volume_name
        )

    def list(self, label_selector=None, dataEngine=None):
        items = self.obj_api.list_namespaced_custom_object(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="volumes",
            label_selector=label_selector
        )["items"]

        if not dataEngine:
            return items
        else:
            return [item for item in items if item['spec']['dataEngine'] == dataEngine]

    def set_annotation(self, volume_name, annotation_key, annotation_value):
        # retry conflict error
        for i in range(self.retry_count):
            try:
                volume = self.get(volume_name)
                annotations = volume['metadata'].get('annotations', {})
                annotations[annotation_key] = annotation_value
                volume['metadata']['annotations'] = annotations
                self.obj_api.replace_namespaced_custom_object(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumes",
                    name=volume_name,
                    body=volume
                )
                break
            except Exception as e:
                if e.status == 409:
                    logging(f"Conflict error: {e.body}, retry ({i}) ...")
                else:
                    raise e
            time.sleep(self.retry_interval)

    def get_annotation_value(self, volume_name, annotation_key):
        volume = self.get(volume_name)
        return volume['metadata']['annotations'].get(annotation_key)

    def wait_for_volume_deleted(self, volume_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} deleted ... ({i})")
            try:
                self.obj_api.get_namespaced_custom_object(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumes",
                    name=volume_name
                )
            except Exception as e:
                if isinstance(e, ApiException) and e.reason == 'Not Found':
                    logging(f"Deleted volume {volume_name}")
                    return
                else:
                    logging(f"Waiting for volume deleting error: {e}")
            time.sleep(self.retry_interval)
        assert False, f"expect volume {volume_name} deleted but it still exists"

    def wait_for_volume_status(self, volume_name, status, value):
        volume = None
        for i in range(self.retry_count):
            logging(f"Waiting for {volume_name} {status}={value} ({i}) ...")
            try:
                volume = self.get(volume_name)
                if value == "empty" and not volume["status"][status]:
                    return
                elif value == "updated" and is_valid_iso8601(volume["status"][status]):
                    logging(f"Got {volume_name} {status} updated: {volume['status'][status]}")
                    return
                elif volume["status"][status] == value:
                    return
            except Exception as e:
                logging(f"Getting volume {volume_name} {status} status error: {e}")
            time.sleep(self.retry_interval)
        assert volume["status"][status] == value, \
            f"Expected volume {volume_name} {status}={value},\n" \
            f"but got {volume['status'][status]}\n"

    def wait_for_restore_required_status(self, volume_name, restore_required_state):
        volume = None
        for i in range(self.retry_count):
            logging(f"Waiting for {volume_name} restoreRequired={restore_required_state} ({i}) ...")
            try:
                volume = self.get(volume_name)
                if volume["status"]["restoreRequired"] == restore_required_state:
                    break
            except Exception as e:
                logging(f"Getting volume {volume_name} restoreRequired status error: {e}")
            time.sleep(self.retry_interval)
        assert volume["status"]["restoreRequired"] == restore_required_state, \
            f"Expected volume {volume_name} restoreRequired={restore_required_state},\n" \
            f"but got {volume['status']['restoreRequired']}\n"

    def wait_for_volume_to_be_created(self, volume_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} to be created ... ({i})")
            try:
                self.get(volume_name)
                return
            except Exception as e:
                logging(f"Failed to wait for volume {volume_name} to be created: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} to be created"

    def wait_for_volume_state(self, volume_name, desired_state):
        volume = None
        for i in range(self.retry_count):
            logging(f"Waiting for {volume_name} {desired_state} ... ({i})")
            try:
                volume = self.get(volume_name)
                if volume["status"]["state"] == desired_state:
                    break
            except Exception as e:
                logging(f"Getting volume {volume_name} status error: {e}")
            time.sleep(self.retry_interval)
        assert volume is not None, f"Failed to wait for {volume_name} {desired_state}: volume not found"
        assert volume["status"]["state"] == desired_state, f"Failed to wait for {volume_name} {desired_state}, currently it's {volume['status']['state']}"

    def wait_for_volume_attaching(self, volume_name):
        self.wait_for_volume_state(volume_name, "attaching")
        volume = self.get(volume_name)
        assert volume["spec"]["nodeID"] != ""
        assert volume["status"]["currentNodeID"] == ""

    def wait_for_volume_clone_status(self, volume_name, desired_state):
        volume = None
        for i in range(self.retry_count):
            logging(f"Waiting for {volume_name} cloneStatus to be {desired_state} ... ({i})")
            try:
                volume = self.get(volume_name)
                if volume["status"]["cloneStatus"]["state"] == desired_state:
                    break
            except Exception as e:
                logging(f"Getting volume {volume} cloneStatus error: {e}")
            time.sleep(self.retry_interval)
        assert volume["status"]["cloneStatus"]["state"] == desired_state

    def wait_for_volume_condition(self, volume_name, condition_name, condition_status, reason):
        volume = None
        for i in range(self.retry_count):
            logging(f"Waiting for {volume_name} {condition_name}={condition_status} reason={reason} ... ({i})")
            try:
                volume = self.get(volume_name)
                for condition in volume["status"]["conditions"]:
                    if condition["type"].lower() == condition_name.lower() and condition["status"].lower() == condition_status.lower() and reason in condition["reason"]:
                        return
            except Exception as e:
                logging(f"Getting volume {volume} conditions error: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for {volume_name} {condition_name}={condition_status} reason={reason}: {volume}"

    def is_replica_running(self, volume_name, node_name, is_running):
        return Rest().is_replica_running(volume_name, node_name, is_running)

    def get_replica_name_on_node(self, volume_name, node_name):
        return Rest().get_replica_name_on_node(volume_name, node_name)

    def get_running_replica_name_on_node(self, volume_name, node_name):
        return Rest().get_running_replica_name_on_node(volume_name, node_name)

    def wait_for_replica_count(self, volume_name, node_name, replica_count, running):
        return Rest().wait_for_replica_count(volume_name, node_name, replica_count, running)

    def wait_for_replica_to_be_deleted(self, volume_name, node_name):
        return Rest().wait_for_replica_to_be_deleted(volume_name, node_name)

    def wait_for_volume_keep_in_state(self, volume_name, desired_state):
        self.wait_for_volume_state(volume_name, desired_state)

        keep_state_desire_time = 20
        for i in range(keep_state_desire_time):
            volume = self.get(volume_name)
            logging(f"Checking volume {volume_name} kept in status {desired_state}")
            assert volume["status"]["state"] == desired_state, volume
            time.sleep(self.retry_interval)

    def wait_for_volume_robustness(self, volume_name, desired_state):
        volume = None
        for i in range(self.retry_count):
            logging(f"Waiting for {volume_name} {desired_state} ({i}) ...")
            try:
                volume = self.get(volume_name)
                if volume["status"]["robustness"] == desired_state:
                    break
            except Exception as e:
                logging(f"Getting volume {volume} robustness error: {e}")
            time.sleep(self.retry_interval)
        assert volume["status"]["robustness"] == desired_state, \
            f"Failed to wait for {volume_name} robustness={desired_state}, currently it's {volume['status']['robustness']}"

    def wait_for_volume_robustness_not(self, volume_name, not_desired_state):
        volume = None
        for i in range(self.retry_count):
            logging(f"Waiting for {volume_name} robustness not {not_desired_state} ({i}) ...")
            try:
                volume = self.get(volume_name)
                if volume["status"]["robustness"] != not_desired_state:
                    break
            except Exception as e:
                logging(f"Getting volume {volume} robustness error: {e}")
            time.sleep(self.retry_interval)
        assert volume["status"]["robustness"] != not_desired_state

    def wait_for_volume_migration_to_be_ready(self, volume_name):
        ready = False
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} migration to be ready ({i}) ...")
            try:
                engines = self.engine.get_engines(volume_name)
                volume = self.get(volume_name)
                ready = len(engines) == 2
                for engine in engines:
                    ready = ready and engine['status']['endpoint']
                ready = volume['spec']['migrationNodeID'] and volume['spec']['migrationNodeID'] == volume['status']['currentMigrationNodeID']
                ready = volume['spec']['nodeID'] and volume['spec']['nodeID'] == volume['status']['currentNodeID']
                if ready:
                    break
            except Exception as e:
                logging(f"Getting volume {volume_name} engines error: {e}")
            time.sleep(self.retry_interval)
        assert ready, f"Waiting for volume {volume_name} migration to be ready failed: engines = {engines}, volume = {volume}"

    def wait_for_volume_migration_complete(self, volume_name, node_name):
        complete = False
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} migration to node {node_name} complete ({i}) ...")
            try:
                engines = self.engine.get_engines(volume_name)
                volume = self.get(volume_name)
                data_engine = volume['spec'].get('dataEngine', 'v1')

                if data_engine == 'v2':
                    enginefrontends = self.enginefrontend.get_enginefrontends(volume_name)
                    engine_check = len(engines) == 1 and enginefrontends[0]['status']['endpoint'] and engines[0]['status']['ownerID'] == node_name
                else:
                    engine_check = len(engines) == 1 and engines[0]['status']['endpoint'] and engines[0]['status']['ownerID'] == node_name

                migration_node_check = volume['spec']['migrationNodeID'] == "" and volume['status']['currentMigrationNodeID'] == ""
                node_check = volume['spec']['nodeID'] == node_name and volume['spec']['nodeID'] == volume['status']['currentNodeID']
                complete = engine_check and migration_node_check and node_check
                if complete:
                    break
            except Exception as e:
                logging(f"Getting volume {volume_name} engines error: {e}")
            time.sleep(self.retry_interval)
        assert complete, f"Waiting for volume {volume_name} migration complete failed: engines = {engines}, volume = {volume}"

    def wait_for_volume_migration_to_rollback(self, volume_name, node_name):
        rollback = False
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} migration to rollback to node {node_name} ({i}) ...")
            try:
                engines = self.engine.get_engines(volume_name)
                volume = self.get(volume_name)
                data_engine = volume['spec'].get('dataEngine', 'v1')

                if data_engine == 'v2':
                    enginefrontends = self.enginefrontend.get_enginefrontends(volume_name)
                    engine_check = len(engines) == 1 and enginefrontends[0]['status']['endpoint'] and engines[0]['status']['ownerID'] == node_name
                else:
                    engine_check = len(engines) == 1 and engines[0]['status']['endpoint'] and engines[0]['status']['ownerID'] == node_name
                migration_node_check = volume['spec']['migrationNodeID'] == "" and volume['status']['currentMigrationNodeID'] == ""
                node_check = volume['spec']['nodeID'] == node_name and volume['spec']['nodeID'] == volume['status']['currentNodeID']
                rollback = engine_check and migration_node_check and node_check
                if rollback:
                    break
            except Exception as e:
                logging(f"Getting volume {volume_name} engines error: {e}")
            time.sleep(self.retry_interval)
        assert rollback, f"Waiting for volume {volume_name} migration rollback failed: engines = {engines}, volume = {volume}"

    def _get_migration_engine(self, volume_name):
        migration_node = self.get(volume_name)['spec']['migrationNodeID']
        assert migration_node, f"Volume {volume_name} is not migrating"
        for engine in self.engine.get_engines(volume_name):
            if engine['spec']['nodeID'] == migration_node:
                return engine
        return None

    def get_migration_engine_address(self, volume_name):
        engine = self._get_migration_engine(volume_name)
        assert engine, f"Volume {volume_name} has no migration engine"
        assert engine['status']['currentState'] == 'running', \
            f"Volume {volume_name} migration engine {engine['metadata']['name']} is not running: {engine['status']}"
        address = f"{engine['status']['storageIP']}:{engine['status']['port']}"
        logging(f"Volume {volume_name} migration engine {engine['metadata']['name']} address is {address}", also_report=True)
        return address

    def wait_for_volume_migration_engine_restarted(self, volume_name, replica_count, previous_address):
        engine = None
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} migration engine to be restarted with {replica_count} replicas ... ({i})")
            try:
                engine = self._get_migration_engine(volume_name)
                # The migration engine only gets a changed replica address map
                # after it has been stopped, so a running engine with the
                # expected replica count has been restarted.
                if engine and engine['status']['currentState'] == 'running' and \
                        len(engine['spec']['replicaAddressMap']) == replica_count:
                    address = f"{engine['status']['storageIP']}:{engine['status']['port']}"
                    if address == previous_address:
                        logging(f"Volume {volume_name} migration engine restarted on the same address {address}: the engine frontend does not have to connect to a new address in this run", also_report=True)
                    else:
                        logging(f"Volume {volume_name} migration engine address changed from {previous_address} to {address}", also_report=True)
                    return
            except Exception as e:
                logging(f"Getting volume {volume_name} migration engine error: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} migration engine to be restarted with {replica_count} replicas: engine = {engine}"

    def wait_for_volume_migration_engine_frontend_connected(self, volume_name):
        engine, enginefrontend = None, None
        for i in range(self.retry_count):
            try:
                engine = self._get_migration_engine(volume_name)
                engine_address = f"{engine['status']['storageIP']}:{engine['status']['port']}"

                enginefrontend = next((ef for ef in self.enginefrontend.get_enginefrontends(volume_name)
                                       if ef['spec']['nodeID'] == engine['spec']['nodeID']), None)
                status = enginefrontend['status'] if enginefrontend else {}
                target_address = f"{status.get('targetIP')}:{status.get('targetPort')}"

                logging(f"Waiting for volume {volume_name} migration engine frontend to be connected to {engine_address}: state = {status.get('currentState')}, target = {target_address} ... ({i})")
                if engine['status']['currentState'] == 'running' and status.get('currentState') == 'running' and \
                        status.get('endpoint') and target_address == engine_address:
                    return
            except Exception as e:
                logging(f"Getting volume {volume_name} migration engine frontend error: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} migration engine frontend to be connected to the migration engine: engine = {engine}, enginefrontend = {enginefrontend}"

    def wait_for_volume_restoration_to_complete(self, volume_name, backup_name):
        complete = False
        engines = None
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} restoration from backup {backup_name} to complete ({i}) ...")
            try:
                engines = self.engine.get_engines(volume_name)
                # lastRestoredBackup is not reliable to check the restoration completion
                # it may not be updated even the restoration is completed, so remove the check
                complete = len(engines) == 1 # and engines[0]['status']['lastRestoredBackup'] == backup_name
                if complete:
                    break
            except Exception as e:
                logging(f"Getting volume {volume_name} engines error: {e}")
            time.sleep(self.retry_interval)
        assert complete, f"Failed to wait for volume {volume_name} restoration from backup {backup_name} to complete: {engines}"

        volume = self.get(volume_name)
        if not volume['status']['isStandby']:
            self.wait_for_restore_required_status(volume_name, False)

    def wait_for_volume_restoration_start(self, volume_name, backup_name,
                                          progress=0):
        started = False
        for i in range(self.retry_count):
            try:
                engines = self.engine.get_engines(volume_name)
                for engine in engines:
                    for status in engine['status']['restoreStatus'].values():
                        if status['state'] == "in_progress" and status['progress'] > progress:
                            started = True
                            break
                    #  Sometime the restore time is pretty short
                    #  and the test may not be able to catch the intermediate status.
                    if engine['status']['lastRestoredBackup'] == backup_name:
                        started = True
                    if started:
                        break
                if started:
                    break
            except Exception as e:
                logging(f"Getting volume {volume_name} engines error: {e}")
            time.sleep(self.retry_interval)
        assert started

    def expand(self, volume_name, size):
        return Rest().expand(volume_name, size)

    def wait_for_volume_expand_to_size(self, volume_name, expected_size):
        """
        Wait until engine.spec.volumeSize and engine.status.currentSize
        both equal the expected size.
        """
        engine = None
        engine_spec_size = 0
        engine_current_size = 0
        engine_expected_size = convert_size_to_bytes(expected_size)
        for i in range(self.retry_count):
            engine = self.engine.get_engine(volume_name)
            engine_spec_size = int(engine['spec']['volumeSize'])
            # there is no current size for a stopped engine
            if engine['status']['currentState'] == 'stopped':
                engine_current_size = engine_spec_size
            else:
                engine_current_size = int(engine['status']['currentSize'])

            if engine_spec_size == engine_expected_size and \
                    engine_current_size == engine_expected_size:
                break

            logging(f"Waiting for volume {volume_name} engine size to be {engine_expected_size}: "
                    f"spec.volumeSize={engine_spec_size}, status.currentSize={engine_current_size} ({i}) ...")

            time.sleep(self.retry_interval)

        assert engine is not None
        assert engine_spec_size == engine_expected_size, \
            f"Expected volume {volume_name} engine spec.volumeSize {engine_expected_size}, but it's {engine_spec_size}"
        assert engine_current_size == engine_expected_size, \
            f"Expected volume {volume_name} engine status.currentSize {engine_expected_size}, but it's {engine_current_size}"

    def get_endpoint(self, volume_name):
        return Rest().get_endpoint(volume_name)

    def write_random_data(self, volume_name, size, data_id):

        self.wait_for_volume_state(volume_name, "attached")

        for i in range(self.retry_count):
            node_name = self.get(volume_name)["spec"]["nodeID"]
            if node_name:
                break
            time.sleep(self.retry_interval)

        endpoint = self.get_endpoint(volume_name)

        cmd = [
            "sh", "-c",
            f"dd if=/dev/urandom of={endpoint} bs=1M count={size} status=none; "
            f"sync {endpoint} 2>/dev/null; "
            f"md5sum {endpoint} | awk '{{print $1}}' | tr -d ' \n'"
        ]
        checksum = NodeExec(node_name).issue_cmd(cmd)

        if data_id:
            logging(f"Storing volume {volume_name} data {data_id} checksum = {checksum}")
            self.set_data_checksum(volume_name, data_id, checksum)
        logging(f"Storing volume {volume_name} data last recorded checksum = {checksum}")
        self.set_last_data_checksum(volume_name, checksum)
        return checksum

    def write_data_at_offset(self, volume_name, size_mb, offset_mb, node_name=None):
        """Write random data at offset_mb, store checksum and position for later verification.

        If node_name is given, the data is written on that node with direct I/O
        instead of the node in spec.nodeID, so that the data is not served from
        or left in the page cache of a node sharing the volume with other nodes.
        """
        self.wait_for_volume_state(volume_name, "attached")

        direct = bool(node_name)
        if not direct:
            for i in range(self.retry_count):
                node_name = self.get(volume_name)["spec"]["nodeID"]
                if node_name:
                    break
                time.sleep(self.retry_interval)

        endpoint = self.get_endpoint(volume_name)

        # Wait for the block device to reflect the expanded size before writing.
        # After the SPDK engine resizes, the OS block device may lag briefly.
        required_bytes = (offset_mb + size_mb) * 1024 * 1024
        for i in range(self.retry_count):
            size_cmd = ["sh", "-c", f"blockdev --getsize64 {endpoint} 2>/dev/null || echo 0"]
            dev_size_str = NodeExec(node_name).issue_cmd(size_cmd).strip()
            try:
                dev_size = int(dev_size_str)
            except ValueError:
                dev_size = 0
            if dev_size >= required_bytes:
                break
            logging(f"Waiting for {endpoint} block device size {dev_size} >= {required_bytes} ({i}) ...")
            time.sleep(self.retry_interval)

        oflag = "oflag=direct" if direct else ""
        iflag = "iflag=direct" if direct else ""
        cmd = [
            "sh", "-c",
            f"dd if=/dev/urandom of={endpoint} bs=1M seek={offset_mb} count={size_mb} {oflag} status=none; "
            f"sync {endpoint} 2>/dev/null; "
            f"dd if={endpoint} bs=1M skip={offset_mb} count={size_mb} {iflag} 2>/dev/null | md5sum | awk '{{print $1}}' | tr -d ' \n'"
        ]
        checksum = NodeExec(node_name).issue_cmd(cmd)
        logging(f"Wrote volume {volume_name} data at offset {offset_mb}MB, checksum = {checksum}")
        return checksum

    def get_checksum_at_offset(self, volume_name, offset_mb, size_mb, node_name=None):
        """Return the checksum of the region at the given offset.

        If node_name is given, the data is read on that node with direct I/O
        instead of the node in spec.nodeID.

        The caller must make sure the volume is attached before calling this.
        """
        direct = bool(node_name)
        if not node_name:
            node_name = self.get(volume_name)["spec"]["nodeID"]
        assert node_name, \
            f"Volume {volume_name} has no spec.nodeID; it must be attached before reading"
        endpoint = self.get_endpoint(volume_name)
        iflag = "iflag=direct" if direct else ""
        cmd = f"dd if={endpoint} bs=1M skip={offset_mb} count={size_mb} {iflag} 2>/dev/null | md5sum | awk '{{print $1}}' | tr -d ' \n'"
        checksum = NodeExec(node_name).issue_cmd(["sh", "-c", cmd])
        logging(f"Volume {volume_name} checksum at offset {offset_mb}MB (size {size_mb}MB) = {checksum}")
        return checksum

    def prefill_with_fio(self, volume_name, size):
        """Prefill volume with sequential data using fio"""
        self.wait_for_volume_state(volume_name, "attached")

        for i in range(self.retry_count):
            node_name = self.get(volume_name)["spec"]["nodeID"]
            if node_name:
                break
            time.sleep(self.retry_interval)

        endpoint = self.get_endpoint(volume_name)

        # Use fio to sequentially fill the volume
        # This creates a baseline of data that will be overwritten later
        cmd = [
            "sh", "-c",
            f"fio --name=prefill "
            f"--filename={endpoint} "
            f"--size={size} "
            f"--bs=1M "
            f"--rw=write "
            f"--ioengine=libaio "
            f"--direct=1 "
            f"--numjobs=1 "
            f"--group_reporting"
        ]
        logging(f"Prefilling volume {volume_name} with {size} of sequential data using fio")
        NodeExec(node_name).issue_cmd(cmd)

        # Sync to ensure data is persisted
        sync_cmd = ["sh", "-c", f"sync {endpoint} 2>/dev/null"]
        NodeExec(node_name).issue_cmd(sync_cmd)

        cmd = [
            "sh", "-c",
            f"md5sum {endpoint} | awk '{{print $1}}' | tr -d ' \n'"
        ]
        checksum = NodeExec(node_name).issue_cmd(cmd)

        logging(f"Storing volume {volume_name} data last recorded checksum = {checksum}")
        self.set_last_data_checksum(volume_name, checksum)
        return checksum

    def write_scattered_data_with_fio(self, volume_name, size, bs, ratio):
        """Write scattered tiny chunks using fio with random writes

        This function writes random small blocks across the volume to create
        a large number of scattered snapshots deltas, which is ideal for testing
        concurrent replica rebuild performance.

        Args:
            volume_name: Name of the volume
            size: Total size of the volume region to write to (e.g., '5G')
            bs: Block size for each write operation (e.g., '4k')
            ratio: write ratio of the volume in scattered blocks
        """
        self.wait_for_volume_state(volume_name, "attached")

        for i in range(self.retry_count):
            node_name = self.get(volume_name)["spec"]["nodeID"]
            if node_name:
                break
            time.sleep(self.retry_interval)

        endpoint = self.get_endpoint(volume_name)

        # Calculate the amount of data to write (about 20% of size)
        # This ensures we create enough scattered blocks without taking too long
        size_str = size.upper()
        if size_str.endswith('G'):
            total_mb = int(size_str[:-1]) * 1024
        elif size_str.endswith('M'):
            total_mb = int(size_str[:-1])
        else:
            total_mb = 2048
        
        # Default write 20% of the volume in scattered blocks
        ratio = float(ratio)
        if ratio <= 0 or ratio > 1:
            raise ValueError(f"ratio must be within (0, 1], got {ratio}")

        io_size_mb = int(total_mb * ratio)
        io_size = f"{io_size_mb}M"
        
        # Use fio to write random scattered blocks
        # Key parameters:
        # --size: defines the region where random writes can occur
        # --io_size: total amount of data to write (stops after writing this much)
        # --bs: block size (4k creates many small scattered writes)
        # --rw=randwrite: random write pattern
        # --randrepeat=0: different random sequence each time
        # --norandommap: allow overwriting same blocks (more realistic)
        cmd = [
            "sh", "-c",
            f"fio --name=scattered_write "
            f"--filename={endpoint} "
            f"--size={size} "
            f"--io_size={io_size} "
            f"--bs={bs} "
            f"--rw=randwrite "
            f"--ioengine=libaio "
            f"--direct=1 "
            f"--iodepth=16 "
            f"--numjobs=1 "
            f"--randrepeat=0 "
            f"--norandommap "
            f"--group_reporting"
        ]
        logging(f"Writing scattered data to volume {volume_name} using fio: {io_size} of random {bs} blocks across {size} region")
        NodeExec(node_name).issue_cmd(cmd)
        
        # Sync to ensure data is persisted
        sync_cmd = ["sh", "-c", f"sync {endpoint} 2>/dev/null"]
        NodeExec(node_name).issue_cmd(sync_cmd)

    def keep_writing_data(self, volume_name, size):

        self.wait_for_volume_state(volume_name, "attached")

        for i in range(self.retry_count):
            node_name = self.get(volume_name)["spec"]["nodeID"]
            if node_name:
                break
            time.sleep(self.retry_interval)

        endpoint = self.get_endpoint(volume_name)
        logging(f"Keeping writing data to volume {volume_name}")
        res = NodeExec(node_name).issue_cmd(
            f"while true; do dd if=/dev/urandom of={endpoint} bs=1M count={size} status=none; done > /dev/null 2> /dev/null &")
        logging(f"Created process to keep writing data to volume {volume_name}")

    def delete_replica(self, volume_name, node_name):
        replica_list = self.obj_api.list_namespaced_custom_object(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="replicas",
            label_selector=f"longhornvolume={volume_name}\
                             ,longhornnode={node_name}"
        )
        logging(f"Deleting replica {replica_list['items'][0]['metadata']['name']}")
        self.obj_api.delete_namespaced_custom_object(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="replicas",
            name=replica_list['items'][0]['metadata']['name']
        )

    def delete_replica_by_name(self, replica_name, namespace):
        namespace = constant.LONGHORN_NAMESPACE
        logging(f"Deleting replica CR by name: {replica_name} in namespace: {namespace}")
        cmd = f"kubectl -n {namespace} delete replica {replica_name}"
        subprocess_exec_cmd(cmd)
        logging(f"Replica CR {replica_name} deleted successfully")

    def wait_for_replica_rebuilding_start(self, volume_name, node_name):
        return Rest().wait_for_replica_rebuilding_start(volume_name, node_name)

    def is_replica_rebuilding_in_progress(self, volume_name, node_name):
        return Rest().is_replica_rebuilding_in_progress(volume_name, node_name)

    def crash_replica_processes(self, volume_name):
        return Rest().crash_replica_processes(volume_name)

    def crash_node_replica_process(self, volume_name, node_name):
        return Rest().crash_node_replica_process(volume_name, node_name)

    def wait_for_replica_rebuilding_complete(self, volume_name, node_name=None):
        return Rest().wait_for_replica_rebuilding_complete(volume_name, node_name)

    def get_replica_rebuilding_progress(self, volume_name, node_name):
        return Rest().get_replica_rebuilding_progress(volume_name, node_name)

    def check_data_checksum(self, volume_name, data_id):
        expected_checksum = self.get_data_checksum(volume_name, data_id)
        actual_checksum = self.get_checksum(volume_name)
        logging(f"Checked volume {volume_name} data {data_id}. Expected checksum = {expected_checksum}. Actual checksum = {actual_checksum}")
        if actual_checksum != expected_checksum:
            message = f"Checked volume {volume_name} data {data_id} failed. Expected checksum = {expected_checksum}. Actual checksum = {actual_checksum}"
            logging(message)
            time.sleep(self.retry_count)
            assert False, message

    def get_checksum(self, volume_name):
        """Return the checksum of the volume.

        The caller must make sure the volume is attached before calling this.
        """
        node_name = self.get(volume_name)["spec"]["nodeID"]
        assert node_name, \
            f"Volume {volume_name} has no spec.nodeID; it must be attached before reading"
        endpoint = self.get_endpoint(volume_name)
        checksum = NodeExec(node_name).issue_cmd(
            ["sh", "-c", f"md5sum {endpoint} | awk '{{print $1}}' | tr -d ' \n'"])
        logging(f"Calculated volume {volume_name} checksum {checksum}")
        return checksum

    def get_sha512sum(self, volume_name):
        """Return the checksum of the volume.

        The caller must make sure the volume is attached before calling this.
        """
        node_name = self.get(volume_name)["spec"]["nodeID"]
        assert node_name, \
            f"Volume {volume_name} has no spec.nodeID; it must be attached before reading"
        endpoint = self.get_endpoint(volume_name)
        checksum = NodeExec(node_name).issue_cmd(
            ["sh", "-c", f"sha512sum {endpoint} | awk '{{print $1}}' | tr -d ' \n'"])
        logging(f"Calculated volume {volume_name} checksum {checksum}")
        return checksum

    def validate_volume_replicas_anti_affinity(self, volume_name):
        replica_list = self.obj_api.list_namespaced_custom_object(
            group="longhorn.io",
            version="v1beta2",
            namespace=constant.LONGHORN_NAMESPACE,
            plural="replicas",
            label_selector=f"longhornvolume={volume_name}"
        )['items']
        node_set = set()
        for replica in replica_list:
            node_set.add(replica['status']['ownerID'])
        assert len(replica_list) == len(node_set), f"unexpected replicas on the same node: {replica_list}"

    def wait_for_volume_replicas_in_topology_domain(self, volume_name, topology_key, domain_value):
        mismatched_replicas = {}
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} replicas to be in {topology_key}={domain_value} ... ({i})")
            try:
                cmd = f"kubectl get replicas.longhorn.io -n {constant.LONGHORN_NAMESPACE} " \
                      f"-l longhornvolume={volume_name} -o yaml"
                res = yaml.safe_load(subprocess_exec_cmd(cmd))
                replica_list = res.get("items", [])

                mismatched_replicas = {}
                for replica in replica_list:
                    if replica['status'].get('currentState') != 'running':
                        continue

                    node_name = replica['status'].get('ownerID', '')
                    if not node_name:
                        continue

                    node_cmd = f"kubectl get node {node_name} " \
                               f"-o jsonpath='{{.metadata.labels.{topology_key.replace('.', '\\.')}}}'"
                    actual_value = subprocess_exec_cmd(node_cmd).strip()

                    if actual_value != domain_value:
                        mismatched_replicas[replica['metadata']['name']] = {
                            "node": node_name,
                            topology_key: actual_value
                        }

                if not mismatched_replicas:
                    return
            except Exception as e:
                logging(f"Getting volume {volume_name} replicas error: {e}")
            time.sleep(self.retry_interval)
        assert not mismatched_replicas, \
            f"Expected all replicas of volume {volume_name} to be in {topology_key}={domain_value}, " \
            f"but found mismatched replicas: {mismatched_replicas}"

    def get_topology_requirement(self, volume_name):
        volume = self.get(volume_name)
        return volume['spec'].get('topologyRequirement', None)

    def update_volume_spec(self, volume_name, key, value):
        # retry conflict error
        for i in range(self.retry_count):
            logging(f"Updating volume {volume_name} spec {key}={value} ... ({i})")
            try:
                volume = self.get(volume_name)
                spec = volume['spec']
                if key in ["numberOfReplicas", "rebuildConcurrentSyncLimit", "staleReplicaTimeout", "nvmeTcpNrIoQueues"]:
                    spec[key] = int(value)
                else:
                    spec[key] = value
                self.obj_api.replace_namespaced_custom_object(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumes",
                    name=volume_name,
                    body=volume
                )
                break
            except Exception as e:
                if e.status == 409:
                    logging(f"Conflict error: {e.body}, retry ({i}) ...")
                else:
                    raise e
            time.sleep(self.retry_interval)

    def enable_volume_frontend(self, volume_name):
        for i in range(self.retry_count):
            logging(f"Enabling frontend of volume {volume_name} ... ({i})")
            try:
                body = get_cr(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumeattachments",
                    name=volume_name
                )
                for ticket in body['spec']['attachmentTickets'].values():
                    ticket['parameters']['disableFrontend'] = "false"
                self.obj_api.patch_namespaced_custom_object(
                    group="longhorn.io",
                    version="v1beta2",
                    namespace=constant.LONGHORN_NAMESPACE,
                    plural="volumeattachments",
                    name=volume_name,
                    body=body
                )
                break
            except Exception as e:
                logging(f"Failed to enable frontend of volume {volume_name}: {e}")
            time.sleep(self.retry_interval)
        self.wait_for_volume_status(volume_name, "frontendDisabled", False)

    def activate(self, volume_name):
        return Rest().activate(volume_name)

    def upgrade_engine_image(self, volume_name, engine_image_name):
        return Rest().upgrade_engine_image(volume_name, engine_image_name)

    def wait_for_engine_image_upgrade_completed(self, volume_name, engine_image_name):
        return Rest().wait_for_engine_image_upgrade_completed(volume_name, engine_image_name)

    def validate_volume_setting(self, volume_name, setting_name, value):
        if isinstance(value, str) and value[-2:] in ("Gi", "Mi"):
            value = str(convert_size_to_bytes(value))
        volume = self.get(volume_name)
        assert str(volume["spec"][setting_name]) == value, \
            f"Expected volume {volume_name} setting {setting_name} is {value}, but it's {str(volume['spec'][setting_name])}"

    def wait_for_volume_setting(self, volume_name, setting_name, value):
        if isinstance(value, str) and value[-2:] in ("Gi", "Mi"):
            value = str(convert_size_to_bytes(value))
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} setting {setting_name} to be {value!r} ... ({i})")
            try:
                volume = self.get(volume_name)
                if str(volume["spec"][setting_name]) == value:
                    return
            except Exception as e:
                logging(f"Getting volume {volume_name} error: {e}")
            time.sleep(self.retry_interval)
        volume = self.get(volume_name)
        assert False, \
            f"Timed out waiting for volume {volume_name} setting {setting_name} to be {value!r}, " \
            f"current value is {str(volume['spec'][setting_name])!r}"

    def trim_filesystem(self, volume_name, is_expect_fail=False):
        return Rest().trim_filesystem(volume_name, is_expect_fail=is_expect_fail)

    def update_offline_replica_rebuild(self, volume_name, rebuild_type):
        return Rest().update_offline_replica_rebuild(volume_name, rebuild_type)

    def update_data_locality(self, volume_name, data_locality):
        return Rest().update_data_locality(volume_name, data_locality)

    def get_volume_recurringjobs(self, volume_name):
        cmd = f"kubectl get volumes -n {constant.LONGHORN_NAMESPACE} {volume_name} -o yaml"
        res = yaml.safe_load(subprocess_exec_cmd(cmd))
        labels = res.get("metadata", {}).get("labels", {})
        jobs = [key.split("/")[1] for key in labels.keys() if key.startswith("recurring-job.longhorn.io/")]
        return jobs

    def check_volume_has_recurringjob(self, volume_name, job_name):
        logging(f"Checking volume {volume_name} has recurring job {job_name}")
        jobs = self.get_volume_recurringjobs(volume_name)
        if job_name not in jobs:
            logging(f"Failed to find recurring job {job_name} for volume {volume_name}")
            time.sleep(self.retry_interval)
            assert False, f"Failed to find recurring job {job_name} for volume {volume_name}"

    def get_volume_recurringjob_groups(self, volume_name):
        cmd = f"kubectl get volumes -n {constant.LONGHORN_NAMESPACE} {volume_name} -o yaml"
        res = yaml.safe_load(subprocess_exec_cmd(cmd))
        labels = res.get("metadata", {}).get("labels", {})
        job_groups = [key.split("/")[1] for key in labels.keys() if key.startswith("recurring-job-group.longhorn.io/")]
        return job_groups

    def check_volume_has_recurringjob_group(self, volume_name, job_group_name):
        logging(f"Checking volume {volume_name} has recurring job group {job_group_name}")
        job_groups = self.get_volume_recurringjob_groups(volume_name)
        if job_group_name not in job_groups:
            logging(f"Failed to find recurring job group {job_group_name} for volume {volume_name}")
            time.sleep(self.retry_interval)
            assert False, f"Failed to find recurring job group {job_group_name} for volume {volume_name}"

    def get_state(self, volume_name):
        """
        Get the current state of a volume.
        """
        logging(f"Getting state for volume {volume_name}")
        volume = self.get(volume_name)
        state = volume["status"]["state"]
        logging(f"Volume {volume_name} state: {state}")
        return state

    def verify_never_detached_during_test(self, volume_name, start_time=None):
        """
        Verify that the volume never detached during the test by checking
        Kubernetes events for detachment events since start_time.

        Args:
            volume_name: Name of the volume to check
            start_time: datetime object marking when to start checking events.
                       If None, checks all events (not recommended).
        """
        logging(f"Verifying volume {volume_name} never detached during test")

        field_selector = f"involvedObject.name={volume_name},involvedObject.kind=Volume"
        events = get_events(
            namespace=constant.LONGHORN_NAMESPACE,
            field_selector=field_selector,
            start_time=start_time
        )

        detachment_keywords = ["detached", "detaching", "disconnected"]

        for event in events:
            event_message = event.get('message', '').lower()
            event_reason = event.get('reason', '').lower()
            event_timestamp = event.get('lastTimestamp', '')

            for keyword in detachment_keywords:
                if keyword in event_message or keyword in event_reason:
                    logging(f"Found detachment event: {event.get('reason')}: {event.get('message')} at {event_timestamp}")
                    raise AssertionError(
                        f"Volume {volume_name} had a detachment event during test: "
                        f"{event.get('reason')}: {event.get('message')} at {event_timestamp}"
                    )

        logging(f"No detachment events found for volume {volume_name} since {start_time}")
