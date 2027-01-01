# Godot version support: one current API snapshot

## Decision

Generate bindings from the single latest stable snapshot in
`vendor/extension_api.json` and `vendor/gdextension_interface.h`. Do not vendor
one snapshot per engine version or filter the API to an older release.

Default extensions discover the actual engine version during initialization.
Generated methods try the current hash and then the API's compatibility hashes.
Handwritten adapters handle measured argument or return layout changes. Changed
engine-called virtuals remain latest-only unless separately adapted. Compatibility
is assessed from actual API differences, never inferred from a hash alone.

## Optional compile-time compatibility minimum

`-Dgodot_compatibility_minimum=major.minor[.patch]` is an optimization of this
runtime-discovery policy. It does not select a different API snapshot. The name
matches Godot's `.gdextension` `compatibility_minimum` key: it is a floor, not an
exact version lock. A missing patch means zero. Cached floors use measured
targets in the vendored compatibility manifest, with no handwritten allowlist.
An uncached stable release at or below the current snapshot is resolved through
`godot-versions`, downloaded and extracted on demand. One append operation
produces a build-cache manifest without changing the vendored cache. Bindgen
reads that manifest as an input file. Default builds and cached floors do not
resolve the historical dependency or execute the metadata tools. Unresolved
comparison evidence remains a named error rather than implied support.

Bindgen emits one selected binding per generated class or builtin method.
Sparse historical overrides replace current hashes only for ABI-compatible
layouts. Incompatible and return-added layouts use generated range dispatch to
private conversion adapters and typed legacy bindings. A method absent from the
older API retains its current hash. The full API remains visible, so applications
must not call unavailable methods on older engines.

`gdzig.api_version` is a read-only pointer to `gdzig.engine_version` in all
builds. The minimum guarantees features; it does not cap them. Treating it as
the actual version selected the old class registration callbacks on Godot 4.7+
and leaked custom resources. `gdzig.apiAvailability(required)` returns
`.guaranteed` at compile time for requirements at or below the minimum.
Otherwise the running version determines whether the result is `.available`
or `.unavailable`. Direct reads of `api_version` are no
longer compile-time constants. Generated method layouts still use the selected
minimum, independently of these feature checks.

Both extension entrypoints still query the actual engine once before startup.
An older engine is rejected before registration, callbacks or IPC startup.
Matching and newer engines are accepted through Godot's compatibility bindings.
Minimum selection also checks the current snapshot's header and raw checksum
against the measured manifest provenance, so stale metadata cannot silently
select hashes for a changed snapshot.

Interface availability is measured rather than inferred. For every support target
the metadata tooling reads that release's own `gdextension_interface.h` and stores
the interface names the release lacks as a per-table delta in the vendored
manifest, together with a digest of the vendored header's sorted `@name` entries.
Bindgen gates optional dispatch entries on the first measured release that
provides the interface and treats the header `@since` tag only as a consistency
claim, so a tag that contradicts the measured window fails the build instead of
silently gating a binding. Interfaces guaranteed by the minimum load
unconditionally. All other optional interfaces use the probed engine version.
Newer engines use the newest registration path and interfaces gdzig knows.

## Alternatives rejected

- Multiple vendored API snapshots add ongoing maintenance and split the public API.
- Filtering the current API to the floor is not this optimization and would change
  application-visible declarations.
- Hash membership without layout adapters can corrupt legacy ptrcall arguments
  or return storage.
- Calling the floor a version pin implies an exact lock and misstates acceptance
  of newer engines.

See the [compatibility minimum guide](../compatibility-minimum.md) and
[layout audit](../runtime-compatibility-hashes.md) for usage and maintenance.
Godot 4.6 runtime adapters originated in issue #265. Issue #266 adds this opt-in
compile-time optimization without changing the default version-discovery policy.
