const std = @import("std");
const zcli = @import("zcli");

const RunCmd = struct {
    pub const zcli_help = "Run your workflow";

    now: bool = false,
    script: []const u8,

    pub const zcli_options = .{
        .now = .{ .help = "Run immediately", .shortcut = "n" },
        .script = .{ .help = "Script to execute" },
    };
};

const VersionCmd = struct {
    pub const zcli_help = "Show version";
};

const Root = struct {
    pub const zcli_name = "demo";
    pub const zcli_help = "Your dev toolkit CLI";

    verbose: bool = false,

    run: RunCmd,
    version: VersionCmd,

    pub const zcli_options = .{
        .verbose = .{ .help = "Enable verbose output", .shortcut = "v" },
    };
};

fn handle_run(run: RunCmd) !void {
    std.debug.print("Running {s} (now={})\n", .{ run.script, run.now });
}

fn handle_version(_: VersionCmd) !void {
    std.debug.print("demo 0.1.0\n", .{});
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    var args = std.ArrayList([]const u8).empty;
    defer args.deinit(allocator);

    var it = init.minimal.args.iterate();
    _ = it.skip();
    while (it.next()) |arg| {
        try args.append(allocator, arg);
    }

    var errbuf: [1024]u8 = undefined;
    var err_writer = std.Io.File.Writer.init(.stderr(), init.io, &errbuf);
    const stderr = &err_writer.interface;

    if (args.items.len == 0) {
        try zcli.print_help(stderr, Root);
        try stderr.flush();
        return;
    }

    var diag: zcli.Diagnostic = undefined;
    const parsed = zcli.parse_with_diag(Root, args.items, allocator, &diag) catch |err| switch (err) {
        error.HelpRequested => {
            try zcli.print_requested_help(stderr, Root, diag);
            try stderr.flush();
            return;
        },
        else => {
            try zcli.print_diagnostic(stderr, diag);
            try stderr.flush();
            std.process.exit(1);
        },
    };
    defer zcli.free(Root, &parsed, allocator);

    if (parsed.value.verbose) {
        std.debug.print("verbose: on\n", .{});
    }

    try zcli.execute(Root, parsed, .{
        .run = handle_run,
        .version = handle_version,
    });

    try stderr.flush();
}
