*** Settings ***
Documentation    Backup Test Cases

Test Tags    regression    backup

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/persistentvolume.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/backup.resource
Resource    ../keywords/backup_backing_image.resource
Resource    ../keywords/system_backup.resource
Resource    ../keywords/snapshot.resource
Resource    ../keywords/backupstore.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/node.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/host.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources without corrupting remote backupstore

*** Keywords ***
# Reset backup target from remote AWS S3 to local RustFS backup store before cleaning up resources
# to avoid deleting the existing backup on AWS S3
Cleanup test resources without corrupting remote backupstore
    Set default backupstore
    Cleanup test resources

Set up v2 test environment
    Set up test environment
    Enable v2 data engine and add block disks

Backup target could not be changed when DR volume exist
    Set setting backup-target to random.backup.target will fail

*** Test Cases ***
Test Backup During Active IO
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12140
    ...    Concurrent backup/restore during active I/O
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    # active io in the background
    And Keep writing data to pod 0
    # write another file for data integrity check
    # this file won't be overwritten by the active io
    And Write 100 MB data to file data.txt in pod 0
    And Record file data.txt checksum in pod 0 as checksum 0
    And Create backup 0 for volume 0

    When Create volume 1 from backup 0 of volume 0
    And Wait for volume 1 restoration from backup 0 of volume 0 start
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data.txt checksum matches checksum 0

Test Backup Volume List
    [Documentation]    Test Backup Volume List
    ...    We want to make sure that an error when listing a single backup volume
    ...    does not stop us from listing all the other backup volumes. Otherwise a
    ...    single faulty backup can block the retrieval of all known backup volumes.
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Create volume 1 with    dataEngine=${DATA_ENGINE}
    And Attach volume 1
    And Wait for volume 1 healthy

    When Create backup 0 for volume 0
    And Create backup 1 for volume 1
    Then Verify backup list contains no error for volume 0
    And Verify backup list contains no error for volume 1
    And Wait for backup 0 of volume 0 to exist in backup list
    And Wait for backup 1 of volume 1 to exist in backup list

    When Place file backup_1234@failure.cfg into the backups folder of volume 0
    Then Verify backup list contains no error for volume 0
    And Verify backup list contains no error for volume 1
    And Wait for backup 0 of volume 0 to exist in backup list
    And Wait for backup 1 of volume 1 to exist in backup list

    And Delete backup volume 0
    And Delete backup volume 1

Test Incremental Restore
    [Tags]    dr-volume
    [Documentation]    Test restore from disaster recovery volume (incremental restore)
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data 0 to volume 0
    And Create backup 0 for volume 0

    When Create DR volume 1 from backup 0 of volume 0   dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 0 of volume 0 completed
    And Create DR volume 2 from backup 0 of volume 0   dataEngine=${DATA_ENGINE}
    And Wait for volume 2 restoration from backup 0 of volume 0 completed
    And Create DR volume 3 from backup 0 of volume 0   dataEngine=${DATA_ENGINE}
    And Wait for volume 3 restoration from backup 0 of volume 0 completed

    Then Create snapshot 0 of volume 1 will fail
    And Backup target could not be changed when DR volume exist

    When Activate DR volume 1
    And Attach volume 1
    And Wait for volume 1 healthy
    Then Check volume 1 data is backup 0 of volume 0


    When Write data 1 to volume 0
    And Create backup 1 for volume 0
    # Wait for DR volume 2 incremental restoration completed
    Then Wait for volume 2 restoration from backup 1 of volume 0 completed
    And Activate DR volume 2
    And Attach volume 2
    And Wait for volume 2 healthy
    And Check volume 2 data is backup 1 of volume 0

    When Write data 2 to volume 0
    And Create backup 2 for volume 0
    # Wait for DR volume 3 incremental restoration completed
    Then Wait for volume 3 restoration from backup 2 of volume 0 completed
    And Activate DR volume 3
    And Attach volume 3
    And Wait for volume 3 healthy
    And Check volume 3 data is backup 2 of volume 0
    And Detach volume 3
    And Wait for volume 3 detached

    When Create persistentvolume for volume 3
    And Create persistentvolumeclaim for volume 3
    And Create pod 0 using volume 3
    Then Wait for pod 0 running
    And Delete pod 0
    And Delete persistentvolumeclaim for volume 3
    And Delete persistentvolume for volume 3

