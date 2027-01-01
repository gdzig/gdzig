//! GDExtension registration types and utilities.
//!
//! This module provides the types needed for registering classes, methods,
//! properties, and signals with Godot.

pub const InitializationLevel = enum(c_int) {
    core = 0,
    servers = 1,
    scene = 2,
    editor = 3,
};

/// Low-level registration pieces exposed for binding integration tests.
pub const testing = struct {
    const method = @import("extension/method.zig");
    pub const MethodConfig = method.MethodConfig;
    pub const argumentMetadataForType = method.argumentMetadataForType;
    pub const sanitizeMetadataForApi = method.sanitizeMetadataForApi;
    pub const simulateHotReload = class.simulateHotReload;
    pub const simulateHotReloadDisconnectingSignals = class.simulateHotReloadDisconnectingSignals;
    pub const activeMetadataLiveInstances = class.activeMetadataLiveInstances;
    pub const activeMetadataIsRegistered = class.activeMetadataIsRegistered;
};


const c = @import("gdextension");

pub const async = @import("extension/async.zig");

const class = @import("extension/class.zig");
pub const cachedClassTag = class.cachedClassTag;
pub const className = class.className;
pub const clearClassName = class.clearClassName;
pub const DestroyInstanceBinding = class.DestroyInstanceBinding;
pub const onInstanceBound = class.onInstanceBound;
pub const PropertyListInstanceBinding = class.PropertyListInstanceBinding;
pub const storeClassTag = class.storeClassTag;

pub const classdb_validation = @import("extension/classdb_validation.zig");

pub const dependency = @import("extension/dependency.zig");

pub const hot_reload = @import("extension/hot_reload.zig");

pub const Registry = @import("extension/Registry.zig");

pub const rpc = @import("extension/rpc.zig");

pub const thread_log = @import("extension/thread_log.zig");

pub const virtual_error = @import("extension/virtual_error.zig");
