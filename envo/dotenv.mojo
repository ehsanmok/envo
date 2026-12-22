"""Pure-Mojo `.env` parser, variable interpolator, process loader, and emitter.

Supports full 12-factor `.env` syntax:

- UTF-8 BOM, blank lines, and `#` comment lines
- Optional `export ` prefix (`export PORT=8080`)
- Unquoted values with trailing whitespace and inline ` # comment` stripping
- Single-quoted literal strings (`'...'`, multiline, no escape or `$VAR` expansion)
- Double-quoted strings (`"..."`, multiline, escapes `\\n`, `\\r`, `\\t`, `\\"`,
  `\\\\`, `\\$`)
- Shell-style variable interpolation (when `expand=True`, the default):
  - `$VAR` and `${VAR}` (resolves against prior keys in the file, `base_env`,
    then the process environment)
  - `${VAR:-default}` (fallback when `VAR` is unset or empty)
  - `${VAR-default}` (fallback only when `VAR` is unset)
  - `${VAR:?message}` (raises an `Error` when `VAR` is unset or empty)

Example:

```mojo
from envo.dotenv import parse_dotenv, load_dotenv

var vars = parse_dotenv('''
HOST=localhost
PORT=8080
BASE_URL="http://${HOST}:${PORT}/${API_VER:-v1}"
''')
```
"""

from std.builtin.rebind import downcast, rebind
from std.collections import Dict, List, Optional
from std.format import Writable

from morph.format import read_file_text, write_file_text
from morph.reflect import (
    MorphBase,
    is_optional_type,
    is_private_name,
    is_struct_type,
)
from morph.rename import comptime_rename

from envo.env import EnvValue, getenv_raw, setenv
from envo.secret import Secret


# ===========================================================================
# Internal character & expansion helpers
# ===========================================================================


@always_inline
def _is_ws(b: UInt8) -> Bool:
    return b == 0x20 or b == 0x09


@always_inline
def _is_ident_start(b: UInt8) -> Bool:
    return (
        (b >= 0x41 and b <= 0x5A)  # A-Z
        or (b >= 0x61 and b <= 0x7A)  # a-z
        or b == 0x5F  # _
    )


@always_inline
def _is_ident_char(b: UInt8) -> Bool:
    return _is_ident_start(b) or (b >= 0x30 and b <= 0x39)  # 0-9


def _lookup_var(
    name: String,
    parsed: Dict[String, String],
    base_env: Optional[Dict[String, String]],
    use_process_env: Bool,
) -> Optional[String]:
    """Resolve a variable name across parsed `.env` keys -> `base_env` -> OS env.
    """
    if name in parsed:
        try:
            return parsed[name]
        except:
            pass
    if base_env:
        ref bm = base_env.value()
        if name in bm:
            try:
                return bm[name]
            except:
                pass
    if use_process_env:
        return getenv_raw(name)
    return None


def _expand_vars(
    raw: String,
    parsed: Dict[String, String],
    base_env: Optional[Dict[String, String]],
    use_process_env: Bool,
) raises -> String:
    """Expand `$VAR`, `${VAR}`, `${VAR:-default}`, `${VAR-default}`, `${VAR:?err}`.
    """
    var data = raw.as_bytes()
    var n = len(data)
    var out = List[UInt8](capacity=n)
    var pos = 0

    while pos < n:
        var ch = data[pos]
        if ch == 0x5C and pos + 1 < n and data[pos + 1] == 0x24:  # \$
            out.append(0x24)
            pos += 2
            continue
        if ch != 0x24:  # '$'
            out.append(ch)
            pos += 1
            continue

        # Saw '$'
        if pos + 1 >= n:
            out.append(0x24)
            pos += 1
            continue

        var nxt = data[pos + 1]
        if nxt == 0x7B:  # '${...}'
            var start = pos + 2
            var end = start
            var depth = 1
            while end < n and depth > 0:
                if data[end] == 0x5C and end + 1 < n:
                    end += 2
                    continue
                if data[end] == 0x7B:
                    depth += 1
                elif data[end] == 0x7D:
                    depth -= 1
                    if depth == 0:
                        break
                end += 1
            if depth != 0:
                raise Error(
                    "envo.dotenv: unterminated variable expansion '${...}'"
                )

            var expr = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=data.unsafe_ptr().unsafe_offset(start),
                    length=end - start,
                )
            )
            var resolved = _eval_brace_expr(
                expr, parsed, base_env, use_process_env
            )
            var rb = resolved.as_bytes()
            for j in range(len(rb)):
                out.append(rb[j])
            pos = end + 1
        elif _is_ident_start(nxt):  # '$VAR'
            var vstart = pos + 1
            var vend = vstart + 1
            while vend < n and _is_ident_char(data[vend]):
                vend += 1
            var var_name = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=data.unsafe_ptr().unsafe_offset(vstart),
                    length=vend - vstart,
                )
            )
            var val = _lookup_var(var_name, parsed, base_env, use_process_env)
            if val:
                var vb = val.value().as_bytes()
                for j in range(len(vb)):
                    out.append(vb[j])
            pos = vend
        else:
            out.append(0x24)
            pos += 1

    return String(unsafe_from_utf8=out)


