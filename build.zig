const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseFast });

    const mod = b.createModule(.{
        .root_source_file = b.path("src/layer.zig"),
        .target = target,
        .optimize = optimize,
        // No libc: the layer is loaded into games running inside Steam's
        // runtime container, whose glibc may be older than the host's.
        .link_libc = false,
        .pic = true,
    });

    const lib = b.addLibrary(.{
        .name = "framepacer",
        .linkage = .dynamic,
        .root_module = mod,
    });
    b.installArtifact(lib);

    // Implicit-layer manifest. library_path is relative to the manifest, so
    // `--prefix ~/.local` installs a working layer for the current user.
    b.getInstallStep().dependOn(&b.addInstallFile(
        b.path("layer/framepacer.json"),
        "share/vulkan/implicit_layer.d/framepacer.json",
    ).step);

    const tests = b.addTest(.{ .root_module = mod });
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
