const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .fast });

    switch (target.result.os.tag) {
        .linux => buildLinuxLayer(b, target, optimize),
        .windows => buildWindowsProxy(b, target, optimize),
        else => @panic("framepacer supports Linux and Windows targets"),
    }

    // Unit tests always run on the host.
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/pacer.zig"),
        .target = b.graph.host,
    }) });
    const config_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/config.zig"),
        .target = b.graph.host,
    }) });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(config_tests).step);
}

/// Linux: a Vulkan implicit layer (native Vulkan games, and D3D games under Proton).
fn buildLinuxLayer(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const lib = b.addLibrary(.{
        .name = "framepacer",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/layer.zig"),
            .target = target,
            .optimize = optimize,
            .strip = optimize != .debug,
            // No libc: the layer is loaded into games running inside Steam's
            // runtime container, whose glibc may be older than the host's.
            .link_libc = false,
            .pic = true,
        }),
    });
    b.installArtifact(lib);

    // Implicit-layer manifest. library_path is relative to the manifest, so
    // `--prefix ~/.local` installs a working layer for the current user.
    b.getInstallStep().dependOn(&b.addInstallFile(
        b.path("layer/framepacer.json"),
        "share/vulkan/implicit_layer.d/framepacer.json",
    ).step);
}

/// Windows: a proxy dxgi.dll to drop next to the game's .exe (D3D10/11/12 games).
fn buildWindowsProxy(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    if (target.result.cpu.arch != .x86_64) @panic("the dxgi proxy supports x86_64 Windows only");

    const dll = b.addLibrary(.{
        .name = "dxgi",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/dxgi_proxy.zig"),
            .target = target,
            .optimize = optimize,
            .strip = optimize != .debug,
            .link_libc = false,
        }),
    });
    b.installArtifact(dll);
    b.installFile("layer/framepacer.ini", "bin/framepacer.ini");

    const tester = b.addExecutable(.{
        .name = "dxgitest",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/dxgitest.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const test_tool = b.step("dxgitest", "Build the Windows D3D11 test program");
    test_tool.dependOn(&b.addInstallArtifact(tester, .{}).step);
}
