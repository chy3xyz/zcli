//! Pure argument parser. No IO, no exit.

const std = @import("std");
const Error = @import("error.zig");
const command = @import("command.zig");

const ParseError = Error.ParseError;
const Diagnostic = Error.Diagnostic;
const Allocator = std.mem.Allocator;

fn is_bool_flag(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .bool => true,
        .optional => |info| info.child == bool,
        else => false,
    };
}

fn expected_for(comptime T: type) []const u8 {
    return switch (@typeInfo(T)) {
        .bool => "true|false",
        .int => "integer",
        .float => "number",
        .@"enum" => |info| comptime blk: {
            var joined: []const u8 = "";
            for (info.field_names, 0..) |name, i| {
                if (i > 0) joined = joined ++ "|";
                joined = joined ++ name;
            }
            break :blk joined;
        },
        .optional => |info| expected_for(info.child),
        .pointer => "string",
        else => @typeName(T),
    };
}

fn parse_flag_value(comptime T: type, raw: []const u8) ParseError!T {
    return switch (@typeInfo(T)) {
        .bool => blk: {
            if (std.mem.eql(u8, raw, "true")) break :blk true;
            if (std.mem.eql(u8, raw, "false")) break :blk false;
            break :blk error.InvalidFlagValue;
        },
        .int => std.fmt.parseInt(T, raw, 10) catch error.InvalidFlagValue,
        .float => std.fmt.parseFloat(T, raw) catch error.InvalidFlagValue,
        .@"enum" => std.meta.stringToEnum(T, raw) orelse error.InvalidFlagValue,
        .optional => |info| try parse_flag_value(info.child, raw),
        .pointer => if (T == []const u8) raw else @compileError("unsupported flag type: " ++ @typeName(T)),
        else => @compileError("unsupported flag type: " ++ @typeName(T)),
    };
}

const DiagCtx = struct {
    diag: ?*Diagnostic = null,

    fn fail(
        self: DiagCtx,
        err: ParseError,
        flag: ?[]const u8,
        expected: ?[]const u8,
        got: ?[]const u8,
    ) ParseError {
        if (self.diag) |d| {
            d.* = .{
                .err = err,
                .flag = flag,
                .expected = expected,
                .got = got,
            };
        }
        return err;
    }
};

fn mark_seen(seen: []bool, field_idx: usize, diag: DiagCtx, flag_name: []const u8) ParseError!void {
    if (seen[field_idx]) return diag.fail(error.DuplicateFlag, flag_name, null, flag_name);
    seen[field_idx] = true;
}

fn append_slice_value(
    slice_lists: *std.StringHashMap(std.ArrayList([]const u8)),
    allocator: Allocator,
    field_name: []const u8,
    raw_value: []const u8,
) ParseError!void {
    const gop = try slice_lists.getOrPut(field_name);
    if (!gop.found_existing) {
        gop.value_ptr.* = std.ArrayList([]const u8).empty;
    }
    try gop.value_ptr.append(allocator, raw_value);
}

fn take_long_value(
    args: *std.ArrayList([]const u8),
    rest: []const u8,
    eql_idx: ?usize,
    diag: DiagCtx,
    flag_name: []const u8,
) ParseError![]const u8 {
    if (eql_idx) |i| return rest[i + 1 ..];
    if (args.items.len < 2) return diag.fail(error.MissingFlagValue, flag_name, "value", null);
    _ = args.orderedRemove(0);
    return args.items[0];
}

fn take_short_value(
    args: *std.ArrayList([]const u8),
    rest: []const u8,
    idx: *usize,
    diag: DiagCtx,
    flag_name: []const u8,
) ParseError![]const u8 {
    if (idx.* + 1 < rest.len and rest[idx.* + 1] == '=') {
        const val = rest[idx.* + 2 ..];
        idx.* = rest.len;
        return val;
    }
    if (idx.* + 1 < rest.len) {
        const val = rest[idx.* + 1 ..];
        idx.* = rest.len;
        return val;
    }
    if (args.items.len == 0) return diag.fail(error.MissingFlagValue, flag_name, "value", null);
    const val = args.orderedRemove(0);
    idx.* = rest.len;
    return val;
}

fn apply_parsed_value(
    comptime field_type: type,
    comptime field_name: []const u8,
    out: anytype,
    raw_value: []const u8,
    diag: DiagCtx,
) ParseError!void {
    @field(out, field_name) = parse_flag_value(field_type, raw_value) catch |err| {
        return diag.fail(err, field_name, expected_for(field_type), raw_value);
    };
}

