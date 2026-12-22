"""Tests for envo.env -- raw/typed env reads, EnvValue, environ, and ScopedEnv."""

from std.collections import Dict, List, Optional
from std.testing import assert_equal, assert_false, assert_true

from envo.env import (
    EnvValue,
    ScopedEnv,
    environ,
    getenv,
    getenv_as,
    getenv_as_or,
    getenv_or,
    getenv_raw,
    has_env,
    require_env,
    require_env_as,
    setenv,
    unsetenv,
)


@fieldwise_init
struct LogLevel(Copyable, EnvValue, Equatable, Movable):
    """Custom user type conforming to EnvValue."""

    var level: Int

    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        var low = raw.lower()
        if low == "debug":
            return Self(10)
        if low == "info":
            return Self(20)
        if low == "warn":
            return Self(30)
        if low == "error":
            return Self(40)
        raise Error("unknown log level: " + raw)


def test_getenv_known_and_missing() raises:
    var val = getenv("PATH")
    assert_true(Bool(val), "PATH must be set")
    assert_true(val.value().byte_length() > 0, "PATH must be non-empty")

    var missing = getenv("__ENVO_DEFINITELY_NOT_SET_XYZ__")
    assert_false(Bool(missing), "unset var must return None")


def test_getenv_raw_vs_getenv_empty() raises:
    var key = "__ENVO_TEST_EMPTY_RAW__"
    with ScopedEnv(key, ""):
        assert_true(has_env(key), "has_env must be True for empty var")
        var raw = getenv_raw(key)
        assert_true(Bool(raw), "getenv_raw must return Some('') for empty var")
        assert_equal(raw.value(), "")
        var non_empty = getenv(key)
        assert_false(
            Bool(non_empty), "getenv must treat empty var as absent (None)"
        )
    assert_false(has_env(key), "ScopedEnv must restore unset state")


def test_getenv_or_and_require_env() raises:
    assert_equal(getenv_or("__ENVO_ABSENT_1__", "fallback"), "fallback")
    assert_equal(getenv_or("__ENVO_ABSENT_2__", ""), "")

    var raised = False
    try:
        _ = require_env("__ENVO_REQUIRED_MISSING__")
    except e:
        raised = "__ENVO_REQUIRED_MISSING__" in String(e)
    assert_true(raised, "require_env must raise naming the missing var")

    with ScopedEnv("__ENVO_REQ_OK__", "present"):
        assert_equal(require_env("__ENVO_REQ_OK__"), "present")


def test_setenv_and_unsetenv() raises:
    var key = "__ENVO_TEST_MUT__"
    _ = unsetenv(key)
    assert_false(has_env(key))
    assert_true(setenv(key, "first"))
    assert_equal(getenv(key).value(), "first")
    # overwrite=False preserves existing value
    assert_true(setenv(key, "second", overwrite=False))
    assert_equal(getenv(key).value(), "first")
    # overwrite=True updates value
    assert_true(setenv(key, "second", overwrite=True))
    assert_equal(getenv(key).value(), "second")
    assert_true(unsetenv(key))
    assert_false(has_env(key))


def test_typed_scalars() raises:
    var overrides = Dict[String, String]()
    overrides["__ENVO_I"] = "-42"
    overrides["__ENVO_I8"] = "-128"
    overrides["__ENVO_I64"] = "9_223_372_036_854_775_807"
    overrides["__ENVO_U16"] = "65535"
    overrides["__ENVO_U64"] = "18446744073709551615"
    overrides["__ENVO_F32"] = "3.5"
    overrides["__ENVO_F64"] = "1.25e2"
    overrides["__ENVO_B1"] = "YES"
    overrides["__ENVO_B2"] = "off"
    overrides["__ENVO_VEC"] = "1.0, 2.5, 3.0, 4.5"

    with ScopedEnv(overrides):
        assert_equal(require_env_as[Int]("__ENVO_I"), -42)
        assert_equal(require_env_as[Int8]("__ENVO_I8"), Int8(-128))
        assert_equal(
            require_env_as[Int64]("__ENVO_I64"), Int64(9223372036854775807)
        )
        assert_equal(require_env_as[UInt16]("__ENVO_U16"), UInt16(65535))
        assert_equal(
            require_env_as[UInt64]("__ENVO_U64"),
            UInt64(18446744073709551615),
        )
        assert_equal(require_env_as[Float32]("__ENVO_F32"), Float32(3.5))
        assert_equal(require_env_as[Float64]("__ENVO_F64"), Float64(125.0))
        assert_true(require_env_as[Bool]("__ENVO_B1"))
        assert_false(require_env_as[Bool]("__ENVO_B2"))
        var v = require_env_as[SIMD[DType.float32, 4]]("__ENVO_VEC")
        assert_equal(v[0], Float32(1.0))
        assert_equal(v[1], Float32(2.5))
        assert_equal(v[2], Float32(3.0))
        assert_equal(v[3], Float32(4.5))
        assert_equal(getenv_as_or[Int]("__ENVO_MISSING_INT__", 777), 777)


