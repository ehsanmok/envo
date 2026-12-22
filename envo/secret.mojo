"""Redacted secret values for safe configuration logging and Docker/K8s mounts.

`Secret` wraps sensitive strings (API keys, database passwords, signing tokens)
so printing or formatting a config struct always writes `[REDACTED]` instead of
leaking credentials into logs or error output. Access the raw value explicitly
with `.expose()`.

`Secret` implements:
- `EnvValue`: works with `getenv_as[Secret]`, `from_env`, and `Envo[T]`.
- `MorphSerialize` and `MorphDeserialize`: decodes directly from TOML, YAML,
  JSON, MessagePack, and CBOR files via `morph v1.0`.
- `Secret.from_file(path)`: loads mounted secret files such as
  `/run/secrets/db_password`, trimming a single trailing newline (`\\n`/`\\r\\n`).

Example:

```mojo
from envo import Secret

var token = Secret("sk-live-12345")
print(token)           # [REDACTED]
print(token.expose())  # sk-live-12345
```
"""

from morph.format import read_file_text
from morph.serde import Decoder, Encoder, MorphDeserialize, MorphSerialize

from envo.env import EnvValue


struct Secret(
    Boolable,
    Copyable,
    Defaultable,
    EnvValue,
    Equatable,
    MorphDeserialize,
    MorphSerialize,
    Movable,
    Writable,
):
    """A sensitive string value that redacts itself when formatted.

    Printing a `Secret` or any struct containing a `Secret` emits
    `"[REDACTED]"`. Call `.expose()` to obtain the underlying string.
    """

    var _value: String

    def __init__(out self):
        """Initialize an empty `Secret`."""
        self._value = String("")

    def __init__(out self, value: String):
        """Wrap a sensitive string in a `Secret`.

        Args:
            value: The secret string to protect.
        """
        self._value = value

    def __init__(out self, value: StringLiteral):
        """Wrap a string literal in a `Secret`.

        Args:
            value: The secret string literal to protect.
        """
        self._value = String(value)

    @staticmethod
    def from_file(path: String) raises -> Self:
        """Read a secret from a file (e.g., `/run/secrets/db_password`).

        Trims a single trailing `\\n` or `\\r\\n` commonly appended by secret
        mount generators while preserving interior whitespace and newlines.

        Args:
            path: Filesystem path to the secret file.

        Returns:
            A `Secret` holding the file contents.

        Raises:
            Error: If the file cannot be read.
        """
        var content = read_file_text(path)
        var b = content.as_bytes()
        var n = len(b)
        if n > 0 and b[n - 1] == 0x0A:  # '\n'
            n -= 1
            if n > 0 and b[n - 1] == 0x0D:  # '\r'
                n -= 1
        var trimmed = String(
            unsafe_from_utf8=Span(unsafe_ptr=b.unsafe_ptr(), length=n)
        )
        return Self(trimmed)

    def expose(self) -> String:
        """Return the underlying secret string explicitly.

        Returns:
            The raw secret value.
        """
        return self._value

    def is_empty(self) -> Bool:
        """Return `True` if the secret is empty."""
        return self._value.byte_length() == 0

    def byte_length(self) -> Int:
        """Return the UTF-8 byte length of the underlying secret."""
        return self._value.byte_length()

    def __bool__(self) -> Bool:
        """Return `True` if the secret is non-empty."""
        return not self.is_empty()

    def __eq__(self, other: Self) -> Bool:
        """Constant-time-style full-length comparison of two `Secret` values."""
        var a = self._value.as_bytes()
        var b = other._value.as_bytes()
        if len(a) != len(b):
            return False
        var diff: UInt8 = 0
        for i in range(len(a)):
            diff |= a[i] ^ b[i]
        return diff == 0

    def __ne__(self, other: Self) -> Bool:
        return not (self == other)

    def write_to[W: Writer](self, mut writer: W):
        """Write `"[REDACTED]"` to `writer` without leaking the secret."""
        writer.write("[REDACTED]")

    @staticmethod
    def from_env_str(raw: String) raises -> Self:
        """Parse a `Secret` from an environment variable string."""
        return Self(raw)

    def morph_serialize[E: Encoder](self, mut enc: E) raises:
        """Serialize the secret value for `morph` encoders (redacted)."""
        enc.encode_str(String("[REDACTED]").as_bytes())

    @staticmethod
    def morph_deserialize[D: Decoder](mut dec: D) raises -> Self:
        """Deserialize a `Secret` from any `morph` format (TOML/YAML/JSON)."""
        return Self(dec.decode_str())