fn apply_env_fallbacks(
    comptime Cmd: type,
    out: anytype,
    seen: []bool,
    env_map: ?*const std.process.Environ.Map,
    diag: DiagCtx,
) ParseError!void {
    const map = env_map orelse return;
    const info = @typeInfo(Cmd).@"struct";
    inline for (info.field_names, info.field_types, 0..) |name, field_type, field_idx| {
        if (comptime command.is_struct(field_type)) continue;
        if (comptime command.field_kind(Cmd, name, field_type) != .flag) continue;
        if (comptime field_type == []const []const u8) continue;
        if (comptime command.field_env(Cmd, name)) |env_key| {
            if (!seen[field_idx]) {
                if (map.get(env_key)) |raw_value| {
                    try apply_parsed_value(field_type, name, out, raw_value, diag);
                    seen[field_idx] = true;
                }
            }
        }
    }
}

fn parse_into(
    comptime Cmd: type,
    args: *std.ArrayList([]const u8),
    out: *Cmd,
    allocator: Allocator,
    diag: DiagCtx,
    env_map: ?*const std.process.Environ.Map,
) ParseError!void {
    const info = @typeInfo(Cmd).@"struct";
    const field_count = info.field_names.len;

    inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
        if (comptime command.is_struct(field_type)) continue;
        if (attrs.default_value_ptr) |ptr| {
            const v: *const field_type = @ptrCast(@alignCast(ptr));
            @field(out, name) = v.*;
        } else if (comptime field_type == bool) {
            @field(out, name) = false;
        } else if (comptime command.is_optional(field_type)) {
            @field(out, name) = null;
        }
    }

    var positionals = std.ArrayList([]const u8).empty;
    defer positionals.deinit(allocator);

    var seen: [field_count]bool = @splat(false);
    var slice_lists: std.StringHashMap(std.ArrayList([]const u8)) = .init(allocator);
    defer {
        var it = slice_lists.valueIterator();
        while (it.next()) |list| {
            list.deinit(allocator);
        }
        slice_lists.deinit();
    }

    while (args.items.len > 0) {
        const arg = args.items[0];

        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return diag.fail(error.HelpRequested, null, null, arg);
        }
        if (comptime command.cmd_version(Cmd) != null) {
            if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-V")) {
                return diag.fail(error.VersionRequested, null, null, arg);
            }
        }

        if (std.mem.eql(u8, arg, "--")) {
            _ = args.orderedRemove(0);
            while (args.items.len > 0) {
                try positionals.append(allocator, args.orderedRemove(0));
            }
            break;
        }

        if (std.mem.startsWith(u8, arg, "--")) {
            try consume_long_flag(Cmd, args, out, allocator, &seen, &slice_lists, diag);
        } else if (std.mem.startsWith(u8, arg, "-") and arg.len > 1) {
            try consume_short_flags(Cmd, args, out, allocator, &seen, &slice_lists, diag);
        } else {
            try positionals.append(allocator, args.orderedRemove(0));
        }
    }

    try flush_slice_flags(Cmd, out, allocator, &slice_lists);
    // Owned slices now live on `out`; free them if later validation fails.
    errdefer free_slice_fields(Cmd, out, allocator);
    try apply_env_fallbacks(Cmd, out, &seen, env_map, diag);
    try require_missing_flags(Cmd, &seen, diag);

    var pos_idx: usize = 0;
    inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
        if (comptime command.is_struct(field_type)) continue;
        if (comptime command.field_kind(Cmd, name, field_type) != .positional) continue;

        if (comptime field_type == []const []const u8) {
            const slice = try allocator.alloc([]const u8, positionals.items.len - pos_idx);
            for (slice, positionals.items[pos_idx..]) |*s, p| s.* = p;
            @field(out, name) = slice;
            pos_idx = positionals.items.len;
        } else if (comptime @typeInfo(field_type) == .optional) {
            if (pos_idx < positionals.items.len) {
                try apply_parsed_value(field_type, name, out, positionals.items[pos_idx], diag);
                pos_idx += 1;
            } else {
                @field(out, name) = null;
            }
        } else {
            if (pos_idx < positionals.items.len) {
                try apply_parsed_value(field_type, name, out, positionals.items[pos_idx], diag);
                pos_idx += 1;
            } else if (comptime attrs.default_value_ptr == null) {
                return diag.fail(error.MissingPositionalArg, name, name, null);
            }
        }
    }

    if (pos_idx < positionals.items.len) {
        return diag.fail(error.TooManyPositionalArgs, null, null, positionals.items[pos_idx]);
    }
}

fn flush_slice_flags(
    comptime Cmd: type,
    out: anytype,
    allocator: Allocator,
    slice_lists: *std.StringHashMap(std.ArrayList([]const u8)),
) ParseError!void {
    const info = @typeInfo(Cmd).@"struct";
    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime command.is_struct(field_type)) continue;
        if (comptime command.field_kind(Cmd, name, field_type) == .flag and field_type == []const []const u8) {
            if (slice_lists.getPtr(name)) |list| {
                @field(out, name) = try list.toOwnedSlice(allocator);
            } else {
                @field(out, name) = &.{};
            }
        }
    }
}

