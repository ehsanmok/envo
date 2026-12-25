---
title: "2. Layered config"
section: Tutorial
order: 2
summary: Fill a typed struct from defaults, config files, .env text, environment variables and CLI flags.
---

# 2. Layered config

A service usually takes settings from several places, and each place should override only what it mentions. `Envo[T]` starts from your struct's defaults and applies one layer per `with_*` call.

![envo layered configuration precedence](../diagrams/config-precedence.excalidraw.svg)

## A struct and three layers

A config struct needs `Defaultable` and `Movable`. Its `__init__` holds the defaults. Nested structs work the same way.

The layers below are in memory so the program runs anywhere.

```mojo
from std.collections import Dict, List

from envo import Envo


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable):
    var host: String
    var port: UInt16
    var pool_size: Int

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.pool_size = 16


@fieldwise_init
struct AppConfig(Defaultable, Movable):
    var name: String
    var debug: Bool
    var max_conns: Int
    var db: DbConfig

    def __init__(out self):
        self.name = "billing-api"
        self.debug = False
        self.max_conns = 100
        self.db = DbConfig()


def main() raises:
    var env = Dict[String, String]()
    env["APP_DB__PORT"] = "6432"
    var args = List[String]()
    args.append("--db.pool-size=32")

    var loader = Envo[AppConfig]()
    loader.with_toml('debug = true\n\n[db]\nhost = "db.local"\nport = 7000\n')
    loader.with_env_dict[prefix="APP_"](env)
    loader.with_cli(args)
    var cfg = loader^.build()

    print("name:     ", cfg.name)
    print("debug:    ", cfg.debug)
    print("max_conns:", cfg.max_conns)
    print("db.host:  ", cfg.db.host)
    print("db.port:  ", cfg.db.port)
    print("db.pool:  ", cfg.db.pool_size)
```

<!-- output -->
```text
name:      billing-api
debug:     True
max_conns: 100
db.host:   db.local
db.port:   6432
db.pool:   32
```

Read the output against the layers. `name` and `max_conns` are defaults. `debug` and `db.host` come from TOML. The env layer replaced `db.port`, and the CLI replaced `db.pool_size`. The TOML `[db]` table did not reset the keys it left out.

`with_env_dict` takes a `Dict`. In a real service you call `with_env[prefix="APP_"]()`, which reads the process environment.

## Order is the call order

The numbering in the diagram is the conventional order. `Envo` has no fixed ranking of its own: whichever layer is applied last wins.

```mojo
from envo import Envo


@fieldwise_init
struct Config(Defaultable, Movable):
    var port: Int

    def __init__(out self):
        self.port = 8080


def main() raises:
    var usual = Envo[Config]()
    usual.with_toml("port = 1000")
    usual.with_dotenv("PORT=2000")
    print(usual^.build().port)

    var swapped = Envo[Config]()
    swapped.with_dotenv("PORT=2000")
    swapped.with_toml("port = 1000")
    print(swapped^.build().port)
```

<!-- output -->
```text
2000
1000
```

## Names across sources

With `prefix="APP_"` and the default separator `"__"`:

| Struct field | Config file key | Env var | CLI flag |
| :--- | :--- | :--- | :--- |
| `name` | `name` | `APP_NAME` | `--name` |
| `max_conns` | `max_conns` | `APP_MAX_CONNS` | `--max-conns` |
| `db.port` | `[db] port` | `APP_DB__PORT` | `--db.port` |
| `db.pool_size` | `[db] pool_size` | `APP_DB__POOL_SIZE` | `--db.pool-size` |

## Files and one-call helpers

`with_file(path)` picks the parser from the name: `.toml`, `.yaml`/`.yml`, `.json` or `.env`. It raises on a missing file unless you pass `required=False`. `with_toml`, `with_yaml`, `with_json` and `with_dotenv` take strings instead.

When the usual order is enough, one call does it:

- `load_config[T](path, args=...)`: file, then process environment, then CLI
- `from_env[T]()` and `from_env_dict[T](vars)`: defaults plus variables
- `from_dotenv[T](text)` and `from_dotenv_file[T](path)`: defaults plus `.env`

```mojo
from std.collections import List

from envo import (
    Envo,
    ScopedEnv,
    from_dotenv,
    from_dotenv_file,
    from_env,
    load_config,
)


@fieldwise_init
struct Config(Defaultable, Movable):
    var host: String
    var port: Int

    def __init__(out self):
        self.host = "localhost"
        self.port = 8080


def main() raises:
    with open("/tmp/envo_tut02.yaml", "w") as f:
        f.write("host: from-yaml\nport: 1000\n")
    with open("/tmp/envo_tut02.env", "w") as f:
        f.write("APP_HOST=from-dotenv\n")

    var env = ScopedEnv("APP_PORT", "2000")
    env.remove("APP_HOST")
    with env:
        var args = List[String]()
        args.append("--host=from-cli")
        var a = load_config[Config, prefix="APP_"]("/tmp/envo_tut02.yaml", args=args^)
        print("load_config:     ", a.host, a.port)

        var b = from_env[Config, prefix="APP_"]()
        print("from_env:        ", b.host, b.port)

    var c = from_dotenv[Config]("PORT=3000")
    print("from_dotenv:     ", c.host, c.port)

    var d = from_dotenv_file[Config, prefix="APP_"]("/tmp/envo_tut02.env")
    print("from_dotenv_file:", d.host, d.port)

    var loader = Envo[Config]()
    loader.with_json('{"port": 4000}')
    loader.with_yaml("host: yaml-string")
    loader.with_file("/tmp/envo_tut02_missing.toml", required=False)
    var e = loader^.build()
    print("strings:         ", e.host, e.port)
```

<!-- output -->
```text
load_config:      from-cli 2000
from_env:         localhost 2000
from_dotenv:      localhost 3000
from_dotenv_file: from-dotenv 8080
strings:          yaml-string 4000
```

`load_config` and `from_env` do not run validation. [Chapter 4](04-validation.md) shows how to add it.

## Common mistakes

- Setting a variable to `""` to clear a value from a file. Empty variables are ignored, so the file's value stays.
- Forgetting the prefix. `with_env[prefix="APP_"]()` never reads `PORT`, only `APP_PORT`.
- Using one underscore for nesting. `APP_DB_PORT` is not `db.port`; `APP_DB__PORT` is.

Next: [3. Secrets](03-secrets.md). The full signatures are in the [loader reference](https://ehsanmok.github.io/envo/envo/loader/index.html).
