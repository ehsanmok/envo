"""Envo quick-start example -- layered typed config loading."""

from std.collections import List

from envo import ScopedEnv, getenv, getenv_as_or, getenv_or, load_config


@fieldwise_init
struct ServerConfig(Defaultable, Movable, Writable):
    """Server configuration loaded from TOML, env vars, and CLI."""

    var host: String
    var port: UInt16
    var debug: Bool
    var max_conns: Int
    var db_url: String

    def __init__(out self):
        self.host = "localhost"
        self.port = 8080
        self.debug = False
        self.max_conns = 100
        self.db_url = "postgres://localhost/mydb"

    def write_to[W: Writer](self, mut writer: W):
        writer.write(
            "ServerConfig { host=",
            self.host,
            ", port=",
            self.port,
            ", debug=",
            self.debug,
            ", max_conns=",
            self.max_conns,
            ", db_url=",
            self.db_url,
            " }",
        )


def main() raises:
    print("=== Raw & typed env access ===")
    var home = getenv("HOME")
    if home:
        print("HOME =", home.value())
    print("PORT (default) =", getenv_or("PORT", "8080"))
    print("WORKERS (typed) =", getenv_as_or[Int]("WORKERS", 4))

    print("\n=== Layered load_config (TOML < env < CLI) ===")
    var toml_content = """host = "db.internal"
port = 5432
debug = false
max_conns = 50
db_url = "postgres://db.internal/prod"
"""
    var cfg_path = "/tmp/envo_example.toml"
    with open(cfg_path, "w") as f:
        f.write(toml_content)

    with ScopedEnv("PORT", "9090"):
        var args = List[String]()
        args.append("--host=api.prod.example.com")
        args.append("--debug")
        var cfg = load_config[ServerConfig](cfg_path, args=args^)
        print("Resolved:", cfg)
