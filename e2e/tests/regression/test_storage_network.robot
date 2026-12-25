*** Settings ***
Documentation    Storage Network Test Cases

Test Tags    regression    storage-network

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/deployment.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/persistentvolumeclaim.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/sharemanager.resource
Resource    ../keywords/storageclass.resource
Resource    ../keywords/workload.resource
Resource    ../keywords/volume.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Variables ***
# NET_A and NET_B are two independent networks, and NET_A_ADDRESS and NET_B_ADDRESS match the
# addresses on them. The ipv4 stack uses the IPv4 networks. Every other stack uses the IPv6
# networks, as the storage network does. NETWORK_STACK is set by the storage network pipeline.
${NETWORK_STACK}    %{NETWORK_STACK=ipv4}
${NET_A}    ${{ 'kube-system/demo-192-168-0-0' if $NETWORK_STACK in ('', 'ipv4') else 'kube-system/demo-fd00-168-0-0' }}
${NET_B}    ${{ 'kube-system/demo-172-16-0-0' if $NETWORK_STACK in ('', 'ipv4') else 'kube-system/demo-fd00-172-16-0' }}
${NET_A_ADDRESS}    ${{ '^192.168.' if $NETWORK_STACK in ('', 'ipv4') else '^fd00:168:' }}
${NET_B_ADDRESS}    ${{ '^172.16.' if $NETWORK_STACK in ('', 'ipv4') else '^fd00:172:' }}

*** Test Cases ***
Storage Network Should Not Restart Migratable RWX Volume Workload Pods
    [Tags]    setting    volume    migratable-rwx    csi
    [Documentation]    Verifies that when the `storage-network-for-rwx-volume-enabled`
    ...                setting is set to `true`, workload pods using migratable
    ...                RWX volumes do not restart unexpectedly.
    ...
    ...                This test ensures that restarting the `longhorn-csi-plugin`
    ...                pods does not impact workloads attached to migratable RWX
    ...                volumes.
    ...
    ...                Issue: https://github.com/longhorn/longhorn/issues/11158
    ...
    ...                Precondition: Storage network configured.
    Given Setting endpoint-network-for-rwx-volume is set to kube-system/demo-192-168-0-0
    And Wait for Longhorn workloads pods stable
        ...    longhorn-csi-plugin
    And Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Create persistentvolume for volume 0
    And Create persistentvolumeclaim for volume 0
    And Create deployment 0 using volume 0    num_replicaset=1
    And Record deployment 0 pod UIDs

    When Delete Longhorn DaemonSet longhorn-csi-plugin pod on all nodes

    Then Assert pod UIDs of deployment 0 remain unchanged    num_checks=60

Test Updating RWX Volume Endpoint Network When There Are Migratable RWX Volumes Attached
    [Tags]    setting
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/12644
    ...    Verifies that updating the `endpoint-network-for-rwx-volume`
    ...    setting should succeed when there are migratable RWX volumes attached.
    ...    1. Create a migratable RWX volume and attach it to a node
    ...    2. Update the `endpoint-network-for-rwx-volume` setting to kube-system/demo-192-168-0-0
    ...    3. Create a RWX PVC and a deployment using the PVC, and verify the workload pod is running with CNI interface lhnet2
    Given Setting storage-network should be kube-system/demo-192-168-0-0
    And Setting endpoint-network-for-rwx-volume is set to ${EMPTY}

    # a normal rwx migratable volume that is manually attached to nodes without being mounted to a workload
    # there is no share manager pod involved, so it won't be affected by the endpoint network change
    And Create volume 0 with    migratable=True    accessMode=RWX    dataEngine=${DATA_ENGINE}
    And Attach volume 0 to node 0
    And Wait for volume 0 healthy

    When Setting endpoint-network-for-rwx-volume is set to kube-system/demo-192-168-0-0
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}
    And Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    Then Check Longhorn workload pods is running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager

