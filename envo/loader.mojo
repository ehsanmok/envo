"""Layered configuration loading from files, profiles, `.env`, env vars, and CLI.

Built on `morph v1.0`'s compile-time reflection, file parsers (TOML 1.0,
YAML 1.2, JSON), deep partial overlay engine, and recursive `Validatable`
validator, enriched with Mojo 1.3 `EnvValue` reflection, `.env` variable
interpolation, `Secret` + `*_FILE` Docker/Kubernetes secret resolution, and
environment profiles.

## Precedence (lowest to highest)

1. Struct defaults (`T()`)
2. Base config file (`.toml`, `.yaml`/`.yml`, `.json`, or `.env`)
3. Profile override file (e.g., `config.prod.toml` via `APP_ENV=prod`)
4. `.env` files (`.env`, `.env.{profile}`, `.env.local`) with `${VAR}` expansion
5. Process environment variables (`APP_DB__PORT=5432`, `APP_DB__PASSWORD_FILE=...`)
6. CLI arguments (`--db.port=5432`, `--no-debug`, `-vf`)
7. Optional recursive validation (`build_validated()`)

Example:

```mojo
from envo import Envo, load_config

# One-liner (TOML/YAML/JSON file -> OS env -> optional CLI args)
var cfg = load_config[ServerConfig]("config.toml", args=args)

# Fluent layered builder with profiles, .env, prefix, and validation
var loader = Envo[AppConfig]()
loader.with_profile("config.toml", profile_env="APP_ENV")
loader.with_dotenv_file(".env", required=False)
loader.with_env[prefix="APP_"]()
loader.with_cli(args)
var app = loader^.build_validated()
```
"""

from std.builtin.rebind import downcast, rebind
from std.collections import Dict, List, Optional

from morph.config import ConfigLoader
from morph.format import read_file_text
from morph.reflect import (
    MorphBase,
    Morphable,
    is_bool_type,
    is_list_type,
    is_private_name,
    is_struct_type,
)
from morph.rename import comptime_rename
from morph.validate import validate_or_raise

from envo.dotenv import parse_dotenv, parse_dotenv_file
from envo.env import (
    EnvValue,
    _parse_bool_str,
    _split_csv_trimmed,
    getenv,
)
from envo.secret import Secret


# ===========================================================================
# Compile-time field classification & EnvValue assignment
# ===========================================================================


@always_inline
def _is_nested_config_struct[T: AnyType]() -> Bool:
    return (
        is_struct_type[T]()
        and not conforms_to(T, EnvValue)
        and T != Secret
        and reflect[T].field_count() > 0
    )


def _read_secret_file_raw(path: String) raises -> String:
    """Read a `*_FILE` secret file and trim a single trailing newline."""
    var content = read_file_text(path)
    var b = content.as_bytes()
    var n = len(b)
    if n > 0 and b[n - 1] == 0x0A:
        n -= 1
        if n > 0 and b[n - 1] == 0x0D:
            n -= 1
    return String(unsafe_from_utf8=Span(unsafe_ptr=b.unsafe_ptr(), length=n))


def _assign_env_field[
    FT: AnyType
](mut field: FT, full_key: String, raw: String) raises:
    comptime if conforms_to(FT, EnvValue):
        comptime E = downcast[FT, EnvValue]
        try:
            var parsed = E.from_env_str(raw)
            rebind[E](field) = parsed^
        except e:
            raise Error(
                "envo: failed to parse '" + full_key + "': " + String(e)
            )
    else:
        raise Error(
            "envo: field type for '"
            + full_key
            + "' does not conform to EnvValue"
        )


