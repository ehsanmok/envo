"""Tests for envo.secret -- Secret redaction, file loading, *_FILE, and morph serde."""

from std.collections import Optional
from std.testing import assert_equal, assert_false, assert_true

from morph.json import from_json, to_json
from morph.toml import from_toml
from morph.yaml import from_yaml

from envo.env import ScopedEnv, getenv_as
from envo.loader import Envo, from_env
from envo.secret import Secret


@fieldwise_init
struct AuthConfig(Defaultable, Movable):
    var issuer: String
    var api_key: Secret
    var backup_key: Optional[Secret]

    def __init__(out self):
        self.issuer = "local"
        self.api_key = Secret()
        self.backup_key = None


def test_secret_redaction_and_expose() raises:
    var s = Secret("sk-live-987654")
    assert_equal(String(s), "[REDACTED]")
    assert_equal(s.expose(), "sk-live-987654")
    assert_false(s.is_empty())
    assert_equal(s.byte_length(), 14)
    assert_true(Bool(s))

    var empty = Secret()
    assert_true(empty.is_empty())
    assert_false(Bool(empty))
    assert_equal(String(empty), "[REDACTED]")

    assert_true(s == Secret("sk-live-987654"))
    assert_true(s != Secret("sk-live-000000"))


def test_secret_from_file() raises:
    var p1 = "/tmp/envo_secret_lf.txt"
    with open(p1, "w") as f:
        f.write("my-k8s-token\n")
    var s1 = Secret.from_file(p1)
    assert_equal(s1.expose(), "my-k8s-token")

    var p2 = "/tmp/envo_secret_crlf.txt"
    with open(p2, "w") as f:
        f.write("win-token\r\n")
    var s2 = Secret.from_file(p2)
    assert_equal(s2.expose(), "win-token")

    var p3 = "/tmp/envo_secret_multiline.txt"
    with open(p3, "w") as f:
        f.write("line1\nline2\n")
    var s3 = Secret.from_file(p3)
    assert_equal(s3.expose(), "line1\nline2")


def test_secret_getenv_and_file_suffix() raises:
    var sec_path = "/tmp/envo_db_pass_secret.txt"
    with open(sec_path, "w") as f:
        f.write("mounted-secret-value\n")

    with ScopedEnv("__ENVO_SEC_DIRECT__", "direct-token"):
        var got = getenv_as[Secret]("__ENVO_SEC_DIRECT__")
        assert_true(Bool(got))
        assert_equal(got.value().expose(), "direct-token")

    var scope = ScopedEnv("AUTH_API_KEY_FILE", sec_path)
    scope.remove("AUTH_API_KEY")
    scope.set("AUTH_BACKUP_KEY", "backup-123")
    with scope:
        var cfg = from_env[AuthConfig, prefix="AUTH_"]()
        assert_equal(cfg.api_key.expose(), "mounted-secret-value")
        assert_true(Bool(cfg.backup_key))
        assert_equal(cfg.backup_key.value().expose(), "backup-123")


def test_secret_morph_serde_and_envo_layers() raises:
    var toml_str = 'issuer = "prod"\napi_key = "from-toml"\n'
    var cfg_toml = from_toml[AuthConfig](toml_str)
    assert_equal(cfg_toml.issuer, "prod")
    assert_equal(cfg_toml.api_key.expose(), "from-toml")

    var yaml_str = "issuer: staging\napi_key: from-yaml\n"
    var cfg_yaml = from_yaml[AuthConfig](yaml_str)
    assert_equal(cfg_yaml.api_key.expose(), "from-yaml")

    var json_str = '{"issuer":"dev","api_key":"from-json"}'
    var cfg_json = from_json[AuthConfig](json_str)
    assert_equal(cfg_json.api_key.expose(), "from-json")

    # Serializing back to JSON must remain redacted
    var dumped = to_json(cfg_json)
    assert_false("from-json" in dumped)
    assert_true("[REDACTED]" in dumped)

    # Envo layered override with Secret
    var loader = Envo[AuthConfig]()
    loader.with_toml(toml_str)
    var cli = List[String]()
    cli.append("--api-key=from-cli")
    loader.with_cli(cli)
    var final_cfg = loader^.build()
    assert_equal(final_cfg.issuer, "prod")
    assert_equal(final_cfg.api_key.expose(), "from-cli")


def main() raises:
    test_secret_redaction_and_expose()
    test_secret_from_file()
    test_secret_getenv_and_file_suffix()
    test_secret_morph_serde_and_envo_layers()
    print("All secret tests passed.")
