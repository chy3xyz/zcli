//! Shell completion script generator (bash, zsh, fish).

const std = @import("std");
const command = @import("command.zig");

pub const Shell = enum {
    bash,
    zsh,
    fish,
};

pub fn print_completion(writer: anytype, comptime Cmd: type, shell: Shell) !void {
    return switch (shell) {
        .bash => print_bash(writer, Cmd),
        .zsh => print_zsh(writer, Cmd),
        .fish => print_fish(writer, Cmd),
    };
}

fn print_bash(writer: anytype, comptime Cmd: type) !void {
    const m = comptime command.meta(Cmd);
    try writer.print("_{s}_completions() {{\n", .{m.name});
    try writer.print("  local cur=\"${{COMP_WORDS[COMP_CWORD]}}\"\n", .{});
    try writer.print("  local words=\"--help -h", .{});
    if (m.version != null) try writer.print(" --version -V", .{});
    inline for (m.args) |arg| {
        if (arg.kind == .flag) {
            try writer.print(" --{s}", .{arg.name});
            if (arg.shortcut) |sc| try writer.print(" -{s}", .{sc});
        }
    }
    inline for (m.subcommands) |sub| {
        try writer.print(" {s}", .{sub.name});
    }
    try writer.print("\"\n", .{});
    try writer.print("  COMPREPLY=( $(compgen -W \"$words\" -- \"$cur\") )\n", .{});
    try writer.print("}}\n", .{});
    try writer.print("complete -F _{s}_completions {s}\n", .{ m.name, m.name });
}

fn print_zsh(writer: anytype, comptime Cmd: type) !void {
    const m = comptime command.meta(Cmd);
    try writer.print("#compdef {s}\n\n", .{m.name});
    try writer.print("_{s}() {{\n", .{m.name});
    try writer.print("  local -a opts\n", .{});
    try writer.print("  opts=(\n", .{});
    try writer.print("    '-h[Print help information]'\n", .{});
    try writer.print("    '--help[Print help information]'\n", .{});
    if (m.version != null) {
        try writer.print("    '-V[Print version]'\n", .{});
        try writer.print("    '--version[Print version]'\n", .{});
    }
    inline for (m.args) |arg| {
        if (arg.kind == .flag) {
            try writer.print("    '--{s}[{s}]'\n", .{ arg.name, arg.help });
            if (arg.shortcut) |sc| {
                try writer.print("    '-{s}[{s}]'\n", .{ sc, arg.help });
            }
        }
    }
    inline for (m.subcommands) |sub| {
        try writer.print("    '{s}:{s}'\n", .{ sub.name, sub.help });
    }
    try writer.print("  )\n", .{});
    try writer.print("  _describe 'command' opts\n", .{});
    try writer.print("}}\n", .{});
    try writer.print("compdef _{s} {s}\n", .{ m.name, m.name });
}

fn print_fish(writer: anytype, comptime Cmd: type) !void {
    const m = comptime command.meta(Cmd);
    try writer.print("complete -c {s} -s h -l help -d 'Print help information'\n", .{m.name});
    if (m.version != null) {
        try writer.print("complete -c {s} -s V -l version -d 'Print version'\n", .{m.name});
    }
    inline for (m.args) |arg| {
        if (arg.kind == .flag) {
            try writer.print("complete -c {s}", .{m.name});
            if (arg.shortcut) |sc| try writer.print(" -s {s}", .{sc});
            try writer.print(" -l {s} -d '{s}'\n", .{ arg.name, arg.help });
        }
    }
    inline for (m.subcommands) |sub| {
        try writer.print("complete -c {s} -f -a '{s}' -d '{s}'\n", .{ m.name, sub.name, sub.help });
    }
}

test "print_completion generates bash, zsh, and fish scripts" {
    const RunCmd = struct {
        pub const zcli_help = "Run workflow";
        script: []const u8 = "",
    };
    const Root = struct {
        pub const zcli_name = "demo";
        pub const zcli_version = "1.0.0";
        verbose: bool = false,
        run: RunCmd,
        pub const zcli_options = .{
            .verbose = .{ .shortcut = "v", .help = "Verbose output" },
        };
    };

    inline for ([_]Shell{ .bash, .zsh, .fish }) |sh| {
        var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer aw.deinit();
        try print_completion(&aw.writer, Root, sh);
        const out = aw.writer.buffered();
        try std.testing.expect(std.mem.indexOf(u8, out, "demo") != null);
        try std.testing.expect(std.mem.indexOf(u8, out, "verbose") != null);
        try std.testing.expect(std.mem.indexOf(u8, out, "version") != null);
        try std.testing.expect(std.mem.indexOf(u8, out, "run") != null);
    }
}