def _apply_env_dict_impl[
    T: AnyType,
    separator: StaticString,
](
    mut target: T,
    vars: Dict[String, String],
    cur_prefix: String,
    allow_file_suffix: Bool,
) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime env_seg = comptime_rename[fname, "SCREAMING_SNAKE_CASE"]
            comptime ft = types[i]
            var full_key = cur_prefix + String(env_seg)
            ref field = reflect[T].field_ref[i](target)

            comptime if _is_nested_config_struct[ft]():
                _apply_env_dict_impl[ft, separator](
                    rebind[ft](field),
                    vars,
                    full_key + String(separator),
                    allow_file_suffix,
                )
            else:
                if full_key in vars:
                    var raw = vars[full_key]
                    if raw.byte_length() > 0:
                        _assign_env_field[ft](rebind[ft](field), full_key, raw)
                elif allow_file_suffix:
                    var file_key = full_key + "_FILE"
                    if file_key in vars:
                        var fpath = vars[file_key]
                        if fpath.byte_length() > 0:
                            var content = _read_secret_file_raw(fpath)
                            _assign_env_field[ft](
                                rebind[ft](field), file_key, content
                            )


def _apply_os_env_impl[
    T: AnyType,
    separator: StaticString,
](mut target: T, cur_prefix: String, allow_file_suffix: Bool) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime env_seg = comptime_rename[fname, "SCREAMING_SNAKE_CASE"]
            comptime ft = types[i]
            var full_key = cur_prefix + String(env_seg)
            ref field = reflect[T].field_ref[i](target)

            comptime if _is_nested_config_struct[ft]():
                _apply_os_env_impl[ft, separator](
                    rebind[ft](field),
                    full_key + String(separator),
                    allow_file_suffix,
                )
            else:
                var val = getenv(full_key)
                if val:
                    _assign_env_field[ft](
                        rebind[ft](field), full_key, val.value()
                    )
                elif allow_file_suffix:
                    var file_key = full_key + "_FILE"
                    var fpath = getenv(file_key)
                    if fpath:
                        var content = _read_secret_file_raw(fpath.value())
                        _assign_env_field[ft](
                            rebind[ft](field), file_key, content
                        )


# ===========================================================================
# Direct Reflection CLI Flag Application (with EnvValue + Secret support)
# ===========================================================================


def _split_first_dot(s: String) -> Tuple[String, String, Bool]:
    var b = s.as_bytes()
    for i in range(len(b)):
        if b[i] == 0x2E:  # '.'
            var head = String(
                unsafe_from_utf8=Span(unsafe_ptr=b.unsafe_ptr(), length=i)
            )
            var tail = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=b.unsafe_ptr().unsafe_offset(i + 1),
                    length=len(b) - i - 1,
                )
            )
            return (head^, tail^, True)
    return (s, String(""), False)


def _split_equals(s: String) -> Tuple[String, String, Bool]:
    var b = s.as_bytes()
    for i in range(len(b)):
        if b[i] == 0x3D:  # '='
            var k = String(
                unsafe_from_utf8=Span(unsafe_ptr=b.unsafe_ptr(), length=i)
            )
            var v = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=b.unsafe_ptr().unsafe_offset(i + 1),
                    length=len(b) - i - 1,
                )
            )
            return (k^, v^, True)
    return (s, String(""), False)


@always_inline
def _is_bool_flag_type[FT: AnyType]() -> Bool:
    return is_bool_type[FT]() or FT == Optional[Bool]


def _set_bool_field[FT: AnyType](mut field: FT, bval: Bool):
    comptime if FT == Bool:
        rebind[Bool](field) = bval
    elif FT == Optional[Bool]:
        rebind[Optional[Bool]](field) = Optional[Bool](bval)


