# 本机 Android 构建（Termux / PRoot）

始终使用 `/storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go`。即使终端或 AI 工具显示其他路径，也不要简写成 `/sdcard` 或 `/mnt/sdcard`。它们在本机指向同一目录，但构建记录可能按绝对路径区分文件。曾出现 APK 缺少整个 `flutter_assets`、应用内图标消失的情况，尚未证实是路径混用导致的。

## 只构建 APK

已有可用的 ARM64 运行时，且只改了 Flutter 界面或 Dart 客户端时，从任意目录执行：

```bash
bash /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go/tooling/termux/build.sh
```

脚本先切到固定项目目录，加载本机的 `tooling/env.sh`，再用 `--no-companion` 构建不含伙伴包的 ARM64 Release APK。产物为 `app/build/app/outputs/flutter-apk/app-arm64-release.apk`。

## 先构建运行时，再打包 APK

首次构建缺少运行时，或改了要打入运行时的手机桥、主机代码或引擎补丁时，按顺序执行：

```bash
cd /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go &&
. ./tooling/env.sh &&
bash runtime/build-runtime.sh arm64-v8a &&
bash ./tooling/termux/build.sh
```

运行时默认输出到 `runtime/out/arm64-v8a/`。APK 脚本只打包已有运行时，不会自动重建；打包前会比较运行时清单记录的桥接源码与当前源码，不一致或旧清单缺少记录时，要求先重建运行时。安装新版 APK 后重启引擎，才会运行新的会话管理接口。仅更新 Codex 不能补齐旧桥接程序缺少的接口。