def _eval_brace_expr(
    expr: String,
    parsed: Dict[String, String],
    base_env: Optional[Dict[String, String]],
    use_process_env: Bool,
) raises -> String:
    """Evaluate the interior of `${...}` supporting `:-`, `-`, `:?`, `?`."""
    var b = expr.as_bytes()
    var n = len(b)
    var k = 0
    while k < n and _is_ident_char(b[k]):
        k += 1
    if k == 0:
        raise Error("envo.dotenv: empty variable name in '${" + expr + "}'")

    var name = String(
        unsafe_from_utf8=Span(unsafe_ptr=b.unsafe_ptr(), length=k)
    )
    var found = _lookup_var(name, parsed, base_env, use_process_env)

    if k == n:
        if found:
            return found.value()
        return String("")

    var op_pos = k
    var check_empty = False
    if b[op_pos] == 0x3A:  # ':'
        check_empty = True
        op_pos += 1

    if op_pos >= n:
        raise Error("envo.dotenv: invalid expansion syntax '${" + expr + "}'")

    var op = b[op_pos]
    var arg = String(
        unsafe_from_utf8=Span(
            unsafe_ptr=b.unsafe_ptr().unsafe_offset(op_pos + 1),
            length=n - op_pos - 1,
        )
    )

    var is_missing = (not found) or (
        check_empty and found.value().byte_length() == 0
    )

    if op == 0x2D:  # '-' default fallback
        if is_missing:
            return _expand_vars(arg, parsed, base_env, use_process_env)
        return found.value()
    elif op == 0x3F:  # '?' required error
        if is_missing:
            var msg = (
                arg if arg.byte_length() > 0 else "required variable is not set"
            )
            raise Error("envo.dotenv: " + name + ": " + msg)
        return found.value()
    else:
        raise Error(
            "envo.dotenv: unsupported expansion operator in '${" + expr + "}'"
        )


# ===========================================================================
# Public .env Parser & Process Loader
# ===========================================================================