def _append_list_field[
    FT: AnyType
](mut field: FT, raw: String, append_mode: Bool, flag_label: String) raises:
    """Assign or append comma-separated values to `List[T]` CLI fields."""
    comptime if FT == List[String]:
        ref lst = rebind[List[String]](field)
        if not append_mode:
            lst.clear()
        var parts = _split_csv_trimmed(raw)
        for j in range(len(parts)):
            lst.append(parts[j])
    elif FT == List[Int]:
        ref lst = rebind[List[Int]](field)
        if not append_mode:
            lst.clear()
        var parts = _split_csv_trimmed(raw)
        for j in range(len(parts)):
            lst.append(Int.from_env_str(parts[j]))
    elif FT == List[Int64]:
        ref lst = rebind[List[Int64]](field)
        if not append_mode:
            lst.clear()
        var parts = _split_csv_trimmed(raw)
        for j in range(len(parts)):
            lst.append(Int64.from_env_str(parts[j]))
    elif FT == List[Float64]:
        ref lst = rebind[List[Float64]](field)
        if not append_mode:
            lst.clear()
        var parts = _split_csv_trimmed(raw)
        for j in range(len(parts)):
            lst.append(Float64.from_env_str(parts[j]))
    elif FT == List[Bool]:
        ref lst = rebind[List[Bool]](field)
        if not append_mode:
            lst.clear()
        var parts = _split_csv_trimmed(raw)
        for j in range(len(parts)):
            lst.append(Bool.from_env_str(parts[j]))
    else:
        _assign_env_field[FT](field, flag_label, raw)


def _apply_long_flag[
    T: AnyType
](
    mut target: T,
    flag_path: String,
    has_inline: Bool,
    inline_val: String,
    args: List[String],
    mut arg_idx: Int,
    mut seen_lists: List[String],
    negated: Bool,
) raises -> Bool:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    var parts = _split_first_dot(flag_path)
    ref seg = parts[0]
    ref rest = parts[1]
    var has_dot = parts[2]

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime kebab = comptime_rename[fname, "kebab-case"]
            comptime ft = types[i]

            if seg == String(kebab) or seg == String(fname):
                ref field = reflect[T].field_ref[i](target)
                comptime if _is_nested_config_struct[ft]():
                    if not has_dot:
                        raise Error(
                            "envo: '"
                            + seg
                            + "' is a nested struct; use --"
                            + seg
                            + ".<field>"
                        )
                    return _apply_long_flag[ft](
                        rebind[ft](field),
                        rest,
                        has_inline,
                        inline_val,
                        args,
                        arg_idx,
                        seen_lists,
                        negated,
                    )
                else:
                    if has_dot:
                        raise Error(
                            "envo: field '" + seg + "' is not a nested struct"
                        )
                    comptime if _is_bool_flag_type[ft]():
                        if has_inline:
                            var bv = _parse_bool_str(inline_val)
                            _set_bool_field[ft](
                                rebind[ft](field), not bv if negated else bv
                            )
                        else:
                            _set_bool_field[ft](rebind[ft](field), not negated)
                        return True
                    else:
                        if negated:
                            raise Error(
                                "envo: --no-"
                                + flag_path
                                + " is only valid for boolean flags"
                            )
                        var raw_val: String
                        if has_inline:
                            raw_val = inline_val
                        else:
                            arg_idx += 1
                            if arg_idx >= len(args):
                                raise Error("Missing value for --" + flag_path)
                            raw_val = args[arg_idx]

                        comptime if is_list_type[ft]():
                            var already_seen = False
                            for si in range(len(seen_lists)):
                                if seen_lists[si] == flag_path:
                                    already_seen = True
                                    break
                            if not already_seen:
                                seen_lists.append(flag_path)
                            _append_list_field[ft](
                                rebind[ft](field),
                                raw_val,
                                already_seen,
                                "--" + flag_path,
                            )
                        else:
                            _assign_env_field[ft](
                                rebind[ft](field), "--" + flag_path, raw_val
                            )
                        return True

    return False


