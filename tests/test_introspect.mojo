"""Tests for envo.introspect -- describe_env, env_template, and env_help."""

from std.collections import List, Optional
from std.testing import assert_equal, assert_false, assert_true

from envo.introspect import describe_env, env_help, env_template
from envo.secret import Secret


@fieldwise_init
struct DbSpec(Defaultable, Movable):
    var host: String
    var port: UInt16
    var password: Secret

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.password = Secret()


@fieldwise_init
struct FullSpecConfig(Defaultable, Movable):
    var host: String
    var debug: Bool
    var workers: Optional[Int]
    var tags: List[String]
    var db: DbSpec

    def __init__(out self):
        self.host = "0.0.0.0"
        self.debug = False
        self.workers = None
        self.tags = List[String]()
        self.tags.append("api")
        self.db = DbSpec()


def test_describe_env_nested() raises:
    var specs = describe_env[FullSpecConfig, prefix="APP_"]()
    assert_equal(len(specs), 7)

    assert_equal(specs[0].field_path, "host")
    assert_equal(specs[0].env_var, "APP_HOST")
    assert_equal(specs[0].cli_flag, "--host")
    assert_equal(specs[0].type_name, "String")
    assert_equal(specs[0].default_value, "0.0.0.0")
    assert_false(specs[0].is_optional)
    assert_false(specs[0].is_secret)

    assert_equal(specs[2].field_path, "workers")
    assert_equal(specs[2].env_var, "APP_WORKERS")
    assert_true(specs[2].is_optional)

    assert_equal(specs[4].field_path, "db.host")
    assert_equal(specs[4].env_var, "APP_DB__HOST")
    assert_equal(specs[4].cli_flag, "--db.host")

    assert_equal(specs[5].field_path, "db.port")
    assert_equal(specs[5].env_var, "APP_DB__PORT")
    assert_equal(specs[5].cli_flag, "--db.port")
    assert_equal(specs[5].type_name, "UInt16")
    assert_equal(specs[5].default_value, "5432")

    assert_equal(specs[6].field_path, "db.password")
    assert_equal(specs[6].env_var, "APP_DB__PASSWORD")
    assert_true(specs[6].is_secret)
    assert_equal(specs[6].default_value, "<secret>")


def test_env_template() raises:
    var tpl = env_template[FullSpecConfig, prefix="APP_"]()
    assert_true("APP_HOST=0.0.0.0" in tpl)
    assert_true("APP_DEBUG=false" in tpl)
    assert_true("# APP_WORKERS=" in tpl)
    assert_true("APP_DB__PORT=5432" in tpl)
    assert_true("APP_DB__PASSWORD=<secret>" in tpl)
    assert_true("APP_DB__PASSWORD_FILE" in tpl)


def test_env_help() raises:
    var help_text = env_help[FullSpecConfig, prefix="APP_"]("my-service")
    assert_true("Usage: my-service [OPTIONS]" in help_text)
    assert_true("--db.port" in help_text)
    assert_true("APP_DB__PORT" in help_text)
    assert_true("[default: 5432]" in help_text)
    assert_true("[optional]" in help_text)


def main() raises:
    test_describe_env_nested()
    test_env_template()
    test_env_help()
    print("All introspect tests passed.")