Test RWX Volume Endpoint Network With Storage Network Enabled
    [Documentation]    Issues: https://github.com/longhorn/longhorn/issues/10269
    ...                        https://github.com/longhorn/longhorn/blob/40086933b11383cdcc492b3b1be836dec0c23d81/enhancements/20251017-rwx-volume-endpoint-network.md
    ...    Feature validation: Verify that RWX volume mounts function correctly with the endpoint network setting.
    ...
    ...    Example scenarios:
    ...    storage-network | endpoint-network-for-rwx-volume
    ...         NAD1       |            NAD1
    ...         NAD1       |            NAD2
    ...         NAD1       |             -
    Given Setting storage-network should be kube-system/demo-192-168-0-0
    And Setting endpoint-network-for-rwx-volume is set to kube-system/demo-192-168-0-0
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    numberOfReplicas=3

    When Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    Then Check Longhorn workload pods is running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 0
    And Check deployment 0 data in file data.txt is intact

    And Delete deployment 0
    And Delete persistentvolumeclaim 0
    And Wait for all sharemanager to be deleted

    Given Setting endpoint-network-for-rwx-volume is set to kube-system/demo-172-16-0-0
    When Create persistentvolumeclaim 1    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 1 with persistentvolumeclaim 1
    And Wait for volume of deployment 1 healthy
    Then Check Longhorn workload pods is running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 1
    And Check deployment 1 data in file data.txt is intact

    And Delete deployment 1
    And Delete persistentvolumeclaim 1
    And Wait for all sharemanager to be deleted

    Given Setting endpoint-network-for-rwx-volume is set to ${EMPTY}
    When Create persistentvolumeclaim 2    volume_type=RWX        sc_name=longhorn-test
    And Create deployment 2 with persistentvolumeclaim 2
    And Wait for volume of deployment 2 healthy
    Then Check Longhorn workload pods not running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 2
    And Check deployment 2 data in file data.txt is intact

    And Delete deployment 2
    And Delete persistentvolumeclaim 2
    And Wait for all sharemanager to be deleted

Test RWX Volume Endpoint Network With Storage Network Disabled
    [Documentation]    Issues: https://github.com/longhorn/longhorn/issues/10269
    ...                        https://github.com/longhorn/longhorn/blob/40086933b11383cdcc492b3b1be836dec0c23d81/enhancements/20251017-rwx-volume-endpoint-network.md
    ...    Feature validation: Verify that RWX volume mounts function correctly with the endpoint network setting.
    ...
    ...    Example scenarios:
    ...    storage-network | endpoint-network-for-rwx-volume
    ...         -          |            NAD1
    ...         -          |            NAD2
    ...         -          |             -
    Given Setting storage-network is set to ${EMPTY}
    And Setting endpoint-network-for-rwx-volume is set to kube-system/demo-192-168-0-0
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    numberOfReplicas=3

    When Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    Then Check Longhorn workload pods is running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 0
    And Check deployment 0 data in file data.txt is intact

    And Delete deployment 0
    And Delete persistentvolumeclaim 0
    And Wait for all sharemanager to be deleted

    Given Setting endpoint-network-for-rwx-volume is set to kube-system/demo-172-16-0-0
    When Create persistentvolumeclaim 1    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 1 with persistentvolumeclaim 1
    And Wait for volume of deployment 1 healthy
    Then Check Longhorn workload pods is running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 1
    And Check deployment 1 data in file data.txt is intact

    And Delete deployment 1
    And Delete persistentvolumeclaim 1
    And Wait for all sharemanager to be deleted

    Given Setting endpoint-network-for-rwx-volume is set to ${EMPTY}
    When Create persistentvolumeclaim 2    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 2 with persistentvolumeclaim 2
    And Wait for volume of deployment 2 healthy
    Then Check Longhorn workload pods not running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 2
    And Check deployment 2 data in file data.txt is intact

    And Delete deployment 2
    And Delete persistentvolumeclaim 2
    And Wait for all sharemanager to be deleted

