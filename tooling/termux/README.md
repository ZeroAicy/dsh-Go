# 本机 Android 构建（Termux / PRoot）

始终使用 `/storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go`。即使终端或 AI 工具显示其他路径，也不要简写成 `/sdcard` 或 `/mnt/sdcard`。它们在本机指向同一目录，但构建记录可能按绝对路径区分文件。在 uProot 中给整块共享存储增加短路径绑定时，Java 可能把工作目录解析成短路径。此时即使构建和签名成功，APK 也可能缺少 `flutter_assets` 和 `libapp.so`。若已有签名配置引用短路径，只映射对应的签名文件，保留项目完整路径。

## 构建 ARM64 APK

从任意目录执行：

```bash
bash /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go/tooling/termux/build.sh
```

脚本先切到固定项目目录，加载本机的 `tooling/env.sh`，执行 `bash runtime/build-runtime.sh arm64-v8a`，再用 `--no-companion` 构建不含伙伴包的 ARM64 Release APK。每次都会重建运行时，已校验的下载缓存会复用，但安装依赖和压缩仍需时间。产物为 `app/build/app/outputs/flutter-apk/app-arm64-release.apk`。

## ARM64 可选 uProot 后端

在原生 Termux 中运行以下命令。需要 Python、Clang、LLD 和 Make。第二条命令使用现有 rootfs，另绑临时主目录和临时文件目录，要求 Termux 能读写该应用的私有路径。

```bash
cd /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go
python -IB runtime/uproot/build.py --github-prefix https://gh-proxy.com/
python -IB runtime/tests/uproot_probe.py /data/user/0/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
```

随后按上文打包。ARM64 构建会收录 `runtime/out-uproot/` 中的启动器和对应源码，未构建时不显示此选项。uProot 与 tawcroot 在可用时默认开启，保留已保存的开关设置。停止本机引擎后可在开发者选项中分别关闭，下次启动生效。正常启动按 uProot → tawcroot → PRoot 顺序尝试，跳过关闭、不可用或当前运行时版本启动失败的选项。重新开启对应开关即可重试。直接启动与两者互斥，安全模式使用 PRoot。若 uProot 的模拟硬链接库非空，切换到直接启动时也会使用 PRoot，以便读取指向 Ubuntu 绝对路径的文件。

## 只打包已有运行时

已有可用运行时，且本次仅改 Flutter 界面或 Dart 客户端时，可跳过运行时重建：

```bash
cd /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go &&
. ./tooling/env.sh &&
bash ./tooling/build-apk.sh --no-companion
```

运行时默认输出到 `runtime/out/arm64-v8a/`。APK 脚本只打包已有运行时，不会自动重建；打包前会比较运行时清单记录的桥接源码与当前源码，不一致或旧清单缺少记录时，要求先重建运行时。安装新版 APK 后重启引擎，才会运行新的会话管理接口。仅更新 Codex 不能补齐旧桥接程序缺少的接口。

## 保留构建输入

Termux 仓库会移除旧包。运行时构建固定版本及 SHA256，不在下载失败后自动切换新版。更新 PRoot 时须一起更新两个 ABI 的 deb 和对应源码归档的校验值。

`RUNTIME_INPUT_STORE_URL` 可在调用前导出，或在本机 `tooling/env.sh` 中设置。Termux 入口会将它导出并传给运行时构建。值为 HTTPS 地址或绝对 `file:///` 目录，文件按 `sha256-<摘要>` 或 npm 使用的 `sha512-<摘要>` 平铺。下载按本地缓存、上游、可选备用源、保留库的顺序查找，仍校验固定摘要。它只读取保留库，不自动上传或备份。配置了保留库后，npm 也会先校验并导入所需归档，再离线安装，因此只保存 proot 不能保证整个构建离线可用。

在上游文件尚可下载时，可用现有工具完整收集当前锁定的两种 ABI 输入，包括 npm 归档：

```bash
cd /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go
python3 -I runtime/lib/input_store.py collect --store "$HOME/.cache/dsh-go/runtime-inputs"
python3 -I runtime/lib/input_store.py verify --store "$HOME/.cache/dsh-go/runtime-inputs"
export RUNTIME_INPUT_STORE_URL="file://$HOME/.cache/dsh-go/runtime-inputs"
bash tooling/termux/build.sh
```

已有下载缓存可用 `input_store.py import --store <保留目录> <原始文件>...` 导入。`collect` 和 `verify` 都须成功，部分收集成功不代表保留完整。后续更新版本或锁文件后重新收集并验证。需要跨设备或在清理缓存后重建时，将保留目录备份到持久存储或自有 HTTPS 服务，再设置实际地址。不要把普通 Termux 镜像地址当作按摘要存储的保留库。