fn require_missing_flags(comptime Cmd: type, seen: []const bool, diag: DiagCtx) ParseError!void {
    const info = @typeInfo(Cmd).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs, 0..) |name, field_type, attrs, field_idx| {
        if (comptime command.is_struct(field_type)) continue;
        if (comptime command.field_kind(Cmd, name, field_type) != .flag) continue;
        if (comptime field_type == bool or field_type == []const []const u8 or command.is_optional(field_type)) continue;
        if (comptime attrs.default_value_ptr != null) continue;
        if (!seen[field_idx]) {
            return diag.fail(error.MissingFlag, name, expected_for(field_type), null);
        }
    }
}

fn free_slice_fields(comptime Cmd: type, value: anytype, allocator: Allocator) void {
    const info = @typeInfo(Cmd).@"struct";
    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime field_type == []const []const u8) {
            const slice = @field(value, name);
            if (slice.len > 0) allocator.free(slice);
        }
    }
}

fn matches_long_name(cli_name: []const u8, field_name: []const u8) bool {
    if (cli_name.len != field_name.len) return false;
    for (cli_name, field_name) |a, b| {
        if (a == b) continue;
        if (a == '-' and b == '_') continue;
        return false;
    }
    return true;
}

/// Bounded Levenshtein distance for short CLI flag names (returns > max_dist if exceeded).
fn edit_distance(a: []const u8, b: []const u8) usize {
    if (a.len == 0) return b.len;
    if (b.len == 0) return a.len;
    if (a.len > 64 or b.len > 64) return 99;
    var prev: [65]usize = undefined;
    var curr: [65]usize = undefined;
    for (0..b.len + 1) |j| prev[j] = j;
    for (a, 0..) |ca, i| {
        curr[0] = i + 1;
        for (b, 0..) |cb, j| {
            const cost: usize = if (ca == cb or (ca == '-' and cb == '_')) 0 else 1;
            const del = prev[j + 1] + 1;
            const ins = curr[j] + 1;
            const sub = prev[j] + cost;
            curr[j + 1] = @min(del, @min(ins, sub));
        }
        prev = curr;
    }
    return prev[b.len];
}

fn suggest_long_flag(comptime Cmd: type, typed: []const u8) ?[]const u8 {
    const info = @typeInfo(Cmd).@"struct";
    var best: ?[]const u8 = null;
    var best_dist: usize = 3; // threshold: distance <= 2
    inline for (info.field_names, info.field_types) |field_name, field_type| {
        if (comptime command.is_struct(field_type)) continue;
        if (comptime command.field_kind(Cmd, field_name, field_type) != .flag) continue;
        const d = edit_distance(typed, field_name);
        if (d < best_dist) {
            best_dist = d;
            best = "--" ++ field_name;
        }
    }
    return best;
}

fn consume_long_flag(
    comptime Cmd: type,
    args: *std.ArrayList([]const u8),
    out: anytype,
    allocator: Allocator,
    seen: []bool,
    slice_lists: *std.StringHashMap(std.ArrayList([]const u8)),
    diag: DiagCtx,
) ParseError!void {
    const info = @typeInfo(Cmd).@"struct";
    const arg = args.items[0];
    const rest = arg[2..];
    const eql_idx = std.mem.indexOf(u8, rest, "=");
    const name = if (eql_idx) |i| rest[0..i] else rest;
    const has_inline_value = eql_idx != null;

    var matched = false;
    inline for (info.field_names, info.field_types, 0..) |field_name, field_type, field_idx| {
        if (comptime command.is_struct(field_type)) continue;
        if (comptime command.field_kind(Cmd, field_name, field_type) != .flag) continue;

        if (matches_long_name(name, field_name)) {
            matched = true;
            if (comptime field_type == []const []const u8) {
                const raw_value = try take_long_value(args, rest, eql_idx, diag, field_name);
                _ = args.orderedRemove(0);
                try append_slice_value(slice_lists, allocator, field_name, raw_value);
            } else {
                try mark_seen(seen, field_idx, diag, field_name);
                if (comptime is_bool_flag(field_type)) {
                    if (has_inline_value) {
                        try apply_parsed_value(field_type, field_name, out, rest[eql_idx.? + 1 ..], diag);
                    } else {
                        @field(out, field_name) = true;
                    }
                    _ = args.orderedRemove(0);
                } else {
                    const raw_value = try take_long_value(args, rest, eql_idx, diag, field_name);
                    _ = args.orderedRemove(0);
                    try apply_parsed_value(field_type, field_name, out, raw_value, diag);
                }
            }
            break;
        }
    }
    if (!matched) return diag.fail(error.UnknownFlag, name, suggest_long_flag(Cmd, name), arg);
}