Test RWX Volume Endpoint Network Upgrade When Storage Network For RWX Volume Enabled
    [Tags]    upgrade
    [Documentation]    Issues: https://github.com/longhorn/longhorn/issues/10269
    ...                        https://github.com/longhorn/longhorn/blob/40086933b11383cdcc492b3b1be836dec0c23d81/enhancements/20251017-rwx-volume-endpoint-network.md
    ...    Upgrade from v1.10.x
    ...    Confirm that the storage-network-for-rwx-volume-enabled setting is replaced by
    ...    endpoint-network-for-rwx-volume.
    ...
    ...    If the storage network was previously enabled (true),
    ...    the new endpoint-network-for-rwx-volume setting inherits the storage-network value.
    ...
    ...    Upgrade strategy
    ...    During upgrade, the manager detects the legacy storage-network-for-rwx-volume-enabled setting and performs a one-time migration:
    ...    If storage-network-for-rwx-volume-enabled=true, endpoint-network-for-rwx-volume is set to the storage-network value.
    ${LONGHORN_STABLE_VERSION}=    Get Environment Variable    LONGHORN_STABLE_VERSION    default=''
    IF    '${LONGHORN_STABLE_VERSION}' == ''
        Fail    Environment variable LONGHORN_STABLE_VERSION is not set
    ELSE IF    not '${LONGHORN_STABLE_VERSION}'.startswith('v1.10.')
        Skip    This test case is only required when upgrade from v1.10.x
    END

    Given Setting deleting-confirmation-flag is set to true
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    numberOfReplicas=3
    And Uninstall Longhorn
    And Check Longhorn CRD removed
    And Install Longhorn stable version
    And Set default backupstore
    And Enable Storage Network
    And Setting storage-network should be kube-system/demo-192-168-0-0
    And Setting storage-network-for-rwx-volume-enabled is set to true

    When Upgrade Longhorn to custom version
    Then Setting storage-network should be kube-system/demo-192-168-0-0
    And Setting endpoint-network-for-rwx-volume should be kube-system/demo-192-168-0-0

    When Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    Then Check Longhorn workload pods is running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 0
    And Check deployment 0 data in file data.txt is intact

Test RWX Volume Endpoint Network Upgrade When Storage Network For RWX Volume Disabled
    [Tags]    upgrade
    [Documentation]    Issues: https://github.com/longhorn/longhorn/issues/10269
    ...                        https://github.com/longhorn/longhorn/blob/40086933b11383cdcc492b3b1be836dec0c23d81/enhancements/20251017-rwx-volume-endpoint-network.md
    ...    Upgrade from v1.10.x
    ...    Confirm that the storage-network-for-rwx-volume-enabled setting is replaced by
    ...    endpoint-network-for-rwx-volume.
    ...
    ...    Upgrade strategy
    ...    During upgrade, the manager detects the legacy storage-network-for-rwx-volume-enabled setting and performs a one-time migration:
    ...    If the legacy setting is false or absent, endpoint-network-for-rwx-volume is created with the default (empty) value.
    ${LONGHORN_STABLE_VERSION}=    Get Environment Variable    LONGHORN_STABLE_VERSION    default=''
    IF    '${LONGHORN_STABLE_VERSION}' == ''
        Fail    Environment variable LONGHORN_STABLE_VERSION is not set
    ELSE IF    not '${LONGHORN_STABLE_VERSION}'.startswith('v1.10.')
        Skip    This test case is only required when upgrade from v1.10.x
    END

    Given Setting deleting-confirmation-flag is set to true
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    numberOfReplicas=3
    And Uninstall Longhorn
    And Check Longhorn CRD removed
    And Install Longhorn stable version
    And Set default backupstore
    And Enable Storage Network
    And Setting storage-network should be kube-system/demo-192-168-0-0
    And Setting storage-network-for-rwx-volume-enabled is set to false

    When Upgrade Longhorn to custom version
    Then Setting storage-network should be kube-system/demo-192-168-0-0
    And Setting endpoint-network-for-rwx-volume should be ${EMPTY}

    When Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy
    Then Check Longhorn workload pods not running with CNI interface lhnet2
        ...    longhorn-csi-plugin
        ...    longhorn-share-manager
    And Write 100 MB data to file data.txt in deployment 0
    And Check deployment 0 data in file data.txt is intact