def _apply_short_flag[
    T: AnyType
](
    mut target: T,
    short_byte: UInt8,
    has_inline: Bool,
    inline_val: String,
    args: List[String],
    mut arg_idx: Int,
    mut seen_lists: List[String],
    only_bool: Bool,
) raises -> Bool:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime ft = types[i]
        comptime if not is_private_name[
            fname
        ]() and not _is_nested_config_struct[ft]():
            comptime first_byte = fname.as_bytes()[0]
            if short_byte == first_byte:
                ref field = reflect[T].field_ref[i](target)
                comptime if _is_bool_flag_type[ft]():
                    if has_inline:
                        _set_bool_field[ft](
                            rebind[ft](field), _parse_bool_str(inline_val)
                        )
                    else:
                        _set_bool_field[ft](rebind[ft](field), True)
                    return True
                else:
                    if only_bool:
                        raise Error(
                            "envo: combined short flag -"
                            + chr(Int(short_byte))
                            + " must be boolean"
                        )
                    var raw_val: String
                    if has_inline:
                        raw_val = inline_val
                    else:
                        arg_idx += 1
                        if arg_idx >= len(args):
                            raise Error(
                                "Missing value for -" + chr(Int(short_byte))
                            )
                        raw_val = args[arg_idx]
                    var key = String(fname)
                    comptime if is_list_type[ft]():
                        var already = False
                        for si in range(len(seen_lists)):
                            if seen_lists[si] == key:
                                already = True
                                break
                        if not already:
                            seen_lists.append(key)
                        _append_list_field[ft](
                            rebind[ft](field),
                            raw_val,
                            already,
                            "-" + chr(Int(short_byte)),
                        )
                    else:
                        _assign_env_field[ft](
                            rebind[ft](field),
                            "-" + chr(Int(short_byte)),
                            raw_val,
                        )
                    return True

    return False


def apply_cli_args[T: AnyType](mut target: T, args: List[String]) raises:
    """Apply CLI argument overrides directly onto `target`.

    Supports `--flag val`, `--flag=val`, `--no-flag`, `-x`, `-x=val`, `-vf`,
    nested `--db.port=5432`, repeated list flags (`--tags a --tags b`), and
    `Secret` / custom `EnvValue` fields.

    Parameters:
        T: Reflected config struct type.

    Args:
        target: Mutable struct instance to update in place.
        args: CLI arguments (excluding the program name).

    Raises:
        Error: On unknown flags, missing flag values, or parse errors.
    """
    var seen_lists = List[String]()
    var i = 0
    while i < len(args):
        ref arg = args[i]
        if not arg.startswith("-") or arg == "-":
            raise Error("Expected --flag or -x, got: " + arg)

        if arg.startswith("--"):
            var body = String(arg.removeprefix("--"))
            var kv = _split_equals(body)
            var flag_name = kv[0]
            var inline_val = kv[1]
            var has_inline = kv[2]

            var matched = _apply_long_flag(
                target,
                flag_name,
                has_inline,
                inline_val,
                args,
                i,
                seen_lists,
                False,
            )
            if not matched and flag_name.startswith("no-"):
                var positive = String(flag_name.removeprefix("no-"))
                matched = _apply_long_flag(
                    target,
                    positive,
                    has_inline,
                    inline_val,
                    args,
                    i,
                    seen_lists,
                    True,
                )
            if not matched:
                raise Error("Unknown flag: --" + flag_name)
            i += 1
            continue

        var short_body = String(arg.removeprefix("-"))
        var skv = _split_equals(short_body)
        var sflags = skv[0]
        var sval = skv[1]
        var has_sval = skv[2]
        var sbytes = sflags.as_bytes()

        if len(sbytes) == 1:
            if not _apply_short_flag(
                target, sbytes[0], has_sval, sval, args, i, seen_lists, False
            ):
                raise Error("Unknown flag: -" + sflags)
        else:
            if has_sval:
                raise Error("Cannot use '=' with combined short flags: " + arg)
            for bi in range(len(sbytes)):
                var ch = sbytes[bi]
                if not _apply_short_flag(
                    target, ch, False, String(""), args, i, seen_lists, True
                ):
                    raise Error("Unknown flag: -" + chr(Int(ch)))
        i += 1


