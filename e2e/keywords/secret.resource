*** Settings ***
Documentation    Secret Keywords

Library    Collections
Library    ../libs/keywords/common_keywords.py
Library    ../libs/keywords/secret_keywords.py

*** Keywords ***
Create crypto secret
    create_secret

Create dummy registry secret ${secret_id}
    ${secret_name} =    generate_name_with_suffix    registry-secret    ${secret_id}
    create_dummy_registry_secret    ${secret_name}
    RETURN    ${secret_name}

Create backup encryption secret ${secret_name}
    [Arguments]    ${key}=${None}
    create_backup_encryption_secret    ${secret_name}    ${key}

Create backup encryption secret ${secret_name} with key ${key}
    create_backup_encryption_secret    ${secret_name}    ${key}

Delete secret ${secret_name}
    delete_secret    ${secret_name}
