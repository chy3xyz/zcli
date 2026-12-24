//! Comptime command metadata generation from plain structs.

const std = @import("std");

pub const ArgKind = enum {
    flag,
    positional,
};

pub const FieldOptions = struct {
    help: ?[]const u8 = null,
    shortcut: ?[]const u8 = null,
    kind: ?ArgKind = null,
    env: ?[]const u8 = null,
};

pub const ArgMeta = struct {
    name: []const u8,
    help: []const u8,
    shortcut: ?[]const u8,
    env: ?[]const u8 = null,
    kind: ArgKind,
    field_type: type,
    default_value: ?*const anyopaque,
    required: bool,
};

pub const CommandMeta = struct {
    name: []const u8,
    help: []const u8,
    version: ?[]const u8 = null,
    args: []const ArgMeta,
    subcommands: []const CommandMeta,
};

pub fn is_optional(comptime T: type) bool {
    return @typeInfo(T) == .optional;
}

pub fn is_struct(comptime T: type) bool {
    return @typeInfo(T) == .@"struct";
}

fn is_supported_flag_type(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .bool, .int, .float, .@"enum" => true,
        .optional => |info| is_supported_flag_type(info.child),
        .pointer => T == []const u8 or T == []const []const u8,
        else => false,
    };
}

fn field_options_value(comptime options: anytype, comptime field_name: []const u8) ?FieldOptions {
    if (@hasField(@TypeOf(options), field_name)) {
        const raw = @field(options, field_name);
        var result = FieldOptions{};
        if (@hasField(@TypeOf(raw), "help")) {
            result.help = raw.help;
        }
        if (@hasField(@TypeOf(raw), "shortcut")) {
            result.shortcut = raw.shortcut;
        }
        if (@hasField(@TypeOf(raw), "kind")) {
            result.kind = raw.kind;
        }
        if (@hasField(@TypeOf(raw), "env")) {
            result.env = raw.env;
        }
        return result;
    }
    return null;
}

pub fn field_env(comptime Cmd: type, comptime field_name: []const u8) ?[]const u8 {
    if (@hasDecl(Cmd, "zcli_options")) {
        const opts = field_options_value(Cmd.zcli_options, field_name) orelse return null;
        return opts.env;
    }
    return null;
}

pub fn field_help(comptime Cmd: type, comptime field_name: []const u8) []const u8 {
    if (@hasDecl(Cmd, "zcli_options")) {
        const opts = field_options_value(Cmd.zcli_options, field_name) orelse return "";
        return opts.help orelse "";
    }
    return "";
}

pub fn field_shortcut(comptime Cmd: type, comptime field_name: []const u8) ?[]const u8 {
    if (@hasDecl(Cmd, "zcli_options")) {
        const opts = field_options_value(Cmd.zcli_options, field_name) orelse return null;
        return opts.shortcut;
    }
    return null;
}

pub fn field_kind(comptime Cmd: type, comptime field_name: []const u8, comptime T: type) ArgKind {
    if (comptime is_struct(T)) return .flag;
    if (@hasDecl(Cmd, "zcli_options")) {
        if (field_options_value(Cmd.zcli_options, field_name)) |opts| {
            if (opts.kind) |k| return k;
            if (opts.shortcut != null) return .flag;
        }
    }
    const is_string_like = switch (@typeInfo(T)) {
        .pointer => T == []const u8 or T == []const []const u8,
        .optional => |info| info.child == []const u8,
        else => false,
    };
    if (is_string_like) return .positional;
    return .flag;
}

pub fn cmd_version(comptime Cmd: type) ?[]const u8 {
    if (!is_struct(Cmd)) return null;
    if (@hasDecl(Cmd, "zcli_version")) return Cmd.zcli_version;
    return null;
}

pub fn cmd_help(comptime Cmd: type) []const u8 {
    if (!is_struct(Cmd)) return "";
    if (@hasDecl(Cmd, "zcli_help")) {
        return Cmd.zcli_help;
    }
    return "";
}

/// Display name for help/usage. Prefer `pub const zcli_name = "..."`; otherwise
/// use the final component of `@typeName` (e.g. `main.Root` → `Root`).
pub fn cmd_name(comptime Cmd: type) []const u8 {
    if (!is_struct(Cmd)) return @typeName(Cmd);
    if (@hasDecl(Cmd, "zcli_name")) return Cmd.zcli_name;
    const full = @typeName(Cmd);
    if (std.mem.lastIndexOfScalar(u8, full, '.')) |i| return full[i + 1 ..];
    return full;
}

