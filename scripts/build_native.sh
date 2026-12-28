#!/bin/bash
set -euo pipefail
RUNTIME_COMMIT=a57c05bfe2a91b5e0cb0983479634eba3e28ede5
LLAMA_COMMIT=803b7fcae893e9caaee3921779628fef83ac0965
mkdir -p vendor
git clone --filter=blob:none --no-checkout https://github.com/modelscope/FunASR.git vendor/funasr
git -C vendor/funasr checkout "$RUNTIME_COMMIT" -- runtime/llama.cpp LICENSE
git -C vendor/funasr sparse-checkout set runtime/llama.cpp/fun-asr-nano/funasr-cli runtime/llama.cpp/funasr-common
git clone --depth 1 https://github.com/ggml-org/llama.cpp.git vendor/llama
git -C vendor/llama fetch --depth 1 origin "$LLAMA_COMMIT"
git -C vendor/llama checkout --detach FETCH_HEAD
for SDK in iphoneos iphonesimulator; do
  BUILD="$PWD/native-build-$SDK"
  mkdir -p "$BUILD"
  python3 scripts/prepare_funasr.py vendor/funasr/runtime/llama.cpp/fun-asr-nano/funasr-cli/funasr-cli.cpp "$BUILD/FunASRBridge.cpp"
  cmake -S Native -B "$BUILD" -G Xcode \
    -DLLAMA_SOURCE="$PWD/vendor/llama" \
    -DFUNASR_BRIDGE_SOURCE="$BUILD/FunASRBridge.cpp" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO \
    -DCMAKE_XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH=NO \
    -DCMAKE_XCODE_ATTRIBUTE_CLANG_ENABLE_MODULES=YES
  cmake --build "$BUILD" --config Release --target funasr-ios -j 3
  python3 - "$BUILD" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
required = re.compile(r'/lib(?:llama|ggml|ggml-base|ggml-cpu|ggml-metal|ggml-blas)\.a$')
paths = sorted(str(path) for path in (root/'llama').rglob('*.a') if required.search(str(path)))
if not any(path.endswith('/libllama.a') for path in paths):
    raise SystemExit('libllama.a missing from build outputs')
root.joinpath('libraries.txt').write_text('\n'.join(paths)+'\n', encoding='utf-8')
PY
  FUNASR_LIBRARY=$(find "$BUILD" -path '*/Release-*/libfunasr-ios.a' -print -quit)
  test -n "$FUNASR_LIBRARY"
  python3 - "$BUILD" <<'PY'
import pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
libraries = root.joinpath('libraries.txt').read_text().splitlines()
subprocess.run(['xcrun', 'libtool', '-static', '-o', str(root/'libFunASR.a'), *libraries], check=True)
PY
done
rm -rf Native/FunASR.xcframework
xcodebuild -create-xcframework \
  -library "$PWD/native-build-iphoneos/Release-iphoneos/libfunasr-ios.a" -headers Native \
  -library "$PWD/native-build-iphonesimulator/Release-iphonesimulator/libfunasr-ios.a" -headers Native \
  -output Native/FunASR.xcframework
