//! ANSI style constants with NO_COLOR support.

const std = @import("std");
const builtin = @import("builtin");

pub const Styles = struct {
    reset: []const u8,
    bold: []const u8,
    dim: []const u8,
    red: []const u8,
    green: []const u8,
    yellow: []const u8,
    blue: []const u8,
    cyan: []const u8,
};

const plain_styles: Styles = .{
    .reset = "",
    .bold = "",
    .dim = "",
    .red = "",
    .green = "",
    .yellow = "",
    .blue = "",
    .cyan = "",
};

const ansi_styles: Styles = .{
    .reset = "\x1b[0m",
    .bold = "\x1b[1m",
    .dim = "\x1b[2m",
    .red = "\x1b[31m",
    .green = "\x1b[32m",
    .yellow = "\x1b[33m",
    .blue = "\x1b[34m",
    .cyan = "\x1b[36m",
};

/// Returns ANSI styles, or empty strings when color is disabled.
///
/// Color is disabled when `NO_COLOR` is set to a non-empty value
/// (see https://no-color.org/), or on WASI.
///
/// Without libc, prefer `detect_color_from_environ` and pass
/// `init.minimal.environ` / `init.environ_map` from `std.process.Init`.
pub fn detect_color() Styles {
    if (no_color_requested()) return plain_styles;
    return ansi_styles;
}

/// Like `detect_color`, but reads `NO_COLOR` from a process environ block
/// (works without linking libc).
pub fn detect_color_from_environ(environ: std.process.Environ) Styles {
    if (builtin.os.tag == .wasi) return plain_styles;
    if (std.process.Environ.containsUnemptyConstant(environ, "NO_COLOR")) return plain_styles;
    return ansi_styles;
}

fn no_color_requested() bool {
    if (builtin.os.tag == .wasi) return true;
    if (!builtin.link_libc) return false;
    const value = std.c.getenv("NO_COLOR") orelse return false;
    return std.mem.len(value) > 0;
}

test "detect_color returns styles" {
    const s = detect_color();
    if (no_color_requested()) {
        try std.testing.expectEqualStrings("", s.reset);
        try std.testing.expectEqualStrings("", s.bold);
    } else {
        try std.testing.expectEqualStrings("\x1b[0m", s.reset);
        try std.testing.expectEqualStrings("\x1b[1m", s.bold);
    }
}

test "detect_color_from_environ honors NO_COLOR" {
    if (builtin.os.tag == .wasi) return;
    if (!builtin.link_libc) return;

    const c_environ = std.c.environ;
    var env_count: usize = 0;
    while (c_environ[env_count] != null) : (env_count += 1) {}
    const environ: std.process.Environ = .{ .block = .{ .slice = c_environ[0..env_count :null] } };

    const s = detect_color_from_environ(environ);
    if (std.process.Environ.containsUnemptyConstant(environ, "NO_COLOR")) {
        try std.testing.expectEqualStrings("", s.reset);
    } else {
        try std.testing.expectEqualStrings("\x1b[0m", s.reset);
    }
}
