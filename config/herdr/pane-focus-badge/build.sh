#!/bin/sh
# Build the pane-focus-badge binary. Needs a POSIX sh and a C++11 compiler.
# Usage:
#   ./build.sh          build ./pane-focus-badge
#   ./build.sh clean    remove build output
set -e

dir="$(cd "$(dirname "$0")" && pwd)"
cd "$dir"

out="pane-focus-badge"
build_dir="build"
flags="${PANE_FOCUS_BADGE_CXXFLAGS:--O2 -std=c++11 -Wall -Wextra -Wpedantic}"

find_compiler() {
    if [ -n "${CXX:-}" ]; then
        printf '%s' "$CXX"
        return 0
    fi
    for candidate in c++ g++ clang++; do
        if command -v "$candidate" >/dev/null 2>&1; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    return 1
}

link_flags() {
    case "$(uname -s)" in
        Linux) printf '%s' "-static-libstdc++ -static-libgcc" ;;
        *)     printf '%s' "" ;;
    esac
}

build_binary() {
    cxx="$(find_compiler)" || {
        echo "pane-focus-badge: no C++ compiler found (set CXX)" >&2
        return 1
    }
    mkdir -p "$build_dir"
    staged="$build_dir/$out.$$"
    # shellcheck disable=SC2086
    "$cxx" $flags $(link_flags) src/main.cpp -o "$staged"
    mv -f "$staged" "$out"
    echo "pane-focus-badge: built $dir/$out"
}

case "${1:-build}" in
    build) build_binary ;;
    clean) rm -rf "$build_dir" "$out" ;;
    *)
        echo "usage: $0 [build|clean]" >&2
        exit 2
        ;;
esac
