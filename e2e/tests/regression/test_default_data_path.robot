*** Settings ***
Documentation    E2E tests for data-engine-specific default-data-path behavior

Test Tags    regression    setting    node-disk

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/node.resource
Resource    ../keywords/longhorn.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Test Cases ***

Test Default Data Path Creates V1 Filesystem And V2 Block Disks
    [Tags]    uninstall
    [Documentation]    Verify V1 and V2 create independent default disks from default-data-path.
    ...                V1 uses a filesystem directory, while V2 uses a block device path.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test requires v2 data engine support
    END
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${install_method}=    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${install_method}' == 'helm'
        Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.defaultDataPath = "{\"v1\":\"/var/lib/longhorn/\",\"v2\":\"${DISK_PATH}\"}" | .defaultSettings.v1DataEngine = true | .defaultSettings.v2DataEngine = true' values.yaml
    ELSE IF    '${install_method}' == 'manifest'
        ${manifest_cmd}=    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v1-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v2-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}default-data-path: '{\\"v1\\":\\"/var/lib/longhorn/\\",\\"v2\\":\\"${DISK_PATH}\\"}'" longhorn.yaml
        Install Longhorn    custom_cmd=${manifest_cmd}
    ELSE
        Skip    Default-data-path custom installation supports manifest and Helm; got ${install_method}
    END
    Wait for Longhorn components all running

    Then Setting default-data-path should be {"v1":"/var/lib/longhorn/","v2":"${DISK_PATH}"}
    FOR    ${node_id}    IN RANGE    3
        ${node_name}=    get_node_by_index    ${node_id}
        ${disks}=    Run command
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o go-template='{{range .spec.disks}}{{.diskType}}={{.path}};{{end}}'
        Should Contain    ${disks}    filesystem=/var/lib/longhorn/
        Should Contain    ${disks}    block=${DISK_PATH}
        Wait for node ${node_id} filesystem disk schedulable
        Wait for node ${node_id} block disk schedulable
    END


Test Default Data Path Does Not Create V2 Disk When V2 Is Disabled
    [Tags]    uninstall
    [Documentation]    Verify the V2 path is ignored when v2-data-engine is disabled.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test requires v2 data engine support
    END
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${install_method}=    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${install_method}' == 'helm'
        Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.defaultDataPath = "{\"v1\":\"/var/lib/longhorn/\",\"v2\":\"${DISK_PATH}\"}" | .defaultSettings.v1DataEngine = true | .defaultSettings.v2DataEngine = false' values.yaml
    ELSE IF    '${install_method}' == 'manifest'
        ${manifest_cmd}=    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v1-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v2-data-engine: false" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}default-data-path: '{\\"v1\\":\\"/var/lib/longhorn/\\",\\"v2\\":\\"${DISK_PATH}\\"}'" longhorn.yaml
        Install Longhorn    custom_cmd=${manifest_cmd}
    ELSE
        Skip    Default-data-path custom installation supports manifest and Helm; got ${install_method}
    END
    Wait for Longhorn components all running

    Then Setting default-data-path should be {"v1":"/var/lib/longhorn/","v2":"${DISK_PATH}"}
    FOR    ${node_id}    IN RANGE    3
        ${node_name}=    get_node_by_index    ${node_id}
        ${disks}=    Run command
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o go-template='{{range .spec.disks}}{{.diskType}}={{.path}};{{end}}'
        Should Contain    ${disks}    filesystem=/var/lib/longhorn/
        Should Not Contain    ${disks}    block=
        Wait for node ${node_id} filesystem disk schedulable
    END


Test Default Data Path Does Not Create V2 Disk When V2 Path Is Empty
    [Tags]    uninstall
    [Documentation]    Verify an empty V2 path does not create a block disk even when V2 is enabled.
    ...                An empty V1 path falls back to the default V1 filesystem path.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test requires v2 data engine support
    END
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${install_method}=    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${install_method}' == 'helm'
        Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.defaultDataPath = "{\"v1\":\"\",\"v2\":\"\"}" | .defaultSettings.v1DataEngine = true | .defaultSettings.v2DataEngine = true' values.yaml
    ELSE IF    '${install_method}' == 'manifest'
        ${manifest_cmd}=    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v1-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v2-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}default-data-path: '{\\"v1\\":\\"\\",\\"v2\\":\\"\\"}'" longhorn.yaml
        Install Longhorn    custom_cmd=${manifest_cmd}
    ELSE
        Skip    Default-data-path custom installation supports manifest and Helm; got ${install_method}
    END
    Wait for Longhorn components all running

    Then Setting default-data-path should be {"v1":"","v2":""}
    FOR    ${node_id}    IN RANGE    3
        ${node_name}=    get_node_by_index    ${node_id}
        ${disks}=    Run command
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o go-template='{{range .spec.disks}}{{.diskType}}={{.path}};{{end}}'
        Should Contain    ${disks}    filesystem=/var/lib/longhorn/
        Should Not Contain    ${disks}    block=
        Wait for node ${node_id} filesystem disk schedulable
    END


