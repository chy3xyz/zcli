//! Help, usage, and diagnostic rendering.

const std = @import("std");
const command = @import("command.zig");
const Error = @import("error.zig");
const style = @import("style.zig");

const ParseError = Error.ParseError;
const Diagnostic = Error.Diagnostic;

fn write_spaces(writer: anytype, count: usize) !void {
    for (0..count) |_| {
        try writer.print(" ", .{});
    }
}

fn print_default_val(writer: anytype, comptime T: type, ptr: *const anyopaque) !void {
    if (T == bool) {
        const val: *const bool = @ptrCast(@alignCast(ptr));
        try writer.print("{s}", .{if (val.*) "true" else "false"});
    } else if (@typeInfo(T) == .int) {
        const val: *const T = @ptrCast(@alignCast(ptr));
        try writer.print("{d}", .{val.*});
    } else if (@typeInfo(T) == .float) {
        const val: *const T = @ptrCast(@alignCast(ptr));
        try writer.print("{d}", .{val.*});
    } else if (T == []const u8) {
        const val: *const []const u8 = @ptrCast(@alignCast(ptr));
        try writer.print("\"{s}\"", .{val.*});
    } else if (@typeInfo(T) == .@"enum") {
        const val: *const T = @ptrCast(@alignCast(ptr));
        try writer.print("{s}", .{@tagName(val.*)});
    } else if (@typeInfo(T) == .optional) {
        const child = @typeInfo(T).optional.child;
        const val: *const T = @ptrCast(@alignCast(ptr));
        if (val.*) |v| {
            // Zig 0.17.1 refuses implicit `*child` → `*const anyopaque` when
            // `child` is itself a pointer (e.g. `[]const u8`). Erase explicitly.
            const child_ptr: *const child = &v;
            try print_default_val(writer, child, @ptrCast(child_ptr));
        } else {
            try writer.print("null", .{});
        }
    } else {
        try writer.print("...", .{});
    }
}

pub fn print_help(writer: anytype, comptime Cmd: type) !void {
    const meta = comptime command.meta(Cmd);
    return print_help_styled(writer, Cmd, meta.name, style.detect_color());
}

/// Like `print_help`, but uses `display_name` in the title/usage line.
/// Useful for nested subcommands whose CLI token differs from the Zig type name.
pub fn print_help_named(writer: anytype, comptime Cmd: type, display_name: []const u8) !void {
    return print_help_styled(writer, Cmd, display_name, style.detect_color());
}