# ===========================================================================
# Profile path helper
# ===========================================================================


def _is_dotenv_path(path: String) -> Bool:
    """Return True for `.env`, `foo/.env`, `.env.local`, `foo/.env.prod`, `app.env`.
    """
    if path.endswith(".env"):
        return True
    var b = path.as_bytes()
    var n = len(b)
    var slash = -1
    for i in range(n - 1, -1, -1):
        if b[i] == 0x2F or b[i] == 0x5C:
            slash = i
            break
    var base = String(
        unsafe_from_utf8=Span(
            unsafe_ptr=b.unsafe_ptr().unsafe_offset(slash + 1),
            length=n - slash - 1,
        )
    )
    return base == ".env" or base.startswith(".env.")


def _profile_path(base_path: String, profile: String) -> String:
    """Insert `.{profile}` before the file extension (`config.toml` -> `config.prod.toml`).
    """
    var b = base_path.as_bytes()
    var n = len(b)
    var dot = -1
    var i = n - 1
    while i >= 0:
        if b[i] == 0x2E:  # '.'
            dot = i
            break
        if b[i] == 0x2F or b[i] == 0x5C:  # '/' or '\\'
            break
        i -= 1
    if dot <= 0:
        return base_path + "." + profile
    var stem = String(
        unsafe_from_utf8=Span(unsafe_ptr=b.unsafe_ptr(), length=dot)
    )
    var ext = String(
        unsafe_from_utf8=Span(
            unsafe_ptr=b.unsafe_ptr().unsafe_offset(dot), length=n - dot
        )
    )
    return stem + "." + profile + ext


# ===========================================================================
# Envo[T] — Fluent Layered Config Builder
# ===========================================================================


