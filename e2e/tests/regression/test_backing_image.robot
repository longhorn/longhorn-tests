*** Settings ***
Documentation    Backing Image Test Cases

Test Tags    regression    backing-image

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/backing_image.resource
Resource    ../keywords/backup_backing_image.resource
Resource    ../keywords/backing_image_data_source.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/node.resource
Resource    ../keywords/host.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/workload.resource

Suite Setup    Skip If    '${DATA_ENGINE}' == 'v2'    reason=v2 data engine doesn't support backing image

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Test Cases ***
Test Backing Image Basic Operation
    [Tags]    coretest
    [Documentation]    Test Backing Image APIs.
    Given Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2
    When Create volume 0 with    backingImage=bi
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    Then Check volume 0 data is intact
    And Verify all disk file status of backing image bi are ready
    And Verify clean up backing image bi from a disk will fail
    And Verify delete backing image bi will fail
    And Detach volume 0
    And Wait for volume 0 detached
    And Delete volume 0
    And Clean up backing image bi from a disk
    And Delete backing image bi

Test Uninstall When Backing Image Exists
    [Tags]    uninstall
    [Documentation]    Validates the uninstallation of Longhorn when backing
    ...                image exists.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/10044
    FOR    ${i}    IN RANGE    ${LOOP_COUNT}
        Given Create backing image bi-qcow2    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2    minNumberOfCopies=3
        And Create backing image bi-raw    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2    minNumberOfCopies=3
        And Setting deleting-confirmation-flag is set to true

        When Uninstall Longhorn

        Then Check all Longhorn CRD removed
        And Install Longhorn
    END

Test Backup Backing Image
    Given Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2
    When Create backup backing image bi-backup for backing image bi
    Then Wait for backing image backup for backing image bi ready

Test Restore Backing Image With Backup Target Credential Containing Commas
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14689
    ...
    ...    Backing image restore must not panic when a credential value (e.g. NO_PROXY)
    ...    contains commas.
    ...
    ...    1. The backup target credential secret (rustfs-secret) contains
    ...       NO_PROXY=localhost,127.0.0.1
    ...    2. Create a backing image and back it up, then delete the original backing image
    ...    3. Restore the backing image from the backup
    ...    4. Verify the restored backing image becomes ready (the data source pod
    ...       must not panic) and a volume using it can read/write data
    Given Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2
    And Create backup backing image bi-backup for backing image bi
    And Wait for backing image backup for backing image bi ready
    And Delete backing image bi

    When Restore backing image bi-restore from backup of backing image bi
    Then Wait for disk file status of backing image bi-restore are expected    expected_ready_count=1

    When Create volume 0 with    backingImage=bi-restore
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    Then Check volume 0 data is intact

Test Backing image With Invalid URL Scheme
    [Documentation]    Issue: https://github.com/rancher/suse-storage-mgmt/issues/149
    Run Keyword And Expect Error    *invalid download URL scheme*    Create backing image bi-test    url=httpsinvalid://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2
    Run Keyword And Expect Error    *invalid download URL scheme*    Create backing image bi-test    url=file:///etc/passwd
    Run Keyword And Expect Error    *invalid download URL scheme*    Create backing image bi-test    url=ftp://example.com/image.img
    Run Keyword And Expect Error    *invalid URI for request*    Create backing image bi-test    url=example.com/image.img
    Run Keyword And Expect Error    *invalid download URL scheme*    Create backing image bi-test    url=//example.com/image.img
    Run Keyword And Expect Error    *must not target a loopback address*    Create backing image bi-test    url=http://127.0.0.1/metadata
    Run Keyword And Expect Error    *must not target a loopback address*    Create backing image bi-test    url=http://0.0.0.0/metadata
    Run Keyword And Expect Error    *must not target a loopback address*    Create backing image bi-test    url=http://localhost/metadata
    Run Keyword And Expect Error    *must not target a loopback address*    Create backing image bi-test    url=http://[::1]/path
    Create backing image bi-test    url=https://cloud-images.ubuntu.com/minimal/releases/noble/release/ubuntu-24.04-minimal-cloudimg-amd64.img
    Run Keyword And Expect Error    *invalid download URL scheme*    Update backing image bi-test sourceParameters to {"url":"file:///etc/passwd"}
    Run Keyword And Expect Error    *must not target a loopback address*    Update backing image bi-test sourceParameters to {"url":"http://127.0.0.1/metadata"}
    Run Keyword And Expect Error    *download URL is not provided*    Update backing image bi-test sourceParameters to {"url":""}