fn consume_short_flags(
    comptime Cmd: type,
    args: *std.ArrayList([]const u8),
    out: anytype,
    allocator: Allocator,
    seen: []bool,
    slice_lists: *std.StringHashMap(std.ArrayList([]const u8)),
    diag: DiagCtx,
) ParseError!void {
    const info = @typeInfo(Cmd).@"struct";
    const arg = args.items[0];
    const rest = arg[1..];
    var idx: usize = 0;
    _ = args.orderedRemove(0);

    while (idx < rest.len) {
        const ch = rest[idx];
        var matched = false;

        inline for (info.field_names, info.field_types, 0..) |field_name, field_type, field_idx| {
            if (comptime command.is_struct(field_type)) continue;
            if (comptime command.field_kind(Cmd, field_name, field_type) != .flag) continue;

            const shortcut = comptime command.field_shortcut(Cmd, field_name);
            const matches_sc = shortcut != null and shortcut.?.len == 1 and shortcut.?[0] == ch;
            const matches_name = field_name.len == 1 and field_name[0] == ch;
            if (matches_sc or matches_name) {
                matched = true;
                if (comptime field_type == []const []const u8) {
                    const raw_value = try take_short_value(args, rest, &idx, diag, field_name);
                    try append_slice_value(slice_lists, allocator, field_name, raw_value);
                } else {
                    try mark_seen(seen, field_idx, diag, field_name);
                    if (comptime is_bool_flag(field_type)) {
                        @field(out, field_name) = true;
                        idx += 1;
                    } else {
                        const raw_value = try take_short_value(args, rest, &idx, diag, field_name);
                        try apply_parsed_value(field_type, field_name, out, raw_value, diag);
                    }
                }
                break;
            }
        }
        // `rest`/`arg` borrow caller-owned argv memory for the duration of parse.
        if (!matched) return diag.fail(error.UnknownFlag, rest[idx .. idx + 1], null, arg);
    }
}

fn parse_parent_flags(
    comptime Cmd: type,
    args: *std.ArrayList([]const u8),
    out: anytype,
    allocator: Allocator,
    seen: []bool,
    slice_lists: *std.StringHashMap(std.ArrayList([]const u8)),
    diag: DiagCtx,
) ParseError!void {
    const arg = args.items[0];
    if (std.mem.startsWith(u8, arg, "--")) {
        try consume_long_flag(Cmd, args, out, allocator, seen, slice_lists, diag);
    } else if (std.mem.startsWith(u8, arg, "-") and arg.len > 1) {
        try consume_short_flags(Cmd, args, out, allocator, seen, slice_lists, diag);
    } else {
        return diag.fail(error.UnknownFlag, null, null, arg);
    }
}

pub fn parse(comptime Cmd: type, raw_args: []const []const u8, allocator: Allocator) ParseError!command.Result(Cmd) {
    return parse_with_diag(Cmd, raw_args, allocator, null);
}

pub fn parse_with_diag(
    comptime Cmd: type,
    raw_args: []const []const u8,
    allocator: Allocator,
    diag: ?*Diagnostic,
) ParseError!command.Result(Cmd) {
    return parse_with_environ(Cmd, raw_args, allocator, diag, null);
}

