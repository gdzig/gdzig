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
    pub const MethodConfig = @import("extension/method.zig").MethodConfig;
};

const c = @import("gdextension");

const class = @import("extension/class.zig");
pub const DestroyInstanceBinding = class.DestroyInstanceBinding;
pub const PropertyListInstanceBinding = class.PropertyListInstanceBinding;
pub const className = class.className;

pub const classdb_validation = @import("extension/classdb_validation.zig");

pub const Registry = @import("extension/Registry.zig");
