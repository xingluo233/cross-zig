#!/usr/bin/env bash
set -u
set -o pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
SMOKE="$ROOT/tests/smoke"
mkdir -p "$ROOT/.zig-cache" || exit 1
WORK="$(mktemp -d "$ROOT/.zig-cache/ci-smoke.XXXXXXXX")" || exit 1
mkdir "$WORK/logs" || exit 1
failed=""

build_path() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -am "$1"
  else
    printf '%s\n' "$1"
  fi
}

log_failed() {
  grep -qE '(^|[[:space:]])error:| failure$' "$1"
}

check_android_16k_alignment() {
  local objdump="" prebuilt candidate file
  local -a candidates
  if [[ -n ${ANDROID_SYSROOT:-} ]]; then
    candidates=("${ANDROID_SYSROOT%/}/..")
  else
    candidates=("${ANDROID_NDK_HOME:-}"/toolchains/llvm/prebuilt/*)
  fi
  for prebuilt in "${candidates[@]}"; do
    for candidate in "$prebuilt"/bin/llvm-objdump{,.exe}; do
      if [[ -x $candidate ]]; then
        objdump=$candidate
        break 2
      fi
    done
  done
  if [[ -z $objdump ]]; then
    echo "Android NDK llvm-objdump not found" >&2
    return 1
  fi

  for file in "$@"; do
    "$objdump" -p "$file" | awk -v file="$file" '
      $1 == "LOAD" {
        found = 1
        if ($(NF - 1) != "align" || $NF !~ /^2\*\*[0-9]+$/ || substr($NF, 4) + 0 < 14) {
          print file ": unaligned ELF LOAD segment: " $0
          failed = 1
        }
      }
      END {
        if (!found) print file ": no ELF LOAD segments"
        exit (failed || !found)
      }
    ' || return 1
  done
}

check_ohos_dynamic_libc() {
  local file="$1" sdk="${OHOS_NDK_HOME:-}" readelf
  if [[ -n ${OHOS_SYSROOT:-} ]]; then
    sdk="${OHOS_SYSROOT%/}/.."
  fi
  readelf="$sdk/llvm/bin/llvm-readelf"
  [[ -x $readelf ]] || readelf+=.exe
  if [[ ! -x $readelf ]]; then
    echo "OpenHarmony SDK llvm-readelf not found: $readelf" >&2
    return 1
  fi

  "$readelf" -W -l -d "$file" | awk -v file="$file" '
    $1 == "INTERP" { interp = 1 }
    /\(NEEDED\).*Shared library: \[libc\.so\]/ { libc = 1 }
    END {
      if (!interp || !libc) {
        print file ": expected PT_INTERP and a dynamic dependency on libc.so"
        exit 1
      }
    }
  '
}

check_artifacts() {
  local name="$1" prefix="$2"
  case "$name" in
    aarch64-linux-android.*|x86_64-linux-android.*|riscv64-linux-android.*)
      check_android_16k_alignment "$prefix/bin/smoke" "$prefix/lib/libsmoke_shared.so" ;;
    ohos-*)
      check_ohos_dynamic_libc "$prefix/bin/smoke" ;;
    wasm32-emscripten)
      emcc "$prefix/obj/smoke.o" -o "$prefix/smoke.js" && test -s "$prefix/smoke.wasm" ;;
    wasm64-emscripten)
      emcc -m64 -sSTANDALONE_WASM "$prefix/obj/smoke.o" -o "$prefix/smoke.wasm" && test -s "$prefix/smoke.wasm" ;;
    cache-dir)
      if [[ -d $WORK/.zig-cache || ! -d $WORK/smoke-cache/o ]]; then
        echo "expected all build output cache in smoke-cache/o, not .zig-cache" >&2
        return 1
      fi ;;
    android-headers-only)
      grep -E '^pub const CROSS_SMOKE_SDK_PROBE = .*101' "$prefix/src/headers.zig" ;;
  esac
}

record_result() {
  local name="$1" logfile="$2" status="$3"
  if [[ $status -ne 0 ]] || log_failed "$logfile"; then
    echo "FAILED: $name"
    failed="$failed $name"
  else
    echo "OK: $name"
  fi
}

run_target() {
  local name="$1" cwd="$2"
  shift 2
  local -a sdk_args=()
  case "$name" in
    *-linux-android*|cross-working-directory|cache-dir)
      if [[ -n ${ANDROID_SYSROOT:-} ]]; then sdk_args+=("-Dandroid-sysroot=$ANDROID_SYSROOT"); fi ;;
    ohos-*)
      if [[ -n ${OHOS_SYSROOT:-} ]]; then sdk_args+=("-Dohos-sysroot=$OHOS_SYSROOT"); fi ;;
    wasm*-emscripten)
      if [[ -n ${EMSDK_SYSROOT:-} ]]; then sdk_args+=("-Demsdk-sysroot=$EMSDK_SYSROOT"); fi ;;
  esac
  echo
  echo "===== $name ====="
  local prefix="$WORK/$name" logfile="$WORK/logs/$name.log" status=0 install_path
  install_path="$(build_path "$prefix")" || exit 1
  (cd "$cwd" && zig build "$@" "${sdk_args[@]}" --prefix "$install_path") 2>&1 | tee "$logfile" || status=1
  if [[ $status -eq 0 ]]; then
    check_artifacts "$name" "$prefix" 2>&1 | tee -a "$logfile" || status=1
  fi
  record_result "$name" "$logfile" "$status"
}

for t in \
  aarch64-linux-android.35 \
  arm-linux-androideabi.35 \
  x86_64-linux-android.35 \
  x86-linux-android.35 \
  riscv64-linux-android.37 \
; do
  run_target "$t" "$SMOKE" "-Dtarget=$t"
done

for t in aarch64-linux-musl arm-linux-musleabihf x86_64-linux-musl; do
  run_target "ohos-$t" "$SMOKE" "-Dtarget=$t" -Dohos=true
done

for t in wasm32-emscripten wasm64-emscripten; do
  run_target "$t" "$SMOKE" "-Dtarget=$t"
done

  run_target cross-working-directory "$ROOT/tests/smoke" --build-file build.zig -Dtarget=aarch64-linux-android.35

# 保持 ../.. 相对依赖有效，同时不清理已有缓存。
cp "$SMOKE/build.zig" "$SMOKE/build.zig.zon" "$WORK/" || exit 1
cp -R "$SMOKE/src" "$WORK/" || exit 1
run_target cache-dir "$WORK" -Dtarget=aarch64-linux-android.35 --cache-dir smoke-cache

# 仅包含头文件的 Android sysroot 故意不提供 usr/lib 和 Clang 运行时。
printf '\n%s\n' '#include <cross_smoke_sdk_probe.h>' >> "$WORK/src/headers.h" || exit 1
android_headers="$WORK/synthetic-android"
mkdir -p "$android_headers/usr/include/aarch64-linux-android" || exit 1
printf '%s\n' '#define CROSS_SMOKE_SDK_PROBE 101' > "$android_headers/usr/include/cross_smoke_sdk_probe.h" || exit 1
android_headers_path="$(build_path "$android_headers")" || exit 1
run_target android-headers-only "$WORK" -Dtarget=aarch64-linux-android.35 -Dtranslate-only \
  "-Dandroid-sysroot=$android_headers_path" --cache-dir header-cache

# 使用完全相同的 Zig 参数，并同时保留两套 SDK 根目录。
check_sdk_switch() (
  cd "$WORK" || return 1
  local prefix="$WORK/sdk-switch" expected root install_path sdk_path
  install_path="$(build_path "$prefix")" || return 1
  for expected in 201 202; do
    root="$WORK/sdk-$expected/upstream/emscripten/cache/sysroot"
    mkdir -p "$root/include" "$root/lib/wasm32-emscripten" || return 1
    printf '#define CROSS_SMOKE_SDK_PROBE %s\n' "$expected" > "$root/include/cross_smoke_sdk_probe.h" || return 1
  done
  for expected in 201 202; do
    sdk="sdk-$expected"
    sdk_path="$(build_path "$WORK/$sdk")" || return 1
    EMSDK="$sdk_path" zig build -Dtarget=wasm32-emscripten -Dtranslate-only --cache-dir switch-cache --prefix "$install_path" || return 1
    if ! grep -E "^pub const CROSS_SMOKE_SDK_PROBE = .*$expected" "$prefix/src/headers.zig"; then
      echo "SDK selection did not switch to $sdk" >&2
      return 1
    fi
  done
)

echo
echo "===== sdk-switch ====="
status=0
check_sdk_switch 2>&1 | tee "$WORK/logs/sdk-switch.log" || status=1
record_result sdk-switch "$WORK/logs/sdk-switch.log" "$status"

if [[ -n $failed ]]; then
  echo
  echo "FAILED targets:"
  for t in $failed; do
    echo "  - $t"
    echo "    --- last output of $t.log ---"
    tail -n 20 "$WORK/logs/$t.log" 2>/dev/null | sed 's/^/    /'
  done
  echo "Logs: $WORK/logs"
  exit 1
fi

echo
echo "ALL TARGETS OK"
echo "Logs: $WORK/logs"
