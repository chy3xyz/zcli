const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("zcli", .{ .target = target, .optimize = optimize });

    const exe = b.addExecutable(.{
        .name = "demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            // libc so style.detect_color() can honor NO_COLOR via getenv.
            .link_libc = true,
        }),
    });
    exe.root_module.addImport("zcli", dep.module("zcli"));
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    // Zig 0.17: forwards `zig build run -- …` args to the executable.
    run.addPassthruArgs();
    const run_step = b.step("run", "Run demo");
    run_step.dependOn(&run.step);
}
