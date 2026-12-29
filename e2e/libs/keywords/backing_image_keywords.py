from backing_image import BackingImage
import json
import uuid


class backing_image_keywords:

    def __init__(self):
        self.backing_image = BackingImage()

    def create_backing_image(self, name, url=None, expectedChecksum="", dataEngine="v1", minNumberOfCopies=1, parameters=None, wait=True, source_type=None):
        self.backing_image.create(name, url, expectedChecksum, dataEngine, minNumberOfCopies, parameters, wait, source_type)

    def update_backing_image(self, name, field_name, field_value):
        self.backing_image.update(name, field_name, field_value)

    def all_disk_file_status_are_ready(self, bi_name):
        self.backing_image.all_disk_file_status_are_ready(bi_name)

    def wait_for_all_disk_file_status_are_ready(self, bi_name):
        self.backing_image.wait_for_all_disk_file_status_are_ready(bi_name)

    def disk_file_status_match_expected(self, bi_name, expected_ready_count, expected_unknown_count):
        self.backing_image.disk_file_status_match_expected(bi_name, expected_ready_count, expected_unknown_count)

    def wait_for_disk_file_status_match_expected(self, bi_name, expected_ready_count=0, expected_unknown_count=0):
        self.backing_image.wait_for_disk_file_status_match_expected(bi_name, expected_ready_count, expected_unknown_count)

    def clean_up_backing_image_from_a_random_disk(self, bi_name):
        self.backing_image.clean_up_backing_image_from_a_random_disk(bi_name)

    def delete_backing_image(self, bi_name):
        self.backing_image.delete(bi_name)

    def cleanup_backing_images(self):
        self.backing_image.cleanup_backing_images()

    def delete_backing_image_manager(self, name):
        self.backing_image.delete_backing_image_manager(name)

    def wait_all_backing_image_managers_running(self):
        self.backing_image.wait_all_backing_image_managers_running()

    def wait_backing_image_manager_restart(self, name, last_creation_time):
        self.backing_image.wait_backing_image_manager_restart(name, last_creation_time)

    def list_backing_image_manager(self):
        return self.backing_image.list_backing_image_manager()

    def delete_all_backing_image_managers_and_wait_for_recreation(self):
        backing_image_managers = self.backing_image.list_backing_image_manager()
        for backing_image in backing_image_managers["items"]:
            name = backing_image["metadata"]["name"]
            last_creation_time = backing_image["metadata"]["creationTimestamp"]
            self.backing_image.delete_backing_image_manager(name)
            self.backing_image.wait_backing_image_manager_restart(name, last_creation_time)

    def check_backing_image_manager_images(self, image_name):
        backing_image_managers = self.backing_image.list_backing_image_manager()
        for backing_image_manager in backing_image_managers["items"]:
            name = backing_image_manager["metadata"]["name"]
            spec_image = backing_image_manager.get("spec", {}).get("image")
            if spec_image != image_name:
                raise AssertionError(
                    f"BackingImageManager '{name}' has image '{spec_image}', "
                    f"but expected '{image_name}'"
                )

    def wait_for_no_backing_image_data_source_pod_exist(self):
        return self.backing_image.wait_for_no_backing_image_data_source_pod_exist()

    def get_backing_image_data_source_pod_count(self):
        response = self.backing_image.list_backing_image_data_source_pod()
        return len(response)

    def wait_backing_image_data_source_pod_created(self, bi_name):
        create_time = self.backing_image.wait_backing_image_data_source_pod_created(bi_name)
        return create_time

    def wait_backing_image_data_source_pod_running(self, bi_name):
        return self.backing_image.wait_backing_image_data_source_pod_running(bi_name)

    def wait_all_disk_file_status_are_at_state(self, bi_name, expected_state):
        self.backing_image.wait_all_disk_file_status_are_at_state(bi_name, expected_state)

    def check_disk_file_map_contain_specific_message(self, bi_name, expect_message):
        self.backing_image.check_disk_file_map_contain_specific_message(bi_name, expect_message)

    def get_backing_image_manager_pod_on_node(self, node_name):
        return self.backing_image.get_backing_image_manager_pod_on_node(node_name)

    def wait_for_backing_image_manager_on_node_unknown(self, node_name):
        return self.backing_image.wait_for_backing_image_manager_on_node_unknown(node_name)

    def wait_for_backing_image_manager_on_node_terminated(self, node_name):
        return self.backing_image.wait_for_backing_image_manager_on_node_terminated(node_name)

    def get_backing_image_disk_uuids(self, bi_name):
        return self.backing_image.get_backing_image_disk_uuids(bi_name)

    def download_backing_image(self, bi_name, is_async=False):
        return self.backing_image.download_backing_image(bi_name, is_async)

    def wait_for_async_download_complete(self, bi_name):
        return self.backing_image.wait_for_async_download_complete(bi_name)

    def get_backing_image_checksum(self, bi_name):
        return self.backing_image.get_backing_image_checksum(bi_name)

    def generate_uuid(self):
        return str(uuid.uuid4())

    def get_disk_file_spec_map(self, bi_name):
        bi = self.backing_image.get(bi_name)
        disk_file_spec_map = bi["spec"]["diskFileSpecMap"]
        return json.dumps(disk_file_spec_map)
