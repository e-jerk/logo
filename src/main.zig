const std = @import("std");
const metal = @import("metal");
const metal_shader = @import("metal_shader");

const Params = extern struct {
    width: u32,
    height: u32,
    time: f32,
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Parse args
    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.skip(); // skip program name

    var animated = false;
    var output_path: []const u8 = "logo.png";

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--animated") or std.mem.eql(u8, arg, "-a")) {
            animated = true;
            output_path = "logo-animated.png";
        } else {
            output_path = arg;
        }
    }

    // Config based on mode
    const width: u32 = if (animated) 512 else 500;
    const height: u32 = width;
    const num_frames: u32 = if (animated) 61 else 1;  // Renders 61, ping-pong produces 120 total
    const fps: u16 = 60;
    const frame_time: f32 = if (animated) 0.0 else 1.0;

    if (animated) {
        std.debug.print("Generating {d}x{d} animated logo ({d} frames, ping-pong @ {d} fps)...\n", .{ width, height, num_frames, fps });
    } else {
        std.debug.print("Generating {d}x{d} static logo...\n", .{ width, height });
    }

    // Initialize Metal
    const device = metal.createSystemDefaultDevice() orelse {
        std.debug.print("Error: Metal is not supported on this device\n", .{});
        return error.MetalNotSupported;
    };
    defer device.release();

    // Compile the Metal shader at runtime
    const source_ns = metal.NSString.stringWithUTF8String(metal_shader.EMBEDDED_SHADER.ptr);

    const library = device.newLibraryWithSourceOptionsError(source_ns, null, null) orelse {
        std.debug.print("Error: Failed to compile Metal shader\n", .{});
        return error.LibraryCompileFailed;
    };
    defer library.release();

    // Get the kernel function
    const func_name = metal.NSString.stringWithUTF8String("generateLogo");
    const function = library.newFunctionWithName(func_name) orelse {
        std.debug.print("Error: Failed to find generateLogo function\n", .{});
        return error.FunctionNotFound;
    };
    defer function.release();

    // Create compute pipeline
    const pipeline = device.newComputePipelineStateWithFunctionError(function, null) orelse {
        std.debug.print("Error: Failed to create compute pipeline\n", .{});
        return error.PipelineCreationFailed;
    };
    defer pipeline.release();

    // Create output buffer for pixel data (RGBA, 4 bytes per pixel)
    const buffer_size: c_ulong = width * height * 4;
    const output_buffer = device.newBufferWithLengthOptions(buffer_size, .MTLResourceStorageModeManaged) orelse {
        std.debug.print("Error: Failed to create output buffer\n", .{});
        return error.BufferCreationFailed;
    };
    defer output_buffer.release();

    // Create params buffer
    const params_buffer = device.newBufferWithLengthOptions(@sizeOf(Params), .MTLResourceStorageModeManaged) orelse {
        std.debug.print("Error: Failed to create params buffer\n", .{});
        return error.BufferCreationFailed;
    };
    defer params_buffer.release();

    // Create command queue
    const command_queue = device.newCommandQueue() orelse {
        std.debug.print("Error: Failed to create command queue\n", .{});
        return error.CommandQueueCreationFailed;
    };
    defer command_queue.release();

    // Generate all frames
    var frames = try allocator.alloc([]u8, num_frames);
    defer {
        for (frames) |frame| {
            allocator.free(frame);
        }
        allocator.free(frames);
    }

    for (0..num_frames) |frame_idx| {
        const time: f32 = if (num_frames == 1)
            frame_time
        else
            @as(f32, @floatFromInt(frame_idx)) / @as(f32, @floatFromInt(num_frames));

        // Set params
        const params_ptr: *Params = @ptrCast(@alignCast(params_buffer.contents()));
        params_ptr.* = .{ .width = width, .height = height, .time = time };

        const command_buffer = command_queue.commandBuffer() orelse {
            std.debug.print("Error: Failed to create command buffer\n", .{});
            return error.CommandBufferCreationFailed;
        };

        // Create compute encoder
        const encoder = command_buffer.computeCommandEncoder() orelse {
            std.debug.print("Error: Failed to create compute encoder\n", .{});
            return error.EncoderCreationFailed;
        };

        encoder.setComputePipelineState(pipeline);
        encoder.setBufferOffsetAtIndex(output_buffer, 0, 0);
        encoder.setBufferOffsetAtIndex(params_buffer, 0, 1);

        // Calculate thread groups
        const thread_group_size = metal.MTLSize{
            .width = 16,
            .height = 16,
            .depth = 1,
        };
        const thread_groups = metal.MTLSize{
            .width = (width + 15) / 16,
            .height = (height + 15) / 16,
            .depth = 1,
        };

        encoder.dispatchThreadgroupsThreadsPerThreadgroup(thread_groups, thread_group_size);
        encoder.endEncoding();

        // Execute and wait
        command_buffer.commit();
        command_buffer.waitUntilCompleted();

        // Copy pixel data
        const pixel_data: [*]u8 = @ptrCast(output_buffer.contents());
        frames[frame_idx] = try allocator.alloc(u8, width * height * 4);
        @memcpy(frames[frame_idx], pixel_data[0 .. width * height * 4]);

        if (num_frames > 1) {
            std.debug.print("\rGenerating frame {d}/{d}...", .{ frame_idx + 1, num_frames });
        }
    }

    if (num_frames > 1) {
        std.debug.print("\n", .{});
    }

    // Write PNG file
    if (animated) {
        try writeApng(allocator, output_path, frames, width, height, fps);
    } else {
        try writePng(allocator, output_path, frames[0], width, height);
    }

    std.debug.print("Logo saved to: {s}\n", .{output_path});

    // Print file size
    const file = try std.fs.cwd().openFile(output_path, .{});
    defer file.close();
    const stat = try file.stat();
    const size_kb = @as(f64, @floatFromInt(stat.size)) / 1024.0;
    if (size_kb > 1024) {
        std.debug.print("File size: {d:.1} MB\n", .{size_kb / 1024.0});
    } else {
        std.debug.print("File size: {d:.1} KB\n", .{size_kb});
    }
}

