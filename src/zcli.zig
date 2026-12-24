//! zcli - A comptime-driven, type-safe CLI framework for Zig.

const std = @import("std");

pub const ParseError = @import("error.zig").ParseError;
pub const Diagnostic = @import("error.zig").Diagnostic;
pub const style = @import("style.zig");
pub const command = @import("command.zig");
pub const parser = @import("parser.zig");
pub const help = @import("help.zig");
pub const completion = @import("completion.zig");

pub const Shell = completion.Shell;
pub const detect_color = style.detect_color;
pub const detect_color_from_environ = style.detect_color_from_environ;

test {
    // Pull submodule tests into `zig test` / `zig build test`.
    std.testing.refAllDecls(@This());
    _ = @import("parser.zig");
    _ = @import("help.zig");
    _ = @import("command.zig");
    _ = @import("error.zig");
    _ = @import("style.zig");
    _ = @import("completion.zig");
}

test "execute dispatches subcommand handlers and ignores parent flags" {
    const RunCmd = struct {
        script: []const u8,
    };
    const Root = struct {
        verbose: bool = false,
        run: RunCmd,
    };
    const State = struct {
        var called: bool = false;
    };
    State.called = false;

    const parsed = try parse(Root, &.{ "--verbose", "run", "deploy.sh" }, std.testing.allocator);
    defer free(Root, &parsed, std.testing.allocator);

    try execute(Root, parsed, .{
        .run = struct {
            fn handle(run: RunCmd) !void {
                try std.testing.expectEqualStrings("deploy.sh", run.script);
                State.called = true;
            }
        }.handle,
    });
    try std.testing.expect(State.called);
}

pub fn parse(comptime Cmd: type, args: []const []const u8, allocator: std.mem.Allocator) ParseError!command.Result(Cmd) {
    return parser.parse(Cmd, args, allocator);
}

/// Like `parse`, but fills `diag` with flag/expected/got details on failure.
/// `diag` pointers borrow from `args` for the lifetime of the caller's argv.
pub fn parse_with_diag(
    comptime Cmd: type,
    args: []const []const u8,
    allocator: std.mem.Allocator,
    diag: *Diagnostic,
) ParseError!command.Result(Cmd) {
    return parser.parse_with_diag(Cmd, args, allocator, diag);
}

/// Like `parse_with_diag`, also applying `.env` fallbacks from `env_map`
/// for flags not supplied in `args`.
pub fn parse_with_environ(
    comptime Cmd: type,
    args: []const []const u8,
    allocator: std.mem.Allocator,
    diag: ?*Diagnostic,
    env_map: *const std.process.Environ.Map,
) ParseError!command.Result(Cmd) {
    return parser.parse_with_environ(Cmd, args, allocator, diag, env_map);
}

pub fn free(comptime Cmd: type, value: *const command.Result(Cmd), allocator: std.mem.Allocator) void {
    parser.free(Cmd, value, allocator);
}

pub fn print_help(writer: anytype, comptime Cmd: type) !void {
    return help.print_help(writer, Cmd);
}

pub fn print_help_styled(writer: anytype, comptime Cmd: type, display_name: []const u8, s: style.Styles) !void {
    return help.print_help_styled(writer, Cmd, display_name, s);
}

/// Print help for the command that raised `error.HelpRequested`.
/// Nested `--help`/`-h` fills `diag.flag` with the subcommand token.
pub fn print_requested_help(writer: anytype, comptime Cmd: type, diag: Diagnostic) !void {
    return help.print_requested_help(writer, Cmd, diag);
}

pub fn print_usage(writer: anytype, comptime Cmd: type) !void {
    return help.print_usage(writer, Cmd);
}

pub fn print_version(writer: anytype, comptime Cmd: type) !void {
    return help.print_version(writer, Cmd);
}

pub fn print_completion(writer: anytype, comptime Cmd: type, shell: Shell) !void {
    return completion.print_completion(writer, Cmd, shell);
}

pub fn print_diagnostic(writer: anytype, diag: Diagnostic) !void {
    return help.print_diagnostic(writer, diag);
}

pub fn print_diagnostic_styled(writer: anytype, diag: Diagnostic, s: style.Styles) !void {
    return help.print_diagnostic_styled(writer, diag, s);
}

/// Dispatch a parsed parent command to handler functions.
/// `handlers` must be a struct with one field per subcommand, where each
/// field is a function accepting the subcommand result type.
/// Parent flags remain on `parsed.value` for the caller to read.
pub fn execute(comptime Cmd: type, parsed: anytype, handlers: anytype) !void {
    if (command.Result(Cmd) == Cmd) {
        @compileError("execute() is only for parent commands with subcommands");
    }
    // `active` is SubcommandEnum(Cmd) — flags/positionals are not tags.
    switch (parsed.active) {
        inline else => |tag| {
            const field_name = @tagName(tag);
            const handler = @field(handlers, field_name);
            try handler(@field(parsed.value, field_name));
        },
    }
}
