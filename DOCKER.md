# Docker 部署指南

本文介绍如何通过 Docker 部署 markdownify-mcp,以及如何把它接入支持 MCP 的客户端(Claude Desktop 等)。

## 前置条件

- 已安装 Docker(20.x 及以上即可)
- 在宿主机上准备一个统一的目录用来放待转换的文件,本文一律用 `~/docker/markdownify`(Windows 上即 `C:\Users\<你>\docker\markdownify`)

## 1. 构建镜像

在仓库根目录执行:

```sh
docker build -t markdownify-mcp .
```

`Dockerfile` 是三阶段构建:`base` 装 Python 与 `markitdown[all]`(包含 PDF / Office / 音频转写 / 图像 OCR 全部转换器),`builder` 跑 `bun run build`,`runner` 只保留运行时所需的 `dist/` 与生产依赖。最终镜像因为带 `[all]` extras(onnxruntime、pydub 等)会大几百 MB,如果只用 PDF/Office 不需要 audio/image,可以把 `Dockerfile` 里的 `[all]` 改回 `[pdf]` 让镜像更小。

### 通过代理构建(可选,通常不推荐)

> **先试不带代理 build。** 国内直连 PyPI 与 Debian apt 通常很快,而 Clash / V2Ray 这类本地代理一开就会绕到外网节点,反而把 build 拖慢甚至卡住。只在 `pip install` 真的拉不动或 `apt update` 失败的时候才需要走下面这步。

如果本机走代理(比如 Clash 默认在 `127.0.0.1:7890`),**注意:容器里的 `127.0.0.1` 不是你的宿主机**,直接用 `127.0.0.1:7890` 不通。要用 `host.docker.internal:7890` 反指宿主机:

```sh
docker build \
  --build-arg HTTP_PROXY=http://host.docker.internal:7890 \
  --build-arg HTTPS_PROXY=http://host.docker.internal:7890 \
  -t markdownify-mcp .
```

- **macOS / Windows Docker Desktop**:默认能解析 `host.docker.internal`,无需额外配置。
- **Linux**:需要加 `--add-host=host.docker.internal:host-gateway`,或者用 `--network=host`(走 buildx,需 `DOCKER_BUILDKIT=1`)。

`Dockerfile` 里已经声明了 `ARG HTTP_PROXY` / `ARG HTTPS_PROXY`,通过 `--build-arg` 传入后,这两个变量会通过 `ENV` 写进运行时镜像 —— 镜像跑起来时也会走代理。看似方便,但**代理被烧死进镜像**,换机器或者代理地址变了就得单独清空。**运行时是否走代理建议放到 `docker run` 阶段决定**(见第 5 节)。

## 2. 运行容器

> ⚠️ **MCP 是 stdio 协议,不监听端口。** 容器没有 `-p` 端口映射、Docker Desktop 看不到 ports —— 这是**正确**的,不是 bug。手动 `docker run` 之后看似"卡住",其实是容器在等 stdin 喂 JSON-RPC 消息。正常用法是让 MCP 客户端(Claude Desktop 等,见第 4 节)自己拉起容器,通过它的 stdin/stdout 通信。如果只想验证镜像是否可用,跑第 7 节的 smoke test,或者:
>
> ```sh
> echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}' | docker run --rm -i markdownify-mcp
> ```
>
> 看到一行包含 `serverInfo` 的 JSON 响应即说明 OK。

```sh
docker run --rm -i \
  -v "$HOME/docker/markdownify:/data:ro" \
  -e MD_ALLOWED_PATHS=/data \
  markdownify-mcp
```

几个要点:

- **`-i` 不能省**。MCP 协议走 stdio,容器需要能读 stdin,否则进程立刻退出。
- **`--rm`** 让容器结束后自动清理,每次调用都是干净环境。
- **`:ro`** 把挂载设为只读,服务器只读取文件做转换不会写回,加上 `:ro` 更安全。
- **`-e MD_ALLOWED_PATHS=/data`** 把可访问路径限制在挂载点之内(下一节详述)。

> Windows PowerShell 把 `$HOME/docker/markdownify` 换成 `$env:USERPROFILE\docker\markdownify`,或者直接写绝对路径 `C:\Users\<你>\docker\markdownify`。WSL 下 `$HOME` 指的是 WSL 内的 home,不是 Windows 的。

## 3. 路径挂载与 `MD_ALLOWED_PATHS`

### 关键:容器路径 ≠ 宿主机路径

