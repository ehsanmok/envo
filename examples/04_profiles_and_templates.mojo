"""Example 04 -- Profile overrides, .env.example template, and CLI/env help."""

from std.collections import Optional

from envo import Envo, ScopedEnv, Secret, env_help, env_template


@fieldwise_init
struct CacheConfig(Defaultable, Movable):
    var url: String
    var ttl_sec: Int

    def __init__(out self):
        self.url = "redis://127.0.0.1:6379"
        self.ttl_sec = 300


@fieldwise_init
struct WorkerConfig(Defaultable, Movable):
    var concurrency: Int
    var region: Optional[String]
    var signing_key: Secret
    var cache: CacheConfig

    def __init__(out self):
        self.concurrency = 4
        self.region = None
        self.signing_key = Secret()
        self.cache = CacheConfig()


def main() raises:
    var base = "/tmp/envo_ex04_worker.toml"
    var prod = "/tmp/envo_ex04_worker.prod.toml"
    with open(base, "w") as f:
        f.write('concurrency = 4\n\n[cache]\nurl = "redis://localhost:6379"\n')
    with open(prod, "w") as f:
        f.write(
            'concurrency = 32\n\n[cache]\nurl = "redis://cache.prod:6379"\n'
        )

    with ScopedEnv("APP_ENV", "prod"):
        var loader = Envo[WorkerConfig]()
        loader.with_profile(base, profile_env="APP_ENV")
        var cfg = loader^.build()
        print("Prod concurrency:", cfg.concurrency, "cache:", cfg.cache.url)

    print("\n=== Generated .env.example ===")
    print(env_template[WorkerConfig, prefix="WORKER_"]())

    print("=== Generated CLI + Env Help ===")
    print(env_help[WorkerConfig, prefix="WORKER_"]("worker"))
