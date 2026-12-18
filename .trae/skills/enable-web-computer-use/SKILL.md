---
name: enable-web-computer-use
description: 在 Web 源码环境启用并验证 DSH 自动电脑操作 CUA。用于开关打不开、cuaAccess unavailable、原生 helper 未构建、Swift 编译失败或屏幕录制授权缺失时。不适用于桌面端打包问题。
---

# 在 Web 源码环境启用自动电脑操作（CUA）

让 DeepSeek Harness 的 Web 形态（`pnpm run dev:web`）跑通 macOS 自动电脑操作。Web 端本身支持 CUA，无需打包桌面端；卡住通常是原生 helper 没构建或系统权限没授予。

开始前先确认症状，再按顺序执行。每一步都要拿到证据再进入下一步，不要跳步。

## 背景与关键事实

- CUA 由 `packages/computer-use/cua`（开关/服务）和 `cua-macos`（原生 provider）组成。
- 源码方式运行时，启用 CUA 会现场编译 Swift helper。macOS 26 自带的 Swift 6.2+ 会让现有 Swift 6 代码报 `SendingRisksDataRace`，必须用 Swift 5 语言模式编译。
- 屏幕录制权限不会自动注册，需要手动把 helper 加进系统设置。
- profile 配置在 `~/.dsh/profiles/web/cordis.patch.yml`。

## 第 1 步 构建原生 helper

运行技能自带脚本，它会临时注入 Swift 5 编译参数、构建并签名 dev helper，结束后自动还原 `build_app.py`，仓库不留改动。

```sh
bash .trae/skills/enable-web-computer-use/scripts/build-cua-helper.sh arm64
```

成功时末尾打印 `BUILD_OK` 和 `helperPath`。前置要求 Apple Command Line Tools（`xcrun`、`swift`、`node` 可用）。

验证产物：

```sh
cat packages/computer-use/cua-macos/native/bin/darwin-arm64/current.json
git diff -- packages/computer-use/cua-macos/native/build_app.py   # 必须为空
```

## 第 2 步 动态取得 helperPath 并写 profile

helper 路径含内容哈希，每次构建可能变化，不要写死，用命令推导：

```sh
BIN=packages/computer-use/cua-macos/native/bin/darwin-arm64
HELPER="$BIN/$(/usr/libexec/PlistBuddy -c 'Print :bundle' "$BIN/current.json")/DSH Computer Use Dev.app/Contents/MacOS/dsh-cua-native"
test -x "$HELPER" && echo "$HELPER"
```

编辑 `~/.dsh/profiles/web/cordis.patch.yml`，确保存在这两个顶层条目（`helperPath` 用上一步输出的绝对路径）：

```yaml
- id: ui-cua
  name: "@deepseek-ai/dsh-cua"
  config:
    enabled: true
- id: cua-macos
  name: "@deepseek-ai/dsh-cua-macos"
  config:
    helperPath: "<上一步输出的绝对路径>"
```

`helperPath` 的作用是让激活时直接使用已构建的 helper，跳过会失败的现场编译。

## 第 3 步 重启服务让配置生效

profile 改动需重启才确定生效。先停掉占用 3080 的现有 dev:web，再用增量模式启动（复用构建产物，较快）：

```sh
pnpm run dev:web -- --skip-build --no-open
```

等待日志出现 `dsh web: http://127.0.0.1:3080/?token=...`。启动命令已固化在 `.trae/environments/run.json`。

## 第 4 步 授予两项系统权限（需人工，无法代办）

浏览器进入 插件 → 自动电脑操作，确认“系统权限”面板正常渲染、不再出现 `cuaAccess ... unavailable`。然后：

1. 辅助功能：通常会自动注册，按“申请权限”在系统设置开启 `DSH Computer Use Dev.app`。
2. 屏幕录制：helper 不会自动出现，需手动添加。在 Finder 中把 `DSH Computer Use Dev.app` 拖进“隐私与安全性 → 录屏与系统录音”列表，或用列表的「+」粘贴第 2 步的 `.app` 路径添加，再打开开关。

注意不要选成 `Trae CN Computer Use`，那是 Trae 的组件，不是 DSH helper。

授权后重启一次服务，让 helper 以授权后的新身份启动，再回插件页点“重试”，两项都应显示“已允许”。

## 第 5 步 端到端验证

新建一个会话，发送只读最小指令（不点击、不输入）：

> 请使用自动电脑操作（cua），只调用 cua.listApps 列出当前运行的应用，不要点击、不要键盘输入、不要修改任何内容。

成功标准：智能体真实返回系统当前运行的应用名（如访达、Trae CN、Google Chrome 等），任务正常完成。这证明 模型 → CUA 工具 → 原生 helper → 辅助功能 → 数据回传 全链路打通。

若模型侧报“API 密钥无效/AUTH”，多半是模型配额而非密钥问题，见排障参考第 4 节，必要时把模型切到可用的 `gpt-6-astra`。

## 关键路径速查

| 用途 | 路径 |
| --- | --- |
| profile 配置 | `~/.dsh/profiles/web/cordis.patch.yml` |
| 凭证存储 | `~/.dsh/.credentials.yaml`（`refs:` 块） |
| helper 收据 | `packages/computer-use/cua-macos/native/bin/darwin-arm64/current.json` |
| 构建脚本 | `.trae/skills/enable-web-computer-use/scripts/build-cua-helper.sh` |
| profile 模板 | `.trae/skills/enable-web-computer-use/assets/cordis.patch.template.yml` |
| 新机落地 | 见 [references/new-machine-setup.md](references/new-machine-setup.md) |
| 排障细节 | 见 [references/troubleshooting.md](references/troubleshooting.md) |

## 跨设备复用（在另一台 Mac 上）

git 只带走功能源码、本技能和启动配置；helper 产物、profile、密钥、TCC 授权、生图服务都进不了仓库。新机完整落地步骤见 [references/new-machine-setup.md](references/new-machine-setup.md)，profile 直接从 [assets/cordis.patch.template.yml](assets/cordis.patch.template.yml) 复制并替换占位符。

## 维护提醒

- ad-hoc 签名按代码哈希归属 TCC 权限；重新构建使二进制变化后，两项系统授权可能要重新授予。
- 这是针对 Swift 6.2 工具链的本机 workaround，长期应让仓库原生代码适配新并发检查或在 CI 固定旧工具链。