pub fn parse_with_environ(
    comptime Cmd: type,
    raw_args: []const []const u8,
    allocator: Allocator,
    diag: ?*Diagnostic,
    env_map: ?*const std.process.Environ.Map,
) ParseError!command.Result(Cmd) {
    const ctx: DiagCtx = .{ .diag = diag };
    var args = std.ArrayList([]const u8).empty;
    defer args.deinit(allocator);
    try args.appendSlice(allocator, raw_args);

    const is_leaf = comptime command.Result(Cmd) == Cmd;
    if (!is_leaf) {
        var parent_val: command.ResultValue(Cmd) = undefined;
        const info = @typeInfo(Cmd).@"struct";
        const field_count = info.field_names.len;
        var seen: [field_count]bool = @splat(false);
        var slice_lists: std.StringHashMap(std.ArrayList([]const u8)) = .init(allocator);
        defer {
            var it = slice_lists.valueIterator();
            while (it.next()) |list| {
                list.deinit(allocator);
            }
            slice_lists.deinit();
        }

        inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
            if (comptime !command.is_struct(field_type)) {
                if (attrs.default_value_ptr) |ptr| {
                    const v: *const field_type = @ptrCast(@alignCast(ptr));
                    @field(parent_val, name) = v.*;
                } else if (comptime field_type == bool) {
                    @field(parent_val, name) = false;
                } else if (comptime command.is_optional(field_type)) {
                    @field(parent_val, name) = null;
                }
            }
        }

        const expected_cmds = comptime command.subcommand_expected(Cmd);
        while (args.items.len > 0) {
            const first = args.items[0];
            if (std.mem.eql(u8, first, "--help") or std.mem.eql(u8, first, "-h")) {
                return ctx.fail(error.HelpRequested, null, null, first);
            }
            if (comptime command.cmd_version(Cmd) != null) {
                if (std.mem.eql(u8, first, "--version") or std.mem.eql(u8, first, "-V")) {
                    return ctx.fail(error.VersionRequested, null, null, first);
                }
            }
            if (std.mem.eql(u8, first, "--")) {
                return ctx.fail(error.UnknownCommand, null, expected_cmds, first);
            }

            var matched_sub = false;
            inline for (info.field_names, info.field_types) |name, field_type| {
                if (comptime command.is_struct(field_type)) {
                    if (std.mem.eql(u8, name, first)) {
                        matched_sub = true;
                        _ = args.orderedRemove(0);
                        try flush_slice_flags(Cmd, &parent_val, allocator, &slice_lists);
                        // Parent owned slices must be freed if subcommand parse fails
                        // (including nested --help).
                        errdefer free_slice_fields(Cmd, &parent_val, allocator);
                        try apply_env_fallbacks(Cmd, &parent_val, &seen, env_map, ctx);
                        try require_missing_flags(Cmd, &seen, ctx);
                        @field(parent_val, name) = parse_with_environ(field_type, args.items, allocator, diag, env_map) catch |err| {
                            // Bubble HelpRequested with the CLI token so callers can
                            // print this subcommand's help instead of the root's.
                            if (err == error.HelpRequested) {
                                if (diag) |d| {
                                    if (d.flag == null) d.flag = name;
                                }
                            }
                            return err;
                        };
                        return .{
                            .active = @field(command.SubcommandEnum(Cmd), name),
                            .value = parent_val,
                        };
                    }
                }
            }

            if (!matched_sub and std.mem.startsWith(u8, first, "-")) {
                try parse_parent_flags(Cmd, &args, &parent_val, allocator, &seen, &slice_lists, ctx);
            } else {
                return ctx.fail(error.UnknownCommand, null, expected_cmds, first);
            }
        }
        return ctx.fail(error.UnknownCommand, null, expected_cmds, null);
    }

    var result: Cmd = undefined;
    try parse_into(Cmd, &args, &result, allocator, ctx, env_map);
    return result;
}

pub fn free(comptime Cmd: type, value: *const command.Result(Cmd), allocator: Allocator) void {
    const ResultType = command.Result(Cmd);
    if (ResultType == Cmd) {
        free_cmd(Cmd, @ptrCast(value), allocator);
    } else {
        free_parent(Cmd, value, allocator);
    }
}

fn free_cmd(comptime Cmd: type, value: *const Cmd, allocator: Allocator) void {
    free_slice_fields(Cmd, value, allocator);
    const info = @typeInfo(Cmd).@"struct";
    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime command.is_struct(field_type)) {
            free(field_type, &@field(value, name), allocator);
        }
    }
}

fn free_parent(comptime Cmd: type, value: *const command.Result(Cmd), allocator: Allocator) void {
    free_slice_fields(Cmd, &value.value, allocator);
    switch (value.active) {
        inline else => |tag| {
            const field_name = @tagName(tag);
            const SubCmd = @FieldType(Cmd, field_name);
            free(SubCmd, &@field(value.value, field_name), allocator);
        },
    }
}

test "parse bool flag" {
    const Cmd = struct { verbose: bool = false };
    const result = try parse(Cmd, &.{"--verbose"}, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(true, result.verbose);
}

test "parse int flag" {
    const Cmd = struct { count: u32 = 0 };
    const result = try parse(Cmd, &.{ "--count", "5" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 5), result.count);
}

test "parse float flag with inline assignment" {
    const Cmd = struct { ratio: f64 = 0 };
    const result = try parse(Cmd, &.{"--ratio=1.5"}, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(@as(f64, 1.5), result.ratio);
}

test "unknown flag errors" {
    const Cmd = struct { verbose: bool = false };
    const err = parse(Cmd, &.{"--verboce"}, std.testing.allocator);
    try std.testing.expectError(error.UnknownFlag, err);
}

test "parse with diagnostic fills unknown flag details" {
    const Cmd = struct { verbose: bool = false };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Cmd, &.{"--verboce"}, std.testing.allocator, &diag);
    try std.testing.expectError(error.UnknownFlag, err);
    try std.testing.expectEqual(error.UnknownFlag, diag.err);
    try std.testing.expectEqualStrings("verboce", diag.flag.?);
    try std.testing.expectEqualStrings("--verboce", diag.got.?);
}

test "parse with diagnostic fills invalid value details" {
    const Cmd = struct { count: u32 = 0 };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Cmd, &.{ "--count", "nope" }, std.testing.allocator, &diag);
    try std.testing.expectError(error.InvalidFlagValue, err);
    try std.testing.expectEqualStrings("count", diag.flag.?);
    try std.testing.expectEqualStrings("integer", diag.expected.?);
    try std.testing.expectEqualStrings("nope", diag.got.?);
}

