import os
import time
import json

from kubernetes import client as k8s_client
from kubernetes.client.rest import ApiException

from utility.utility import get_longhorn_client
from utility.utility import get_retry_count_and_interval
from utility.utility import logging
from utility.utility import is_json_object
from utility.utility import subprocess_exec_cmd
from utility.constant import DEFAULT_BACKUPSTORE
import utility.constant as constant


class Setting:

    CR_GROUP = "longhorn.io"
    CR_VERSION = "v1beta2"
    CR_PLURAL = "settings"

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
        # Node group overrides live in the Setting CR, not in the value the
        # Longhorn API resets below, so drop them first. Otherwise a stale
        # override would keep applying node-specific values after the test.
        self.clear_all_setting_node_group_overrides()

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

    def _get_setting_cr(self, key):
        api = k8s_client.CustomObjectsApi()
        return api.get_namespaced_custom_object(
            group=self.CR_GROUP,
            version=self.CR_VERSION,
            namespace=constant.LONGHORN_NAMESPACE,
            plural=self.CR_PLURAL,
            name=key,
        )

    def _patch_setting_cr(self, key, body):
        """Merge-patch the Setting CR through the Kubernetes API.

        Unlike the kubectl based _update_setting, this raises the raw
        ApiException (e.g. the webhook denial) so callers can assert on it.
        """
        api = k8s_client.CustomObjectsApi()
        logging(f"Patching setting {key} with {json.dumps(body)}")
        return api.patch_namespaced_custom_object(
            group=self.CR_GROUP,
            version=self.CR_VERSION,
            namespace=constant.LONGHORN_NAMESPACE,
            plural=self.CR_PLURAL,
            name=key,
            body=body,
        )

    def update_setting_with_node_group_overrides(self, key, value, overrides):
        """Set value and nodeGroupOverrides of a setting in one patch.

        value may be None to keep the current value. overrides is a dict of
        group name to override value; None or an empty dict removes the
        nodeGroupOverrides field.
        """
        body = {}
        if value is not None:
            body["value"] = value
        if overrides:
            body["nodeGroupOverrides"] = dict(overrides)
        else:
            body["nodeGroupOverrides"] = None
        self._patch_setting_cr(key, body)

        cr = self._get_setting_cr(key)
        if value is not None:
            assert self._is_same_setting_value(cr.get("value"), value), \
                f"Failed to update setting {key} value to {value}, current CR is {cr}"
        current_overrides = cr.get("nodeGroupOverrides") or {}
        expected_overrides = overrides or {}
        assert current_overrides.keys() == expected_overrides.keys() and all(
            self._is_same_setting_value(current_overrides[group], expected_overrides[group])
            for group in expected_overrides), \
            f"Failed to update setting {key} node group overrides to {overrides}, current CR is {cr}"

    @staticmethod
    def _is_same_setting_value(actual, expected):
        # The webhook mutator normalizes JSON values (compact form, sorted
        # keys), so compare JSON objects structurally and fall back to a
        # plain string comparison for everything else.
        if actual == expected:
            return True
        try:
            return is_json_object(actual) == is_json_object(expected)
        except (ValueError, TypeError):
            return False

    def set_setting_node_group_override(self, key, group, override, value=None):
        overrides = self.get_setting_node_group_overrides(key)
        overrides[group] = override
        self.update_setting_with_node_group_overrides(key, value, overrides)

    def clear_setting_node_group_overrides(self, key):
        logging(f"Clearing node group overrides of setting {key}")
        self.update_setting_with_node_group_overrides(key, None, None)

    def get_setting_node_group_overrides(self, key):
        overrides = self._get_setting_cr(key).get("nodeGroupOverrides") or {}
        logging(f"Getting setting {key} node group overrides {overrides}")
        return dict(overrides)

    def clear_all_setting_node_group_overrides(self):
        api = k8s_client.CustomObjectsApi()
        try:
            settings = api.list_namespaced_custom_object(
                group=self.CR_GROUP,
                version=self.CR_VERSION,
                namespace=constant.LONGHORN_NAMESPACE,
                plural=self.CR_PLURAL,
            ).get("items", [])
        except ApiException as e:
            logging(f"Failed to list settings to clear node group overrides: {e}")
            return

        for setting in settings:
            if not setting.get("nodeGroupOverrides"):
                continue
            name = setting["metadata"]["name"]
            for i in range(self.retry_count):
                logging(f"Try to clear node group overrides of setting {name} ... ({i})")
                try:
                    self._patch_setting_cr(name, {"nodeGroupOverrides": None})
                    break
                except Exception as e:
                    logging(f"Failed to clear node group overrides of setting {name}: {e}")
                time.sleep(self.retry_interval)

    def is_setting_applied(self, key):
        cr = self._get_setting_cr(key)
        return bool((cr.get("status") or {}).get("applied", False))

    def wait_for_setting_applied(self, key):
        for i in range(self.retry_count):
            logging(f"Waiting for setting {key} to be applied ... ({i})")
            try:
                if self.is_setting_applied(key):
                    return
            except Exception as e:
                logging(f"Failed to get setting {key} applied status: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Setting {key} is not applied after {self.retry_count} retries"
