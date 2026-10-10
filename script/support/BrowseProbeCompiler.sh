# Freeze each production compiler input byte-for-byte before invoking swiftc.
# Other agents can edit production while these standalone correctness suites run.
# This does not transform the source; controlled scheduling mode explicitly passes
# its separate instrumented input instead.
compile_browse_probe() {
    mkdir -p "$probe_dir/compile-inputs"
    local argument target
    local inputs=()
    if [[ -n "${probe_manifest:-}" ]]; then
        mkdir -p "$(dirname "$probe_manifest")"
        : > "$probe_manifest"
    fi
    for argument in "$@"; do
        if [[ "$argument" == *.swift ]]; then
            target="$probe_dir/compile-inputs/$(basename "$argument")"
            cp "$argument" "$target"
            if [[ -n "${probe_manifest:-}" ]]; then
                local digest
                digest="$(shasum -a 256 "$target")"
                printf '%s  %s\n' "${digest%% *}" "$argument" >> "$probe_manifest"
            fi
            inputs+=("$target")
        else
            inputs+=("$argument")
        fi
    done
    xcrun swiftc "${inputs[@]}"
}
