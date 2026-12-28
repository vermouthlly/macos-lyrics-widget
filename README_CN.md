<div align="center">
  <img src="desktop/macos/Resources/AppIcon.png" alt="PrivateRadioWidget Icon" width="96" />
  <h1>Private Radio Widget（私人音乐小窗）</h1>
  <p><strong>原生 macOS Liquid Glass 风格桌面歌词浮窗，集成 Apple Music 控制与同步歌词、可选 Kimi AI 歌曲点评，以及无需手机 App 的 Sony WH-1000XM4 原生蓝牙控制。</strong></p>

  <p>
    <a href="https://github.com/vermouthlly/macos-lyrics-widget/releases/latest">
      <img src="https://img.shields.io/github/v/release/vermouthlly/macos-lyrics-widget?display_name=tag&style=flat-square&color=ff2d55" alt="Latest Release" />
    </a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B%20(macOS%2026%2B%20Liquid%20Glass)-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
    <img src="https://img.shields.io/badge/Go-1.22%2B-00ADD8?style=flat-square&logo=go&logoColor=white" alt="Go 1.22+" />
    <a href="LICENSE">
      <img src="https://img.shields.io/github/license/vermouthlly/macos-lyrics-widget?style=flat-square" alt="MIT License" />
    </a>
  </p>

  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
  </p>

  <p>
    <a href="https://github.com/vermouthlly/macos-lyrics-widget/releases/latest"><strong>⬇️ 下载最新版本（macOS Apple Silicon 免编译安装包）</strong></a>
  </p>
</div>

> **开箱即用**：无需配置 API Key，也无需拥有 Sony 耳机，下载安装即可作为高颜值 Apple Music 悬浮歌词小窗直接使用；AI 歌曲点评与 WH-1000XM4 蓝牙控均为按需启用的增强能力。

---

## 界面预览

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/full-player.png" alt="完整模式：播放控制、同步歌词与 Kimi 歌曲点评" width="360" />
      <br />
      <sub><b>完整模式</b>：Apple Music 播放卡片 + 同步歌词 + Kimi 歌曲画像（演唱 / 歌词 / 出处）</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/headphones-xm4.png" alt="Sony WH-1000XM4 耳机控制详情页" width="360" />
      <br />
      <sub><b>Sony WH-1000XM4 控制面板</b>：蓝牙状态、电量、降噪/环境声与交互设置</sub>
    </td>
  </tr>
  <tr>
    <td align="center" colspan="2">
      <img src="docs/screenshots/lyrics-only.png" alt="仅歌词迷你模式" width="420" />
      <br />
      <sub><b>仅歌词迷你条</b>：一键收起为轻量滚动歌词条，保留顶部切歌与播放控制</sub>
    </td>
  </tr>
</table>

---

## 核心功能

### 1. 原生 macOS 浮窗播放器与实时歌词
- **Liquid Glass 材质小窗**：无标题栏悬浮窗，默认贴靠屏幕右上角，支持整窗拖动、四角缩放与一键收起/展开（macOS 26+ 自动启用原生 Liquid Glass 表面）。
- **Apple Music 无缝联动**：订阅系统 `com.apple.Music.playerInfo` 分布式通知并结合防撕裂 AppleScript 轮询，适配 Crossfade / AutoMix 无缝切歌。
- **双源同步歌词与手动匹配**：优先读取本地缓存，未命中时自动通过 **LRCLIB** 与 **网易云音乐** 拉取 LRC 同步歌词；支持弹窗模糊搜索候选歌词并手动绑定，支持菜单栏快捷微调歌词偏移。
- **仅歌词模式**：点击左上角箭头即可折叠为紧凑歌词条，同时在顶部保留上一首、播放/暂停、下一首快捷控制。

### 2. Sony WH-1000XM4 原生蓝牙控制（无需手机 App）
- 直接通过 macOS `IOBluetooth` RFCOMM 协议与已配对的 **WH-1000XM4** 通信，无需第三方驱动或手机端 Sony App：
  - 菜单栏常驻耳机图标与实时电量百分比；
  - 菜单栏快捷切换**降噪（ANC）**与**触摸板控制**；
  - 完整详情页支持**环境声级别（0–20）**、**聚焦人声**、**Speak-to-Chat** 开关与聆听时长、**摘下暂停**、**摘下后自动关机**。

### 3. Kimi AI 歌曲点评（可选，结构化歌曲画像）
- 切歌后自动调用 Moonshot `/v1/responses` 接口（默认模型 `kimi-k3.1-pro-highspeed`），结合受控联网搜索（`max_tool_calls: 1`）与严格 JSON Schema 输出三段结构化点评：
  - **演唱**：聚焦声线、气息、咬字、音区转换、力度与情感表达。
  - **歌词**：概括叙事视角、核心关系与情绪变化。
  - **出处**：核实是否来源于动漫或电视剧（片头曲 / 片尾曲 / 主题曲 / 插曲）。
- 按歌曲维度缓存结果，切回已点评歌曲秒开；未配置密钥或网络异常时优雅回退到本地占位文案。

### 4. 本地曲库画像（可选）
- 支持导入从 macOS「音乐」App 导出的 XML 曲库（参考 [input/music-library.example.xml](input/music-library.example.xml)），在本地生成结构化曲目与口味画像。

---

## 直接下载安装（推荐）