Test DR Volume Restore Retries When Backupstore Lock Is Held
    [Tags]    dr-volume
    [Documentation]
    ...    Verify that a standby DR volume retries the restore instead of becoming
    ...    faulted when the backupstore holds a deletion lock that blocks the lock
    ...    the restore needs to acquire.
    ...
    ...    The deletion lock is placed before the DR volume is created, so the
    ...    restore is guaranteed to hit the lock contention.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/13685
    Given Get test start time
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data 0 2048 MB to volume 0
    And Create backup 0 for volume 0

    When Create deletion lock in backupstore for volume 0
    TRY
        And Create DR volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
        Then Check volume 1 kept in not faulted for 30 seconds
        And Wait Until Keyword Succeeds    60s    5s
        ...    Any app=longhorn-manager Pods Log Should Have Ignored failed locked restore error After Test Start
    FINALLY
        Delete deletion lock in backupstore for volume 0
    END

    Then Wait for volume 1 restoration from backup 0 of volume 0 completed
    When Activate DR volume 1
    And Attach volume 1
    And Wait for volume 1 healthy
    Then Check volume 1 data is backup 0 of volume 0

Test Uninstallation With Backups
    [Tags]    uninstall
    [Documentation]    Test uninstall Longhorn with backups
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data 0 to volume 0
    And Create backup 0 for volume 0

    When Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed

    Then Install Longhorn

Test Cleanup Snapshot With The Global Setting After Backup Completed
    [Tags]    snapshot
    [Documentation]    Test cleanup snapshot with the global setting after backup completed
    ...    Issue: https://github.com/longhorn/longhorn/issues/9213
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy

    When Write data 0 to volume 0
    And Create backup 0 for volume 0
    And Check snapshot for backup 0 of volume 0 exists

    When Setting auto-cleanup-snapshot-after-on-demand-backup-completed is set to true
    And Write data 1 to volume 0
    And Create backup 1 for volume 0
    And Check snapshot for backup 1 of volume 0 not exist
    And Setting auto-cleanup-snapshot-after-on-demand-backup-completed is set to false

Test Backupstore With Existing Backups
    [Tags]    system-backup
    [Documentation]    https://github.com/longhorn/longhorn/issues/11337
    Given Reset default backupstore
    When Set backupstore url to s3://longhorn-test-backupstore@us-east-1/
    And Set backupstore secret to host-provider-cred-secret
    And Set backupstore poll interval to 30 seconds
    Then Wait for backupstore ready
    # the existing backup in the backup store is called test-backup
    And Wait for backup test-backup ready
    # backup backing image name will change every time it's synced by the remote backup store
    # it's impossible to validate it by a given name
    # https://github.com/longhorn/longhorn/issues/11355
    And Wait for backing image backup for backing image bi ready
    # the existing system backup in the backup store is called system-backup
    And Wait for system backup system-backup ready

Backup Older Snapshot When Newer Snapshot Backup Exists
    [Documentation]
    ...    This test verifies that a volume can successfully create a backup from
    ...    an older snapshot even after a newer snapshot had already been backed
    ...    up.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/11461
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy
    And Create snapshot 0 of volume 0
    And Write data to volume 0
    And Create snapshot 1 of volume 0
    And Validate snapshot 0 is parent of snapshot 1 in volume 0 snapshot list
    And Create backup 0 for volume 0    snapshot_id=1
    And Verify backup list contains no error for volume 0

    When Create backup 1 for volume 0    snapshot_id=0
    Then Verify backup list contains no error for volume 0

Test DR Volume Backup Block Size
    [Tags]    dr-volume
    [Documentation]
    ...    Verify the DR volume's backup block size should be always set from the latest backup.
    ...
    ...    https://github.com/longhorn/longhorn/issues/11580
    Given Create volume 0 with    size=2Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}    backupBlockSize=16Mi
    And Attach volume 0
    And Wait for volume 0 healthy
    And Create backup 0 for volume 0

    When Create DR volume 1 from backup 0 of volume 0   dataEngine=${DATA_ENGINE}
    And DR volume 1 setting backupBlockSize should be 16Mi

SnapshotBack Proxy Request Should Be Sent To Correct Instance-Manager Pod
    [Tags]    node-drain
    [Documentation]
    ...    Verify snapshot backup goes to the correct instance-manager pod.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/12475
    ...
    ...    - 1. Enable v1 and v2 data engines
    ...    - 2. Drain node 1 and 2, and create v1 and v2 volumes on node 0
    ...    - 3. Back up v1 and v2 volumes. The v1/v2 volume backup should be handled by v1/v2 IM pod
    [Setup]    Set up v2 test environment
    Given Force drain node 1
    And Force drain node 2

    And Create volume 0 with    dataEngine=v1   numberOfReplicas=1
    And Attach volume 0 to node 0
    And Write data 0 128 MB to volume 0
    And Create volume 1 with    dataEngine=v2   numberOfReplicas=1
    And Attach volume 1 to node 0
    And Write data 1 128 MB to volume 1

    When Get test start time
    And Create backup 0 for volume 0
    And Verify v1 instance manager log on node 0 contain backup after test start
    And Verify v2 instance manager log on node 0 not contain backup after test start
    Then Get test start time
    And Create backup 1 for volume 1
    And Verify v2 instance manager log on node 0 contain backup after test start
    And Verify v1 instance manager log on node 0 not contain backup after test start

