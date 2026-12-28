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
  LIB_DIR=$(find "$BUILD" -path '*/Release-*' -type d -name Release-\* -print -quit)
  test -n "$LIB_DIR"
  python3 - "$BUILD" <<'PY'
import pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
config = root.joinpath('libraries.txt').read_text().splitlines()
funasr = sorted(root.rglob('Release-*/libfunasr-ios.a'))
if len(funasr) != 1:
    raise SystemExit(f'expected one funasr-ios.a, found {funasr}')
output = root/'libFunASR.a'
subprocess.run(['xcrun', 'libtool', '-static', '-o', str(output), *config, str(funasr[0])], check=True)
if not output.is_file() or output.stat().st_size < 1_000_000:
    raise SystemExit(f'merged runtime archive missing or too small: {output}')
PY
done
python3 - <<'PY'
import pathlib, plistlib, shutil
root = pathlib.Path('Native/FunASR.xcframework')
shutil.rmtree(root, ignore_errors=True)
entries = [
    ('ios-arm64', 'iphoneos', None, 'ios'),
    ('ios-arm64-simulator', 'iphonesimulator', 'simulator', 'ios'),
]
libraries = []
for identifier, sdk, variant, platform in entries:
    directory = root/identifier
    directory.mkdir(parents=True)
    shutil.copy2(pathlib.Path(f'native-build-{sdk}/libFunASR.a'), directory/'libFunASR.a')
    headers = directory/'Headers'
    headers.mkdir()
    for name in ('FunASRBridge.h',):
        shutil.copy2(pathlib.Path('Native')/name, headers/name)
    item = {
        'LibraryIdentifier': identifier,
        'LibraryPath': 'libFunASR.a',
        'HeadersPath': 'Headers',
        'SupportedArchitectures': ['arm64'],
        'SupportedPlatform': platform,
    }
    if variant:
        item['SupportedPlatformVariant'] = variant
    libraries.append(item)
root.mkdir(exist_ok=True)
with (root/'Info.plist').open('wb') as stream:
    plistlib.dump({'AvailableLibraries': libraries, 'CFBundlePackageType': 'XFWK', 'XCFrameworkFormatVersion': '1.0'}, stream)
PY
