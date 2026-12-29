*** Settings ***
Documentation    Setting Keywords

Library    Collections
Library    ../libs/keywords/setting_keywords.py

*** Keywords ***
Get setting ${setting_key}
    ${value} =    get_setting    ${setting_key}
    RETURN    ${value}

Set setting ${setting_key} to ${setting_value} will fail
    Run Keyword And Expect Error    *    update_setting    ${setting_key}    ${setting_value}    retry=False

Setting ${setting_key} is set to ${setting_value}
    update_setting    ${setting_key}    ${setting_value}

Update Setting To Invalid Value And Verify
    [Arguments]    ${setting_key}    ${setting_value}
    ${expected_value} =    get_setting    ${setting_key}
    Run Keyword And Expect Error    *    update_setting    ${setting_key}    ${setting_value}    retry=False
    ${current_value} =    get_setting    ${setting_key}
    Should Be Equal    ${current_value}    ${expected_value}

Update Setting To Valid Value And Verify
    [Arguments]    ${setting_key}    ${setting_value}    ${expected_value}
    update_setting    ${setting_key}    ${setting_value}
    ${value} =    get_setting    ${setting_key}
    Should Be Equal    ${value}    ${expected_value}

Setting ${setting_key} should be ${setting_value}
    ${current_value} =    get_setting    ${setting_key}
    Should Be Equal    ${current_value}    ${setting_value}

Set setting ${setting_key} to ${setting_value} with node group ${group} override ${override}
    ${overrides} =    Create Dictionary    ${group}=${override}
    update_setting_with_node_group_overrides    ${setting_key}    ${setting_value}    ${overrides}

Set node group ${group} override ${override} on setting ${setting_key}
    set_setting_node_group_override    ${setting_key}    ${group}    ${override}

Clear node group overrides of setting ${setting_key}
    clear_setting_node_group_overrides    ${setting_key}

Clear value and node group overrides of setting ${setting_key}
    update_setting_with_node_group_overrides    ${setting_key}    ${EMPTY}    ${None}

Setting ${setting_key} should have node group ${group} override ${override}
    ${overrides} =    get_setting_node_group_overrides    ${setting_key}
    Dictionary Should Contain Item    ${overrides}    ${group}    ${override}

Setting ${setting_key} should have no node group overrides
    ${overrides} =    get_setting_node_group_overrides    ${setting_key}
    Should Be Empty    ${overrides}

Wait for setting ${setting_key} applied
    wait_for_setting_applied    ${setting_key}

Update Setting Node Group Override Should Fail
    [Documentation]    Expect the webhook to reject the override and verify
    ...                the setting value and overrides are left untouched.
    [Arguments]    ${setting_key}    ${group}    ${override}
    ${expected_value} =    get_setting    ${setting_key}
    ${expected_overrides} =    get_setting_node_group_overrides    ${setting_key}
    Run Keyword And Expect Error    *    set_setting_node_group_override    ${setting_key}    ${group}    ${override}
    ${current_value} =    get_setting    ${setting_key}
    ${current_overrides} =    get_setting_node_group_overrides    ${setting_key}
    Should Be Equal    ${current_value}    ${expected_value}
    Dictionaries Should Be Equal    ${current_overrides}    ${expected_overrides}