/// Like `print_help_named`, with explicit `Styles` (e.g. from `style.detect_color_from_environ`).
pub fn print_help_styled(writer: anytype, comptime Cmd: type, display_name: []const u8, s: style.Styles) !void {
    const info = @typeInfo(Cmd).@"struct";
    const meta = comptime command.meta(Cmd);

    if (meta.help.len > 0) {
        try writer.print("{s}{s}{s} - {s}\n\n", .{ s.bold, display_name, s.reset, meta.help });
    } else {
        try writer.print("{s}{s}{s}\n\n", .{ s.bold, display_name, s.reset });
    }

    try writer.print("Usage: {s}", .{display_name});

    var has_positionals = false;

    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime command.is_struct(field_type)) continue;
        const kind = comptime command.field_kind(Cmd, name, field_type);
        if (kind == .positional) {
            has_positionals = true;
        }
    }

    // Built-in -h/--help means options are always available in the usage line.
    try writer.print(" [options]", .{});

    inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
        if (comptime command.is_struct(field_type)) continue;
        const kind = comptime command.field_kind(Cmd, name, field_type);
        if (kind == .positional) {
            const is_opt = comptime @typeInfo(field_type) == .optional;
            const is_variadic = comptime field_type == []const []const u8;
            const has_default = attrs.default_value_ptr != null;
            if (!is_opt and !is_variadic and !has_default) {
                try writer.print(" <{s}>", .{name});
            } else if (is_variadic) {
                try writer.print(" [{s}...]", .{name});
            } else {
                try writer.print(" [{s}]", .{name});
            }
        }
    }

    if (meta.subcommands.len > 0) try writer.print(" <command>", .{});
    try writer.print("\n", .{});

    var max_width: usize = if (meta.version != null) 13 else 10; // "-V, --version" or "-h, --help"

    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime command.is_struct(field_type)) {
            if (name.len > max_width) max_width = name.len;
        } else {
            const kind = comptime command.field_kind(Cmd, name, field_type);
            if (kind == .positional) {
                if (name.len + 2 > max_width) max_width = name.len + 2;
            } else {
                var len = name.len + 2;
                if (comptime command.field_shortcut(Cmd, name)) |sc| {
                    len += sc.len + 4;
                }
                if (len > max_width) max_width = len;
            }
        }
    }

    const padding = 4;

    if (meta.subcommands.len > 0) {
        try writer.print("\nCommands:\n", .{});
        inline for (info.field_names, info.field_types) |name, field_type| {
            if (comptime command.is_struct(field_type)) {
                const sub_help = comptime command.cmd_help(field_type);
                const parent_sub_help = comptime command.field_help(Cmd, name);
                const help_str = if (parent_sub_help.len > 0) parent_sub_help else sub_help;
                const spaces = max_width + padding - name.len;
                try writer.print("   {s}", .{name});
                try write_spaces(writer, spaces);
                try writer.print("{s}\n", .{help_str});
            }
        }
    }

    if (has_positionals) {
        try writer.print("\nPositional Arguments:\n", .{});
        inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
            if (comptime command.is_struct(field_type)) continue;
            const kind = comptime command.field_kind(Cmd, name, field_type);
            if (kind == .positional) {
                const help_str = comptime command.field_help(Cmd, name);
                const spaces = max_width + padding - name.len;
                try writer.print("   {s}", .{name});
                try write_spaces(writer, spaces);
                try writer.print("{s}", .{help_str});
                if (attrs.default_value_ptr == null and @typeInfo(field_type) != .optional and field_type != []const []const u8) {
                    try writer.print(" (required)", .{});
                }
                try writer.print("\n", .{});
            }
        }
    }

    try writer.print("\nFlags:\n", .{});
    inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
        if (comptime command.is_struct(field_type)) continue;
        const kind = comptime command.field_kind(Cmd, name, field_type);
        if (kind == .flag) {
            const shortcut = comptime command.field_shortcut(Cmd, name);
            const help_str = comptime command.field_help(Cmd, name);

            var len = name.len + 2;
            if (shortcut) |sc| len += sc.len + 4;

            const spaces = max_width + padding - len;

            try writer.print("   ", .{});
            if (shortcut) |sc| {
                try writer.print("-{s}, ", .{sc});
            }
            try writer.print("--{s}", .{name});
            try write_spaces(writer, spaces);
            try writer.print("{s}", .{help_str});

            if (attrs.default_value_ptr) |ptr| {
                try writer.print(" [default: ", .{});
                try print_default_val(writer, field_type, ptr);
                try writer.print("]", .{});
            }
            if (comptime command.field_env(Cmd, name)) |env_key| {
                try writer.print(" [env: {s}]", .{env_key});
            }
            try writer.print("\n", .{});
        }
    }

    const help_len = 10;
    const spaces = max_width + padding - help_len;
    try writer.print("   -h, --help", .{});
    try write_spaces(writer, spaces);
    try writer.print("Print help information\n", .{});

    if (meta.version != null) {
        const ver_len = 13;
        const ver_spaces = max_width + padding - ver_len;
        try writer.print("   -V, --version", .{});
        try write_spaces(writer, ver_spaces);
        try writer.print("Print version information\n", .{});
    }
}

pub fn print_version(writer: anytype, comptime Cmd: type) !void {
    const meta = comptime command.meta(Cmd);
    if (meta.version) |v| {
        try writer.print("{s} {s}\n", .{ meta.name, v });
    } else {
        try writer.print("{s}\n", .{meta.name});
    }
}

