from secret import Secret


class secret_keywords:

    def __init__(self):
        self.secret = Secret()

    def create_secret(self):
        self.secret.create()

    def cleanup_secrets(self):
        self.secret.cleanup()

    def create_dummy_registry_secret(self, name):
        self.secret.create_dummy_registry_secret(name)

    def create_backup_encryption_secret(self, name, key=None):
        self.secret.create_backup_encryption_secret(name, key)

    def delete_secret(self, name, namespace="longhorn-system"):
        self.secret.delete(name, namespace)
