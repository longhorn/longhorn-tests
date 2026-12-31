import time

from backup import Backup

from utility.utility import logging
from utility.utility import get_backupstore
from utility.utility import get_retry_count_and_interval


class backup_keywords:

    def __init__(self):
        self.backup = Backup()

    def create_backup(self, volume_name, backup_id, wait=True, snapshot_id=None, backupMode="incremental"):
        self.backup.create(volume_name, backup_id, wait, snapshot_id, backupMode)

    def create_backup_should_fail(self, volume_name, backup_id, snapshot_id=None, backupMode="incremental"):
        failed = False
        try:
            self.backup.create(volume_name, backup_id, wait=True, snapshot_id=snapshot_id, backupMode=backupMode)
        except Exception as e:
            logging(f"Backup creation failed as expected: {e}")
            failed = True
        assert failed, f"Expected backup creation for volume {volume_name} to fail, but it succeeded"

    def assert_backup_encryption_secret(self, volume_name, backup_id, expected_secret):
        self.backup.assert_backup_encryption_secret(backup_id, volume_name, expected_secret)

    def assert_latest_backup_encryption_secret(self, volume_name, expected_secret):
        backup = self.backup.get_latest(volume_name)
        assert backup, f"No backup found for volume {volume_name}"
        actual_secret = getattr(backup, "backupEncryptionSecret", None)
        crd = self.backup.get_by_name(backup.name)
        if crd and "status" in crd:
            actual_secret = crd["status"].get("backupEncryptionSecret", actual_secret)
        actual_norm = actual_secret if actual_secret else None
        expected_norm = expected_secret if expected_secret else None
        assert actual_norm == expected_norm, f"Expected latest backup encryption secret '{expected_secret}', but got '{actual_secret}'"

    def verify_no_error(self, volume_name):
        self.backup.verify_no_error(volume_name)

    def verify_errors(self, volume_name):
        self.backup.verify_errors(volume_name)

    def verify_backup_count(self, volume_name, expected_backup_count):
        self.backup.verify_backup_count(volume_name, expected_backup_count)

    def wait_for_snapshot_backup_to_be_created(self, volume_name, snapshot_name):
        return self.backup.wait_for_snapshot_backup_to_be_created(volume_name, snapshot_name)

    def wait_for_snapshot_backup_to_be_deleted(self, volume_name, snapshot_name):
        return self.backup.wait_for_snapshot_backup_to_be_deleted(volume_name, snapshot_name)

    def wait_for_backup_ready(self, backup_name):
        return self.backup.wait_for_backup_ready(backup_name)

    def is_volume_backup_created(self, volume_name):
        return self.backup.is_volume_backup_created(volume_name)

    def wait_for_volume_backup_created(self, volume_name):
        self.backup.wait_for_volume_backup_created(volume_name)

    def wait_for_backup_in_progress(self, volume_name):
        return self.backup.wait_for_backup_in_progress(volume_name)

    def get_backup_name(self, backup_id, volume_name=None):
        return self.backup.get(backup_id, volume_name).name

    def get_backup_url(self, backup_id, volume_name=None):
        return self.backup.get_backup_url(backup_id, volume_name)

    def get_latest_backup_url(self, volume_name):
        return self.backup.get_latest_backup_url(volume_name)

    def get_backup_url_from_backup_list(self, backup_list, backup_id):
        backup = self.backup.get_from_list(backup_list, backup_id)
        return backup["status"]["url"]

    def get_backup_data_from_backup_list(self, backup_list, backup_id):
        backup = self.backup.get_from_list(backup_list, backup_id)
        return backup['metadata']['annotations']["test.longhorn.io/data-checksum"]

    def get_backup_name_from_backup_list(self, backup_list, backup_id):
        backup = self.backup.get_from_list(backup_list, backup_id)
        return backup['metadata']['name']

    def delete_backup_volume(self, volume_name):
        return self.backup.delete_backup_volume(volume_name)

    def delete_backup(self, volume_name, backup_id):
        return self.backup.delete(volume_name, backup_id)

    def check_restored_volume_checksum(self, volume_name, backup_name):
        logging(f"Checking restored volume {volume_name} data is backup {backup_name}")
        self.backup.check_restored_volume_checksum(volume_name, backup_name)

    def get_restored_checksum(self, backup_name):
        return self.backup.get_restored_checksum(backup_name)

    def cleanup_backups(self):
        if get_backupstore():
            self.backup.cleanup_backup_volumes()
            self.backup.cleanup_backups()

    def list_all_backups(self):
        all_backups = self.backup.list_all()
        return all_backups

    def wait_for_backup_count(self, expected_backup_count):
        self.backup.wait_for_backup_count(expected_backup_count)

    def wait_for_backup_to_exist_in_backup_list(self, backup_id, volume_name):
        retry_count, retry_interval = get_retry_count_and_interval()
        for i in range(retry_count):
            logging(f"Waiting for backup {backup_id} of volume {volume_name} to exist in backup list ... ({i})")
            backup = self.backup.get(backup_id, volume_name)
            if backup:
                return
            time.sleep(retry_interval)
        assert False, f"Failed to wait for backup {backup_id} of volume {volume_name} to exist in backup list"

    def assert_all_backups_before_uninstall_exist(self, backups_before_uninstall):
        self.backup.assert_all_backups_before_uninstall_exist(backups_before_uninstall)

    def check_snapshot_exists_for_backup(self, volume_name, backup_id, exists=True):
        self.backup.check_snapshot_exists_for_backup(volume_name, backup_id, exists)
