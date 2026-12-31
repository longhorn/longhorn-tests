import re
import shlex
import uuid
import time

from instancemanager.base import Base

from utility.utility import logging
from utility.utility import subprocess_exec_cmd
from utility.utility import pod_exec
import utility.constant as constant

from ssh.ssh import ssh_exec

class V1_InstanceManager(Base):

    def __init__(self):
        super().__init__()

    def permanently_crash_replica(self, node_name, replica_name):
        # Make the replica's data directory immutable on the host so that
        # Longhorn can never write to it again (e.g. cannot reuse it after
        # the node comes back). This simulates a permanent replica crash.
        replica_dir = self.get_replica_directory_name(replica_name)
        cmd = f"sudo chattr -R +i /var/lib/longhorn/replicas/{replica_dir}"
        logging(f"Crashing replica {replica_name} (directory {replica_dir}) on node {node_name} by making it immutable")

        ssh_exec(node_name, cmd)
        logging(f"Crashed replica {replica_name} (directory {replica_dir}) on node {node_name}")

    def make_replica_directory_immutable(self, node_name, replica_name):
        # Non-recursive: only the directory itself is flagged, so existing files
        # stay readable but no file can be created or removed in it.
        replica_dir = self.get_replica_directory_name(replica_name)
        assert replica_dir and replica_dir.strip(), f"Empty directory name for replica {replica_name}"
        ssh_exec(node_name, shlex.quote(f"sudo chattr +i /var/lib/longhorn/replicas/{replica_dir}"))
        logging(f"Made replica {replica_name} directory {replica_dir} immutable on node {node_name}")
        return replica_dir

    def make_replica_directory_mutable(self, node_name, replica_dir):
        # A directory that no longer exists has nothing left to restore.
        path = f"/var/lib/longhorn/replicas/{replica_dir}"
        ssh_exec(node_name, shlex.quote(f"if [ -d {path} ]; then sudo chattr -i {path}; fi"))
        logging(f"Made replica directory {replica_dir} mutable on node {node_name}")

    def create_stale_stopped_engine_process(self, node_name, engine_name):
        # Reproduces the leaked `stopped` v1 engine process record from
        # longhorn/longhorn#13687. A binary that exits 0 immediately makes the v1
        # process manager keep a `stopped` process record (findProcess/ProcessGet
        # still answer for it), which is exactly the stale record that wedges attach.
        # port-count 1 is required so the process manager takes the health-check path
        # and does not force the record into `running` when there is no listening port.
        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        logging(f"Injecting stale stopped engine process {engine_name} into v1 instance manager {im_pod_name} on node {node_name}")
        create_cmd = ("longhorn-instance-manager process create "
                      f"--name {engine_name} --binary /usr/bin/true --port-count 1")
        pod_exec(im_pod_name, constant.LONGHORN_NAMESPACE, create_cmd)
        self.wait_for_engine_process_stopped(node_name, engine_name)

    def wait_for_engine_process_stopped(self, node_name, engine_name):
        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        get_cmd = f"longhorn-instance-manager process get --name {engine_name}"
        for i in range(self.retry_count):
            try:
                output = pod_exec(im_pod_name, constant.LONGHORN_NAMESPACE, get_cmd)
                if "stopped" in output.lower():
                    logging(f"Engine process {engine_name} is in stopped state on node {node_name}")
                    return
            except Exception as e:
                logging(f"Waiting for engine process {engine_name} stopped record on node {node_name}: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Engine process {engine_name} did not reach stopped state on node {node_name}"

    def is_engine_process_present(self, node_name, engine_name):
        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        get_cmd = f"longhorn-instance-manager process get --name {engine_name}"
        try:
            output = pod_exec(im_pod_name, constant.LONGHORN_NAMESPACE, get_cmd)
        except Exception as e:
            logging(f"Failed to get engine process {engine_name} on node {node_name}: {e}")
            return False
        return "cannot find" not in output.lower() and "notfound" not in output.lower()

    def get_replicas(self, node_name):
        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        cmd = f"kubectl exec -n {constant.LONGHORN_NAMESPACE} {im_pod_name} -- ls /host/var/lib/longhorn/replicas"
        output = subprocess_exec_cmd(cmd)
        return output

    def create_orphaned_replica(self, node_name, volume_name):
        replicas_output = self.get_replicas(node_name)

        # Match the replica directory named {volume_name}-{8-hex-chars}
        pattern = re.compile(
            rf'^({re.escape(volume_name)}-[0-9a-f]{{8}})$',
            re.MULTILINE
        )
        match = pattern.search(replicas_output)

        src_replica = match.group(1)
        orphaned_replica = f"{volume_name}-{uuid.uuid4().hex[:8]}"

        logging(f"Creating orphaned replica {orphaned_replica} from {src_replica} on node {node_name}")

        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        replicas_dir = "/host/var/lib/longhorn/replicas"
        cmd = (f"kubectl exec -n {constant.LONGHORN_NAMESPACE} {im_pod_name} -- "
               f"cp -r {replicas_dir}/{src_replica} {replicas_dir}/{orphaned_replica}")
        subprocess_exec_cmd(cmd)

        logging(f"Created orphaned replica {orphaned_replica} on node {node_name}")
        return orphaned_replica

    def get_engine_binary_path(self, node_name):
        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        cmd = f"kubectl exec -n {constant.LONGHORN_NAMESPACE} {im_pod_name} -- ls /engine-binaries"
        output = subprocess_exec_cmd(cmd)
        binaries = [line.strip() for line in output.splitlines() if line.strip()]
        assert binaries, f"No engine binaries found in instance manager pod {im_pod_name}"
        return f"/engine-binaries/{binaries[0]}/longhorn"

    def create_orphaned_engine_instance(self, node_name, name=None):
        # Creates an orphaned engine instance process directly on the instance manager
        # without creating a corresponding Engine CR, so that it can be detected as an
        # orphaned engine instance.
        if name is None:
            name = f"orphan-engine-{uuid.uuid4().hex[:8]}"
        engine_name = f"{name}-e-0"
        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        binary_path = self.get_engine_binary_path(node_name)

        logging(f"Creating orphaned engine instance {engine_name} on instance manager {im_pod_name} on node {node_name}")
        create_cmd = ("longhorn-instance-manager process create "
                      f"--name {engine_name} "
                      f"--binary {binary_path} "
                      "-- "
                      f"--engine-instance-name {engine_name} "
                      f"controller {engine_name} "
                      "--frontend tgt-blockdev "
                      "--disableRevCounter "
                      "--size 10485760 "
                      "--current-size 10485760")
        cmd = f"kubectl exec -n {constant.LONGHORN_NAMESPACE} {im_pod_name} -- {create_cmd}"
        subprocess_exec_cmd(cmd)

        logging(f"Created orphaned engine instance {engine_name} on node {node_name}")
        return engine_name

    def create_orphaned_replica_instance(self, node_name, name=None):
        # Creates an orphaned replica instance process directly on the instance manager
        # without creating a corresponding Replica CR, so that it can be detected as an
        # orphaned replica instance.
        if name is None:
            name = f"orphan-replica-{uuid.uuid4().hex[:8]}"
        replica_name = f"{name}-r-0"
        im_pod_name = self.get_instance_manager_pod_on_node(node_name, "v1")
        binary_path = self.get_engine_binary_path(node_name)
        replica_dir = f"/host/var/lib/longhorn/replicas/{replica_name}"

        logging(f"Creating orphaned replica instance {replica_name} on instance manager {im_pod_name} on node {node_name}")
        mkdir_cmd = f"kubectl exec -n {constant.LONGHORN_NAMESPACE} {im_pod_name} -- mkdir -p {replica_dir}"
        subprocess_exec_cmd(mkdir_cmd)

        create_cmd = ("longhorn-instance-manager process create "
                      f"--name {replica_name} "
                      f"--binary {binary_path} "
                      "-- "
                      f"--volume-name {name} "
                      f"replica {replica_dir}")
        cmd = f"kubectl exec -n {constant.LONGHORN_NAMESPACE} {im_pod_name} -- {create_cmd}"
        subprocess_exec_cmd(cmd)

        logging(f"Created orphaned replica instance {replica_name} on node {node_name}")
        return replica_name

    def get_replica_directory_name(self, replica_name):
        cmd = (f"kubectl get replicas -n {constant.LONGHORN_NAMESPACE} {replica_name} "
               f"-ojsonpath='{{.spec.dataDirectoryName}}'")
        return subprocess_exec_cmd(cmd)

    def wait_for_replica_deleted(self, node_name, replica_name):
        try:
            # if it's a real volume replica, since replica directory name is not the same as replica name,
            # we need to get the replica directory name from the replica name first
            replica_dir = self.get_replica_directory_name(replica_name)
        except Exception as e:
            # if it's a fake replica created manually, we can directly use it
            # since it was created it copying the replica directory name
            replica_dir = replica_name
        for i in range(self.retry_count):
            logging(f"Waiting for replica directory {replica_dir} for replica {replica_name} to be deleted from host /var/lib/longhorn/replicas on node {node_name} ... ({i})")
            try:
                replicas_output = self.get_replicas(node_name)
                if replica_dir not in replicas_output:
                    return
            except Exception as e:
                logging(f"Failed to wait for replica directory {replica_dir} for replica {replica_name} to be deleted from host /var/lib/longhorn/replicas on node {node_name}: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for replica directory {replica_dir} for replica {replica_name} to be deleted from host /var/lib/longhorn/replicas on node {node_name}"

    def wait_for_replica_present(self, node_name, replica_name):
        try:
            # if it's a real volume replica, since replica directory name is not the same as replica name,
            # we need to get the replica directory name from the replica name first
            replica_dir = self.get_replica_directory_name(replica_name)
        except Exception as e:
            # if it's a fake replica created manually, we can directly use it
            # since it was created it copying the replica directory name
            replica_dir = replica_name
        for i in range(self.retry_count):
            logging(f"Waiting for replica directory {replica_dir} for replica {replica_name} to be present in host /var/lib/longhorn/replicas on node {node_name} ... ({i})")
            try:
                replicas_output = self.get_replicas(node_name)
                if replica_dir in replicas_output:
                    return
            except Exception as e:
                logging(f"Failed to wait for replica directory {replica_dir} for replica {replica_name} to be present in host /var/lib/longhorn/replicas on node {node_name}: {e}")
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait for replica directory {replica_dir} for replica {replica_name} to be present in host /var/lib/longhorn/replicas on node {node_name}"