fn writePng(allocator: std.mem.Allocator, path: []const u8, frame: []u8, width: u32, height: u32) !void {
    var png_data = std.ArrayListUnmanaged(u8){};
    defer png_data.deinit(allocator);

    // PNG signature
    try png_data.appendSlice(allocator, "\x89PNG\r\n\x1a\n");

    // IHDR chunk
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type (RGBA)
    ihdr[10] = 0; // compression method
    ihdr[11] = 0; // filter method
    ihdr[12] = 0; // interlace method
    try writeChunk(allocator, &png_data, "IHDR", &ihdr);

    // Prepare raw data with filter bytes
    const raw_size = height * (1 + width * 4);
    var raw_data = try allocator.alloc(u8, raw_size);
    defer allocator.free(raw_data);

    var idx: usize = 0;
    for (0..height) |y| {
        raw_data[idx] = 0; // filter type: none
        idx += 1;
        const row_start = y * width * 4;
        @memcpy(raw_data[idx..][0 .. width * 4], frame[row_start..][0 .. width * 4]);
        idx += width * 4;
    }

    // Compress with zlib stored blocks
    var compressed = std.ArrayListUnmanaged(u8){};
    defer compressed.deinit(allocator);
    try zlibCompress(allocator, &compressed, raw_data);

    try writeChunk(allocator, &png_data, "IDAT", compressed.items);

    // IEND chunk
    try writeChunk(allocator, &png_data, "IEND", &[_]u8{});

    // Write the file
    var file = try std.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(png_data.items);
}

