*** Settings ***
Documentation    Instance Manager Test Cases

Test Tags    regression    instance-manager

Resource    ../keywords/variables.resource
Resource    ../keywords/common.resource
Resource    ../keywords/volume.resource
Resource    ../keywords/setting.resource
Resource    ../keywords/longhorn.resource

Test Setup    Set up test environment
Test Teardown    Cleanup test resources

*** Variables ***
${CPU_SETTING_TEMPLATE}    {"local": "1", "v1":"%s","v2":"%s"}

*** Keywords ***
Set guaranteed-instance-manager-cpu to v1=${v1} v2=${v2}
    ${value} =    Evaluate    '''${CPU_SETTING_TEMPLATE}''' % ('${v1}', '${v2}')
    Setting guaranteed-instance-manager-cpu is set to ${value}

Kubernetes version should be at least 1.${minor}
    ${actual} =    get_kubernetes_minor_version
    Skip If    ${actual} < ${minor}    Requires Kubernetes v1.${minor}+, got v1.${actual}

Kubernetes version should be below 1.${minor}
    ${actual} =    get_kubernetes_minor_version
    Skip If    ${actual} >= ${minor}    Requires Kubernetes below v1.${minor}, got v1.${actual}

*** Test Cases ***
Resize v1 Instance Manager CPU In Place
    [Documentation]    Verify the v1 instance manager CPU request is resized in place
    ...    (no pod restart, no volume disruption) when guaranteed-instance-manager-cpu changes.
    ...    Issue: https://github.com/longhorn/longhorn/issues/11029
    ...    Requires Kubernetes v1.35+.
    Given Kubernetes version should be at least 1.35
    And Create volume 0 with    dataEngine=v1
    And Attach volume 0
    And Wait for volume 0 healthy
    And Keep writing data to volume 0
    And Record v1 instance manager pods
    FOR    ${cpu}    IN    20    5
        When Set guaranteed-instance-manager-cpu to v1=${cpu} v2=12
        Then Wait for v1 instance manager pods resized in place without disruption
        And Wait for volume 0 healthy
    END
    And Check volume 0 works

Apply v1 Instance Manager CPU By Recreation On Kubernetes Without In-Place Resize
    [Documentation]    On Kubernetes v1.34 or below, the pod isn't resized in place. The new CPU
    ...    value takes effect only after all volumes are detached and the pod is recreated.
    ...    Issue: https://github.com/longhorn/longhorn/issues/11029
    Given Kubernetes version should be below 1.35
    And Create volume 0 with    dataEngine=v1
    And Attach volume 0
    And Wait for volume 0 healthy
    And Record v1 instance manager pods
    When Set guaranteed-instance-manager-cpu to v1=20 v2=12
    Then Check v1 instance manager pods are not resized nor restarted
    When Detach volume 0
    And Wait for volume 0 detached
    Then Wait for v1 instance manager pods recreated with new cpu request

Resize v1 Instance Manager In Place And Apply v2 After Detach
    [Documentation]    With both v1 and v2 volumes attached, v1 is resized in place right away,
    ...    while v2 is applied only after its volumes are detached.
    ...    Issue: https://github.com/longhorn/longhorn/issues/11029
    ...    Requires Kubernetes v1.35+ and a v2 data engine enabled cluster.
    Given Kubernetes version should be at least 1.35
    And Create volume 0 with    dataEngine=v1
    And Create volume 1 with    dataEngine=v2
    And Attach volume 0
    And Attach volume 1
    And Wait for volume 0 healthy
    And Wait for volume 1 healthy
    And Record v1 instance manager pods
    And Record v2 instance manager pods
    When Set guaranteed-instance-manager-cpu to v1=20 v2=20
    Then Wait for v1 instance manager pods resized in place without disruption
    And Check v2 instance manager pods are not resized nor restarted
    When Detach volume 1
    And Wait for volume 1 detached
    Then Wait for v2 instance manager pods recreated with new cpu request
    And Check volume 0 works
