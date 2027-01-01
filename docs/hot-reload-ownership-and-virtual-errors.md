# Hot Reload, Memory Ownership, and Virtual Function Errors

## Scope and goals

This document describes the design and integration of three core runtime capabilities in GDZig (targeting Zig 0.17.1 and Godot 4.1–4.8):

1. **Hot reload and unload safety**: a default `recreate_instance_func`, state preservation that is safe across structural evolution, a fix for reload crashes (#302), and a fix for class metadata being released too early during unload (#257).
2. **Convenient memory ownership wrappers**: RAII guards (`Owned`/`AutoDeinit`, `Ref`, `Scope`, `FixedScope`/`StackScope`) for Godot builtin types with destructors (`String`, `StringName`, `NodePath`, `Array`, `Dictionary`, `Callable`, `Signal`, `Packed*Array`, `Variant`) and for `RefCounted` objects.
3. **Virtual function and ptrcall error reporting**: capture Zig error unions inside Godot's fixed C ABI (`GDExtensionClassCallVirtual` / `GDExtensionClassMethodPtrCall`), report them through Godot's `print_error_with_message` (the underlying engine interface of `push_error`) and a thread-local last-error slot, and write back an ABI-safe default return value.

These capabilities are implemented in three independently compilable modules, each with its own unit tests:

- `src/extension/hot_reload.zig`
- `src/owned.zig`
- `src/extension/virtual_error.zig`

These modules are integrated with the runtime (`Registry.zig`, `class.zig`, `entrypoint.zig`, `method.zig`, `vtable.zig`, `Object.mixin.zig`, `ClassDb.mixin.zig`, `gdzig.mixin.zig`).

---

## 1. Hot reload and unload safety (#302, #257)

### Root cause analysis

1. **Reload crash (#302) — stale DLL callback pointers left on a live Godot `Object`**:
   - During hot-reload preparation (`GDExtension::prepare_reload`), Godot calls `free_instance_func` on every live extension instance, but does **not** destroy the underlying C++ `Object`.
   - The old `class.zig:destroyImpl` called `DestroyInstanceBinding.get(obj)`, attaching a pool-allocated instance binding to the live `Object`. The binding's `free_callback` pointed into the old DLL code segment, and `destroy_meta.engine_destroying = true` remained on the object permanently.
   - The old `Object.mixin.zig:setInstance` attached an instance binding keyed by `typeToken(T)`, whose `callbacks` also lived in the old DLL. `destroyImpl` never called `raw.objectFreeInstanceBinding` to unbind them, so after the old DLL was unloaded those function pointers became dangling, and a later access or destructor crashed.
   - The old `entrypoint.zig:exit` called `DestroyInstanceBinding.cleanup()` and `PropertyListInstanceBinding.cleanup()` (running `pool.deinit(allocator); assert(gpa.deinit() == .ok);`), which asserted or freed a memory pool still in use while hot-reload objects still held bindings.
   - A class that did not write `pub fn recreate` registered `recreate_instance_func` as `null`, so Godot could not rebuild the instance during hot reload.

2. **Class metadata released too early during unload (#257) — `class_userdata` freed before instances or registration had finished**:
   - The old `Registry.createClass` allocated `stored_userdata`, passed to Godot as `class_userdata`, in `registry.arena`.
   - The old `Registry.exit(level)` only ran the user `Callbacks.exit_fn` and never automatically unregistered classes by level. If the extension omitted the optional `pub fn unregister`, classes remained in Godot `ClassDB` after `registry.deinit()` released `registry.arena`.
   - Even when `extension.unregister` was implemented, the old `entrypoint.zig` called it only once when `level == minimum_initialization_level` (default `.scene`) and immediately ran `registry.deinit()`, releasing `registry.arena` and setting `registry.*` to `undefined`. If a `Resource`/`RefCounted` cached in `ResourceCache`, or an orphaned `Object`, was destroyed later at `DEINITIALIZATION_LEVEL_SERVERS`/`CORE` or during `ObjectDB::cleanup`, Godot then called `free_instance_func(class_userdata, inst)` and dereferenced the freed `class_userdata`, causing a use-after-free crash.
   - The old `class.zig:TypeRegistration` did not clear the cached `class_name` and `registered` flag during unregistration, leaving stale state across repeated load/unload.

### Core architecture (implemented in `src/extension/hot_reload.zig`)

- **`DestroyGuard`**: replaces the old heap- and Godot-instance-binding-based `DestroyInstanceBinding` with a `threadlocal` fixed-capacity stack that records the `(object, phase)` destruction frame currently in progress on this thread (`user_destroying` / `engine_destroying`). Because reentry between `Object.destroy()` and `free_instance_func` happens synchronously on the same thread call stack, no instance binding needs to be attached to the engine `Object`, and no heap allocation is required.
- **`PredeleteTracker`**: a `threadlocal` set that marks an object when `Object.NOTIFICATION_PREDELETE` is received. `destroyImpl` uses `PredeleteTracker.consume(obj)` to distinguish permanent destruction (`~Object()` sends `NOTIFICATION_PREDELETE` first, so the snapshot is skipped for zero overhead) from hot-reload destruction (no `NOTIFICATION_PREDELETE`, so a field-state snapshot is taken before `T.destroy`).
- **`ClassMetadata(Userdata)`**: an atomic reference-counted structure allocated directly on the persistent backing allocator (`registry.allocator`, not `registry.arena`). The initial `ref_count = 1` represents the ClassDB registration itself. Each bound instance increments or decrements the count through `retainInstance()` / `releaseInstance()`. `unregister()` releases the registration reference idempotently, and the metadata destroys itself only when the class has been unregistered **and** `liveInstances() == 0`, which fixes #257.
- **`unregisterLevel`**: automatically unregisters every class at a given `InitializationLevel` that has not yet been unregistered, in descending inheritance depth `class.depthOf(T)`, and in reverse registration order (LIFO) within the same depth, so subclasses are always unregistered before their parents.
- **Default `recreate` and state preservation safe across structural evolution**:
  - Three instance reconstruction strategies (`recreateStrategy(T, Userdata)`):
    1. `.custom`: the class explicitly declares `pub fn recreate(...)`, and the user implementation is used (compatible with returning `*T` or `anyerror!*T`, and with 1-argument or 2-argument signatures).
    2. `.direct`: `Userdata` can provide an `Allocator` (`extractAllocator`), and every field except `base` (recursively supporting an embedded user base struct) and `Allocator` has a default value (`canDirectConstruct`). The instance is allocated and initialized in place, without creating a temporary Godot `Object`.
    3. `.create_and_rebind`: the fallback path calls `T.create(...)` to create an instance, unbinds and destroys the temporary `temp_obj` under `DestroyGuard.beginUserDestroy(temp_obj)` (while `base` still points at `temp_obj`, so `destroyImpl` skips `T.destroy`), and then calls `setRootBase(T, instance, obj)` to rebind to the live engine object.
  - State across DLL unload/reload is stored in `Object` metadata held by the Godot engine (`obj.setMeta("__gdzig_hot_reload_state", variant)` / `getMeta` / `removeMeta`). Memory contains no pointer into the old DLL, and the metadata key is deleted immediately after `recreate` restores state, so it does not pollute the editor inspector or `.tscn`/`.tres` serialization.
  - `saveState` / `restoreState` save scalars, enums, bit flags, nested plain data structs, Godot builtins (through `GodotDictionaryStore`), `Variant`, and `Owned(Inner)` into a `Dictionary`, keyed by field path (for example `"health"`, `"base.base_value"`, `"stats.stamina"`). After reload, new fields keep their new defaults, removed fields are ignored, and fields whose type changed fall back to the default without memory corruption.
  - Optional custom hooks `pub fn hotReloadSave(self: *const T, store: anytype)` and `pub fn hotReloadRestore(self: *T, store: anytype)` are supported. Declaring `pub const hot_reload_preserve_fields = false;` explicitly disables the automatic field snapshot.
- **Godot 4.8 instance-binding reattachment details (verified)**:
  - In Godot 4.8, `object_set_instance_binding` writes slot 0 only when the object's `_instance_bindings == nullptr`. If other bindings already exist, or if `object_free_instance_binding` was called earlier, a later `object_set_instance_binding` is a silent no-op.
  - Therefore `Object.setInstanceBindingOnly` checks `objectGetInstanceBinding(obj, token, null)` after calling `objectSetInstanceBinding`. If it is empty, it calls `objectGetInstanceBinding(obj, token, &callbacks)` through a thread-local handoff slot to trigger `create_callback` and write the new binding, so `asInstance(T)` and `downcast(*T, ...)` remain reliable across repeated reloads.

---

## 2. Convenient memory ownership wrappers (`src/owned.zig`)

### Design points

Every Godot builtin type with a destructor (`String`, `StringName`, `NodePath`, `Array`, `Dictionary`, `Callable`, `Signal`, all 10 `Packed*Array` types, and `Variant`) follows a uniform `deinit` and `copy`/`clone` convention (`Variant.deinit` takes `Self` by value; the others take `*Self`). `src/owned.zig` uses compile-time structural reflection to provide RAII tools with no external dependencies, and `src/gdzig.mixin.zig` re-exports them at the top level:

- **`Owned(T)` / `AutoDeinit(T)`** (plus the inference helpers `own` and `ownCopy`): an optional wrapper based on `inner: ?T`, providing `from`, `fromCopy`, `init`, `empty`, `isAlive`, `get`, `getMut`, `value`, `asOptional`, `clone`, `replace` (automatically `deinit`s the old value before writing the new one), `take`/`takeOptional` (moves ownership out and disarms a later `defer deinit()`), and idempotent `deinit()`.
- **`Ref(T)`** (plus `adoptRef`): a smart reference handle for `RefCounted` subclasses (`Resource`, `Image`, `Texture2d`, `FileAccess`, and so on), providing `adopt`, `adoptOptional`, `retain`, `clone`, `get`, `getOptional`, `replace`, `take`, `takeOptional`, and idempotent `deinit()` (running `if (p.unreference()) p.destroy()`).
- **`Scope`**: a heterogeneous LIFO cleanup scope based on an `Allocator`. It uses an `ArenaAllocator` internally for pointer-stable value storage, and supports `own`, `ownCopy`, `ownRef`, `deferDeinit`, `take`, `disarm`, `count`, `reset` (releases all objects and keeps capacity for reuse), and idempotent `deinit`.
- **`FixedScope(max_entries, buffer_bytes)`** and the default alias **`StackScope`** (`FixedScope(32, 1024)`): a fixed-capacity stack LIFO cleanup scope with zero heap allocation, suitable for hot paths such as `_process` / `_physicsProcess`.

---

## 3. Virtual function and ptrcall error reporting (`src/extension/virtual_error.zig`)

### Design points

Godot's `GDExtensionClassCallVirtual` and `GDExtensionClassMethodPtrCall` are fixed C callback signatures that return `void` and do not provide a `GDExtensionCallError *` output parameter. `src/extension/virtual_error.zig` lets users write idiomatic Zig `!T` error returns directly in virtual overrides and bound methods:

- **Zero-cost passthrough and error capture**: `unwrapOrDefault(ReturnType, result, context)` passes non-error-union types through at zero cost. For error-union types, it captures the error, calls `report()`, and returns `safeDefault(Payload)`.
- **Zero-heap reporting and a thread-local error slot**: formats `"error.<Name>"` and `"Zig callback <Class>.<method> failed with error.<Name>"` in a fixed stack buffer (safely truncated and kept NUL-terminated even for `error.OutOfMemory`), writes an `ErrorRecord` with a monotonically increasing sequence number into a `threadlocal` slot (`lastError()`, `takeLastError()`, `clearLastError()`, `errorCount()`), and forwards it to the active `ErrorSink`.
- **Godot error-channel bridge**: `gdzig.init` automatically calls `installPrintErrorWithMessage(raw.printErrorWithMessage)` to connect the C interface `print_error_with_message` built into Godot since 4.1 (the same source as `push_error`, without allocating `String`/`Variant`, and printed both to the editor Debugger > Errors panel and to the terminal). Tests or custom logic can intercept or silence it per thread with `setThreadSink`.
- **ABI-safe defaults (`safeDefault(Payload)`)**:
  - `void`: skip writing a return value.
  - `bool` / integers / floats / `packed struct` flags / optional types: return `false` / `0` / `0.0` / a zero bit flag / `null`.
  - Enums: a non-exhaustive enum, or an enum that contains `0`, returns `0`; otherwise the first declared enum item is returned.
  - Godot containers/builtins: choose, in compile-time priority order, `T.nil` (`Variant`), `T.empty` (`String`, `StringName`), zero-argument **`T.init()`** (`Array`, `Dictionary`, `NodePath`, `Callable`, `Signal`, `Packed*Array`), and `T.zero` (`Vector2`, `Vector3`, and so on). This specifically avoids zero-filling `Array`/`Dictionary`, which would leave Godot 4's internal `_p` pointer null and crash.
  - A non-optional raw pointer (such as `*Node`): raises a compile-time `@compileError` that tells the caller to return `!?*Node` instead, ruling out undefined behavior at compile time.

---

## 4. Integration with the runtime

### `src/extension/Registry.zig`

1. **Extend `AnyClass` lifetime metadata**: add `level`, `depth` (from `gdzig.class.depthOf(T)`), `order`, `registered`, `type_token`, and an `unregister` callback, while keeping `addEditorDocs`, `addUnion`, and `addTagConstants`.
2. **Decouple class metadata from `registry.arena` (#257)**: `Class(T)` stores `userdata: class.ClassUserdataValue(T)` by value, and at `commit` moves it into an independently reference-counted `ClassMetadata` through `class.registerClass(T, self.registry.allocator, ...)`, eliminating dangling pointers into `registry.arena`.
3. **Prevent duplicate registration and unregister synchronously**: `commit` guards `self.any.registered`; `doUnregister` calls `class.unregisterClass(T, metadata)` idempotently; `removeClass(T)` locates the class by `type_token` and synchronously triggers `any.unregister(any)` (falling back to `class.unregisterClassByName(T)` if it is not found in the current `Registry`).
4. **Leveled reverse automatic unload**: `Registry.exit(level)` first runs callback `exit_fn`s in reverse LIFO order, then calls `hot_reload.unregisterLevel` to automatically unregister remaining classes of the current level in descending inheritance depth and reverse registration order.

### `src/extension/class.zig`

1. **Reference-counted `ClassMetadata` through every callback**: `registerClass` allocates and records `MetaOf(T)` (also stored in `TypeRegistration.active_meta`), and passes `*MetaOf(T)` as `class_userdata` to `ClassDb.registerClass1/2/3/4/6`. `onInstanceBound(T)` increments the instance count in `Object.setInstance`, covering both `ClassDB.instantiate` and a direct Zig call to `T.create()`. `clearClassName(T)` clears cached state during unregistration.
2. **Update `destroy` and add default `recreate` (#302, #257)**:
   - `destroy`: first captures `obj = Object.upcast(self)`, obtains `DestroyGuard.beginEngineDestroy(obj)` (if already `user_destroying`, only releases `meta.releaseInstance()` and returns); consumes `PredeleteTracker.consume(obj)`; if this is not permanent destruction, writes a metadata snapshot on `obj` through `GodotDictionaryStore`; calls `T.destroy`; clears `typeToken` of every non-opaque ancestor and the 4.1–4.3 `PropertyListInstanceBinding` through `raw.objectFreeInstanceBinding`; finally calls `meta.releaseInstance()`.
   - `recreate` (default for `v2`/`v3`/`v4`/`v6`): follows `hot_reload.recreateStrategy(T, Userdata)` for `.custom` / `.direct` / `.create_and_rebind`, calls `obj.setInstanceBindingOnly(T, created)` and `meta.retainInstance()`, restores fields from `obj` metadata, and immediately deletes the temporary metadata key.
3. **Wrap `notification1`/`notification2` uniformly**: always call `PredeleteTracker.mark` on `Object.NOTIFICATION_PREDELETE`, then forward to the user `_notification` (supporting both `void` and `!void`), and keep the `onready` `_ready` interception.
4. **Replace `DestroyInstanceBinding` and protect `PropertyListInstanceBinding`**: `DestroyInstanceBinding.cleanup()` delegates to `DestroyGuard.reset()` and `PredeleteTracker.reset()`; `PropertyListInstanceBinding` adds atomic `active_count` and `cleaned_up` guards, and unbinds immediately in `destroyPropertyList1` on 4.2–4.3.

### `src/extension/entrypoint.zig`

1. **Safe reentrant initialization**: add a `registry_initialized` flag, and reinitialize with `.init(gdzig.engine_allocator)` when `entrypoint` is entered again after `deinit`.
2. **Correct the `exit()` unload order (#257, #302)**:
   - When `level == minimum_initialization_level`, first run the optional `extension.unregister(&registry)`, then `registry.exit(level)` (automatically unregistering missed classes and running LIFO callbacks), then uninstall the `virtual_error` global sink (using `@hasDecl(gdzig.extension, "virtual_error")` for compatibility with `entrypoint_fake.zig`), clean instance bindings, and call `registry.deinit()`.
   - At a higher level (such as `.editor`), `registry.exit(level)` immediately unregisters classes registered at that level.

### `src/extension/method.zig`

1. **Support error-union method returns**: `MethodConfig.fromName` uses `PayloadType = virtual_error.PayloadOf(ReturnType)` to infer property info and the return type. Both `call` (varcall) and `ptrCall` capture errors through `virtual_error.unwrapOrDefault` and write back a safe default, while keeping the `tagged_union` codec.
2. **Fix ownership of builtin properties with destructors and support `Owned(T)` fields**: `MethodConfig.getter` and `MethodConfig.setter` transparently unwrap `Owned(T)` fields through `owned.Unwrap(FieldType)`. `getter.ptrCall` runs `owned.cloneValue` for cloneable builtins with destructors, so the caller destroying the returned value cannot damage the instance field. `setter.call` and `setter.ptrCall` release the old value (or call `Owned.replace`) before overwriting, and the ptrcall path copies a borrowed argument, preventing dangling references and leaks.

### Related runtime files

- **`src/class/vtable.zig`**: `VTable.findMethod` dispatches every single-argument and multi-argument virtual function through `virtual_error.callAndMarshal`, so `UserClassVTable` natively supports `!T` virtual overrides and writes back a safe default at the engine slot width.
- **`src/class/Object.mixin.zig`**: `Object.destroy` uses `hot_reload.DestroyGuard.beginUserDestroy`; `setInstanceBindingOnly` is added (including an `object_get_instance_binding` fallback); `setInstance` calls `onInstanceBound(T)`.
- **`src/class/ClassDb.mixin.zig`**: the `Recreate` return type is upgraded to `anyerror!*T`, and `wrapRecreate` returns `null` on failure.
- **`src/extension.zig` and `src/gdzig.mixin.zig`**: export `hot_reload`, `virtual_error`, `owned`, and the ownership aliases; `gdzig.init` automatically installs the `raw.printErrorWithMessage` global sink.

---

## 5. Tests

1. **Standalone module unit tests** (available in `build.zig` as `test-hot-reload-unit`, `test-owned-unit`, `test-virtual-error-unit`, and `test-gdzig`):
   - `src/extension/hot_reload.zig`: reentry guard, `PredeleteTracker`, deferred unload of `ClassMetadata`, `unregisterLevel` ordering, snapshot round trip, structural evolution, and reconstruction strategy.
   - `src/owned.zig`: `Owned`/`AutoDeinit` pointer and by-value destruction, `Ref` reference counting, `Scope` and `FixedScope`/`StackScope` LIFO cleanup, `take`, `reset`, and capacity limits.
   - `src/extension/virtual_error.zig`: `safeDefault` container initialization, `callAndMarshal` capture and defaults, Godot C sink bridge, and zero-allocation truncation of oversized messages.
2. **Godot integration tests** (`zig build test -Dgodot-path="<path-to-godot-console>"`): `test-hot_reload`, `test-memory_ownership`, and `test-virtual_errors`, together with the related `test-onready`, `test-unions`, `test-editor_docs`, and `test-editor_docs_tools` suites.
