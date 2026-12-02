# Contributing to zcli

Thank you for your interest in improving zcli.

## Toolchain

Use **Zig 0.17.1** (pinned in `.zig-version`, mirrored by `minimum_zig_version` in `build.zig.zon`).

```sh
zig version   # expect 0.17.1
```

## How to Contribute

1. Open an issue to discuss large changes before writing code.
2. Fork the repository and create a feature branch.
3. Follow the existing code style:
   - `snake_case` functions
   - `TitleCase` types
   - 4-space indentation
4. Add tests for new behavior (tests live next to the code under `src/`).
5. Ensure the suite is non-empty and green:

```sh
zig test src/zcli.zig   # prints "All N tests passed" with N > 0
zig build test
( cd examples/demo && zig build && zig build run -- --help )
```

6. Submit a pull request with a clear description.

## Packaging a release asset locally

```sh
./scripts/package-source.sh HEAD dist
zig fetch --debug-hash dist/zcli-v*.tar.gz
```

## Code of Conduct

Be respectful and constructive. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