Test RWX Volume Gets Per-Volume Endpoint Network From StorageClass
    [Tags]    endpoint-network    volume
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    A PVC that uses a StorageClass with the `endpointNetwork` parameter gets
    ...    a volume with that network, and the network is reported in the volume status.
    Given Setting storage-network should be ${NET_A}
    And Create storageclass longhorn-rwx-net-a with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=${NET_A}

    When Create persistentvolumeclaim rwx-a    volume_type=RWX    sc_name=longhorn-rwx-net-a

    ${volume_name} =    Get volume name of persistentvolumeclaim rwx-a
    Then Run command and wait for output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='spec={.spec.endpointNetwork} status={.status.endpointNetwork} share={.status.shareState}'
    ...    ^spec=${NET_A} status=${NET_A} share=stopped$
    And Run command and wait for output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='{.status.conditions[?(@.type=="EndpointNetworkReady")].status}'
    ...    ^Unknown$

Test RWX Volume Endpoint Network Is Rejected At Provisioning For Invalid Usage
    [Tags]    endpoint-network    volume
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    Longhorn rejects a network on a volume that is not RWX, and a network name
    ...    without a namespace. The PVCs stay Pending, with the reason in their events.
    Given Setting storage-network should be ${NET_A}
    And Create storageclass longhorn-rwx-net-a with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=${NET_A}
    And Create storageclass longhorn-rwx-bad-format with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=no-namespace

    When Create persistentvolumeclaim rwo-a without waiting for bound    volume_type=RWO    sc_name=longhorn-rwx-net-a
    Then Assert persistentvolumeclaim rwo-a status remains Pending for at least 30 seconds
    And Run command and wait for output    kubectl describe pvc rwo-a    only supported in ReadWriteMany

    When Create persistentvolumeclaim rwx-bad-format without waiting for bound    volume_type=RWX    sc_name=longhorn-rwx-bad-format
    Then Assert persistentvolumeclaim rwx-bad-format status remains Pending for at least 30 seconds
    And Run command and wait for output    kubectl describe pvc rwx-bad-format    <NAMESPACE>/<NETWORK-ATTACHMENT-DEFINITION>

Test RWX Volume Endpoint Network Cannot Be Changed After Creation
    [Tags]    endpoint-network    volume
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    The webhook rejects changing or removing the network of an existing volume,
    ...    changing the access mode of the volume to RWO, and making the volume migratable.
    Given Setting storage-network should be ${NET_A}
    And Create storageclass longhorn-rwx-net-a with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=${NET_A}
    And Create persistentvolumeclaim rwx-a    volume_type=RWX    sc_name=longhorn-rwx-net-a
    ${volume_name} =    Get volume name of persistentvolumeclaim rwx-a

    Then Run Keyword And Expect Error    *spec.endpointNetwork*
    ...    Run command    kubectl -n longhorn-system patch volumes.longhorn.io ${volume_name} --type merge -p '{"spec":{"endpointNetwork":"${NET_B}"}}'
    And Run Keyword And Expect Error    *spec.endpointNetwork*
    ...    Run command    kubectl -n longhorn-system patch volumes.longhorn.io ${volume_name} --type merge -p '{"spec":{"endpointNetwork":""}}'
    And Run Keyword And Expect Error    *only supported in ReadWriteMany*
    ...    Run command    kubectl -n longhorn-system patch volumes.longhorn.io ${volume_name} --type merge -p '{"spec":{"accessMode":"rwo"}}'
    And Run Keyword And Expect Error    *not supported for migratable volumes*
    ...    Run command    kubectl -n longhorn-system patch volumes.longhorn.io ${volume_name} --type merge -p '{"spec":{"migratable":true}}'
    And Run command and expect output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='spec={.spec.endpointNetwork} status={.status.endpointNetwork}'
    ...    ^spec=${NET_A} status=${NET_A}$

