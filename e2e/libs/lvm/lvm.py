import json
import time

from node import Node
import utility.constant as constant
from utility.utility import get_retry_count_and_interval
from utility.utility import logging
from utility.utility import pod_exec
from workload.pod import list_pods


class LVM:
    """The LVM objects behind the lvm type disks of the local data engine: a disk
    is a volume group whose UUID is the disk UUID, and a replica is a logical
    volume with the name of the replica."""

    VG_TAG = "longhorn-local-data-engine"
    THIN_POOL_NAME = "longhorn-thin-pool"

    # The options the local instance manager runs its own LVM commands with.
    OPTIONS = (
        "--devicesfile longhorn.devices --config '"
        'devices { external_device_info_source = "none" } '
        "activation { udev_sync = 0 udev_rules = 0 monitoring = 0 } "
        'global { locking_dir = "/host/run/lock/lvm" }\''
    )

    def __init__(self):
        self.node = Node()
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def _exec(self, node_name, command):
        exit_code_prefix = "EXIT_CODE:"
        # not get_instance_manager_pod_on_node, whose own retries would multiply with those of _wait_for
        pods = list_pods(
            constant.LONGHORN_NAMESPACE,
            f"longhorn.io/component=instance-manager,longhorn.io/data-engine=local,longhorn.io/node={node_name}")
        pod_names = [pod.metadata.name for pod in pods if pod.status.phase == "Running"]
        assert pod_names, f"No running local instance manager pod on node {node_name}"
        output = pod_exec(pod_names[0], constant.LONGHORN_NAMESPACE, f"{command}; echo {exit_code_prefix}$?")
        result, _, exit_code = output.rpartition(exit_code_prefix)
        assert exit_code.strip() == "0", f"Failed to run {command} on node {node_name}: {output}"
        return result

    def _report(self, node_name, command, fields, args):
        output = self._exec(node_name, f"{command} {self.OPTIONS} --reportformat json --units b --nosuffix -o {fields} {args}")
        # stderr is mixed into the output, so skip whatever surrounds the report
        report, _ = json.JSONDecoder().raw_decode(output[output.index("{"):])
        return next(iter(report["report"][0].values()))

    def _wait_for(self, description, condition):
        error = None
        for i in range(self.retry_count):
            logging(f"Waiting for {description} ... ({i})")
            try:
                error = None
                if condition():
                    return
            except Exception as e:
                error = e
                logging(f"Waiting for {description} error: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for {description}, last error: {error}"

    def _list_logical_volumes(self, node_name, disk_name, fields):
        disk_uuid = self.node.get_disk_uuid(node_name, disk_name)
        return self._report(node_name, "lvs", fields, f"--select vg_uuid={disk_uuid}")

    def get_logical_volumes(self, node_name, disk_name):
        rows = self._list_logical_volumes(
            node_name, disk_name, "vg_name,lv_name,lv_size,lv_active,lv_attr,pool_lv")
        return {row["lv_name"]: row for row in rows}

    def wait_for_volume_group(self, node_name, disk_name, disk_path):
        """Wait until the devices of the disk path, and no others, form the volume group of the disk."""
        devices = disk_path.split(";")

        def is_formed():
            disk_uuid = self.node.get_disk_uuid(node_name, disk_name)
            pvs = self._report(node_name, "pvs", "vg_uuid,vg_tags,pv_count", " ".join(devices))
            return len(pvs) == len(devices) and all(
                pv["vg_uuid"] == disk_uuid
                and self.VG_TAG in pv["vg_tags"].split(",")
                and int(pv["pv_count"]) == len(devices)
                for pv in pvs
            )

        self._wait_for(f"volume group of disk {disk_name} on node {node_name} over {devices}", is_formed)

    def wait_for_logical_volume_state(self, node_name, disk_name, lv_name, state):
        assert state in ("present", "absent", "active", "inactive"), f"Unknown logical volume state {state}"

        def is_in_state():
            lv = self.get_logical_volumes(node_name, disk_name).get(lv_name)
            if state == "absent":
                return lv is None
            if lv is None:
                return False
            return state == "present" or (lv["lv_active"] == "active") == (state == "active")

        self._wait_for(f"logical volume {lv_name} of disk {disk_name} on node {node_name} to be {state}", is_in_state)

    def wait_for_logical_volume_size(self, node_name, disk_name, lv_name, expected_size):
        self._wait_for(
            f"logical volume {lv_name} of disk {disk_name} on node {node_name} to reach {expected_size} bytes",
            lambda: int(self.get_logical_volumes(node_name, disk_name)[lv_name]["lv_size"]) >= int(expected_size))

    def check_logical_volume_provisioning_mode(self, node_name, disk_name, lv_name, mode):
        lvs = self.get_logical_volumes(node_name, disk_name)
        lv = lvs[lv_name]
        pool = lvs.get(self.THIN_POOL_NAME)
        if mode == "thin":
            # lv_attr: the 1st character is the volume type, the 8th tells newly allocated blocks are zeroed
            matched = lv["pool_lv"] == self.THIN_POOL_NAME and pool["lv_attr"][0] == "t" and pool["lv_attr"][7] == "z"
        else:
            matched = not lv["pool_lv"] and pool is None
        assert matched, f"Logical volume {lv_name} of disk {disk_name} on node {node_name} is not {mode} provisioned: {lvs}"

    def check_logical_volume_spans_devices(self, node_name, disk_name, lv_name, device_count):
        rows = self._list_logical_volumes(node_name, disk_name, "lv_name,devices")
        # one row per segment, each naming its device as "/dev/sdb(0)"
        devices = {row["devices"].split("(")[0] for row in rows if row["lv_name"] == lv_name}
        assert len(devices) == int(device_count), \
            f"Logical volume {lv_name} of disk {disk_name} on node {node_name} is on {devices}, expected {device_count} devices"

    def deactivate_thin_pool(self, node_name, disk_name):
        """Leave the thin pool as a node reboot does. All thin volumes in it must already be inactive."""
        pool = self.get_logical_volumes(node_name, disk_name)[self.THIN_POOL_NAME]
        self._exec(node_name, f"lvchange {self.OPTIONS} -an {pool['vg_name']}/{self.THIN_POOL_NAME}")
