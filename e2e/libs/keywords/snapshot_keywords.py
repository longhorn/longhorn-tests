from snapshot import Snapshot
from snapshot.crd import CRD

from utility.utility import logging
from utility.utility import get_retry_count_and_interval
from utility.utility import convert_size_to_bytes
import time


class snapshot_keywords:

    def __init__(self):
        self.snapshot = Snapshot()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def create_snapshot(self, volume_name, snapshot_id, waiting=True):
        self.snapshot.create(volume_name, snapshot_id, waiting)

    def create_snapshot_cr(self, volume_name, snapshot_name):
        CRD.create_snapshot_cr(volume_name, snapshot_name)

    def wait_for_snapshot_cr_ready(self, snapshot_name):
        CRD.wait_for_snapshot_cr_ready(snapshot_name)

    def delete_snapshot_cr_by_name(self, snapshot_name):
        CRD.delete_snapshot_cr_by_name(snapshot_name)

    def wait_for_snapshot_cr_deleted(self, snapshot_name):
        CRD.wait_for_snapshot_cr_deleted(snapshot_name)

    def create_snapshots_periodically(self, volume_name, interval, duration):
        return self.snapshot.create_periodically(volume_name, float(interval), float(duration))

    def snapshots_should_exist(self, volume_name, snapshot_names):
        problems = []
        for snapshot_name in snapshot_names:
            cr = self.snapshot.get_snapshot_cr(snapshot_name)
            if cr is None:
                problems.append(f"{snapshot_name}: CR not found")
            elif cr["metadata"].get("deletionTimestamp"):
                problems.append(f"{snapshot_name}: CR is being deleted since {cr['metadata']['deletionTimestamp']}")

            snapshot = self.snapshot.get_snapshot_by_name(volume_name, snapshot_name)
            if snapshot is None:
                problems.append(f"{snapshot_name}: not in the snapshot list")
            elif snapshot.removed:
                problems.append(f"{snapshot_name}: marked as removed in the snapshot list")
        assert not problems, f"Expecting volume {volume_name} snapshots to exist, but: {problems}"

    def delete_snapshot(self, volume_name, snapshot_id):
        self.snapshot.delete(volume_name, snapshot_id)

    def delete_snapshot_by_name(self, volume_name, snapshot_name):
        self.snapshot.delete_by_name(volume_name, snapshot_name)

    def delete_snapshot_cr(self, volume_name, snapshot_id):
        self.snapshot.delete_cr(volume_name, snapshot_id)

    def revert_snapshot(self, volume_name, snapshot_id):
        self.snapshot.revert(volume_name, snapshot_id)

    def purge_snapshot(self, volume_name, wait=True):
        self.snapshot.purge(volume_name, wait)

    def wait_for_snapshot_purge_completed(self, volume_name):
        self.snapshot.wait_for_snapshot_purge_completed(volume_name)

    def wait_for_snapshot_purge_start(self, volume_name):
        self.snapshot.wait_for_snapshot_purge_start(volume_name)

    def is_parent_of(self, volume_name, parent_id, child_id):
        self.snapshot.is_parent_of(volume_name, parent_id, child_id)

    def is_parent_of_volume_head(self, volume_name, parent_id):
        self.snapshot.is_parent_of_volume_head(volume_name, parent_id)

    def is_marked_as_removed(self, volume_name, snapshot_id):
        self.snapshot.is_marked_as_removed(volume_name, snapshot_id)

    def wait_for_snapshot_to_be_not_existing(self, volume_name, snapshot_id):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} snapshot {snapshot_id} to not exist ... ({i})")
            if not self.snapshot.is_existing(volume_name, snapshot_id):
                return
            time.sleep(self.retry_interval)
        assert False, f"Timed out waiting for volume {volume_name} snapshot {snapshot_id} to not exist"

    def is_not_marked_as_removed(self, volume_name, snapshot_id):
        self.snapshot.is_not_marked_as_removed(volume_name, snapshot_id)

    def is_not_existing(self, volume_name, snapshot_id):
        if self.snapshot.is_existing(volume_name, snapshot_id):
            logging(f"Expecting volume {volume_name} snapshot {snapshot_id} to not exist, but it still exists")
            time.sleep(self.retry_count)
            assert False, f"Expecting volume {volume_name} snapshot {snapshot_id} to not exist, but it still exists"

    def is_existing(self, volume_name, snapshot_id):
        if not self.snapshot.is_existing(volume_name, snapshot_id):
            logging(f"Expecting volume {volume_name} snapshot {snapshot_id} to exist, but it doesn't")
            time.sleep(self.retry_count)
            assert False, f"Expecting volume {volume_name} snapshot {snapshot_id} to exist, but it doesn't"

    def get_checksum(self, volume_name, snapshot_id):
        return self.snapshot.get_checksum(volume_name, snapshot_id)

    def wait_for_snapshot_checksum_to_be_created(self, volume_name, snapshot_id):
        return self.snapshot.wait_for_snapshot_checksum_to_be_created(volume_name, snapshot_id)

    def get_snapshot_by_name(self, volume_name, snapshot_name):
        return self.snapshot.get_snapshot_by_name(volume_name, snapshot_name)

    def wait_for_snapshot_to_be_created(self, volume_name, snapshot_name):
        return self.snapshot.wait_for_snapshot_to_be_created(volume_name, snapshot_name)

    def wait_for_snapshot_to_be_deleted(self, volume_name, snapshot_name):
        return self.snapshot.wait_for_snapshot_to_be_deleted(volume_name, snapshot_name)

    def snapshot_size_should_be_greater_than(self, volume_name, snapshot_id, size):
        size = convert_size_to_bytes(size)
        for i in range(self.retry_count):
            snap = self.snapshot.get(volume_name, snapshot_id)
            logging(f"Volume {volume_name} snapshot {snapshot_id} size {snap.size} should be greater than {size} ... ({i})")
            if int(snap.size) > size:
                return
            time.sleep(self.retry_interval)
        assert False, f"Volume {volume_name} snapshot {snapshot_id} size {snap.size} should be greater than {size}"

    def snapshot_size_should_be_less_than(self, volume_name, snapshot_id, size):
        size = convert_size_to_bytes(size)
        for i in range(self.retry_count):
            snap = self.snapshot.get(volume_name, snapshot_id)
            logging(f"Volume {volume_name} snapshot {snapshot_id} size {snap.size} should be less than {size} ... ({i})")
            if int(snap.size) < size:
                return
            time.sleep(self.retry_interval)
        assert False, f"Volume {volume_name} snapshot {snapshot_id} size {snap.size} should be less than {size}"

    def volume_head_size_should_be_greater_than(self, volume_name, size):
        size = convert_size_to_bytes(size)
        for i in range(self.retry_count):
            volume_head = self.snapshot.get_volume_head(volume_name)
            logging(f"Volume {volume_name} head size {volume_head.size} should be greater than {size} ... ({i})")
            if int(volume_head.size) > size:
                return
            time.sleep(self.retry_interval)
        assert False, f"Volume {volume_name} head size {volume_head.size} should be greater than {size}"

    def volume_head_size_should_be_less_than(self, volume_name, size):
        size = convert_size_to_bytes(size)
        for i in range(self.retry_count):
            volume_head = self.snapshot.get_volume_head(volume_name)
            logging(f"Volume {volume_name} head size {volume_head.size} should be less than {size} ... ({i})")
            if int(volume_head.size) < size:
                return
            time.sleep(self.retry_interval)
        assert False, f"Volume {volume_name} head size {volume_head.size} should be less than {size}"

    def wait_for_snapshot_ready(self, volume_name, snapshot_id):
        for i in range(self.retry_count):
            logging(f"Waiting for volume {volume_name} snapshot {snapshot_id} to be ready ... ({i})")
            try:
                snapshot = self.snapshot.get(volume_name, snapshot_id)
                if snapshot and not snapshot.removed:
                    logging(f"Volume {volume_name} snapshot {snapshot_id} is ready")
                    return
            except Exception as e:
                logging(f"Failed to get volume {volume_name} snapshot {snapshot_id}: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Timed out waiting for volume {volume_name} snapshot {snapshot_id} to be ready"

    def get_snapshot_name(self, volume_name, snapshot_id=None):
        if snapshot_id is None:
            # return the first non-volume-head snapshot
            for snapshot in self.snapshot.list(volume_name):
                if snapshot.name != "volume-head":
                    return snapshot.name
            assert False, f"No non-volume-head snapshot found in volume {volume_name}"
        snapshot = self.snapshot.get(volume_name, snapshot_id)
        assert snapshot is not None, f"Snapshot {snapshot_id} not found in volume {volume_name}"
        logging(f"Got snapshot name {snapshot.name} for snapshot {snapshot_id} of volume {volume_name}")
        return snapshot.name

    def wait_for_volume_system_generated_snapshot_count(self, volume_name, count):
        count = int(count)
        system_snapshots = []
        for i in range(self.retry_count):
            snapshots = self.snapshot.list(volume_name)
            system_snapshots = [s for s in snapshots
                                if not s.usercreated and s.name != "volume-head"]
            logging(f"Waiting for volume {volume_name} to have {count} system-generated snapshots, "
                    f"currently {len(system_snapshots)} ... ({i})")
            if len(system_snapshots) == count:
                return
            time.sleep(self.retry_interval)
        assert False, (f"Timed out waiting for volume {volume_name} to have {count} "
                       f"system-generated snapshots; got {len(system_snapshots)}")
<<<<<<< HEAD
=======

    def wait_for_volume_active_snapshot_count_with_prefix(self, volume_name, prefix, count):
        count = int(count)
        matched = []
        for i in range(self.retry_count):
            matched = [s.name for s in self.snapshot.list(volume_name)
                       if s.name.startswith(prefix) and not s.removed]
            logging(f"Waiting for volume {volume_name} to have {count} active snapshots "
                    f"with prefix {prefix}, currently {matched} ... ({i})")
            if len(matched) == count:
                return
            time.sleep(self.retry_interval)
        assert False, (f"Timed out waiting for volume {volume_name} to have {count} active "
                       f"snapshots with prefix {prefix}; got {matched}")

    def wait_for_volume_system_generated_snapshot_cr_count(self, volume_name, count):
        """Count the system-generated snapshots by the snapshot CRs, so it also works for a detached volume
        (listing snapshots through the volume API requires the volume to be attached)."""
        count = int(count)
        system_snapshots = []
        for i in range(self.retry_count):
            system_snapshots = [s["metadata"]["name"] for s in self.snapshot.list_cr(volume_name)
                                if not s.get("status", {}).get("userCreated")]
            logging(f"Waiting for volume {volume_name} to have {count} system-generated snapshot CRs, "
                    f"currently {len(system_snapshots)} {system_snapshots} ... ({i})")
            if len(system_snapshots) == count:
                return
            time.sleep(self.retry_interval)
        assert False, (f"Timed out waiting for volume {volume_name} to have {count} "
                       f"system-generated snapshot CRs; got {len(system_snapshots)} {system_snapshots}")
>>>>>>> 580398d (test(robot): add test cases Test Snapshot Cleanup Recurring Job With Detached Volume and Test Filesystem Trim Recurring Job With Detached Volume)
