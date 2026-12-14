*** Settings ***
Documentation    Negative Test Cases

Test Tags    manual    negative

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/backing_image.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/k8s.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/sharemanager.resource
Resource    ../keywords/network.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Test Cases ***
Test Longhorn Components Recovery
    [Tags]    backing-image
    [Documentation]    -- Manual test plan --
    ...                Test data setup:
    ...                    Deploy Longhorn on a 3 nodes cluster.
    ...                    Create volume 0 using Longhorn API.
    ...                    Create volume 1 with backing image.
    ...                    Create a RWO volume using the Longhorn storage class(deployment 0)
    ...                    Create a RWX volume using the Longhorn storage class(deployment 1)
    ...
    ...                    Write some data in all the volumes created and record the data.
    ...                    Have all the volumes in attached state.
    ...
    ...                Test steps:
    ...                    Delete one pod of all the Longhorn components like longhorn-manager, ui, csi components etc and verify they are able to recover.
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write data to volume 0

    When Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Write 100 MB data to file data.txt in deployment 0

    When Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2
    And Create volume 1 with    backingImage=bi
    And Attach volume 1
    And Wait for volume 1 healthy
    And Write data to volume 1

    When Create storageclass longhorn-test-1 with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 1    volume_type=RWX    sc_name=longhorn-test-1
    And Create deployment 1 with persistentvolumeclaim 1
    And Write 100 MB data to file data.txt in deployment 1

    When Delete Longhorn DaemonSet longhorn-csi-plugin pod on node 1
    And Delete Longhorn Deployment csi-attacher pod on node 1
    And Delete Longhorn Deployment csi-provisioner pod on node 1
    And Delete Longhorn Deployment csi-resizer pod on node 1
    And Delete Longhorn Deployment csi-snapshotter pod on node 1
    And Delete Longhorn DaemonSet longhorn-manager pod on node 1
    And Delete Longhorn DaemonSet engine-image pod on node 1
    And Delete Longhorn component instance-manager pod on node 1
    And Delete Longhorn Deployment longhorn-ui pod
    And Delete Longhorn Deployment longhorn-driver-deployer pod
    And Delete Longhorn Deployment longhorn-global-manager pod

    Then Wait for Longhorn components all running
    And Wait for volume 0 healthy
    And Check volume 0 data is intact
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact
    And Check volume 1 data is intact
    And Wait for deployment 1 pods stable
    And Check deployment 1 data in file data.txt is intact

Test Longhorn Volume Recovery
    [Documentation]    -- Manual test plan --
    ...                Test data setup:
    ...                    Deploy Longhorn on a 3 nodes cluster.
    ...                    Create volume 0 using Longhorn API.
    ...
    ...                    Write some data in the volume created and compute the md5sum.
    ...                    Have the volume in attached state.
    ...
    ...                Test steps:
    ...                    Delete the IM of the volume and make sure volume recovers. Check the data as well.
    ...                    Start replica rebuilding for the aforementioned volume, and delete the IM-e while it is rebuilding. Verify the recovered volumes.
    Given Create volume 0 with    dataEngine=${DATA_ENGINE}
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0
    Then Delete ${DATA_ENGINE} instance manager of volume 0
    And Wait for volume 0 attached
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

    When Delete volume 0 replica on replica node
    And Wait until volume 0 replica rebuilding started on replica node
    Then Delete ${DATA_ENGINE} instance manager of volume 0
    And Wait for volume 0 attached
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

Test Longhorn Backing Image Volume Recovery
    [Tags]    backing-image
    [Documentation]    -- Manual test plan --
    ...                Test data setup:
    ...                    Deploy Longhorn on a 3 nodes cluster.
    ...                    Create volume 0 with backing image.
    ...
    ...                    Write some data in the volume created and compute the md5sum.
    ...                    Have the volume in attached state.
    ...
    ...                Test steps:
    ...                    Delete the IM of the volume and make sure volume recovers. Check the data as well.
    ...                    Start replica rebuilding for the aforementioned volume, and delete the IM-e while it is rebuilding. Verify the recovered volume.    
    ...                    Delete the backing image manager pod and verify the pod gets recreated.
    IF    '${DATA_ENGINE}' == 'v2'
        Skip    test only valideate on v1 data engine since v2 doesn't support backing image
    END

    When Create backing image bi    url=https://longhorn-backing-image.s3-us-west-1.amazonaws.com/parrot.qcow2
    And Create volume 0 with    backingImage=bi
    And Attach volume 0
    And Wait for volume 0 healthy
    And Write 2 GB data to volume 0
    Then Delete v1 instance manager of volume 0
    And Wait for volume 0 attached
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

    When Delete volume 0 replica on replica node
    And Wait until volume 0 replica rebuilding started on replica node
    Then Delete v1 instance manager of volume 0
    And Wait for volume 0 attached
    And Wait for volume 0 healthy
    And Check volume 0 data is intact

    When Delete backing image managers and wait for recreation
    Then Wait backing image managers running