Test Backing Image Download Timeout
    [Documentation]    Test the backing image context timeout is enlarged to 30 sec
    ...                Issue: https://github.com/longhorn/longhorn/issues/11309
    ...                       https://github.com/longhorn/longhorn/issues/11622
    # use a backing image with a larger size
    Given Create backing image k3os    url=https://github.com/rancher/k3os/releases/download/v0.11.0/k3os-amd64.iso    minNumberOfCopies=1    wait=False
    And Wait for backing image data source k3os created
    When Disconnect backing image data source k3os network for 5 seconds
    Then Backing image data source k3os should not be in state failed-and-cleanup
    And Wait for backing image data source k3os state ready

    Given Create backing image k3os-2    url=https://github.com/rancher/k3os/releases/download/v0.11.0/k3os-amd64.iso    minNumberOfCopies=1    wait=False
    And Wait for backing image data source k3os-2 created
    When Disconnect backing image data source k3os-2 network for 35 seconds
    # It is not guaranteed that the test code can catch the moment when the backing image data source becomes failed-and-cleanup.
    # We only ensure that it eventually becomes ready.
    Then Wait for backing image data source k3os-2 state ready
    When Create volume 0 with    backingImage=k3os-2
    And Attach volume 0
    And Wait for volume 0 healthy

Test Evict Two Replicas Volume With Backing Image
    [Tags]    coretest
    [Documentation]    Validates that the Longhorn manager does not restart when evicting a replica
    ...                of a volume created from a backing image
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/11034
    Given Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2    minNumberOfCopies=3
    # To make sure replica node is node 1
    And Set node 2 with    allowScheduling=false    evictionRequested=false
    When Create volume 0 with    backingImage=bi    numberOfReplicas=2
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Set node 2 with    allowScheduling=true    evictionRequested=false

    When Get test start time
    And Set node 1 with    allowScheduling=false    evictionRequested=true
    And Volume 0 should have 1 running replicas on node 2
    And Volume 0 should have 0 running replicas on node 1
    And Check longhorn manager pods not restarted after test start

Test backing image handle node disk deleting events
    [Tags]    coretest
    [Documentation]   Validates that the backing image manager and backing image disk files
    ...               are removed after a broken disk is removed from Longhorn node.
    ...
    ...               Issue: https://github.com/longhorn/longhorn/issues/10983
    Given Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2    dataEngine=v1    minNumberOfCopies=3
    Then Record node 0 default disk uuid
    When Run command on node    0
    ...    rm /var/lib/longhorn/longhorn-disk.cfg
    Then Wait for node 0 default disk broken
    And Wait for backing image manager on node 0 unknown

    When Disable node 0 default disk
    And Delete node 0 default disk
    And Wait for backing image manager on node 0 terminated
    And Backing image bi should not have the removed disk in its DiskFileSpecMap

Test backing image download to local
    [Documentation]    Validates backimage can download to local successfully
    ...
    ...    1. Create and attach a volume (recommended volume size > 1Gi).
    ...    2. Write some data into the file then calculate the SHA512 checksum of the volume block device.
    ...    3. Create a backing image from the above volume. And wait for the 1st backing image file ready.
    ...    4. Download the backing image to local via UI (Clicking button Download in Operation list of the backing image). => Verify the downloaded file checksum is the same as the volume checksum & the backing image current checksum (when Exported Backing Image Type is raw).
    ...    5. Create and attach the volume with the backing image. Wait for the attachment complete.
    ...    6. Re-download the backing image to local. => Verify the downloaded file checksum still matches.
    Given Create volume vol-0 with    size=100Mi    dataEngine=v1
    And Attach volume vol-0
    And Wait for volume vol-0 healthy
    And Write 50 Mi data to volume vol-0

    &{bi_params} =    Create Dictionary    volume-name=vol-0   export-type=raw
    When Create backing image bi    url=    parameters=&{bi_params}    minNumberOfCopies=3    dataEngine=v1
    And Download backing image bi
    And Check downloaded backing image bi data matches source backingimage
    And Check downloaded backing image bi data matches volume vol-0

    When Create volume vol-1 with    backingImage=bi    numberOfReplicas=3
    And Attach volume vol-1
    And Wait for volume vol-1 healthy
    And Download backing image bi
    And Check downloaded backing image bi data matches source backingimage

Test Node ID Change During Backing Image Creation
    [Tags]    service-restart
    [Documentation]    Validate node ID of backing image data source node changed when new node added
    ...    1. Delete longohorn node 0
    ...    2. Download a large backing image
    ...    3. While download in progress, add node 0 back
    ...    4. The download complete.
    ...    5. No error log "but the pod became not ready" in longhorn manager log
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/4887
    Given Get test start time
    And Delete node 0
    And Wait for Longhorn node 0 down
    And Wait for Longhorn DaemonSet longhorn-manager pod on node 0 deleted

    When Create backing image bi-large    url=https://cchien-backing-image.s3.us-west-1.amazonaws.com/400MB.qcow2    minNumberOfCopies=1
    And Download backing image bi-large    is_async=${True}
    Then Restart kubelet on node 0
    And Wait for Longhorn node 0 up

    When Wait backing image bi-large download complete
    Then Check backing image bi-large download file checksum matches
    And Any app=longhorn-manager Pods Log Should Not Have but the pod became not ready After Test Start

