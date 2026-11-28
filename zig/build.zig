const std = @import("std");
const Module = std.Build.Module;

fn createYukuParser(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
) *Module {
    const options = b.addOptions();
    options.addOption(bool, "source_maps", false);
    const codegen_options = options.createModule();

    const util = b.createModule(.{
        .root_source_file = b.path("packages/yuku/src/util/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const spec = b.createModule(.{
        .root_source_file = b.path("packages/yuku/src/spec/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "util", .module = util }},
    });
    const parser = b.createModule(.{
        .root_source_file = b.path("packages/yuku/src/parser/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "util", .module = util },
            .{ .name = "spec", .module = spec },
            .{ .name = "codegen_options", .module = codegen_options },
        },
    });
    spec.addImport("parser", parser);
    return parser;
}

const PackageSet = struct {
    yuku: *Module,
    js_rewriter: *Module,
    zss: *Module,
    rem: *Module,
    parse_domain: *Module,
    set_cookie: *Module,
    semver: *Module,
    deepmerge: *Module,
    codec: *Module,
    wasm_abi: *Module,
};

fn createPackages(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
) PackageSet {
    const yuku = createYukuParser(b, target, optimize);
    const js_rewriter = b.createModule(.{
        .root_source_file = b.path("packages/rewriters/js/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "yuku", .module = yuku }},
    });
    const zss = b.createModule(.{
        .root_source_file = b.path("packages/rewriters/zss/src/zss.zig"),
        .target = target,
        .optimize = optimize,
    });
    const rem = b.createModule(.{
        .root_source_file = b.path("packages/rewriters/rem/src/rem.zig"),
        .target = target,
        .optimize = optimize,
    });
    const parse_domain = b.createModule(.{
        .root_source_file = b.path("packages/parse-domain/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const set_cookie = b.createModule(.{
        .root_source_file = b.path("packages/set-cookie-parser/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const semver = b.createModule(.{
        .root_source_file = b.path("packages/semver/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const deepmerge = b.createModule(.{
        .root_source_file = b.path("packages/deepmerge/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const codec = b.createModule(.{
        .root_source_file = b.path("packages/codec/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const wasm_abi = b.createModule(.{
        .root_source_file = b.path("packages/rewriters/wasm/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "js_rewriter", .module = js_rewriter },
            .{ .name = "zss", .module = zss },
            .{ .name = "rem", .module = rem },
            .{ .name = "parse_domain", .module = parse_domain },
            .{ .name = "set_cookie", .module = set_cookie },
            .{ .name = "semver", .module = semver },
            .{ .name = "deepmerge", .module = deepmerge },
            .{ .name = "codec", .module = codec },
        },
    });
    return .{
        .yuku = yuku,
        .js_rewriter = js_rewriter,
        .zss = zss,
        .rem = rem,
        .parse_domain = parse_domain,
        .set_cookie = set_cookie,
        .semver = semver,
        .deepmerge = deepmerge,
        .codec = codec,
        .wasm_abi = wasm_abi,
    };
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const native = createPackages(b, target, optimize);

    // Unified test step covering every Zig rewriter and client package
    const test_step = b.step("test", "Run all Zig unit tests");

    const test_modules = [_]struct { name: []const u8, mod: *Module }{
        .{ .name = "test-js", .mod = native.js_rewriter },
        .{ .name = "test-zss", .mod = native.zss },
        .{ .name = "test-rem", .mod = native.rem },
        .{ .name = "test-parse-domain", .mod = native.parse_domain },
        .{ .name = "test-set-cookie", .mod = native.set_cookie },
        .{ .name = "test-semver", .mod = native.semver },
        .{ .name = "test-deepmerge", .mod = native.deepmerge },
        .{ .name = "test-codec", .mod = native.codec },
        .{ .name = "test-wasm-abi", .mod = native.wasm_abi },
    };

    for (test_modules) |tm| {
        const t = b.addTest(.{ .root_module = tm.mod });
        const run_t = b.addRunArtifact(t);
        run_t.setCwd(b.path("."));
        test_step.dependOn(&run_t.step);
        b.step(tm.name, b.fmt("Run {s} unit tests", .{tm.name})).dependOn(&run_t.step);
    }

    // Native JS rewriter CLI helper (for verifying fixtures and offline throughput)
    const js_cli = b.addExecutable(.{
        .name = "sj-js-rewrite",
        .root_module = b.createModule(.{
            .root_source_file = b.path("packages/rewriters/js/cli.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "js_rewriter", .module = native.js_rewriter },
            },
        }),
    });
    b.step("js-cli", "Build native JS rewriter CLI").dependOn(&b.addInstallArtifact(js_cli, .{}).step);

    // Native Zig benchmarker & WPT compliance runner (`sj-bench`, ReleaseFast across all rewriters)
    const fast_native = createPackages(b, target, .fast);
    const bench_mod = b.createModule(.{
        .root_source_file = b.path("packages/bench/main.zig"),
        .target = target,
        .optimize = .fast,
        .imports = &.{
            .{ .name = "js_rewriter", .module = fast_native.js_rewriter },
            .{ .name = "zss", .module = fast_native.zss },
            .{ .name = "rem", .module = fast_native.rem },
            .{ .name = "codec", .module = fast_native.codec },
        },
    });
    const bench_exe = b.addExecutable(.{
        .name = "sj-bench",
        .root_module = bench_mod,
    });
    b.step("bench-build", "Build sj-bench executable").dependOn(&b.addInstallArtifact(bench_exe, .{}).step);

    const run_bench = b.addRunArtifact(bench_exe);
    run_bench.setCwd(b.path(".."));
    run_bench.addPassthruArgs();
    b.step("bench", "Run sj-bench (pass args after --)").dependOn(&run_bench.step);

    const run_wpt = b.addRunArtifact(bench_exe);
    run_wpt.setCwd(b.path(".."));
    run_wpt.addArgs(&.{ "run", "--scenarios", "wpt,fidelity" });
    run_wpt.addPassthruArgs();
    b.step("wpt", "Run sj-bench WPT & fidelity compliance suite").dependOn(&run_wpt.step);

    const bench_test_mod = b.createModule(.{
        .root_source_file = b.path("packages/bench/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "js_rewriter", .module = native.js_rewriter },
            .{ .name = "zss", .module = native.zss },
            .{ .name = "rem", .module = native.rem },
            .{ .name = "codec", .module = native.codec },
        },
    });
    const bench_tests = b.addTest(.{ .root_module = bench_test_mod });
    const run_bench_tests = b.addRunArtifact(bench_tests);
    run_bench_tests.setCwd(b.path(".."));
    b.step("test-bench", "Run sj-bench unit tests").dependOn(&run_bench_tests.step);
    test_step.dependOn(&run_bench_tests.step);

    // Unified WASM binary: dist/scramjet.wasm (wasm32-freestanding + simd128, ReleaseFast, stripped)
    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
        .cpu_model = .{ .explicit = &std.Target.wasm.cpu.mvp },
        .cpu_features_add = std.Target.wasm.featureSet(&.{ .simd128, .bulk_memory, .sign_ext, .mutable_globals }),
    });
    const wasm_pkgs = createPackages(b, wasm_target, .fast);
    wasm_pkgs.wasm_abi.strip = true;

    const wasm_exe = b.addExecutable(.{
        .name = "scramjet",
        .root_module = wasm_pkgs.wasm_abi,
    });
    wasm_exe.entry = .disabled;
    wasm_exe.rdynamic = true;
    wasm_exe.stack_size = 2 * 1024 * 1024;

    const install_wasm = b.addInstallArtifact(wasm_exe, .{
        .dest_dir = .{ .override = .{ .custom = "dist" } },
    });
    const wasm_step = b.step("wasm", "Build unified dist/scramjet.wasm (wasm32+simd128)");
    wasm_step.dependOn(&install_wasm.step);
    b.getInstallStep().dependOn(&install_wasm.step);
}
