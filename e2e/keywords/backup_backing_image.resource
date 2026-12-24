*** Settings ***
Documentation    Backup Backing Image Keywords

Library    Collections
Library    ../libs/keywords/backup_backing_image_keywords.py

*** Keywords ***
Create backup backing image ${backup_backing_image_name} for backing image ${backing_image_name}
    create_backup_backing_image    ${backing_image_name}    ${backup_backing_image_name}

Wait for backing image backup ${backup_backing_image_name} ready
    wait_for_backup_backing_image_ready    ${backup_backing_image_name}

Wait for backing image backup for backing image ${backing_image_name} ready
    wait_for_backup_backing_image_for_backing_image_ready    ${backing_image_name}

Restore backing image ${backing_image_name} from backup of backing image ${source_backing_image_name}
    ${backup_url} =    get_backup_backing_image_url    ${source_backing_image_name}
    ${parameters} =    Create Dictionary    backup-url=${backup_url}
    Create backing image ${backing_image_name}    source_type=restore    parameters=${parameters}
