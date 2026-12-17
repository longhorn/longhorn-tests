*** Settings ***
Documentation    Keywords for v2 shared block volumes.

Resource    variables.resource
Resource    common.resource
Resource    volume.resource
Resource    host.resource
Resource    longhorn.resource

*** Variables ***
# Same as BLOCK_PVC_VOLUME_DEVICE_PATH in libs/utility/constant.py
${BLOCK_DEVICE}    /dev/longhorn/longhorn-testblk
${SHARED_BLOCK_STORAGECLASS}    longhorn-shared-block

*** Keywords ***
Set up v2 test environment
    Set up test environment
    Enable v2 data engine and add block disks

Create shared block volume ${volume_id}
    [Arguments]    &{config}
    Create volume ${volume_id} with    dataEngine=v2    accessMode=RWX    sharedBlock=True    &{config}

Wait for volume ${volume_id} frontend on node ${node_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get volumes.longhorn.io ${volume_name} -o jsonpath='{.status.frontendNodeIDs}'
    ...    "${node_name}"

Wait for volume ${volume_id} frontend not on node ${node_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    Run command until output is absent
    ...    kubectl -n ${LONGHORN_NAMESPACE} get volumes.longhorn.io ${volume_name} -o jsonpath='{.status.frontendNodeIDs}'
    ...    "${node_name}"

Wait for volume ${volume_id} primary frontend on node ${node_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get volumes.longhorn.io ${volume_name} -o jsonpath='{.status.currentNodeID}'
    ...    ${node_name}

Volume ${volume_id} engine should be on node ${node_id}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${engine_node} =    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get engines.longhorn.io -l longhornvolume=${volume_name} -o jsonpath='{.items[*].spec.nodeID}'
    ...    ${node_name}
    Should Be Equal    ${engine_node}    ${node_name}

Volume ${volume_id} active engine frontend should be on node ${node_id}
    [Documentation]    Exactly one engine frontend of the volume is active.
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    ${active_node} =    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get enginefrontends.longhorn.io -l longhornvolume=${volume_name} -o jsonpath='{.items[?(@.spec.active==true)].spec.nodeID}'
    ...    ${node_name}
    Should Be Equal    ${active_node}    ${node_name}

Attach shared block volume ${volume_id} to node ${node_id}
    Attach volume ${volume_id} to node ${node_id}
    Wait for volume ${volume_id} frontend on node ${node_id}

Detach shared block volume ${volume_id} from node ${node_id}
    Detach volume ${volume_id} from node ${node_id}
    Wait for volume ${volume_id} frontend not on node ${node_id}

Wait for volume ${volume_id} reservation holder key to be ${key}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get volumes.longhorn.io ${volume_name} -o jsonpath='{.status.reservation.holderKey}'
    ...    ${key}

Wait for volume ${volume_id} reservation reported by node ${node_id}
    [Documentation]    The reservation state is only recorded with a node
    ...    after the engine on the node reports it.
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${node_name} =    get_node_by_index    ${node_id}
    Run command and wait for output
    ...    kubectl -n ${LONGHORN_NAMESPACE} get volumes.longhorn.io ${volume_name} -o jsonpath='{.status.reservation.nodeID}'
    ...    ${node_name}

Run nvme ${subcommand} for volume ${volume_id} on node ${node_id}
    [Documentation]    Run an nvme-cli reservation command against the volume
    ...    namespace from the v2 instance manager pod on the node, which is
    ...    privileged, ships nvme-cli and mounts the host root at /host.
    [Arguments]    ${options}
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    ${im_pod} =    Get v2 instance manager pod name on node ${node_id}
    ${nqn} =    Set Variable    nqn.2023-01.io.longhorn.spdk:volume-${volume_name}
    ${output} =    Run command in pod ${LONGHORN_NAMESPACE}/${im_pod}
    ...    dev=$(for b in /sys/block/nvme*n*; do grep -qsx ${nqn} $b/device/subsysnqn && [ -b /host/dev/$(basename $b) ] && echo /host/dev/$(basename $b); done | head -1); test -n "$dev" && nvme ${subcommand} $dev -n 1 ${options} && echo NVME-OK
    Should Contain    ${output}    NVME-OK

Write to volume ${volume_id} on node ${node_id} should be fenced
    [Documentation]    The write must fail with a reservation conflict, which
    ...    the kernel reports as EBADE (Invalid exchange). Other errors, such
    ...    as a missing or disconnected device, and hanging writes do not
    ...    count as fenced.
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    Run command on node ${node_id} and wait for output
    ...    timeout 20 dd if=/dev/zero of=/dev/longhorn/${volume_name} bs=4k count=1 seek=102400 oflag=direct conv=nocreat status=none 2>&1 | grep -q 'Invalid exchange' && echo WRITE-FENCED
    ...    WRITE-FENCED

Wait for volume ${volume_id} block device ready on node ${node_id}
    [Documentation]    The volume status can be stale right after the engine
    ...    or the nodes fail, so wait until the block device on the node
    ...    serves I/O again.
    ${volume_name} =    generate_name_with_suffix    volume    ${volume_id}
    Run command on node ${node_id} and wait for output
    ...    timeout 20 dd if=/dev/longhorn/${volume_name} of=/dev/null bs=4k count=1 iflag=direct status=none && echo DEVICE-READY
    ...    DEVICE-READY

Write ${size_mb} MB data to block device in pod ${pod_id} at offset ${offset_mb}
    [Documentation]    Write random data to the block device of the pod with
    ...    direct I/O and record its checksum. All pods share the same PVC, so
    ...    the checksum can be checked from any of them.
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    ${output} =    Run command in pod default/${pod_name}
    ...    dd if=/dev/urandom of=/tmp/data bs=1M count=${size_mb} status=none && dd if=/tmp/data of=${BLOCK_DEVICE} bs=1M seek=${offset_mb} oflag=direct conv=notrunc status=none && echo MD5=$(md5sum /tmp/data | cut -d' ' -f1); rm -f /tmp/data
    ${checksum} =    Get block device checksum from output    ${output}
    Set To Dictionary    ${volume_checksums}    block-device-offset-${offset_mb}    ${checksum}

Check ${size_mb} MB data of block device in pod ${pod_id} at offset ${offset_mb} is intact
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    ${output} =    Run command in pod default/${pod_name}
    ...    echo MD5=$(dd if=${BLOCK_DEVICE} bs=1M skip=${offset_mb} count=${size_mb} iflag=direct status=none | md5sum | cut -d' ' -f1)
    ${checksum} =    Get block device checksum from output    ${output}
    ${expected_checksum} =    Get From Dictionary    ${volume_checksums}    block-device-offset-${offset_mb}
    Should Be Equal    ${checksum}    ${expected_checksum}

Get block device checksum from output
    [Arguments]    ${output}
    ${matches} =    Get Regexp Matches    ${output}    MD5=([0-9a-f]{32})    1
    Should Not Be Empty    ${matches}    Failed to get checksum from output: ${output}
    RETURN    ${matches}[0]

Keep writing to block device in pod ${pod_id} in background
    [Documentation]    Write one 4 KiB block per second beyond the data ranges
    ...    used by the test until /tmp/io.stop exists (at most 10 minutes),
    ...    logging WRITE-FAIL on any error.
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    Run command in pod default/${pod_name}
    ...    rm -f /tmp/io.stop; nohup sh -c 'i=0; while [ ! -e /tmp/io.stop ] && [ $i -lt 600 ]; do i=$((i+1)); dd if=/dev/urandom of=${BLOCK_DEVICE} bs=4k count=1 seek=$((102400+i)) oflag=direct conv=notrunc status=none || echo WRITE-FAIL; sleep 1; done; echo LOOP-DONE' > /tmp/io.log 2>&1 &

Stop background writes in pod ${pod_id} and check they succeeded
    ${pod_name} =    generate_name_with_suffix    pod    ${pod_id}
    Run command in pod default/${pod_name}    touch /tmp/io.stop
    Run command in pod default/${pod_name} and wait for output    cat /tmp/io.log    LOOP-DONE
    Run command in pod default/${pod_name} and not expect output    cat /tmp/io.log    WRITE-FAIL
