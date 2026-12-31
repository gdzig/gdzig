# HEAD

- **Fixed `Callable.bind` and `gdzig.general.str` crashes**: Both now read the native value Godot returns. Before, every call panicked with `attempt to use null value`.
- **Builtin vararg methods accept `Variant` arguments**: `Callable.bind`, `call`, `callDeferred`, `rpc`, `rpcId` and `Signal.emit` take a `Variant` as is. The caller still owns it.
- **Fixed crashes after an extension reload**: The entry point now creates a new registry on every load, so the editor can unload and load a `reloadable` extension again. Instance bindings no longer live in global memory pools that were freed on exit. On Godot 4.6 and later, an object that survives a reload also drops its old destroy binding, so `destroy()` works on it afterwards. `PropertyListInstanceBinding.cleanup()` and `DestroyInstanceBinding.cleanup()` are gone. A custom entry point must drop those calls and create its registry inside the entry point, before it registers classes.

- **Compile-time interface gates for minimum builds**: A `-Dgodot_compatibility_minimum` build now folds optional GDExtension interface availability at compile time. Interfaces absent at the floor become null fields with no lookup, and interfaces present at the floor are requested unconditionally. A 4.6 floor build therefore emits no lookups for the three 4.7-only interfaces, including `classdb_construct_object3`, `classdb_register_extension_class6`, and `variant_get_type_by_name`. Default builds keep the runtime version gate.

- **Measured GDExtension interface availability**: Compatibility metadata now records, per method table, the interface names each target release's own `gdextension_interface.h` lacks, plus a digest of the vendored header's sorted `@name` entries. The generated dispatch table probes `get_godot_version` once and gates every optional interface on the first measured release that provides it, so the three 4.7-only interfaces are requested on 4.7.x and skipped on 4.6.x (176 requests on 4.6.3, 179 on 4.7.2). Header `@since` tags are cross-checked against the measured window, and stale, dangling or contradictory evidence fails with named build errors. Verified 4.1 interfaces stay unconditional.

- **Fixed `_validateProperty` on extension classes**: Classes that declare the `_validateProperty` hook now compile. The hook signature is unchanged.

- **Custom extension class names**: `Registry.addClass` and `Registry.createClass` accept `.name` in their options to override the ClassDB name. This supports types whose Zig name is not stable, such as types returned from generic factory functions. The name is used for the class, its members, base classes, instance bindings, and downcasts.

- **Godot 4.6 runtime compatibility**: Bindings try the primary method hash, then compatibility hashes in API order. `Object.isClass`, `RichTextLabel.addImage`, and `RichTextLabel.updateImage` use runtime-selected marshaling for the changed 4.6 signatures. On 4.6, image dimensions truncate to integers and `.image_unit_em` maps to percent. `alt_text` is retained on both runtimes. `OptimizedTranslation.generate` returns initialized `false` on 4.6 (where the native method returns void), while still generating translations. Native CI runs the full suite on 4.6.3 and 4.7.2. The virtuals `OpenXRExtensionWrapper._on_register_metadata` and `PhysicsServer2DExtension._body_set_shape_as_one_way_collision` remain 4.7-only.

- **Fixed custom Resource refcounts on Godot 4.7+**: RefCounted/Resource extension classes now register Godot 4.7's `create_instance3` callback and return a Godot-owned reference when instantiated through ClassDB/GDScript, preventing the extra starting refcount and ObjectDB leaks when script references are dropped. Godot 4.4–4.6 remain supported through the deprecated `create_instance2` path, but this leak fix depends on the 4.7 ownership contract.
- **Breaking — type-selected scalar math**: The 62 fixed-arity `gdzig.math` helpers with scalar float/integer results now require a leading result type. Float-returning helpers accept `f32` or `f64` (for example, `gdzig.math.lerpAngle(f32, from, to, weight)`); integer-returning helpers accept `i32` or `i64` (for example, `gdzig.math.clampi(i32, value, min, max)`). Inputs are converted to Godot's `f64`/`i64` utility-function ABI and results are returned with the selected type. Existing untyped calls must add `f64` or `i64` to preserve their previous result type.
- **Updated dependencies**: Zig 0.14.1 and Godot 4.4 support
- **Fully commented bindgens**: All generated bindings include complete documentation from Godot's API for convenient ZLS hover docs
  - Comprehensive reference docs are also now available at https://gdzig.github.io/gdzig/