Test Backing Image Non-existent Disk UUID Warning
    [Documentation]    Validate backing image generates warning log when referencing non-existent disk UUID
    ...    1. Create a backing image
    ...    2. Record original diskFileSpecMap
    ...    3. Add one non-existent UUID entry into spec.diskFileSpecMap
    ...    4. Verify warning log "Disk xxx is not ready or does not exist" appears in longhorn-manager pod
    ...    5. Restore original diskFileSpecMap and verify all disk file status are ready
    ...
    ...    Expected log: "Disk <random-uuid> is not ready or does not exist.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/4887
    Given Create backing image test-bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2    minNumberOfCopies=3

    ${original_diskFileSpecMap} =    Get diskFileSpecMap of backing image test-bi
    ${nonexistent_disk_uuid} =    Generate new uuid
    When Run command
    ...    kubectl patch backingimage test-bi -n longhorn-system --type=merge -p='{"spec":{"diskFileSpecMap":{"${nonexistent_disk_uuid}":{}}}}'

    Then Run command and wait for output
    ...    kubectl logs -n longhorn-system -l app=longhorn-manager --since=30s | grep "${nonexistent_disk_uuid}"
    ...    Disk ${nonexistent_disk_uuid} is not ready or does not exist

    When Run command
    ...    kubectl patch backingimage test-bi -n longhorn-system --type=json -p='[{"op":"replace","path":"/spec/diskFileSpecMap","value":${original_diskFileSpecMap}}]'
    Then Verify all disk file status of backing image test-bi are ready

Test Reduce Backing Image Min Number Of Copies
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12584
    ...    1. Create a backing image with min number of copies 3
    ...    2. Reduce the min number of copies to 1
    ...    3. Check unused backing image files are cleaned up after the waiting interval of backing image cleanup
    Given Setting backing-image-cleanup-wait-interval is set to 1
    And Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2    minNumberOfCopies=3
    And Wait for disk file status of backing image bi are expected    expected_ready_count=3

    When Update backing image bi minNumberOfCopies to 1
    And Wait for disk file status of backing image bi are expected    expected_ready_count=1

    Then Run command and expect output
    ...    kubectl logs -l app=longhorn-manager -n longhorn-system --since=3m
    ...    Cleaning up the unused file in disk.*failedDiskFileCount.*fileState.*handlingDiskFileCount.*minNumberOfCopies.*readyDiskFileCount

Test Volume Size Smaller Than Backing Image Virtual Size Should Show Error
    [Documentation]    Validates that when volume size is smaller than backing image virtual size,
    ...                - the longhorn manager log shows a clear error condition.
    ...                - Issue: https://github.com/longhorn/longhorn/issues/11673
    Given Get test start time
    # The virtual size of this image is 2.20 GiB, which is larger than the 2Gi PVC size used below.
    And Create backing image bi-ubuntu-focal    url=https://cloud-images.ubuntu.com/minimal/releases/focal/release-20200729/ubuntu-20.04-minimal-cloudimg-amd64.img    minNumberOfCopies=3    dataEngine=v1
    And Wait for all disk file status of backing image bi-ubuntu-focal are ready
    When Create storageclass sc-backing-image-size-test with    backingImage=bi-ubuntu-focal    numberOfReplicas=3    dataEngine=v1

    # Attempt to create PVC with size smaller than backing image virtualSize.
    # The admission webhook will reject the volume creation; no volume CR will be created.
    And Create persistentvolumeclaim 0 without waiting for bound    sc_name=sc-backing-image-size-test    storage_size=2Gi

    # Verify the admission webhook rejection is recorded in the longhorn-manager logs.
    Then Any app=longhorn-manager Pods Log Should Have volume size should be larger than the backing image size After Test Start

