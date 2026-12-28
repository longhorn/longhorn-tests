from utility.constant import BLOCK_PVC_VOLUME_DEVICE_PATH
from utility.utility import logging, get_retry_count_and_interval, pod_exec
from node_exec import NodeExec
from replica import Replica
from workload.pod import wait_for_pod_status

from kubernetes import client
from kubernetes.stream import stream

import json
import re
import time

LOOP_BACKING_FILE_DIR = "/var/lib/longhorn-tests"

# Matches the timing portion of dd's stderr report. Handles both:
# - GNU coreutils dd: "65536 bytes (66 kB, 64 KiB) copied, 0.000123456 s, 531 MB/s"
# - BusyBox dd (common in minimal container images): "65536 bytes (64.0KB) copied, 0.000038 seconds, 1.6GB/s"
DD_COPIED_TIME_PATTERN = re.compile(r"copied,\s*([\d.]+)\s*s(?:econds)?,")


class io_keywords:

    def start_fsync_writer(self, pod_name, namespace="default"):
        """
        Start a background loop *inside the pod* that repeatedly fsync-writes a
        small block and appends dd's timing report to a log file, so we only
        need quick pod exec calls to start/stop it - no local subprocess pipe
        needs to be kept open or drained by a background thread.
        """
        wait_for_pod_status(pod_name, "Running", namespace=namespace)

        retry_count, retry_interval = get_retry_count_and_interval()

        write_cmd = [
            '/bin/sh',
            '-c',
            "mkdir -p /data; rm -f /data/fsync_log; "
            "while true; do "
            "dd if=/dev/zero of=/data/io_scratch bs=64k count=1 conv=fsync 2>>/data/fsync_log; "
            "done > /dev/null 2> /dev/null &"
        ]

        for _ in range(retry_count):
            try:
                api = client.CoreV1Api()
                logging(f"Creating process to keep fsync-writing data in pod {pod_name}")
                res = stream(
                    api.connect_get_namespaced_pod_exec, pod_name, namespace,
                    command=write_cmd, stderr=True, stdin=False, stdout=True,
                    tty=False)
                assert res == "", f"Failed to create fsync writer process in pod {pod_name}"
                return
            except Exception as e:
                logging(f"Starting fsync writer in pod {pod_name} failed with error: {e}")
                time.sleep(retry_interval)

        assert False, f"Failed to start fsync writer on pod {pod_name}"

    def get_max_fsync_latency(self, pod_name, namespace="default"):
        """
        Stop the fsync writer on pod_name and return its maximum observed latency.
        """
        wait_for_pod_status(pod_name, "Running", namespace=namespace)

        retry_count, retry_interval = get_retry_count_and_interval()

        # A single pkill matches both the outer while-loop shell and its dd
        # child, since both process command lines contain "of=/data/io_scratch".
        stop_cmd = [
            '/bin/sh',
            '-c',
            "pkill -f 'of=/data/io_scratch' || true"
        ]

        for _ in range(retry_count):
            try:
                api = client.CoreV1Api()
                logging(f"Stopping fsync writer process in pod {pod_name}")
                stream(
                    api.connect_get_namespaced_pod_exec, pod_name, namespace,
                    command=stop_cmd, stderr=True, stdin=False, stdout=True,
                    tty=False)
                break
            except Exception as e:
                logging(f"Stopping fsync writer in pod {pod_name} failed with error: {e}")
                time.sleep(retry_interval)

        fetch_cmd = [
            '/bin/sh',
            '-c',
            "cat /data/fsync_log 2>/dev/null"
        ]

        log_content = ""
        for _ in range(retry_count):
            try:
                api = client.CoreV1Api()
                log_content = stream(
                    api.connect_get_namespaced_pod_exec, pod_name, namespace,
                    command=fetch_cmd, stderr=True, stdin=False, stdout=True,
                    tty=False)
                break
            except Exception as e:
                logging(f"Fetching fsync log from pod {pod_name} failed with error: {e}")
                time.sleep(retry_interval)

        elapsed_times = [float(m) for m in DD_COPIED_TIME_PATTERN.findall(log_content)]
        max_elapsed = max(elapsed_times) if elapsed_times else 0.0
        logging(f"Pod {pod_name} max fsync latency: {max_elapsed}s ({len(elapsed_times)} samples)")
        return max_elapsed

    def assert_no_io_stall(self, pod_name, threshold_sec=3.0, namespace="default"):
        max_latency = self.get_max_fsync_latency(pod_name, namespace)
        logging(f"Maximum fsync latency: {max_latency}s (threshold: {threshold_sec}s)")
        if max_latency >= float(threshold_sec):
            retry_count, retry_interval = get_retry_count_and_interval()
            logging(f"IO stall detected, keeping env for debugging ({retry_count}s) ...")
            time.sleep(int(retry_count))
            assert False, f"IO stall detected: max latency {max_latency}s >= {threshold_sec}s threshold"

    def setup_dm_linear_device_from_block_disk(self, block_disk_path, dm_device_name, node_name):
        """
        Setup a device mapper linear device from a raw block device.
        """
        logging(f"Setting up dm-linear device {dm_device_name} from block disk {block_disk_path} on node {node_name}")

        cmd = f"test -b {block_disk_path}"
        result = NodeExec(node_name).issue_cmd(cmd)
        if result and ("No such" in result or "not a block" in result):
            raise Exception(f"Block device {block_disk_path} does not exist or is not a block device")

        cmd = f"blockdev --getsz {block_disk_path}"
        sectors = NodeExec(node_name).issue_cmd(cmd).strip()
        if not sectors or not sectors.isdigit():
            raise Exception(f"Failed to get device size in sectors. Result: {sectors}")

        cmd = f'echo "0 {sectors} linear {block_disk_path} 0" | dmsetup create --noudevsync {dm_device_name}'
        create_result = NodeExec(node_name).issue_cmd(cmd)
        if create_result and ("failed" in create_result.lower() or "error" in create_result.lower()):
            raise Exception(f"Failed to create dm device. Result: {create_result}")

        cmd = f"dmsetup table --noudevsync {dm_device_name}"
        table = NodeExec(node_name).issue_cmd(cmd)
        if "failed" in table.lower() or "No such device" in table:
            raise Exception(f"Device verification failed. Table result: {table}")

        result = {
            "real_dev": block_disk_path,
            "sectors": sectors,
            "dm_device": f"/dev/mapper/{dm_device_name}"
        }
        logging(f"Successfully created dm device {dm_device_name}: {result}")
        return result

    def format_and_mount_dm_device(self, dm_device_name, mount_point, node_name):
        """Format dm device as ext4 and mount it."""
        logging(f"Formatting and mounting dm device {dm_device_name} to {mount_point} on node {node_name}")

        dm_path = f"/dev/mapper/{dm_device_name}"

        # Format device as ext4
        cmd = f"mkfs.ext4 -F {dm_path}"
        NodeExec(node_name).issue_cmd(cmd)

        # Create mount point
        cmd = f"mkdir -p {mount_point}"
        NodeExec(node_name).issue_cmd(cmd)

        # Mount device with errors=continue option
        cmd = f"mount -t ext4 -o errors=continue {dm_path} {mount_point}"
        NodeExec(node_name).issue_cmd(cmd)

        logging(f"Successfully formatted and mounted {dm_device_name} to {mount_point}")

    def force_unmount_dm_device(self, mount_point, node_name):
        """Force unmount a dm device mount point by killing processes and using lazy unmount."""
        logging(f"Force unmounting {mount_point} on node {node_name}")

        # Kill all processes using the mount point
        cmd = f"fuser -km {mount_point} || true"
        NodeExec(node_name).issue_cmd(cmd)

        # Wait for processes to terminate
        timeout = 10
        start_time = time.time()
        while time.time() - start_time < timeout:
            cmd = f"fuser {mount_point} 2>/dev/null"
            result = NodeExec(node_name).issue_cmd(cmd)
            if not result or not result.strip():
                logging(f"All processes using {mount_point} have terminated")
                break
            time.sleep(0.5)
        else:
            logging(f"Warning: Timeout waiting for processes to terminate on {mount_point}")

        # Try normal unmount first, fallback to lazy unmount
        cmd = f"umount {mount_point} || umount -l {mount_point}"
        NodeExec(node_name).issue_cmd(cmd)

        logging(f"Successfully force unmounted {mount_point}")

    def switch_dm_device_to_error(self, dm_device_name, sectors, node_name):
        """Switch device mapper device from linear to error target. This will make all I/O operations fail."""
        logging(f"Switching dm device {dm_device_name} to error mode on node {node_name}")

        # Load the error table (inactive)
        cmd = f'echo "0 {sectors} error" | dmsetup load --noudevsync {dm_device_name}'
        NodeExec(node_name).issue_cmd(cmd)

        # Suspend the device without locking filesystem
        cmd = f"dmsetup suspend --noudevsync --nolockfs {dm_device_name}"
        NodeExec(node_name).issue_cmd(cmd)

        # Resume device to activate the loaded table
        cmd = f"dmsetup resume --noudevsync {dm_device_name}"
        NodeExec(node_name).issue_cmd(cmd)

        logging(f"Successfully switched {dm_device_name} to error mode")

    def switch_dm_device_to_linear(self, dm_device_name, block_device_path, sectors, node_name):
        logging(f"Switching dm device {dm_device_name} to linear mode on node {node_name}")

        # Suspend the device
        cmd = f"dmsetup suspend --noudevsync {dm_device_name}"
        NodeExec(node_name).issue_cmd(cmd)

        # Reload with linear mapping
        cmd = f'echo "0 {sectors} linear {block_device_path} 0" | dmsetup reload {dm_device_name}'
        NodeExec(node_name).issue_cmd(cmd)

        # Resume without flushing
        cmd = f"dmsetup resume --noudevsync --noflush {dm_device_name}"
        NodeExec(node_name).issue_cmd(cmd)

        cmd = f"dmsetup status {dm_device_name}"
        status = NodeExec(node_name).issue_cmd(cmd)
        logging(f"dm device status after switching to linear mode: {status}")

    def cleanup_dm_device(self, dm_device_name, node_name):
        logging(f"Cleaning up dm device {dm_device_name} on node {node_name}")
        cmd = f"dmsetup remove --noudevsync --deferred {dm_device_name}"
        NodeExec(node_name).issue_cmd(cmd)

        logging(f"Successfully cleaned up dm device {dm_device_name}")

    def wipe_block_device_signatures(self, block_device_path, node_name):
        logging(f"Wiping filesystem signatures from {block_device_path} on node {node_name}")

        cmd = f"wipefs -a {block_device_path}"
        NodeExec(node_name).issue_cmd(cmd)
        logging(f"Successfully wiped signatures from {block_device_path}")

    def setup_loop_block_device(self, node_name, name, size="4G"):
        """
        Create a file-backed loop device on the node and return its path.

        A loop device reports a write back cache, so every FLUSH it receives
        is counted in /sys/block/loopN/stat. The node's real disk may report
        write through, in which case the kernel never sends it a FLUSH.
        """
        backing_file = f"{LOOP_BACKING_FILE_DIR}/{name}.img"
        cmd = (f"mkdir -p {LOOP_BACKING_FILE_DIR} && "
               f"truncate -s {size} {backing_file} && "
               f"losetup --find --show {backing_file}")
        loop_path = NodeExec(node_name).issue_cmd(cmd).strip()
        if not re.fullmatch(r"/dev/loop\d+", loop_path):
            raise Exception(f"Failed to set up a loop device from {backing_file} on node {node_name}: {loop_path}")

        write_cache = self.get_block_device_write_cache(loop_path, node_name)
        if write_cache != "write back":
            raise Exception(f"Loop device {loop_path} on node {node_name} reports '{write_cache}' write cache, "
                            f"so its flush counter cannot observe FLUSH requests")

        logging(f"Set up loop device {loop_path} from {backing_file} on node {node_name}")
        return loop_path

    def cleanup_loop_block_device(self, node_name, name):
        backing_file = f"{LOOP_BACKING_FILE_DIR}/{name}.img"
        logging(f"Detaching loop devices backed by {backing_file} on node {node_name}")
        cmd = (f"for dev in $(losetup -j {backing_file} | cut -d: -f1); do losetup -d $dev; done; "
               f"rm -f {backing_file}")
        NodeExec(node_name).issue_cmd(cmd)

    def get_block_device_write_cache(self, device_path, node_name):
        cmd = f"cat /sys/block/$(basename $(readlink -f {device_path}))/queue/write_cache"
        return NodeExec(node_name).issue_cmd(cmd).strip()

    def get_block_device_flush_count(self, device_path, node_name):
        """Return the number of FLUSH requests the device completed, field 16 of /sys/block/<dev>/stat."""
        cmd = f"awk '{{print $16}}' /sys/block/$(basename $(readlink -f {device_path}))/stat"
        output = NodeExec(node_name).issue_cmd(cmd).strip()
        if not output.isdigit():
            raise Exception(f"Failed to read the flush count of {device_path} on node {node_name}: {output}")
        return int(output)

    def get_replica_disk_flush_counts(self, volume_name):
        """Return {node_name: flush count} for the disk behind each replica of the volume."""
        counts = {}
        for replica in Replica().get(volume_name, node_name=None):
            node_name = replica["spec"]["nodeID"]
            disk_path = replica["spec"]["diskPath"]
            counts[node_name] = self.get_block_device_flush_count(disk_path, node_name)
        logging(f"Replica disk flush counts of volume {volume_name}: {counts}")
        return counts

    def run_fdatasync_fio_in_pod(self, pod_name, runtime_sec, namespace="default"):
        """
        Run 4k random writes with one fdatasync per write against the block
        volume in the pod and return the number of fdatasyncs issued.
        """
        retry_count, retry_interval = get_retry_count_and_interval()
        for _ in range(retry_count):
            if pod_exec(pod_name, namespace, "command -v fio").strip():
                break
            time.sleep(retry_interval)
        else:
            raise AssertionError(f"fio is not available in pod {pod_name}")

        fio_cmd = (f"fio --name=fdatasync --filename={BLOCK_PVC_VOLUME_DEVICE_PATH} "
                   f"--rw=randwrite --bs=4k --iodepth=1 --direct=1 --fdatasync=1 "
                   f"--time_based --runtime={runtime_sec} --output-format=json")
        output = pod_exec(pod_name, namespace, fio_cmd)
        # fio may print warnings before the JSON document.
        json_start = output.find("{")
        if json_start < 0:
            raise AssertionError(f"fio produced no JSON output in pod {pod_name}: {output}")
        job = json.loads(output[json_start:])["jobs"][0]
        if job["error"] != 0:
            raise AssertionError(f"fio reported error {job['error']} in pod {pod_name}, "
                                 f"so the fdatasync count is not reliable")
        # fio issues the fdatasync as the I/O after each write, so when the
        # runtime expires between the two the write count is one higher than
        # the fdatasync count. Use fio's own count of sync operations.
        fdatasyncs = job["sync"]["total_ios"]
        logging(f"fio issued {fdatasyncs} fdatasyncs in pod {pod_name} over {runtime_sec} seconds")
        return fdatasyncs

    def assert_flush_counts_follow_fdatasyncs(self, before, after, fdatasyncs, min_ratio=1.0):
        """
        Every replica disk must have completed at least min_ratio FLUSH
        requests per fdatasync. A FLUSH that is acknowledged without
        reaching the disk leaves the counter at its idle rate.
        """
        assert fdatasyncs > 0, "fio issued no fdatasyncs"
        assert set(before) == set(after), \
            f"Replica nodes changed during the fio run: before {sorted(before)}, after {sorted(after)}"
        for node_name, count_before in before.items():
            delta = after[node_name] - count_before
            logging(f"Replica disk on node {node_name} completed {delta} flushes for {fdatasyncs} fdatasyncs")
            assert delta >= fdatasyncs * min_ratio, \
                f"Replica disk on node {node_name} completed {delta} flushes for {fdatasyncs} fdatasyncs, " \
                f"expected at least {min_ratio} per fdatasync"
