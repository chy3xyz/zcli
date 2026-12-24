# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

## [0.4.0] - 2026-12-24

### Added

- Multi-level nested subcommands (depth > 1) via `command.ResultValue(Cmd)` and recursive `print_requested_help`.
- Typed positional arguments (`u16`, `enum`, etc. when `.kind = .positional`), plus honoring defaults on omitted positional args.
- Built-in `--version` / `-V` (`pub const zcli_version = "..."`, `error.VersionRequested`, `zcli.print_version`).
- Environment variable fallback for flags (`.env = "APP_PORT"`, `zcli.parse_with_environ`, `[env: ...]` in help).
- Shell completion script generator (`zcli.print_completion` for `.bash`, `.zsh`, `.fish`).

## [0.3.5] - 2026-12-24

### Fixed

- Free parent/leaf owned slice flags when parse fails after flush (nested `--help`, missing positionals).
- `print_default_val` for optional string defaults on Zig 0.17.1 (`*[]const u8` → `*const anyopaque` via `@ptrCast`; #2).

### Added

- Kebab-case long flag matching (`dry_run` accepts `--dry-run` and `--dry_run`).
- `UnknownFlag` spelling suggestions (`diag.expected` filled when Levenshtein distance ≤ 2).
- `command.subcommand_expected` / richer `UnknownCommand` `expected` (`run|version`).
- `style.detect_color_from_environ` + `print_help_styled` / `print_diagnostic_styled` for `NO_COLOR` without libc.

### Changed

- Ignore `examples/demo/*.txt` smoke artifacts in `.gitignore`.
- CI: pin `macos-15` to avoid `macos-latest` runner queue cancellations.

## [0.3.4] - 2026-12-03

### Added

- `SubcommandEnum(Cmd)` — `Result.active` only lists nested command fields (safe `switch`).
- `error.MissingFlag` for required non-optional flags without defaults.
- Parent-level repeatable slice flags are collected and freed correctly.
- Compile error when nested subcommands exceed depth 1.
- Diagnostic labels distinguish `arg:` vs `--flag` / `-x`; enum `expected` lists tags.
- `print_usage` includes positional placeholders.
- `print_requested_help` — nested `run --help` prints the subcommand help (CLI field name).

### Changed

- CI: keep matrix jobs from canceling each other mid-queue; add `zig fmt --check`.
- Demo / README use `print_requested_help` for `HelpRequested`.

## [0.3.3] - 2026-12-02

### Added

- `parse_with_diag` fills `Diagnostic` (`flag` / `expected` / `got`) on parse failures.
- CI matrix includes `macos-latest`.
- Tests for `--` terminator, diagnostic details, and >64 flags (duplicate detection beyond `u64` masks).

### Changed

- Parser shares long/short flag handling; duplicate tracking uses a per-field `seen` array (no 64-flag limit).

## [0.3.2] - 2026-12-02

### Fixed

- Wire submodule tests into `zig test` / CI (was reporting `All 0 tests passed` while ~20 tests never ran).
- Correct leaf-command test assertions; `free` no longer instantiates `meta` for non-struct `FieldEnum` tags.
- `meta()` uses `comptime var` accumulators so Zig 0.17.1 accepts command reflection.
- Demo: add parent `--verbose` / `-v` and forward `b.args` so `zig build run -- …` works.
- Implement `NO_COLOR` in `style.detect_color()`.
- Help titles: strip module prefix / honor `zcli_name`; usage always documents built-in `[options]`.

### Added

- CI asserts a non-empty test suite and smokes the demo CLI.
- Release workflow checks tag ↔ `build.zig.zon` version and prints the package hash.
- Ignore `dist/` and `codedb.snapshot`.

## [0.3.1] - 2026-12-02

### Changed

- Verified compatibility with Zig **0.17.1** (bug-fix release; no API changes required).
- Pin toolchain via repo-root `.zig-version` and `minimum_zig_version = "0.17.1"` in `build.zig.zon`.

### Added

- Ship `zcli-vX.Y.Z.tar.gz` as a GitHub Release asset (`git archive`) so consumers can pin a plain HTTPS URL instead of `git+https` (see [#1](https://github.com/chy3xyz/zcli/issues/1)).
- CI + Release workflows; `scripts/package-source.sh` for local tarball builds.
- README documents the release-asset install path and upstream Zig `HttpConnectionClosing` / proxy limitations.

## [0.3.0] - 2026-10-04

### Added

- `zcli_help` declaration for command-level help descriptions.
- Built-in `--help` / `-h` handling via `error.HelpRequested`.
- Combined boolean short flags (e.g. `-vf` sets both `-v` and `-f`).
- Inline assignment for short flags (`-n=script.sh`).
- Parent/global flags placed before subcommands (`myapp --verbose run -n file`).
- Slice flags via `.kind = .flag` for `[]const []const u8` fields (`--include a --include b`).
- Duplicate flag detection (`error.DuplicateFlag`).

### Changed

- Verified compatibility with the stable Zig 0.17.0 release.

## [0.2.0] - 2026-06-14

### Added

- `zcli_options` declaration for per-field help text and single-character shortcuts.
- Shortcut parsing in the argument parser (`-v` maps to `--verbose`).
- Help renderer displays shortcuts when configured.

## [0.1.0] - 2026-06-14

### Added

- Comptime-driven CLI definition via plain Zig structs.
- Type-safe flag parsing for `bool`, integers, floats, `[]const u8`, `enum`, and optional variants.
- Positional argument support: required, optional, and variadic.
- Nested struct subcommands with compile-time dispatch.
- Pure parser that returns narrow errors instead of calling `std.process.exit`.
- Help, usage, and diagnostic rendering.
- Comprehensive test suite using `std.testing.allocator`.
- Working demo CLI under `examples/demo/`.
- Open source documentation: README, LICENSE, CONTRIBUTING, CODE_OF_CONDUCT.