Test Volume Size Smaller Than Backing Image Virtual Size Should Show BackingImageIncompatible Condition
    [Documentation]    Validates that when volume size is smaller than backing image virtual size
    ...                - and the backing image is created on-demand, the volume CR's BackingImageIncompatible
    ...                - condition is set by the controller after the virtualSize becomes known.
    ...                - Issue: https://github.com/longhorn/longhorn/issues/11673
    # The virtual size of this image is ~2.20 GiB, which is larger than the 2Gi PVC size used below.
    Given Create storageclass sc-backing-image-size-test with    backingImage=bi-ubuntu-focal    backingImageDataSourceType=download    backingImageDataSourceParameters={"url": "https://cloud-images.ubuntu.com/minimal/releases/focal/release-20200729/ubuntu-20.04-minimal-cloudimg-amd64.img"}    numberOfReplicas=3    dataEngine=v1
    # Create PVC with size smaller than backing image virtualSize.
    # The backing image does not exist yet (virtualSize=0), so the webhook allows volume CR creation.
    And Create persistentvolumeclaim 0    sc_name=sc-backing-image-size-test    storage_size=2Gi
    And Wait for volume of persistentvolumeclaim 0 to be created
    # Once the backing image finishes downloading, virtualSize becomes known.
    # The controller then detects the incompatibility and sets the condition.
    And Wait for all disk file status of backing image bi-ubuntu-focal are ready
    Then Wait for volume of persistentvolumeclaim 0 condition BackingImageIncompatible to be True    reason=BackingImageVirtualSizeTooLarge

Test Backing Image Manager Reloaded After Disk Configuration Drift
    [Documentation]    Validates that the backing image manager pod is restarted after the
    ...                disk configuration drift is resolved, so kubelet re-attaches the
    ...                updated filesystem to the pod.
    ...
    ...                Disk configuration drift is simulated by bind mounting an empty
    ...                directory over the default disk path. The backing image manager
    ...                pod keeps the original mount, so removing the bind mount brings
    ...                the disk back with the same UUID.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/14111
    [Teardown]    Run Keywords
    ...    Run command on node    0    mountpoint -q /var/lib/longhorn && umount /var/lib/longhorn || true
    ...    AND    Run command on node    0    rmdir /var/tmp/disk-drift || true
    ...    AND    Cleanup test resources
    Given Create backing image bi    url=https://longhorn-backing-image.s3.dualstack.us-west-1.amazonaws.com/parrot.qcow2    minNumberOfCopies=3
    And Record node 0 default disk uuid
    And Run command and wait for output
    ...    kubectl get backingimages.longhorn.io bi -n longhorn-system -o jsonpath='{.status.diskFileStatusMap.${recorded_disk_uuid}.state}'
    ...    ready

    When Run command on node    0    mkdir /var/tmp/disk-drift && mount --bind /var/tmp/disk-drift /var/lib/longhorn
    Then Wait for node 0 filesystem disk unschedulable
    And Run command and wait for output
    ...    kubectl get backingimages.longhorn.io bi -n longhorn-system -o jsonpath='{.status.diskFileStatusMap.${recorded_disk_uuid}.state}'
    ...    unknown

    When Run command on node    0    umount /var/lib/longhorn && rmdir /var/tmp/disk-drift
    Then Wait for node 0 filesystem disk schedulable
    And Wait for backing image manager pod on node 0 recreated
    And Run command and wait for output
    ...    kubectl get backingimages.longhorn.io bi -n longhorn-system -o jsonpath='{.status.diskFileStatusMap.${recorded_disk_uuid}.state}'
    ...    ready

    When Create volume 0 with    backingImage=bi
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    Then Check volume 0 data is intact

Test No Unlimited Retry For Permanently Dead V1 Backing Image
    [Documentation]    Validates that Longhorn stops endlessly retrying to recover a v1 backing
    ...                image that lost all file copies and whose download URL is invalid.
    ...
    ...                1. Create a v1 backing image with 3 copies
    ...                2. Change its download URL to an invalid one
    ...                3. Remove the backing image files on all nodes so all copies are lost
    ...                4. Wait for the recovery attempts to start and then give up
    ...                5. Verify no backing image data source pod is retrying and the
    ...                   longhorn-manager logs are no longer flooded with errors of the backing image
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/14105
    Given Create backing image bi-dead    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2    dataEngine=v1    minNumberOfCopies=3
    And Wait for all disk file status of backing image bi-dead are ready

    When Update backing image bi-dead sourceParameters to {"url":"https://longhorn-backing-image.s3-us-west-1.amazonaws.com/non-existent-image.qcow2"}
    And Remove backing image bi-dead files on node 0
    And Remove backing image bi-dead files on node 1
    And Remove backing image bi-dead files on node 2
    # give the controller time to detect the loss and exhaust its retries
    Then Sleep    300

    ${error_count} =    Count longhorn manager error logs of backing image bi-dead in the last 120 seconds
    Should Be True    ${error_count} <= 3
    ...    msg=Longhorn is still flooding logs for the dead backing image bi-dead (${error_count} error/warning lines in 120s)
    And Wait backing image data source pod terminated
