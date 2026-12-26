# Sourced by the build and test scripts: picks a macOS SDK this toolchain can compile SwiftUI with.
# From the macOS 27 SDK on, SwiftUI's @State is a macro whose plugin ships with Xcode but not with the Command Line Tools.
# The tools also carry the previous SDK, which doesn't need it, so without the plugin the newest older SDK is used.
if [[ -z "${SDKROOT:-}" ]]; then
  _dev="$(xcode-select -p 2>/dev/null || true)"
  if [[ "$_dev" == */CommandLineTools && ! -e "$_dev/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
    _current="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 0)"
    if (( ${_current%%.*} >= 27 )); then
      _older=("$_dev"/SDKs/MacOSX26.<->.sdk(Nn))
      if (( ${#_older} )); then export SDKROOT="${_older[-1]}"; echo "Using ${SDKROOT:t} (the Command Line Tools can't compile SwiftUI with the $_current SDK)"; fi
    fi
  fi
fi