Test Deleting Backup While Volume Restoration
    [Documentation]
    ...    Verify that deleting a backup while a volume is being restored from
    ...    that backup does not break the in-progress restoration. The restoration
    ...    should still complete successfully and the restored data should be intact.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6138
    ...           https://github.com/longhorn/longhorn/issues/7584
    ...
    ...    Steps:
    ...    1. Create a PVC and a workload (deployment) to use that PVC.
    ...    2. Write data.bin to the workload and record the checksum.
    ...    3. Create a backup.
    ...    4. Restore a volume from the backup.
    ...    5. Wait for the restoration to start.
    ...    6. While the restoration is still in progress, delete the backup.
    ...    7. Wait for the restoration to complete.
    ...    8. Wait for the restored volume to be detached.
    ...    9. Create PV/PVC for the restored volume and create a pod to use it.
    ...    10. Check the data integrity of the data.bin file.
    ...    11. Create a new backup.
    ...    12. Restore a volume from the backup.
    ...    13. Wait for the restoration to complete.
    ...    14. Wait for the restored volume to be detached.
    ...    15. Create PV/PVC for the restored volume and create a pod to use it.
    ...    16. Check the data integrity of the data.bin file.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy

    When Write 1024 MB data to file data.bin in deployment 0
    And Record file data.bin checksum in deployment 0 as checksum 0
    And Create backup 0 for deployment 0 volume

    And Create volume 1 from deployment 0 volume backup 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 0 of deployment 0 volume start
    And Delete backup 0 of deployment 0 volume

    Then Wait for volume 1 restoration to complete
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    And Check pod 1 file data.bin checksum matches checksum 0

    When Create backup 1 for deployment 0 volume
    Then Create volume 2 from deployment 0 volume backup 1    dataEngine=${DATA_ENGINE}
    And Wait for volume 2 restoration to complete
    And Wait for volume 2 detached
    And Create persistentvolume for volume 2
    And Create persistentvolumeclaim for volume 2
    And Create pod 2 using volume 2
    And Wait for pod 2 running
    And Check pod 2 file data.bin checksum matches checksum 0