Test Longhorn CSI Driver Refuses RWX Volume With Endpoint Network
    [Tags]    endpoint-network    volume    csi
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    A normal pod cannot use a volume that has its own network through the
    ...    Longhorn CSI driver, and Longhorn does not start a share manager for it.
    Given Setting storage-network should be ${NET_A}
    And Create storageclass longhorn-rwx-net-a with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=${NET_A}
    And Create persistentvolumeclaim rwx-a    volume_type=RWX    sc_name=longhorn-rwx-net-a
    ${volume_name} =    Get volume name of persistentvolumeclaim rwx-a

    When Create pod csi-pod-a using persistentvolumeclaim rwx-a

    Then Run command and wait for output    kubectl describe pod csi-pod-a
    ...    uses endpoint network ${NET_A} and cannot be mounted by the Longhorn CSI driver
    And Run command and expect output    kubectl get pod csi-pod-a -o jsonpath='{.status.phase}'    ^Pending$
    And Run command and not expect output    kubectl -n longhorn-system get pods    share-manager-${volume_name}
    And Run command and expect output    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='{.status.shareState}'    ^stopped$

Test Share Manager Serves RWX Volume On Its Own Endpoint Network
    [Tags]    endpoint-network    volume    sharemanager
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    The share manager of a volume with its own network joins only that network,
    ...    Longhorn publishes its address on that network, and clients on the network
    ...    can mount the volume, two of them at the same time.
    ...    The share manager is started by hand with a CSI attacher ticket, as Harvester does.
    Given Setting storage-network should be ${NET_A}
    And Create storageclass longhorn-rwx-net-a with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=${NET_A}
    And Create persistentvolumeclaim rwx-a    volume_type=RWX    sc_name=longhorn-rwx-net-a
    ${volume_name} =    Get volume name of persistentvolumeclaim rwx-a
    ${node_name} =    get_node_by_index    0

    When Run command    kubectl -n longhorn-system patch volumeattachments.longhorn.io ${volume_name} --type merge -p '{"spec":{"attachmentTickets":{"manual-test":{"id":"manual-test","type":"csi-attacher","nodeID":"${node_name}","parameters":{"disableFrontend":"false"}}}}}'
    Then Wait for volume of persistentvolumeclaim rwx-a condition EndpointNetworkReady to be False    reason=ShareManagerNotRunning
    And Wait for sharemanager of volume ${volume_name} running
    And Wait for volume of persistentvolumeclaim rwx-a condition EndpointNetworkReady to be True
    And Run command and wait for output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='spec={.spec.endpointNetwork} status={.status.endpointNetwork} share={.status.shareState} endpoint={.status.shareEndpoint}'
    ...    ^spec=${NET_A} status=${NET_A} share=running endpoint=nfs://${volume_name}.longhorn-system.svc.cluster.local/${volume_name}$

    # the share manager joined only the network of the volume
    And Run command and wait for output
    ...    kubectl -n longhorn-system get pod share-manager-${volume_name} -o jsonpath='{.metadata.annotations.k8s\\.v1\\.cni\\.cncf\\.io/network-status}'
    ...    "name": "${NET_A}",\\s+"interface": "lhnet2"
    And Run command and not expect output
    ...    kubectl -n longhorn-system get pod share-manager-${volume_name} -o jsonpath='{.metadata.annotations.k8s\\.v1\\.cni\\.cncf\\.io/network-status}'
    ...    ${NET_B}

    # the service is headless, and its endpoints have the address on the network
    And Run command and expect output    kubectl -n longhorn-system get svc ${volume_name} -o jsonpath='{.spec.clusterIP}'    ^None$
    And Run command and wait for output    kubectl -n longhorn-system get endpoints ${volume_name} -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null    ${NET_A_ADDRESS}

    When Create nfs client pod nfs-client-a on network ${NET_A}
    Then Run command in pod default/nfs-client-a and wait for output
    ...    mkdir -p /mnt/vol && mount -t nfs -o vers=4.1 ${volume_name}.longhorn-system.svc.cluster.local:/${volume_name} /mnt/vol && echo hello-from-a > /mnt/vol/hello && cat /mnt/vol/hello
    ...    hello-from-a

    When Create nfs client pod nfs-client-b on network ${NET_A}
    Then Run command in pod default/nfs-client-b and wait for output
    ...    mkdir -p /mnt/vol && mount -t nfs -o vers=4.1 ${volume_name}.longhorn-system.svc.cluster.local:/${volume_name} /mnt/vol && cat /mnt/vol/hello
    ...    hello-from-a
    And Run command in pod default/nfs-client-b and wait for output    echo hello-from-b > /mnt/vol/hello-b && cat /mnt/vol/hello-b    hello-from-b
    And Run command in pod default/nfs-client-a and wait for output    cat /mnt/vol/hello-b    hello-from-b

    When Run command in pod default/nfs-client-a    umount /mnt/vol
    And Run command in pod default/nfs-client-b    umount /mnt/vol
    And Run command    kubectl -n longhorn-system patch volumeattachments.longhorn.io ${volume_name} --type json -p '[{"op":"remove","path":"/spec/attachmentTickets/manual-test"}]'
    Then Run command until output is absent    kubectl -n longhorn-system get pods    share-manager-${volume_name}
    And Run command and wait for output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='status={.status.endpointNetwork} share={.status.shareState}'
    ...    ^status=${NET_A} share=stopped$

