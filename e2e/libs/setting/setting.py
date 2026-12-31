import os
import time
import json

from robot.libraries.BuiltIn import BuiltIn

from utility.utility import get_longhorn_client
from utility.utility import get_retry_count_and_interval
from utility.utility import logging
from utility.utility import is_json_object
from utility.utility import subprocess_exec_cmd
from utility.constant import DEFAULT_BACKUPSTORE
import utility.constant as constant


class Setting:

    SETTING_BACKUP_TARGET = "backup-target"
    SETTING_BACKUP_TARGET_CREDENTIAL_SECRET = "backup-target-credential-secret"
    SETTING_BACKUPSTORE_POLL_INTERVAL = "backupstore-poll-interval"

    SETTING_BACKUP_TARGET_NOT_SUPPORTED = \
        f"setting {SETTING_BACKUP_TARGET} is not supported"
    SETTING_BACKUP_TARGET_CREDENTIAL_SECRET_NOT_SUPPORTED = \
        f"setting {SETTING_BACKUP_TARGET_CREDENTIAL_SECRET} is not supported"
    SETTING_SETTING_BACKUPSTORE_POLL_INTERVAL_NOT_SUPPORTED = \
        f"setting {SETTING_BACKUPSTORE_POLL_INTERVAL} is not supported"

    def __init__(self):
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def _update_setting(self, key, value):
        value = value.replace('"', '\\"')
        cmd = f"kubectl patch settings.longhorn.io {key} -n {constant.LONGHORN_NAMESPACE} --type merge -p '{{\"value\": \"{value}\"}}'"
        res = subprocess_exec_cmd(cmd)
        if f"setting.longhorn.io/{key} patched" not in res:
            raise Exception(f"Failed to update setting {key} to {value}, command output: {res}")

    def update_setting(self, key, value, retry=True):
        longhorn_version = get_longhorn_client().by_id_setting('current-longhorn-version').value
        version_doesnt_support_consolidated_settings = ['v1.7', 'v1.8', 'v1.9']
        if any(_version in longhorn_version for _version in version_doesnt_support_consolidated_settings):
            try:
                value = next(iter(is_json_object(value).values()))
            except Exception as e:
                pass

        logging(f"Trying to update setting {key} to {value} ...")

        if retry:
            for i in range(self.retry_count):
                logging(f"Trying to update setting {key} to {value} ... ({i})")
                try:
                    self._update_setting(key, value)
                    break
                except Exception as e:
                    logging(f"Failed to update setting {key} to {value}: {e}")
                time.sleep(self.retry_interval)
            updated_setting = self.get_setting(key)
            try:
                updated_setting = is_json_object(updated_setting)
                try:
                    value = is_json_object(value)
                    # Longhorn adds a missing local key to the settings that support the local data engine.
                    if "local" in updated_setting:
                        value.setdefault("local", updated_setting["local"])
                    assert updated_setting == value, f"Failed to update setting {key} to {value}, current value is {updated_setting}"
                except ValueError:
                    assert all(v == value for v in updated_setting.values()), f"Failed to update setting {key} to {value}, current value is {updated_setting}"
            except ValueError:
                assert updated_setting == value, f"Failed to update setting {key} to {value}, current value is {updated_setting}"
        else:
            self._update_setting(key, value)

    def get_setting(self, key):
        cmd = f"kubectl get settings {key} -n {constant.LONGHORN_NAMESPACE} -o jsonpath='{{.value}}'"
        res = subprocess_exec_cmd(cmd)
        logging(f"Getting setting {key} value {res}")
        return res

    def reset_settings(self, data_engine="v1"):
        client = get_longhorn_client()
        for setting in client.list_setting():
            setting_name = setting.name
            setting_default_value = setting.definition.default
            setting_readonly = setting.definition.readOnly

            # We don't provide the setup for the storage network, hence there is no
            # default value. We need to skip here to avoid test failure when
            # resetting this to an empty default value.
            if setting_name == "storage-network":
                continue
            # The test CI deploys Longhorn with the setting value longhorn-critical
            # for the setting priority-class. Don't reset it to empty (which is
            # the default value defined in longhorn-manager code) because this will
            # restart Longhorn managed components and fail the test cases.
            # https://github.com/longhorn/longhorn/issues/7413#issuecomment-1881707958
            if setting.name == "priority-class":
                continue

            # The version of the support bundle kit will be specified by a command
            # option when starting the manager. And setting requires a value.
            #
            # Longhorn has a default version for each release provided to the
            # manager when starting. Meaning this setting doesn't have a default
            # value.
            #
            # The design grants the ability to update later by cases for
            # troubleshooting purposes. Meaning this setting is editable.
            #
            # So we need to skip here to avoid test failure when resetting this to
            # an empty default value.
            if setting_name == "support-bundle-manager-image":
                continue

            if setting_name == "registry-secret":
                continue

            if data_engine == "v2" and setting_name == "v2-data-engine":
                try:
                    s = client.by_id_setting(setting_name)
                    client.update(s, value="true")
                    logging(f"Set {setting_name} to true because data_engine is v2")
                except Exception as e:
                    logging(f"Failed to set {setting_name} to true: {e}")
                continue

            if data_engine == "v2" and setting_name == "data-engine-interrupt-mode-enabled":
                if os.environ.get("RUN_V2_INTERRUPT_MODE", "false") == "true":
                    try:
                        s = client.by_id_setting(setting_name)
                        client.update(s, value='{"v2":"true"}')
                        logging(f"Set {setting_name} to {{\"v2\":\"true\"}} because RUN_V2_INTERRUPT_MODE is true")
                    except Exception as e:
                        logging(f"Failed to set {setting_name}: {e}")
                    continue

            # Optionally override the v2 value of the following settings with the
            # robot variable passed by -v, other keys are kept as default.
            if data_engine == "v2":
                custom_v2_value = None
                if setting_name == "default-nvme-tcp-nr-io-queues":
                    custom_v2_value = BuiltIn().get_variable_value("${V2_NVME_TCP_NR_IO_QUEUES}", None)
                elif setting_name == "data-engine-cpu-mask":
                    custom_v2_value = BuiltIn().get_variable_value("${V2_DATA_ENGINE_CPU_MASK}", None)
                elif setting_name == "guaranteed-instance-manager-cpu":
                    custom_v2_value = BuiltIn().get_variable_value("${V2_GUARANTEED_INSTANCE_MANAGER_CPU}", None)
                if custom_v2_value not in (None, ""):
                    setting_values = json.loads(setting_default_value)
                    setting_values["v2"] = str(custom_v2_value)
                    setting_default_value = json.dumps(setting_values)

            s = client.by_id_setting(setting_name)
            if s.value != setting_default_value and not setting_readonly:
                for i in range(self.retry_count):
                    logging(f"Try to reset {setting_name} to {setting_default_value} ... ({i})")
                    try:
                        client.update(s, value=setting_default_value)
                        break
                    except Exception as e:
                        logging(f"Failed to reset {setting_name} to {setting_default_value}: {e}")
                    time.sleep(self.retry_interval)
