---
title: "1. Env vars and .env files"
section: Tutorial
order: 1
summary: Raw and typed process environment reads, custom EnvValue parsers, ScopedEnv test isolation, and .env parsing with variable interpolation.
---

# Env vars and `.env` files

`envo.env` wraps process environment access with typed parsing and scoped overrides. `envo.dotenv` parses, interpolates, loads, and writes `.env` files in pure Mojo.

## Raw vs. non-empty environment reads

Config layers treat an empty variable (`PORT=""`) as unset so it does not wipe out a default from a config file. When you need to tell unset apart from empty, use `getenv_raw` or `has_env`:

```mojo
from envo import getenv, getenv_or, getenv_raw, has_env, require_env

var home = getenv("HOME")                # Optional[String] (empty -> None)
var exact = getenv_raw("EMPTY_VAR")      # Optional[String] (empty -> Some(""))
var exists = has_env("EMPTY_VAR")        # Bool (True even when empty)
var host = getenv_or("HOST", "0.0.0.0")  # String fallback
var token = require_env("API_TOKEN")     # raises Error naming API_TOKEN if unset
```

To inspect the full process environment (optionally filtered by prefix), call `environ`:

```mojo
from envo import environ

var app_vars = environ(prefix="APP_")
```

## Typed parsing with `EnvValue`

`getenv_as[T]`, `getenv_as_or[T]`, and `require_env_as[T]` parse environment strings through Mojo 1.3 retroactive `__extension` conformances on `EnvValue`.

Built-in supported types:
- `String` and `Secret`
- `Bool` (case-insensitive `true`/`false`, `1`/`0`, `yes`/`no`, `on`/`off`, `t`/`f`, `y`/`n`)
- Signed and unsigned integers (`Int`, `UInt`, `Int8` to `Int64`, `UInt8` to `UInt64`) with overflow and range checks plus `_` visual separators (`1_000`)
- Floating-point scalars (`Float16`, `Float32`, `Float64`) with syntax checking
- Multi-lane `SIMD[dtype, N]` from comma-separated values (`1.0, 2.5, 3.0, 4.5`)
- `Optional[T]` (`""`, `"none"`, `"null"` decode to `None`)
- `List[T]` (comma-separated items with surrounding whitespace trimmed)

```mojo
from std.collections import List
from envo import getenv_as, getenv_as_or, require_env_as

var port = getenv_as_or[UInt16]("PORT", 8080)
var debug = getenv_as_or[Bool]("DEBUG", False)
var hosts = getenv_as[List[String]]("ALLOWED_HOSTS")
var vec = require_env_as[SIMD[DType.float32, 4]]("WEIGHTS")
```

### Custom `EnvValue` types

Conform any struct to `EnvValue` by implementing `@staticmethod def from_env_str(raw: String) raises -> Self`. It then works in `getenv_as`, `require_env_as`, `from_env`, and `Envo[T]`:

```mojo
from envo import EnvValue, require_env_as


@fieldwise_init
struct LogLevel(Copyable, Defaultable, EnvValue, Movable):
    var level: Int

    def __init__(out self):
        self.level = 20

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
```

## Test isolation with `ScopedEnv`

Calling `setenv` and `unsetenv` manually in tests leaks state when an assertion fails early. `ScopedEnv` implements Mojo's context manager protocol (`__enter__` / `__exit__`), saving the prior state (`unset` or previous value) of every touched variable and restoring them in reverse order even if the block raises an error:

```mojo
from std.collections import Dict
from envo import ScopedEnv, getenv, has_env

# Single variable override
with ScopedEnv("PORT", "9090"):
    print(getenv("PORT").value())  # 9090

# Temporarily unset a variable
with ScopedEnv.unset("DEBUG"):
    print(has_env("DEBUG"))        # False

# Batch overrides via Dict or chained .set() / .remove()
var env = ScopedEnv("HOST", "0.0.0.0")
env.set("PORT", "8443")
env.remove("LEGACY_MODE")
with env:
    ...
```

## Parsing and interpolating `.env` files

`parse_dotenv` and `parse_dotenv_file` support common `.env` syntax:
- UTF-8 BOM, blank lines, `#` comments, and inline ` # comment` stripping
- Optional `export ` keyword
- Single-quoted literal strings (`'...'`, multiline, no expansion)
- Double-quoted strings (`"..."`, multiline, `\n`, `\r`, `\t`, `\"`, `\\`, `\$`)
- Shell-style variable expansion (`expand=True` by default):
  - `$VAR` and `${VAR}` (checks earlier `.env` keys, then `base_env`, then the process environment)
  - `${VAR:-default}` (fallback if unset or empty)
  - `${VAR-default}` (fallback only if unset)
  - `${VAR:?message}` (raises an `Error` if unset or empty)

```mojo
from envo import parse_dotenv

var vars = parse_dotenv("""
# Service endpoints
export HOST=127.0.0.1
PORT=${API_PORT:-8080}
BASE_URL="http://${HOST}:${PORT}/v1"
LITERAL='keeps $HOST verbatim'
""")
print(vars["BASE_URL"])  # http://127.0.0.1:8080/v1
```

Pass `expand=False` when you want raw unexpanded values.

## Loading `.env` files into the process environment

`load_dotenv` and `load_dotenv_chain` write `.env` keys into the running process environment. By default `override=False`, so variables already exported by the shell or container runtime win:

```mojo
from std.collections import List
from envo import load_dotenv, load_dotenv_chain

# Optional single file; existing OS env vars keep priority
_ = load_dotenv(".env", override=False, required=False)

# Chain multiple files (later files win over earlier files)
var chain = List[String]()
chain.append(".env")
chain.append(".env.local")
_ = load_dotenv_chain(chain, override=False)
```

Continue to [2. Layered config, secrets, and validation](02-layered-config.md) to compose files, profiles, `.env`, OS env vars, CLI flags, redacted secrets, and compile-time templates into a typed struct.