def parse_dotenv(
    content: String,
    base_env: Optional[Dict[String, String]] = None,
    expand: Bool = True,
    use_process_env: Bool = True,
) raises -> Dict[String, String]:
    """Parse `.env` file text into a `Dict[String, String]`.

    Args:
        content: UTF-8 `.env` content string.
        base_env: Optional base dictionary checked during `${VAR}` expansion
            after earlier keys in `content` and before the process environment.
        expand: When `True` (default), expand `$VAR`, `${VAR}`, `${VAR:-def}`,
            `${VAR-def}`, and `${VAR:?err}` in unquoted and double-quoted
            values. Single-quoted values are always literal.
        use_process_env: When `True` (default), fall back to the process
            environment during variable expansion.

    Returns:
        Dictionary of parsed `KEY -> VALUE` pairs.

    Raises:
        Error: On unterminated quotes or failed `${VAR:?...}` assertions.
    """
    var out = Dict[String, String]()
    var data = content.as_bytes()
    var n = len(data)
    var pos = 0

    # Skip optional UTF-8 BOM
    if n >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF:
        pos = 3

    while pos < n:
        # Skip blank lines and leading whitespace
        while pos < n and (
            _is_ws(data[pos]) or data[pos] == 0x0A or data[pos] == 0x0D
        ):
            pos += 1
        if pos >= n:
            break

        # Comment line
        if data[pos] == 0x23:  # '#'
            while pos < n and data[pos] != 0x0A:
                pos += 1
            continue

        # Optional leading `export `
        if (
            pos + 7 <= n
            and data[pos] == 0x65
            and data[pos + 1] == 0x78
            and data[pos + 2] == 0x70
            and data[pos + 3] == 0x6F
            and data[pos + 4] == 0x72
            and data[pos + 5] == 0x74
            and _is_ws(data[pos + 6])
        ):
            pos += 7
            while pos < n and _is_ws(data[pos]):
                pos += 1

        # Read key up to '=' or newline
        var kstart = pos
        while (
            pos < n
            and data[pos] != 0x3D
            and data[pos] != 0x0A
            and data[pos] != 0x0D
        ):
            pos += 1
        if pos >= n or data[pos] != 0x3D:
            while pos < n and data[pos] != 0x0A:
                pos += 1
            continue

        var kend = pos
        while kend > kstart and _is_ws(data[kend - 1]):
            kend -= 1
        var key = String(
            unsafe_from_utf8=Span(
                unsafe_ptr=data.unsafe_ptr().unsafe_offset(kstart),
                length=kend - kstart,
            )
        )

        # Skip '=' and horizontal whitespace
        pos += 1
        while pos < n and _is_ws(data[pos]):
            pos += 1

        var val: String
        if pos < n and data[pos] == 0x22:  # '"' double-quoted (multiline ok)
            pos += 1
            var buf = List[UInt8](capacity=64)
            var closed = False
            while pos < n:
                var ch = data[pos]
                if ch == 0x5C and pos + 1 < n:  # '\\'
                    var nxt = data[pos + 1]
                    if nxt == 0x6E:  # \n
                        buf.append(0x0A)
                    elif nxt == 0x72:  # \r
                        buf.append(0x0D)
                    elif nxt == 0x74:  # \t
                        buf.append(0x09)
                    elif nxt == 0x22:  # \"
                        buf.append(0x22)
                    elif nxt == 0x5C:  # \\
                        buf.append(0x5C)
                    elif nxt == 0x24:  # \$ -> preserve for _expand_vars
                        if expand:
                            buf.append(0x5C)
                        buf.append(0x24)
                    else:
                        buf.append(0x5C)
                        buf.append(nxt)
                    pos += 2
                elif ch == 0x22:
                    pos += 1
                    closed = True
                    break
                else:
                    buf.append(ch)
                    pos += 1
            if not closed:
                raise Error(
                    "envo.dotenv: unterminated double-quoted value for '"
                    + key
                    + "'"
                )
            var raw_dq = String(unsafe_from_utf8=buf)
            if expand:
                val = _expand_vars(raw_dq, out, base_env, use_process_env)
            else:
                val = raw_dq^
            while pos < n and data[pos] != 0x0A:
                pos += 1
        elif pos < n and data[pos] == 0x27:  # "'" single-quoted literal
            pos += 1
            var vstart = pos
            while pos < n and data[pos] != 0x27:
                pos += 1
            if pos >= n:
                raise Error(
                    "envo.dotenv: unterminated single-quoted value for '"
                    + key
                    + "'"
                )
            val = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=data.unsafe_ptr().unsafe_offset(vstart),
                    length=pos - vstart,
                )
            )
            pos += 1
            while pos < n and data[pos] != 0x0A:
                pos += 1
        else:
            # Unquoted value: ends at newline or whitespace-preceded '#'
            var vstart = pos
            while pos < n and data[pos] != 0x0A and data[pos] != 0x0D:
                if data[pos] == 0x23 and pos > vstart and _is_ws(data[pos - 1]):
                    break
                pos += 1
            var vend = pos
            while vend > vstart and _is_ws(data[vend - 1]):
                vend -= 1
            var raw_uq = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=data.unsafe_ptr().unsafe_offset(vstart),
                    length=vend - vstart,
                )
            )
            if expand:
                val = _expand_vars(raw_uq, out, base_env, use_process_env)
            else:
                val = raw_uq^
            while pos < n and data[pos] != 0x0A:
                pos += 1

        if key.byte_length() > 0:
            out[key^] = val^

    return out^


