const std = @import("std");
const fizzy = @import("fizzy");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The fizzy plugin: `zig build` installs it into fizzy's plugins directory.
    const created = fizzy.plugin.create(b, .{ .target = target, .optimize = optimize });
    const glow_mod = b.addModule("glow", .{
        .root_source_file = b.path("src/glow/glow.zig"),
        .target = target,
        .optimize = optimize,
    });
    created.module.addImport("glow", glow_mod);
    fizzy.plugin.install(b, created.lib, .{});

    // Host-side tools, built for this machine whatever the plugin's target is.
    const host = b.graph.host;
    const tool_optimize: std.lang.Optimize = if (optimize == .debug) .safe else optimize;
    const glow_host = b.createModule(.{
        .root_source_file = b.path("src/glow/glow.zig"),
        .target = host,
        .optimize = tool_optimize,
    });

    const tool = b.addExecutable(.{
        .name = "glowtool",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/glowtool.zig"),
            .target = host,
            .optimize = tool_optimize,
            .imports = &.{.{ .name = "glow", .module = glow_host }},
        }),
    });
    const tool_step = b.step("tool", "Build glowtool into zig-out/bin");
    tool_step.dependOn(&b.addInstallArtifact(tool, .{}).step);

    const samples = b.addExecutable(.{
        .name = "glow-samples",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/samples.zig"),
            .target = host,
            .optimize = tool_optimize,
            .imports = &.{.{ .name = "glow", .module = glow_host }},
        }),
    });
    const run_samples = b.addRunArtifact(samples);
    run_samples.addArg("samples");
    const samples_step = b.step("samples", "Regenerate samples/*.glow");
    samples_step.dependOn(&run_samples.step);

    const backdrops = b.addExecutable(.{
        .name = "glow-backdrops",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/backdrops.zig"),
            .target = host,
            .optimize = tool_optimize,
            .imports = &.{.{ .name = "glow", .module = glow_host }},
        }),
    });
    const run_backdrops = b.addRunArtifact(backdrops);
    run_backdrops.addArg("samples/backdrops");
    const backdrops_step = b.step("backdrops", "Regenerate samples/backdrops/*.glow");
    backdrops_step.dependOn(&run_backdrops.step);

    // The large scenes, 256 cells a side, each its own program around the same painter:
    // `zig build scene-<name>` writes one of them, `zig build backdrops` all.
    const painter = b.createModule(.{
        .root_source_file = b.path("tools/backdrops.zig"),
        .target = host,
        .optimize = tool_optimize,
        .imports = &.{.{ .name = "glow", .module = glow_host }},
    });
    for ([_][]const u8{ "valley", "skybridge", "greenhouse", "beuvray-chaume", "beuvray-couvent", "beuvray-queules" }) |name| {
        const scene = b.addExecutable(.{
            .name = b.fmt("glow-scene-{s}", .{name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("tools/scenes/{s}.zig", .{name})),
                .target = host,
                .optimize = tool_optimize,
                .imports = &.{ .{ .name = "glow", .module = glow_host }, .{ .name = "backdrops", .module = painter } },
            }),
        });
        const run_scene = b.addRunArtifact(scene);
        run_scene.addArg("samples/backdrops");
        b.step(b.fmt("scene-{s}", .{name}), b.fmt("Regenerate samples/backdrops/{s}.glow", .{name})).dependOn(&run_scene.step);
        backdrops_step.dependOn(&run_scene.step);
    }

    // The runtime as a C library, for engines that are not written in Zig.
    const lib = b.addLibrary(.{
        .name = "glow",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/glow/c_api.zig"),
            .target = target,
            .optimize = if (optimize == .debug) .fast else optimize,
        }),
    });
    const lib_step = b.step("lib", "Build libglow.a (C ABI, see include/glow.h) into zig-out/lib");
    lib_step.dependOn(&b.addInstallArtifact(lib, .{}).step);

    // The same runtime as a WebAssembly module, for a web page to play sprites with. Safety
    // checks stay on: the files it is handed come from anywhere, and a trap the page can catch
    // beats a picture made of whatever a bad index reads.
    const wasm = b.addExecutable(.{
        .name = "glow",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/glow/c_api.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
            .optimize = .safe,
            .strip = true,
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    const wasm_step = b.step("wasm", "Build glow.wasm (the runtime for web pages) into zig-out/web");
    wasm_step.dependOn(&b.addInstallArtifact(wasm, .{ .dest_dir = .{ .override = .{ .custom = "web" } } }).step);
    // Beside it, what a page needs to use it (glow.js), and a page that does: the two renderers
    // side by side on the samples. Serve zig-out/web and open it.
    wasm_step.dependOn(&b.addInstallFile(b.path("web/glow.js"), "web/glow.js").step);
    wasm_step.dependOn(&b.addInstallFile(b.path("web/index.html"), "web/index.html").step);
    wasm_step.dependOn(&b.addInstallDirectory(.{
        .source_dir = b.path("samples"),
        .install_dir = .prefix,
        .install_subdir = "web/samples",
        .include_extensions = &.{".glow"},
    }).step);

    const tests = b.addTest(.{ .root_module = glow_host });
    const test_step = b.step("test", "Run the core's tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