Test Longhorn Dynamic Provisioned RWX Volume Recovery
    [Tags]    sharemanager
    [Documentation]    -- Manual test plan --
    ...                Test data setup:
    ...                    Deploy Longhorn on a 3 nodes cluster.
    ...                    Create a RWX volume using the Longhorn storage class
    ...
    ...                    Write some data in the volume created and compute the md5sum.
    ...                    Have the volume in attached state.
    ...
    ...                Test steps:
    ...                    Delete the IM of the volume and make sure volume recovers. Check the data as well.
    ...                    Start replica rebuilding for the aforementioned volume, and delete the IM-e while it is rebuilding. Verify the recovered volume.
    ...                    Delete the Share-manager pod and verify the RWX volume is able recover. Verify the data too.
    When Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Write 2048 MB data to file data.txt in deployment 0
    Then Delete ${DATA_ENGINE} instance manager of deployment 0 volume
    And Wait for volume of deployment 0 attached
    And Wait for volume of deployment 0 healthy
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact

    When Delete replica of deployment 0 volume on replica node
    And Wait until volume of deployment 0 replica rebuilding started on replica node
    Then Delete ${DATA_ENGINE} instance manager of deployment 0 volume
    And Wait for volume of deployment 0 attached
    And Wait for volume of deployment 0 healthy
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact

    When Delete sharemanager pod of deployment 0
    Then Wait for sharemanager pod of deployment 0 recreation
    And Wait for sharemanager pod of deployment 0 running
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact

Test Longhorn Dynamic Provisioned RWO Volume Recovery
    [Documentation]    -- Manual test plan --
    ...                Test data setup:
    ...                    Deploy Longhorn on a 3 nodes cluster.
    ...                    Create a RWO volume using the Longhorn storage class
    ...
    ...                    Write some data in the volume created and compute the md5sum.
    ...                    Have the volume in attached state.
    ...
    ...                Test steps:
    ...                    Delete the IM of the volume and make sure volume recovers. Check the data as well.
    ...                    Start replica rebuilding for the aforementioned volume, and delete the IM-e while it is rebuilding. Verify the recovered volume.
    When Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Write 2048 MB data to file data.txt in deployment 0
    Then Delete ${DATA_ENGINE} instance manager of deployment 0 volume
    And Wait for volume of deployment 0 attached
    And Wait for volume of deployment 0 healthy
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact

    When Delete replica of deployment 0 volume on replica node
    And Wait until volume of deployment 0 replica rebuilding started on replica node
    Then Delete ${DATA_ENGINE} instance manager of deployment 0 volume
    And Wait for volume of deployment 0 attached
    And Wait for volume of deployment 0 healthy
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact

Test Longhorn Global Manager Leader Failover
    [Tags]    sharemanager
    [Documentation]    -- Manual test plan --
    ...                Test data setup:
    ...                    Deploy Longhorn on a 3 nodes cluster.
    ...                    Create a RWO volume using the Longhorn storage class(deployment 0)
    ...
    ...                    Write some data in the volume created and record the data.
    ...                    Have the volume in attached state.
    ...
    ...                Test steps:
    ...                    Delete the longhorn-global-manager leader pod and verify another replica takes over the lease.
    ...                    Create a RWX volume using the Longhorn storage class(deployment 1) and verify it becomes ready under the new leader.
    ...                    Delete the IM of the RWO volume and verify the workload remounts and recovers under the new leader.
    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Write 100 MB data to file data.txt in deployment 0

    ${leader_pod} =    Get Longhorn global manager lease holder
    ${longhorn_namespace} =    get_longhorn_namespace
    When delete_pod    ${leader_pod}    ${longhorn_namespace}
    ${new_leader_pod} =    Wait for Longhorn global manager lease holder changed from ${leader_pod}
    And Wait for Longhorn components all running
    ${global_manager_pods} =    get_longhorn_global_manager_pods
    Then List Should Contain Value    ${global_manager_pods}    ${new_leader_pod}

    When Create persistentvolumeclaim 1    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 1 with persistentvolumeclaim 1
    And Write 100 MB data to file data.txt in deployment 1
    Then Check deployment 1 data in file data.txt is intact

    Then Delete ${DATA_ENGINE} instance manager of deployment 0 volume
    And Wait for volume of deployment 0 attached
    And Wait for volume of deployment 0 healthy
    And Wait for deployment 0 pods stable
    And Check deployment 0 data in file data.txt is intact
    And Wait for Longhorn components all running

Test Longhorn Global Manager API Server Partition
    [Tags]    global-manager
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13059
    ...    Partition the longhorn-global-manager leader with an egress
    ...    NetworkPolicy and remove its API connection from the hosting node's
    ...    conntrack table. Verify an existing standby acquires the Lease and
    ...    DaemonSet-side replica rebuilding and workload data remain functional.
    ...    Requires NetworkPolicy enforcement; conntrack runs from the network helper image.
    ...
    ...    Test plan: https://github.com/hookak/longhorn/blob/feat/global-manager-enhancement/enhancements/20260506-global-longhorn-manager.md#test-plan
    [Teardown]    Run Keywords
    ...    Run Keyword And Continue On Failure    Remove global manager API partition
    ...    AND    Cleanup test resources

    Given Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWO    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    And Write 100 MB data to file data.txt in deployment 0

    ${old_leader} =    Get Longhorn global manager lease holder
    Should Not Be Empty    ${old_leader}
    ${standby_pods} =    get_longhorn_global_manager_pods
    Remove Values From List    ${standby_pods}    ${old_leader}
    Should Not Be Empty    ${standby_pods}    An existing standby global manager is required

    When Partition global manager ${old_leader} from API server
    ${new_leader} =    Wait for Longhorn global manager lease holder changed from ${old_leader}
    Then Should Not Be Equal    ${new_leader}    ${old_leader}
    And List Should Contain Value    ${standby_pods}    ${new_leader}

    When Delete replica of deployment 0 volume on replica node
    And Wait until volume of deployment 0 replica rebuilding started on replica node
    And Wait for volume of deployment 0 healthy
    Then Check deployment 0 data in file data.txt is intact
