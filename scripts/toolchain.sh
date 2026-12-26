# Sourced by the other scripts. Makes the build work with only Apple's Command Line Tools installed.
#
# On macOS 27 the default SDK's SwiftUI implements @State as a macro, and that macro's compiler plugin
# ships only with Xcode. With Command Line Tools alone, build against the macOS 26 SDK they also include.
# The app's deployment target is macOS 26, so the result is the same app. Xcode and CI are unaffected.
CLT=/Library/Developer/CommandLineTools
SWIFT_TEST_FLAGS=()
if [[ "${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null)}" == "$CLT"* ]]; then
  if [ -z "${SDKROOT:-}" ] && [ -d "$CLT/SDKs/MacOSX26.sdk" ] \
     && ! find "$CLT/usr/lib/swift/host/plugins" -name 'libSwiftUIMacros*' 2>/dev/null | grep -q .; then
    export SDKROOT="$CLT/SDKs/MacOSX26.sdk"
  fi
  # Swift Testing's macros live in a subfolder the Command Line Tools compiler doesn't search by default.
  if [ -d "$CLT/usr/lib/swift/host/plugins/testing" ]; then
    SWIFT_TEST_FLAGS=(-Xswiftc -plugin-path -Xswiftc "$CLT/usr/lib/swift/host/plugins/testing")
  fi
fi
