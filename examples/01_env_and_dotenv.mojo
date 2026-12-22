"""Example 01 -- Typed env reads, ScopedEnv, and .env variable interpolation."""

from std.collections import Dict, List

from envo import (
    EnvValue,
    ScopedEnv,
    environ,
    getenv_as_or,
    load_dotenv,
    parse_dotenv,
    require_env_as,
)


@fieldwise_init
struct LogLevel(Copyable, EnvValue, Movable, Writable):
    """Custom EnvValue domain type."""

    var name: String

    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        var low = raw.lower()
        if low == "debug" or low == "info" or low == "warn" or low == "error":
            return Self(low)
        raise Error("invalid log level: " + raw)

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.name)


def main() raises:
    var overrides = Dict[String, String]()
    overrides["DEMO_PORT"] = "8443"
    overrides["DEMO_TLS"] = "yes"
    overrides["DEMO_HOSTS"] = "api.local, admin.local"
    overrides["DEMO_LOG"] = "INFO"

    with ScopedEnv(overrides):
        var port = require_env_as[UInt16]("DEMO_PORT")
        var tls = getenv_as_or[Bool]("DEMO_TLS", False)
        var hosts = require_env_as[List[String]]("DEMO_HOSTS")
        var level = require_env_as[LogLevel]("DEMO_LOG")
        var snap = environ(prefix="DEMO_")
        print("Port:", port, "TLS:", tls, "Log:", level)
        print("Hosts:", len(hosts), "DEMO_* vars:", len(snap))

    # .env parsing with ${VAR:-default} interpolation
    var dotenv_text = """
# Service settings
HOST=127.0.0.1
PORT=${API_PORT:-9000}
BASE_URL="http://${HOST}:${PORT}/v1"
"""
    var parsed = parse_dotenv(dotenv_text)
    print("Interpolated BASE_URL:", parsed["BASE_URL"])

    # Load a .env file into process env inside a ScopedEnv
    var path = "/tmp/envo_ex01.env"
    with open(path, "w") as f:
        f.write("EX01_GREETING=hello-from-dotenv\n")
    with ScopedEnv.unset("EX01_GREETING"):
        var loaded = load_dotenv(path, required=True)
        print("Loaded keys:", len(loaded))
