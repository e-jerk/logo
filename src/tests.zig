const std = @import("std");
const metal = @import("metal");
const metal_shader = @import("metal_shader");

test "metal shader compiles successfully" {
    const device = metal.createSystemDefaultDevice() orelse {
        std.debug.print("Skipping test: Metal not available on this platform\n", .{});
        return;
    };
    defer device.release();

    const source_ns = metal.NSString.stringWithUTF8String(metal_shader.EMBEDDED_SHADER.ptr);

    const library = device.newLibraryWithSourceOptionsError(source_ns, null, null);

    if (library == null) {
        std.debug.print("Metal shader compilation failed\n", .{});
        return error.ShaderCompilationFailed;
    }
    defer library.?.release();
}

test "generateLogo kernel function exists" {
    const device = metal.createSystemDefaultDevice() orelse {
        std.debug.print("Skipping test: Metal not available on this platform\n", .{});
        return;
    };
    defer device.release();

    const source_ns = metal.NSString.stringWithUTF8String(metal_shader.EMBEDDED_SHADER.ptr);

    const library = device.newLibraryWithSourceOptionsError(source_ns, null, null) orelse {
        return error.ShaderCompilationFailed;
    };
    defer library.release();

    const func_name = metal.NSString.stringWithUTF8String("generateLogo");
    const function = library.newFunctionWithName(func_name) orelse {
        std.debug.print("generateLogo kernel function not found in shader\n", .{});
        return error.KernelFunctionNotFound;
    };
    defer function.release();
}

test "compute pipeline can be created" {
    const device = metal.createSystemDefaultDevice() orelse {
        std.debug.print("Skipping test: Metal not available on this platform\n", .{});
        return;
    };
    defer device.release();

    const source_ns = metal.NSString.stringWithUTF8String(metal_shader.EMBEDDED_SHADER.ptr);

    const library = device.newLibraryWithSourceOptionsError(source_ns, null, null) orelse {
        return error.ShaderCompilationFailed;
    };
    defer library.release();

    const func_name = metal.NSString.stringWithUTF8String("generateLogo");
    const function = library.newFunctionWithName(func_name) orelse {
        return error.KernelFunctionNotFound;
    };
    defer function.release();

    const pipeline = device.newComputePipelineStateWithFunctionError(function, null) orelse {
        std.debug.print("Failed to create compute pipeline from shader\n", .{});
        return error.PipelineCreationFailed;
    };
    defer pipeline.release();
}
