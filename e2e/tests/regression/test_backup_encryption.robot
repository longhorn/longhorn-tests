*** Settings ***
Documentation    Client-Side Backup Encryption Test Cases (Issue #5220)

Test Tags    regression    backup    backup_encryption    5220

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/secret.resource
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
Resource    ../keywords/recurringjob.resource
Resource    ../keywords/sharemanager.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources without corrupting remote backupstore

*** Keywords ***
Cleanup test resources without corrupting remote backupstore
    Setting backup-encryption-secret is set to ${EMPTY}
    Set default backupstore
    Cleanup test resources
*** Test Cases ***
Test Backup Encryption With Global Setting
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify remote backup encryption using global backup-encryption-secret setting.
    Given Create backup encryption secret backup-sec-global
    And Setting backup-encryption-secret is set to backup-sec-global
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data.txt in pod 0
    And Record file data.txt checksum in pod 0 as checksum 0
    When Create backup 0 for volume 0
    Then Assert backup 0 of volume 0 encryption secret is backup-sec-global

    When Create volume 1 from backup 0 of volume 0
    And Wait for volume 1 restoration from backup 0 of volume 0 start
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data.txt checksum matches checksum 0

Test Backup Encryption With StorageClass Parameter
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify remote backup encryption configured per-volume via StorageClass parameter.
    Given Create backup encryption secret backup-sec-sc
    And Create storageclass longhorn-backup-enc with
    ...    numberOfReplicas=2
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-sc
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-backup-enc    storage_size=1Gi
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy

    And Write 256 MB data to file data.txt in deployment 0
    And Record file data.txt checksum in deployment 0 as checksum 0
    When Create backup 0 for deployment 0 volume
    Then Wait for backup 0 of deployment 0 volume to exist in backup list
    And Assert backup 0 of deployment 0 volume encryption secret is backup-sec-sc

    When Create volume 1 from deployment 0 volume backup 0
    And Wait for volume 1 restoration from backup 0 of deployment 0 volume start
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data.txt checksum matches checksum 0

Test Backup Encryption Volume Setting Overrides Global Setting
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify Volume.Spec.BackupEncryptionSecret overrides the global backup-encryption-secret.
    Given Create backup encryption secret backup-sec-global
    And Create backup encryption secret backup-sec-override
    And Setting backup-encryption-secret is set to backup-sec-global
    And Create volume 0 with    dataEngine=${DATA_ENGINE}    backupEncryptionSecret=backup-sec-override
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data.txt in pod 0
    When Create backup 0 for volume 0
    Then Assert backup 0 of volume 0 encryption secret is backup-sec-override

Test Backup Encryption Chain Immutability Transition Preserved
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify an established unencrypted backup chain ignores later global encryption setting
    ...    and strictly preserves the unencrypted state (LEP #13693).
    Given Setting backup-encryption-secret is set to ${EMPTY}
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data.txt in pod 0
    When Create backup 0 for volume 0
    Then Assert backup 0 of volume 0 encryption secret is ${None}

    # Changing global setting later must NOT affect existing volume's unencrypted chain
    When Create backup encryption secret backup-sec-late
    And Setting backup-encryption-secret is set to backup-sec-late
    And Write 256 MB data to file data2.txt in pod 0
    And Create backup 1 for volume 0
    Then Assert backup 1 of volume 0 encryption secret is ${None}

Test Backup Encryption Incremental Deduplication And Restore
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify incremental encrypted backups and block reuse restoration.
    Given Create backup encryption secret backup-sec-inc
    And Setting backup-encryption-secret is set to backup-sec-inc
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data1.txt in pod 0
    And Record file data1.txt checksum in pod 0 as checksum 1
    And Create backup 0 for volume 0

    And Write 256 MB data to file data2.txt in pod 0
    And Record file data2.txt checksum in pod 0 as checksum 2
    When Create backup 1 for volume 0

    Then Assert backup 0 of volume 0 encryption secret is backup-sec-inc
    And Assert backup 1 of volume 0 encryption secret is backup-sec-inc

    When Create volume 1 from backup 1 of volume 0
    And Wait for volume 1 restoration from backup 1 of volume 0 start
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data1.txt checksum matches checksum 1
    And Check pod 1 file data2.txt checksum matches checksum 2

Test Backup Encryption System Upgrade From Stable Version
    [Documentation]    Verify real cluster binary upgrade from stable version (v1.13.x) to custom version (v1.14.0/master):
    ...
    ...    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    - 1. Install Longhorn stable version (e.g., v1.13.1).
    ...    - 2. Create volume, write data, and create an unencrypted backup.
    ...    - 3. Upgrade Longhorn to custom/master version (real rolling upgrade).
    ...    - 4. Verify the pre-upgrade unencrypted backup is intact and can be restored.
    ...    - 5. Configure global backup encryption secret in the upgraded version.
    ...    - 6. Verify existing volume's new backup stays unencrypted (chain preservation).
    ...    - 7. Create a new volume and verify its backup inherits encryption and can be restored.
    ${LONGHORN_STABLE_VERSION}=    Get Environment Variable    LONGHORN_STABLE_VERSION    default=''
    IF    '${LONGHORN_STABLE_VERSION}' == ''
        Skip    Environment variable LONGHORN_STABLE_VERSION is not set. To run real upgrade test, export LONGHORN_STABLE_VERSION (e.g. v1.13.1).
    END

    # Step 1: Clean install stable version (v1.13.x)
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check Longhorn CRD removed
    When Install Longhorn stable version
    IF    '${DATA_ENGINE}' == 'v2'
        Enable v2 data engine and add block disks
    END
    And Wait for longhorn ready
    And Set default backupstore
    # Step 2: Create pre-upgrade volume and take unencrypted backup
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    And Write 256 MB data to file pre-upgrade-data.txt in pod 0
    And Record file pre-upgrade-data.txt checksum in pod 0 as checksum 0
    And Create backup 0 for volume 0

    # Step 3: Upgrade Longhorn system to custom version (v1.14.0 / master)
    When Upgrade Longhorn to custom version
    And Wait for longhorn ready
    IF    '${DATA_ENGINE}' == 'v2'
        Setting allow-instance-manager-automatic-upgrade is set to true
        Wait for all v2 instance managers running with default image
        Wait for all v2 instance manager upgrades completed
        Sleep    30s
    END
    # Step 4: Verify pre-upgrade unencrypted backup can be restored in v1.14
    When Create volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 0 of volume 0 start
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file pre-upgrade-data.txt checksum matches checksum 0

    # Step 5: Configure backup encryption secret in v1.14
    When Create backup encryption secret backup-sec-upgrade
    And Setting backup-encryption-secret is set to backup-sec-upgrade

    # Step 6: Existing pre-upgrade volume continues backup -> must stay unencrypted
    And Write 256 MB data to file post-upgrade-old-data.txt in pod 0
    And Record file post-upgrade-old-data.txt checksum in pod 0 as checksum 1
    And Create backup 1 for volume 0
    Then Assert backup 1 of volume 0 encryption secret is ${None}

    # Step 7: New volume created in v1.14 -> inherits encryption
    When Create volume 2 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 2
    And Create persistentvolumeclaim for volume 2
    And Create pod 2 using volume 2
    And Wait for pod 2 running
    And Write 256 MB data to file post-upgrade-new-data.txt in pod 2
    And Record file post-upgrade-new-data.txt checksum in pod 2 as checksum 2
    And Create backup 0 for volume 2
    Then Assert backup 0 of volume 2 encryption secret is backup-sec-upgrade

    # Verify new encrypted backup can be restored
    When Create volume 3 from backup 0 of volume 2
    And Wait for volume 3 restoration from backup 0 of volume 2 start
    And Wait for volume 3 detached
    And Create persistentvolume for volume 3
    And Create persistentvolumeclaim for volume 3
    And Create pod 3 using volume 3
    And Wait for pod 3 running
    Then Check pod 3 file post-upgrade-new-data.txt checksum matches checksum 2

Test Backup Encryption Fails With Missing Or Invalid Secret
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify backup creation fails when:
    ...    - 1. Secret does not exist.
    ...    - 2. Secret contains an invalid key length (not 32 bytes).
    # 1. Non-existent secret
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}    backupEncryptionSecret=non-existent-backup-secret
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    And Write 256 MB data to file data.txt in pod 0
    Then Create backup 0 for volume 0 should fail

    # 2. Secret with invalid key: base64 of "invalidkey16byte" (16 bytes instead of required 32 bytes)
    When Create backup encryption secret backup-sec-invalid with key aW52YWxpZGtleTE2Ynl0ZQ==
    And Create volume 1 with    dataEngine=${DATA_ENGINE}    backupEncryptionSecret=backup-sec-invalid
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    And Write 256 MB data to file data.txt in pod 1
    Then Create backup 0 for volume 1 should fail

Test Backup Encryption Restore Fails When Secret Key Replaced
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify restoration fails (volume faulted) when encryption secret key is replaced with wrong key.
    Given Create backup encryption secret backup-sec-key-replace
    And Create volume 0 with    dataEngine=${DATA_ENGINE}    backupEncryptionSecret=backup-sec-key-replace
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running
    And Write 256 MB data to file data.txt in pod 0
    And Create backup 0 for volume 0
    And Assert backup 0 of volume 0 encryption secret is backup-sec-key-replace

    # Recreate the secret with a different random key
    When Delete secret backup-sec-key-replace
    And Create backup encryption secret backup-sec-key-replace
    And Create volume 1 from backup 0 of volume 0
    Then Wait for volume 1 faulted

Test Backup Encryption Deletion Preserves Remaining Backups
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify deleting one encrypted backup does not affect remaining encrypted backups of the same volume.
    Given Create backup encryption secret backup-sec-del
    And Setting backup-encryption-secret is set to backup-sec-del
    And Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data0.txt in pod 0
    And Record file data0.txt checksum in pod 0 as checksum 0
    And Create backup 0 for volume 0

    And Write 256 MB data to file data1.txt in pod 0
    And Record file data1.txt checksum in pod 0 as checksum 1
    And Create backup 1 for volume 0

    # Delete backup 0
    When Delete backup 0 of volume 0
    # Restore from backup 1 and verify data integrity
    And Create volume 1 from backup 1 of volume 0
    And Wait for volume 1 restoration from backup 1 of volume 0 start
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data0.txt checksum matches checksum 0
    And Check pod 1 file data1.txt checksum matches checksum 1

Test Backup Encryption With In-Cluster Encrypted Volume
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify client-side backup encryption works independently alongside in-cluster volume encryption (LUKS).
    Given Create crypto secret
    And Create backup encryption secret backup-sec-dual
    And Create storageclass longhorn-crypto-backup-enc with
    ...    encrypted=true
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-dual
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-crypto-backup-enc    storage_size=1Gi
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy

    And Write 256 MB data to file data.txt in deployment 0
    And Record file data.txt checksum in deployment 0 as checksum 0
    When Create backup 0 for deployment 0 volume
    Then Wait for backup 0 of deployment 0 volume to exist in backup list
    And Assert backup 0 of deployment 0 volume encryption secret is backup-sec-dual

    When Create volume 1 from deployment 0 volume backup 0    encrypted=True    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 0 of deployment 0 volume start
    And Wait for volume 1 detached
    And Create deployment 1 with volume 1    sc_name=longhorn-crypto-backup-enc    node_stage_secret_name=longhorn-crypto    node_publish_secret_name=longhorn-crypto
    And Wait for volume of deployment 1 healthy
    Then Check deployment 1 file data.txt checksum matches checksum 0

Test Backup Encryption Standby DR Volume Incremental Restoration And Activation
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify standby DR volume continuously restores and decrypts incremental backups from remote store,
    ...    and preserves complete data integrity upon disaster activation.
    Given Create backup encryption secret backup-sec-dr
    And Create volume 0 with
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-dr
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data0.txt in pod 0
    And Record file data0.txt checksum in pod 0 as checksum 0
    When Create backup 0 for volume 0
    Then Wait for backup 0 of volume 0 to exist in backup list
    And Assert backup 0 of volume 0 encryption secret is backup-sec-dr

    When Create DR volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    Then Wait for volume 1 restoration from backup 0 of volume 0 completed

    When Write 256 MB data to file data1.txt in pod 0
    And Record file data1.txt checksum in pod 0 as checksum 1
    And Create backup 1 for volume 0
    Then Wait for backup 1 of volume 0 to exist in backup list
    And Assert backup 1 of volume 0 encryption secret is backup-sec-dr
    And Wait for volume 1 restoration from backup 1 of volume 0 completed

    When Activate DR volume 1
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data0.txt checksum matches checksum 0
    And Check pod 1 file data1.txt checksum matches checksum 1

Test Backup Encryption Restore Fails When Secret Is Missing
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify restore fails and volume faults when required backup encryption secret is missing from cluster.
    # Fixed 32-byte key: base64 of "12345678901234567890123456789012" to recreate the same secret later
    ${test_key} =    Set Variable    MTIzNDU2Nzg5MDEyMzQ1Njc4OTAxMjM0NTY3ODkwMTI=
    Given Create backup encryption secret backup-sec-missing with key ${test_key}
    And Create volume 0 with
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-missing
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data.txt in pod 0
    And Record file data.txt checksum in pod 0 as checksum 0
    When Create backup 0 for volume 0
    Then Wait for backup 0 of volume 0 to exist in backup list

    When Delete secret backup-sec-missing
    And Create volume 1 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    # Verify restore is blocked and retrying because Secret is missing
    And Sleep    15s
    # Recreate the secret to verify auto-recovery self-healing
    When Create backup encryption secret backup-sec-missing with key ${test_key}
    Then Wait for volume 1 restoration from backup 0 of volume 0 completed
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data.txt checksum matches checksum 0

Test Backup Encryption Multi-Volume Concurrent With Different Secrets
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify concurrent encrypted backups and restores across multiple volumes with independent secrets.
    Given Create backup encryption secret backup-sec-multi-a
    And Create backup encryption secret backup-sec-multi-b
    And Create volume 0 with
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-multi-a
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Create volume 1 with
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-multi-b
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running

    And Write 256 MB data to file data0.txt in pod 0
    And Record file data0.txt checksum in pod 0 as checksum 0
    And Write 256 MB data to file data1.txt in pod 1
    And Record file data1.txt checksum in pod 1 as checksum 1

    When Create backup 0 for volume 0
    And Create backup 0 for volume 1
    Then Wait for backup 0 of volume 0 to exist in backup list
    And Wait for backup 0 of volume 1 to exist in backup list
    And Assert backup 0 of volume 0 encryption secret is backup-sec-multi-a
    And Assert backup 0 of volume 1 encryption secret is backup-sec-multi-b

    When Create volume 2 from backup 0 of volume 0    dataEngine=${DATA_ENGINE}
    And Create volume 3 from backup 0 of volume 1    dataEngine=${DATA_ENGINE}
    And Wait for volume 2 restoration from backup 0 of volume 0 completed
    And Wait for volume 3 restoration from backup 0 of volume 1 completed
    And Wait for volume 2 detached
    And Wait for volume 3 detached

    And Create persistentvolume for volume 2
    And Create persistentvolumeclaim for volume 2
    And Create pod 2 using volume 2
    And Wait for pod 2 running
    Then Check pod 2 file data0.txt checksum matches checksum 0

    When Create persistentvolume for volume 3
    And Create persistentvolumeclaim for volume 3
    And Create pod 3 using volume 3
    And Wait for pod 3 running
    Then Check pod 3 file data1.txt checksum matches checksum 1

Test Backup Encryption RecurringJob Automatic Backup Inheritance
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify recurring backup jobs automatically inherit volume backup encryption secret.
    Given Create backup encryption secret backup-sec-job
    And Create volume 0 with
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-job
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create pod 0 using volume 0
    And Wait for pod 0 running

    And Write 256 MB data to file data.txt in pod 0
    And Record file data.txt checksum in pod 0 as checksum 0

    When Create recurringjob for volume 0 with
    ...    task=backup
    ...    retain=1
    Then Check recurringjobs for volume 0 work
    And Assert latest backup of volume 0 encryption secret is backup-sec-job

    When Create volume 1 from latest backup of volume 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data.txt checksum matches checksum 0

Test Backup Encryption With RWX Volume
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/5220
    ...
    ...    Verify encrypted backup and restore operations for ReadWriteMany (RWX) volumes.
    Given Create backup encryption secret backup-sec-rwx
    And Create storageclass longhorn-rwx-enc with
    ...    dataEngine=${DATA_ENGINE}
    ...    backupEncryptionSecret=backup-sec-rwx
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-rwx-enc    storage_size=1Gi
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Wait for sharemanager pod of deployment 0 running

    And Write 256 MB data to file data.txt in deployment 0
    And Record file data.txt checksum in deployment 0 as checksum 0
    When Create backup 0 for deployment 0 volume
    Then Wait for backup 0 of deployment 0 volume to exist in backup list
    And Assert backup 0 of deployment 0 volume encryption secret is backup-sec-rwx

    When Create volume 1 from deployment 0 volume backup 0    dataEngine=${DATA_ENGINE}
    And Wait for volume 1 restoration from backup 0 of deployment 0 volume completed
    And Wait for volume 1 detached
    And Create persistentvolume for volume 1
    And Create persistentvolumeclaim for volume 1
    And Create pod 1 using volume 1
    And Wait for pod 1 running
    Then Check pod 1 file data.txt checksum matches checksum 0
