# cross-zig

**把 Android、OpenHarmony 和 Emscripten 的 SDK 接入 `zig build`。**

`cross` 是一个 Zig 构建库。它根据编译目标，从已安装的 SDK 中找到头文件、库和启动文件，并为编译、链接和 `translate-c` 配置对应的路径和宏。其他目标沿用 Zig 的默认行为。
它不是独立命令，也不会下载 SDK。

**最低 Zig 版本：0.17。** 只需安装你要构建的目标平台的 SDK；本机构建不需要额外的 SDK。

## 支持的平台

| 平台 | 架构 | SDK 环境变量 |
| --- | --- | --- |
| Android | aarch64、arm/thumb、x86_64、x86、riscv64 | `ANDROID_NDK_HOME`：Android NDK 根目录 |
| OpenHarmony | aarch64、arm/thumb、x86_64 | `OHOS_NDK_HOME`：OpenHarmony SDK 的 `native` 目录 |
| Emscripten | wasm32、wasm64 | `EMSDK`：Emscripten SDK 根目录 |

## 快速开始

### 1. 添加依赖

```bash
zig fetch --save https://github.com/xingluo233/cross-zig/releases/download/v1.0.3/cross-v1.0.3.tar.gz
```

### 2. 配置构建

用一个最小的 `src/main.c` 验证接入：

```c
#include <stdio.h>

int main(void) {
    puts("hello from cross");
    return 0;
}
```

下面的 `build.zig` 对本机、Android 和 OpenHarmony 安装可执行文件，其中 OpenHarmony 动态链接系统 `libc.so`；对 Emscripten 安装待链接的 `hello.o`。

```zig
const std = @import("std");
const cross = @import("cross");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const config = cross.TargetConfig.init(b, target, .{
        .ohos = b.option(bool, "ohos", "Use the OpenHarmony NDK") orelse false,
    }) catch |err| @panic(@errorName(err));

    const wasm = target.result.os.tag == .emscripten;
    const root = b.createModule(.{
        .target = target,
        .optimize = b.standardOptimizeOption(.{}),
        .link_libc = !wasm,
        .sanitize_c = .off,
    });
    root.addCSourceFile(.{ .file = b.path("src/main.c"), .flags = &.{} });

    const app = if (wasm)
        b.addObject(.{ .name = "hello", .root_module = root })
    else
        b.addExecutable(.{
            .name = "hello",
            .root_module = root,
            .linkage = if (config == .ohos) .dynamic else null,
        });
    config.configureCompile(app);

    if (wasm) {
        const obj = b.addInstallFile(app.getEmittedBin(), "obj/hello.o");
        b.getInstallStep().dependOn(&obj.step);
    } else {
        b.installArtifact(app);
    }
}
```

### 3. 按目标构建

```bash
# 本机
zig build

# Android
export ANDROID_NDK_HOME='/path/to/android-ndk'
zig build -Dtarget=aarch64-linux-android.36

# OpenHarmony
export OHOS_NDK_HOME='/path/to/openharmony-sdk/native'
zig build -Dtarget=aarch64-linux-musl -Dohos
```

可执行文件在 `zig-out/bin/`。Emscripten 的构建和链接见下文。

## 平台说明

### Android

- 目标名中的 `.36` 是 Android API level，需与 NDK 为该架构实际提供的版本匹配。
  找不到目录时，`cross` 会列出可用级别；riscv64 在 NDK 中只提供该版本支持的最新 API level。

Zig 0.17 的内置 x86_64 链接器不会为静态 Bionic 的回溯路径提供 `__executable_start`。对使用 libc 的
x86_64 Zig 可执行文件（含可运行测试），`configureCompile` 会在非显式动态链接时选用 LLVM 和 LLD，
同时尊重显式关闭 LLVM 或 LLD 的设置。

如果只转译 Android 头文件，不要先调用 `TargetConfig.init`。直接用下面的入口即可；它只检查 `usr/include`
和 `usr/include/<triple>`，不要求安装链接库、CRT 或 Clang 运行时。