Test Default Data Path Does Not Create V1 Disk When V1 Is Disabled
    [Tags]    uninstall
    [Documentation]    Verify the V1 path is ignored when v1-data-engine is disabled.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test requires v2 data engine support
    END
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${install_method}=    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${install_method}' == 'helm'
        Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.defaultDataPath = "{\"v1\":\"/var/lib/longhorn/\",\"v2\":\"${DISK_PATH}\"}" | .defaultSettings.v1DataEngine = false | .defaultSettings.v2DataEngine = true' values.yaml
    ELSE IF    '${install_method}' == 'manifest'
        ${manifest_cmd}=    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v1-data-engine: false" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v2-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}default-data-path: '{\\"v1\\":\\"/var/lib/longhorn/\\",\\"v2\\":\\"${DISK_PATH}\\"}'" longhorn.yaml
        Install Longhorn    custom_cmd=${manifest_cmd}
    ELSE
        Skip    Default-data-path custom installation supports manifest and Helm; got ${install_method}
    END
    Wait for Longhorn components all running

    Then Setting default-data-path should be {"v1":"/var/lib/longhorn/","v2":"${DISK_PATH}"}
    FOR    ${node_id}    IN RANGE    3
        ${node_name}=    get_node_by_index    ${node_id}
        ${disks}=    Run command
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o go-template='{{range .spec.disks}}{{.diskType}}={{.path}};{{end}}'
        Should Not Contain    ${disks}    filesystem=
        Should Contain    ${disks}    block=${DISK_PATH}
        Wait for node ${node_id} block disk schedulable
    END


Test Default Data Path Skips V2 Disk On Node With V2 Disabled Label
    [Tags]    uninstall
    [Documentation]    Verify the labeled node gets the V1 disk but not the V2 disk, while other nodes get both.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    IF    '${DATA_ENGINE}' == 'v1'
        Skip    Test requires v2 data engine support
    END
    Given Setting deleting-confirmation-flag is set to true
    And Uninstall Longhorn
    And Check all Longhorn CRD removed

    ${disabled_node}=    get_node_by_index    2
    And Run command
    ...    kubectl label node ${disabled_node} node.longhorn.io/disable-v2-data-engine=true --overwrite

    ${install_method}=    Get Environment Variable    LONGHORN_INSTALL_METHOD    default=manifest
    IF    '${install_method}' == 'helm'
        Install Longhorn
        ...    custom_cmd=yq -i '.defaultSettings.defaultDataPath = "{\"v1\":\"/var/lib/longhorn/\",\"v2\":\"${DISK_PATH}\"}" | .defaultSettings.v1DataEngine = true | .defaultSettings.v2DataEngine = true' values.yaml
    ELSE IF    '${install_method}' == 'manifest'
        ${manifest_cmd}=    Set Variable
        ...    sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v1-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}v2-data-engine: true" longhorn.yaml && sed -i "/default-setting\\.yaml: |-/a\\${SPACE * 4}default-data-path: '{\\"v1\\":\\"/var/lib/longhorn/\\",\\"v2\\":\\"${DISK_PATH}\\"}'" longhorn.yaml
        Install Longhorn    custom_cmd=${manifest_cmd}
    ELSE
        Skip    Default-data-path custom installation supports manifest and Helm; got ${install_method}
    END
    Wait for Longhorn components all running

    Then Setting default-data-path should be {"v1":"/var/lib/longhorn/","v2":"${DISK_PATH}"}
    FOR    ${node_id}    IN RANGE    2
        ${node_name}=    get_node_by_index    ${node_id}
        ${disks}=    Run command
        ...    kubectl get nodes.longhorn.io ${node_name} -n ${LONGHORN_NAMESPACE} -o go-template='{{range .spec.disks}}{{.diskType}}={{.path}};{{end}}'
        Should Contain    ${disks}    filesystem=/var/lib/longhorn/
        Should Contain    ${disks}    block=${DISK_PATH}
        Wait for node ${node_id} filesystem disk schedulable
        Wait for node ${node_id} block disk schedulable
    END
    ${disks}=    Run command
    ...    kubectl get nodes.longhorn.io ${disabled_node} -n ${LONGHORN_NAMESPACE} -o go-template='{{range .spec.disks}}{{.diskType}}={{.path}};{{end}}'
    Should Contain    ${disks}    filesystem=/var/lib/longhorn/
    Should Not Contain    ${disks}    block=
    Wait for node 2 filesystem disk schedulable


Test Default Data Path Rejects Block Device For V1
    [Documentation]    Verify a block-device path is rejected for the V1 default-data-path value.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    ${invalid_value}=    Set Variable    {"v1":"/dev/sdb","v2":""}
    When Update Setting To Invalid Value And Verify    default-data-path    ${invalid_value}


Test Default Data Path Rejects Directory For V2
    [Documentation]    Verify a directory path is rejected for the V2 default-data-path value.
    ...                Issue: https://github.com/longhorn/longhorn/issues/13532
    ${invalid_value}=    Set Variable    {"v1":"/var/lib/longhorn/","v2":"/mnt/longhorn-data"}
    When Update Setting To Invalid Value And Verify    default-data-path    ${invalid_value}