def test_typed_parse_errors() raises:
    with ScopedEnv("__ENVO_BAD_INT__", "123abc"):
        var raised = False
        try:
            _ = getenv_as[Int]("__ENVO_BAD_INT__")
        except:
            raised = True
        assert_true(raised, "trailing garbage in int must raise")

    with ScopedEnv("__ENVO_OVERFLOW_U8__", "256"):
        var raised = False
        try:
            _ = getenv_as[UInt8]("__ENVO_OVERFLOW_U8__")
        except:
            raised = True
        assert_true(raised, "UInt8 overflow must raise")

    with ScopedEnv("__ENVO_NEG_U16__", "-1"):
        var raised = False
        try:
            _ = getenv_as[UInt16]("__ENVO_NEG_U16__")
        except:
            raised = True
        assert_true(raised, "negative unsigned int must raise")

    with ScopedEnv("__ENVO_BAD_BOOL__", "maybe"):
        var raised = False
        try:
            _ = getenv_as[Bool]("__ENVO_BAD_BOOL__")
        except:
            raised = True
        assert_true(raised, "invalid bool must raise")

    with ScopedEnv("__ENVO_BAD_FLOAT__", "3.14xyz"):
        var raised = False
        try:
            _ = getenv_as[Float64]("__ENVO_BAD_FLOAT__")
        except:
            raised = True
        assert_true(raised, "trailing garbage in float must raise")


def test_typed_containers_and_custom() raises:
    var overrides = Dict[String, String]()
    overrides["__ENVO_LIST_STR"] = "alpha, beta , gamma"
    overrides["__ENVO_LIST_INT"] = "10, 20, 30"
    overrides["__ENVO_OPT_NONE"] = "none"
    overrides["__ENVO_OPT_VAL"] = "42"
    overrides["__ENVO_LOG"] = "WARN"

    with ScopedEnv(overrides):
        var strs = require_env_as[List[String]]("__ENVO_LIST_STR")
        assert_equal(len(strs), 3)
        assert_equal(strs[0], "alpha")
        assert_equal(strs[1], "beta")
        assert_equal(strs[2], "gamma")

        var ints = require_env_as[List[Int]]("__ENVO_LIST_INT")
        assert_equal(len(ints), 3)
        assert_equal(ints[0], 10)
        assert_equal(ints[2], 30)

        var opt_none = require_env_as[Optional[Int]]("__ENVO_OPT_NONE")
        assert_false(Bool(opt_none))

        var opt_val = require_env_as[Optional[Int]]("__ENVO_OPT_VAL")
        assert_true(Bool(opt_val))
        assert_equal(opt_val.value(), 42)

        var lvl = require_env_as[LogLevel]("__ENVO_LOG")
        assert_equal(lvl.level, 30)


def test_environ_snapshot_and_prefix() raises:
    var overrides = Dict[String, String]()
    overrides["__ENVO_SNAP_A"] = "1"
    overrides["__ENVO_SNAP_B"] = "two=2"
    with ScopedEnv(overrides):
        var all_vars = environ()
        assert_true("PATH" in all_vars)
        assert_equal(all_vars["__ENVO_SNAP_A"], "1")
        assert_equal(all_vars["__ENVO_SNAP_B"], "two=2")

        var filtered = environ(prefix="__ENVO_SNAP_")
        assert_equal(len(filtered), 2)
        assert_equal(filtered["__ENVO_SNAP_A"], "1")
        assert_equal(filtered["__ENVO_SNAP_B"], "two=2")


def test_scoped_env_restores_on_exception_and_nesting() raises:
    var key = "__ENVO_SCOPED_NEST__"
    _ = setenv(key, "outer_orig")

    try:
        with ScopedEnv(key, "level1"):
            assert_equal(getenv(key).value(), "level1")
            with ScopedEnv.unset(key):
                assert_false(has_env(key))
                raise Error("boom inside nested scope")
    except:
        pass

    assert_equal(
        getenv(key).value(),
        "outer_orig",
        "ScopedEnv must restore prior value even after exception",
    )
    _ = unsetenv(key)


def main() raises:
    test_getenv_known_and_missing()
    test_getenv_raw_vs_getenv_empty()
    test_getenv_or_and_require_env()
    test_setenv_and_unsetenv()
    test_typed_scalars()
    test_typed_parse_errors()
    test_typed_containers_and_custom()
    test_environ_snapshot_and_prefix()
    test_scoped_env_restores_on_exception_and_nesting()
    print("All env tests passed.")