容器内看不到宿主机的目录树,只看得到你挂载进去的部分。**调用工具时一律传容器内路径**:

```jsonc
// ✅ 正确
{ "filepath": "/data/report.pdf" }

// ❌ 错误 (容器里没有这个路径)
{ "filepath": "/Users/you/docker/markdownify/report.pdf" }
```

把待转换文件全部放进 `~/docker/markdownify`,然后用 `/data/<文件名>` 调用即可。

### 同时挂载多个目录(通常不需要)

markdownify-mcp **不会往挂载目录写任何东西**:转换结果作为 stdout 文本通过 MCP 协议返回给客户端,临时下载文件写在容器内 `/tmp` 里。把待转文件统一丢进 `~/docker/markdownify/` 一处,单目录单挂载就够了。

只有当源文件分散在**多个不相关位置**、不想集中到一个目录时,才有必要挂多个。POSIX 用冒号 `:` 分隔 `MD_ALLOWED_PATHS`,Windows PowerShell/cmd 下用分号 `;`:

```sh
docker run --rm -i \
  -v "$HOME/Documents:/docs:ro" \
  -v "$HOME/Downloads:/dl:ro" \
  -e MD_ALLOWED_PATHS=/docs:/dl \
  markdownify-mcp
```

### 沙盒生效后会发生什么

- 所有文件输入工具(`pdf-to-markdown`、`docx-to-markdown`、`get-markdown-file` 等)拒绝读取 `MD_ALLOWED_PATHS` 之外的路径,直接报错。
- URL 与 git 仓库类工具(`webpage-to-markdown`、`youtube-to-markdown`、`git-repo-to-markdown` 等)不受影响,它们不访问宿主文件。

如果 `MD_ALLOWED_PATHS` 不设置,容器内任意可见路径都能读 —— **强烈建议始终设置**,和挂载点对齐。

## 4. 接入 MCP 客户端

### Claude Desktop

打开 Claude Desktop 的配置文件:

- Windows: `%APPDATA%\Claude\claude_desktop_config.json`
- macOS: `~/Library/Application Support/Claude/claude_desktop_config.json`

加上 `markdownify` 这一项(把 `<你>` 替换成自己的用户名):

**Windows:**

```json
{
  "mcpServers": {
    "markdownify": {
      "command": "docker",
      "args": [
        "run", "--rm", "-i",
        "-v", "C:\\Users\\<你>\\docker\\markdownify:/data:ro",
        "-e", "MD_ALLOWED_PATHS=/data",
        "markdownify-mcp"
      ]
    }
  }
}
```

**macOS:**

```json
{
  "mcpServers": {
    "markdownify": {
      "command": "docker",
      "args": [
        "run", "--rm", "-i",
        "-v", "/Users/<你>/docker/markdownify:/data:ro",
        "-e", "MD_ALLOWED_PATHS=/data",
        "markdownify-mcp"
      ]
    }
  }
}
```

注意事项:

- `args` 里**必须用绝对路径**。Claude Desktop 拉起子进程时不会展开 `$HOME`、`%USERPROFILE%` 或 `~`。
- 让 Claude 调用工具时,告诉它文件位于 `/data/xxx.pdf`,而不是宿主机路径。可以在 system prompt 里直接写明这条规则。
- 改完配置后**重启** Claude Desktop 才会重新拉起 MCP 服务器。

### 通用 stdio 客户端

任何能用 stdio 通信的 MCP 客户端,把上面的 `command + args` 直接复用即可。仓库里 `scripts/docker-smoke-test.sh` 是一个最小的 raw JSON-RPC 调用示例,可以参考。

## 5. 通过代理使用

`youtube-to-markdown`、`webpage-to-markdown`、`bing-search-to-markdown`、`git-repo-to-markdown` 这些工具都需要访问外网。如果本机走 `127.0.0.1:7890` 这类本地代理,有两件事要注意。

### 容器里 `127.0.0.1` 不是你的宿主机

容器有自己的网络命名空间,`127.0.0.1` 指的是容器本身。要让容器内的进程访问宿主机 7890 端口,需要用 Docker 提供的反向引用 `host.docker.internal`:

- **macOS / Windows Docker Desktop**:写 `http://host.docker.internal:7890` 即可,默认就能解析,无需额外配置。
- **Linux**:同样写 `http://host.docker.internal:7890`,但 `docker run` 时要加 `--add-host=host.docker.internal:host-gateway`,或者换成宿主机网卡 IP,或者 `--network=host`。

