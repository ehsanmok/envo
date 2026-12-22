"""Example 03 -- Secret redaction, *_FILE secret mounts, and Validatable."""

from envo import Envo, ScopedEnv, Secret, Validatable, Validator


@fieldwise_init
struct PaymentConfig(Copyable, Defaultable, Movable, Validatable):
    var endpoint: String
    var timeout_ms: Int
    var api_key: Secret

    def __init__(out self):
        self.endpoint = "https://api.example.com"
        self.timeout_ms = 5000
        self.api_key = Secret()

    def validate(self, mut v: Validator):
        v.check_url("endpoint", self.endpoint)
        v.check_range("timeout_ms", self.timeout_ms, 100, 60000)
        v.check("api_key", Bool(self.api_key), "api_key must not be empty")


def main() raises:
    # Simulate a Docker / Kubernetes mounted secret file
    var secret_path = "/tmp/envo_ex03_api_key.txt"
    with open(secret_path, "w") as f:
        f.write("sk-live-example-token\n")

    with ScopedEnv("PAY_API_KEY_FILE", secret_path):
        var loader = Envo[PaymentConfig]()
        loader.with_env[prefix="PAY_"]()
        var cfg = loader^.build_validated()

        print("Endpoint:", cfg.endpoint)
        print("Logged key (safe):", cfg.api_key)  # [REDACTED]
        print("Key byte length:", cfg.api_key.byte_length())
