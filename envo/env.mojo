"""Process environment access, typed parsing, and scoped overrides for Mojo 1.3+.

Provides:

- **Raw and optional reads**: `getenv` (treats empty as absent for config
  layering), `getenv_raw` (distinguishes unset from empty `""`), `getenv_or`,
  `require_env`, `has_env`, and `environ`.
- **Mutation**: `setenv` and `unsetenv` wrapping `std.os`.
- **Typed parsing**: `EnvValue` trait with Mojo 1.3 retroactive `__extension`
  conformances for `String`, `Bool`, all `SIMD` scalar and vector types
  (`Int`, `UInt`, `Int8`–`Int64`, `UInt8`–`UInt64`, `Float16`/`Float32`/`Float64`),
  `Optional[T]`, and `List[T]`, exposed via `getenv_as`, `getenv_as_or`, and
  `require_env_as`.
- **Deterministic test isolation**: `ScopedEnv` context manager that sets or
  unsets variables for a `with` block and restores exact prior state on exit.

Example:

```mojo
from envo.env import getenv, getenv_as, getenv_as_or, ScopedEnv

with ScopedEnv("PORT", "9090"):
    var port = getenv_as_or[UInt16]("PORT", 8080)  # 9090
```
"""

from std.builtin.rebind import downcast, rebind, rebind_var
from std.collections import Dict, List, Optional
from std.ffi import OwnedDLHandle, external_call
from std.os import setenv as _os_setenv
from std.os import unsetenv as _os_unsetenv
from std.sys.info import CompilationTarget


# ===========================================================================
# EnvValue trait and Mojo 1.3 retroactive conformances
# ===========================================================================


trait EnvValue(Deinitable, Movable):
    """Trait for types that can be parsed from an environment variable string.

    Built-in retroactive conformances (`__extension`) cover `String`, `Bool`,
    every `SIMD` scalar/vector (`Int`, `UInt`, `Int8`–`Int64`, `UInt8`–`UInt64`,
    `Float16`/`Float32`/`Float64`, `SIMD[dtype, N]`), `Optional[T]`, and
    `List[T]`. Implement `EnvValue` on custom domain types to use them with
    `getenv_as`, `require_env_as`, `from_env`, and `Envo[T]`.
    """

    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        """Parse an instance of `Self` from a raw environment string.

        Args:
            raw: The environment variable value string.

        Returns:
            The parsed typed value.

        Raises:
            Error: If `raw` cannot be parsed as `Self`.
        """
        ...


def _trim_ascii(s: String) -> String:
    """Trim leading and trailing ASCII whitespace (` `, `\\t`, `\\r`, `\\n`)."""
    var b = s.as_bytes()
    var n = len(b)
    var start = 0
    while start < n and (
        b[start] == 0x20
        or b[start] == 0x09
        or b[start] == 0x0D
        or b[start] == 0x0A
    ):
        start += 1
    var end = n
    while end > start and (
        b[end - 1] == 0x20
        or b[end - 1] == 0x09
        or b[end - 1] == 0x0D
        or b[end - 1] == 0x0A
    ):
        end -= 1
    return String(
        unsafe_from_utf8=Span(
            unsafe_ptr=b.unsafe_ptr().unsafe_offset(start),
            length=end - start,
        )
    )


def _split_csv_trimmed(s: String) -> List[String]:
    """Split a comma-separated string, trimming ASCII whitespace per item."""
    var out = List[String]()
    var trimmed = _trim_ascii(s)
    if trimmed.byte_length() == 0:
        return out^
    var b = trimmed.as_bytes()
    var n = len(b)
    var start = 0
    for i in range(n + 1):
        if i == n or b[i] == 0x2C:  # ','
            var part = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=b.unsafe_ptr().unsafe_offset(start),
                    length=i - start,
                )
            )
            out.append(_trim_ascii(part))
            start = i + 1
    return out^


def _parse_bool_str(raw: String) raises -> Bool:
    """Parse a boolean string strictly (`true`/`false`, `1`/`0`, `yes`/`no`, `on`/`off`).
    """
    var s = _trim_ascii(raw).lower()
    if (
        s == "true"
        or s == "1"
        or s == "yes"
        or s == "on"
        or s == "t"
        or s == "y"
    ):
        return True
    if (
        s == "false"
        or s == "0"
        or s == "no"
        or s == "off"
        or s == "f"
        or s == "n"
    ):
        return False
    raise Error("envo: invalid boolean value '" + raw + "'")


