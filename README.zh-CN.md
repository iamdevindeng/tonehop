# ToneHop

[English](README.md) | **简体中文**

**一键切换 Mac 的声音输出。** ToneHop 是一款原生 macOS 菜单栏应用。

| 特点 | 一句话 |
|---|---|
| 🎧 一键切换 | 扬声器、耳机、AirPlay 之间随时切 |
| 🔁 **AirPlay 秒接回** | AirPods 和 AirPlay 音箱来回切，不再提示“设备已被占用”\* |
| ⌨️ 快捷键 | 每个设备一个，不用开菜单 |
| 🔊 独立音量 | 每个设备各调各的 |
| 📊 菜单栏音量 | 图标旁显示音量和静音 |
| 🪶 原生又轻量 | 使用 SwiftUI、AppKit 和 Core Audio，没有第三方依赖，安装包只有 2.9 MB |
| 🆓 免费开源 | MIT 协议，没有广告，不用登录，中英双语 |

\* 需 ToneHop 运行中，在 macOS 27 上启用（已在 27.0.1 上测试），详见 [AirPlay 与其他限制](#airplay-与其他限制)。

**为什么做这个？** 在 macOS 里，从 AirPlay 音箱切到 AirPods 再切回来，系统常常会提示“设备已被占用”，只能等一会儿或重新连接。ToneHop 运行时会认出系统留下的旧连接并直接接回，所以不管你是点菜单还是按快捷键，都能直接切回去。

**[下载适用于 Apple 芯片的 ToneHop v0.1.2](https://github.com/iamdevindeng/tonehop/releases/tag/v0.1.2)** · [所有版本](https://github.com/iamdevindeng/tonehop/releases)

<p align="center">
  <img src="docs/images/tonehop-menu.png" width="328" alt="ToneHop 英文界面：音频输出设备列表、音量控制和快捷键">
</p>

## 下载与安装（普通用户）

前往[发布页面](https://github.com/iamdevindeng/tonehop/releases)下载安装包：

- **macOS · Apple 芯片：** [ToneHop-0.1.2-arm64.dmg](https://github.com/iamdevindeng/tonehop/releases/download/v0.1.2/ToneHop-0.1.2-arm64.dmg)

需要搭载 **Apple 芯片的 Mac**，以及 **macOS 27.0 或更高版本**（已在 27.0.1 上测试）。无需安装 Xcode。

### 安装或更新

如果 ToneHop 正在运行，请先右键点击菜单栏图标，选择**退出**。若出现退出确认，请按提示确认。
如果退出时开始清理 AirPlay 流，请等待清理完成后再替换应用。

1. 打开下载的 DMG。
2. 将 **ToneHop.app** 拖入 **Applications（应用程序）**。如果提示已有旧版本，请替换。
3. 推出 DMG。从“应用程序”打开 **ToneHop**。

ToneHop 在菜单栏中运行。启动时不会打开主窗口，也不会更改音频输出。
设备控制和快捷键说明见[初次使用](#初次使用)。

### macOS 阻止打开应用时

此版本采用临时签名（ad-hoc），未经 Developer ID 签名，也未经 Apple 公证。

如果 macOS 提示无法验证开发者，且你信任下载来源，请按以下步骤操作：

1. 在 **系统设置 → 隐私与安全性** 中，找到 ToneHop 的提示并点击 **仍要打开**。
2. 点击 **打开**，确认启动。

此例外仅适用于 ToneHop。详见 [Apple 的说明](https://support.apple.com/zh-cn/102445)。
如果 macOS 提示存在恶意软件或应用已损坏，请停止操作，检查下载文件。

<details>
<summary>验证下载文件（可选）</summary>

从同一发布页面下载配套的 `.sha256` 文件。将它与 DMG 放在同一文件夹中。在该文件夹中打开终端，运行以下命令：

```sh
shasum -a 256 -c ToneHop-0.1.2-arm64.dmg.sha256
```

预期结果为 `ToneHop-0.1.2-arm64.dmg: OK`。请使用与你下载的版本对应的文件名。

</details>

## 从源码构建（开发者）

请安装包含 **macOS 27.0 SDK** 的完整 **Xcode 27.0** 应用。这是本项目已验证的工具链。
最低部署目标为 macOS 27.0。应用没有第三方依赖。

运行开发版前，请先退出已安装的其他 ToneHop 版本，避免两个实例同时使用快捷键配置。

在终端中运行以下命令：

```sh
# 检查当前启用的工具链
xcodebuild -version
xcrun --sdk macosx --show-sdk-version

# 获取源码
git clone https://github.com/iamdevindeng/tonehop.git
cd tonehop

# 构建、启动应用，并检查进程路径
./script/build_and_run.sh --verify
```

也可以在 Xcode 中打开 `ToneHop/ToneHop.xcodeproj`，选择 `ToneHop` scheme。

- **脚本构建的应用：** `build/DerivedData.noindex/Build/Products/Debug/ToneHop.app`
- **日志与测试结果：** `build/`（Git 已忽略此目录）

<details>
<summary>构建选项与测试</summary>

在仓库根目录按需运行以下命令：

```sh
# 构建 Debug，不停止或启动应用
./script/build_and_run.sh --build-only

# 构建并启动或重启当前源码目录中的应用
./script/build_and_run.sh

# 使用模拟音频服务运行全部宿主 XCTest
./script/test.sh

# 跳过耗时的动画/压力套件以便快速验证
./script/test.sh --fast

# 仅运行单个测试套件
./script/test.sh --suite AudioStoreInteractionTests
```

`--verify` 仅检查已启动进程的路径。测试使用模拟音频服务，不会切换系统音频输出。

</details>

<details>
<summary>构建 Release 应用或 DMG</summary>

在仓库根目录运行以下命令。命令会创建新的构建目录，并构建 arm64 Release 应用：

```sh
mkdir -p build/Release.noindex
TONEHOP_DERIVED_DATA="$(mktemp -d "$PWD/build/Release.noindex/source-release.XXXXXX")"
xcodebuild -project ToneHop/ToneHop.xcodeproj \
  -scheme ToneHop -configuration Release -sdk macosx \
  -destination 'platform=macOS' \
  -derivedDataPath "$TONEHOP_DERIVED_DATA" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  DEPLOYMENT_POSTPROCESSING=YES DEPLOYMENT_LOCATION=NO \
  STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=debugging build

open "$TONEHOP_DERIVED_DATA/Build/Products/Release"
```

最后一条命令会打开构建文件夹。

1. 右键点击每个 ToneHop 菜单栏图标，选择**退出**。
2. 将 `ToneHop.app` 复制到“应用程序”。

这些构建采用临时签名，未经 Developer ID 签名或 Apple 公证。上文的首次启动说明同样适用于这里构建出的副本。

运行以下命令，将构建好的应用与 MIT 许可证打包，并生成 SHA-256 校验文件：

```sh
./script/package_dmg.sh \
  "$TONEHOP_DERIVED_DATA/Build/Products/Release/ToneHop.app" \
  "$TONEHOP_DERIVED_DATA/dist/ToneHop-0.1.2-arm64.dmg"
```

打包脚本不会构建或启动应用。它会拒绝覆盖已有的输出文件。

</details>

## 初次使用

切换音频输出：

1. 点击菜单栏图标，打开设备列表。
2. 点击设备名称。

启动 ToneHop 不会更改当前输出。

退出应用：

1. 右键点击菜单栏图标。
2. 选择**退出**。

如果同时满足以下条件，ToneHop 会为 Mac 自带扬声器分配 **Control + Shift + 1**：

- 尚无快捷键配置。
- ToneHop 能可靠识别 Mac 自带扬声器。

其他设备默认没有快捷键。你可以修改或清除此快捷键。已有的空配置会保持为空。

设置快捷键：

1. 点击快捷键输入框。
2. 按下包含 **Command 或 Control** 的组合键。

组合键也可以包含 Option 和 Shift。要清除快捷键，请在输入框中按 Backspace。要取消，请按 Escape。设备不可用时，ToneHop 会保留已保存的快捷键。

界面使用 macOS 为 ToneHop 选择的语言。如果该语言不可用，ToneHop 会使用英语。

更改语言：

1. 在 macOS 设置中选择应用语言。
2. 重启 ToneHop。

## AirPlay 与其他限制

### AirPlay

**AirPlay 使用私有 API。** 系统更新可能改变或破坏设备发现、切换或音量控制功能。macOS 最低部署版本不保证所有 AirPlay 功能都能在每个受支持的系统版本上正常工作。

部分 AirPlay 设备需要先在 **ToneHop 运行期间**，通过 macOS 的“声音”菜单选择一次。在 ToneHop 获得足够信息以安全切换之前，该设备会在列表中保持禁用状态。

尚未持有先前捕获的设备或音频流参照时，ToneHop 仅在同时满足以下条件时才会恢复已有的 AirPlay 流：

- Mac 运行 **macOS 27**（不限小版本，目前只在 27.0.1 上测试过）。其他大版本均未启用此恢复机制。
- 所需的身份与输出检查通过。

此恢复机制不会在启动时自动切换输出。

如果 ToneHop 创建的 AirPlay 流需要清理，应用会在退出时要求确认。确认内容包括切换到 Mac 自带扬声器，并移除该流。取消后应用会继续运行。

ToneHop 只会移除能确认由自身创建的流。它不会移除系统或其他应用创建的流。如果无法确认切换或清理完成，ToneHop 会保持运行。

### 音量与输出

音量支持取决于设备和可用的系统控制接口。ToneHop 无法调节部分设备的音量。更改音量不会连接或切换到该设备。

切换操作会更改默认媒体输出，不会更改系统音效输出。ToneHop 会在系统确认后才显示切换结果。

界面支持英语和简体中文，设备名称保留原始文字。

### 权限与已知限制

应用不需要辅助功能自动化权限或麦克风权限，仅包含用于设备发现的本地网络权限用途说明。

以下场景尚待更广泛实测：更多第三方 AirPlay/蓝牙设备、睡眠与网络切换、长时间运行、全新账户首次权限弹窗，以及完整 VoiceOver 覆盖。

## 社区

感谢 [LINUX DO](https://linux.do) 社区。

## 许可证

[MIT](LICENSE). Copyright (c) 2026 ToneHop contributors.
