import os
import time

from node_exec import NodeExec
from volume.rest import Rest as Volume
from utility.utility import logging
from utility.utility import generate_random_id
from utility.utility import get_retry_count_and_interval
from utility.utility import get_longhorn_client
from utility.utility import get_all_crs
from utility.utility import get_longhorn_namespace

class Orphan:

    def __init__(self):
        self.retry_count, self.retry_interval = get_retry_count_and_interval()

    def wait_for_orphan_count(self, count):
        longhorn_client = get_longhorn_client()
        for i in range(self.retry_count):
            orphans = longhorn_client.list_orphan()
            logging(f"Waiting for orphan count to be {count}, currently it's {len(orphans)} ... ({i})")
            if len(orphans) == int(count):
                return
            time.sleep(self.retry_interval)
        assert False, f"Failed to wait orphan count to be {count}"

    def delete_orphan(self, orphan):
        longhorn_client = get_longhorn_client()
        try:
            longhorn_client.delete(orphan)
        except Exception as e:
            logging(f"Deleting orphan {orphan.name} error: {e}")

        for i in range(self.retry_count):
            logging(f"Waiting for orphan {orphan.name} to be deleted ... ({i})")
            try:
                orphans = longhorn_client.list_orphan()
                if orphan.name in [o.name for o in orphans]:
                    time.sleep(self.retry_interval)
                    continue
                return
            except Exception as e:
                logging(f"Waiting for orphan {orphan.name} to be deleted error: {e}")

        assert False, f"Failed to delete orphan {orphan.name}"

    def delete_orphans(self):
        orphans = get_longhorn_client().list_orphan()
        logging(f"Deleting {len(orphans)} orphans")
        for orphan in orphans:
            self.delete_orphan(orphan)

    def list_orphan_crs(self):
        return get_all_crs("longhorn.io", "v1beta2", get_longhorn_namespace(), "orphans")["items"]

    def get_orphan_uids(self):
        return {o["metadata"]["name"]: o["metadata"]["uid"] for o in self.list_orphan_crs()}

    def assert_orphans_unchanged(self, period):
        # An orphan that Longhorn removes and creates again gets a new UID, so
        # compare the UIDs, not only the count.
        expected = self.get_orphan_uids()
        assert expected, "No orphan to check"
        for i in range(int(period)):
            time.sleep(1)
            current = self.get_orphan_uids()
            logging(f"Checking orphans stay unchanged, expected {expected}, currently {current} ... ({i})")
            assert current == expected, f"Orphans changed: expected {expected}, but got {current}"

    def get_orphaned_replica_data_name(self):
        # The orphan type of orphaned replica data is "replica"
        data_names = [o["spec"]["parameters"]["DataName"] for o in self.list_orphan_crs()
                      if o["spec"]["orphanType"] == "replica"]
        assert len(data_names) == 1, f"Expected 1 replica data orphan, but got {data_names}"
        return data_names[0]
