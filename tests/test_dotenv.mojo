"""Tests for envo.dotenv -- .env parsing, interpolation, process loading, and emission."""

from std.collections import Dict, List, Optional
from std.testing import assert_equal, assert_false, assert_true

from envo.dotenv import (
    load_dotenv,
    load_dotenv_chain,
    parse_dotenv,
    parse_dotenv_file,
    to_dotenv,
    to_dotenv_file,
)
from envo.env import ScopedEnv, getenv, has_env
from envo.secret import Secret


@fieldwise_init
struct DbDotenv(Defaultable, Movable):
    var host: String
    var port: UInt16
    var password: Secret

    def __init__(out self):
        self.host = "localhost"
        self.port = 5432
        self.password = Secret("super-secret")


@fieldwise_init
struct AppDotenv(Defaultable, Movable):
    var name: String
    var debug: Bool
    var tags: List[String]
    var note: Optional[String]
    var db: DbDotenv

    def __init__(out self):
        self.name = "my app"
        self.debug = True
        self.tags = List[String]()
        self.tags.append("api")
        self.tags.append("v1")
        self.note = Optional[String]("hello world")
        self.db = DbDotenv()


def test_parse_basic_syntax() raises:
    var content = """\xef\xbb\xbf
# Leading comment
HOST=localhost   # inline comment
export PORT = 8080
SINGLE='literal $HOST \\n not expanded'
DOUBLE="line1\\nline2\\t\\"quoted\\""
EMPTY=
MALFORMED_LINE_WITHOUT_EQUALS
"""
    var vars = parse_dotenv(content)
    assert_equal(vars["HOST"], "localhost")
    assert_equal(vars["PORT"], "8080")
    assert_equal(vars["SINGLE"], "literal $HOST \\n not expanded")
    assert_equal(vars["DOUBLE"], 'line1\nline2\t"quoted"')
    assert_equal(vars["EMPTY"], "")
    assert_false("MALFORMED_LINE_WITHOUT_EQUALS" in vars)


def test_parse_multiline_quotes() raises:
    var content = """
CERT="-----BEGIN-----
LINE2
-----END-----"
RAW_MULTI='first
second'
"""
    var vars = parse_dotenv(content)
    assert_equal(vars["CERT"], "-----BEGIN-----\nLINE2\n-----END-----")
    assert_equal(vars["RAW_MULTI"], "first\nsecond")


def test_variable_interpolation() raises:
    with ScopedEnv("__ENVO_EXT_HOST__", "ext.local"):
        var content = """
PROTO=https
HOST=$__ENVO_EXT_HOST__
PORT=${APP_PORT:-8443}
EMPTY_VAL=
FALLBACK_COLON=${EMPTY_VAL:-used_when_empty}
FALLBACK_DASH=${EMPTY_VAL-not_used_when_empty}
MISSING_DASH=${__ENVO_MISSING_X__-used_when_unset}
URL="${PROTO}://${HOST}:${PORT}/api"
LITERAL_DOLLAR="price is \\$5"
"""
        var vars = parse_dotenv(content)
        assert_equal(vars["HOST"], "ext.local")
        assert_equal(vars["PORT"], "8443")
        assert_equal(vars["FALLBACK_COLON"], "used_when_empty")
        assert_equal(vars["FALLBACK_DASH"], "")
        assert_equal(vars["MISSING_DASH"], "used_when_unset")
        assert_equal(vars["URL"], "https://ext.local:8443/api")
        assert_equal(vars["LITERAL_DOLLAR"], "price is $5")


def test_required_expansion_error() raises:
    var raised = False
    try:
        _ = parse_dotenv("TOKEN=${__ENVO_MUST_EXIST__:?'must set token'}")
    except e:
        raised = "__ENVO_MUST_EXIST__" in String(e)
    assert_true(raised, "${VAR:?msg} must raise when unset")


def test_expand_disabled() raises:
    var vars = parse_dotenv("A=1\nB=$A/${A:-2}\n", expand=False)
    assert_equal(vars["B"], "$A/${A:-2}")