def _parse_signed_int[dtype: DType](raw: String) raises -> Scalar[dtype]:
    """Strictly parse a signed integer with range validation for `dtype`."""
    var s = _trim_ascii(raw)
    var b = s.as_bytes()
    var n = len(b)
    if n == 0:
        raise Error("envo: empty integer value")

    var pos = 0
    var neg = False
    if b[0] == 0x2D:  # '-'
        neg = True
        pos = 1
    elif b[0] == 0x2B:  # '+'
        pos = 1

    if pos >= n:
        raise Error("envo: invalid integer value '" + raw + "'")

    var acc: UInt64 = 0
    var digits = 0
    while pos < n:
        var c = b[pos]
        if c == 0x5F:  # allow '_' visual separators like 1_000
            pos += 1
            continue
        if c < 0x30 or c > 0x39:
            raise Error("envo: invalid integer value '" + raw + "'")
        var d = UInt64(c - 0x30)
        if acc > (UInt64.max - d) // 10:
            raise Error("envo: integer overflow for '" + raw + "'")
        acc = acc * 10 + d
        digits += 1
        pos += 1

    if digits == 0:
        raise Error("envo: invalid integer value '" + raw + "'")

    comptime max_pos = UInt64(Int64(Scalar[dtype].max))
    comptime max_neg = max_pos + 1

    if neg:
        if acc > max_neg:
            raise Error(
                "envo: integer '" + raw + "' out of range for " + String(dtype)
            )
        if acc == max_neg:
            return Scalar[dtype].min
        return Scalar[dtype](-Int64(acc))
    else:
        if acc > max_pos:
            raise Error(
                "envo: integer '" + raw + "' out of range for " + String(dtype)
            )
        return Scalar[dtype](Int64(acc))


def _parse_unsigned_int[dtype: DType](raw: String) raises -> Scalar[dtype]:
    """Strictly parse an unsigned integer with range validation for `dtype`."""
    var s = _trim_ascii(raw)
    var b = s.as_bytes()
    var n = len(b)
    if n == 0:
        raise Error("envo: empty unsigned integer value")

    var pos = 0
    if b[0] == 0x2B:  # '+'
        pos = 1
    elif b[0] == 0x2D:  # '-'
        raise Error("envo: negative value '" + raw + "' for unsigned integer")

    if pos >= n:
        raise Error("envo: invalid unsigned integer value '" + raw + "'")

    var acc: UInt64 = 0
    var digits = 0
    while pos < n:
        var c = b[pos]
        if c == 0x5F:  # '_'
            pos += 1
            continue
        if c < 0x30 or c > 0x39:
            raise Error("envo: invalid unsigned integer value '" + raw + "'")
        var d = UInt64(c - 0x30)
        if acc > (UInt64.max - d) // 10:
            raise Error("envo: unsigned integer overflow for '" + raw + "'")
        acc = acc * 10 + d
        digits += 1
        pos += 1

    if digits == 0:
        raise Error("envo: invalid unsigned integer value '" + raw + "'")

    comptime max_u = UInt64(Scalar[dtype].max)
    if acc > max_u:
        raise Error(
            "envo: unsigned integer '"
            + raw
            + "' out of range for "
            + String(dtype)
        )
    return Scalar[dtype](acc)


def _parse_float[dtype: DType](raw: String) raises -> Scalar[dtype]:
    """Strictly parse a floating-point scalar (`Float16`, `Float32`, `Float64`).
    """
    var s = _trim_ascii(raw)
    if s.byte_length() == 0:
        raise Error("envo: empty float value")
    # Strip optional '_' visual separators before validating syntax
    var clean = s.replace("_", "")
    var low = clean.lower()
    if low == "inf" or low == "+inf" or low == "infinity" or low == "+infinity":
        return Scalar[dtype](atof("inf"))
    if low == "-inf" or low == "-infinity":
        return Scalar[dtype](atof("-inf"))
    if low == "nan" or low == "+nan" or low == "-nan":
        return Scalar[dtype](atof("nan"))

    # Validate strict decimal float grammar so trailing garbage raises
    var b = clean.as_bytes()
    var n = len(b)
    var pos = 0
    if pos < n and (b[pos] == 0x2B or b[pos] == 0x2D):
        pos += 1
    var saw_digit = False
    while pos < n and b[pos] >= 0x30 and b[pos] <= 0x39:
        saw_digit = True
        pos += 1
    if pos < n and b[pos] == 0x2E:  # '.'
        pos += 1
        while pos < n and b[pos] >= 0x30 and b[pos] <= 0x39:
            saw_digit = True
            pos += 1
    if not saw_digit:
        raise Error("envo: invalid float value '" + raw + "'")
    if pos < n and (b[pos] == 0x65 or b[pos] == 0x45):  # 'e' or 'E'
        pos += 1
        if pos < n and (b[pos] == 0x2B or b[pos] == 0x2D):
            pos += 1
        var exp_digits = False
        while pos < n and b[pos] >= 0x30 and b[pos] <= 0x39:
            exp_digits = True
            pos += 1
        if not exp_digits:
            raise Error("envo: invalid float exponent in '" + raw + "'")
    if pos != n:
        raise Error("envo: invalid float value '" + raw + "'")

    return Scalar[dtype](atof(clean))