fn writeApng(allocator: std.mem.Allocator, path: []const u8, frames: [][]u8, width: u32, height: u32, fps: u16) !void {
    var png_data = std.ArrayListUnmanaged(u8){};
    defer png_data.deinit(allocator);

    // PNG signature
    try png_data.appendSlice(allocator, "\x89PNG\r\n\x1a\n");

    // IHDR chunk
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type (RGBA)
    ihdr[10] = 0; // compression method
    ihdr[11] = 0; // filter method
    ihdr[12] = 0; // interlace method
    try writeChunk(allocator, &png_data, "IHDR", &ihdr);

    // Ping-pong: 3x first frame + forward (0 to N-1) + 3x last frame + reverse (N-2 to 1)
    const delay_frames: u32 = 3;  // Show first/last frame 3 times
    const total_frames: u32 = @intCast(delay_frames + frames.len + delay_frames + frames.len - 2);

    // acTL chunk (animation control) - APNG extension
    var actl: [8]u8 = undefined;
    std.mem.writeInt(u32, actl[0..4], total_frames, .big); // num_frames
    std.mem.writeInt(u32, actl[4..8], 0, .big); // num_plays (0 = infinite)
    try writeChunk(allocator, &png_data, "acTL", &actl);

    var sequence_number: u32 = 0;
    var output_frame_idx: u32 = 0;

    const raw_size = height * (1 + width * 4);
    var raw_data = try allocator.alloc(u8, raw_size);
    defer allocator.free(raw_data);

    // Write frames: 3x frame 0, forward, 3x last frame, reverse
    const forward_end = delay_frames + frames.len;
    const end_delay_end = forward_end + delay_frames;

    for (0..total_frames) |i| {
        // Calculate source frame index
        const source_idx: usize = if (i < delay_frames)
            0  // Start delay: show first frame 3 times
        else if (i < forward_end)
            i - delay_frames  // Forward: 0, 1, 2, ..., N-1
        else if (i < end_delay_end)
            frames.len - 1  // End delay: show last frame 3 times
        else
            end_delay_end + frames.len - 2 - i;  // Reverse: N-2, N-3, ..., 1

        const frame = frames[source_idx];

        // fcTL chunk (frame control)
        var fctl: [26]u8 = undefined;
        std.mem.writeInt(u32, fctl[0..4], sequence_number, .big);
        sequence_number += 1;
        std.mem.writeInt(u32, fctl[4..8], width, .big);
        std.mem.writeInt(u32, fctl[8..12], height, .big);
        std.mem.writeInt(u32, fctl[12..16], 0, .big); // x_offset
        std.mem.writeInt(u32, fctl[16..20], 0, .big); // y_offset
        std.mem.writeInt(u16, fctl[20..22], 1, .big); // delay_num
        std.mem.writeInt(u16, fctl[22..24], fps, .big); // delay_den (fps)
        fctl[24] = 0; // dispose_op (none)
        fctl[25] = 0; // blend_op (source)
        try writeChunk(allocator, &png_data, "fcTL", &fctl);

        // Prepare raw data with filter bytes
        var idx: usize = 0;
        for (0..height) |y| {
            raw_data[idx] = 0; // filter type: none
            idx += 1;
            const row_start = y * width * 4;
            @memcpy(raw_data[idx..][0 .. width * 4], frame[row_start..][0 .. width * 4]);
            idx += width * 4;
        }

        var compressed = std.ArrayListUnmanaged(u8){};
        defer compressed.deinit(allocator);
        try zlibCompress(allocator, &compressed, raw_data);

        if (output_frame_idx == 0) {
            try writeChunk(allocator, &png_data, "IDAT", compressed.items);
        } else {
            var fdat = std.ArrayListUnmanaged(u8){};
            defer fdat.deinit(allocator);

            var seq_bytes: [4]u8 = undefined;
            std.mem.writeInt(u32, &seq_bytes, sequence_number, .big);
            sequence_number += 1;
            try fdat.appendSlice(allocator, &seq_bytes);
            try fdat.appendSlice(allocator, compressed.items);

            try writeChunk(allocator, &png_data, "fdAT", fdat.items);
        }
        output_frame_idx += 1;
    }

    // IEND chunk
    try writeChunk(allocator, &png_data, "IEND", &[_]u8{});

    // Write the file
    var file = try std.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(png_data.items);
}

fn zlibCompress(allocator: std.mem.Allocator, output: *std.ArrayListUnmanaged(u8), data: []const u8) !void {
    // Zlib header (RFC 1950) - stored blocks
    const cmf: u8 = 0x78;
    const flg: u8 = 0x01;
    try output.appendSlice(allocator, &.{ cmf, flg });

    // Deflate stored blocks (RFC 1951)
    var remaining = data;
    while (remaining.len > 0) {
        const chunk_len = @min(remaining.len, 65535);
        const is_final: u8 = if (remaining.len <= 65535) 1 else 0;

        try output.append(allocator, is_final);

        const len: u16 = @intCast(chunk_len);
        const nlen: u16 = ~len;
        try output.appendSlice(allocator, &.{
            @truncate(len),
            @truncate(len >> 8),
            @truncate(nlen),
            @truncate(nlen >> 8),
        });

        try output.appendSlice(allocator, remaining[0..chunk_len]);
        remaining = remaining[chunk_len..];
    }

    // Adler-32 checksum
    const adler = adler32(data);
    try output.appendSlice(allocator, &.{
        @truncate(adler >> 24),
        @truncate(adler >> 16),
        @truncate(adler >> 8),
        @truncate(adler),
    });
}

fn adler32(data: []const u8) u32 {
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |byte| {
        a = (a + byte) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

fn writeChunk(allocator: std.mem.Allocator, list: *std.ArrayListUnmanaged(u8), chunk_type: *const [4]u8, data: []const u8) !void {
    var len_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_bytes, @intCast(data.len), .big);
    try list.appendSlice(allocator, &len_bytes);

    try list.appendSlice(allocator, chunk_type);
    try list.appendSlice(allocator, data);

    var crc = std.hash.Crc32.init();
    crc.update(chunk_type);
    crc.update(data);
    var crc_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_bytes, crc.final(), .big);
    try list.appendSlice(allocator, &crc_bytes);
}
