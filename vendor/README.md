# Vendored Godot API inputs

Godot exports two of the checked-in files:

- `extension_api.json` is the extension API, with documentation.
- `gdextension_interface.h` is the GDExtension interface header.

Export both from the same Godot release. The third file, `gdextension_interface.zig`,
contains the translated Godot declarations, not the translating host's system headers.
The target supplies the widths of `usize` and `wchar_t`. Do not edit these files by hand.
Normal builds do not download or run a C translator.

## Update to a new Godot release

1. Change the Godot version in `mise.toml`, then install it:

   ```sh
   mise install
   mise lock
   ```

2. Export the API and the header:

   ```sh
   (cd vendor && mise exec -- godot --headless --dump-extension-api-with-docs --dump-gdextension-interface)
   ```

   Regenerate the Zig interface with Zig 0.17.1. The maintenance build fetches
   translate-c and arocc from GitHub and verifies their Zig package hashes.
   When updating translate-c, match its arocc hash in `tools/translate/build.zig.zon`
   so Zig reuses the GitHub package instead of fetching from Codeberg.

   ```sh
   mise exec -- zig build --build-file tools/translate/build.zig regenerate
   mise exec -- zig build --build-file tools/translate/build.zig check
   ```

   Commit the Zig interface with the header. CI runs `check` to catch stale output.
   If a new header introduces platform-dependent types, check their ABI on native
   and web targets before accepting the translation.

3. Regenerate the compatibility metadata. `all` means every release already in the
   metadata, plus the release you exported:

   ```sh
   mise exec -- zig build update-compat-metadata -Dold=all
   ```

   This step downloads the older releases. If it cannot find one, update the
   `godot_versions` package, then run the step again:

   ```sh
   mise exec -- zig fetch --save=godot_versions git+https://github.com/gdzig/godot-versions.git
   ```

4. List the methods that need an adapter for older releases:

   ```sh
   mise exec -- zig build compat-metadata -Dold=all
   jq -r '.comparison.overrides[] | select(.layout == "incompatible" or .layout == "return_added") | "\(.owner).\(.method)"' zig-out/compat/reports/*.json | sort -u
   ```

   Write an adapter for each method that does not have one yet. See the
   [layout audit](../docs/runtime-compatibility-hashes.md). Without an adapter, a
   call to the method panics on the older releases.

5. Run the tests on the new release, and on each older release that CI covers:

   ```sh
   mise exec -- zig build test
   mise exec -- zig build test -Dgodot-path=/path/to/older/godot
   ```

   CI also runs them with each `-Dgodot_compatibility_minimum`.

   If the release adds interface functions, the tests that list them fail. Update
   the counts in `src/gdzig.mixin.zig` and the lists in
   `pkg/bindgen/testdata/dispatch_gates/`.

6. Add the release to `.github/workflows/test.yml`, `README.md`, `CLAUDE.md` and
   `CHANGELOG.md`.
