"""Tests for envo.loader -- load_config, Envo[T], profiles, CLI, and validation."""

from std.collections import Dict, List, Optional
from std.testing import assert_equal, assert_false, assert_true

from morph.validate import Validatable, Validator

from envo.env import EnvValue, ScopedEnv
from envo.loader import (
    Envo,
    _read_file,
    from_dotenv,
    from_dotenv_file,
    from_env,
    from_env_dict,
    load_config,
)
from envo.secret import Secret


# ---------------------------------------------------------------------------
# Test struct fixtures
# ---------------------------------------------------------------------------


@fieldwise_init
struct ServerConfig(Defaultable, Movable):
    var host: String
    var port: Int
    var debug: Bool
    var max_conns: Int
    var db_url: String

    def __init__(out self):
        self.host = "localhost"
        self.port = 8080
        self.debug = False
        self.max_conns = 10
        self.db_url = ""


@fieldwise_init
struct MinimalConfig(Defaultable, Movable):
    var name: String
    var count: Int

    def __init__(out self):
        self.name = ""
        self.count = 0


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable, Validatable):
    var host: String
    var port: UInt16
    var pool_size: Int
    var password: Secret

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.pool_size = 16
        self.password = Secret()

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", Int(self.port), 1, 65535)
        v.check_range("pool_size", self.pool_size, 1, 256)


@fieldwise_init
struct AppConfig(Copyable, Defaultable, Movable, Validatable):
    var name: String
    var debug: Bool
    var verbose: Bool
    var tags: List[String]
    var timeout_sec: Optional[Float64]
    var db: DbConfig

    def __init__(out self):
        self.name = "service"
        self.debug = False
        self.verbose = False
        self.tags = List[String]()
        self.timeout_sec = None
        self.db = DbConfig()

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)


@fieldwise_init
struct EnvironmentTag(Copyable, Defaultable, EnvValue, Movable):
    var value: String

    def __init__(out self):
        self.value = "dev"

    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        return Self(raw.lower())


@fieldwise_init
struct CustomFieldConfig(Defaultable, Movable):
    var env_tag: EnvironmentTag

    def __init__(out self):
        self.env_tag = EnvironmentTag()


# ---------------------------------------------------------------------------
# _read_file & v0.2 backwards-compatible load_config tests
# ---------------------------------------------------------------------------


def test_read_file_contents() raises:
    var content = _read_file("tests/fixtures/server.toml")
    assert_true(content.byte_length() > 0)
    assert_true("host" in content)


def test_read_file_missing() raises:
    var raised = False
    try:
        _ = _read_file("tests/fixtures/nonexistent.toml")
    except:
        raised = True
    assert_true(raised)


def test_load_toml_base_and_precedence() raises:
    var cfg = load_config[ServerConfig]("tests/fixtures/server.toml")
    assert_equal(cfg.host, "localhost")
    assert_equal(cfg.port, 8080)
    assert_false(cfg.debug)
    assert_equal(cfg.max_conns, 100)
    assert_equal(cfg.db_url, "postgres://localhost/mydb")

    var env_overrides = Dict[String, String]()
    env_overrides["HOST"] = "env.host"
    env_overrides["PORT"] = "9090"
    env_overrides["DEBUG"] = "1"
    env_overrides["MAX_CONNS"] = "50"
    with ScopedEnv(env_overrides):
        var from_env_cfg = load_config[ServerConfig](
            "tests/fixtures/server.toml"
        )
        assert_equal(from_env_cfg.host, "env.host")
        assert_equal(from_env_cfg.port, 9090)
        assert_true(from_env_cfg.debug)
        assert_equal(from_env_cfg.max_conns, 50)

        var args = List[String]()
        args.append("--host")
        args.append("cli.host")
        args.append("--port=7777")
        args.append("--no-debug")
        var from_cli = load_config[ServerConfig](
            "tests/fixtures/server.toml", args=args^
        )
        assert_equal(from_cli.host, "cli.host")
        assert_equal(from_cli.port, 7777)
        assert_false(from_cli.debug)
        assert_equal(from_cli.max_conns, 50)


def test_load_config_yaml_and_json_files() raises:
    var yaml_path = "/tmp/envo_test_server.yaml"
    with open(yaml_path, "w") as f:
        f.write("host: yaml.internal\nport: 6060\ndebug: true\n")
    var cy = load_config[ServerConfig](yaml_path)
    assert_equal(cy.host, "yaml.internal")
    assert_equal(cy.port, 6060)
    assert_true(cy.debug)
    assert_equal(cy.max_conns, 10)  # preserved struct default

    var json_path = "/tmp/envo_test_server.json"
    with open(json_path, "w") as f:
        f.write('{"host":"json.internal","port":7070}')
    var cj = load_config[ServerConfig](json_path)
    assert_equal(cj.host, "json.internal")
    assert_equal(cj.port, 7070)
    assert_false(cj.debug)