test "parse subcommand with parent flag" {
    const RunCmd = struct {
        now: bool = false,
        script: []const u8,
    };
    const Root = struct {
        verbose: bool = false,
        run: RunCmd,
    };
    const result = try parse(Root, &.{ "--verbose", "run", "--now", "deploy.sh" }, std.testing.allocator);
    defer free(Root, &result, std.testing.allocator);
    try std.testing.expectEqual(true, result.value.verbose);
    try std.testing.expectEqualStrings("deploy.sh", result.value.run.script);
    try std.testing.expectEqual(true, result.value.run.now);
}

test "parse positional arg" {
    const Cmd = struct { script: []const u8 };
    const result = try parse(Cmd, &.{"deploy.sh"}, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqualStrings("deploy.sh", result.script);
}

test "parse optional string flag requires kind override" {
    const Cmd = struct {
        name: ?[]const u8 = null,
        pub const zcli_options = .{
            .name = .{ .kind = .flag },
        };
    };
    const result = try parse(Cmd, &.{ "--name", "alice" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqualStrings("alice", result.name.?);
}

test "parse optional positional" {
    const Cmd = struct { name: ?[]const u8 = null };
    const result = try parse(Cmd, &.{"alice"}, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqualStrings("alice", result.name.?);
}

test "parse enum flag" {
    const Level = enum { debug, info, warn };
    const Cmd = struct { level: Level = .info };
    const result = try parse(Cmd, &.{ "--level", "warn" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(Level.warn, result.level);
}

test "missing positional arg errors" {
    const Cmd = struct { script: []const u8 };
    const err = parse(Cmd, &.{}, std.testing.allocator);
    try std.testing.expectError(error.MissingPositionalArg, err);
}

test "too many positional args errors" {
    const Cmd = struct { script: []const u8 };
    const err = parse(Cmd, &.{ "a", "b" }, std.testing.allocator);
    try std.testing.expectError(error.TooManyPositionalArgs, err);
}

test "double dash ends flag parsing" {
    const Cmd = struct {
        verbose: bool = false,
        args: []const []const u8 = &.{},
    };
    const result = try parse(Cmd, &.{ "--verbose", "--", "--not-a-flag" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(true, result.verbose);
    try std.testing.expectEqual(@as(usize, 1), result.args.len);
    try std.testing.expectEqualStrings("--not-a-flag", result.args[0]);
}

test "parse shortcut flag and combined short flags" {
    const Cmd = struct {
        verbose: bool = false,
        force: bool = false,
        pub const zcli_options = .{
            .verbose = .{ .shortcut = "v" },
            .force = .{ .shortcut = "f" },
        };
    };
    const result = try parse(Cmd, &.{"-vf"}, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(true, result.verbose);
    try std.testing.expectEqual(true, result.force);
}

test "parse short flag inline assignment" {
    const Cmd = struct {
        name: []const u8 = "",
        pub const zcli_options = .{
            .name = .{ .shortcut = "n", .kind = .flag },
        };
    };
    const result = try parse(Cmd, &.{"-n=script.sh"}, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqualStrings("script.sh", result.name);
}

test "parse duplicate flag error" {
    const Cmd = struct {
        count: u32 = 0,
    };
    const err = parse(Cmd, &.{ "--count", "1", "--count", "2" }, std.testing.allocator);
    try std.testing.expectError(error.DuplicateFlag, err);
}

test "parse many flags beyond u64 mask width" {
    @setEvalBranchQuota(20_000);
    const Cmd = struct {
        f00: bool = false,
        f01: bool = false,
        f02: bool = false,
        f03: bool = false,
        f04: bool = false,
        f05: bool = false,
        f06: bool = false,
        f07: bool = false,
        f08: bool = false,
        f09: bool = false,
        f10: bool = false,
        f11: bool = false,
        f12: bool = false,
        f13: bool = false,
        f14: bool = false,
        f15: bool = false,
        f16: bool = false,
        f17: bool = false,
        f18: bool = false,
        f19: bool = false,
        f20: bool = false,
        f21: bool = false,
        f22: bool = false,
        f23: bool = false,
        f24: bool = false,
        f25: bool = false,
        f26: bool = false,
        f27: bool = false,
        f28: bool = false,
        f29: bool = false,
        f30: bool = false,
        f31: bool = false,
        f32: bool = false,
        f33: bool = false,
        f34: bool = false,
        f35: bool = false,
        f36: bool = false,
        f37: bool = false,
        f38: bool = false,
        f39: bool = false,
        f40: bool = false,
        f41: bool = false,
        f42: bool = false,
        f43: bool = false,
        f44: bool = false,
        f45: bool = false,
        f46: bool = false,
        f47: bool = false,
        f48: bool = false,
        f49: bool = false,
        f50: bool = false,
        f51: bool = false,
        f52: bool = false,
        f53: bool = false,
        f54: bool = false,
        f55: bool = false,
        f56: bool = false,
        f57: bool = false,
        f58: bool = false,
        f59: bool = false,
        f60: bool = false,
        f61: bool = false,
        f62: bool = false,
        f63: bool = false,
        f64: bool = false,
        f65: bool = false,
    };
    const result = try parse(Cmd, &.{ "--f64", "--f65" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(true, result.f64);
    try std.testing.expectEqual(true, result.f65);

    const err = parse(Cmd, &.{ "--f65", "--f65" }, std.testing.allocator);
    try std.testing.expectError(error.DuplicateFlag, err);
}

test "parse slice flag" {
    const Cmd = struct {
        include: []const []const u8 = &.{},
        pub const zcli_options = .{
            .include = .{ .kind = .flag },
        };
    };
    const result = try parse(Cmd, &.{ "--include", "a", "--include", "b" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), result.include.len);
    try std.testing.expectEqualStrings("a", result.include[0]);
    try std.testing.expectEqualStrings("b", result.include[1]);
}

test "help requested error" {
    const Cmd = struct { verbose: bool = false };
    const err = parse(Cmd, &.{"--help"}, std.testing.allocator);
    try std.testing.expectError(error.HelpRequested, err);
}

test "nested help requested annotates subcommand token" {
    const RunCmd = struct {
        script: []const u8 = "",
    };
    const Root = struct {
        verbose: bool = false,
        run: RunCmd,
    };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Root, &.{ "run", "--help" }, std.testing.allocator, &diag);
    try std.testing.expectError(error.HelpRequested, err);
    try std.testing.expectEqualStrings("run", diag.flag.?);
    try std.testing.expectEqualStrings("--help", diag.got.?);
}

test "missing required flag errors" {
    const Cmd = struct { count: u32 };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Cmd, &.{}, std.testing.allocator, &diag);
    try std.testing.expectError(error.MissingFlag, err);
    try std.testing.expectEqualStrings("count", diag.flag.?);
}

test "parent slice flags are collected and freed" {
    const RunCmd = struct { script: []const u8 };
    const Root = struct {
        include: []const []const u8 = &.{},
        run: RunCmd,
        pub const zcli_options = .{
            .include = .{ .kind = .flag },
        };
    };
    const result = try parse(Root, &.{ "--include", "a", "--include", "b", "run", "deploy.sh" }, std.testing.allocator);
    defer free(Root, &result, std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), result.value.include.len);
    try std.testing.expectEqualStrings("a", result.value.include[0]);
    try std.testing.expectEqualStrings("deploy.sh", result.value.run.script);
    try std.testing.expect(result.active == .run);
}

test "unknown command fills diagnostic" {
    const RunCmd = struct { script: []const u8 = "" };
    const VerCmd = struct {};
    const Root = struct { run: RunCmd, version: VerCmd };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Root, &.{"nope"}, std.testing.allocator, &diag);
    try std.testing.expectError(error.UnknownCommand, err);
    try std.testing.expectEqualStrings("nope", diag.got.?);
    try std.testing.expectEqualStrings("run|version", diag.expected.?);
}

test "parent slice flags freed on nested help error" {
    const RunCmd = struct { script: []const u8 = "" };
    const Root = struct {
        include: []const []const u8 = &.{},
        run: RunCmd,
        pub const zcli_options = .{
            .include = .{ .kind = .flag },
        };
    };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Root, &.{ "--include", "a", "--include", "b", "run", "--help" }, std.testing.allocator, &diag);
    try std.testing.expectError(error.HelpRequested, err);
    try std.testing.expectEqualStrings("run", diag.flag.?);
}

test "leaf slice flags freed on missing positional" {
    const Cmd = struct {
        include: []const []const u8 = &.{},
        script: []const u8,
        pub const zcli_options = .{
            .include = .{ .kind = .flag },
        };
    };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Cmd, &.{ "--include", "a" }, std.testing.allocator, &diag);
    try std.testing.expectError(error.MissingPositionalArg, err);
    try std.testing.expectEqualStrings("script", diag.flag.?);
}

test "enum expected lists tags" {
    const Level = enum { debug, info, warn };
    const Cmd = struct { level: Level = .info };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Cmd, &.{ "--level", "trace" }, std.testing.allocator, &diag);
    try std.testing.expectError(error.InvalidFlagValue, err);
    try std.testing.expectEqualStrings("debug|info|warn", diag.expected.?);
}

test "long flag accepts kebab-case for snake_case field" {
    const Cmd = struct {
        dry_run: bool = false,
        max_retries: u32 = 1,
    };
    const result = try parse(Cmd, &.{ "--dry-run", "--max-retries", "3" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(true, result.dry_run);
    try std.testing.expectEqual(@as(u32, 3), result.max_retries);
}

test "unknown flag suggests close match" {
    const Cmd = struct {
        verbose: bool = false,
        count: u32 = 0,
    };
    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Cmd, &.{"--verboce"}, std.testing.allocator, &diag);
    try std.testing.expectError(error.UnknownFlag, err);
    try std.testing.expectEqualStrings("--verbose", diag.expected.?);
}

test "negative int flag value works" {
    const Cmd = struct { offset: i32 = 0 };
    const result = try parse(Cmd, &.{ "--offset", "-5" }, std.testing.allocator);
    defer free(Cmd, &result, std.testing.allocator);
    try std.testing.expectEqual(@as(i32, -5), result.offset);
}

test "typed positional arguments parse int and enum and respect defaults" {
    const Mode = enum { fast, safe };
    const Cmd = struct {
        port: u16,
        mode: Mode = .safe,
        pub const zcli_options = .{
            .port = .{ .kind = .positional },
            .mode = .{ .kind = .positional },
        };
    };
    const r1 = try parse(Cmd, &.{ "8080", "fast" }, std.testing.allocator);
    defer free(Cmd, &r1, std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 8080), r1.port);
    try std.testing.expectEqual(Mode.fast, r1.mode);

    const r2 = try parse(Cmd, &.{"9000"}, std.testing.allocator);
    defer free(Cmd, &r2, std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 9000), r2.port);
    try std.testing.expectEqual(Mode.safe, r2.mode);

    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Cmd, &.{"not-a-port"}, std.testing.allocator, &diag);
    try std.testing.expectError(error.InvalidFlagValue, err);
    try std.testing.expectEqualStrings("port", diag.flag.?);
}

test "multi-level nested subcommands (depth 2) parse, free, and route help" {
    const UpCmd = struct {
        steps: u32 = 1,
        tags: []const []const u8 = &.{},
        pub const zcli_options = .{
            .tags = .{ .kind = .flag },
        };
    };
    const MigrateCmd = struct {
        dry_run: bool = false,
        up: UpCmd,
    };
    const Root = struct {
        verbose: bool = false,
        migrate: MigrateCmd,
    };

    const res = try parse(Root, &.{ "--verbose", "migrate", "--dry-run", "up", "--steps", "3", "--tags", "a" }, std.testing.allocator);
    defer free(Root, &res, std.testing.allocator);
    try std.testing.expectEqual(true, res.value.verbose);
    try std.testing.expect(res.active == .migrate);
    try std.testing.expectEqual(true, res.value.migrate.value.dry_run);
    try std.testing.expect(res.value.migrate.active == .up);
    try std.testing.expectEqual(@as(u32, 3), res.value.migrate.value.up.steps);
    try std.testing.expectEqual(@as(usize, 1), res.value.migrate.value.up.tags.len);

    var diag: Diagnostic = undefined;
    const err = parse_with_diag(Root, &.{ "migrate", "up", "--help" }, std.testing.allocator, &diag);
    try std.testing.expectError(error.HelpRequested, err);
    try std.testing.expectEqualStrings("up", diag.flag.?);
}

test "version requested when zcli_version is declared" {
    const Cmd = struct {
        pub const zcli_name = "demo";
        pub const zcli_version = "1.2.3";
        verbose: bool = false,
    };
    try std.testing.expectError(error.VersionRequested, parse(Cmd, &.{"--version"}, std.testing.allocator));
    try std.testing.expectError(error.VersionRequested, parse(Cmd, &.{"-V"}, std.testing.allocator));
}

test "env fallback populates missing and required flags, CLI overrides env" {
    const Cmd = struct {
        port: u16,
        host: []const u8 = "127.0.0.1",
        pub const zcli_options = .{
            .port = .{ .env = "APP_PORT" },
            .host = .{ .kind = .flag, .env = "APP_HOST" },
        };
    };
    var env_map = std.process.Environ.Map.init(std.testing.allocator);
    defer env_map.deinit();
    try env_map.put("APP_PORT", "8080");
    try env_map.put("APP_HOST", "0.0.0.0");

    const r1 = try parse_with_environ(Cmd, &.{}, std.testing.allocator, null, &env_map);
    defer free(Cmd, &r1, std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 8080), r1.port);
    try std.testing.expectEqualStrings("0.0.0.0", r1.host);

    const r2 = try parse_with_environ(Cmd, &.{ "--port", "9090" }, std.testing.allocator, null, &env_map);
    defer free(Cmd, &r2, std.testing.allocator);
    try std.testing.expectEqual(@as(u16, 9090), r2.port);
    try std.testing.expectEqualStrings("0.0.0.0", r2.host);
}
