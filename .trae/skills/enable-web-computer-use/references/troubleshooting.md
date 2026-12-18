# 排障参考

仅在主流程某一步失败时按需阅读。所有路径以仓库根目录为基准，profile 位于 `~/.dsh/profiles/web/`。

## 1. 开关一扳就弹回，提示“设置未保存，请重试”

含义：Host 的 `settings.mutate` 写入被回滚。根因几乎总是启用时 `cua-macos` 激活失败，而最常见的激活失败是原生 helper 缺失或编译失败。

排查顺序：

1. 看插件页“系统权限”区是否报 `active Service "cuaAccess" is unavailable`。报这个就说明 `cua-macos` 没起来，回到主流程第 2 步构建 helper 并配 `helperPath`。
2. 确认 helper 产物存在：`ls packages/computer-use/cua-macos/native/bin/darwin-arm64/current.json`。缺失就重新跑构建脚本。
3. 确认 profile 里 `cua-macos.config.helperPath` 指向的可执行文件确实存在且可执行。

## 2. Swift 6 工具链编译报 SendingRisksDataRace

现象：`xcrun swift build` 输出大量 `sending '...' risks causing data races [#SendingRisksDataRace]` 并以非零退出。

原因：本机 Swift 6.2+（macOS 26 自带）比仓库代码所用工具链新，把并发检查升级成了错误。

处理：不要手改 Swift 源码。统一用 `scripts/build-cua-helper.sh`，它会临时加 `-Xswiftc -swift-version -Xswiftc 5` 并在结束后还原 `build_app.py`。构建脚本跑完用 `git diff -- packages/computer-use/cua-macos/native/build_app.py` 应为空。

## 3. 屏幕录制在系统设置列表里找不到 helper

这是设计行为，不是故障。Swift 端只用 `CGPreflightScreenCaptureAccess()` 检查状态，从不主动弹授权框；helper 不会自己出现在“录屏与系统录音”列表。需要手动添加：

- 方式一：在 Finder 中把 `DSH Computer Use Dev.app` 拖进录屏列表。
- 方式二：录屏列表点「+」，用 `Cmd+Shift+G` 粘贴 `current.json` 指向的 `.app` 完整路径后添加，再打开开关。

注意区分：列表里的 `Trae CN Computer Use` 是 Trae 自己的组件，不是 DSH helper，不能混用。目标 app 名是 `DSH Computer Use Dev.app`，bundle id `com.deepseek.harness.computer-use.dev`。

添加后必须让 helper 以授权后的新身份启动才稳定生效：重启一次 `pnpm run dev:web`，再回插件页点“重试”。

辅助功能与屏幕录制两项都应显示“已允许”。该状态来自 helper 实时调用 `AXIsProcessTrusted()` 与 `CGPreflightScreenCaptureAccess()`，是权威结果。

## 4. 模型侧报“API 密钥无效 / AUTH”，但密钥其实没丢

DSH 会把多种服务端错误笼统显示成 AUTH。先直连服务端区分，密钥用变量传递、不要回显：

```sh
key=$(sed -nE 's/^[[:space:]]*AAA_API_KEY:[[:space:]]*([^[:space:]]+).*/\1/p' ~/.dsh/.credentials.yaml | head -1)
curl -sS -o /dev/null -w 'models HTTP %{http_code}\n' -H "Authorization: Bearer $key" https://jarvisai.to/v1/models
```

- `models` 返回 200：密钥有效，问题在具体模型配额或协议。
- openai-responses 协议必须流式。非流式会返回 400 `stream_required`；带 `"stream":true` 再测：

```sh
curl -sS -X POST https://jarvisai.to/v1/responses \
  -H "Authorization: Bearer $key" -H 'Content-Type: application/json' \
  -d '{"model":"gpt-6.1-sol","input":"ping","max_output_tokens":16,"stream":true}'
```

常见业务错误码：

- `403 sol_daily_limit`：该整点 sol 配额排满，下个整点恢复；临时切换到 `gpt-6-astra`。
- `400 ... paused until further notice`：该模型暂停供应，按提示换模型。

## 5. 首次 cua.listApps 瞬间失败、随后自动成功

helper 第一次建立 unix socket 有握手开销，首次调用可能失败一次，智能体自动重试即成功，属正常冷启动，不是故障。Host 日志若没有 CUA 运行时错误即可忽略。

## 6. 凭证与配置位置速查

- profile 配置：`~/.dsh/profiles/web/cordis.patch.yml`
- 凭证存储：`~/.dsh/.credentials.yaml`（`refs:` 块按环境变量名存密钥，如 `AAA_API_KEY`）
- helper 产物：`packages/computer-use/cua-macos/native/bin/darwin-<arch>/current.json` 与同目录 bundle
- ad-hoc 签名按代码哈希归属 TCC 权限：重新构建导致二进制变化后，辅助功能与屏幕录制授权可能需要重新授予。
