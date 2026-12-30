import json
import threading

from kubernetes import client
from kubernetes.watch.watch import iter_resp_lines
from urllib3.exceptions import ProtocolError
from urllib3.exceptions import ReadTimeoutError

import utility.constant as constant
from utility.utility import logging


class ShardFailureWatcher:
    """Records the shards of a volume that reach the failed state, however briefly.

    A failed shard can return to normal on the next reconcile, so polling can miss
    it. A watch receives every status update of the Shard CRs.
    """

    # A read timeout lets the watch thread notice stop() within this many seconds.
    READ_TIMEOUT = 1

    def __init__(self, volume_name):
        self.volume_name = volume_name
        self.failed = []
        self._api = client.CustomObjectsApi()
        self._stopped = threading.Event()

        # Watch from the listed resource version so no update after the list is missed.
        shards = self._list()
        for shard in shards["items"]:
            self._record(shard)
        self._thread = threading.Thread(target=self._run,
                                        args=(shards["metadata"]["resourceVersion"],),
                                        daemon=True)
        self._thread.start()

    def _list(self, **kwargs):
        return self._api.list_namespaced_custom_object(
            "longhorn.io", "v1beta2", constant.LONGHORN_NAMESPACE, "shards",
            label_selector=f"longhornvolume={self.volume_name}", **kwargs)

    def _record(self, shard):
        name = shard["metadata"]["name"]
        if shard.get("status", {}).get("state") == "failed" and name not in self.failed:
            logging(f"Shard {name} of volume {self.volume_name} failed")
            self.failed.append(name)

    def _run(self, resource_version):
        while not self._stopped.is_set():
            try:
                resp = self._list(watch=True, resource_version=resource_version,
                                  timeout_seconds=600, _preload_content=False,
                                  _request_timeout=(5, self.READ_TIMEOUT))
                for line in iter_resp_lines(resp):
                    event = json.loads(line)
                    if event.get("type") == "ERROR":
                        logging(f"Watching shards of volume {self.volume_name} error: {event.get('object')}")
                        continue
                    shard = event["object"]
                    resource_version = shard["metadata"]["resourceVersion"]
                    self._record(shard)
            except (ReadTimeoutError, ProtocolError):
                # No update within the read timeout; reopen from the last seen version.
                continue
            except Exception as e:
                logging(f"Watching shards of volume {self.volume_name} error: {e}")
                self._stopped.wait(self.READ_TIMEOUT)

    def stop(self):
        self._stopped.set()
        self._thread.join(timeout=self.READ_TIMEOUT + 5)
        return self.failed
