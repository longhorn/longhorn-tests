from system_backup.base import Base
from system_backup.crd import CRD
from system_backup.rest import Rest
from strategy import LonghornOperationStrategy

class SystemBackup(Base):

    _strategy = LonghornOperationStrategy.REST

    def __init__(self):
        if self._strategy == LonghornOperationStrategy.CRD:
            self.system_backup = CRD()
        else:
            self.system_backup = Rest()

    def create(self, backup_name, backup_policy, wait=True):
        return self.system_backup.create(backup_name, backup_policy, wait)

    def restore(self, backup_name, wait=True):
        return self.system_backup.restore(backup_name, wait=wait)

    def wait_for_system_restore_completed(self, restore_name):
        self.system_backup.wait_for_system_restore_completed(restore_name)

    def delete_system_backup(self, backup_name):
        return self.system_backup.delete_system_backup(backup_name)

    def wait_for_system_backup_ready(self, backup_name):
        return self.system_backup.wait_for_system_backup_ready(backup_name)

    def cleanup_system_backups(self):
        return self.system_backup.cleanup_system_backups()

    def cleanup_system_restores(self):
        return self.system_backup.cleanup_system_restores()

    def set_system_backup_status(self, backup_name, status):
        return self.system_backup.set_system_backup_status(backup_name, status)

    def check_system_backup_created_at_empty(self, backup_name):
        self.system_backup.check_system_backup_created_at_empty(backup_name)

    def wait_for_system_backup_deleted(self, backup_name):
        self.system_backup.wait_for_system_backup_deleted(backup_name)