1. 前往 [**GitHub Releases**](https://github.com/vermouthlly/macos-lyrics-widget/releases/latest) 下载 **`PrivateRadioWidget-v0.1.0-macos-arm64.zip`**。
2. 解压后将 **`PrivateRadioWidget.app`** 拖入 `/Applications`（应用程序）文件夹。
3. 由于个人开源构建采用本地签名（未经过 Apple 公证），首次运行前在终端执行一次隔离属性清理：
   ```bash
   xattr -cr /Applications/PrivateRadioWidget.app
   ```
4. 双击启动 **PrivateRadioWidget**，按弹窗授予「自动化（Apple Music）」权限（如需控制 WH-1000XM4 再授予「蓝牙」权限）。

---

## 可选：配置 Moonshot API Key（启用 Kimi 歌曲点评）

支持两种本机配置方式（进程环境变量优先级高于本机配置文件，**仓库源码不包含任何密钥**）：

**方式 A：写入本机私有配置文件（推荐，双击打包版 `.app` 时自动生效）**

```bash
mkdir -p ~/.config/private-radio
chmod 700 ~/.config/private-radio
cat > ~/.config/private-radio/env <<'EOF'
MOONSHOT_API_KEY=你的_Moonshot_API_Key
EOF
chmod 600 ~/.config/private-radio/env
```

**方式 B：通过环境变量启动**

```bash
export MOONSHOT_API_KEY='你的_Moonshot_API_Key'
export MOONSHOT_BASE_URL='https://api.moonshot.cn/v1'      # 可选
export MOONSHOT_MODEL='kimi-k3.1-pro-highspeed'            # 可选
export MOONSHOT_WEB_SEARCH='1'                             # 可选，设为 0 可关闭联网搜索
```

---

## 从源码构建

### 环境要求
- **macOS 13.0+**（macOS 26+ 自动启用原生 Liquid Glass 窗口表面）
- **Go 1.22+**
- **Swift 6.0+ / Xcode Command Line Tools**
- **Apple Music**

### 开发模式运行

直接运行脚本，会自动编译并启动小窗（若本地 `:8080` / `:8787` 未在线，小窗会自动拉起 Go Core 与 Agent）：

```bash
./script/build_and_run.sh
```

服务日志默认写入 `~/Library/Logs/PrivateRadioWidget/`。

### 打包为可双击独立 `.app`

将 Swift 客户端与两个 Go 二进制（`private-radio-core`、`private-radio-agent`）打包为一体化的 `dist/PrivateRadioWidget.app`：

```bash
# 构建干净的对外发布包（不携带本地个人歌词缓存与曲库文件）
./script/package_app.sh --release --version 0.1.0

# 构建、安装到 /Applications/PrivateRadioWidget.app 并启动健康检查
./script/package_app.sh --install --verify
```

---

## 架构概览与隐私设计

项目采用 **原生 SwiftUI/AppKit 壳 + 两个轻量本地 Go 服务** 架构，由桌面 App 统一拉起、保活并在退出时自动回收：

```text
desktop/macos/   SwiftUI + AppKit 原生小窗、菜单栏常驻、XM4 蓝牙控制、服务托管（ServiceSupervisor）
cmd/core/        本地 Core 服务（127.0.0.1:8080）：上下文解析、Kimi 歌曲点评与缓存
cmd/agent/       本地 Agent 服务（127.0.0.1:8787）：Apple Music 控制、歌词搜索缓存、曲库导入与桌面采样
internal/core/   Core 业务逻辑与 Moonshot Responses/Chat 适配
internal/agent/  AppleScript 播放控制、LRCLIB/Netease 歌词引擎、XML 曲库解析
script/          开发运行脚本（build_and_run.sh）与独立 .app 打包脚本（package_app.sh）
```

- **本机回环隔离**：Core（`127.0.0.1:8080`）与 Agent（`127.0.0.1:8787`）默认仅绑定 `127.0.0.1`，不向局域网暴露。
- **跨站拦截**：服务端仅放行 `127.0.0.1 / localhost / ::1` 的本机 `Origin`，来自外部网页的跨域请求直接返回 `403 Forbidden`；并对 JSON 请求体大小和请求头读取超时做了限制。
- **密钥与个人数据隔离**：API Key 仅保存在本机环境变量或 `~/.config/private-radio/env`（建议 `0600` 权限）；真实曲库 XML、歌词缓存与构建产物均已列入 `.gitignore`。

<details>
<summary>点击展开常用本地接口示例</summary>

```bash
# 读取 Apple Music 当前播放状态
curl http://127.0.0.1:8787/v1/local/player/state

# 播放控制
curl -X POST http://127.0.0.1:8787/v1/local/player/previous
curl -X POST http://127.0.0.1:8787/v1/local/player/playpause
curl -X POST http://127.0.0.1:8787/v1/local/player/next

# 查询 / 模糊搜索歌词
curl "http://127.0.0.1:8787/v1/local/lyrics?title=晴天&artist=周杰伦"
curl "http://127.0.0.1:8787/v1/local/lyrics/search?title=晴天&artist=周杰伦&limit=8"

# 导入手工导出的 Apple Music XML 曲库（放置于 input/music-library.xml）
curl -X POST http://127.0.0.1:8787/v1/local/import-library
curl "http://127.0.0.1:8787/v1/local/library-tracks?limit=8"
```

</details>

---

## 测试

```bash
# Go 后端测试
CGO_ENABLED=0 go test -v ./...

# macOS Swift 核心逻辑测试
swift test --package-path desktop/macos
```

## 开源协议

基于 [MIT License](LICENSE) 开源。