### 情况 A(推荐):build 不带代理,只在 `docker run` 时通过 `-e` 传

```sh
docker run --rm -i \
  -v "$HOME/docker/markdownify:/data:ro" \
  -e MD_ALLOWED_PATHS=/data \
  -e HTTP_PROXY=http://host.docker.internal:7890 \
  -e HTTPS_PROXY=http://host.docker.internal:7890 \
  markdownify-mcp
```

build 不依赖代理(更快、不容易卡),镜像本身干净;只有运行时才走代理,切换 / 停用都方便。

> Linux 用户:`docker run` 时仍需加 `--add-host=host.docker.internal:host-gateway`,否则容器里解析不了 `host.docker.internal`。

### 情况 B:build 时已经通过 `--build-arg` 传了代理

镜像里 `HTTP_PROXY` / `HTTPS_PROXY` 两个 ENV 已经被写入(见 `Dockerfile` 中的 `ARG` / `ENV` 行),`docker run` 时无需再设。代价是代理被烧进镜像,挪到别的网络环境时得单独清空 ENV(见情况 C)。

### 情况 C:把镜像挪到没有代理的机器上跑

如果镜像是带着代理 ENV build 出来的,挪到没代理的机器后会一直试图走那个代理然后失败。两种处理:

```sh
# 1. docker run 时清空 ENV
docker run -e HTTP_PROXY= -e HTTPS_PROXY= ... markdownify-mcp

# 2. 在新机器上重新 build 一份不带代理的镜像
docker build -t markdownify-mcp .
```

## 6. 常见坑

### 6.1 报错 `Path "..." is outside the allowed directories`

两种可能:

1. 工具收到的是宿主机路径,不是容器路径 → 改成 `/data/...` 这种容器内路径。
2. 挂载点和 `MD_ALLOWED_PATHS` 不匹配 → 检查 `-v` 的右半边和 `-e MD_ALLOWED_PATHS=` 写的是同一个容器路径。

### 6.2 容器一启动就退出

九成是漏了 `-i`。MCP 走 stdio,没有 stdin,Node 进程读完一行就结束了。

### 6.3 `pip install` 在 build 阶段超时

通常是代理没生效或写错了。检查:

- 是不是写成了 `127.0.0.1:7890`(应该是 `host.docker.internal:7890`)。
- macOS/Windows Docker Desktop 默认能解析 `host.docker.internal`;Linux 需要 `--add-host=host.docker.internal:host-gateway` 或 `--network=host`(buildx)。
- 宿主机的 7890 代理是否在监听并能访问 `https://pypi.org`。

### 6.4 build 时报 `./setup.sh: not found`

通常是 Windows 上 clone 仓库时,git 把 `setup.sh` 转成了 CRLF 行尾,Linux 容器里 `#!/bin/bash\r` 找不到解释器。

本仓库的 `Dockerfile` 已经在 `bun install` 上加了 `--ignore-scripts`,跳过 `preinstall.js`/`setup.sh`(`.venv` 在 `base` 阶段已经直接 `pip install` 装好,不需要再走 setup 脚本)。如果你魔改 `Dockerfile` 拿掉了这个 flag 后撞到这个错误,有两种修法:

```sh
# 修法 A: 让 git 不再把 .sh 转 CRLF
git config --global core.autocrlf false
git add --renormalize setup.sh
```

```dockerfile
# 修法 B: 在 Dockerfile 里强制把行尾改回 LF 并加上执行位
RUN sed -i 's/\r$//' setup.sh && chmod +x setup.sh
```

## 7. 验证镜像

仓库自带烟囱测试,会构建镜像、挂载 `src/sample-data`、通过 stdio 调一次 `pdf-to-markdown` 并检查输出:

```sh
bash scripts/docker-smoke-test.sh
```

通过即说明镜像、stdio 通道、`MD_ALLOWED_PATHS` 沙盒都正常。可作为 CI 校验或环境自检使用。

> **Windows 用户**:这是 bash 脚本,在 PowerShell/cmd 里敲会被转发到 WSL,WSL 默认发行版没装好就会报 `execvpe(/bin/bash) failed`。建议改用 **Git Bash**(开始菜单 → Git Bash)直接跑,绕过 WSL。或者干脆跳过这一步 —— 把镜像配进 Claude Desktop(第 4 节),客户端能列出 `markdownify` 工具就说明镜像完全正常,smoke test 不是必须。