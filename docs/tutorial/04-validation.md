---
title: "4. Validation"
section: Tutorial
order: 4
summary: Reject a bad configuration at startup, with every failure and its field path in one error.
---

# 4. Validation

Parsing tells you that `port` is a number. It cannot tell you that port 80 is wrong for your service. Put those rules on the struct and check them once, after all layers are applied.

## `Validatable` and `build_validated`

Implement `validate` and record failures on the `Validator`. `build_validated` checks the root struct and the structs inside it.

![build_validated walks the struct, collects failures with field paths, and raises once](../diagrams/validation-walk.excalidraw.svg)

```mojo
from envo import Envo, Secret, Validatable, Validator


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable, Validatable):
    var host: String
    var port: UInt16
    var pool_size: Int
    var password: Secret

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.pool_size = 16
        self.password = Secret()

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", Int(self.port), 1024, 65535)
        v.check_range("pool_size", self.pool_size, 1, 256)
        v.check("password", Bool(self.password), "must be set")


@fieldwise_init
struct AppConfig(Defaultable, Movable, Validatable):
    var name: String
    var public_url: String
    var db: DbConfig

    def __init__(out self):
        self.name = "billing-api"
        self.public_url = "https://example.com"
        self.db = DbConfig()

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)
        v.check_url("public_url", self.public_url)


def main() raises:
    var loader = Envo[AppConfig]()
    loader.with_toml('public_url = "example.com"\n[db]\nport = 80\npool_size = 1000\n')
    try:
        _ = loader^.build_validated()
    except e:
        print(e)
```

<!-- output -->
```text
Validation failed (4 errors):
  - public_url: must be a valid http(s) URL, got 'example.com'
  - db.port: must be in [1024, 65535], got 80
  - db.pool_size: must be in [1, 256], got 1000
  - db.password: must be set
```

All four problems arrive together, so one restart is enough to see them. Nested fields are reported by path, such as `db.port`.

`Validator` also has checks for length, one-of, email, prefix, suffix and float bounds. `v.check(field, condition, message)` covers anything else.

## After a one-call load

`load_config` and the `from_*` helpers return without validating. Call morph's `validate_or_raise` on the result.

```mojo
from morph.validate import validate_or_raise

from envo import Validatable, Validator, from_dotenv


@fieldwise_init
struct Config(Defaultable, Movable, Validatable):
    var workers: Int

    def __init__(out self):
        self.workers = 4

    def validate(self, mut v: Validator):
        v.check_range("workers", self.workers, 1, 64)


def main() raises:
    var cfg = from_dotenv[Config]("WORKERS=0")
    print("loaded:", cfg.workers)
    try:
        validate_or_raise(cfg)
    except e:
        print(e)
```

<!-- output -->
```text
loaded: 0
Validation failed (1 error):
  - workers: must be in [1, 64], got 0
```

## Two kinds of failure

A value that cannot be parsed (`WORKERS=many`) raises while its layer is applied, before validation runs. A value that parses but breaks a rule is reported by `build_validated`.

## Common mistakes

- Calling `build()` and expecting the rules to run. Only `build_validated()` runs them.
- Validating inside a layer. A later layer may still replace the value, which is why the check comes last.

Next: [5. Profiles](05-profiles.md).