pub fn print_usage(writer: anytype, comptime Cmd: type) !void {
    const info = @typeInfo(Cmd).@"struct";
    const meta = command.meta(Cmd);
    try writer.print("Usage: {s}", .{meta.name});
    var has_subcommands = false;
    inline for (info.field_names, info.field_types) |_, field_type| {
        if (comptime command.is_struct(field_type)) has_subcommands = true;
    }
    // Built-in -h/--help means options are always available.
    try writer.print(" [options]", .{});
    inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
        if (comptime command.is_struct(field_type)) continue;
        if (comptime command.field_kind(Cmd, name, field_type) != .positional) continue;
        const is_opt = comptime @typeInfo(field_type) == .optional;
        const is_variadic = comptime field_type == []const []const u8;
        const has_default = attrs.default_value_ptr != null;
        if (!is_opt and !is_variadic and !has_default) {
            try writer.print(" <{s}>", .{name});
        } else if (is_variadic) {
            try writer.print(" [{s}...]", .{name});
        } else {
            try writer.print(" [{s}]", .{name});
        }
    }
    if (has_subcommands) try writer.print(" <command>", .{});
    try writer.print("\n", .{});
}

fn print_subcommand_help(writer: anytype, comptime Cmd: type, sub_name: []const u8) !bool {
    const info = @typeInfo(Cmd).@"struct";
    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime command.is_struct(field_type)) {
            if (std.mem.eql(u8, name, sub_name)) {
                try print_help_named(writer, field_type, name);
                return true;
            }
            if (try print_subcommand_help(writer, field_type, sub_name)) return true;
        }
    }
    return false;
}

/// Print help for the command that requested it.
/// When `diag.flag` holds a subcommand token (set by the parser on nested
/// `--help`/`-h`), prints that subcommand's help using the CLI field name.
pub fn print_requested_help(writer: anytype, comptime Cmd: type, diag: Diagnostic) !void {
    if (diag.err == error.HelpRequested) {
        if (diag.flag) |sub_name| {
            if (try print_subcommand_help(writer, Cmd, sub_name)) return;
        }
    }
    try print_help(writer, Cmd);
}

pub fn print_diagnostic(writer: anytype, diag: Diagnostic) !void {
    return print_diagnostic_styled(writer, diag, style.detect_color());
}

/// Like `print_diagnostic`, with explicit `Styles` (e.g. from `style.detect_color_from_environ`).
pub fn print_diagnostic_styled(writer: anytype, diag: Diagnostic, s: style.Styles) !void {
    try writer.print("{s}error{s}: {s}\n", .{ s.red, s.reset, @errorName(diag.err) });
    if (diag.flag) |name| {
        const label_is_arg = diag.err == error.MissingPositionalArg or diag.err == error.TooManyPositionalArgs;
        if (diag.err == error.HelpRequested) {
            try writer.print("  command: {s}\n", .{name});
        } else if (label_is_arg) {
            try writer.print("  arg: {s}\n", .{name});
        } else if (name.len == 1) {
            try writer.print("  flag: -{s}\n", .{name});
        } else {
            try writer.print("  flag: --{s}\n", .{name});
        }
    }
    if (diag.expected) |text| {
        try writer.print("  expected: {s}\n", .{text});
    }
    if (diag.got) |text| {
        try writer.print("  got: {s}\n", .{text});
    }
}

fn collect_help(comptime Cmd: type) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    errdefer aw.deinit();
    try print_help(&aw.writer, Cmd);
    return try aw.toOwnedSlice();
}

test "print_help outputs command name" {
    const Cmd = struct {
        pub const zcli_name = "demo";
        verbose: bool = false,
    };
    const text = try collect_help(Cmd);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "demo") != null);
    try std.testing.expect(text.len > 0);
}

