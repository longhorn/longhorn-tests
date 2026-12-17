import os
import time
import asyncio

from node_exec import NodeExec

from volume.base import Base
from volume.constant import DEV_PATH
from volume.constant import VOLUME_FRONTEND_BLOCKDEV
from volume.constant import VOLUME_FRONTEND_ISCSI
from volume.constant import VOLUME_FRONTEND_UBLK

import utility.constant as constant
from utility.utility import convert_size_to_bytes
from utility.utility import get_longhorn_client
from utility.utility import logging
from utility.utility import pod_exec


class Rest(Base):

    def __init__(self):
        super().__init__()

    def get(self, volume_name):
        for i in range(self.retry_count):
            try:
                return get_longhorn_client().by_id_volume(volume_name)
            except Exception as e:
                logging(f"Failed to get volume {volume_name} with error: {e}")
            time.sleep(self.retry_interval)

    def list(self):
        vol_list = []
        for i in range(self.retry_count):
            logging(f"Try to list volumes ... ({i})")
            try:
                volumes = get_longhorn_client().list_volume()
                for volume in volumes:
                    vol_list.append(volume.name)
                break
            except Exception as e:
                logging(f"Failed to list volumes with error: {e}")
            time.sleep(self.retry_interval)
        return vol_list

    def create(self, volume_name, size, numberOfReplicas, frontend, migratable, dataLocality, accessMode, dataEngine, backingImage, Standby, fromBackup, encrypted, backupBlockSize, rebuildConcurrentSyncLimit, dataSource="", cloneMode=""):
        return NotImplemented

    def attach(self, volume_name, node_name, disable_frontend, wait, retry):
        return NotImplemented

    def is_attached_to(self, volume_name, node_name):
        logging(f"Checking if volume {volume_name} is attached to node {node_name}")
        v = self.get(volume_name)
        for attachment in v.volumeAttachment.attachments.values():
            logging(f"Volume {volume_name} is attached to node {attachment.nodeID}")
            if attachment.nodeID == node_name:
                return True
        return False

    def detach(self, volume_name, node_name):
        return NotImplemented

    def delete(self, volume_name):
        return NotImplemented

    def wait_for_volume_to_be_created(self, volume_name):
        return NotImplemented

    def wait_for_volume_state(self, volume_name, desired_state):
        for i in range(self.retry_count):
            volume = self.get(volume_name)
            if volume['state'] == desired_state:
                break
            time.sleep(self.retry_interval)
        assert volume['state'] == desired_state

    def wait_for_volume_clone_status(self, volume_name, desired_state):
        for i in range(self.retry_count):
            try:
                volume = self.get(volume_name)
                logging(f"Waiting for volume {volume_name} cloneStatus to be {desired_state} ... ({i})")
                if volume['cloneStatus']['status'] == desired_state:
                    return
            except Exception as e:
                logging(f"Waiting for volume {volume_name} cloneStatus to be {desired_state} error: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} cloneStatus to be {desired_state}: {volume}"

    def wait_for_restore_required_status(self, volume_name, restore_required_state):
        return NotImplemented

    def wait_for_volume_migration_to_be_ready(self, volume_name):
        return NotImplemented

    def wait_for_volume_migration_complete(self, volume_name, node_name):
        return NotImplemented

    def wait_for_volume_migration_to_rollback(self, volume_name, node_name):
        return NotImplemented

    def get_migration_engine_address(self, volume_name):
        return NotImplemented

    def wait_for_volume_migration_engine_restarted(self, volume_name, replica_count, previous_address):
        return NotImplemented

    def wait_for_volume_migration_engine_frontend_connected(self, volume_name):
        return NotImplemented

    def wait_for_volume_restoration_to_complete(self, volume_name, backup_name):
        return NotImplemented

    def wait_for_volume_restoration_start(self, volume_name):
        return NotImplemented

    def get_endpoint(self, volume_name):
        endpoint = ""
        v = self.get(volume_name)
        if v.disableFrontend:
            assert endpoint == ""
            return endpoint
        else:
            assert v.frontend in (VOLUME_FRONTEND_BLOCKDEV,
                                  VOLUME_FRONTEND_ISCSI,
                                  VOLUME_FRONTEND_UBLK), \
                f"Unexpected frontend {v.frontend} of volume {volume_name}"
            for i in range(self.retry_count):
                try:
                    v = get_longhorn_client().by_id_volume(volume_name)
                    engines = v.controllers
                    assert len(engines) != 0
                    endpoint = engines[0].endpoint
                    if endpoint != "":
                        break
                except Exception as e:
                    logging(f"Failed to get volume {volume_name} with error: {e}")
                time.sleep(self.retry_interval)

        logging(f"Got volume {volume_name} endpoint = {endpoint}")

        if v.frontend == VOLUME_FRONTEND_BLOCKDEV:
            assert endpoint == os.path.join(DEV_PATH, v.name)
        elif v.frontend == VOLUME_FRONTEND_ISCSI:
            assert endpoint.startswith("iscsi://")
        elif v.frontend == VOLUME_FRONTEND_UBLK:
            assert endpoint != "", f"Volume {volume_name} has no ublk endpoint"
        return endpoint

    def write_random_data(self, volume_name, size, data_id):
        return NotImplemented

    def write_data_at_offset(self, volume_name, size_mb, offset_mb, node_name=None):
        return NotImplemented

    def get_checksum_at_offset(self, volume_name, offset_mb, size_mb, node_name=None):
        return NotImplemented

    def prefill_with_fio(self, volume_name, size):
        return NotImplemented

    def write_scattered_data_with_fio(self, volume_name, size, bs, ratio):
        return NotImplemented

    def keep_writing_data(self, volume_name, size):
        return NotImplemented

    def delete_replica(self, volume_name, node_name):
        return NotImplemented

    async def wait_for_replica_rebuilding_start(self, volume_name, node_name=None):
        rebuilding_replica_name = None
        for i in range(self.retry_count):
            try:
                v = get_longhorn_client().by_id_volume(volume_name)
                logging(f"Trying to get volume {volume_name} rebuilding replicas ... ({i})")
                for replica in v.replicas:
                    if node_name and replica.hostId == node_name and replica.mode == "WO":
                        rebuilding_replica_name = replica.name
                        break
                    elif replica.mode == "WO":
                        rebuilding_replica_name = replica.name
                        node_name = replica.hostId
                        break
                if rebuilding_replica_name:
                    break
            except Exception as e:
                logging(f"Failed to get volume {volume_name} with error: {e}")
            await asyncio.sleep(self.retry_interval)
        assert rebuilding_replica_name != None, f"Waiting for replica rebuilding start for volume {volume_name} on node {node_name} failed: replicas = {v.replicas}"
        logging(f"Got volume {volume_name} rebuilding replica = {rebuilding_replica_name} on node {node_name}")

        started = False
        for i in range(self.retry_count):
            try:
                v = get_longhorn_client().by_id_volume(volume_name)
                logging(f"Got volume {volume_name} rebuild status = {v.rebuildStatus}")

                # During monitoring replica rebuilding
                # at the same time monitoring if there are unexpected concurrent replica rebuilding
                rebuilding_count = 0
                for replica in v.replicas:
                    if replica.mode == "WO":
                        rebuilding_count +=1
                assert rebuilding_count <= 1, f"Unexpected concurrent replica rebuilding = {rebuilding_count}, replicas = {v.replicas}"

                for status in v.rebuildStatus:
                    for replica in v.replicas:
                        if status.replica == replica.name and \
                           replica.hostId == node_name and \
                           status.state == "in_progress":
                            logging(f"Volume {volume_name} started replica rebuilding {replica.name} on {node_name}")
                            started = True
                            break
                if started:
                    break
            except Exception as e:
                logging(f"Failed to get volume {volume_name} with error: {e}")
            await asyncio.sleep(self.retry_interval)
        assert started, f"wait for replica on node {node_name} rebuilding timeout: {v}"

    def is_replica_rebuilding_in_progress(self, volume_name, node_name=None):
        in_progress = False
        for i in range(self.retry_count):
            try:
                v = get_longhorn_client().by_id_volume(volume_name)
                logging(f"Got volume {volume_name} rebuild status = {v.rebuildStatus}")
                for status in v.rebuildStatus:
                    for replica in v.replicas:
                        if status.replica == replica.name and \
                           (node_name is None or replica.hostId == node_name) and \
                           status.state == "in_progress":
                            node_name = replica.hostId if not node_name else node_name
                            logging(f"Volume {volume_name} replica rebuilding {replica.name} in progress on {node_name}")
                            in_progress = True
                break
            except Exception as e:
                logging(f"Failed to get volume {volume_name} with error: {e}")
            time.sleep(self.retry_interval)
        return in_progress

    def get_replica_rebuilding_progress(self, volume_name, node_name):
        for i in range(self.retry_count):
            logging(f"Trying to get volume {volume_name} replica rebuilding progress on node {node_name} ... ({i})")
            try:
                replicas = get_longhorn_client().by_id_volume(volume_name).replicas
                for replica in replicas:
                    if replica.hostId == node_name and replica.mode == "RW":
                        logging(f"Found volume {volume_name} replica {replica.name} on node {replica.hostId} with mode {replica.mode}: {replicas}")
                        logging(f"Replica {replica.name} on node {replica.hostId} is rebuilt")
                        return 100

                rebuilds = get_longhorn_client().by_id_volume(volume_name).rebuildStatus
                logging(f"Got volume {volume_name} rebuild status = {rebuilds}")
                for rebuild in rebuilds:
                    replicas = get_longhorn_client().by_id_volume(volume_name).replicas
                    for replica in replicas:
                        if rebuild.replica == replica.name and replica.hostId == node_name:
                            logging(f"Found volume {volume_name} replica {replica.name} rebuilding progress = {rebuild.progress} on node {replica.hostId}")
                            return int(rebuild.progress)
            except Exception as e:
                logging(f"Failed to get volume {volume_name} with error: {e}")
            time.sleep(self.retry_interval)

    def crash_replica_processes(self, volume_name):
        logging(f"Crashing volume {volume_name} replica processes")
        replica_map = {}
        volume = get_longhorn_client().by_id_volume(volume_name)
        for r in volume.replicas:
            replica_map[r.instanceManagerName] = r.name

        for rm_name, r_name in replica_map.items():
            delete_command = 'longhorn-instance-manager process delete ' + \
                         '--name ' + r_name
            pod_exec(rm_name, constant.LONGHORN_NAMESPACE, delete_command)

    def crash_node_replica_process(self, volume_name, node_name):
        logging(f"Crashing volume {volume_name} replica process on node {node_name}")
        volume = get_longhorn_client().by_id_volume(volume_name)
        r_name = None
        for r in volume.replicas:
            if r.hostId == node_name:
                rm_name = r.instanceManagerName
                r_name = r.name
                delete_command = 'longhorn-instance-manager process delete ' + \
                             '--name ' + r_name
                pod_exec(rm_name, constant.LONGHORN_NAMESPACE, delete_command)

        return r_name

    def is_replica_running(self, volume_name, node_name, is_running):
        for i in range(self.retry_count):
            volume = get_longhorn_client().by_id_volume(volume_name)
            for r in volume.replicas:
                if r.hostId == node_name and r.running == is_running:
                    return

        assert False, f"Volume {volume_name} replica on node {node_name} running state is not {is_running}"

    def get_replica_name_on_node(self, volume_name, node_name):
        for i in range(self.retry_count):
            volume = get_longhorn_client().by_id_volume(volume_name)
            for r in volume.replicas:
                if r.hostId == node_name:
                    return r.name

    def get_running_replica_name_on_node(self, volume_name, node_name):
        for i in range(self.retry_count):
            volume = get_longhorn_client().by_id_volume(volume_name)
            for r in volume.replicas:
                if r.hostId == node_name and r.running and r.mode == "RW":
                    return r.name

    def wait_for_replica_count(self, volume_name, node_name, replica_count, running):
        condition_met = False
        for i in range(self.retry_count):
            running_replica_count = 0
            volume = get_longhorn_client().by_id_volume(volume_name)
            for r in volume.replicas:
                if node_name and r.hostId == node_name:
                    # if running == True, it collects running replicas
                    # if running == False, it collects stopped replicas
                    # if running == None, it collects all replicas
                    if running is not None and r.running == running:
                        running_replica_count += 1
                    elif running is None:
                        running_replica_count += 1
                elif not node_name:
                    if running is not None and r.running == running:
                        running_replica_count += 1
                    elif running is None:
                        running_replica_count += 1
            logging(f"Waiting for {replica_count if replica_count is not None else ''} replicas for volume {volume_name} running={running} on {node_name if node_name else 'nodes'}, currently it's {running_replica_count} ... ({i})")
            if replica_count is not None and running_replica_count == int(replica_count):
                condition_met = True
                break
            elif replica_count is None and running_replica_count > 0:
                condition_met = True
                break
            time.sleep(self.retry_interval)
        assert condition_met, f"Waiting for {replica_count if replica_count is not None else ''} replicas for volume {volume_name} running={running} on {node_name if node_name else 'nodes'} failed. There are only {running_replica_count} replicas"
        return running_replica_count

    def wait_for_replica_to_be_deleted(self, volume_name, node_name):
        for i in range(self.retry_count):
            deleted = True
            logging(f"Waiting for volume {volume_name} replica on {node_name} to be deleted ... ({i})")
            volume = get_longhorn_client().by_id_volume(volume_name)
            for r in volume.replicas:
                if node_name == r.hostId:
                    deleted = False
                    break
            if deleted:
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} replica on {node_name} to be deleted: {volume.replicas}"

    def wait_for_replica_rebuilding_complete(self, volume_name, node_name=None):
        completed = False
        for i in range(self.retry_count):
            logging(f"wait for {volume_name} replica rebuilding completed on {'all nodes' if not node_name else node_name} ... ({i})")
            try:
                v = get_longhorn_client().by_id_volume(volume_name)

                # During monitoring replica rebuilding
                # at the same time monitoring if there are unexpected concurrent replica rebuilding
                rebuilding_count = 0
                for replica in v.replicas:
                    if replica.mode == "WO":
                        rebuilding_count +=1
                assert rebuilding_count <= 1, f"Unexpected concurrent replica rebuilding = {rebuilding_count}, replicas = {v.replicas}"

                if node_name:
                    for replica in v.replicas:
                        # use replica.mode is RW or RO to check if this replica
                        # has been rebuilt or not
                        # because rebuildStatus is not reliable
                        # when the rebuild progress reaches 100%
                        # it will be removed from rebuildStatus immediately
                        # and you will just get an empty rebuildStatus []
                        # so it's no way to distinguish "rebuilding not started yet"
                        # or "rebuilding already completed" using rebuildStatus
                        if replica.hostId == node_name and replica.mode == "RW":
                            completed = True
                            break
                else:
                    rw_replica_count = 0
                    for replica in v.replicas:
                        if replica.mode == "RW":
                            rw_replica_count += 1
                    if rw_replica_count == v.numberOfReplicas:
                        completed = True
                if completed:
                    break
            except Exception as e:
                logging(f"Failed to get volume {volume_name} with error: {e}")
            time.sleep(self.retry_interval)
        logging(f"Completed volume {volume_name} replica rebuilding on {'all nodes' if not node_name else node_name}")
        assert completed, f"Expect volume {volume_name} replica rebuilding completed on {'all nodes' if not node_name else node_name}"

    def check_data_checksum(self, volume_name, data_id):
        return NotImplemented

    def get_checksum(self, volume_name):
        node_name = self.get(volume_name).controllers[0].hostId
        endpoint = self.get_endpoint(volume_name)
        checksum = NodeExec(node_name).issue_cmd(
            ["sh", "-c", f"md5sum {endpoint} | awk '{{print $1}}' | tr -d ' \n'"])
        logging(f"Calculated volume {volume_name} checksum {checksum}")
        return checksum

    def cleanup(self, volume_names):
        return NotImplemented

    def update_volume_spec(self, volume_name, key, value):
        return NotImplemented

    def activate(self, volume_name):
        for i in range(self.retry_count):
            logging(f"Activating volume {volume_name} ... ({i})")
            volume = self.get(volume_name)
            engines = volume.controllers
            if len(engines) != 1 or \
                (volume.lastBackup != "" and
                 engines[0].lastRestoredBackup != volume.lastBackup):
                time.sleep(self.retry_interval)
                continue
            activated = False
            try:
                volume.activate(frontend=VOLUME_FRONTEND_BLOCKDEV)
                activated = True
                break
            except Exception as e:
                logging(f"Activating volume {volume_name} error: {e}")
                time.sleep(self.retry_interval)
            if activated:
                break
        volume = self.get(volume_name)
        assert volume.standby is False, f"Expect volume {volume_name} standby to be False, but it's {volume.standby}"
        assert volume.frontend == VOLUME_FRONTEND_BLOCKDEV, f"Expect volume {volume_name} frontend to be {VOLUME_FRONTEND_BLOCKDEV}, but it's {volume.frontend}"

        self.wait_for_volume_state(volume_name, "detached")

        volume = self.get(volume_name)
        engine = volume.controllers[0]
        assert engine.lastRestoredBackup == "", f"Expect volume {volume_name} engine lastRestoredBackup to be empty, but it's {engine.lastRestoredBackup}"
        assert engine.requestedBackupRestore == "", f"Expect volume {volume_name} engine requestedBackupRestore to be empty, but it's {engine.requestedBackupRestore}"

    def upgrade_engine_image(self, volume_name, engine_image_name):
        logging(f"Upgrading volume {volume_name} engine image to {engine_image_name}")
        images = self.engineimage.list_engine_images()
        ei = None
        for image in images:
            if engine_image_name in image.image:
                ei = image
                break
        if not ei:
            logging(f"Failed to find engine image {engine_image_name} in engine images {images}")
            time.sleep(self.retry_count)
            assert False, f"Failed to find engine image {engine_image_name} in engine images {images}"
        else:
            logging(f"Found engine image {ei.image}")
        volume = self.get(volume_name)
        volume.engineUpgrade(image=ei.image)

    def wait_for_engine_image_upgrade_completed(self, volume_name, engine_image_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} engine image to be upgraded to {engine_image_name} ... ({i})")
            volume = self.get(volume_name)
            if engine_image_name in volume.currentImage:
                break
            time.sleep(self.retry_interval)
        assert engine_image_name in volume.currentImage, f"Failed to upgrade engine image to {engine_image_name}: {volume}"
        logging(f"Upgraded volume {volume_name} engine image to {volume.currentImage}")

    def wait_for_replica_ready_to_rw(self, volume_name):
        for i in range(self.retry_count):
            ready = True
            volume = self.get(volume_name)
            replicas = volume.replicas
            logging(f"Waiting for volume {volume_name} replica count = {volume.numberOfReplicas}, current count = {len(replicas)} ... ({i})")
            if len(replicas) != volume.numberOfReplicas:
                ready = False
                time.sleep(self.retry_interval)
                continue
            else:
                for replica in replicas:
                    if replica.mode != "RW":
                        ready = False
                        break
            if ready:
                break
            time.sleep(self.retry_interval)
        assert ready, f"Failed to get volume {volume_name} replicas ready: {replicas}"

    def trim_filesystem(self, volume_name, is_expect_fail=False):
        logging(f"Trimming volume {volume_name} filesystem")
        is_unexpected_pass = False
        try:
            self.get(volume_name).trimFilesystem(name=volume_name)

            if is_expect_fail:
                is_unexpected_pass = True

        except Exception as e:
            if is_expect_fail:
                logging(f"Failed to trim filesystem: {e}")
            else:
                raise e

        if is_unexpected_pass:
            raise Exception(f"Expected volume {volume_name} trim filesystem to fail")

    def update_offline_replica_rebuild(self, volume_name, rebuild_type):
        volume = self.get(volume_name)
        volume.offlineReplicaRebuilding(OfflineRebuilding=rebuild_type)

    def update_data_locality(self, volume_name, data_locality):
        volume = self.get(volume_name)
        volume.updateDataLocality(dataLocality=data_locality)

    def expand(self, volume_name, size):
        logging(f"Expanding volume {volume_name} to {size}")
        size_byte = str(convert_size_to_bytes(size))
        volume = self.get(volume_name)
        try:
            volume.expand(size=size_byte)
        except Exception as e:
            logging(f"Expanding volume {volume_name} failed: {e}")
            raise
        logging(f"Expanded volume {volume_name} to {size}")