pub fn meta(comptime Cmd: type) CommandMeta {
    if (@typeInfo(Cmd) != .@"struct") @compileError("command must be a struct: " ++ @typeName(Cmd));

    const info = @typeInfo(Cmd).@"struct";
    const options = if (@hasDecl(Cmd, "zcli_options")) Cmd.zcli_options else .{};

    comptime var args: []const ArgMeta = &.{};
    comptime var subcommands: []const CommandMeta = &.{};

    inline for (info.field_names, info.field_types, info.field_attrs) |name, field_type, attrs| {
        if (comptime is_struct(field_type)) {
            comptime var sub = meta(field_type);
            // Help lists the CLI token (field name), not the Zig type name.
            sub.name = name;
            if (comptime field_options_value(options, name)) |opts| {
                if (opts.help) |h| {
                    if (h.len > 0) sub.help = h;
                }
            }
            subcommands = subcommands ++ .{sub};
        } else {
            if (comptime !is_supported_flag_type(field_type)) {
                @compileError("unsupported field type for arg: " ++ name);
            }
            const kind = comptime field_kind(Cmd, name, field_type);
            const required = comptime (attrs.default_value_ptr == null and !is_optional(field_type) and field_type != []const []const u8 and field_type != bool);
            const opts = comptime field_options_value(options, name);
            const help_text: []const u8 = if (opts) |o| (o.help orelse "") else "";
            const shortcut_text: ?[]const u8 = if (opts) |o| o.shortcut else null;
            const env_text: ?[]const u8 = if (opts) |o| o.env else null;
            args = args ++ .{ArgMeta{
                .name = name,
                .help = help_text,
                .shortcut = shortcut_text,
                .env = env_text,
                .kind = kind,
                .field_type = field_type,
                .default_value = attrs.default_value_ptr,
                .required = required,
            }};
        }
    }

    return .{
        .name = cmd_name(Cmd),
        .help = cmd_help(Cmd),
        .version = cmd_version(Cmd),
        .args = args,
        .subcommands = subcommands,
    };
}

/// Pipe-joined subcommand field names for diagnostics (`run|version`).
pub fn subcommand_expected(comptime Cmd: type) []const u8 {
    const info = @typeInfo(Cmd).@"struct";
    comptime var out: []const u8 = "";
    comptime var first = true;
    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime is_struct(field_type)) {
            if (!first) out = out ++ "|";
            out = out ++ name;
            first = false;
        }
    }
    return if (out.len == 0) "<command>" else out;
}

/// Enum of nested-struct field names only (flags/positionals excluded).
pub fn SubcommandEnum(comptime Cmd: type) type {
    const info = @typeInfo(Cmd).@"struct";
    comptime var names: []const []const u8 = &.{};
    inline for (info.field_names, info.field_types) |name, field_type| {
        if (comptime is_struct(field_type)) {
            names = names ++ .{name};
        }
    }
    if (names.len == 0) {
        @compileError("SubcommandEnum requires at least one subcommand on " ++ @typeName(Cmd));
    }
    const TagInt = std.math.IntFittingRange(0, names.len - 1);
    return @Enum(TagInt, .exhaustive, names, &std.simd.iota(TagInt, names.len));
}

/// Struct mirroring `Cmd` where nested subcommand fields have type `Result(Sub)`.
/// For depth-1 commands this is field-for-field identical to `Cmd`.
pub fn ResultValue(comptime Cmd: type) type {
    const info = @typeInfo(Cmd).@"struct";
    const n = info.field_names.len;
    const Attr = @TypeOf(info.field_attrs[0]);
    comptime var field_types: [n]type = undefined;
    comptime var field_attrs: [n]Attr = undefined;
    inline for (info.field_types, info.field_attrs, 0..) |field_type, attrs, i| {
        if (comptime is_struct(field_type)) {
            field_types[i] = Result(field_type);
            field_attrs[i] = .{};
        } else {
            field_types[i] = field_type;
            field_attrs[i] = attrs;
        }
    }
    return @Struct(.auto, null, info.field_names, &field_types, &field_attrs);
}

/// Result(Cmd) is Cmd for leaf commands, or a struct carrying the active
/// subcommand tag plus the parsed command value for parent commands.
pub fn Result(comptime Cmd: type) type {
    const m = meta(Cmd);
    if (m.subcommands.len == 0) return Cmd;

    const Active = SubcommandEnum(Cmd);
    return struct {
        active: Active,
        value: ResultValue(Cmd),
    };
}

test "meta generation" {
    const Cmd = struct {
        verbose: bool = false,
        count: u32 = 1,
    };
    const m = comptime meta(Cmd);
    try std.testing.expectEqual(2, m.args.len);
    try std.testing.expectEqualStrings("verbose", m.args[0].name);
    try std.testing.expect(comptime m.args[0].field_type == bool);
}

test "Result type for leaf is the struct itself" {
    const Cmd = struct { verbose: bool = false };
    try std.testing.expectEqual(Cmd, Result(Cmd));
}

test "zcli_options provides help and shortcut" {
    const Cmd = struct {
        verbose: bool = false,

        pub const zcli_options = .{
            .verbose = .{ .help = "Enable verbose output", .shortcut = "v" },
        };
    };
    const m = meta(Cmd);
    try std.testing.expectEqualStrings("Enable verbose output", m.args[0].help);
    try std.testing.expectEqualStrings("v", m.args[0].shortcut.?);
}

test "cmd_name strips module prefix and respects zcli_name" {
    const Nested = struct {
        verbose: bool = false,
    };
    try std.testing.expectEqualStrings("Nested", cmd_name(Nested));

    const Named = struct {
        pub const zcli_name = "myapp";
        verbose: bool = false,
    };
    try std.testing.expectEqualStrings("myapp", cmd_name(Named));
}

test "SubcommandEnum excludes parent flags" {
    const RunCmd = struct { script: []const u8 };
    const Root = struct {
        verbose: bool = false,
        run: RunCmd,
    };
    const Active = SubcommandEnum(Root);
    try std.testing.expectEqual(@as(usize, 1), @typeInfo(Active).@"enum".field_names.len);
    try std.testing.expectEqualStrings("run", @typeInfo(Active).@"enum".field_names[0]);
    try std.testing.expectEqual(Active.run, @field(Active, "run"));
}