Test RWX Volume With Non-Existent Endpoint Network Reports Not Ready
    [Tags]    endpoint-network    volume    sharemanager
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    Longhorn accepts a network name without checking that the network exists.
    ...    When the share manager cannot join the network, the volume reports it and
    ...    publishes no address.
    Given Setting storage-network should be ${NET_A}
    And Create storageclass longhorn-rwx-missing-net with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=kube-system/does-not-exist
    And Create persistentvolumeclaim rwx-missing    volume_type=RWX    sc_name=longhorn-rwx-missing-net
    ${volume_name} =    Get volume name of persistentvolumeclaim rwx-missing
    ${node_name} =    get_node_by_index    0

    When Run command    kubectl -n longhorn-system patch volumeattachments.longhorn.io ${volume_name} --type merge -p '{"spec":{"attachmentTickets":{"manual-test":{"id":"manual-test","type":"csi-attacher","nodeID":"${node_name}","parameters":{"disableFrontend":"false"}}}}}'

    Then Run command and wait for output    kubectl -n longhorn-system get events --field-selector involvedObject.name=share-manager-${volume_name}    does-not-exist
    And Run command and wait for output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='status={.status.endpointNetwork} share={.status.shareState}'
    ...    ^status=kube-system/does-not-exist share=starting$
    And Wait for volume of persistentvolumeclaim rwx-missing condition EndpointNetworkReady to be False    reason=ShareManagerNotRunning
    And Run command and expect output    kubectl -n longhorn-system get endpoints ${volume_name} -o jsonpath='{.subsets}' 2>/dev/null    ^$

