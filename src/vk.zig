//! Minimal hand-written Vulkan + loader-layer definitions.
//! Only what the layer needs; layouts follow vulkan_core.h and vk_layer.h.

pub const Result = i32;
pub const SUCCESS: Result = 0;
pub const ERROR_INITIALIZATION_FAILED: Result = -3;

/// Dispatchable handles are pointers whose first word is the loader's dispatch table.
pub const Handle = ?*anyopaque;

pub const VoidFunction = ?*const fn () callconv(.c) void;
pub const GetInstanceProcAddr = *const fn (Handle, [*:0]const u8) callconv(.c) VoidFunction;
pub const GetDeviceProcAddr = *const fn (Handle, [*:0]const u8) callconv(.c) VoidFunction;
pub const GetPhysicalDeviceProcAddr = *const fn (Handle, [*:0]const u8) callconv(.c) VoidFunction;

pub const CreateInstance = *const fn (*const anyopaque, ?*const anyopaque, *Handle) callconv(.c) Result;
pub const DestroyInstance = *const fn (Handle, ?*const anyopaque) callconv(.c) void;
pub const CreateDevice = *const fn (Handle, *const anyopaque, ?*const anyopaque, *Handle) callconv(.c) Result;
pub const DestroyDevice = *const fn (Handle, ?*const anyopaque) callconv(.c) void;
pub const QueuePresentKHR = *const fn (Handle, *const anyopaque) callconv(.c) Result;

pub const STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO: i32 = 47;
pub const STRUCTURE_TYPE_LOADER_DEVICE_CREATE_INFO: i32 = 48;
pub const LAYER_LINK_INFO: i32 = 0;

pub const BaseInStructure = extern struct {
    sType: i32,
    pNext: ?*const BaseInStructure,
};

/// Leading fields of VkInstanceCreateInfo / VkDeviceCreateInfo.
pub const CreateInfoHeader = extern struct {
    sType: i32,
    pNext: ?*const BaseInStructure,
};

pub const LayerInstanceLink = extern struct {
    pNext: ?*LayerInstanceLink,
    pfnNextGetInstanceProcAddr: GetInstanceProcAddr,
    pfnNextGetPhysicalDeviceProcAddr: ?GetPhysicalDeviceProcAddr,
};

pub const LayerDeviceLink = extern struct {
    pNext: ?*LayerDeviceLink,
    pfnNextGetInstanceProcAddr: GetInstanceProcAddr,
    pfnNextGetDeviceProcAddr: GetDeviceProcAddr,
};

/// VkLayerInstanceCreateInfo; the union's first member is the only one we touch.
pub const LayerInstanceCreateInfo = extern struct {
    sType: i32,
    pNext: ?*const BaseInStructure,
    function: i32,
    pLayerInfo: ?*LayerInstanceLink,
};

/// VkLayerDeviceCreateInfo; same shape, device link.
pub const LayerDeviceCreateInfo = extern struct {
    sType: i32,
    pNext: ?*const BaseInStructure,
    function: i32,
    pLayerInfo: ?*LayerDeviceLink,
};

pub const NegotiateLayerInterface = extern struct {
    sType: i32,
    pNext: ?*anyopaque,
    loaderLayerInterfaceVersion: u32,
    pfnGetInstanceProcAddr: ?GetInstanceProcAddr,
    pfnGetDeviceProcAddr: ?GetDeviceProcAddr,
    pfnGetPhysicalDeviceProcAddr: ?GetPhysicalDeviceProcAddr,
};

/// The loader dispatch pointer shared by an object and everything created from it.
pub fn dispatchKey(h: Handle) usize {
    const p: *const usize = @ptrCast(@alignCast(h.?));
    return p.*;
}