struct Envo[
    T: Morphable,
    rename: StaticString = "none",
    skip_private: Bool = False,
](Movable):
    """Fluent layered configuration builder backed by `morph.config.ConfigLoader`.

    Starts from `T()` (or a caller-supplied base instance) and applies partial
    overlays in the exact order each `with_*` method is called. Each layer
    overrides only the fields it specifies while preserving nested sibling
    values from earlier layers.

    Parameters:
        T: A `Morphable` (`Defaultable & Movable & Deinitable`) config struct.
        rename: Optional compile-time field rename convention for file formats
            (`"none"`, `"camelCase"`, `"kebab-case"`, `"PascalCase"`).
        skip_private: Skip fields prefixed with `_` when decoding files.
    """

    var _inner: ConfigLoader[Self.T, Self.rename, Self.skip_private]

    def __init__(out self):
        """Initialize the builder with `T()` defaults."""
        self._inner = ConfigLoader[Self.T, Self.rename, Self.skip_private]()

    def __init__(out self, var initial: Self.T):
        """Initialize the builder with a custom base struct instance."""
        self._inner = ConfigLoader[Self.T, Self.rename, Self.skip_private](
            initial^
        )

    def with_toml(mut self, toml_str: String) raises:
        """Overlay fields from an in-memory TOML 1.0 string."""
        self._inner.with_toml(toml_str)

    def with_yaml(mut self, yaml_str: String) raises:
        """Overlay fields from an in-memory YAML 1.2 string."""
        self._inner.with_yaml(yaml_str)

    def with_json(mut self, json_str: String) raises:
        """Overlay fields from an in-memory JSON string."""
        self._inner.with_json(json_str)

    def with_file[
        env_prefix: StaticString = "",
        env_separator: StaticString = "__",
    ](mut self, path: String, required: Bool = True) raises:
        """Overlay fields from a config file (auto-detected by extension).

        Recognizes `.toml`, `.yaml`/`.yml`, `.json`, and `.env`.

        Args:
            path: Path to the configuration file.
            required: When `True` (default), raise if the file is missing.
                When `False`, silently skip missing files.
        """
        if _is_dotenv_path(path):
            self.with_dotenv_file[env_prefix, env_separator](
                path, required=required
            )
            return
        self._inner.with_file[env_prefix, env_separator](
            path, required=required
        )

    def with_profile(
        mut self,
        base_path: String,
        profile_env: String = "APP_ENV",
        default_profile: String = "",
        base_required: Bool = True,
    ) raises:
        """Overlay a base config file followed by an optional profile override.

        For `base_path="config.toml"` and `APP_ENV=prod`, this overlays
        `config.toml` and then `config.prod.toml` (if it exists).

        Args:
            base_path: Path to the base `.toml`, `.yaml`, or `.json` file.
            profile_env: Environment variable holding the active profile name
                (default `"APP_ENV"`).
            default_profile: Fallback profile name when `profile_env` is unset.
            base_required: Whether `base_path` must exist (default `True`).
        """
        self.with_file(base_path, required=base_required)
        var active = getenv(profile_env)
        var profile = active.value() if active else default_profile
        if profile.byte_length() > 0:
            self.with_file(_profile_path(base_path, profile), required=False)

    def with_dotenv[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](
        mut self,
        content: String,
        expand: Bool = True,
        allow_file_suffix: Bool = True,
    ) raises:
        """Overlay fields from `.env` text with variable interpolation."""
        var vars = parse_dotenv(content, expand=expand)
        _apply_env_dict_impl[Self.T, separator](
            self._inner.value, vars, String(prefix), allow_file_suffix
        )

    def with_dotenv_file[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](
        mut self,
        path: String = ".env",
        required: Bool = False,
        expand: Bool = True,
        allow_file_suffix: Bool = True,
    ) raises:
        """Overlay fields from a `.env` file on disk."""
        var content: String
        try:
            content = read_file_text(path)
        except e:
            if required:
                raise e^
            return
        self.with_dotenv[prefix, separator](
            content, expand=expand, allow_file_suffix=allow_file_suffix
        )

    def with_dotenv_profile[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](
        mut self,
        dir: String = ".",
        profile_env: String = "APP_ENV",
        default_profile: String = "",
        expand: Bool = True,
        allow_file_suffix: Bool = True,
    ) raises:
        """Overlay standard 12-factor `.env` files in precedence order.

        Loads `.env`, then `.env.{profile}` (when a profile is active), then
        `.env.local` from `dir`. Missing files are silently skipped.
        """
        var base = (
            dir
            + "/" if (dir.byte_length() > 0 and not dir.endswith("/")) else dir
        )
        self.with_dotenv_file[prefix, separator](
            base + ".env",
            required=False,
            expand=expand,
            allow_file_suffix=allow_file_suffix,
        )
        var active = getenv(profile_env)
        var profile = active.value() if active else default_profile
        if profile.byte_length() > 0:
            self.with_dotenv_file[prefix, separator](
                base + ".env." + profile,
                required=False,
                expand=expand,
                allow_file_suffix=allow_file_suffix,
            )
        self.with_dotenv_file[prefix, separator](
            base + ".env.local",
            required=False,
            expand=expand,
            allow_file_suffix=allow_file_suffix,
        )

    def with_env[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](mut self, allow_file_suffix: Bool = True) raises:
        """Overlay fields from process environment variables.

        When `allow_file_suffix=True` (default), if `KEY` is unset but
        `KEY_FILE` is set to a path (Docker/Kubernetes secret mount convention),
        the file's contents are read (trimming one trailing newline) and parsed.
        """
        _apply_os_env_impl[Self.T, separator](
            self._inner.value, String(prefix), allow_file_suffix
        )

    def with_env_dict[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](
        mut self, vars: Dict[String, String], allow_file_suffix: Bool = True
    ) raises:
        """Overlay fields from an explicit `Dict[String, String]`."""
        _apply_env_dict_impl[Self.T, separator](
            self._inner.value, vars, String(prefix), allow_file_suffix
        )

    def with_cli(mut self, args: List[String]) raises:
        """Overlay fields from CLI arguments (`--flag=val`, `-vf`, `--no-flag`, `--a.b`).
        """
        apply_cli_args[Self.T](self._inner.value, args)

    def build(deinit self) -> Self.T:
        """Consume the builder and return the resolved configuration struct."""
        return self._inner^.build()

    def build_validated(deinit self) raises -> Self.T:
        """Validate the resolved configuration recursively and return it.

        Runs `morph.validate.validate_or_raise[T]` across the root struct and
        all nested `Validatable` structs, reporting dot/bracket field paths.

        Raises:
            Error: If any validation check fails.
        """
        validate_or_raise[Self.T](self._inner.value)
        return self._inner^.build()