Test RWX Volume Without Endpoint Network Uses Global Endpoint Network Setting
    [Tags]    endpoint-network    volume    setting
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    A volume without its own network uses the `endpoint-network-for-rwx-volume`
    ...    setting, and Longhorn CSI driver mounts it as before.
    Given Setting storage-network should be ${NET_A}
    And Setting endpoint-network-for-rwx-volume is set to ${NET_B}
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1

    When Create persistentvolumeclaim 0    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 0 with persistentvolumeclaim 0
    And Wait for volume of deployment 0 healthy

    Then Write 100 MB data to file data.txt in deployment 0
    And Check deployment 0 data in file data.txt is intact
    ${volume_name} =    Get volume name of persistentvolumeclaim 0
    And Run command and expect output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_name} -o jsonpath='spec={.spec.endpointNetwork} status={.status.endpointNetwork}'
    ...    ^spec= status=${NET_B}$
    And Wait for volume of persistentvolumeclaim 0 condition EndpointNetworkReady to be True
    And Check Longhorn workload pods is running with CNI interface lhnet2    longhorn-share-manager
    And Run command and wait for output
    ...    kubectl -n longhorn-system get pod share-manager-${volume_name} -o jsonpath='{.metadata.annotations.k8s\\.v1\\.cni\\.cncf\\.io/network-status}'
    ...    "name": "${NET_B}",\\s+"interface": "lhnet2"
    And Run command and expect output    kubectl -n longhorn-system get svc ${volume_name} -o jsonpath='{.spec.clusterIP}'    ^None$
    And Run command and wait for output    kubectl -n longhorn-system get endpoints ${volume_name} -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null    ${NET_B_ADDRESS}

Test RWX Volumes With And Without Endpoint Network Work Side By Side
    [Tags]    endpoint-network    volume    sharemanager
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    A volume with its own network (NET_A) and a volume on the global network (NET_B)
    ...    work at the same time, each on its own network.
    Given Setting storage-network should be ${NET_A}
    And Setting endpoint-network-for-rwx-volume is set to ${NET_B}
    And Create storageclass longhorn-rwx-net-a with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=${NET_A}
    And Create storageclass longhorn-test with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1
    And Create persistentvolumeclaim rwx-a    volume_type=RWX    sc_name=longhorn-rwx-net-a
    And Create persistentvolumeclaim 1    volume_type=RWX    sc_name=longhorn-test
    And Create deployment 1 with persistentvolumeclaim 1
    And Wait for volume of deployment 1 healthy
    ${volume_a} =    Get volume name of persistentvolumeclaim rwx-a
    ${volume_b} =    Get volume name of persistentvolumeclaim 1
    ${node_name} =    get_node_by_index    0

    When Run command    kubectl -n longhorn-system patch volumeattachments.longhorn.io ${volume_a} --type merge -p '{"spec":{"attachmentTickets":{"manual-test":{"id":"manual-test","type":"csi-attacher","nodeID":"${node_name}","parameters":{"disableFrontend":"false"}}}}}'
    And Wait for sharemanager of volume ${volume_a} running

    Then Wait for volume of persistentvolumeclaim rwx-a condition EndpointNetworkReady to be True
    And Wait for volume of persistentvolumeclaim 1 condition EndpointNetworkReady to be True
    And Run command and expect output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_a} ${volume_b} -o jsonpath='{range .items[*]}spec={.spec.endpointNetwork} status={.status.endpointNetwork};{end}'
    ...    spec=${NET_A} status=${NET_A};
    And Run command and expect output
    ...    kubectl -n longhorn-system get volumes.longhorn.io ${volume_a} ${volume_b} -o jsonpath='{range .items[*]}spec={.spec.endpointNetwork} status={.status.endpointNetwork};{end}'
    ...    spec= status=${NET_B};
    And Run command and wait for output    kubectl -n longhorn-system get endpoints ${volume_a} -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null    ${NET_A_ADDRESS}
    And Run command and wait for output    kubectl -n longhorn-system get endpoints ${volume_b} -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null    ${NET_B_ADDRESS}

    When Create nfs client pod nfs-client-a on network ${NET_A}
    Then Run command in pod default/nfs-client-a and wait for output
    ...    mkdir -p /mnt/vol && mount -t nfs -o vers=4.1 ${volume_a}.longhorn-system.svc.cluster.local:/${volume_a} /mnt/vol && echo hello-from-a > /mnt/vol/hello && cat /mnt/vol/hello
    ...    hello-from-a
    And Write 100 MB data to file data.txt in deployment 1
    And Check deployment 1 data in file data.txt is intact