def test_unterminated_quote_raises() raises:
    var r1 = False
    try:
        _ = parse_dotenv('KEY="unterminated\n')
    except:
        r1 = True
    assert_true(r1, "unterminated double quote must raise")

    var r2 = False
    try:
        _ = parse_dotenv("KEY='unterminated\n")
    except:
        r2 = True
    assert_true(r2, "unterminated single quote must raise")


def test_load_dotenv_and_override() raises:
    var path = "/tmp/envo_test_load.env"
    with open(path, "w") as f:
        f.write("__ENVO_LD_A=from_file\n__ENVO_LD_B=only_file\n")

    var scope = ScopedEnv("__ENVO_LD_A", "from_os")
    scope.remove("__ENVO_LD_B")
    with scope:
        # override=False preserves OS env
        var loaded = load_dotenv(path, override=False, required=True)
        assert_equal(loaded["__ENVO_LD_A"], "from_file")
        assert_equal(getenv("__ENVO_LD_A").value(), "from_os")
        assert_equal(getenv("__ENVO_LD_B").value(), "only_file")

        # override=True overwrites OS env
        _ = load_dotenv(path, override=True, required=True)
        assert_equal(getenv("__ENVO_LD_A").value(), "from_file")

    # Missing file with required=False returns empty Dict
    var empty = load_dotenv("/tmp/envo_does_not_exist.env", required=False)
    assert_equal(len(empty), 0)

    # Missing file with required=True raises
    var raised = False
    try:
        _ = load_dotenv("/tmp/envo_does_not_exist.env", required=True)
    except:
        raised = True
    assert_true(raised)


def test_load_dotenv_chain() raises:
    var p1 = "/tmp/envo_chain_base.env"
    var p2 = "/tmp/envo_chain_local.env"
    with open(p1, "w") as f:
        f.write("__ENVO_CH_HOST=base\n__ENVO_CH_PORT=8000\n")
    with open(p2, "w") as f:
        f.write(
            "__ENVO_CH_HOST=local\n__ENVO_CH_URL=http://${__ENVO_CH_HOST}:${__ENVO_CH_PORT}\n"
        )

    var paths = List[String]()
    paths.append(p1)
    paths.append("/tmp/envo_chain_missing.env")
    paths.append(p2)

    var scope = ScopedEnv()
    scope.remove("__ENVO_CH_HOST")
    scope.remove("__ENVO_CH_PORT")
    scope.remove("__ENVO_CH_URL")
    with scope:
        var merged = load_dotenv_chain(paths, override=True)
        assert_equal(merged["__ENVO_CH_HOST"], "local")
        assert_equal(merged["__ENVO_CH_PORT"], "8000")
        assert_equal(merged["__ENVO_CH_URL"], "http://local:8000")
        assert_equal(getenv("__ENVO_CH_URL").value(), "http://local:8000")


def test_to_dotenv_and_file() raises:
    var cfg = AppDotenv()
    var redacted = to_dotenv[AppDotenv, prefix="APP_"](cfg)
    assert_true('APP_NAME="my app"' in redacted)
    assert_true("APP_DEBUG=true" in redacted)
    assert_true("APP_DB__HOST=localhost" in redacted)
    assert_true("APP_DB__PORT=5432" in redacted)
    assert_true("APP_DB__PASSWORD=[REDACTED]" in redacted)
    assert_false("super-secret" in redacted)

    var exposed = to_dotenv[AppDotenv, prefix="APP_"](cfg, expose_secrets=True)
    assert_true("APP_DB__PASSWORD=super-secret" in exposed)

    var out_path = "/tmp/envo_test_emit.env"
    to_dotenv_file[AppDotenv, prefix="APP_"](cfg, out_path, expose_secrets=True)
    var reparsed = parse_dotenv_file(out_path)
    assert_equal(reparsed["APP_NAME"], "my app")
    assert_equal(reparsed["APP_DB__PASSWORD"], "super-secret")


def main() raises:
    test_parse_basic_syntax()
    test_parse_multiline_quotes()
    test_variable_interpolation()
    test_required_expansion_error()
    test_expand_disabled()
    test_unterminated_quote_raises()
    test_load_dotenv_and_override()
    test_load_dotenv_chain()
    test_to_dotenv_and_file()
    print("All dotenv tests passed.")