test "print_help renders shortcut" {
    const Cmd = struct {
        verbose: bool = false,
        pub const zcli_options = .{
            .verbose = .{ .shortcut = "v" },
        };
    };
    const text = try collect_help(Cmd);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "-v, --verbose") != null);
}

test "print_help renders subcommand help and defaults" {
    const SubCmd = struct {
        pub const zcli_help = "Perform action";
        now: bool = true,
    };
    const RootCmd = struct {
        pub const zcli_name = "Root";
        pub const zcli_help = "Root CLI tool";
        sub: SubCmd,
    };
    const text = try collect_help(RootCmd);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Root CLI tool") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Perform action") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Root") != null);
}

test "print_help renders optional string default (issue #2)" {
    // Regression: Zig 0.17.1 rejects `*[]const u8` → `*const anyopaque` without
    // an explicit @ptrCast when unwrapping optional string defaults.
    const Cmd = struct {
        pub const zcli_name = "tool";
        name: ?[]const u8 = "hi",
        pub const zcli_options = .{
            .name = .{ .kind = .flag, .help = "Optional name" },
        };
    };
    const text = try collect_help(Cmd);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "--name") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "\"hi\"") != null);
}

test "print_requested_help with optional string default (issue #2)" {
    const RunCmd = struct {
        pub const zcli_help = "Run it";
        name: ?[]const u8 = "hi",
        pub const zcli_options = .{
            .name = .{ .kind = .flag },
        };
    };
    const Root = struct {
        pub const zcli_name = "demo";
        run: RunCmd,
    };
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try print_requested_help(&aw.writer, Root, .{
        .err = error.HelpRequested,
        .flag = "run",
        .got = "--help",
    });
    const text = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, text, "Usage: run") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "\"hi\"") != null);
}

test "print_usage includes options and command" {
    const SubCmd = struct { now: bool = false };
    const RootCmd = struct {
        pub const zcli_name = "tool";
        sub: SubCmd,
    };
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try print_usage(&aw.writer, RootCmd);
    const text = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, text, "Usage: tool [options] <command>") != null);
}

test "print_usage includes positionals" {
    const Cmd = struct {
        pub const zcli_name = "tool";
        script: []const u8,
    };
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try print_usage(&aw.writer, Cmd);
    const text = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, text, "Usage: tool [options] <script>") != null);
}

test "print_requested_help routes nested --help to subcommand" {
    const RunCmd = struct {
        pub const zcli_help = "Run your workflow";
        script: []const u8 = "",
    };
    const Root = struct {
        pub const zcli_name = "demo";
        run: RunCmd,
    };
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try print_requested_help(&aw.writer, Root, .{
        .err = error.HelpRequested,
        .flag = "run",
        .got = "--help",
    });
    const text = aw.writer.buffered();
    // Title may wrap the name in ANSI; match fragments that stay contiguous.
    try std.testing.expect(std.mem.indexOf(u8, text, "Run your workflow") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Usage: run") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "script") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "demo") == null);
}

test "print_help_styled honors explicit plain styles" {
    const Cmd = struct {
        pub const zcli_name = "demo";
        verbose: bool = false,
    };
    const plain: style.Styles = .{
        .reset = "",
        .bold = "",
        .dim = "",
        .red = "",
        .green = "",
        .yellow = "",
        .blue = "",
        .cyan = "",
    };
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try print_help_styled(&aw.writer, Cmd, "demo", plain);
    const text = aw.writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, text, "\x1b[") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "demo") != null);
}

test "print_diagnostic labels positionals and short flags" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try print_diagnostic(&aw.writer, .{
        .err = error.MissingPositionalArg,
        .flag = "script",
        .expected = "script",
    });
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), "arg: script") != null);

    aw.writer.end = 0;
    try print_diagnostic(&aw.writer, .{
        .err = error.UnknownFlag,
        .flag = "x",
        .got = "-x",
    });
    try std.testing.expect(std.mem.indexOf(u8, aw.writer.buffered(), "flag: -x") != null);
}