def parse_dotenv_file(
    path: String,
    base_env: Optional[Dict[String, String]] = None,
    expand: Bool = True,
    use_process_env: Bool = True,
) raises -> Dict[String, String]:
    """Read and parse a `.env` file from disk.

    Args:
        path: Path to the `.env` file.
        base_env: Optional base environment map for interpolation.
        expand: Enable `$VAR` / `${VAR}` expansion (default `True`).
        use_process_env: Fall back to process env during expansion (default `True`).

    Returns:
        Dictionary of parsed key/value pairs.

    Raises:
        Error: If the file cannot be read or contains invalid syntax.
    """
    return parse_dotenv(
        read_file_text(path),
        base_env=base_env,
        expand=expand,
        use_process_env=use_process_env,
    )


def load_dotenv(
    path: String = ".env",
    override: Bool = False,
    required: Bool = False,
    expand: Bool = True,
) raises -> Dict[String, String]:
    """Load variables from a `.env` file into the current process environment.

    By default (`override=False`), existing process environment variables take
    precedence and are not overwritten.

    Args:
        path: Path to the `.env` file (default `".env"`).
        override: When `True`, overwrite existing process environment variables.
        required: When `True`, raise if `path` does not exist. When `False`
            (default), a missing file is silently ignored and an empty `Dict`
            is returned.
        expand: Enable variable interpolation (default `True`).

    Returns:
        Dictionary of parsed key/value pairs from the file.

    Raises:
        Error: If `required=True` and the file cannot be read, or on syntax
            errors.
    """
    var text: String
    try:
        text = read_file_text(path)
    except e:
        if required:
            raise e^
        return Dict[String, String]()

    var vars = parse_dotenv(text, expand=expand)
    for entry in vars.items():
        _ = setenv(entry.key, entry.value, overwrite=override)
    return vars^


def load_dotenv_chain(
    paths: List[String],
    override: Bool = False,
    expand: Bool = True,
) raises -> Dict[String, String]:
    """Load multiple `.env` files in order (e.g., `[".env", ".env.local"]`).

    Later files override keys parsed by earlier files in the returned map.
    Missing files in the chain are skipped.

    Args:
        paths: Ordered list of `.env` file paths (lowest to highest priority).
        override: When `True`, overwrite pre-existing process environment
            variables. When `False`, pre-existing process env vars are
            preserved while later files in `paths` still override earlier files.
        expand: Enable variable interpolation (default `True`).

    Returns:
        Merged dictionary of all parsed entries across existing files.

    Raises:
        Error: If any existing `.env` file has invalid syntax.
    """
    var merged = Dict[String, String]()
    for i in range(len(paths)):
        var text: String
        try:
            text = read_file_text(paths[i])
        except:
            continue
        var vars = parse_dotenv(text, base_env=merged.copy(), expand=expand)
        for entry in vars.items():
            merged[entry.key] = entry.value

    for entry in merged.items():
        _ = setenv(entry.key, entry.value, overwrite=override)
    return merged^


# ===========================================================================
# .env Emitter (to_dotenv / to_dotenv_file)
# ===========================================================================


def _quote_dotenv_value(val: String) -> String:
    var b = val.as_bytes()
    var needs_quote = False
    for i in range(len(b)):
        var c = b[i]
        if (
            c == 0x20
            or c == 0x09
            or c == 0x0A
            or c == 0x0D
            or c == 0x23
            or c == 0x22
            or c == 0x27
            or c == 0x5C
            or c == 0x24
        ):
            needs_quote = True
            break
    if not needs_quote:
        return val
    var out = String('"')
    for i in range(len(b)):
        var c = b[i]
        if c == 0x0A:
            out += "\\n"
        elif c == 0x0D:
            out += "\\r"
        elif c == 0x09:
            out += "\\t"
        elif c == 0x22:
            out += '\\"'
        elif c == 0x5C:
            out += "\\\\"
        elif c == 0x24:
            out += "\\$"
        else:
            out += chr(Int(c))
    out += '"'
    return out^


trait _DotenvEmit:
    def _dotenv_format(self, expose_secrets: Bool) -> Optional[String]:
        ...


__extension String(_DotenvEmit):
    def _dotenv_format(self, expose_secrets: Bool) -> Optional[String]:
        return self


__extension Bool(_DotenvEmit):
    def _dotenv_format(self, expose_secrets: Bool) -> Optional[String]:
        return String("true") if self else String("false")


__extension Secret(_DotenvEmit):
    def _dotenv_format(self, expose_secrets: Bool) -> Optional[String]:
        if expose_secrets:
            return self.expose()
        return String("[REDACTED]")


