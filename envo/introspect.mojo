"""Compile-time configuration introspection, `.env.example` templates, and CLI/env help.

Uses Mojo 1.3 compile-time struct reflection (`reflect[T]`) to inspect any
configuration struct `T` — including nested structs, `Optional[T]`, `List[T]`,
and `Secret` — and produce:

- `describe_env[T]()`: structured list of `EnvFieldSpec` entries mapping every
  field to its environment variable, CLI flag, type label, and default value.
- `env_template[T]()`: ready-to-commit `.env.example` file with defaults and
  redacted secret placeholders.
- `env_help[T](prog)`: aligned CLI flag + environment variable reference table.

Example:

```mojo
from envo import env_template, env_help

print(env_template[AppConfig, prefix="APP_"]())
print(env_help[AppConfig, prefix="APP_"]("my-server"))
```
"""

from std.builtin.rebind import downcast, rebind
from std.collections import List, Optional
from std.format import Writable

from morph.reflect import (
    Morphable,
    is_optional_type,
    is_private_name,
    is_struct_type,
)
from morph.rename import comptime_rename

from envo.dotenv import _DotenvEmit
from envo.env import EnvValue
from envo.secret import Secret


@fieldwise_init
struct EnvFieldSpec(Copyable, Equatable, Movable, Writable):
    """Metadata describing one reflected configuration field."""

    var field_path: String
    var env_var: String
    var cli_flag: String
    var type_name: String
    var is_optional: Bool
    var is_secret: Bool
    var default_value: String

    def write_to[W: Writer](self, mut writer: W):
        writer.write(
            self.env_var,
            " / ",
            self.cli_flag,
            " (",
            self.type_name,
            ", default=",
            self.default_value,
            ")",
        )


@always_inline
def _is_nested_spec_struct[T: AnyType]() -> Bool:
    return (
        is_struct_type[T]()
        and not conforms_to(T, EnvValue)
        and T != Secret
        and reflect[T].field_count() > 0
    )


def _friendly_type_name[T: AnyType]() -> String:
    comptime if T == String:
        return String("String")
    elif T == Bool:
        return String("Bool")
    elif T == Int:
        return String("Int")
    elif T == Int64:
        return String("Int64")
    elif T == Int32:
        return String("Int32")
    elif T == Int16:
        return String("Int16")
    elif T == Int8:
        return String("Int8")
    elif T == UInt:
        return String("UInt")
    elif T == UInt64:
        return String("UInt64")
    elif T == UInt32:
        return String("UInt32")
    elif T == UInt16:
        return String("UInt16")
    elif T == UInt8:
        return String("UInt8")
    elif T == Float64:
        return String("Float64")
    elif T == Float32:
        return String("Float32")
    elif T == Secret:
        return String("Secret")
    elif T == Optional[String]:
        return String("Optional[String]")
    elif T == Optional[Int]:
        return String("Optional[Int]")
    elif T == Optional[Int64]:
        return String("Optional[Int64]")
    elif T == Optional[Float64]:
        return String("Optional[Float64]")
    elif T == Optional[Bool]:
        return String("Optional[Bool]")
    elif T == Optional[Secret]:
        return String("Optional[Secret]")
    elif T == List[String]:
        return String("List[String]")
    elif T == List[Int]:
        return String("List[Int]")
    elif T == List[Int64]:
        return String("List[Int64]")
    elif T == List[Float64]:
        return String("List[Float64]")
    elif T == List[Bool]:
        return String("List[Bool]")
    else:
        return String(reflect[T].base_name())


def _default_repr[T: AnyType](value: T) -> String:
    comptime if T == Secret or T == Optional[Secret]:
        return String("<secret>")
    elif conforms_to(T, _DotenvEmit):
        var rendered = rebind[downcast[T, _DotenvEmit]](value)._dotenv_format(
            False
        )
        return rendered.value() if rendered else String("")
    elif conforms_to(T, Writable):
        return String(rebind[downcast[T, Writable]](value))
    else:
        return String("")