# ===========================================================================
# High-Level One-Shot Functions
# ===========================================================================


def load_config[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](path: String, args: Optional[List[String]] = None) raises -> T:
    """Load config struct `T` from a file, OS environment variables, and CLI args.

    Merges three layers in increasing priority order:

    1. Config file at `path` (`.toml`, `.yaml`/`.yml`, `.json`, or `.env`).
    2. Process environment variables (`{prefix}FIELD_NAME`, plus `*_FILE`
       secret files and nested `{separator}` keys).
    3. CLI arguments in `args`, if provided (`--field-name`, `-f`, `--no-flag`,
       `--nested.field`).

    Parameters:
        T: A `Morphable` (`Defaultable & Movable & Deinitable`) struct type.
        prefix: Optional environment variable prefix (default `""`).
        separator: Nested struct key separator (default `"__"`).

    Args:
        path: Path to the config file.
        args: Optional CLI argument list (without program name).

    Returns:
        A populated instance of `T` with all layers applied.

    Raises:
        Error: If the file cannot be read, parsing fails, or a CLI flag is
            invalid.
    """
    var loader = Envo[T]()
    loader.with_file[prefix, separator](path, required=True)
    loader.with_env[prefix, separator]()
    if args:
        loader.with_cli(args.value())
    return loader^.build()


def from_env[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](allow_file_suffix: Bool = True) raises -> T:
    """Construct `T` from struct defaults overlaid with process env vars.

    Parameters:
        T: A `Morphable` struct type.
        prefix: Optional environment variable prefix (e.g., `"APP_"`).
        separator: Nested struct separator (default `"__"`).

    Args:
        allow_file_suffix: Enable `KEY_FILE` secret file loading (default `True`).

    Returns:
        Populated instance of `T`.
    """
    var loader = Envo[T]()
    loader.with_env[prefix, separator](allow_file_suffix=allow_file_suffix)
    return loader^.build()


def from_env_dict[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](vars: Dict[String, String], allow_file_suffix: Bool = True) raises -> T:
    """Construct `T` from struct defaults overlaid with an explicit env `Dict`.
    """
    var loader = Envo[T]()
    loader.with_env_dict[prefix, separator](
        vars, allow_file_suffix=allow_file_suffix
    )
    return loader^.build()


def from_dotenv[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](content: String, expand: Bool = True) raises -> T:
    """Construct `T` from struct defaults overlaid with parsed `.env` text."""
    var loader = Envo[T]()
    loader.with_dotenv[prefix, separator](content, expand=expand)
    return loader^.build()


def from_dotenv_file[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](path: String, expand: Bool = True) raises -> T:
    """Construct `T` from struct defaults overlaid with a `.env` file on disk.
    """
    var loader = Envo[T]()
    loader.with_dotenv_file[prefix, separator](
        path, required=True, expand=expand
    )
    return loader^.build()


def _read_file(path: String) raises -> String:
    """Read an entire UTF-8 text file and return its contents as a `String`."""
    return read_file_text(path)