```zig
const tc = b.addTranslateC(.{
    .root_source_file = b.path("src/headers.h"),
    .target = target,
    .optimize = optimize,
});
cross.TargetConfig.configureTranslateCOnly(tc, .{}) catch |err| @panic(@errorName(err));
```

### OpenHarmony

使用 `linux-musl` 目标并开启 `-Dohos`。这会让 Zig 使用它识别的 ABI，实际头文件和库仍来自 OpenHarmony SDK。
Zig 虽能解析 `linux-ohos`，但构建时仍可能报 `unsupported ABI`，因此请使用上面的 `linux-musl` 写法。

**不要静态链接 musl。** 构建 OpenHarmony 可执行文件时，保留 `.link_libc = true` 并像快速开始示例那样设置
`.linkage = .dynamic`，让产物动态链接设备的 `libc.so`。不要使用 `-static` 或把 `libc.a` 链入最终产物；
不内嵌 musl 的普通静态库 `.a` 仍可使用。

在 DevEco 的 x86_64 HarmonyOS 7 模拟器上，同一 C 样例用 Zig 和官方 NDK 静态链接后均在运行时触发
`SIGSEGV`（退出码 139），经 `llvm-strip --strip-all` 剥离符号后仍会崩溃；动态链接版运行正常。

`configureCompile` 会为使用 libc 的 OHOS `linux-musl` 最终链接产物补上 Zig 所需的 `statx` 符号。
它将请求转发给系统调用；若目标系统不支持该调用，仍会返回系统错误。

### Emscripten

在已激活 EMSDK 环境的终端运行。`cross` 使用 `emcc` 的缓存 sysroot：如果目标的缓存未生成，先用 `emcc` 编译一次。
Zig 侧只构建对象文件或静态库；直接构建可执行文件、可运行测试或共享库时，构建会提示改用 `emcc` 完成链接。

```bash
emcc src/main.c -o emsdk-check.js    # 仅在尚未生成 wasm32 sysroot 时需要
zig build -Dtarget=wasm32-emscripten
emcc zig-out/obj/hello.o -o hello.js
```

构建 wasm64 时，将 Zig 目标换为 `wasm64-emscripten`，并给生成 sysroot 和最终链接的两条 `emcc` 命令都加上 `-m64`。

## 配置参考

| 接口 | 用途 |
| --- | --- |
| `TargetConfig.init(b, target, options)` | 在构建配置阶段选择平台并解析 SDK。 |
| `config.configureCompile(step)` | 配置编译和链接，包括平台需要的 libc 与运行时文件。 |
| `config.configureTranslateC(step)` | 为 `b.addTranslateC` 的步骤配置头文件路径和宏。 |
| `TargetConfig.configureTranslateCOnly(step, options)` | 只配置转译步骤；Android 不检查链接资源，无需先调用 `init`。 |
| `config.isNative()` | 判断是否使用 Zig 的默认配置，不走上述 SDK 适配。 |

`cross.Options` 可用 `android_sysroot`、`ohos_sysroot`、`emsdk_sysroot` 覆盖环境变量。
这些选项接收 sysroot 的绝对路径，不是 SDK 根目录。构建入口与选项定义见 [target.zig](src/target.zig)。

使用环境变量定位 SDK 时，`cross` 会重新配置构建图，避免切换 SDK 后复用旧路径。显式指定 sysroot 可复用
Zig 的配置缓存；两种方式都保留编译产物缓存。

## 开发与验证

从仓库根目录运行：

```bash
zig build test
cd tests/smoke
zig build run
```

[冒烟项目](tests/smoke/)直接依赖本仓库源码，包含 `translate-c`、静态库和共享库示例（Emscripten 不构建共享库）。[CI 冒烟脚本](scripts/ci-smoke.sh)还会检查 OHOS 的 `libc.so` 动态依赖，并用 `emcc` 链接 Zig 生成的 `wasm32` 和 `wasm64` 对象文件。脚本将产物和日志写入本次创建的`.zig-cache/ci-smoke.*` 目录，不删除已有的构建缓存或输出。

## 许可证

[MIT](LICENSE)
