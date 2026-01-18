const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // e_jerk_gpu provides zigtrait needed by zig-metal
    const e_jerk_gpu_dep = b.dependency("e_jerk_gpu", .{});
    const zigtrait_module = e_jerk_gpu_dep.module("zigtrait");

    // zig-metal dependency
    const zig_metal_dep = b.dependency("zig_metal", .{});
    const zig_metal_module = b.addModule("metal", .{
        .root_source_file = zig_metal_dep.path("src/main.zig"),
        .imports = &.{
            .{ .name = "zigtrait", .module = zigtrait_module },
        },
    });

    // Embed Metal shader source for runtime compilation
    const metal_shader_module = b.addModule("metal_shader", .{
        .root_source_file = b.addWriteFiles().add("metal_shader.zig",
            \\pub const EMBEDDED_SHADER = @embedFile("logo.metal");
        ),
    });
    metal_shader_module.addAnonymousImport("logo.metal", .{ .root_source_file = b.path("src/logo.metal") });

    // Main executable
    const exe = b.addExecutable(.{
        .name = "logo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "metal", .module = zig_metal_module },
                .{ .name = "metal_shader", .module = metal_shader_module },
            },
        }),
    });

    exe.linkFramework("Foundation");
    exe.linkFramework("Metal");
    exe.linkFramework("CoreGraphics");

    b.installArtifact(exe);

    // Run step
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const run_step = b.step("run", "Generate the logo");
    run_step.dependOn(&run_cmd.step);

    // Test step - verifies Metal shader compiles
    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "metal", .module = zig_metal_module },
                .{ .name = "metal_shader", .module = metal_shader_module },
            },
        }),
    });

    tests.linkFramework("Foundation");
    tests.linkFramework("Metal");

    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run shader compilation tests");
    test_step.dependOn(&run_tests.step);
}