__extension String(EnvValue):
    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        return raw


__extension Bool(EnvValue):
    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        return _parse_bool_str(raw)


__extension SIMD(EnvValue):
    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.bool:
                return rebind[Self](_parse_bool_str(raw))
            elif Self.dtype.is_floating_point():
                return rebind[Self](_parse_float[Self.dtype](raw))
            elif Self.dtype.is_unsigned():
                return rebind[Self](_parse_unsigned_int[Self.dtype](raw))
            elif Self.dtype.is_signed():
                return rebind[Self](_parse_signed_int[Self.dtype](raw))
            else:
                comptime assert False, "envo: unsupported SIMD dtype"
        else:
            var parts = _split_csv_trimmed(raw)
            if len(parts) != Int(Self.length):
                raise Error(
                    "envo: expected "
                    + String(Int(Self.length))
                    + " comma-separated values for SIMD, got "
                    + String(len(parts))
                )
            var vec = Self(0)
            comptime for lane in range(Self.length):
                vec[lane] = Scalar[Self.dtype].from_env_str(parts[lane])
            return vec


__extension Optional(EnvValue):
    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        comptime assert conforms_to(
            Self.T, EnvValue
        ), "envo: Optional element type must conform to EnvValue"
        comptime Inner = downcast[Self.T, EnvValue]
        var low = _trim_ascii(raw).lower()
        if low == "" or low == "none" or low == "null":
            var empty = Optional[Inner](None)
            return rebind_var[Self](empty^)
        var val = Inner.from_env_str(raw)
        var wrapped = Optional[Inner](val^)
        return rebind_var[Self](wrapped^)


__extension List(EnvValue):
    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        comptime assert conforms_to(
            Self.T, EnvValue
        ), "envo: List element type must conform to EnvValue"
        comptime Elem = downcast[Self.T, EnvValue]
        var parts = _split_csv_trimmed(raw)
        var out = List[Elem](capacity=len(parts))
        for i in range(len(parts)):
            out.append(Elem.from_env_str(parts[i]))
        return rebind_var[Self](out^)


# ===========================================================================
# Raw & typed process environment readers and mutators
# ===========================================================================


def getenv_raw(var name: String) -> Optional[String]:
    """Return the exact value of environment variable `name`, or `None` if unset.

    Unlike `getenv`, this distinguishes an explicitly empty variable (`FOO=""`)
    from an unset variable: an empty variable returns `Optional[String]("")`,
    while an unset variable returns `None`.

    Args:
        name: Case-sensitive environment variable name.

    Returns:
        `Some(value)` if the variable exists in the process environment,
        `None` if it is not set.
    """
    if name.byte_length() == 0:
        return None
    var ptr = external_call[
        "getenv", Optional[Pointer[UInt8, ImmUntrackedOrigin]]
    ](name.as_c_string_span())
    if not ptr:
        return None
    return String(unsafe_from_utf8_ptr=ptr.value())


def getenv(name: String) -> Optional[String]:
    """Return the non-empty value of environment variable `name`, or `None`.

    Both unset variables and variables set to the empty string return `None`.
    This is the standard semantic for config-layer overrides so an empty env
    var does not clobber a value from a lower-priority config file.

    Use `getenv_raw` if you need to distinguish unset from empty `""`.

    Args:
        name: Case-sensitive environment variable name.

    Returns:
        `Some(value)` if the variable is set to a non-empty string,
        `None` otherwise.
    """
    var val = getenv_raw(name)
    if not val or val.value().byte_length() == 0:
        return None
    return val^


def getenv_or(name: String, default: String) -> String:
    """Return the value of environment variable `name`, or `default`.

    Args:
        name: Case-sensitive environment variable name.
        default: Fallback string when `name` is unset or empty.

    Returns:
        The variable's value, or `default` if unset/empty.
    """
    var val = getenv(name)
    if val:
        return val.value()
    return default