Test Corrupting Source Replica While Backup Creation
    [Documentation]    Verify that corrupting the source replica while a backup is in progress causes
    ...    a backup error, and that the volume recovers, and a subsequent backup
    ...    can be successfully restored with data integrity.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6138#issuecomment-1708355748
    ...
    ...    Steps:
    ...    1. Create and attach a volume
    ...    2. Write some data to the volume
    ...    3. Create a backup for the volume without waiting for completion
    ...    4. Wait for the backup creation to be started (backup state == InProgress)
    ...    5. While backing creation is still in progress,
    ...       corrupt the backup's source replica to make the backup to be marked as Error
    ...       Since the source replica is randomly selected when creating backup,
    ...       e.g., backup.status.replicaAddress: tcp://10.42.2.16:20001,
    ...       the instance manager with IP 10.42.2.16 will be the source replica for this backup.
    ...       We can delete all the instance manager to simulate the source replica corruption.
    ...       This will cause the backup to be marked as Error.
    ...    6. The backup should be marked as Error
    ...    7. Wait for the volume to be re-attached and become healthy
    ...    8. Delete the Error backup and verify the volume is still healthy
    ...       (Issue: https://github.com/longhorn/longhorn/issues/7575)
    ...    9. Create one more backup for the volume
    ...    10. Restore a volume from the backup
    ...    11. Attach the restored volume and verify the data checksum matches
    Given Create volume 0 with    size=3Gi    numberOfReplicas=3    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0

    When Create backup 0 for volume 0    wait=False
    And Wait for volume 0 backup to be in progress
    And Delete ${DATA_ENGINE} instance manager on node 0
    And Delete ${DATA_ENGINE} instance manager on node 1
    And Delete ${DATA_ENGINE} instance manager on node 2
    Then Verify backup list contains errors for volume 0
    And Wait for volume 0 attached
    And Wait for volume 0 healthy

    When Delete all backups
    Then Check volume 0 kept in healthy

    When Create backup 1 for volume 0
    And Create volume 1 from backup 1 of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 1 of volume 0 completed
    And Attach volume 1
    And Wait for volume 1 healthy
    Then Check volume 1 data is backup 1 of volume 0

Test Concurrent Backup Creation
    [Documentation]
    ...    Verify that multiple backups created concurrently from different snapshots
    ...    and volumes produce correct and independent restore results.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6138#issuecomment-1879309192
    ...
    ...    Steps:
    ...    1. Create 2 deployments
    ...    2. Write 1Gi data to file data.bin in both deployment pods, record checksums as checksum 0 and 1
    ...    3. Take snapshot 0 for deployment 0 volume, snapshot 1 for deployment 1 volume
    ...    4. Overwrite data.bin in both deployment pods with new 1Gi data, record as checksum 2 and 3
    ...    5. Take snapshot 2 for deployment 0 volume, snapshot 3 for deployment 1 volume
    ...    6. Create backup 0 from snapshot 0 (deployment 0), backup 1 from snapshot 1 (deployment 1),
    ...       backup 2 from snapshot 2 (deployment 0), backup 3 from snapshot 3 (deployment 1),
    ...       backup 4 directly from deployment 0, backup 5 directly from deployment 1 — all without waiting
    ...    7-12. Restore each backup to a new volume with a pod and verify data integrity

    # Step 1: Create deployments
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    sc_name=longhorn-test
    And Create persistentvolumeclaim 1    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Create deployment 1 with persistentvolumeclaim 1
    And Wait for volume of deployment 0 attached and healthy
    And Wait for volume of deployment 1 attached and healthy

    # Step 2: Write initial 1Gi data and record checksums
    And Write 1024 MB data to file data.bin in deployment 0
    And Record file data.bin checksum in deployment 0 as checksum 0
    And Write 1024 MB data to file data.bin in deployment 1
    And Record file data.bin checksum in deployment 1 as checksum 1

    # Step 3: Take first snapshots
    And Create snapshot 0 for deployment 0 volume
    And Create snapshot 1 for deployment 1 volume

    # Step 4: Overwrite data and record new checksums
    And Write 1024 MB data to file data.bin in deployment 0
    And Record file data.bin checksum in deployment 0 as checksum 2
    And Write 1024 MB data to file data.bin in deployment 1
    And Record file data.bin checksum in deployment 1 as checksum 3

    # Step 5: Take second snapshots
    And Create snapshot 2 for deployment 0 volume
    And Create snapshot 3 for deployment 1 volume

    # Step 6: Create all backups concurrently without waiting
    And Create backup 0 for deployment 0 volume    wait=False    snapshot_id=0
    And Create backup 1 for deployment 1 volume    wait=False    snapshot_id=1
    And Create backup 2 for deployment 0 volume    wait=False    snapshot_id=2
    And Create backup 3 for deployment 1 volume    wait=False    snapshot_id=3
    And Create backup 4 for deployment 0 volume    wait=False
    And Create backup 5 for deployment 1 volume    wait=False

    # Wait for all backups to complete
    And Wait for backup 0 of deployment 0 volume to exist in backup list
    And Wait for backup 1 of deployment 1 volume to exist in backup list
    And Wait for backup 2 of deployment 0 volume to exist in backup list
    And Wait for backup 3 of deployment 1 volume to exist in backup list
    And Wait for backup 4 of deployment 0 volume to exist in backup list
    And Wait for backup 5 of deployment 1 volume to exist in backup list

    # Step 7: Restore volume 0 from backup 0 (snapshot 0 of deployment 0) → checksum 0
    When Create volume 0 from deployment 0 volume backup 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 0 restoration from backup 0 of deployment 0 volume completed
    And Wait for volume 0 detached
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    Then Check pod 0 file data.bin checksum matches checksum 0

    # Step 8: Restore volume 1 from backup 1 (snapshot 1 of deployment 1) → checksum 1
    When Create volume 1 from deployment 1 volume backup 1    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 1 of deployment 1 volume completed
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data.bin checksum matches checksum 1

    # Step 9: Restore volume 2 from backup 2 (snapshot 2 of deployment 0) → checksum 2
    When Create volume 2 from deployment 0 volume backup 2    dataEngine=${DATA_ENGINE}
    And Wait for volume 2 restoration from backup 2 of deployment 0 volume completed
    And Wait for volume 2 detached
    And Create persistentvolume for volume 2
    And Create persistentvolumeclaim for volume 2
    And Create pod 2 using volume 2
    And Wait for pod 2 running
    Then Check pod 2 file data.bin checksum matches checksum 2

    # Step 10: Restore volume 3 from backup 3 (snapshot 3 of deployment 1) → checksum 3
    When Create volume 3 from deployment 1 volume backup 3    dataEngine=${DATA_ENGINE}
    And Wait for volume 3 restoration from backup 3 of deployment 1 volume completed
    And Wait for volume 3 detached
    And Create persistentvolume for volume 3
    And Create persistentvolumeclaim for volume 3
    And Create pod 3 using volume 3
    And Wait for pod 3 running
    Then Check pod 3 file data.bin checksum matches checksum 3

    # Step 11: Restore volume 4 from backup 4 (direct backup of deployment 0) → checksum 2
    When Create volume 4 from deployment 0 volume backup 4    dataEngine=${DATA_ENGINE}
    And Wait for volume 4 restoration from backup 4 of deployment 0 volume completed
    And Wait for volume 4 detached
    And Create persistentvolume for volume 4
    And Create persistentvolumeclaim for volume 4
    And Create pod 4 using volume 4
    And Wait for pod 4 running
    Then Check pod 4 file data.bin checksum matches checksum 2

    # Step 12: Restore volume 5 from backup 5 (direct backup of deployment 1) → checksum 3
    When Create volume 5 from deployment 1 volume backup 5    dataEngine=${DATA_ENGINE}
    And Wait for volume 5 restoration from backup 5 of deployment 1 volume completed
    And Wait for volume 5 detached
    And Create persistentvolume for volume 5
    And Create persistentvolumeclaim for volume 5
    And Create pod 5 using volume 5
    And Wait for pod 5 running
    Then Check pod 5 file data.bin checksum matches checksum 3

Test Backup Creation And Deletion At The Same Time
    [Documentation]
    ...    Verify that deleting a completed backup while another backup of the
    ...    same volume is still in progress does not interfere with the in-progress
    ...    backup. The in-progress backup should complete successfully and the
    ...    restored data should be intact.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6138#issuecomment-1879309192
    ...
    ...    Steps:
    ...    1. Create a deployment to use a Longhorn volume.
    ...    2. Write file1.bin to the deployment and record the checksum.
    ...    3. Create backup 0 and wait for completion.
    ...    4. Write file2.bin to the deployment and record the checksum.
    ...    5. Create backup 1 without waiting for completion.
    ...    6. Delete backup 0 while backup 1 is still in progress.
    ...    7. Wait for backup 1 to complete.
    ...    8. Restore a volume from backup 1.
    ...    9. Check the data integrity of both file1.bin and file2.bin.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 attached and healthy

    # Write file1.bin and take a complete backup
    When Write 512 MB data to file file1.bin in deployment 0
    And Record file file1.bin checksum in deployment 0 as checksum 0
    And Create backup 0 for deployment 0 volume
    And Wait for backup 0 of deployment 0 volume to exist in backup list

    # Write file2.bin, start backup 1 without waiting, then immediately delete backup 0
    And Write 512 MB data to file file2.bin in deployment 0
    And Record file file2.bin checksum in deployment 0 as checksum 1
    And Create backup 1 for deployment 0 volume    wait=False
    And Delete backup 0 of deployment 0 volume

    # Wait for backup 1 to finish, then restore and verify both files
    And Wait for backup 1 of deployment 0 volume to exist in backup list
    When Create volume 0 from deployment 0 volume backup 1    dataEngine=${DATA_ENGINE}
    And Wait for volume 0 restoration from backup 1 of deployment 0 volume completed
    And Wait for volume 0 detached
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    Then Check pod 0 file file1.bin checksum matches checksum 0
    And Check pod 0 file file2.bin checksum matches checksum 1

Test Restoring Volume From Corrupted Backup
    [Documentation]
    ...    Verify that restoring a volume from a corrupted backup cfg file results
    ...    in the restored volume staying in a Detached and Faulted state.
    ...    1. Create and attach a volume
    ...    2. Write data to the volume
    ...    3. Create backup 0 and wait for completion
    ...    4. Verify no errors in backup list
    ...    5. Corrupt the backup 0 cfg file on the backupstore
    ...    6. Restore a volume from backup 0 — the volume should enter Faulted state
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    And Create backup 0 for volume 0

    When Corrupt backup 0 cfg file of volume 0
    And Create volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    Then Check volume 1 kept in faulted

Test Restoring Volume From Backup With Missing Blocks
    [Documentation]
    ...    Verify that restoring a volume from a backup with missing blocks results
    ...    in the restored volume entering a Faulted state, and that a subsequent
    ...    clean backup can be successfully restored with correct data integrity.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/6138#issuecomment-1879309192
    ...
    ...    Steps:
    ...    1. Create and attach a volume
    ...    2. Write data to the volume
    ...    3. Create backup 0 and wait for completion
    ...    4. Corrupt backup 0 by randomly deleting a block from the backupstore
    ...    5. Restore a volume from backup 0 — the volume should enter Faulted state
    ...    6. Create backup 1 from the original volume
    ...    7. Restore a volume from backup 1 and check data integrity
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data to volume 0
    And Create backup 0 for volume 0

    When Delete random backup block of volume 0
    Then Create volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 faulted
    And Check volume 1 kept in faulted

    When Create backup 1 for volume 0    backupMode=full
    And Create volume 2 from backup 1 of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 2 restoration from backup 1 of volume 0 completed
    And Wait for volume 2 detached
    And Attach volume 2
    And Wait for volume 2 healthy
    Then Check volume 2 data is backup 1 of volume 0

Test Creating Backup With Corrupted Backup Volume Config
    [Documentation]
    ...    Verify that creating a backup after the backup volume's volume.cfg is
    ...    corrupted does not crash instance-manager, and the volume stays healthy
    ...    with its data intact.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/13790
    ...
    ...    Steps:
    ...    1. Create and attach 3 volumes. Write some data to each volume
    ...    2. Create a backup for each volume
    ...    3. Corrupt volume 0's volume.cfg by replacing its content with `not-json`
    ...    4. Create another backup for each volume
    ...    5. Check instance-manager doesn't restart
    ...    6. Check all volumes are still healthy and the data integrity
    FOR    ${i}    IN RANGE    3
        Given Create volume ${i} with    dataEngine=${DATA_ENGINE}
        And Attach volume ${i}
        And Wait for volume ${i} healthy
        And Write data to volume ${i}
    END

    And Create backup 0 for volume 0
    When Corrupt volume.cfg of volume 0 with invalid JSON
    And Create backup 1 for volume 0    wait=False
    And Verify backup list contains errors for volume 0

    Then Check instance manager pods of data engine ${DATA_ENGINE} did not restart
    FOR    ${i}    IN RANGE    3
        And Wait for volume ${i} healthy
        And Check volume ${i} data is intact
    END

Test Backup On Cluster With Drained Nodes
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12562
    ...    Verify that backups can be created successfully on a cluster where nodes
    ...    are drained and have Longhorn scheduling disabled.
    ...    1. Force drain node 0 and node 1
    ...    2. Disable node 0 and node 1 Longhorn scheduling
    ...    3. Create a volume with 1 replica and data engine ${DATA_ENGINE}
    ...    4. Attach the volume to node 2
    ...    5. Wait for the volume to become healthy
    ...    6. For each of 10 iterations: write 100 MB data, create a backup, and wait for the backup to complete
    Given Force drain node 0
    And Force drain node 1
    And Disable node 0 scheduling
    And Disable node 1 scheduling
    And Create volume 0 with    numberOfReplicas=1    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 2
    And Wait for volume 0 healthy

    FOR    ${i}    IN RANGE    10
        And Write data ${i} 10 MB to volume 0
        Then Create backup ${i} for volume 0
    END

Test Volume Detach During Backup Creation
    [Documentation]    Verify that detaching a volume while a backup creation
    ...    is still in progress does not affect another attached and healthy
    ...    volume, and that data remains intact on both volumes after the
    ...    detached volume is reattached.
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/14017
    ...
    ...    Test steps:
    ...    1. Create and attach 2 volumes.
    ...    2. Write data to both volumes.
    ...    3. Create a backup for volume 0, and while the backup creation is
    ...       still in progress, detach volume 0.
    ...    4. Volume 1 should remain attached and healthy, and its data intact.
    ...    5. Reattach volume 0, and verify its data is intact.
    ...    6. Create another backup for volume 0.
    ...    7. Restore a volume from the backup.
    ...    8. Check the data integrity of the restored volume.
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Create volume 1 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Attach volume 1 to node 0
    And Wait for volume 0 healthy
    And Wait for volume 1 healthy
    And Write 2 GB data to volume 0
    And Write 2 GB data to volume 1

    When Create backup 0 for volume 0    wait=${False}
    And Wait for volume 0 backup to be in progress
    And Detach volume 0
    Then Wait for volume 0 detached

    And Wait for volume 1 healthy
    And Check volume 1 data is intact

    When Attach volume 0
    And Wait for volume 0 healthy
    Then Check volume 0 data is intact

    When Create backup 1 for volume 0
    And Create volume 2 from backup 1 of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 2 restoration from backup 1 of volume 0 completed
    And Wait for volume 2 detached
    And Attach volume 2
    And Wait for volume 2 healthy
    Then Check volume 2 data is backup 1 of volume 0

Test Backup Error When Snapshot Purged During Backup - Prune
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14724
    ...
    ...    Verify that deleting and purging a snapshot during its backup causes
    ...    the backup to fail with 'of the backup chain changed during the backup'
    ...    in prune scenario (volume head overwrites snapshot data, punching holes).
    ...
    ...    Snapshot chain:
    ...    - head (overwrites) -> snapshot 0
    ...
    ...    Test Steps:
    ...    - 1. Create a v1 volume (3 GiB, 1 replica) and attach it.
    ...    - 2. Write 2 GB random data to volume 0 (offset 0 to 2048 MB).
    ...    - 3. Create snapshot 0 of volume 0.
    ...    - 4. Write 2 GB random data again to volume head without creating a snapshot,
    ...         so that volume head completely overlaps snapshot 0 (prune condition).
    ...    - 5. Start an asynchronous backup of snapshot 0.
    ...    - 6. Wait for the backup to be in progress (> 0% progress).
    ...    - 7. While the backup is running, delete snapshot 0 and purge volume 0 snapshots.
    ...    - 8. Verify the backup ends in Error state with error message containing:
    ...         'of the backup chain changed during the backup'.
    [Tags]    snapshot
    Skip If    '${DATA_ENGINE}' == 'v2'    reason=This case applies to v1 data engine only. 
    Given Create volume 0 with    size=3Gi    numberOfReplicas=1    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0
    And Create snapshot 0 of volume 0
    And Write 2 GB data to volume 0

    When Create async backup 0 from snapshot 0 for volume 0
    And Wait for volume 0 backup to be in progress
    And Delete snapshot 0 of volume 0
    And Purge volume 0 snapshot
    Then Wait for backup of volume 0 failed with chain changed error

Test Backup Error When Snapshot Purged During Backup - Coalesce
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14724
    ...
    ...    Verify that deleting and purging a snapshot during its backup causes
    ...    the backup to fail with 'of the backup chain changed during the backup'
    ...    in coalesce scenario (child snapshot coalesced into target snapshot).
    ...
    ...    Snapshot chain:
    ...    - head -> snapshot 1 -> snapshot 0
    ...
    ...    Test Steps:
    ...    - 1. Create a v1 volume (3 GiB, 1 replica) and attach it.
    ...    - 2. Write 2 GB random data to volume 0 (offset 0 to 2048 MB).
    ...    - 3. Create snapshot 0 of volume 0.
    ...    - 4. Write 128 MB random data at offset 1920 MB (covering the last 128 MB
    ...         of the 2048 MB region: from 1920 to 2048 MB).
    ...    - 5. Create snapshot 1 (child snapshot of snapshot 0).
    ...    - 6. Start an asynchronous backup of snapshot 0.
    ...    - 7. Wait for the backup to be in progress (> 0% progress).
    ...    - 8. While the backup is running, delete snapshot 0 and purge volume 0 snapshots
    ...         (coalescing snapshot 1 data into snapshot 0 file).
    ...    - 9. Verify the backup ends in Error state with error message containing:
    ...         'of the backup chain changed during the backup'.
    [Tags]    snapshot
    Skip If    '${DATA_ENGINE}' == 'v2'    reason=This case applies to v1 data engine only.
    Given Create volume 0 with    size=3Gi    numberOfReplicas=1    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0
    And Create snapshot 0 of volume 0
    And Write 128 MB data to volume 0 at offset 1920
    And Create snapshot 1 of volume 0

    When Create async backup 0 from snapshot 0 for volume 0
    And Wait for volume 0 backup to be in progress
    And Delete snapshot 0 of volume 0
    And Purge volume 0 snapshot
    Then Wait for backup of volume 0 failed with chain changed error

Test Backup Success When Snapshot Purged During Backup - Oldest Ancestor
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14724
    ...
    ...    Verify that purging the oldest ancestor snapshot (which the backup
    ...    reads most data from) during the backup does NOT cause the backup to fail.
    ...
    ...    Snapshot chain:
    ...    - head -> x (snapshot 3) -> b (snapshot 2) -> m (snapshot 1) -> o (snapshot 0)
    ...
    ...    Test Steps:
    ...    - 1. Create a v1 volume (3 GiB, 1 replica) and attach it.
    ...    - 2. Write 2 GB random data to volume 0 (offset 0 to 2048 MB).
    ...    - 3. Create snapshot 0 of volume 0 (ancestor snapshot o).
    ...    - 4. Write 64 MB data at offset 0 (snapshot m).
    ...    - 5. Create snapshot 1 of volume 0.
    ...    - 6. Write 64 MB data at offset 64 (snapshot b).
    ...    - 7. Create snapshot 2 of volume 0.
    ...    - 8. Write 64 MB data at offset 128 (snapshot x, the backup target).
    ...    - 9. Create snapshot 3 of volume 0.
    ...    - 10. Record volume 0 checksum as checksum 0.
    ...    - 11. Write 256 MB data at offset 0 to volume head without creating a snapshot.
    ...    - 12. Start an asynchronous backup of snapshot 3 (snapshot x).
    ...    - 13. Wait for the backup to be in progress (> 0% progress).
    ...    - 14. While the backup is running, delete snapshot 0 (ancestor o) and purge volume 0 snapshot.
    ...    - 15. Verify the backup completes successfully (exists in backup list).
    ...    - 16. Restore the backup to volume 1 and verify its checksum matches checksum 0.
    [Tags]    snapshot
    Given Create volume 0 with    size=3Gi    numberOfReplicas=1    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0
    And Create snapshot 0 of volume 0
    And Write 64 MB data to volume 0 at offset 0
    And Create snapshot 1 of volume 0
    And Write 64 MB data to volume 0 at offset 64
    And Create snapshot 2 of volume 0
    And Write 64 MB data to volume 0 at offset 128
    And Create snapshot 3 of volume 0
    And Record volume 0 checksum as checksum 0
    And Write 256 MB data to volume 0 at offset 0

    When Create async backup 0 from snapshot 3 for volume 0
    And Wait for volume 0 backup to be in progress
    And Delete snapshot 0 of volume 0
    IF    "${DATA_ENGINE}" == "v1"
        And Purge volume 0 snapshot
    ELSE
        # v2 volume purge status is always null
        # so we can't monitor the purge status of a v2 volume to ensure the purge is completed
        And Purge volume 0 snapshot    wait=False
    END
    Then Wait for backup 0 of volume 0 to exist in backup list

    When Create volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 0 of volume 0 completed
    And Wait for volume 1 detached
    And Attach volume 1
    And Wait for volume 1 healthy
    Then Check volume 1 checksum matches checksum 0

Test Backup Success When Snapshot Purged During Backup - Parent Ancestor
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/14724
    ...
    ...    Verify that purging an older snapshot below the parent during the
    ...    backup does NOT cause the backup to fail.
    ...
    ...    Snapshot chain:
    ...    - head -> x (snapshot 2) -> b (snapshot 1) -> o (snapshot 0)
    ...
    ...    Test Steps:
    ...    - 1. Create a v1 volume (3 GiB, 1 replica) and attach it.
    ...    - 2. Write 2 GB random data to volume 0 (offset 0 to 2048 MB).
    ...    - 3. Create snapshot 0 of volume 0 (ancestor snapshot o).
    ...    - 4. Write 64 MB data at offset 0 (snapshot b).
    ...    - 5. Create snapshot 1 of volume 0.
    ...    - 6. Write 64 MB data at offset 64 (snapshot x, the backup target).
    ...    - 7. Create snapshot 2 of volume 0.
    ...    - 8. Record volume 0 checksum as checksum 0.
    ...    - 9. Write 256 MB data at offset 0 to volume head without creating a snapshot.
    ...    - 10. Start an asynchronous backup of snapshot 2 (snapshot x).
    ...    - 11. Wait for the backup to be in progress (> 0% progress).
    ...    - 12. While the backup is running, delete snapshot 0 (ancestor o) and purge volume 0 snapshot.
    ...    - 13. Verify the backup completes successfully (exists in backup list).
    ...    - 14. Restore the backup to volume 1 and verify its checksum matches checksum 0.
    [Tags]    snapshot
    Given Create volume 0 with    size=3Gi    numberOfReplicas=1    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0
    And Create snapshot 0 of volume 0
    And Write 64 MB data to volume 0 at offset 0
    And Create snapshot 1 of volume 0
    And Write 64 MB data to volume 0 at offset 64
    And Create snapshot 2 of volume 0
    And Record volume 0 checksum as checksum 0
    And Write 256 MB data to volume 0 at offset 0

    When Create async backup 0 from snapshot 2 for volume 0
    And Wait for volume 0 backup to be in progress
    And Delete snapshot 0 of volume 0
    IF    "${DATA_ENGINE}" == "v1"
        And Purge volume 0 snapshot
    ELSE
        # v2 volume purge status is always null
        # so we can't monitor the purge status of a v2 volume to ensure the purge is completed
        And Purge volume 0 snapshot    wait=False
    END
    Then Wait for backup 0 of volume 0 to exist in backup list

    When Create volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 0 of volume 0 completed
    And Wait for volume 1 detached
    And Attach volume 1
    And Wait for volume 1 healthy
    Then Check volume 1 checksum matches checksum 0
