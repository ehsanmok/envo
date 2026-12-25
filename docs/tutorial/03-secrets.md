---
title: "3. Secrets"
section: Tutorial
order: 3
summary: Keep passwords and keys out of logs with Secret, and read them from mounted files.
---

# 3. Secrets

A config struct gets printed, dumped and logged. `Secret` holds a string that writes itself as `[REDACTED]`, and you call `expose()` at the one place that needs the real value.

## The `Secret` type

```mojo
from morph.json import to_json

from envo import Secret, to_dotenv


@fieldwise_init
struct Config(Defaultable, Movable):
    var user: String
    var password: Secret

    def __init__(out self):
        self.user = "app"
        self.password = Secret("hunter2")


def main() raises:
    var key = Secret("sk-live-12345")
    print(key)
    print(key.expose())
    print(key.byte_length(), key.is_empty(), Bool(Secret()))
    print(key == Secret("sk-live-12345"))

    var cfg = Config()
    print(to_dotenv(cfg), end="")
    print(to_dotenv(cfg, expose_secrets=True), end="")
    print(to_json(cfg))
```

<!-- output -->
```text
[REDACTED]
sk-live-12345
13 False False
True
USER=app
PASSWORD=[REDACTED]
USER=app
PASSWORD=hunter2
{"user":"app","password":"[REDACTED]"}
```

`to_dotenv` and morph's encoders redact. `expose_secrets=True` is the opt-out for when you mean to write credentials, for example with `to_dotenv_file`.

Redaction applies to formatting the `Secret` itself. The string returned by `expose()` is an ordinary `String`, and nothing protects it after that.

## Secrets mounted as files

Docker and Kubernetes can mount a secret as a file. There are two ways to read one. `Secret.from_file(path)` reads it directly. The config layers also accept `NAME_FILE` in place of `NAME`.

![How with_env chooses between a variable, its _FILE companion, and earlier layers](../diagrams/secret-resolution.excalidraw.svg)

In words: a non-empty variable wins. Otherwise `with_env` looks for the `_FILE` key and reads the path it names. One trailing `\n` or `\r\n` is trimmed. Other whitespace is kept.

```mojo
from envo import Envo, ScopedEnv, Secret


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable):
    var password: Secret

    def __init__(out self):
        self.password = Secret()


@fieldwise_init
struct AppConfig(Defaultable, Movable):
    var db: DbConfig

    def __init__(out self):
        self.db = DbConfig()


def load() raises -> String:
    var loader = Envo[AppConfig]()
    loader.with_env[prefix="APP_"]()
    return loader^.build().db.password.expose()


def main() raises:
    var path = "/tmp/envo_tut03_db_password"
    with open(path, "w") as f:
        f.write("from-the-file\n")

    print("direct:", Secret.from_file(path).expose())

    var env = ScopedEnv("APP_DB__PASSWORD_FILE", path)
    env.remove("APP_DB__PASSWORD")
    with env:
        print("_FILE: ", load())

    env.set("APP_DB__PASSWORD", "from-the-variable")
    with env:
        print("both:  ", load())
```

<!-- output -->
```text
direct: from-the-file
_FILE:  from-the-file
both:   from-the-variable
```

The programs print exposed values only to show which source won.

`_FILE` also works for field types other than `Secret`. `with_env`, `with_env_dict` and the `.env` layers take `allow_file_suffix=False` to turn it off.

## Common mistakes

- Using `String` for a password. A `String` field is not redacted by anything.
- Logging `cfg.db.password.expose()` while debugging and leaving it in.
- Pointing `_FILE` at a path that does not exist. The load raises.

Next: [4. Validation](04-validation.md).
