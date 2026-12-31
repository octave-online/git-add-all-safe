const std = @import("std");
const sources = @import("build/sources.zig");

pub fn build(b: *std.Build) void {
    // With -fsys=libgit2, the operating system's libgit2 is linked dynamically
    const system = b.systemIntegrationOption("libgit2", .{});
    // Otherwise musl, so that the binary is statically linked and runs on any Linux distribution
    const target = b.standardTargetOptions(.{ .default_target = if (system) .{} else .{ .abi = .musl } });
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Leave out debug information and symbols");
    const tested_exe = b.option([]const u8, "exe", "Test this binary instead of the one being built");

    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "git-add-all-safe",
        .linkage = if (system) null else .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .strip = strip,
            .imports = &.{.{ .name = "c", .module = c.createModule() }},
        }),
    });
    b.installArtifact(exe);
    if (system) {
        c.linkSystemLibrary("git2", .{});
        exe.root_module.linkSystemLibrary("git2", .{});
    } else if (b.lazyDependency("libgit2", .{})) |upstream| {
        c.addIncludePath(upstream.path("include"));
        exe.root_module.linkLibrary(buildLibgit2(b, upstream, target, optimize));
        // These must be distributed with the binary
        b.getInstallStep().dependOn(&b.addInstallFile(upstream.path("COPYING"), "licenses/libgit2.txt").step);
        b.getInstallStep().dependOn(&b.addInstallFile(upstream.path("deps/llhttp/LICENSE-MIT"), "licenses/llhttp.txt").step);
    }

    const options = b.addOptions();
    if (tested_exe) |path| {
        options.addOption([]const u8, "exe", path);
    } else {
        options.addOptionPath("exe", exe.getEmittedBin());
    }
    options.addOption(bool, "prebuilt", tested_exe != null);
    options.addOption(bool, "system_libgit2", system);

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
    upstream: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) *std.Build.Step.Compile {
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
