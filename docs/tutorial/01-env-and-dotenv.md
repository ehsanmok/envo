---
title: "1. Env vars and .env files"
section: Tutorial
order: 1
summary: Read the process environment with types, teach envo your own types, and parse and load .env files.
---

# 1. Env vars and `.env` files

A process receives its environment as strings. This chapter turns those strings into typed values, then does the same for `.env` files.

## Unset, empty, and set

`PORT=""` and no `PORT` at all look alike to most programs. envo keeps them apart when you ask it to.

![Three states of a variable and what getenv, getenv_raw and has_env return for each](../diagrams/env-read-states.excalidraw.svg)

`getenv` treats an empty variable as absent, so an empty value never overwrites a default. `getenv_raw` and `has_env` report it.

The programs in this tutorial pin variables with `ScopedEnv`, which restores them when the `with` block ends. That keeps the output the same on every machine. [Chapter 7](07-testing-with-scopedenv.md) covers it.

```mojo
from envo import ScopedEnv, getenv, getenv_or, getenv_raw, has_env


def show(label: String) raises:
    var value = getenv("DEMO_PORT")
    var raw = getenv_raw("DEMO_PORT")
    print(label)
    print("  getenv:    ", value.value() if value else String("None"))
    print("  getenv_raw:", "'" + raw.value() + "'" if raw else String("None"))
    print("  has_env:   ", has_env("DEMO_PORT"))
    print("  getenv_or: ", getenv_or("DEMO_PORT", "8080"))


def main() raises:
    with ScopedEnv.unset("DEMO_PORT"):
        show("unset")
    with ScopedEnv("DEMO_PORT", ""):
        show("empty")
    with ScopedEnv("DEMO_PORT", "9090"):
        show("set")
```

<!-- output -->
```text
unset
  getenv:     None
  getenv_raw: None
  has_env:    False
  getenv_or:  8080
empty
  getenv:     None
  getenv_raw: ''
  has_env:    True
  getenv_or:  8080
set
  getenv:     9090
  getenv_raw: '9090'
  has_env:    True
  getenv_or:  9090
```

## Writing and requiring variables

`setenv` and `unsetenv` change the current process. `require_env` raises an error that names the missing variable, and `environ` returns a `Dict` snapshot, optionally filtered by prefix.

```mojo
from envo import ScopedEnv, environ, require_env, setenv, unsetenv


def main() raises:
    # ScopedEnv removes both keys again when the block ends.
    var env = ScopedEnv.unset("ENVO_TUT_TOKEN")
    env.remove("ENVO_TUT_REGION")
    with env:
        try:
            _ = require_env("ENVO_TUT_TOKEN")
        except e:
            print(e)

        _ = setenv("ENVO_TUT_TOKEN", "abc123")
        _ = setenv("ENVO_TUT_REGION", "eu")
        print(require_env("ENVO_TUT_TOKEN"))
        print(len(environ(prefix="ENVO_TUT_")), "ENVO_TUT_ variables")

        _ = unsetenv("ENVO_TUT_REGION")
        print(len(environ(prefix="ENVO_TUT_")), "ENVO_TUT_ variable")
```

<!-- output -->
```text
envo: required environment variable 'ENVO_TUT_TOKEN' is not set
abc123
2 ENVO_TUT_ variables
1 ENVO_TUT_ variable
```

## Typed reads

`getenv_as[T]` returns `Optional[T]`, `getenv_as_or[T]` takes a fallback, and `require_env_as[T]` raises when the variable is missing. A value that does not parse as `T` raises in all three, including the one with a fallback.

```mojo
from std.collections import List

from envo import ScopedEnv, getenv_as, getenv_as_or, require_env_as


def main() raises:
    var env = ScopedEnv("DEMO_PORT", "8_443")
    env.set("DEMO_DEBUG", "yes")
    env.set("DEMO_HOSTS", "api.local, admin.local")
    env.set("DEMO_WEIGHTS", "1.0,2.5,3.0,4.5")
    env.set("DEMO_WORKERS", "300")
    env.remove("DEMO_TIMEOUT")
    with env:
        print(getenv_as_or[UInt16]("DEMO_PORT", 8080))
        print(getenv_as_or[Bool]("DEMO_DEBUG", False))
        var hosts = getenv_as[List[String]]("DEMO_HOSTS")
        print(len(hosts.value()), "hosts, second:", hosts.value()[1])
        print(require_env_as[SIMD[DType.float32, 4]]("DEMO_WEIGHTS"))
        print(Bool(getenv_as[Int]("DEMO_TIMEOUT")))
        try:
            print(getenv_as_or[UInt8]("DEMO_WORKERS", 4))
        except e:
            print(e)
```

<!-- output -->
```text
8443
True
2 hosts, second: admin.local
[1.0, 2.5, 3.0, 4.5]
False
envo: failed to parse env var 'DEMO_WORKERS': envo: unsigned integer '300' out of range for uint8
```

The built-in types are:

