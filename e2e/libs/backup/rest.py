import time
import threading

from backup.base import Base
from backup.crd import CRD

from snapshot import Snapshot as RestSnapshot

from utility.utility import logging
from utility.utility import get_longhorn_client
from utility.utility import get_retry_count_and_interval
import utility.constant as constant

from volume import Rest as RestVolume


class Rest(Base):

    def __init__(self):
        self.volume = RestVolume()
        self.snapshot = RestSnapshot()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def create(self, volume_name, backup_id, wait, snapshot_id=None, backupMode="incremental"):
        if not snapshot_id:
            # create snapshot
            snapshot = self.snapshot.create(volume_name, backup_id)
        else:
            # use existing snapshot
            snapshot = self.snapshot.get(volume_name, snapshot_id)
            if not snapshot:
                raise Exception(f"Snapshot {snapshot_id} not found for volume {volume_name}")

        volume = self.volume.get(volume_name)
        volume.snapshotBackup(name=snapshot.name, backupMode=backupMode)

        def background():
            # after backup request we need to wait for completion of the backup
            # before it can be retrieved from the backup volume
            # since the backup.cfg will only be available after the backup operation
            # has been completed

            # wait for backup progress to reach 100% and no error in the volume backup status
            self.wait_for_backup_completed(volume_name, snapshot.name)

            # try to retrieve the backup from the backup volume
            backup = self.wait_for_snapshot_backup_to_be_created(volume_name, snapshot.name)
            logging(f"Created backup {backup.name} from snapshot {snapshot.name}")

            self.set_backup_id(backup.name, backup_id)
            self.set_data_checksum(backup.name, self.volume.get_last_data_checksum(volume_name))

            return backup

        if wait:
            backup = background()
            for i in range(self.retry_count):
                logging(f"Waiting for volume {volume_name} lastBackup updated to {backup.name} ... ({i})")
                volume = self.volume.get(volume_name)
                if volume.lastBackup == backup.name:
                    break
                time.sleep(self.retry_interval)
            assert volume.lastBackup == backup.name, \
                f"expect volume lastBackup is {backup.name}, but it's {volume.lastBackup}"
            assert volume.lastBackupAt != "", \
                f"expect volume lastBackupAt is not empty, but it's {volume.lastBackupAt}"
        else:
            thread = threading.Thread(target=background)
            thread.start()

    def get(self, backup_id, volume_name):
        backups = self.list(volume_name)
        for backup in backups:
            if self.get_backup_id(backup.name) == backup_id:
                logging(f"Got backup {backup.name} from volume {volume_name} with backup id {backup_id}")
                return backup
            elif backup.name == backup_id:
                logging(f"Got backup {backup.name} from volume {volume_name} directly from backup name {backup_id}")
                return backup
        return None

    def get_latest(self, volume_name):
        backups = self.list(volume_name)
        if len(backups):
            return backups[-1]
        else:
            return None

    def get_from_list(self, backup_list, backup_id):
        for backup in backup_list:
            try:
                if backup['metadata']['annotations']['test.longhorn.io/backup-id'] == backup_id:
                    return backup
            except KeyError as e:
                logging(f"Missing key in backup metadata: {str(e)} for backup {backup['metadata']['name']}")
            except Exception as e:
                logging(f"Unexpected error accessing backup {backup['metadata']['name']}: {str(e)}")
        return None

    def get_by_snapshot(self, volume_name, snapshot_name):
        # the callers already retry, so don't wait for the backup volume here
        # to avoid nested retry loops
        backup_volume = self.get_backup_volume(volume_name, wait=False)
        if backup_volume is None:
            return None
        backups = backup_volume.backupList().data
        for backup in backups:
            if backup.snapshotName == snapshot_name:
                return backup
        return None

    def get_by_name(self, backup_name):
        return CRD().get_by_name(backup_name)

    def wait_for_snapshot_backup_to_be_created(self, volume_name, snapshot_name):
        """
        look for a backup from snapshot on the backupstore
        it's important to note that this can only be used for a completed backup
        since the backup.cfg will only be written once a backup operation has
        been completed successfully
        """
        for i in range(self.retry_count):
            logging(f"Trying to get backup from volume {volume_name} snapshot {snapshot_name} ... ({i})")
            try:
                backup = self.get_by_snapshot(volume_name, snapshot_name)
                if backup:
                    return backup
            except Exception as e:
                logging(f"Failed to find backup from volume {volume_name} snapshot {snapshot_name}: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to find backup from volume {volume_name} snapshot {snapshot_name}"

    def wait_for_snapshot_backup_to_be_deleted(self, volume_name, snapshot_name):
        for i in range(self.retry_count):
            logging(f"Waiting for snapshot {snapshot_name} backup from volume {volume_name} to be deleted ... ({i})")
            try:
                backup = self.get_by_snapshot(volume_name, snapshot_name)
                if not backup:
                    return
            except Exception as e:
                logging(f"Failed to wait for snapshot {snapshot_name} backup from volume {volume_name} to be deleted: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for snapshot {snapshot_name} backup from volume {volume_name} to be deleted"

    def get_backup_volume(self, volume_name, wait=True):
        retry_count = self.retry_count if wait else 1
        for i in range(retry_count):
            backup_volumes = get_longhorn_client().list_backupVolume().data
            for backup_volume in backup_volumes:
                volumeName = getattr(backup_volume, 'volumeName', backup_volume.name)
                if volumeName == volume_name and backup_volume.created != "":
                    return backup_volume
            logging(f"Failed to get backup volume {volume_name} from backup volume list {backup_volumes} ... ({i})")
            time.sleep(self.retry_interval)
        return None

    def wait_for_backup_completed(self, volume_name, snapshot_name):
        completed = False
        for i in range(self.retry_count):
            logging(f"Waiting for backup from volume {volume_name} snapshot {snapshot_name} completed ... ({i})")
            volume = self.volume.get(volume_name)
            for backup in volume.backupStatus:
                if backup.snapshot != snapshot_name:
                    continue
                elif backup.state == "Completed":
                    assert backup.progress == 100 and backup.error == "", f"backup = {backup}"
                    completed = True
                    break
            if completed:
                break
            time.sleep(self.retry_interval)
        assert completed, f"Expected backup from volume {volume_name} snapshot {snapshot_name} completed, but it's {volume}"

    def is_volume_backup_created(self, volume_name):
        volume = self.volume.get(volume_name)
        for backup in volume.backupStatus:
            if backup.state == "Completed":
                logging(f"Backup {backup.id} of volume {volume_name} is created")
                return True
        return False

    def wait_for_volume_backup_created(self, volume_name):
        created = False
        for i in range(self.retry_count):
            logging(f"Waiting for backup of volume {volume_name} to be created ... ({i})")
            volume = self.volume.get(volume_name)
            for backup in volume.backupStatus:
                if backup.state == "Completed":
                    logging(f"Backup {backup.id} of volume {volume_name} is created")
                    created = True
                    break
            if created:
                break
            time.sleep(self.retry_interval)
        assert created, f"Expected backup of volume {volume_name} to be created, but it's {volume}"

    def wait_for_backup_in_progress(self, volume_name):
        in_progress = False
        for i in range(self.retry_count):
            logging(f"Waiting for backup from volume {volume_name} to be in progress ... ({i})")
            volume = self.volume.get(volume_name)
            for backup in volume.backupStatus:
                if backup.state == "InProgress":
                    in_progress = True
                    break
            if in_progress:
                break
            time.sleep(self.retry_interval)
        assert in_progress, f"Expected backup from volume {volume_name} to be in progress, but it's {volume}"

    def wait_for_backup_error(self, volume_name):
        error = False
        for i in range(self.retry_count):
            logging(f"Waiting for backup from volume {volume_name} error ... ({i})")
            volume = self.volume.get(volume_name)
            for backup in volume.backupStatus:
                # when creating a backup from a non-existing snapshot
                # the snapshot field in this backup is empty
                # instead of the non-existing snapshot name
                if not backup.snapshot and backup.state == "Error":
                    error = True
                    break
                else:
                    continue
            if error:
                break
            time.sleep(self.retry_interval)
        assert error, f"Expected backup from volume {volume_name} error, but it's {volume}"

    def wait_for_backup_error_with_message(self, volume_name, expected_error_msg):
        matched = False
        err_msg = ""
        state = ""
        for i in range(self.retry_count):
            logging(f"Waiting for backup from volume {volume_name} error with message ... ({i})")
            volume = self.volume.get(volume_name)
            for backup in volume.backupStatus:
                state = backup.state
                err_msg = backup.error or ""
                if state == "Error" and expected_error_msg in err_msg:
                    matched = True
                    break
                elif state == "Completed":
                    assert False, f"Backup of volume {volume_name} completed without error, expected Error with '{expected_error_msg}'"
            if matched:
                break
            time.sleep(self.retry_interval)
        assert matched, f"Expected backup from volume {volume_name} to fail with '{expected_error_msg}', but state is '{state}' and error is '{err_msg}'"

    def list(self, volume_name):
        if not volume_name:
            backup_volumes = get_longhorn_client().list_backupVolume().data
            backup_list = []
            for backup_volume in backup_volumes:
                backup_list.extend(backup_volume.backupList().data)
            return backup_list
        else:
            backup_volume = self.get_backup_volume(volume_name)
            return backup_volume.backupList().data

    def list_all(self):
        return CRD().list_all()

    def assert_all_backups_before_uninstall_exist(self, backups_before_uninstall):
        synced = False
        for i in range(self.retry_count):
            time.sleep(self.retry_interval)
            try:
                current_backups = self.list_all()
                current_backup_count = len(current_backups)
                original_backup_count = len(backups_before_uninstall)
                assert current_backup_count == original_backup_count, f"current backup count ({current_backup_count}) != original backup count ({original_backup_count})"
                synced = True
                break
            except Exception as e:
                logging(f"Failed to check backups after re-installation: {e}")

        assert synced, f"Failed to sync backups after re-installation"

        target_backup_names = {(backup["metadata"]["name"]) for backup in backups_before_uninstall}
        for backup in current_backups:
            backup_name = backup["metadata"]["name"]
            assert backup_name in target_backup_names, f"Error: Backup {backup_name} not found in {target_backup_names}"

            backup_volume_found = False
            for i in range(self.retry_count):
                # re-fetch the backup CR since status.volumeName may not be
                # populated yet right after the backup CR is synced from the
                # backupstore on a freshly (re)installed Longhorn cluster
                current_backup = self.get_by_name(backup_name)
                volume_name = current_backup.get("status", {}).get("volumeName", "") if current_backup else ""
                if not volume_name:
                    logging(f"Waiting for backup {backup_name} status.volumeName to be populated ... ({i})")
                    time.sleep(self.retry_interval)
                    continue
                if self.get_backup_volume(volume_name) is not None:
                    backup_volume_found = True
                    break
                time.sleep(self.retry_interval)
            assert backup_volume_found, \
                f"Failed to find backup volume for backup {backup_name} after {self.retry_count} retries"

    def delete(self, volume_name, backup_id):
        return CRD().delete(volume_name, backup_id)

    def delete_backup_volume(self, volume_name):
        bvs = get_longhorn_client().list_backupVolume()
        backup_volume_name = None
        for bv in bvs:
            volumeName = getattr(bv, 'volumeName', bv.name)
            if volumeName == volume_name:
                backup_volume_name = bv.name
                get_longhorn_client().delete(bv)
                break
        if backup_volume_name is not None:
            self.wait_for_backup_volume_delete(backup_volume_name)

    def wait_for_backup_volume_delete(self, name):
        retry_count, retry_interval = get_retry_count_and_interval()
        for i in range(retry_count):
            logging(f"Waiting for backup volume {name} to be deleted ... ({i})")
            bvs = get_longhorn_client().list_backupVolume()
            found = False
            for bv in bvs:
                if bv.name == name:
                    found = True
                    break
            if not found:
                break
            time.sleep(retry_interval)
        assert not found

    def restore(self, volume_name, backup_id):
        return NotImplemented

    def check_restored_volume_checksum(self, volume_name, backup_name):
        expected_checksum = self.get_data_checksum(backup_name)
        actual_checksum = self.volume.get_checksum(volume_name)
        logging(f"Checked volume {volume_name}. Expected checksum = {expected_checksum}. Actual checksum = {actual_checksum}")
        if actual_checksum != expected_checksum:
            message = f"Checked volume {volume_name} backup {backup_name} failed. Expected checksum = {expected_checksum}. Actual checksum = {actual_checksum}"
            logging(message)
            time.sleep(self.retry_count)
            assert False, message

    def get_restored_checksum(self, backup_name):
        expected_checksum = self.get_data_checksum(backup_name)
        logging(f"Expected checksum = {expected_checksum}")
        return expected_checksum

    def cleanup_backup_volumes(self):
        backup_volumes = get_longhorn_client().list_backupVolume()

        # we delete the whole backup volume, which skips block gc
        for backup_volume in backup_volumes:
            logging(f"Deleting backup volume {backup_volume.name}")
            get_longhorn_client().delete(backup_volume)
            self.wait_for_backup_volume_delete(backup_volume.name)

        backup_volumes = get_longhorn_client().list_backupVolume()
        assert not backup_volumes.data, f"Failed to cleanup backup volumes, still have backup volumes: {backup_volumes.data}"

    def cleanup_backups(self):
        return CRD().cleanup_backups()
