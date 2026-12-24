/// A ring of pictures in shared memory (plans/01-protocol.md §4.5), which
/// the server fills while the client reads.  Emacs takes the pictures from
/// the thread that draws its frames, through the canvas source `source`
/// (canvas-source.h in the sources of an Emacs that has
/// `gpu-canvas-set-source`).
const std = @import("std");
const Allocator = std.mem.Allocator;
const Shm = @import("shm.zig");
const View = @import("View.zig");
const posix = @import("posix_c");

const Ring = @This();

/// What the server says about the segment.
pub const Layout = struct {
    slots: u32,
    offset: u32,
    slot_size: u32,
    stride: u32,
    width: u32,
    height: u32,

    const max_slots = 32;

    /// Whether a segment of SIZE bytes holds the slots, and they can be
    /// textures where they are.
    fn fits(self: Layout, size: usize) bool {
        const page = 16384;
        return self.slots >= 2 and self.slots <= max_slots and
            self.width >= 1 and self.height >= 1 and
            self.offset >= page and self.offset % page == 0 and
            self.slot_size % page == 0 and self.stride % 256 == 0 and
            self.stride >= @as(u64, self.width) * 4 and
            self.slot_size >= @as(u64, self.stride) * self.height and
            size >= @as(u64, self.offset) + @as(u64, self.slots) * self.slot_size;
    }
};

/// struct emacs_canvas_picture
pub const Picture = extern struct {
    serial: u64,
    pixels: [*]const u8,
    width: c_int,
    height: c_int,
    stride: usize,
    slot: u32,
};

/// struct emacs_canvas_source
pub const Source = extern struct {
    magic: u32 = 0x63767331,
    size: u32 = @sizeOf(Source),
    data: *Ring,
    memory: *const anyopaque,
    memory_size: usize,
    ref: *const fn (*Ring) callconv(.c) void = &sourceRef,
    unref: *const fn (*Ring) callconv(.c) void = &sourceUnref,
    newest: *const fn (*Ring) callconv(.c) u64 = &sourceNewest,
    acquire: *const fn (*Ring, *Picture) callconv(.c) bool = &sourceAcquire,
    release: *const fn (*Ring, u32) callconv(.c) void = &sourceRelease,
};

alloc: Allocator,
refs: std.atomic.Value(u32) = .init(1),
shm: Shm,
layout: Layout,
source: Source,
/// Guards `held` and the bits of `busy` that go with it.
lock: posix.pthread_mutex_t,
/// How often each slot is taken.
held: [Layout.max_slots]u8 = @splat(0),

/// Take over SHM, a writable mapping, unless there is an error.
pub fn create(alloc: Allocator, shm: Shm, layout: Layout) error{ OutOfMemory, BadLayout }!*Ring {
    if (!layout.fits(shm.size)) return error.BadLayout;
    const self = try alloc.create(Ring);
    self.* = .{
        .alloc = alloc,
        .shm = shm,
        .layout = layout,
        .source = .{ .data = self, .memory = shm.base, .memory_size = shm.size },
        .lock = undefined,
    };
    _ = posix.pthread_mutex_init(&self.lock, null);
    return self;
}

pub fn ref(self: *Ring) void {
    _ = self.refs.fetchAdd(1, .monotonic);
}

pub fn unref(self: *Ring) void {
    if (self.refs.fetchSub(1, .acq_rel) != 1) return;
    _ = posix.pthread_mutex_destroy(&self.lock);
    self.shm.close();
    self.alloc.destroy(self);
}

fn newestWord(self: *const Ring) *const u64 {
    return @ptrCast(@alignCast(self.shm.base));
}

fn busyWord(self: *const Ring) *u32 {
    return @ptrCast(@alignCast(@constCast(self.shm.base + 8)));
}

/// The serial of the newest picture, 0 before the first.
pub fn newest(self: *const Ring) u64 {
    return @atomicLoad(u64, self.newestWord(), .seq_cst) >> 8;
}

/// The newest picture, which stays as it is until `release` of its slot.
pub fn take(self: *Ring) ?Picture {
    _ = posix.pthread_mutex_lock(&self.lock);
    defer _ = posix.pthread_mutex_unlock(&self.lock);
    while (true) {
        const word = @atomicLoad(u64, self.newestWord(), .seq_cst);
        const slot: u32 = @intCast(word & 0xff);
        if (word == 0 or slot >= self.layout.slots) return null;
        const bit = @as(u32, 1) << @intCast(slot);
        _ = @atomicRmw(u32, self.busyWord(), .Or, bit, .seq_cst);
        // The server may have begun to write to the slot before it saw the
        // bit, but only after it had published another picture.
        if (@atomicLoad(u64, self.newestWord(), .seq_cst) == word) {
            self.held[slot] += 1;
            return .{
                .serial = word >> 8,
                .pixels = self.shm.base + self.layout.offset + @as(usize, slot) * self.layout.slot_size,
                .width = @intCast(self.layout.width),
                .height = @intCast(self.layout.height),
                .stride = self.layout.stride,
                .slot = slot,
            };
        }
        if (self.held[slot] == 0) _ = @atomicRmw(u32, self.busyWord(), .And, ~bit, .seq_cst);
    }
}

pub fn release(self: *Ring, slot: u32) void {
    _ = posix.pthread_mutex_lock(&self.lock);
    defer _ = posix.pthread_mutex_unlock(&self.lock);
    self.held[slot] -= 1;
    if (self.held[slot] == 0)
        _ = @atomicRmw(u32, self.busyWord(), .And, ~(@as(u32, 1) << @intCast(slot)), .seq_cst);
}

/// Whether TARGET has the size of the pictures.
pub fn matches(self: *const Ring, target: View.Target) bool {
    return target.width == self.layout.width and target.height == self.layout.height;
}

/// Copy the newest picture to TARGET, which has the size of the pictures.
/// Returns false if there is none yet.
pub fn copyTo(self: *Ring, target: View.Target) bool {
    const picture = self.take() orelse return false;
    defer self.release(picture.slot);
    const width: usize = self.layout.width;
    for (0..self.layout.height) |row| {
        const from = picture.pixels[row * picture.stride ..][0 .. width * 4];
        @memcpy(std.mem.sliceAsBytes(target.pixels[row * width ..][0..width]), from);
    }
    return true;
}

fn sourceRef(self: *Ring) callconv(.c) void {
    self.ref();
}

fn sourceUnref(self: *Ring) callconv(.c) void {
    self.unref();
}

fn sourceNewest(self: *Ring) callconv(.c) u64 {
    return self.newest();
}

fn sourceAcquire(self: *Ring, picture: *Picture) callconv(.c) bool {
    picture.* = self.take() orelse return false;
    return true;
}

fn sourceRelease(self: *Ring, slot: u32) callconv(.c) void {
    self.release(slot);
}

/// Finalizer of the user-ptr that Emacs gets for `source`.
pub fn finalizeSource(ptr: ?*anyopaque) callconv(.c) void {
    const source: *Source = @ptrCast(@alignCast(ptr orelse return));
    source.data.unref();
}