__extension SIMD(_DotenvEmit):
    def _dotenv_format(self, expose_secrets: Bool) -> Optional[String]:
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.bool:
                return String("true") if self[0] else String("false")
            else:
                return String(self[0])
        else:
            var out = String("")
            comptime for lane in range(Self.length):
                if lane > 0:
                    out += ","
                out += String(self[lane])
            return out^


__extension Optional(_DotenvEmit):
    def _dotenv_format(self, expose_secrets: Bool) -> Optional[String]:
        if not self:
            return None
        comptime if conforms_to(Self.T, _DotenvEmit):
            return rebind[downcast[Self.T, _DotenvEmit]](
                self.value()
            )._dotenv_format(expose_secrets)
        elif conforms_to(Self.T, Writable):
            return String(rebind[downcast[Self.T, Writable]](self.value()))
        else:
            return None


__extension List(_DotenvEmit):
    def _dotenv_format(self, expose_secrets: Bool) -> Optional[String]:
        var out = String("")
        for i in range(len(self)):
            if i > 0:
                out += ","
            comptime if conforms_to(Self.T, _DotenvEmit):
                var part = rebind[downcast[Self.T, _DotenvEmit]](
                    self[i]
                )._dotenv_format(expose_secrets)
                if part:
                    out += part.value()
            elif conforms_to(Self.T, Writable):
                out += String(rebind[downcast[Self.T, Writable]](self[i]))
        return out^


def _is_nested_env_struct[T: AnyType]() -> Bool:
    return (
        is_struct_type[T]()
        and not conforms_to(T, EnvValue)
        and T != Secret
        and reflect[T].field_count() > 0
    )


def _emit_dotenv_struct[
    T: AnyType,
    separator: StaticString,
](value: T, mut lines: List[String], cur_prefix: String, expose_secrets: Bool,):
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime env_seg = comptime_rename[fname, "SCREAMING_SNAKE_CASE"]
            comptime ft = types[i]
            var full_key = cur_prefix + String(env_seg)
            ref field = reflect[T].field_ref[i](value)

            comptime if _is_nested_env_struct[ft]():
                _emit_dotenv_struct[ft, separator](
                    rebind[ft](field),
                    lines,
                    full_key + String(separator),
                    expose_secrets,
                )
            elif conforms_to(ft, _DotenvEmit):
                var rendered = rebind[downcast[ft, _DotenvEmit]](
                    field
                )._dotenv_format(expose_secrets)
                if rendered:
                    lines.append(
                        full_key + "=" + _quote_dotenv_value(rendered.value())
                    )
            elif conforms_to(ft, Writable):
                var rendered = String(rebind[downcast[ft, Writable]](field))
                lines.append(full_key + "=" + _quote_dotenv_value(rendered))


def to_dotenv[
    T: AnyType,
    prefix: StaticString = "",
    separator: StaticString = "__",
](value: T, expose_secrets: Bool = False) -> String:
    """Serialize a Mojo struct to `.env` `KEY=VALUE` lines.

    `Secret` fields are emitted as `[REDACTED]` unless `expose_secrets=True`.

    Parameters:
        T: Any reflected struct type.
        prefix: Optional environment variable prefix (e.g., `"APP_"`).
        separator: Nested struct key separator (default `"__"`).

    Args:
        value: Struct instance to serialize.
        expose_secrets: When `True`, emit raw `Secret` values instead of
            `[REDACTED]` (default `False`).

    Returns:
        Formatted `.env` text ending with a newline.
    """
    var lines = List[String]()
    _emit_dotenv_struct[T, separator](
        value, lines, String(prefix), expose_secrets
    )
    var out = String("")
    for i in range(len(lines)):
        out += lines[i]
        out += "\n"
    return out^


def to_dotenv_file[
    T: AnyType,
    prefix: StaticString = "",
    separator: StaticString = "__",
](value: T, path: String, expose_secrets: Bool = False) raises:
    """Serialize a Mojo struct to a `.env` file on disk.

    Parameters:
        T: Any reflected struct type.
        prefix: Optional environment variable prefix.
        separator: Nested struct key separator (default `"__"`).

    Args:
        value: Struct instance to write.
        path: Output file path.
        expose_secrets: When `True`, emit raw `Secret` values (default `False`).

    Raises:
        Error: If the file cannot be written.
    """
    write_file_text(
        path, to_dotenv[T, prefix, separator](value, expose_secrets)
    )
