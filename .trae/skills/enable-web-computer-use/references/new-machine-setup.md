# 新 Mac 落地清单

在另一台 Mac 上从零获得「自动电脑操作（CUA）+ 生图」能力。git 只同步了功能源码、本技能和启动配置；以下本机项必须在每台设备各做一遍，无法靠 clone 获得。

## 0. 前置工具

- Node（仓库要求见 `package.json` engines，当前提示需 `^24.22.3` 或更高）、pnpm
- Apple Command Line Tools：`xcrun`、`swift`（CUA 原生构建）
- Python 3（生图 MCP 用，纯标准库脚本，无需 pip 装包）

```sh
git clone <你的 fork 地址> deepseek-harness && cd deepseek-harness
pnpm install
pnpm run build:artifacts   # 首次需要完整构建一次；之后日常用 --skip-build
```

## 1. 构建 CUA 原生 helper

```sh
bash .trae/skills/enable-web-computer-use/scripts/build-cua-helper.sh arm64
```

记录输出的 `helperPath`，下一步要填进 profile。Intel 芯片把 `arm64` 换成 `x86_64`，并相应调整下面的 `darwin-arm64` 目录名。

## 2. 准备 profile 配置

复制模板并替换全部 `__...__` 占位符：

```sh
mkdir -p ~/.dsh/profiles/web
cp .trae/skills/enable-web-computer-use/assets/cordis.patch.template.yml \
   ~/.dsh/profiles/web/cordis.patch.yml
```

需要替换：

- `__REPO_ROOT__`：本仓库绝对路径，如 `/Users/you/deepseek-harness`
- `__BUNDLE_HASH__`：第 1 步输出路径里的那串 64 位哈希（也可读 `native/bin/darwin-arm64/current.json` 的 `bundle` 字段）
- `__PYTHON3_ABSOLUTE_PATH__`：`command -v python3` 的绝对路径
- `__MCP_IMAGE_SERVER_PY__`：生图 `server.py` 的绝对路径（见第 5 步）
- `__IMAGE_OUTPUT_DIR__`：图片输出目录，需确保可写

## 3. 配置密钥（不要写进仓库或 profile 明文）

编辑 `~/.dsh/.credentials.yaml`，在 `refs:` 块按环境变量名存值：

```yaml
refs:
  AAA_API_KEY: <jarvisai 的 key>
```

生图密钥 `SILICONFLOW_API_KEY` 放在生图 `server.py` 同目录的 `.env`（见第 5 步），不要提交。

## 4. 授予系统 TCC 权限并重启

1. `pnpm run dev:web -- --skip-build --no-open`，浏览器进入 插件 → 自动电脑操作。
2. 辅助功能：按“申请权限”为 `DSH Computer Use Dev.app` 开启。
3. 屏幕录制：helper 不会自动出现，手动把 `DSH Computer Use Dev.app` 拖进“隐私与安全性 → 录屏与系统录音”，或用「+」粘贴 `.app` 路径添加后打开开关。不要选成 `Trae CN Computer Use`。
4. 重启一次 dev:web，让 helper 以授权后的新身份启动，回插件页点“重试”，两项均显示“已允许”。

## 5. 搭建生图 MCP 服务

`server.py` 在仓库外（`~/.dsh/mcp-servers/siliconflow-image/server.py`），git 不携带，需从旧机复制或重新获取。它只用 Python 标准库，无第三方依赖。

```sh
mkdir -p ~/.dsh/mcp-servers/siliconflow-image
# 把 server.py 放到该目录，然后在同目录建 .env：
#   SILICONFLOW_API_KEY=<你的 siliconflow key>
mkdir -p ~/Documents/deepseek-harness/default-workspace/generated-images
```

确认 profile 第 2 步里 MCP 条目的 `command`、`args`、`DSH_IMAGE_OUTPUT_DIR` 指向本机真实路径后重启。生图工具名形如 `mcp__sf-image__generate_image`。

## 6. 端到端验证

- CUA：新会话发送只读指令，让智能体调用 `cua.listApps`，能真实返回运行应用即通过。
- 生图：新会话让它生成一张图，检查输出目录出现文件。
- 模型若报 AUTH，先用 `references/troubleshooting.md` 第 4 节的 curl 区分是密钥还是配额（如 `sol_daily_limit`），临时可切 `gpt-6-astra`。

## 不能跨设备同步的东西（务必知道）

- `native/bin`、`.build`：gitignore 的构建产物，每台机器各自构建。
- `~/.dsh/` 下的 profile、凭证、MCP 脚本：仓库外，含密钥和机器路径。
- TCC 辅助功能/屏幕录制授权：系统级，每台 Mac 手动授予。
- ad-hoc 签名按代码哈希归属权限，重新构建后授权可能要重授。
