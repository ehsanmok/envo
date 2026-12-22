"""Example 02 -- Layered Envo[T] across TOML, YAML, .env, OS env, and CLI."""

from std.collections import Dict, List

from envo import Envo, ScopedEnv


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable):
    var host: String
    var port: UInt16
    var pool_size: Int

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.pool_size = 16


@fieldwise_init
struct ServiceConfig(Copyable, Defaultable, Movable):
    var name: String
    var debug: Bool
    var tags: List[String]
    var db: DbConfig

    def __init__(out self):
        self.name = "billing-api"
        self.debug = False
        self.tags = List[String]()
        self.db = DbConfig()


def main() raises:
    var base_toml = """
name = "billing-api"
debug = true

[db]
host = "db.local"
port = 5432
pool_size = 8
"""
    var dotenv_str = """
SVC_DB__HOST=pg.staging.internal
SVC_TAGS=payments,core
"""
    var env_vars = Dict[String, String]()
    env_vars["SVC_DB__PORT"] = "6432"

    with ScopedEnv(env_vars):
        var cli = List[String]()
        cli.append("--no-debug")
        cli.append("--db.pool-size=32")
        cli.append("--tags=v1")

        var loader = Envo[ServiceConfig]()
        loader.with_toml(base_toml)
        loader.with_dotenv[prefix="SVC_"](dotenv_str)
        loader.with_env[prefix="SVC_"]()
        loader.with_cli(cli)
        var cfg = loader^.build()

        print("name:     ", cfg.name)
        print("debug:    ", cfg.debug)
        print("db.host:  ", cfg.db.host)
        print("db.port:  ", cfg.db.port)
        print("db.pool:  ", cfg.db.pool_size)
        print("tag count:", len(cfg.tags))