Test Share Manager Keeps Endpoint Network When Recreated
    [Tags]    endpoint-network    volume    sharemanager
    [Documentation]    Issue: https://github.com/longhorn/longhorn/issues/13695
    ...    When the share manager pod of a volume with its own network is recreated, on the
    ...    same node or on another node, the new pod joins the same network and Longhorn
    ...    publishes its new address.
    Given Setting storage-network should be ${NET_A}
    And Create storageclass longhorn-rwx-net-a with    dataEngine=${DATA_ENGINE}    numberOfReplicas=1    endpointNetwork=${NET_A}
    And Create persistentvolumeclaim rwx-a    volume_type=RWX    sc_name=longhorn-rwx-net-a
    ${volume_name} =    Get volume name of persistentvolumeclaim rwx-a
    ${node_name} =    get_node_by_index    0
    And Run command    kubectl -n longhorn-system patch volumeattachments.longhorn.io ${volume_name} --type merge -p '{"spec":{"attachmentTickets":{"manual-test":{"id":"manual-test","type":"csi-attacher","nodeID":"${node_name}","parameters":{"disableFrontend":"false"}}}}}'
    And Wait for sharemanager of volume ${volume_name} running
    And Create nfs client pod nfs-client-a on network ${NET_A}
    And Run command in pod default/nfs-client-a and wait for output
    ...    mkdir -p /mnt/vol && mount -t nfs -o vers=4.1 ${volume_name}.longhorn-system.svc.cluster.local:/${volume_name} /mnt/vol && echo hello-from-a > /mnt/vol/hello && cat /mnt/vol/hello
    ...    hello-from-a
    # the new pod gets a new address, and an unmount against the old address hangs
    And Run command in pod default/nfs-client-a    umount /mnt/vol

    # recreate the pod
    When Run command    kubectl -n longhorn-system delete pod share-manager-${volume_name}
    And Wait for sharemanager of volume ${volume_name} running
    Then Wait for volume of persistentvolumeclaim rwx-a condition EndpointNetworkReady to be True
    And Run command and wait for output
    ...    kubectl -n longhorn-system get pod share-manager-${volume_name} -o jsonpath='{.metadata.annotations.k8s\\.v1\\.cni\\.cncf\\.io/network-status}'
    ...    "name": "${NET_A}",\\s+"interface": "lhnet2"
    And Run command and wait for output    kubectl -n longhorn-system get endpoints ${volume_name} -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null    ${NET_A_ADDRESS}
    And Run command in pod default/nfs-client-a and wait for output
    ...    mount -t nfs -o vers=4.1 ${volume_name}.longhorn-system.svc.cluster.local:/${volume_name} /mnt/vol && cat /mnt/vol/hello
    ...    hello-from-a
    And Run command in pod default/nfs-client-a    umount /mnt/vol

    # recreate the pod on another node
    ${old_node} =    Run command    kubectl -n longhorn-system get pod share-manager-${volume_name} -o jsonpath='{.spec.nodeName}'
    When Run command    kubectl cordon ${old_node}
    And Run command    kubectl -n longhorn-system delete pod share-manager-${volume_name}
    And Wait for sharemanager of volume ${volume_name} running
    ${new_node} =    Run command    kubectl -n longhorn-system get pod share-manager-${volume_name} -o jsonpath='{.spec.nodeName}'
    Then Should Not Be Equal    ${new_node}    ${old_node}
    And Wait for volume of persistentvolumeclaim rwx-a condition EndpointNetworkReady to be True
    And Run command and wait for output
    ...    kubectl -n longhorn-system get pod share-manager-${volume_name} -o jsonpath='{.metadata.annotations.k8s\\.v1\\.cni\\.cncf\\.io/network-status}'
    ...    "name": "${NET_A}",\\s+"interface": "lhnet2"
    And Run command and wait for output    kubectl -n longhorn-system get endpoints ${volume_name} -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null    ${NET_A_ADDRESS}
    And Run command in pod default/nfs-client-a and wait for output
    ...    mount -t nfs -o vers=4.1 ${volume_name}.longhorn-system.svc.cluster.local:/${volume_name} /mnt/vol && cat /mnt/vol/hello
    ...    hello-from-a
