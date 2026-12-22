"""Typed environment variables, `.env` loading, redacted secrets, and layered config for Mojo 1.3+.

`envo` composes `morph v1.0`'s compile-time reflection, TOML/YAML/JSON parsers,
and recursive validator with dedicated process-environment ergonomics:

- **Typed environment readers** (`envo.env`): `getenv`, `getenv_raw`,
  `getenv_or`, `require_env`, `has_env`, `setenv`, `unsetenv`, `environ`,
  `EnvValue` (retroactively extended onto `String`, `Bool`, all `SIMD` scalar
  and vector widths, `Optional[T]`, `List[T]`), `getenv_as`, `getenv_as_or`,
  `require_env_as`, and the `ScopedEnv` context manager for isolated tests.
- **Redacted secrets** (`envo.secret`): `Secret` always formats as `[REDACTED]`
  while exposing `.expose()` and `Secret.from_file(path)`, plus automatic
  `*_FILE` Docker/Kubernetes secret resolution in env layers.
- **Full `.env` support** (`envo.dotenv`): `parse_dotenv`, `parse_dotenv_file`,
  `load_dotenv`, `load_dotenv_chain`, `to_dotenv`, and `to_dotenv_file` with
  BOM, `export`, multiline quotes, and `${VAR:-default}` / `${VAR:?err}`
  interpolation.
- **Layered typed config** (`envo.loader`): one-shot `load_config[T]`,
  `from_env[T]`, `from_dotenv[T]`, and the fluent `Envo[T]` builder overlaying
  defaults, TOML/YAML/JSON files, environment profiles, `.env` chains, OS env
  vars, CLI flags (`--nested.field`, `--no-flag`, `-vf`), and recursive
  `Validatable` checks.
- **Compile-time introspection** (`envo.introspect`): `describe_env[T]`,
  `env_template[T]` (`.env.example` generator), and `env_help[T]`.

## Quick Start

```mojo
from envo import Envo, Secret, Validatable, Validator, load_config

@fieldwise_init
struct ServerConfig(Defaultable, Movable, Validatable):
    var host: String
    var port: UInt16
    var debug: Bool
    var api_key: Secret

    def __init__(out self):
        self.host = "localhost"
        self.port = 8080
        self.debug = False
        self.api_key = Secret()

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", Int(self.port), 1, 65535)

var loader = Envo[ServerConfig]()
loader.with_profile("config.toml", profile_env="APP_ENV", base_required=False)
loader.with_dotenv_file(".env", required=False)
loader.with_env[prefix="APP_"]()
var cfg = loader^.build_validated()
```

For guides and API reference see <https://ehsanmok.github.io/envo>.
"""

from morph.reflect import Morphable
from morph.validate import Validatable, ValidationError, Validator

from envo.dotenv import (
    load_dotenv,
    load_dotenv_chain,
    parse_dotenv,
    parse_dotenv_file,
    to_dotenv,
    to_dotenv_file,
)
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
from envo.introspect import (
    EnvFieldSpec,
    describe_env,
    env_help,
    env_template,
)
from envo.loader import (
    Envo,
    apply_cli_args,
    from_dotenv,
    from_dotenv_file,
    from_env,
    from_env_dict,
    load_config,
)
from envo.secret import Secret
