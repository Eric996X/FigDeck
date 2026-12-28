# FigDeck

Mac 菜单栏里的设备总控台：一屏看到哪些设备在线，点一下直接连过去。

## 核心功能

- 设备在线状态与延时，支持置顶、增删改、配置导入导出
- 一键打开网页、屏幕共享、SSH、远程桌面、RustDesk，或复制地址
- 按所在网络自动切换局域网地址和外网地址
- 可选：按局域网 / 外网自动调整 RustDesk 画质（默认关闭）
- 关机、重启等危险操作收进菜单并二次确认
- 经群晖 NAS 远程唤醒、小米电视 ADB 遥控
- 上下线通知、网络诊断

## 平台限制

- 只支持 **macOS 13 或更新版本、Apple 芯片**。没有 Windows 版，也未在 Intel Mac 上构建和验证。
- Windows 电脑只能作为**被控端**添加（远程桌面、RustDesk、SSH 命令）。

## 从源码编译

```sh
xcode-select --install   # 尚未装命令行工具时
git clone https://github.com/Eric996X/FigDeck.git ~/FigDeck
cd ~/FigDeck
./build.sh
open ./FigDeck.app
```

不需要完整的 Xcode。要装到「应用程序」，先退出正在运行的 FigDeck，再运行 `./build.sh --install`。

图标出现在屏幕右上角菜单栏，不在程序坞。按住 `⌘` 可拖动图标位置。

## 打不开时

应用只做了临时签名，未经 Apple 公证。若首次打开被拦截：打开「系统设置 → 隐私与安全性」，在底部点「仍要打开」。自己从源码编译通常不会遇到。

首次访问局域网时请允许「本地网络」权限。

## 配置

首次启动带几台示例设备，地址用的是文档示例网段，不会连通。在面板里编辑或删除即可。

配置保存在 `~/Library/Application Support/FigDeck/`：

| 文件 | 内容 |
| --- | --- |
| `devices.json` | 设备列表：`name`（必填）、`role`、`host`、`lanHost`、`port`、`mac`、`rdid`、`note`、`actions` |
| `settings.json` | 网络切换、探测、唤醒、通知等设置 |

示例：

```json
[
  {
    "name": "办公电脑",
    "host": "100.64.0.11",
    "lanHost": "192.0.2.11",
    "port": [3389],
    "actions": [{ "title": "远程桌面", "type": "rdp", "value": "" }]
  }
]
```

导出的配置文件包含你的地址、用户名和自定义命令，请勿公开分享。只导入可信来源的配置：命令动作会以当前用户身份执行。

## 在外网访问（Tailscale）

FigDeck 本身不做组网。要在外面访问家里或办公室的设备，需要自备 [Tailscale](https://tailscale.com/) 之类的组网工具。

1. 控制端和被控设备都安装并登录 Tailscale。
2. 设备的 `host` 填 Tailscale 地址，`lanHost` 填局域网地址。
3. 在「设置 → 网络与唤醒」填写办公室网段前缀（例如 `192.0.2.`，换成你自己的）。

网段留空时不区分内外网，一律使用 `host`。

## 其他说明

- **RustDesk 画质同步**：开启后，连接前会改写 RustDesk 对应连接的画质、编码和帧率设置。默认关闭。
- **远程唤醒**：只支持经群晖 NAS 中转，需开启 SSH、配置密钥免密。
- **电视遥控**：需安装 adb（`brew install android-platform-tools`）并在电视上允许网络调试。
- **更新**：仓库放在 `~/FigDeck` 时，可在设置里检查更新，或在仓库目录运行 `./update.sh`。更新会拉取并编译仓库里的最新代码。

## 自检

退出应用后运行：

```sh
./FigDeck.app/Contents/MacOS/FigDeck --self-check
```

## 许可证

[MIT](LICENSE)