def require_env(name: String) raises -> String:
    """Return the non-empty value of environment variable `name`, or raise.

    Args:
        name: Case-sensitive environment variable name.

    Returns:
        The non-empty environment variable value.

    Raises:
        Error: If `name` is unset or empty.
    """
    var val = getenv(name)
    if not val:
        raise Error(
            "envo: required environment variable '" + name + "' is not set"
        )
    return val.value()


def has_env(name: String) -> Bool:
    """Return `True` if environment variable `name` is defined (even if empty).

    Args:
        name: Case-sensitive environment variable name.

    Returns:
        `True` when `name` exists in the process environment, `False` otherwise.
    """
    return Bool(getenv_raw(name))


def setenv(var name: String, var value: String, overwrite: Bool = True) -> Bool:
    """Set environment variable `name` to `value` in the current process.

    Args:
        name: Environment variable name (must be non-empty and contain no `=`).
        value: Value to assign.
        overwrite: If `False`, keep any existing value unchanged.

    Returns:
        `True` on success, `False` if `name` is invalid.
    """
    return _os_setenv(name^, value^, overwrite=overwrite)


def unsetenv(var name: String) -> Bool:
    """Remove environment variable `name` from the current process.

    Args:
        name: Environment variable name to remove.

    Returns:
        `True` on success, `False` if `name` is invalid.
    """
    return _os_unsetenv(name^)


def getenv_as[T: Deinitable & Movable](name: String) raises -> Optional[T]:
    """Read environment variable `name` and parse it as `T`.

    Returns `None` when `name` is unset or empty; raises if the variable is set
    to a string that cannot be parsed as `T`.

    Parameters:
        T: Any built-in supported type (`String`, `Bool`, `Int`, `UInt`,
            fixed-width integers/floats, `SIMD`, `Optional[U]`, `List[U]`,
            `Secret`) or user type implementing `EnvValue`.

    Args:
        name: Case-sensitive environment variable name.

    Returns:
        `Some(parsed)` if set and valid, `None` if unset/empty.

    Raises:
        Error: If the variable is present but fails to parse as `T`.
    """
    comptime assert conforms_to(
        T, EnvValue
    ), "envo: type parameter T must conform to EnvValue"
    comptime E = downcast[T, EnvValue]
    var raw = getenv(name)
    if not raw:
        return None
    try:
        var parsed = E.from_env_str(raw.value())
        return Optional[T](rebind_var[T](parsed^))
    except e:
        raise Error(
            "envo: failed to parse env var '" + name + "': " + String(e)
        )


def getenv_as_or[
    T: Deinitable & Movable
](name: String, var default: T) raises -> T:
    """Read environment variable `name` as `T`, returning `default` if absent.

    Parameters:
        T: Any built-in supported type or user type implementing `EnvValue`.

    Args:
        name: Case-sensitive environment variable name.
        default: Fallback value returned when `name` is unset or empty.

    Returns:
        The parsed value or `default`.

    Raises:
        Error: If the variable is set to an invalid value for `T`.
    """
    var val = getenv_as[T](name)
    if val:
        return val.take()
    return default^


def require_env_as[T: Deinitable & Movable](name: String) raises -> T:
    """Read required environment variable `name` and parse it as `T`.

    Parameters:
        T: Any built-in supported type or user type implementing `EnvValue`.

    Args:
        name: Case-sensitive environment variable name.

    Returns:
        The parsed value of type `T`.

    Raises:
        Error: If `name` is unset/empty or cannot be parsed as `T`.
    """
    comptime assert conforms_to(
        T, EnvValue
    ), "envo: type parameter T must conform to EnvValue"
    comptime E = downcast[T, EnvValue]
    var raw = require_env(name)
    try:
        var parsed = E.from_env_str(raw)
        return rebind_var[T](parsed^)
    except e:
        raise Error(
            "envo: failed to parse env var '" + name + "': " + String(e)
        )