- **Eliminated `usingnamespace`**: Generated explicit methods for parent class functionality
  - Uses compile-time reflection to generate proper method forwarding
  - Cleaner namespace without implicit imports
- **Explicit casting system**: Replaced `anytype` polymorphism with explicit cast helpers
  - `godot.meta.upcast(T, value)` for safe upcasting to parent types
  - `godot.meta.downcast(T, value)` for checked downcasting to child types
  - Generated `T.upcast(value)` and `T.downcast(value)` helper methods on engine classes
  - No more implicit casting or `anytype` parameters
- **Type-safe enums and flags**: Generated proper Zig enum types and packed structs instead of integer constants
  - `Error.ok` instead of `OK` constant
  - `MouseButton.mouse_button_left` instead of `MOUSE_BUTTON_LEFT`
  - `KeyModifierMask{ .key_mask_shift = true }` instead of bitmask integers
- **Consistent camelCase naming**: Methods now follow Zig conventions (`setPosition` instead of `set_position`)
  - Virtual methods now follow the `_prefixedSnakeCase` convention.
- **Direct field access on builtin types**: Access fields directly instead of through methods
  - `color.r`, `color.g`, `color.b`, `color.a` instead of getter methods
  - `vector.x`, `vector.y`, `vector.z` for direct component access
- **Operator methods on builtin types**: Mathematical operations exposed as methods
  - `Vector2.add()`, `Vector2.subtract()`, `Vector2.multiply()` etc.
  - Consistent API across all vector and mathematical types
- **Opaque engine classes**: Engine classes are now opaque types making pointer semantics clear
  - `base: *Node` instead of `base: Node`
  - Clearer distinction between value types (builtins) and reference types (engine classes)
- **Modular namespace organization**: Classes, builtins, and globals are now organized into logical submodules
  - `godot.class.*` - All Godot classes (Node, Control, etc.)
  - `godot.builtin.*` - Core types (String, Vector2/3/4, Array, Dictionary, Color)
  - `godot.global.*` - Global enumerations and constants
  - `godot.general.*`, `godot.math.*`, `godot.random.*` - Utility functions
- **Better error messages**: Improved compile-time diagnostics with `godot.debug` assertions
- **Type introspection**: `godot.meta` module provides runtime type hierarchy inspection
- **Flexible header options**: Choose between generated, vendored, or custom headers
- **Improved bindgen**: Completely rewritten and more robust code generation that allowed us to implement all of the above
- **Fixed varcall return ownership**: A bound method returning a builtin (`Array`, `Dictionary`, `String`, etc.) now transfers ownership to the caller on both the `ptrcall` and `varcall` entry points; previously `varcall` copied the value into a `Variant` and leaked the callee's local
  - **Breaking**: if your method returned a *borrowed* builtin (one whose handle you kept and reused), that call was only correct on `varcall` before — it is now a double-free. Return a fresh copy instead of a borrowed handle
  - Full return contract: builtin returns are moved/adopted by the caller on both paths; `*RefCounted` object returns are borrowed on both paths (`Variant`/`varcall` and `ptrcall` both take their own reference for the caller, so the callee's is untouched)
- **Fixed varcall argument ownership**: builtin arguments (`Array`, `Dictionary`, `String`, etc.) are borrowed for the duration of a registered method call; gdzig releases the temporary value after the method returns
  - Do not call `deinit()` on an incoming method parameter
  - To mutate or retain an incoming builtin argument, use `.copy()` to create an owned local value and call `deinit()` on that copy when done
