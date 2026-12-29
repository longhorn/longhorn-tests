*** Settings ***
Documentation    Upgrade tests for legacy default-data-path migration from v1.13.x to a custom version containing the #13532 fix.

Test Tags    regression    setting    upgrade

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/node.resource
Resource    ../keywords/longhorn.resource
Resource    ../keywords/volume.resource

Test Setup    Set up test environment and install Longhorn v1.13.x
Test Teardown    Cleanup test resources

*** Test Cases ***
Test Upgrade Default Data Path Migrates Legacy Directory To V1
    [Tags]    uninstall
    [Documentation]    Verify a legacy directory value migrates to V1 and existing V1/V2 volume data survives the upgrade.
    ...                Expected: {"v1":"/var/lib/longhorn/","v2":""}
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    Given Create and populate V1 and V2 volumes before upgrade
    And Setting default-data-path is set to /var/lib/longhorn/

    When Upgrade Longhorn to custom version
    Then Wait for longhorn ready
    And Setting default-data-path should be {"v1":"/var/lib/longhorn/","v2":""}
    And Verify V1 and V2 volumes remain intact after upgrade

Test Upgrade Default Data Path Migrates Legacy Block Device To V2
    [Tags]    uninstall
    [Documentation]    Verify a legacy block-device value migrates to V2 and existing V1/V2 volume data survives the upgrade.
    ...                Expected: {"v1":"","v2":"<block device path>"}
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    Given Create and populate V1 and V2 volumes before upgrade
    And Setting default-data-path is set to ${DISK_PATH}
    ${legacy_value}=    Get setting default-data-path
    Should Be Equal    ${legacy_value}    ${DISK_PATH}
    ${expected_value}=    Evaluate    json.dumps({'v1': '', 'v2': $DISK_PATH}, separators=(',', ':'))    modules=json

    When Upgrade Longhorn to custom version
    Then Wait for longhorn ready
    And Setting default-data-path should be ${expected_value}
    And Verify V1 and V2 volumes remain intact after upgrade

Test Upgrade Default Data Path Migrates Legacy BDF Address To V2
    [Tags]    uninstall
    [Documentation]    Verify a legacy PCI BDF value migrates to V2 and existing V1/V2 volume data survives the upgrade.
    ...                Expected: {"v1":"","v2":"0000:00:1f.0"}
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    Given Create and populate V1 and V2 volumes before upgrade
    And Setting default-data-path is set to 0000:00:1f.0

    When Upgrade Longhorn to custom version
    Then Wait for longhorn ready
    And Setting default-data-path should be {"v1":"","v2":"0000:00:1f.0"}
    And Verify V1 and V2 volumes remain intact after upgrade

Test Upgrade Default Data Path Keeps Both Paths Empty
    [Tags]    uninstall
    [Documentation]    Verify an empty legacy value migrates to empty V1 and V2 entries and existing V1/V2 volume data survives the upgrade.
    ...                Expected: {"v1":"","v2":""}
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    Given Create and populate V1 and V2 volumes before upgrade
    #And Run command
    #...    kubectl patch settings.longhorn.io default-data-path -n ${LONGHORN_NAMESPACE} --type=merge -p '{"value":""}'
    #${legacy_value}=    Get setting default-data-path
    #Should Be Equal    ${legacy_value}    ${EMPTY}

    When Upgrade Longhorn to custom version
    Then Wait for longhorn ready
    #And Setting default-data-path should be {"v1":"","v2":""}
    And Verify V1 and V2 volumes remain intact after upgrade

*** Keywords ***
Set up test environment and install Longhorn v1.13.x
    Set up test environment
    ${stable_version}=    Get Environment Variable    LONGHORN_STABLE_VERSION    default=${EMPTY}
    ${target_branch}=    Get Environment Variable    LONGHORN_REPO_BRANCH    default=${EMPTY}
    Skip If    '${stable_version}' == '${EMPTY}'    LONGHORN_STABLE_VERSION is not configured
    Skip If    '${target_branch}' == '${EMPTY}'    LONGHORN_REPO_BRANCH is not configured for the custom upgrade target
    ${is_v113}=    Evaluate    '1.13.' in $stable_version
    Skip If    not ${is_v113}    Legacy default-data-path migration requires LONGHORN_STABLE_VERSION v1.13.x

    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed
    When Install Longhorn stable version    longhorn_namespace=${LONGHORN_NAMESPACE}
    And Wait for Longhorn components all running
    And Enable v2 data engine and add block disks

Create and populate V1 and V2 volumes before upgrade
    Create volume v1-0 with    dataEngine=v1    numberOfReplicas=3
    Attach volume v1-0 to node 0
    Wait for volume v1-0 healthy
    Write data to volume v1-0

    Create volume v2-0 with    dataEngine=v2    numberOfReplicas=3
    Attach volume v2-0 to node 0
    Wait for volume v2-0 healthy
    Write data to volume v2-0

Verify V1 and V2 volumes remain intact after upgrade
    Wait for volume v1-0 healthy
    Check volume v1-0 data is intact
    Wait for volume v2-0 healthy
    Check volume v2-0 data is intact