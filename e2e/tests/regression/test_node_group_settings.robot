*** Settings ***
Documentation    Node Group Settings Test Cases
...
...              Per-node Longhorn settings: a Kubernetes Node joins a setting
...              group with the label node.longhorn.io/setting-group=<name> and
...              node-specific settings carry a nodeGroupOverrides map next to
...              their value. The v2 instance manager pod of a node is recreated
...              with the node-resolved value once no instance runs in it, so
...              these tests keep no volume attached while waiting.

Test Tags    regression    setting    v2

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/node.resource
Resource    ../keywords/longhorn.resource

Test Setup    Set up test environment
Test Teardown    Cleanup node group settings test resources

*** Variables ***
${SETTING_GROUP}    storage

*** Keywords ***
Cleanup node group settings test resources
    # Drop the label and the overrides before the common cleanup resets the
    # setting values, so no node keeps a group-resolved value behind.
    Run Keyword And Ignore Error    Remove setting group from node 0
    Run Keyword And Ignore Error    Clear node group overrides of setting data-engine-cpu-mask
    Run Keyword And Ignore Error    Clear node group overrides of setting system-managed-node-components-resource-requirements
    Run Keyword And Ignore Error    Clear node group overrides of setting data-engine-spdk-startup-options
    Cleanup test resources
    Wait for longhorn ready

*** Test Cases ***
Test Node Group Override Of Data Engine CPU Mask
    [Tags]    cpu-mask
    [Documentation]    Verify that a node group override of data-engine-cpu-mask
    ...                is applied only to the v2 instance manager pod of the
    ...                nodes in the group, and that removing the node from the
    ...                group falls back to the global value.
    ...
    ...                1. Set data-engine-cpu-mask to {"v2":"0x3"} with the
    ...                   override {"v2":"0x1"} for node group storage.
    ...                2. Put node 0 into node group storage.
    ...                3. The v2 instance manager pod on node 0 is recreated with
    ...                   --spdk-cpumask 0x1 while the other nodes keep 0x3.
    ...                4. Remove node 0 from the group.
    ...                5. The v2 instance manager pod on node 0 goes back to 0x3.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates on v2 data engine
    END

    Given Set setting data-engine-cpu-mask to {"v2":"0x3"} with node group ${SETTING_GROUP} override {"v2":"0x1"}
    And Setting data-engine-cpu-mask should have node group ${SETTING_GROUP} override {"v2":"0x1"}

    When Set node 0 setting group to ${SETTING_GROUP}
    Then Wait for v2 instance manager pod on node 0 to have spdk cpumask 0x1
    And Wait for v2 instance manager pods not on node 0 to have spdk cpumask 0x3
    And Wait for longhorn ready

    When Remove setting group from node 0
    Then Wait for v2 instance manager pod on node 0 to have spdk cpumask 0x3
    And Wait for v2 instance manager pods not on node 0 to have spdk cpumask 0x3
    And Wait for longhorn ready

Test Node Group Override Of Instance Manager Resources
    [Tags]    resource-requirements
    [Documentation]    Verify that a node group override of
    ...                system-managed-node-components-resource-requirements
    ...                changes the resource requests of the v2 instance manager
    ...                pod only on the nodes in the group, that the setting is
    ...                reported as applied, and that removing the node from the
    ...                group restores the global requests.
    ...
    ...                1. Set system-managed-node-components-resource-requirements
    ...                   to request cpu 1 and memory 256Mi for instance-manager-v2,
    ...                   with an override for node group storage requesting
    ...                   cpu 2 and memory 512Mi.
    ...                2. Put node 0 into node group storage.
    ...                3. The v2 instance manager pod on node 0 requests 2 / 512Mi
    ...                   while the other nodes request 1 / 256Mi.
    ...                4. The setting status.applied becomes true.
    ...                5. Remove node 0 from the group.
    ...                6. The v2 instance manager pod on node 0 requests 1 / 256Mi.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates on v2 data engine
    END

    Given Set setting system-managed-node-components-resource-requirements to {"instance-manager-v2":{"requests":{"cpu":"1","memory":"256Mi"}}} with node group ${SETTING_GROUP} override {"instance-manager-v2":{"requests":{"cpu":"2","memory":"512Mi"}}}

    When Set node 0 setting group to ${SETTING_GROUP}
    Then Wait for v2 instance manager pod on node 0 to have cpu request 2 and memory request 512Mi
    And Wait for v2 instance manager pods not on node 0 to have cpu request 1 and memory request 256Mi
    And Wait for setting system-managed-node-components-resource-requirements applied
    And Wait for longhorn ready

    When Remove setting group from node 0
    Then Wait for v2 instance manager pod on node 0 to have cpu request 1 and memory request 256Mi
    And Wait for v2 instance manager pods not on node 0 to have cpu request 1 and memory request 256Mi
    And Wait for setting system-managed-node-components-resource-requirements applied
    And Wait for longhorn ready

