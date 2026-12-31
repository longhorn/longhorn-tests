import asyncio
import time

from engine import Engine
from enginefrontend import EngineFrontend
from event.event import get_events
from node import Node
from node.utility import check_replica_locality

from replica import Replica

from utility.constant import ANNOT_REPLICA_NAMES
from utility.constant import LABEL_TEST
from utility.constant import LABEL_TEST_VALUE
import utility.constant as constant
from utility.utility import logging
from utility.utility import get_retry_count_and_interval
from utility.utility import convert_size_to_bytes
from utility.utility import pod_exec

from volume import Volume
from volume.rest import Rest as VolumeRest
from volume.shard_watcher import ShardFailureWatcher
from workload.workload import get_workload_volume_name


class volume_keywords:

    def __init__(self):
        self.engine = Engine()
        self.enginefrontend = EngineFrontend()
        self.node = Node()
        self.volume = Volume()
        self.replica = Replica()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()
        self.shard_watchers = {}

    def get_volume_mount_path(self, volume_name):
        return self.volume.get_mount_path(volume_name)

    def format_volume_filesystem(self, volume_name, node_name):
        self.volume.format_filesystem(volume_name, node_name)

    def mount_volume(self, volume_name, node_name):
        self.volume.mount(volume_name, node_name)

    def unmount_volume(self, volume_name, node_name,
                       require_mounted: bool = True,
                       remove_directory: bool = False):
        self.volume.unmount(volume_name, node_name, require_mounted,
                            remove_directory)

    def write_volume_filesystem_data(self, volume_name, node_name):
        return self.volume.write_filesystem_data(volume_name, node_name)

    def get_volume_filesystem_checksum(self, volume_name, node_name):
        return self.volume.get_filesystem_checksum(volume_name, node_name)

    def cleanup_volumes(self):
        volumes = self.volume.list(label_selector=f"{LABEL_TEST}={LABEL_TEST_VALUE}")

        logging(f'Cleaning up {len(volumes)} volumes')
        # Delete clone volumes (spec.dataSource is set) before source volumes to
        # avoid the webhook blocking source deletion while linked-clone children exist.
        clone_volumes = [v for v in volumes if v.get('spec', {}).get('dataSource', '')]
        source_volumes = [v for v in volumes if not v.get('spec', {}).get('dataSource', '')]
        for volume in clone_volumes + source_volumes:
            self.delete_volume(volume['metadata']['name'])

    def create_volume(self, volume_name, size="2Gi", numberOfReplicas=3, frontend="blockdev", migratable=False, dataLocality="disabled", accessMode="RWO", dataEngine="v1", backingImage="", Standby=False, fromBackup="", encrypted=False, nodeSelector=[], diskSelector=[], backupBlockSize="2Mi", rebuildConcurrentSyncLimit=0, snapshotMaxCount=0, replicaAutoBalance="ignored", dataSource="", cloneMode="", retry=True, dataLayout=None, wait=True):
        logging(f'Creating volume {volume_name}')
        self.volume.create(volume_name, size, numberOfReplicas, frontend, migratable, dataLocality, accessMode, dataEngine, backingImage, Standby, fromBackup, encrypted, nodeSelector, diskSelector, backupBlockSize, rebuildConcurrentSyncLimit, snapshotMaxCount, replicaAutoBalance, dataSource, cloneMode, retry, dataLayout=dataLayout, wait=wait)


    def delete_volume(self, volume_name, wait=True):
        logging(f'Deleting volume {volume_name}')
        self.volume.delete(volume_name, wait)

    def attach_volume(self, volume_name, node_name=None, wait=True, retry=True):
        if not node_name:
            node_name = self.node.get_node_by_index(0)
        logging(f'Attaching volume {volume_name} to node {node_name}')
        self.volume.attach(volume_name, node_name, disable_frontend=False, wait=wait, retry=retry)

    def attach_volume_in_maintenance_mode(self, volume_name, node_name=None, wait=True, retry=True):
        if not node_name:
            node_name = self.node.get_node_by_index(0)
        logging(f'Attaching volume {volume_name} to node {node_name} in maintenance mode')
        self.volume.attach(volume_name, node_name, disable_frontend=True, wait=wait, retry=retry)

    def detach_volume(self, volume_name, node_name=None):
        if not node_name:
            node_name = self.node.get_node_by_index(0)
        logging(f'Detaching volume {volume_name} from node {node_name}')
        self.volume.detach(volume_name, node_name)

    def list_volumes(self, dataEngine=None):
        logging(f'Listing volumes')
        return self.volume.list_names(dataEngine=dataEngine)

    def wait_for_volume_expand_to_size(self, volume_name, size):
        logging(f'Waiting for volume {volume_name} to expand to {size}')
        return self.volume.wait_for_volume_expand_to_size(volume_name, size)

    def get_replica_node(self, volume_name):
        return self.get_node_id_by_replica_locality(volume_name, "replica node")

    def get_volume_node(self, volume_name):
        return self.get_node_id_by_replica_locality(volume_name, "volume node")

    def wait_for_volume_attached_to_node(self, volume_name, node_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} to be attached to node {node_name} ... ({i})")
            if self.volume.is_attached_to(volume_name, node_name):
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} to be attached to node {node_name}"

    def wait_for_volume_not_attached_to_node(self, volume_name, node_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} not attached to node {node_name} ... ({i})")
            if not self.volume.is_attached_to(volume_name, node_name):
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} not attached to node {node_name}"

    def wait_for_volume_engine_node(self, volume_name, expected_node_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} engine to be on node {expected_node_name} ... ({i})")
            engine_node = self.engine.get_node(volume_name)
            if engine_node == expected_node_name:
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} engine on node {expected_node_name}, actual: {engine_node}"

    def wait_for_volume_enginefrontend_node(self, volume_name, expected_node_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} enginefrontend to be on node {expected_node_name} ... ({i})")
            enginefrontend_node = self.enginefrontend.get_node(volume_name)
            if enginefrontend_node == expected_node_name:
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} enginefrontend on node {expected_node_name}, actual: {enginefrontend_node}"

    def wait_for_volume_engine_and_enginefrontend_same_node(self, volume_name):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} engine and enginefrontend to be on same node ... ({i})")
            volume_node = self.get_volume_node(volume_name)
            engine_node = self.engine.get_node(volume_name)
            enginefrontend_node = self.enginefrontend.get_node(volume_name)

            if volume_node == engine_node and volume_node == enginefrontend_node:
                logging(f"Volume {volume_name} engine and enginefrontend are on same node: {volume_node}")
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} engine and enginefrontend on same node. Volume node: {volume_node}, Engine node: {engine_node}, EngineFrontend node: {enginefrontend_node}"

    def get_volume_instance_manager(self, volume_name):
        volume = VolumeRest().get(volume_name)
        assert len(volume['controllers']) == 1, f"Expect only one controller for volume {volume_name}; Got controllers: {volume['controllers']}"
        return volume['controllers'][0]['instanceManagerName']

    def get_node_id_by_replica_locality(self, volume_name, replica_locality):
        return self.get_node_ids_by_replica_locality(volume_name, replica_locality)[0]

    def get_node_ids_by_replica_locality(self, volume_name, replica_locality):
        check_replica_locality(replica_locality)

        if replica_locality == "volume node":
            volume = self.volume.get(volume_name)
            return [volume['spec']['nodeID']]

        worker_nodes = self.node.list_node_names_by_role("worker")
        volume_node = self.get_node_id_by_replica_locality(volume_name, "volume node")
        replica_nodes = [node for node in worker_nodes if node != volume_node]

        if replica_locality == "replica node":
            return replica_nodes

        else:
            raise ValueError(f"Unknown replica locality {replica_locality}")

        raise Exception(f"Failed to get node ID of the replica on {replica_locality}")

    def write_volume_random_data(self, volume_name, size_in_mb, data_id=None):
        logging(f'Writing {size_in_mb} MB random data to volume {volume_name}')
        return self.volume.write_random_data(volume_name, size_in_mb, data_id)

    def write_volume_data_at_offset(self, volume_name, offset_mb, size_mb):
        logging(f'Writing {size_mb} MB random data to volume {volume_name} at offset {offset_mb} MB')
        return self.volume.write_data_at_offset(volume_name, int(size_mb), int(offset_mb))

    def get_volume_checksum_at_offset(self, volume_name, offset_mb, size_mb):
        logging(f'Getting checksum of {size_mb} MB region of volume {volume_name} at offset {offset_mb} MB')
        return self.volume.get_checksum_at_offset(volume_name, int(offset_mb), int(size_mb))

    def keep_writing_data(self, volume_name, size="256Mi"):
        logging(f'Keep writing data to volume {volume_name} with size {size}')
        self.volume.keep_writing_data(volume_name, size)

    def write_volume_scattered_data_with_fio(self, volume_name, size, bs, ratio):
        logging(f'Writing scattered data to volume {volume_name} with fio (size={size}, bs={bs}, ratio={ratio})')
        return self.volume.write_scattered_data_with_fio(volume_name, size, bs, ratio)

    def prefill_volume_with_fio(self, volume_name, size):
        logging(f'Prefilling volume {volume_name} with fio (size={size})')
        return self.volume.prefill_with_fio(volume_name, size)

    def check_data_checksum(self, volume_name, data_id=0):
        logging(f"Checking volume {volume_name} data {data_id} checksum")
        return self.volume.check_data_checksum(volume_name, data_id)

    def delete_replica_on_node(self, volume_name, replica_locality):
        node_name = None
        if index := self.node.is_accessing_node_by_index(replica_locality):
            node_name = self.node.get_node_by_index(index)
        else:
            node_name = self.get_node_id_by_replica_locality(volume_name, replica_locality)

        logging(f"Deleting volume {volume_name}'s replica on node {node_name}")
        retry_count, retry_interval = get_retry_count_and_interval()
        for _ in range(retry_count):
            try:
                self.volume.delete_replica(volume_name, node_name)
                return
            except Exception as e:
                logging(f"Deleting volume {volume_name}'s replica on node {node_name} failed with error: {e} ... ({_})")
                time.sleep(retry_interval)

    def delete_replica_on_nodes(self, volume_name, replica_locality):
        check_replica_locality(replica_locality)

        node_ids = self.get_node_ids_by_replica_locality(volume_name, replica_locality)
        for node_id in node_ids:
            logging(f"Deleting volume {volume_name}'s replica on node {node_id}")
            self.volume.delete_replica(volume_name, node_id)

    def delete_replicas(self, volume_name, count):
        replica_list = self.replica.get(volume_name, node_name="")
        replica_names = [replica['metadata']['name'] for replica in replica_list]
        for i in range(int(count)):
            logging(f"Deleting volume {volume_name} replica volume {replica_names[i]}")
            self.volume.delete_replica_by_name(replica_names[i], namespace=constant.LONGHORN_NAMESPACE)

    def delete_replica_by_name(self, replica_name, namespace=constant.LONGHORN_NAMESPACE):
        self.volume.delete_replica_by_name(replica_name, namespace)

    def set_annotation(self, volume_name, annotation_key, annotation_value):
        self.volume.set_annotation(volume_name, annotation_key, annotation_value)

    async def wait_for_replica_rebuilding_to_start_on_node(self, volume_name, replica_locality):
        node_name = None
        if index := self.node.is_accessing_node_by_index(replica_locality):
            node_name = self.node.get_node_by_index(index)
        else:
            node_name = self.get_node_id_by_replica_locality(volume_name, replica_locality)

        logging(f"Waiting for volume {volume_name}'s replica on node {node_name} rebuilding started")
        await self.volume.wait_for_replica_rebuilding_start(volume_name, node_name)

    def wait_for_replica_rebuilding_to_complete_on_node(self, volume_name, replica_locality):
        node_name = None
        if index := self.node.is_accessing_node_by_index(replica_locality):
            node_name = self.node.get_node_by_index(index)
        else:
            node_name = self.get_node_id_by_replica_locality(volume_name, replica_locality)

        logging(f"Waiting for volume {volume_name}'s replica on node {node_name} rebuilding completed")
        start_time = time.time()
        self.volume.wait_for_replica_rebuilding_complete(volume_name, node_name)
        rebuilding_time = int(time.time() - start_time)
        logging(f"Replica rebuilding for volume {volume_name} on node {node_name} completed in {rebuilding_time} seconds")
        return rebuilding_time

    def wait_for_replica_rebuilding_to_complete(self, volume_name):
        self.volume.wait_for_replica_rebuilding_complete(volume_name)

    def get_replica_rebuilding_progress(self, volume_name, node_name):
        return self.volume.get_replica_rebuilding_progress(volume_name, node_name)

    async def only_one_replica_rebuilding_will_start_at_a_time_on_node(self, volume_name_0, volume_name_1, replica_locality):

        node_id = self.get_node_id_by_replica_locality(volume_name_0, replica_locality)

        first_replica_rebuilding = None
        not_start_replica_rebuilding = None

        async def find_first_replica_rebuilding():
            tasks = [
                asyncio.create_task(self.volume.wait_for_replica_rebuilding_start(volume_name_0, node_id), name=volume_name_0),
                asyncio.create_task(self.volume.wait_for_replica_rebuilding_start(volume_name_1, node_id), name=volume_name_1)
            ]

            done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for pending_task in pending:
                pending_task.cancel()
            return done.pop().get_name(), pending.pop().get_name()

        first_replica_rebuilding, not_start_replica_rebuilding = await find_first_replica_rebuilding()
        logging(f"Observed {first_replica_rebuilding} started replica rebuilding first")

        while self.volume.is_replica_rebuilding_in_progress(first_replica_rebuilding, node_id):
            logging(f"Checking volume {not_start_replica_rebuilding} replica rebuilding won't start \
                if volume {first_replica_rebuilding} replica rebuilding is still in progress")
            assert not self.volume.is_replica_rebuilding_in_progress(not_start_replica_rebuilding, node_id)
            time.sleep(1)

    async def both_replica_rebuildings_will_start_at_the_same_time_on_node(self, volume_name_0, volume_name_1, replica_locality):

        node_id = self.get_node_id_by_replica_locality(volume_name_0, replica_locality)

        async def wait_for_both_replica_rebuildings():
            tasks = [
                asyncio.create_task(self.volume.wait_for_replica_rebuilding_start(volume_name_0, node_id), name=volume_name_0),
                asyncio.create_task(self.volume.wait_for_replica_rebuilding_start(volume_name_1, node_id), name=volume_name_1)
            ]

            done, pending = await asyncio.wait(tasks, return_when=asyncio.ALL_COMPLETED)
            for task in done:
                if task.exception():
                    assert False, task.exception()
            logging(f"Observed {done.pop().get_name()} and {done.pop().get_name()} started replica rebuilding first")

        await wait_for_both_replica_rebuildings()

        assert self.volume.is_replica_rebuilding_in_progress(volume_name_0, node_id) and self.volume.is_replica_rebuilding_in_progress(volume_name_1, node_id), \
            f"Expect {volume_name_0} and {volume_name_1} replica rebuilding at the same time"

    async def only_one_replica_rebuilding_will_start_at_a_time(self, volume_name):

        async def wait_for_replica_rebuilding():
            tasks = [
                asyncio.create_task(self.volume.wait_for_replica_rebuilding_start(volume_name), name=volume_name),
            ]

            done, pending = await asyncio.wait(tasks, return_when=asyncio.ALL_COMPLETED)
            for task in done:
                if task.exception():
                    assert False, task.exception()
            logging(f"Observed {done.pop().get_name()} started replica rebuilding")

        await wait_for_replica_rebuilding()

        assert self.volume.is_replica_rebuilding_in_progress(volume_name), \
            f"Expect {volume_name} replica rebuilding in progress"

    def crash_replica_processes(self, volume_name):
        self.volume.crash_replica_processes(volume_name)

    def crash_node_replica_process(self, volume_name, node_name):
        return self.volume.crash_node_replica_process(volume_name, node_name)

    def wait_for_replica_stopped(self, volume_name, node_name):
        self.volume.wait_for_replica_stopped(volume_name, node_name)

    def wait_for_replica_to_be_deleted(self, volume_name, node_name):
        self.volume.wait_for_replica_to_be_deleted(volume_name, node_name)

    def wait_for_replica_running(self, volume_name, node_name):
        self.volume.wait_for_replica_running(volume_name, node_name)

    def get_replica_name_on_node(self, volume_name, node_name):
        return self.volume.get_replica_name_on_node(volume_name, node_name)

    def get_running_replica_name_on_node(self, volume_name, node_name):
        return self.volume.get_running_replica_name_on_node(volume_name, node_name)

    def check_volume_replica_reused_on_node(self, volume_name, node_name, original_replica_name):
        for i in range(self.retry_count):
            logging(f"Checking volume {volume_name} replica on node {node_name} is reused ... ({i})")
            replica_name = self.get_running_replica_name_on_node(volume_name, node_name)
            if replica_name == original_replica_name:
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to reuse volume {volume_name} replica on node {node_name}. Original replica name: {original_replica_name}, current replica name: {replica_name}"

    def check_volume_replica_not_reused_on_node(self, volume_name, node_name, original_replica_name):
        for i in range(self.retry_count):
            replica_name = self.get_running_replica_name_on_node(volume_name, node_name)
            logging(f"Checking volume {volume_name} replica on node {node_name} is not reused ... ({i}). "
                    f"Original replica name: {original_replica_name}, current replica name: {replica_name}")
            if replica_name != original_replica_name:
                return
            time.sleep(self.retry_interval)
        assert replica_name != original_replica_name, f"Volume {volume_name} replica {original_replica_name} on node {node_name} was unexpectedly reused"

    def wait_for_replica_count(self, volume_name, node_name=None, replica_count=None, running=True):
        return self.volume.wait_for_replica_count(volume_name, node_name, replica_count, running)

    def wait_for_replica_rebuilding_to_stop_on_node(self, volume_name, replica_locality):
        node_id = self.get_node_id_by_replica_locality(volume_name, replica_locality)
        retry_count, retry_interval = get_retry_count_and_interval()
        for i in range(retry_count):
            if not self.volume.is_replica_rebuilding_in_progress(volume_name, node_id):
                break
            time.sleep(retry_interval)

    def wait_for_volume_to_be_created(self, volume_name):
        logging(f'Waiting for volume {volume_name} to be created')
        self.volume.wait_for_volume_to_be_created(volume_name)

    def wait_for_volume_attached(self, volume_name):
        logging(f'Waiting for volume {volume_name} to be attached')
        self.volume.wait_for_volume_attached(volume_name)

    def wait_for_volume_detached(self, volume_name):
        logging(f'Waiting for volume {volume_name} to be detached')
        self.volume.wait_for_volume_detached(volume_name)

    def wait_for_volume_healthy(self, volume_name):
        logging(f'Waiting for volume {volume_name} to be healthy')
        self.volume.wait_for_volume_healthy(volume_name)

    def start_watching_volume_shards(self, volume_name):
        logging(f'Start watching shards of volume {volume_name}')
        self.shard_watchers[volume_name] = ShardFailureWatcher(volume_name)

    def check_volume_shards_not_failed(self, volume_name):
        watcher = self.shard_watchers.pop(volume_name, None)
        assert watcher, f"Shards of volume {volume_name} are not being watched"
        failed = watcher.stop()
        assert not failed, f"Shard {failed} of volume {volume_name} failed"

    def wait_for_all_replicas_healthy_at(self, volume_name):
        """Wait until every active, non-failed, scheduled replica has healthyAt set.

        This is a stronger guarantee than wait_for_volume_healthy: robustness can
        flip to 'healthy' with a stale snapshot of the engine state (before a
        deletion propagates), leaving newly-created replacement replicas without
        healthyAt.  The linked-clone scheduler requires healthyAt != '' on source
        replicas, so we must confirm this before creating a linked clone.
        """
        for i in range(self.retry_count):
            try:
                replicas = self.replica.get(volume_name, "")
                candidates = [
                    r for r in replicas
                    if r['spec'].get('nodeID', '') != ''
                    and r['spec'].get('failedAt', '') == ''
                    and r['spec'].get('active', True)
                ]
                if candidates and all(r['spec'].get('healthyAt', '') != '' for r in candidates):
                    logging(f"All {len(candidates)} replicas of {volume_name} have healthyAt set")
                    return
                logging(f"Waiting for all replicas of {volume_name} to have healthyAt set ({i}): "
                        f"{[(r['metadata']['name'], r['spec'].get('healthyAt', '')) for r in candidates]}")
            except Exception as e:
                logging(f"Error checking replicas of {volume_name}: {e}")
            time.sleep(self.retry_interval)
        raise AssertionError(f"Timed out waiting for all replicas of {volume_name} to have healthyAt set")

    def wait_for_volume_attaching(self, volume_name):
        logging(f'Waiting for volume {volume_name} to be in attaching')
        self.volume.wait_for_volume_attaching(volume_name)

    def wait_for_volume_stuck_attaching(self, volume_name):
        logging(f'Waiting for volume {volume_name} to be stuck at attaching')
        self.volume.wait_for_volume_stuck_attaching(volume_name)

    def wait_for_volume_faulted(self, volume_name):
        logging(f'Waiting for volume {volume_name} to be in faulted')
        self.volume.wait_for_volume_faulted(volume_name)

    def assert_volume_not_faulted(self, volume_name):
        # status is not populated yet right after the volume is created.
        volume = self.volume.get(volume_name)
        robustness = volume.get('status', {}).get('robustness', '')
        logging(f"Checking volume {volume_name} is not faulted: robustness={robustness}")
        assert robustness != "faulted", f"Expected volume {volume_name} to stay non-faulted, got {volume}"

    def wait_for_volume_condition(self, volume_name, condition_name, condition_status, reason=""):
        self.volume.wait_for_volume_condition(volume_name, condition_name, condition_status, reason)

    def wait_for_volume_clone_status(self, volume_name, desired_state):
        logging(f'Waiting for volume {volume_name} clone status to be {desired_state}')
        self.volume.wait_for_volume_clone_status(volume_name, desired_state)

    def wait_for_volume_clone_status_completed(self, volume_name):
        logging(f'Waiting for volume {volume_name} clone status to be copy-completed-awaiting-healthy')
        self.volume.wait_for_volume_clone_status(volume_name, "copy-completed-awaiting-healthy")

    def _get_volume_clone_status(self, volume_name):
        return self.volume.get(volume_name).get('status', {}).get('cloneStatus') or {}

    def _is_volume_clone_copying(self, volume_name):
        # The engine reports a clone in_progress only while the copy really runs.
        for engine in self.engine.get_engines(volume_name):
            engine_clone_status = engine.get('status', {}).get('cloneStatus') or {}
            if any(status.get('state') == 'in_progress' for status in engine_clone_status.values()):
                return True
        return False

    def wait_for_volume_clone_attempt_copying(self, volume_name, attempt):
        """Wait until clone attempt `attempt` copies data.

        Fail right away once the attempt is over without having copied data,
        for example a retry that only reports the error of an earlier attempt.
        """
        attempt = int(attempt)
        clone_status = {}
        for i in range(self.retry_count):
            try:
                clone_status = self._get_volume_clone_status(volume_name)
                attempt_count = int(clone_status.get('attemptCount', 0))
                state = clone_status.get('state', '')
                ended = attempt_count > attempt or \
                    (attempt_count == attempt and state == 'failed') or \
                    state in ('copy-completed-awaiting-healthy', 'completed')
                copying = not ended and attempt_count == attempt and state == 'initiated' and \
                    self._is_volume_clone_copying(volume_name)
            except Exception as e:
                logging(f"Getting volume {volume_name} clone status error: {e}")
                ended = copying = False
            assert not ended, \
                f"Clone attempt {attempt} of volume {volume_name} ended without being seen copying data: {clone_status}"
            if copying:
                logging(f"Clone attempt {attempt} of volume {volume_name} is copying data")
                return
            logging(f"Waiting for clone attempt {attempt} of volume {volume_name} to copy data ({i}): {clone_status}")
            time.sleep(self.retry_interval)
        assert False, f"Clone attempt {attempt} of volume {volume_name} did not copy data: {clone_status}"

    def wait_for_volume_clone_attempt_failed(self, volume_name, attempt):
        """Wait until clone attempt `attempt` has failed.

        A failed attempt sets the clone state to failed. When its retry is
        already due, the next attempt can start within a second, so a higher
        attempt count also means this attempt failed.
        """
        attempt = int(attempt)
        clone_status = {}
        for i in range(self.retry_count):
            try:
                clone_status = self._get_volume_clone_status(volume_name)
            except Exception as e:
                logging(f"Getting volume {volume_name} clone status error: {e}")
            attempt_count = int(clone_status.get('attemptCount', 0))
            state = clone_status.get('state', '')
            if attempt_count > attempt or (attempt_count == attempt and state == 'failed'):
                logging(f"Clone attempt {attempt} of volume {volume_name} failed: {clone_status}")
                return
            assert state not in ('copy-completed-awaiting-healthy', 'completed'), \
                f"Clone attempt {attempt} of volume {volume_name} did not fail: {clone_status}"
            logging(f"Waiting for clone attempt {attempt} of volume {volume_name} to fail ({i}): {clone_status}")
            time.sleep(self.retry_interval)
        assert False, f"Clone attempt {attempt} of volume {volume_name} did not fail: {clone_status}"

    def wait_for_volume_migration_to_be_ready(self, volume_name):
        logging(f'Waiting for volume {volume_name} migration to be ready')
        self.volume.wait_for_volume_migration_to_be_ready(volume_name)

    def wait_for_volume_migration_complete(self, volume_name, node_name):
        logging(f'Waiting for volume {volume_name} migration to node {node_name} complete')
        self.volume.wait_for_volume_migration_complete(volume_name, node_name)

    def wait_for_volume_migration_to_rollback(self, volume_name, node_name):
        logging(f'Waiting for volume {volume_name} migration to rollback to node {node_name}')
        self.volume.wait_for_volume_migration_to_rollback(volume_name, node_name)

    def get_volume_migration_engine_address(self, volume_name):
        return self.volume.get_migration_engine_address(volume_name)

    def wait_for_volume_migration_engine_restarted(self, volume_name, replica_count, previous_address):
        logging(f'Waiting for volume {volume_name} migration engine to be restarted with {replica_count} replicas')
        self.volume.wait_for_volume_migration_engine_restarted(volume_name, int(replica_count), previous_address)

    def wait_for_volume_migration_engine_frontend_connected(self, volume_name):
        logging(f'Waiting for volume {volume_name} migration engine frontend to be connected')
        self.volume.wait_for_volume_migration_engine_frontend_connected(volume_name)

    def wait_for_volume_restoration_to_complete(self, volume_name, backup_name=None):
        logging(f'Waiting for volume {volume_name} restoration to complete')
        self.volume.wait_for_volume_restoration_to_complete(volume_name, backup_name)

    def wait_for_volume_restoration_start(self, volume_name, backup_name):
        logging(f'Waiting for volume {volume_name} restoration from {backup_name} start')
        self.volume.wait_for_volume_restoration_start(volume_name, backup_name)

    def validate_volume_replicas_anti_affinity(self, volume_name):
        self.volume.validate_volume_replicas_anti_affinity(volume_name)

    def wait_for_volume_replicas_in_topology_domain(self, volume_name, topology_key, domain_value):
        self.volume.wait_for_volume_replicas_in_topology_domain(volume_name, topology_key, domain_value)

    def get_volume_topology_requirement(self, volume_name):
        return self.volume.get_topology_requirement(volume_name)

    def wait_for_volume_degraded(self, volume_name):
        self.volume.wait_for_volume_degraded(volume_name)

    def wait_for_volume_unknown(self, volume_name):
        self.volume.wait_for_volume_unknown(volume_name)

    def wait_for_volume_robustness_not(self, volume_name, not_desired_state):
        self.volume.wait_for_volume_robustness_not(volume_name, not_desired_state)

    def wait_for_volume_deleted(self, volume_name):
        self.volume.wait_for_volume_deleted(volume_name)

    def update_volume_spec(self, volume_name, key, value):
        self.volume.update_volume_spec(volume_name, key, value)

    def activate_dr_volume(self, volume_name):
        self.volume.activate(volume_name)

    def create_persistentvolume_for_volume(self, volume_name, retry=True, volumeMode="Filesystem", fsType="ext4", sc_name="longhorn", node_stage_secret_name=None, node_stage_secret_namespace="longhorn-system", node_publish_secret_name=None, node_publish_secret_namespace="longhorn-system"):
        self.volume.create_persistentvolume(volume_name, retry, volumeMode, fsType, sc_name, node_stage_secret_name, node_stage_secret_namespace, node_publish_secret_name, node_publish_secret_namespace)

    def create_persistentvolumeclaim_for_volume(self, volume_name, volumeMode="Filesystem", retry=True, sc_name="longhorn"):
        self.volume.create_persistentvolumeclaim(volume_name, volumeMode, retry, sc_name=sc_name)

    def record_volume_replica_names(self, volume_name):
        replica_list = self.replica.get(volume_name, node_name="")
        replica_names = [replica['metadata']['name'] for replica in replica_list]
        logging(f"Found volume {volume_name} replicas: {replica_names}")

        replica_names_str = ",".join(replica_names)
        self.volume.set_annotation(volume_name, ANNOT_REPLICA_NAMES, replica_names_str)

    def check_volume_replica_names_recorded(self, volume_name, *replica_names):
        # Use provided replica names if specified; otherwise, read from the volume annotation.
        if replica_names:
            expected_replica_names = sorted(replica_names)
        else:
            replica_names_str = self.volume.get_annotation_value(volume_name, ANNOT_REPLICA_NAMES)
            expected_replica_names = sorted(replica_names_str.split(","))

        actual_replica_names = []
        for i in range(self.retry_count):
            replica_list = self.replica.get(volume_name, node_name="")
            actual_replica_names = sorted([replica['metadata']['name'] for replica in replica_list])
            logging(f"Checking volume {volume_name} replica names recorded ... ({i})")
            if actual_replica_names == expected_replica_names:
                return
            time.sleep(self.retry_interval)
        assert actual_replica_names == expected_replica_names, \
            f"The volume should reuse the failed replica to rebuild instead of creating a new one.\n" \
            f"Volume {volume_name} replica names mismatched:\n" \
            f"Want: {expected_replica_names}\n" \
            f"Got: {actual_replica_names}"

    def upgrade_engine_image(self, volume_name, engine_image_name):
        self.volume.upgrade_engine_image(volume_name, engine_image_name)

    def wait_for_engine_image_upgrade_completed(self, volume_name, engine_image_name):
        self.volume.wait_for_engine_image_upgrade_completed(volume_name, engine_image_name)

    def get_volume_checksum(self, volume_name):
        return self.volume.get_checksum(volume_name)

    def get_volume_sha512sum(self, volume_name):
        return self.volume.get_sha512sum(volume_name)

    def validate_volume_setting(self, volume_name, setting_name, value):
        return self.volume.validate_volume_setting(volume_name, setting_name, value)

    def wait_for_volume_setting(self, volume_name, setting_name, value):
        logging(f'Waiting for volume {volume_name} setting {setting_name} to be {value!r}')
        return self.volume.wait_for_volume_setting(volume_name, setting_name, value)

    def get_volume_size(self, volume_name):
        volume = self.volume.get(volume_name)
        return volume['spec']['size']

    def get_volume_actual_size(self, volume_name):
        volume = self.volume.get(volume_name)
        return volume['status']['actualSize']

    def wait_for_volume_actual_size_less_than(self, volume_name, size):
        size = convert_size_to_bytes(size)
        for i in range(self.retry_count):
            actual_size = self.get_volume_actual_size(volume_name)
            logging(f"Waiting for volume {volume_name} actual size ({actual_size}) less than {size} ... ({i})")
            if actual_size < size:
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} actual size less than {size}"

    def wait_for_volume_actual_size_greater_than(self, volume_name, size):
        size = convert_size_to_bytes(size)
        for i in range(self.retry_count):
            actual_size = self.get_volume_actual_size(volume_name)
            logging(f"Waiting for volume {volume_name} actual size ({actual_size}) greater than {size} ... ({i})")
            if actual_size > size:
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for volume {volume_name} actual size greater than {size}"

    def get_volume_node_disk_storage_maximum(self, volume_name, node_name):
        replica_list = self.replica.get(volume_name, node_name)
        replica = replica_list[0]
        replica_name = replica['metadata']['name']
        node = self.node.get_node_by_name(node_name, namespace=constant.LONGHORN_NAMESPACE)
        for diskName in node.disks:
            disk = node.disks[diskName]

            for scheduledReplica in disk['scheduledReplica']:
                if scheduledReplica == replica_name:
                    logging(f"Found replica {scheduledReplica} on node {node_name} scheduled to disk {diskName}")
                    return disk['storageMaximum']

        raise Exception(f"Failed to find storageMaximum for volume {volume_name} replica {replica_name} on node {node_name}")

    def update_offline_replica_rebuild(self, volume_name, rebuild_type="ignore"):
        logging(f'Volume {volume_name} offline replica rebuilding is updating to {rebuild_type}')
        self.volume.update_offline_replica_rebuild(volume_name, rebuild_type)

    def update_data_locality(self, volume_name, data_locality):
        logging(f'Updating volume {volume_name} data locality {data_locality}')
        self.volume.update_data_locality(volume_name, data_locality)

    def check_volume_has_recurringjob(self, volume_name, job_name):
        self.volume.check_volume_has_recurringjob(volume_name, job_name)

    def check_volume_has_recurringjob_group(self, volume_name, job_group_name):
        self.volume.check_volume_has_recurringjob_group(volume_name, job_group_name)

    def expand_volume(self, volume_name, size):
        self.volume.expand(volume_name, size)

    def trim_volume(self, volume_name):
        self.volume.trim_filesystem(volume_name)

    def get_volume_engine_node(self, volume_name):
        return self.engine.get_node(volume_name)

    def get_volume_enginefrontend_node(self, volume_name):
        return self.enginefrontend.get_node(volume_name)

    def get_volume_state(self, volume_name):
        return self.volume.get_state(volume_name)

    def verify_volume_never_detached_during_test(self, volume_name, start_time=None):
        return self.volume.verify_never_detached_during_test(volume_name, start_time)

    def wait_for_volume_status(self, volume_name, status_name, status_value):
        self.volume.wait_for_volume_status(volume_name, status_name, status_value)

    def get_nvme_queue_count_of_volume(self, volume_name):
        im_pod = self.get_volume_instance_manager(volume_name)
        cmd = (f"for ctrl in /sys/class/nvme/nvme*/; do "
               f"grep -q '{volume_name}' \"$ctrl/subsysnqn\" 2>/dev/null && "
               f"cat \"$ctrl/queue_count\" && break; done")
        result = pod_exec(im_pod, constant.LONGHORN_NAMESPACE, cmd)
        result = result.strip()
        assert result, f"Failed to find NVMe queue_count for volume {volume_name} in pod {im_pod}"
        return int(result)

    def wait_for_nvme_queue_count(self, volume_name, expected_count):
        expected_count = int(expected_count)
        for i in range(self.retry_count):
            logging(f"Waiting for NVMe queue count of volume {volume_name} to be {expected_count} ... ({i})")
            time.sleep(self.retry_interval)
            try:
                count = self.get_nvme_queue_count_of_volume(volume_name)
                if count == expected_count:
                    return
                logging(f"Current NVMe queue count: {count}, expected: {expected_count}")
            except Exception as e:
                logging(f"Error getting NVMe queue count: {e}")
        assert False, f"NVMe queue count of volume {volume_name} did not reach {expected_count}"

    def enable_volume_frontend(self, volume_name):
        self.volume.enable_volume_frontend(volume_name)

    def wait_for_volume_events(self, volume_name, min_count, reason, kind=None):
        # Events are cleaned up at test teardown. Match the exact (kind, name) of the
        # volume and its engine/enginefrontend CRs instead of a name prefix, so another
        # volume such as <volume>-backup is never counted.
        involved_names = {
            "Volume": lambda: [volume_name],
            "Engine": lambda: [e['metadata']['name'] for e in self.engine.get_engines(volume_name)],
            "EngineFrontend": lambda: [e['metadata']['name'] for e in self.enginefrontend.get_enginefrontends(volume_name)],
        }
        for i in range(self.retry_count):
            targets = {(k, name) for k in ([kind] if kind else involved_names) for name in involved_names[k]()}
            events = get_events(field_selector=f"reason={reason}")
            count = sum(e.get('count', 1) for e in events
                        if (e.get('involvedObject', {}).get('kind'), e.get('involvedObject', {}).get('name')) in targets)
            logging(f"Volume {volume_name} has {count} {reason} events (kind={kind}), expecting >= {min_count} ... ({i})")
            if count >= int(min_count):
                return
            time.sleep(self.retry_interval)
        assert False, f"Volume {volume_name} has fewer than {min_count} {reason} events (kind={kind})"

    def _wait_for_value(self, description, get_value, expected):
        # Compare as lowercase strings so 1073741824, "1073741824" and True/"true" all match.
        for i in range(self.retry_count):
            try:
                value = get_value()
                if str(value).lower() == str(expected).lower():
                    return
                logging(f"Waiting for {description} to be {expected}, current: {value} ... ({i})")
            except Exception as e:
                logging(f"Failed to get {description}: {e} ... ({i})")
            time.sleep(self.retry_interval)
        assert False, f"Timed out waiting for {description} to be {expected}"

    def wait_for_volume_engine_current_size(self, volume_name, size_in_bytes):
        self._wait_for_value(f"volume {volume_name} engine status.currentSize",
                             lambda: self.engine.get_engine(volume_name)['status']['currentSize'],
                             size_in_bytes)

    def wait_for_volume_expansion_required(self, volume_name, expected):
        self._wait_for_value(f"volume {volume_name} status.expansionRequired",
                             lambda: self.volume.get(volume_name)['status']['expansionRequired'],
                             expected)

    def wait_for_volume_spec_size(self, volume_name, size_in_bytes):
        self._wait_for_value(f"volume {volume_name} spec.size",
                             lambda: self.get_volume_size(volume_name),
                             size_in_bytes)
