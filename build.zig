const std = @import("std");
const sources = @import("build/sources.zig");

pub fn build(b: *std.Build) void {
    // musl, so that the binary is statically linked and runs on any Linux distribution
    const target = b.standardTargetOptions(.{ .default_target = .{ .abi = .musl } });
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Leave out debug information and symbols");
    const tested_exe = b.option([]const u8, "exe", "Test this binary instead of the one being built");

    const libgit2 = buildLibgit2(b, target, optimize);

    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });
    c.addIncludePath(b.dependency("libgit2", .{}).path("include"));

    const exe = b.addExecutable(.{
        .name = "git-add-all-safe",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .strip = strip,
            .imports = &.{.{ .name = "c", .module = c.createModule() }},
        }),
    });
    exe.root_module.linkLibrary(libgit2);
    b.installArtifact(exe);
    // These must be distributed with the binary
    const upstream = b.dependency("libgit2", .{});
    b.getInstallStep().dependOn(&b.addInstallFile(upstream.path("COPYING"), "licenses/libgit2.txt").step);
    b.getInstallStep().dependOn(&b.addInstallFile(upstream.path("deps/llhttp/LICENSE-MIT"), "licenses/llhttp.txt").step);

    const options = b.addOptions();
    if (tested_exe) |path| {
        options.addOption([]const u8, "exe", path);
    } else {
        options.addOptionPath("exe", exe.getEmittedBin());
    }
    options.addOption(bool, "prebuilt", tested_exe != null);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    tests.root_module.addOptions("options", options);

    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run the tests (requires git, strace, mkfifo and nm)").dependOn(&run_tests.step);
}

fn buildLibgit2(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) *std.Build.Step.Compile {
    const upstream = b.dependency("libgit2", .{});
    const module = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        // libgit2 relies on some behavior that UBSan traps, such as unaligned reads
        .sanitize_c = .off,
    });

    module.addIncludePath(b.path("build"));
    for ([_][]const u8{ "include", "src/libgit2", "src/util", "deps/llhttp", "deps/xdiff", "deps/zlib" }) |dir| {
        module.addIncludePath(upstream.path(dir));
    }

    const common = [_][]const u8{ "-std=gnu90", "-D_GNU_SOURCE" };
    module.addCSourceFiles(.{
        .root = upstream.path("."),
        .files = &(sources.libgit2 ++ sources.util ++ sources.xdiff ++ sources.llhttp),
        .flags = &(common ++ .{
            "-DSHA1DC_NO_STANDARD_INCLUDES=1",
            "-DSHA1DC_CUSTOM_INCLUDE_SHA1_C=\"git2_util.h\"",
            "-DSHA1DC_CUSTOM_INCLUDE_UBC_CHECK_C=\"git2_util.h\"",
        }),
    });
    module.addCSourceFiles(.{
        .root = upstream.path("."),
        .files = &sources.zlib,
        .flags = &(common ++ .{ "-DNO_VIZ", "-DSTDC", "-DNO_GZIP", "-DHAVE_SYS_TYPES_H", "-DHAVE_STDINT_H", "-DHAVE_STDDEF_H" }),
    });

    return b.addLibrary(.{ .name = "git2", .linkage = .static, .root_module = module });
}