Test Node Group Override Of SPDK Startup Options
    [Tags]    spdk-startup-options
    [Documentation]    Verify that a node group override of
    ...                data-engine-spdk-startup-options is rendered into the
    ...                SPDK_STARTUP_CONFIG env of the v2 instance manager pod
    ...                only on the nodes in the group, and that clearing the
    ...                setting removes the env from the pod.
    ...
    ...                1. Set data-engine-spdk-startup-options to
    ...                   {"iobuf_set_options":{"small_pool_count":16384,"large_pool_count":2048},"bdev_set_options":{"bdev_io_pool_size":65536}}
    ...                   with the override {"iobuf_set_options":{"small_pool_count":32768}}
    ...                   for node group storage.
    ...                2. Put node 0 into node group storage.
    ...                3. The v2 instance manager pod on node 0 is Running with
    ...                   SPDK_STARTUP_CONFIG containing 32768, and still 2048 and
    ...                   65536 from the global value (merge patch), while the
    ...                   other nodes contain 16384 and 65536 and not 32768.
    ...                4. Remove node 0 from the group and clear the setting.
    ...                5. The pod on node 0 falls back to the config rendered from
    ...                   the deprecated iobuf pool size settings (their default
    ...                   large_pool_count 6144 is above SPDK's built-in 1024, so
    ...                   SPDK_STARTUP_CONFIG stays, without the cleared options).
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates on v2 data engine
    END

    Given Set setting data-engine-spdk-startup-options to {"iobuf_set_options":{"small_pool_count":16384,"large_pool_count":2048},"bdev_set_options":{"bdev_io_pool_size":65536}} with node group ${SETTING_GROUP} override {"iobuf_set_options":{"small_pool_count":32768}}

    When Set node 0 setting group to ${SETTING_GROUP}
    Then Wait for v2 instance manager pod on node 0 to have env SPDK_STARTUP_CONFIG containing 32768
    And Wait for v2 instance manager pod on node 0 to have env SPDK_STARTUP_CONFIG containing 2048
    And Wait for v2 instance manager pod on node 0 to have env SPDK_STARTUP_CONFIG containing 65536
    And Wait for v2 instance manager pods not on node 0 to have env SPDK_STARTUP_CONFIG containing 16384
    And Wait for v2 instance manager pods not on node 0 to have env SPDK_STARTUP_CONFIG containing 65536
    And Wait for v2 instance manager pods not on node 0 to have env SPDK_STARTUP_CONFIG without 32768
    And Wait for longhorn ready

    When Remove setting group from node 0
    And Clear value and node group overrides of setting data-engine-spdk-startup-options
    Then Wait for v2 instance manager pod on node 0 to have env SPDK_STARTUP_CONFIG without 32768
    And Wait for v2 instance manager pod on node 0 to have env SPDK_STARTUP_CONFIG without 65536
    And Wait for v2 instance manager pod on node 0 to have env SPDK_STARTUP_CONFIG containing 6144
    And Wait for longhorn ready

Test Node Group Override Validation
    [Tags]    validation
    [Documentation]    Verify that the webhook rejects invalid node group
    ...                overrides and values, and accepts a valid override.
    ...
    ...                1. nodeGroupOverrides on replica-soft-anti-affinity, which
    ...                   is not node specific, is rejected.
    ...                2. A group name that is not a valid label value is rejected.
    ...                3. An override whose merged value fails the setting
    ...                   validator (cpu mask abc) is rejected.
    ...                4. data-engine-spdk-startup-options whose method params
    ...                   are not an object is rejected (methods themselves are
    ...                   passed through to SPDK unchecked).
    ...                5. system-managed-node-components-resource-requirements
    ...                   with an unknown component is rejected.
    ...                6. A valid override is accepted and can be cleared.
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test only validates on v2 data engine
    END

    Given Update Setting Node Group Override Should Fail    replica-soft-anti-affinity    ${SETTING_GROUP}    true
    And Update Setting Node Group Override Should Fail    data-engine-cpu-mask    bad group!    {"v2":"0x1"}
    And Update Setting Node Group Override Should Fail    data-engine-cpu-mask    ${SETTING_GROUP}    {"v2":"abc"}
    And Set setting data-engine-spdk-startup-options to {"iobuf_set_options":1} will fail
    And Set setting system-managed-node-components-resource-requirements to {"csi-attacher":{}} will fail

    When Set node group ${SETTING_GROUP} override {"v2":"0x1"} on setting data-engine-cpu-mask
    Then Setting data-engine-cpu-mask should have node group ${SETTING_GROUP} override {"v2":"0x1"}

    When Clear node group overrides of setting data-engine-cpu-mask
    Then Setting data-engine-cpu-mask should have no node group overrides