def _collect_specs[
    T: AnyType,
    separator: StaticString,
](
    defaults: T,
    mut out: List[EnvFieldSpec],
    field_prefix: String,
    env_prefix: String,
    cli_prefix: String,
):
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime env_seg = comptime_rename[fname, "SCREAMING_SNAKE_CASE"]
            comptime cli_seg = comptime_rename[fname, "kebab-case"]
            comptime ft = types[i]

            var fpath = String(fname) if field_prefix.byte_length() == 0 else (
                field_prefix + "." + String(fname)
            )
            var env_key = env_prefix + String(env_seg)
            var cli_name = String(
                cli_seg
            ) if cli_prefix.byte_length() == 0 else (
                cli_prefix + "." + String(cli_seg)
            )
            ref field = reflect[T].field_ref[i](defaults)

            comptime if _is_nested_spec_struct[ft]():
                _collect_specs[ft, separator](
                    rebind[ft](field),
                    out,
                    fpath,
                    env_key + String(separator),
                    cli_name,
                )
            else:
                var is_sec = ft == Secret or ft == Optional[Secret]
                var is_opt = is_optional_type[ft]()
                var def_val = _default_repr[ft](rebind[ft](field))
                out.append(
                    EnvFieldSpec(
                        field_path=fpath^,
                        env_var=env_key^,
                        cli_flag="--" + cli_name,
                        type_name=_friendly_type_name[ft](),
                        is_optional=is_opt,
                        is_secret=is_sec,
                        default_value=def_val^,
                    )
                )


def describe_env[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
]() -> List[EnvFieldSpec]:
    """Inspect struct `T` at compile time and return specs for all config fields.

    Parameters:
        T: A `Morphable` config struct type.
        prefix: Optional environment variable prefix (e.g., `"APP_"`).
        separator: Nested struct key separator (default `"__"`).

    Returns:
        Ordered list of `EnvFieldSpec` entries covering every public field.
    """
    var defaults = T()
    var out = List[EnvFieldSpec]()
    _collect_specs[T, separator](
        defaults, out, String(""), String(prefix), String("")
    )
    return out^


def env_template[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
]() -> String:
    """Generate a `.env.example` template from struct `T` and its defaults.

    Optional fields are commented out, and `Secret` fields emit a placeholder
    with a `*_FILE` hint.

    Parameters:
        T: A `Morphable` config struct type.
        prefix: Optional environment variable prefix.
        separator: Nested struct key separator (default `"__"`).

    Returns:
        Formatted `.env.example` file text.
    """
    var specs = describe_env[T, prefix, separator]()
    var out = (
        String("# Configuration template for ")
        + String(reflect[T].base_name())
        + "\n"
    )
    for i in range(len(specs)):
        ref sp = specs[i]
        if sp.is_secret:
            out += "# " + sp.type_name + " (or set " + sp.env_var + "_FILE)\n"
            if sp.is_optional:
                out += "# " + sp.env_var + "=<secret>\n"
            else:
                out += sp.env_var + "=<secret>\n"
        elif sp.is_optional:
            out += (
                "# "
                + sp.env_var
                + "="
                + sp.default_value
                + "  # "
                + sp.type_name
                + "\n"
            )
        else:
            out += (
                sp.env_var
                + "="
                + sp.default_value
                + "  # "
                + sp.type_name
                + "\n"
            )
    return out^


def _pad_right(s: String, width: Int) -> String:
    var out = s
    var cur = s.byte_length()
    while cur < width:
        out += " "
        cur += 1
    return out^


def env_help[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](prog: String = "") -> String:
    """Generate an aligned CLI flag and environment variable reference table.

    Parameters:
        T: A `Morphable` config struct type.
        prefix: Optional environment variable prefix.
        separator: Nested struct key separator (default `"__"`).

    Args:
        prog: Optional executable name displayed in the `Usage:` header.

    Returns:
        Multi-line human-readable help text.
    """
    var specs = describe_env[T, prefix, separator]()
    var max_cli = 0
    var max_env = 0
    var max_type = 0
    for i in range(len(specs)):
        ref sp = specs[i]
        if sp.cli_flag.byte_length() > max_cli:
            max_cli = sp.cli_flag.byte_length()
        if sp.env_var.byte_length() > max_env:
            max_env = sp.env_var.byte_length()
        if sp.type_name.byte_length() > max_type:
            max_type = sp.type_name.byte_length()

    var out = String("")
    if prog.byte_length() > 0:
        out += "Usage: " + prog + " [OPTIONS]\n\n"
    out += "Options (CLI > env > file > defaults):\n"
    for i in range(len(specs)):
        ref sp = specs[i]
        out += (
            "  "
            + _pad_right(sp.cli_flag, max_cli + 2)
            + _pad_right(sp.env_var, max_env + 2)
            + _pad_right(sp.type_name, max_type + 2)
        )
        if sp.default_value.byte_length() > 0:
            out += "[default: " + sp.default_value + "]"
        else:
            out += "[optional]"
        out += "\n"
    return out^