def environ(prefix: String = "") -> Dict[String, String]:
    """Snapshot the current process environment into a `Dict[String, String]`.

    Uses POSIX `environ` on Linux and `_NSGetEnviron()` on macOS.

    Args:
        prefix: Optional key prefix filter. When non-empty, only variables
            whose names start with `prefix` are included.

    Returns:
        A dictionary mapping environment variable names to their values.
    """
    var out = Dict[String, String]()
    comptime CharPtr = Optional[Pointer[UInt8, ImmUntrackedOrigin]]
    comptime EnvTablePtr = Optional[Pointer[CharPtr, ImmUntrackedOrigin]]

    var table: EnvTablePtr = None
    comptime if CompilationTarget.is_macos():
        var table_ptr = external_call[
            "_NSGetEnviron", Optional[Pointer[EnvTablePtr, ImmUntrackedOrigin]]
        ]()
        if table_ptr:
            table = table_ptr.value()[]
    else:
        try:
            var handle = OwnedDLHandle()
            var sym = handle.get_symbol[EnvTablePtr]("environ")
            if sym:
                table = sym.value()[]
        except:
            return out^

    if not table:
        return out^

    var base = table.value()
    var idx = 0
    while True:
        var entry = base.unsafe_offset(idx)[]
        if not entry:
            break
        var line = String(unsafe_from_utf8_ptr=entry.value())
        var bytes = line.as_bytes()
        var eq = -1
        for j in range(len(bytes)):
            if bytes[j] == 0x3D:  # '='
                eq = j
                break
        if eq > 0:
            var key = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=bytes.unsafe_ptr(),
                    length=eq,
                )
            )
            if prefix.byte_length() == 0 or key.startswith(prefix):
                var val = String(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=bytes.unsafe_ptr().unsafe_offset(eq + 1),
                        length=len(bytes) - eq - 1,
                    )
                )
                out[key^] = val^
        idx += 1

    return out^


# ===========================================================================
# ScopedEnv — RAII / Context Manager for deterministic env isolation
# ===========================================================================


struct ScopedEnv(Movable):
    """Context manager that temporarily modifies process environment variables.

    On `__enter__`, applies the configured set/unset overrides while recording
    the exact prior state (`unset` vs previous string value) of every touched
    key. On `__exit__` — including when an exception is raised inside the
    `with` block — restores every key to its exact prior state.

    Example:

    ```mojo
    from envo import ScopedEnv, getenv

    with ScopedEnv("PORT", "9090"):
        assert getenv("PORT").value() == "9090"
    # PORT is restored to its previous value (or unset) here.
    ```
    """

    var _keys: List[String]
    var _new_values: List[Optional[String]]
    var _prev_values: List[Optional[String]]
    var _active: Bool

    def __init__(out self):
        """Create an empty `ScopedEnv` (add overrides with `.set()` / `.remove()`).
        """
        self._keys = List[String]()
        self._new_values = List[Optional[String]]()
        self._prev_values = List[Optional[String]]()
        self._active = False

    def __init__(out self, key: String, value: String):
        """Create a `ScopedEnv` that sets a single variable `key=value`."""
        self._keys = List[String]()
        self._new_values = List[Optional[String]]()
        self._prev_values = List[Optional[String]]()
        self._active = False
        self._keys.append(key)
        self._new_values.append(Optional[String](value))

    def __init__(out self, overrides: Dict[String, String]):
        """Create a `ScopedEnv` from a dictionary of `key -> value` overrides.
        """
        self._keys = List[String]()
        self._new_values = List[Optional[String]]()
        self._prev_values = List[Optional[String]]()
        self._active = False
        for entry in overrides.items():
            self._keys.append(entry.key)
            self._new_values.append(Optional[String](entry.value))

    @staticmethod
    def unset(key: String) -> Self:
        """Create a `ScopedEnv` that temporarily unsets `key`."""
        var s = Self()
        s._keys.append(key)
        s._new_values.append(None)
        return s^

    def set(mut self, key: String, value: String):
        """Register an additional `key=value` override before entering the `with` block.
        """
        self._keys.append(key)
        self._new_values.append(Optional[String](value))

    def remove(mut self, key: String):
        """Register an additional key to unset before entering the `with` block.
        """
        self._keys.append(key)
        self._new_values.append(None)

    def _restore(mut self):
        if not self._active:
            return
        # Restore in reverse order so duplicate keys unwind cleanly
        var i = len(self._keys) - 1
        while i >= 0:
            ref k = self._keys[i]
            ref prev = self._prev_values[i]
            if prev:
                _ = setenv(k, prev.value(), overwrite=True)
            else:
                _ = unsetenv(k)
            i -= 1
        self._prev_values.clear()
        self._active = False

    def __enter__(mut self):
        """Apply all configured overrides and snapshot prior values."""
        self._prev_values.clear()
        for i in range(len(self._keys)):
            ref k = self._keys[i]
            self._prev_values.append(getenv_raw(k))
            ref nv = self._new_values[i]
            if nv:
                _ = setenv(k, nv.value(), overwrite=True)
            else:
                _ = unsetenv(k)
        self._active = True

    def __exit__(mut self):
        """Restore all touched environment variables to their prior state."""
        self._restore()

    def __exit__(mut self, err: Error) -> Bool:
        """Restore environment variables when an exception exits the block."""
        self._restore()
        return False