- `String` and `Secret`
- `Bool`: `true`/`false`, `1`/`0`, `yes`/`no`, `on`/`off`, `t`/`f`, `y`/`n`, in any case
- signed and unsigned integers (`Int`, `UInt`, `Int8` to `Int64`, `UInt8` to `UInt64`), range checked, with `_` separators
- `Float16`, `Float32` and `Float64`
- `SIMD[dtype, N]` from `N` comma-separated values
- `Optional[T]`, where `""`, `"none"` and `"null"` decode to `None`
- `List[T]`, comma separated, with whitespace around items trimmed

## Your own types

Conform a struct to `EnvValue` by writing `from_env_str`. The same method is used later when a config struct has a field of this type.

```mojo
from envo import EnvValue, ScopedEnv, require_env_as


@fieldwise_init
struct LogLevel(Copyable, EnvValue, Movable):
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


def main() raises:
    with ScopedEnv("DEMO_LOG", "WARN"):
        print(require_env_as[LogLevel]("DEMO_LOG").level)
    with ScopedEnv("DEMO_LOG", "loud"):
        try:
            _ = require_env_as[LogLevel]("DEMO_LOG")
        except e:
            print(e)
```

<!-- output -->
```text
30
envo: failed to parse env var 'DEMO_LOG': unknown log level: loud
```

## Parsing `.env` text

`parse_dotenv` returns a `Dict[String, String]` and does not touch the process environment. `parse_dotenv_file` does the same for a file.

```mojo
from envo import ScopedEnv, parse_dotenv


def main() raises:
    with ScopedEnv.unset("API_PORT"):
        var vars = parse_dotenv(
            """
# Service endpoints
export HOST=127.0.0.1
PORT=${API_PORT:-8080}   # inline comment
BASE_URL="http://${HOST}:${PORT}/v1"
LITERAL='keeps $HOST verbatim'
"""
        )
        print(vars["PORT"])
        print(vars["BASE_URL"])
        print(vars["LITERAL"])

        try:
            _ = parse_dotenv("URL=${API_PORT:?set API_PORT first}")
        except e:
            print(e)
```

<!-- output -->
```text
8080
http://127.0.0.1:8080/v1
keeps $HOST verbatim
envo.dotenv: API_PORT: set API_PORT first
```

The parser accepts a UTF-8 BOM, blank lines, `#` comments and an optional `export`. Single-quoted values are literal. Double-quoted values expand variables and understand `\n`, `\r`, `\t`, `\"`, `\\` and `\$`. Both kinds of quotes may span lines. Pass `expand=False` to keep every `$` as written.

A reference is looked up in this order.

![Lookup order for a variable reference inside a .env value](../diagrams/dotenv-lookup.excalidraw.svg)

So a key defined earlier in the file beats the shell's variable of the same name. `base_env` is an optional `Dict` argument to `parse_dotenv`. `${VAR-default}` (no colon) falls back only when `VAR` is unset, while `${VAR:-default}` also falls back when it is empty.

## Loading into the process

`load_dotenv` writes the parsed keys into the environment. With the default `override=False`, a variable already set by the shell or container wins. A missing file is ignored unless you pass `required=True`. `load_dotenv_chain` takes several paths, and later files win over earlier ones.

```mojo
from std.collections import List

from envo import ScopedEnv, getenv, load_dotenv, load_dotenv_chain


def main() raises:
    with open("/tmp/envo_tut01.env", "w") as f:
        f.write("DEMO_HOST=from-file\nDEMO_PORT=8000\n")
    with open("/tmp/envo_tut01.env.local", "w") as f:
        f.write("DEMO_PORT=9000\n")

    var env = ScopedEnv("DEMO_HOST", "from-shell")
    env.remove("DEMO_PORT")
    with env:
        _ = load_dotenv("/tmp/envo_tut01.env")
        print(getenv("DEMO_HOST").value(), getenv("DEMO_PORT").value())

        _ = load_dotenv("/tmp/envo_tut01.env", override=True)
        print(getenv("DEMO_HOST").value(), getenv("DEMO_PORT").value())

    with env:
        var chain = List[String]()
        chain.append("/tmp/envo_tut01.env")
        chain.append("/tmp/envo_tut01.env.local")
        var merged = load_dotenv_chain(chain)
        print("merged port:", merged["DEMO_PORT"])
        print(getenv("DEMO_HOST").value(), getenv("DEMO_PORT").value())
```

<!-- output -->
```text
from-shell 8000
from-file 8000
merged port: 9000
from-shell 9000
```

The returned `Dict` holds what the files say, even for keys the process environment kept.

## Common mistakes

- Expecting `getenv_as_or` to swallow bad input. The fallback covers a missing or empty variable only.
- Expecting `load_dotenv` to overwrite an exported variable. Pass `override=True` for that.
- Leaving `load_dotenv` outside a `ScopedEnv` in tests. The keys stay set for the rest of the process.

Next: [2. Layered config](02-layered-config.md) fills a whole struct at once.