def test_cli_flags_nested_combined_lists_and_errors() raises:
    var args = List[String]()
    args.append("-dv")
    args.append("--db.host=pg.prod")
    args.append("--db.port=6432")
    args.append("--tags=web,api")
    args.append("--tags")
    args.append("v1")
    args.append("--timeout-sec=12.5")

    var loader = Envo[AppConfig]()
    loader.with_cli(args)
    var cfg = loader^.build()
    assert_true(cfg.debug)
    assert_true(cfg.verbose)
    assert_equal(cfg.db.host, "pg.prod")
    assert_equal(cfg.db.port, UInt16(6432))
    assert_equal(cfg.db.pool_size, 16)  # untouched sibling
    assert_equal(len(cfg.tags), 3)
    assert_equal(cfg.tags[0], "web")
    assert_equal(cfg.tags[1], "api")
    assert_equal(cfg.tags[2], "v1")
    assert_equal(cfg.timeout_sec.value(), Float64(12.5))

    # Unknown flag raises
    var bad = List[String]()
    bad.append("--nonexistent")
    var raised = False
    try:
        var l2 = Envo[AppConfig]()
        l2.with_cli(bad)
    except:
        raised = True
    assert_true(raised)


def test_envo_full_layering_and_profiles() raises:
    var base_toml = "/tmp/envo_prof_config.toml"
    var prod_toml = "/tmp/envo_prof_config.prod.toml"
    var dotenv_file = "/tmp/envo_prof.env"

    with open(base_toml, "w") as f:
        f.write(
            'name = "base-api"\ndebug = true\n\n[db]\nhost ='
            ' "db.local"\nport = 5432\npool_size = 8\n'
        )
    with open(prod_toml, "w") as f:
        f.write('debug = false\n\n[db]\nhost = "db.prod"\npool_size = 64\n')
    with open(dotenv_file, "w") as f:
        f.write(
            'APP_DB__PORT=6432\nAPP_DB__PASSWORD="s3cr3t"\n'
            "APP_TAGS=prod,primary\n"
        )

    var env_overrides = Dict[String, String]()
    env_overrides["APP_ENV"] = "prod"
    env_overrides["APP_NAME"] = "prod-api"
    with ScopedEnv(env_overrides):
        var loader = Envo[AppConfig]()
        loader.with_profile(base_toml, profile_env="APP_ENV")
        loader.with_dotenv_file[prefix="APP_"](dotenv_file, required=True)
        loader.with_env[prefix="APP_"]()
        var args = List[String]()
        args.append("--db.pool-size=128")
        loader.with_cli(args)
        var cfg = loader^.build_validated()

        assert_equal(cfg.name, "prod-api")  # OS env
        assert_false(cfg.debug)  # prod profile
        assert_equal(cfg.db.host, "db.prod")  # prod profile
        assert_equal(cfg.db.port, UInt16(6432))  # .env
        assert_equal(cfg.db.pool_size, 128)  # CLI
        assert_equal(cfg.db.password.expose(), "s3cr3t")  # .env
        assert_equal(len(cfg.tags), 2)
        assert_equal(cfg.tags[0], "prod")


def test_build_validated_reports_nested_errors() raises:
    var loader = Envo[AppConfig]()
    loader.with_toml('name = ""\n\n[db]\npool_size = 999\n')
    var err_msg = String("")
    try:
        _ = loader^.build_validated()
    except e:
        err_msg = String(e)
    assert_true("name" in err_msg, "error must cite root field 'name'")
    assert_true(
        "db.pool_size" in err_msg, "error must cite nested 'db.pool_size'"
    )


def test_from_env_and_from_dotenv_helpers() raises:
    var d = Dict[String, String]()
    d["APP_NAME"] = "dict-svc"
    d["APP_DB__PORT"] = "5433"
    var c1 = from_env_dict[AppConfig, prefix="APP_"](d)
    assert_equal(c1.name, "dict-svc")
    assert_equal(c1.db.port, UInt16(5433))
    assert_equal(c1.db.host, "127.0.0.1")

    var c2 = from_dotenv[AppConfig, prefix="APP_"](
        "BASE=svc\nAPP_NAME=${BASE}-dotenv\nAPP_DEBUG=true\n"
    )
    assert_equal(c2.name, "svc-dotenv")
    assert_true(c2.debug)

    var p = "/tmp/envo_from_dotenv_file.env"
    with open(p, "w") as f:
        f.write("APP_NAME=file-dotenv\n")
    var c3 = from_dotenv_file[AppConfig, prefix="APP_"](p)
    assert_equal(c3.name, "file-dotenv")

    with ScopedEnv("CUSTOM_ENV_TAG", "STAGING"):
        var custom = from_env[CustomFieldConfig, prefix="CUSTOM_"]()
        assert_equal(custom.env_tag.value, "staging")


def main() raises:
    test_read_file_contents()
    test_read_file_missing()
    test_load_toml_base_and_precedence()
    test_load_config_yaml_and_json_files()
    test_cli_flags_nested_combined_lists_and_errors()
    test_envo_full_layering_and_profiles()
    test_build_validated_reports_nested_errors()
    test_from_env_and_from_dotenv_helpers()
    print("All loader tests passed.")
