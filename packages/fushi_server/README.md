# fushi_server — 无头 Fushi 服务端（Linux / Windows，Docker 镜像）

`fushi_server` 是 Fushi 的无 GUI 服务端：一个 CLI 进程，跑与桌面 Fushi **同一份**互联
host（`packages/fushi_engine`），带 WebUI。装在 NAS / 家用服务器 / VPS 上，手机和桌面
Fushi 通过「互联」配对后，把这些活丢给它：

| 能力 | 协议 | 说明 |
|---|---|---|
| 媒体库 host（视频 / 书 / 漫画 / 有声书 / 词典包） | `/api/library/*`（冻结面） | 服务端扫描本机目录入库，客户端浏览、拉流、同步进度 |
| 漫画整卷 OCR | `/api/manga_ocr/*` | 客户端上传卷，服务端跑 ONNX 检测+识别，回传 mokuro |
| 截屏识字 | `POST /api/ocr/screen[?region=x,y,w,h]`（能力位 `screenOcrV1`） | body 是一帧截图（JPEG / PNG / WebP），返回逐行文字、行框与逐字框（截图像素坐标）；整帧当文字图走 PP 行检测 + 逐行识别，常驻会话空闲 5 分钟释放。给 Steam Deck 游戏内识字等用，模型同上（`ocr models pull`） |
| 字幕识别（ASR） | `/api/jobs`（kind=`asr`） | 客户端上传音轨或指定 host 视频，服务端转录成 SRT + token 时间轴 |
| 代下载 | `/api/downloads` | 内置 libtorrent 引擎或外接 qBittorrent，落 `<data>/documents/anime_downloads/content` 后自动入库。能力位 `kinds` = `video` / `novel` / `manga` / `audiobook`：非视频整包走引擎发现导入执行器按域入库（小说 EPUB / 文本转 EPUB、漫画 cbz/zip 图包、有声书正文+字幕+音频对齐）。**不收游戏**（服务端没有游戏库，投了 400）；小说包里的 **PDF** 不能导入（要 app 的 pdfrx 栅格化），任务以 `unsupportedOnThisHost` 挡下；cbr / cb7 / rar 与 zip 一样由原生库解，不需要外部工具 |
| 借出 BT 引擎 | `/api/torrent-engine` | 已配对设备把本机引擎当自己的**下载后端**用（app「下载后端 = 互联设备」）：任务、整理、入库都在对端，这里只跑 BT。只认已配对设备自己的凭据（共享 token 403）；远程只看得见、改得了经本路由加进来的种子（租约存 `<documents>/anime_downloads/peer_leases.json`，并进内置引擎的 resume 保留集合，重启不丢）；保存目录 / 移动目标只能落在本机下载根或 `torrent.peer_roots` 之下 |
| 内容订阅 | `/api/subscriptions` | 订阅在 host 上创建、由 host 周期检查（用户添加的 BT 站 / Torznab）并投进自己的下载管线；客户端发现页可选「运行在 host」 |
| 配置文件（Profile）寄存 | `/api/interconnect/profile`（GET / PUT，仅 TLS） | 设备「互联 → 上传配置」把配置方案推到服务端寄存，另一台设备「下载配置」拉走；服务端只寄存不应用。默认关（`profile_transfer`） |
| 跟随已配对设备登录 Fushi 账户 | `/api/interconnect/leaderboard-link`（POST，仅 TLS） | 标为「我的设备」的已配对设备在本机没有账户时，跟随服务端当前 Profile 的排行榜账户自动登录（服务端代绑对端公钥）。总闸 `leaderboard_link` 默认开，但配对从不自动标「我的设备」，要管理员手动标 |
| WebUI / admin API | `http(s)://<host>:38780/` | 状态、配对 PIN、库内容（设备推送 / 扫描根 / 代下载的全部条目）与库根管理、上传、任务、下载、模型、设置、日志 |

设计文档：[`docs/specs/2026-09-08-fushi-server-headless-design.md`](../../docs/specs/2026-09-08-fushi-server-headless-design.md)。

## 安装

从独立发布仓 [hajisensai/fushi-server](https://github.com/hajisensai/fushi-server/releases)
下包（源码在本仓；那边的 `release.yml` 回调本仓 `release-server.yml` 构建；beta 是
prerelease，formal 是 Latest）：`fushi_server-<version>-<seq>-linux-x64.tar.gz` /
`fushi_server-<version>-<seq>-windows-x64.zip`。改到服务端（或它的依赖包 / 随包原生库）的
PR 也在 `build-multiplatform.yml` 的 `linux-server` job 出一份 `fushi_server-linux-x64`
工件（Actions 页面下载）。布局：

```
fushi_server/
  bin/fushi_server            # 可执行文件（Windows 为 .exe）
  lib/libsqlite3.so           # dart build 的 native asset
  lib/libfushi_torrent_ffi.so # 内置 torrent 引擎（Linux 静态链 libtorrent/boost/openssl，零运行库依赖；Windows 为 DLL + 3 个运行时 DLL）
  lib/libonnxruntime.so*      # onnxruntime 1.22.0 CPU 版（OCR / ASR）
  README.md
```

解压到任意目录即可（例 `/opt/fushi_server`）。**目标机运行期依赖**：

- Linux：glibc ≥ 2.35（Debian 12 / Ubuntu 22.04 及以后）。内置 torrent 引擎与 onnxruntime 都随包、静态，不用装 `libtorrent-rasterbar` / `libssl`。CI 产物（`build-multiplatform.yml`）与正式发布包（`release-server.yml`）都在 ubuntu-22.04 上编，出包前 `.github/scripts/check_glibc_baseline.sh` 对 bundle 里每个 ELF 跑 `objdump -T`，要求的 GLIBC_ 版本超过这里写的基线就判红（基线数字只在该脚本与本句两处，改一处必须改另一处）。
- `ffmpeg` / `ffprobe`：视频封面抽帧、ASR 音轨解码、下载后转封装。不在 PATH 时在配置里写 `ffmpeg:` / `ffprobe:` 路径（直接生效，不需要环境变量；`FUSHI_FFMPEG` 仍认，配置优先）。
- 局域网自动发现（可选）：`avahi-utils`（有 `avahi-publish` 就广播 `_fushi-sync._tcp`；没有也能手输地址配对；广播程序中途退出时日志写明原因，按 5 秒起、最多 5 分钟的间隔重启）。

本机自己构建（任何平台，需 Dart SDK ≥ 3.8）：

```bash
cd packages/fushi_server
dart pub get
dart build cli            # 产物 build/cli/<os>_<arch>/bundle/
```

`dart compile exe` **不行**：sqlite3 是 native asset，只有 `dart build cli` 会把它打进 bundle。

## 快速开始

```bash
cd /opt/fushi_server
bin/fushi_server init                # 生成 fushi_server.yaml（含随机 admin_token）
$EDITOR fushi_server.yaml            # 填 libraries[]
bin/fushi_server serve --scan        # 起服务 + 首次扫描
```

启动后终端打印互联端口、TLS 指纹、WebUI 地址。浏览器开 `https://<host>:38780/`（自签证书，浏览器会警告一次），输入 `admin_token` 登录。

在手机/桌面 Fushi：设置 → 互联 → 添加设备 → 输入 `<host>:38765`。服务端终端与 WebUI「配对」页会显示 6 位 PIN，在 Fushi 里输入即完成配对。

### systemd

```ini
# /etc/systemd/system/fushi_server.service
[Unit]
Description=Fushi headless server
After=network-online.target

[Service]
User=fushi
WorkingDirectory=/opt/fushi_server
ExecStart=/opt/fushi_server/bin/fushi_server serve --config /opt/fushi_server/fushi_server.yaml
Restart=on-failure
RestartPreventExitStatus=75

[Install]
WantedBy=multi-user.target
```

两个退出码分工：

- **10 = 远程更新装好了新版，请重启**（`Restart=on-failure` 据此拉起新版，见下文「远程更新」）。
  别写成 `Restart=no`，也别把 10 列进 `SuccessExitStatus=`／`RestartPreventExitStatus=`，否则更新
  装完服务就停在那里。
- **75 = 冲突**：数据目录被另一个 fushi_server（serve 或离线命令）占着、端口被占。重启也解决不了，
  `RestartPreventExitStatus=75` 让服务停下（`systemctl status` 里是 `status=75/TEMPFAIL`），而不是
  反复重启直到撞上启动频率上限。解决占用后 `systemctl restart fushi_server`。

停机（`systemctl stop`、Ctrl+C、远程更新装完）先等正在写的备份写完，其余收尾最多 60 秒：超过就强制
退出，退出码不变（远程更新仍是 10）。环境变量 `FUSHI_SERVER_STOP_DEADLINE_MS=<毫秒>` **只给测试用**：改短这个
时限（启动打警告），别在正式部署里设。

`<data>/logs/fushi_server.log` 写不进去时（盘满、目录只读）服务照常跑，那段时间的日志只在 stderr 与
WebUI「日志」里，每 30 秒再试一次文件；写满 8 MB 滚动成 `fushi_server.log.1`。stdout / stderr 自己写失败
（重定向到写满的盘、接管道的程序退出了）时服务也照常跑，但**直到重启都不再往那里输出**（腾出空间也不恢复，
含 stdout 上的配对 PIN）；日志文件不受影响，它自己恢复后照常写。

`User=` 要对安装目录有写权限（换包是在 `bin/`、`lib/` 里改名）。

### Windows 服务

`fushi_server.exe` 不是原生 Windows 服务，要用服务包装器托管：退出码 **10**（远程更新装完）必须
自动重启；**75**（冲突：数据目录 / 端口被另一个实例占着）最好不重启，重启也解决不了。安装目录放在服务账户能写的地方（如 `C:\fushi_server`，
不要放 `Program Files`）。

NSSM（默认 `AppExit` 就是 Restart；可按退出码单独设，75 设成 Exit 就停下）：

```bat
nssm install fushi_server C:\fushi_server\bin\fushi_server.exe serve --config C:\fushi_server\fushi_server.yaml
nssm set fushi_server AppDirectory C:\fushi_server
nssm set fushi_server AppExit Default Restart
nssm set fushi_server AppExit 75 Exit
nssm start fushi_server
```

WinSW（不写 `<onfailure>` 就不重启，必须显式配；它不分退出码，75 也会重启，所以把间隔设长些，
冲突时看日志处理占用）：

```xml
<service>
  <id>fushi_server</id>
  <name>fushi_server</name>
  <executable>C:\fushi_server\bin\fushi_server.exe</executable>
  <arguments>serve --config C:\fushi_server\fushi_server.yaml</arguments>
  <workingdirectory>C:\fushi_server</workingdirectory>
  <onfailure action="restart" delay="30 sec"/>
</service>
```

直接在终端 / 计划任务里跑的 `serve` 退出后没人拉起，远程更新装完需要手动再起一次。

### Docker

[`docker/`](docker/) 里是镜像与 Compose 配置（Debian trixie-slim，带 `ffmpeg` / `ffprobe` / `7z`）。
逐步上手（首次启动、admin_token、配对、加库、更新、NAS、排错）见英文的 [docker/README.md](docker/README.md)。

```bash
cd packages/fushi_server/docker
cp .env.example .env             # PUID / PGID、端口、配置与媒体目录、首次语言、可选 API key
docker compose up -d --build     # 从本仓源码构建（首次 30 分钟以上，之后走 BuildKit 缓存）
docker compose logs fushi-server # 首次启动打印 admin_token；配对时 PIN 也打在这里
```

- **构建方式**：默认 `docker-compose.yml` 用 `Dockerfile.source` 从本仓源码多阶段构建：`toolchain` 服务
  （`scale: 0`，从不运行）构建 `tool/linux/Dockerfile` 工具链镜像，作为命名上下文给构建阶段；构建上下文是
  仓库根，`Dockerfile.source.dockerignore` 挡掉构建产物与缓存。不用 Compose 时：
  `bash packages/fushi_server/docker/build_source_image.sh`（只送 `git ls-files` 列出的源码）。
  构建阶段跑的是 `tool/build_linux_bundle.sh all`，与 `release-server.yml` 出 Linux 发布包同一份
  脚本，所以源码镜像与发布包的命令、布局一致，改构建只改这一处。
  `docker-compose.bundle.yml` 改用 `Dockerfile` 打包已发布的 release（约 1 分钟，但只与最新 release 一样新）：
  默认取 `FUSHI_SERVER_REPO` 最新一个带 linux-x64 包的 release，`FUSHI_SERVER_TAG` 钉版本，核对 GitHub
  给的 SHA-256；`docker/dist/` 里放 `fushi_server-*-linux-x64.tar.gz` 则用本地包（`build-multiplatform.yml`
  的 `linux-server` 工件可能要比 trixie 新的 glibc，`check_bundle_libs.sh` 在构建时就报错）。
- **预构建镜像**：每次 fushi-server 发版，`release-server.yml` 的 docker job 都用同一份 Linux 包
  打镜像、冒烟后推到 `ghcr.io/hajisensai/fushi-server`。通道与版本号与 app 一致：正式版
  `latest` / `<x.y.z>` / `<x.y>` / `<x>`，测试版 `beta` / `<x.y.z>-beta.<seq>`，调试版 `debug` /
  `debug-<seq>`。在 `.env` 设 `FUSHI_IMAGE=ghcr.io/hajisensai/fushi-server:latest`（或 `:beta` / `:debug`），
  `docker compose up -d`（不加 `--build`）。
- **架构**：只有 linux/amd64。发布包和全部原生库（libtorrent、Rust 内核、fushidicts、onnxruntime）
  目前只出 x64，arm64（树莓派、部分 ARM NAS）暂不提供。
- **语言**：`.env` 的 `FUSHI_LANGUAGE`（`en` / `zh`）只在首次启动时写进配置（`init --language`；打包的
  release 早于语言设置时忽略）。之后以 WebUI「设置」为准：入口脚本与容器里的 `fushi_server` 包装都不把
  这个变量交给服务端进程；临时用另一种语言跑一条命令用 `FUSHI_CLI_LANGUAGE`。
- **数据**：全部在 `/config` 卷：`fushi_server.yaml` 与 `data/`（数据库、配对与 TLS 身份、封面、日志）。
  首次启动由 `fushi_server init` 生成配置（`data_dir: /config/data`、随机 admin_token）。备份这一个目录即可。
- **媒体库**：媒体目录挂到 `/media`（`FUSHI_MEDIA_DIR`），在 WebUI「库」里或 `libraries[]` 里按容器内
  路径添加（如 `/media/anime`，kind `video`）。
- **权限**：镜像不以 root 运行（默认 1000:1000，compose 用 `.env` 的 `PUID:PGID` 作 `user:`），也不改任何
  文件属主：配置目录要对该用户可写，媒体目录可读（上传落盘的库根要可写）。首次启动前先以自己的用户
  `mkdir -p config media`，否则 Docker 会以 root 建目录；目录不可写时日志会给出 `chown` 命令。
  `docker compose exec fushi-server fushi_server ctl …` 同样以 `PUID:PGID` 运行；没给 `-c` 时用
  `/config/fushi_server.yaml`，相对路径按你所在的目录算（`exec -w /media … ctl lib add ./anime` 加的是 `/media/anime`）。
- **端口**：38765（互联，TLS）、38780（WebUI / admin API，`https://`）、6881 tcp+udp（内置 torrent）。
  宿主侧端口可在 `.env` 改（`FUSHI_SYNC_PORT` / `FUSHI_WEBUI_PORT` / `FUSHI_TORRENT_PORT`），同机已有桌面 Fushi
  占着 38765 时用得上；配对时输入改后的端口。健康检查打无鉴权的 `GET /api/ping`（互联端口）。
- **配对**：容器不做局域网 mDNS 广播（镜像里没有 avahi，默认 bridge 网络也传不出组播），Fushi 的
  局域网列表里看不到它：在 Fushi 里手动输入 `<宿主机地址>:38765`。`network_mode: host`（仅 Linux 宿主）
  省掉端口映射，但同样不广播。
- **配对链接 / 二维码**：bridge 网络里服务端只知道容器地址（`172.x.x.x`），手机连不上。先在 WebUI
  「设置」→「远程访问」→ 公网地址里填手机能连的地址（如 `https://192.168.1.20:38765`，宿主机地址 +
  `FUSHI_SYNC_PORT`），保存即生效，再到「配对」页生成链接。
- **密钥**：`FUSHI_*` 环境变量（OpenSubtitles / SubDL / Jimaku / AniDB / Bangumi / Plex 等）写进 `.env`
  （已 git-ignore），优先于服务端里存的值；不要写进镜像或 Dockerfile。
- **更新**：`git pull` 后 `docker compose up -d --build`（或拉新的预构建镜像）。用 `docker-compose.bundle.yml`、
  没设 `FUSHI_SERVER_TAG` 时要先 `docker compose -f docker-compose.bundle.yml build --no-cache` 再 `up -d`：
  Docker 看不出有新 release，`up -d --build` 会一直用缓存里下载好的旧版。容器里的应用内远程更新被拒，
  启动时也不做换包收尾（见「远程更新」）。新版升级过数据库后不能换回旧镜像（旧版拒开更高 schema 的库），
  换版前备份 `/config`。
- **NAS**：Unraid 模板 `docker/unraid/fushi-server.xml`（需要预构建镜像）；Synology / TrueNAS SCALE 的做法见
  `docker/README.md`。
- CI：`server-docker.yml` 在改到 `docker/` 的 PR 上构建发布包镜像、校验两个 Compose 文件并跑
  `smoke_test.sh`（首启 init、属主、健康检查、admin API、工具），**不推送**任何镜像仓库。

## 配置文件 `fushi_server.yaml`

文件里有 `admin_token`、密码和 AI key，所以新建时权限是 0600（用 root 跑 `init` 时属主跟随数据目录或配置所在
目录），服务端或命令行每次写回时也把其他用户的读权限收掉。例外：属主与数据目录不同（服务用另一个用户读它）、
或设了 ACL 的文件按你设的权限保留；`0640` 这类没给其他用户权限的也不动。写回先写临时文件再替换，配置是
符号链接时写它指向的文件；不能替换的（Docker 只挂了这一个文件、目录不可写）就地写。

```yaml
data_dir: "data"              # 相对配置文件所在目录；DB / 互联身份 / 任务 / 日志 / 下载都在这
port: 38765                   # 互联协议端口（客户端连这个）
bind: "0.0.0.0"
tls: true                     # 自签证书 + 指纹 TOFU；关掉只在可信内网
device_name: "nas"
language: "en"                # 界面语言（WebUI 与命令行输出）：en / zh；init 写 en，旧配置没有这一行时按 zh；WebUI「设置」可改，保存即生效；环境变量 FUSHI_LANGUAGE 优先
lan_requires_pin: true        # 无头进程没有审批弹窗，PIN 是唯一人因；别关
admin_port: 38780             # WebUI / admin API；0 = 关闭
admin_bind: "0.0.0.0"
admin_token: "..."            # init 生成；忘了用 `fushi_server admin reset-token`
subtitle_language: "ja"       # 扫描视频时 sidecar 字幕匹配语言；也是代下载配字幕 / 补字幕的显式字幕语言（硬过滤，留空 = 不限）
metadata_locale: "zh-CN"      # 刮削资料语言（BCP-47）：TMDB 文字/海报语言由它派生；偏好表显式设过 video_metadata_locale 时以偏好为准；改了重启生效
scan_scrape: true             # 扫描后自动补刮「从未识别过」的视频作品（见下文「视频刮削」）
# tmdb_api_key: "..."         # TMDB API key。服务端没有 app 的内置 key，不填则 TMDB 不可用；改了重启生效
scan_prune: true              # 扫描后回收「文件已消失」的视频条目（带护栏，见下文）
profile_transfer: false       # 允许已配对设备推送 / 拉取配置文件（Profile，见下文「配置文件寄存」）；默认关，WebUI 可开，保存即生效
remote_update: false          # 允许已配对设备远程更新本服务端（见下文「远程更新」）；默认关，WebUI 可开，保存即生效
leaderboard_link: true        # 允许「我的设备」跟随本机排行榜账户自动登录（见下文「跟随已配对设备登录」）；保存即生效
lookup_chinese_script_variants: false   # 中文查词简体 ↔ 繁體互查（见下文「词典与远程查词」）；默认关，与 app 一致；WebUI 可开，保存即生效
# ffmpeg: "/usr/bin/ffmpeg"    # 可执行路径（优先于 FUSHI_FFMPEG 与 PATH）；空 = PATH
# ffprobe: "/usr/bin/ffprobe"
# onnxruntime_library: "/opt/ort-gpu/lib/libonnxruntime.so"   # 换 GPU 版 ORT 时指过去
upload_quota_bytes: 53687091200   # WebUI 上传累计配额（50 GB），防被当网盘；WebUI 可改，保存即生效
public_urls: []               # 公网 / 反代 / DDNS 地址（如 - "https://nas.example.com"），经 /api/host/addresses 公布给已配对设备自动学习
trusted_proxies: []           # 可信反代地址（IP / CIDR，如 - "127.0.0.1"）：只用于配对限速与展示真实来源 IP；带转发头或经本机回环进来的配对请求一律要 PIN，与此项无关
p2p: false                    # 允许经 iroh P2P 隧道远程连接（无公网 IP 时用；会连 iroh 公共中继与发现服务）。需随包 libfushi_p2p（bin/../lib/ 或 FUSHI_P2P_LIB）
p2p_relays: []                # 自建 iroh-relay 地址；空 = iroh 公共中继
torrent:
  engine: "auto"              # auto | embedded | qbittorrent（显式选的不可用就不起下载后端，不会换用另一个；只有 auto 在内置库缺失时退到 qBittorrent）
  # library: "/opt/fushi_server/lib/libfushi_torrent_ffi.so"   # 缺省找 bundle/lib，再找系统路径
  listen: "0.0.0.0:6881,[::]:6881"
  # peer_roots:                 # 借出引擎时除下载根外允许落盘的目录（绝对路径；典型是挂载进来的 app 媒体库共享）
  #   - "/mnt/pc-video"
  tracker_subscription: true    # 新下载自动追加订阅的公共 Tracker 列表（内置引擎与 qBittorrent 都用；开着时会联网拉取列表，与 app 默认一致）；false = 不拉
  tracker_subscription_url: "https://cf.trackerslist.com/best.txt"   # Tracker 订阅地址（http/https）
  upload_blocklist: true        # 不给共享 IP 名单里的地址上传，仍可从它们下载（只对内置引擎；upload_enabled 开着才联网，每 4 小时更新）
  upload_blocklist_url: "https://bcr.pbh-btn.com/combine/all.txt"   # 名单地址（http/https，每行一个 IP / CIDR；默认是 PeerBanHelper 社区的 BTN 名单，CC BY 4.0）
qbittorrent:                  # engine=qbittorrent 或 auto 无内置库时用
  url: "http://127.0.0.1:8080"
  username: "admin"
  password: "..."
ai:                           # 「AI 下视频」助手会话、补字幕前候选重排等用的 AI 提供商（见下文）；整段省略 = 不用 AI、不发任何 AI 请求
  preset: "openai"            # openai / anthropic / gemini / deepseek / qwen / zhipu / … / custom（全部自填）
  api_key: "sk-..."
  # model: ""                 # 空 = 预设的起点模型
  # base_url: ""              # 空 = 预设地址（custom 必填）
  # protocol: ""              # 空 = 跟随预设：openAiCompatible / anthropicMessages / geminiGenerateContent
  reasoning_effort: "none"    # none (provider default) / off / low / medium / high
  allow_insecure_http: false  # 本地推理服务（Ollama / LM Studio）走 http://localhost 时才需要
  images: false               # 模型能看图时打开：字幕校对（subgen / host 任务）会附上视频画面（subgen 可用 --no-frames 关）
  web_knowledge: true         # 联网资料（内置维基站）辅助识别作品 / 列系列
  # web_search:               # 通用联网搜索（可选；省略 = 不联网搜索）。写上即表示同意：
  #                           # 字幕歌词补齐会抓排名前 3 的结果网页正文交给上面的 AI（按 token 计费）。
  #                           # 部分 AI 提供商自带联网搜索（有的收费），用那种提供商可以不配置这里
  #   kind: "searxng"         # searxng / brave
  #   endpoint: "https://searx.example.org"  # searxng 实例根地址，实例需在 settings.yml 打开 json 格式
  #   api_key: ""             # brave 的 X-Subscription-Token
backup:                       # 自动整机备份（见下文「备份与还原」）；不写这一段 = 下面的默认值
  interval: "daily"           # off | daily | every3Days | weekly
  time: "04:00"               # 服务端本地时间；停机错过了，下次启动补跑
  documents: false            # 自动备份带不带 documents/（书 / 封面 / 有声书 / 下载）
  max_total_gb: 5             # 自动备份总大小上限（0 = 不限）；最新一份总是留着
srs:                          # Fushi 复习（见下文「Fushi 复习」）；profiles 为空 = 关闭（默认）
  profiles: []                # 提供哪几份配置文件（uid；每门语言一份）。WebUI「复习」页从同步目录里勾选
  default_profile: ""         # 默认那份；空 = 列表第一份
  rollover_hour: 4            # 换日时刻（配置文件自带设置时以它为准）
  mining_target: "auto"       # 已配对设备转发的卡落到哪：auto（没配好 Anki 时进复习）| review | anki
  mining_decks: {}            # uid → 制卡牌组全名；缺省 = 那份的默认牌组
  profile_names: {}           # uid → 服务端发布的配置文件名；缺省 = 用设备报的名字
ankiconnect:                  # AnkiConnect 兼容接口（Yomitan 等往复习库加卡），默认关
  enabled: false
  bind: "127.0.0.1"           # 非本机地址必须设 api_key 或提供中那几份的 profile_keys，否则拒绝启动
  port: 8765
  api_key: ""                 # 共用 key：落到默认那份；与 profile_keys 设了任意一个后，本机请求也必须带 key
  profile_keys: {}            # uid → 那份专用的 key（Yomitan 里一门语言一个 key）；停止提供的那份的 key 不生效
  cors_origins: []            # 额外允许的浏览器来源；空 = 内置清单
libraries:
  - id: "anime"
    path: "/srv/media/anime"
    kind: "video"             # video | book | manga | audiobook（music 暂不支持，见 docs/agent/server-parity-gaps.md）
    enabled: true
  - id: "manga"
    path: "/srv/media/manga"
    kind: "manga"             # .mokuro 卷、单文件卷（cbz / zip / cbr / rar / cb7）与纯页图目录；PDF 暂不支持
    enabled: true
  - id: "audiobooks"
    path: "/srv/media/audiobooks"
    kind: "audiobook"         # 每个含音频的目录一本（CD1 / Disc 2 分碟子目录并进上一层），可带 EPUB / 字幕；只有音频的不导入（不自动转录）；音频原地引用、不拷贝；已导入的目录重扫时按音频清单 / 字幕变化就地更新（补章节、换字幕）
    enabled: true
```

布尔项写 `true` / `false`，`yes` / `no`、`on` / `off` 也认（带不带引号、大小写都行）；写成别的会拒绝启动并点名那个键，
不会悄悄按默认值跑。

WebUI「设置」页改的就是这个文件；端口 / TLS / 绑定 / torrent / qBittorrent / ORT 路径改后要重启 `serve`。
保存时只提交改过的项，页面开着期间别处（`ctl`、AI 助手）改的设置不会被改回去（订阅页的资源索引器、Anki 页的设置同样，别处新加的索引器也会留着）；把 WebUI 端口设成 0（关闭 WebUI）要再确认一次。

「设置」页的「远程访问」卡片管 `public_urls` / `p2p` / `p2p_relays` 三项，**保存即生效、不用重启**：
公网地址由地址集实时读；打开 P2P 会在正在跑的 host 上起 iroh 端点 + 信任区监听口，关掉则停入站、关监听口、关端点（不再连中继）；
改自建中继会关掉旧端点按新中继重建（NodeId 不变，私钥存在数据目录的偏好表里）。多次快速切换按提交顺序串行执行，以最后一次为准。
`libfushi_p2p` 随包（`bin/../lib/`，或 `FUSHI_P2P_LIB` 指定）是硬依赖：加载不了时端点启动失败并报出库名与试过的路径；`bind` 只监听本机时隧道不启用。
卡片里显示 P2P 是否生效、本机 NodeId、当前中继与直连地址。

## CLI

命令行的帮助、提示与报错按配置里的 `language` 出（新装英文，旧配置没写按中文）；一次性改用 `FUSHI_LANGUAGE=zh fushi_server …`。

```
fushi_server init [--language en|zh] [--port N]  生成配置（--language 写进配置，缺省 en；--port 要在 1–65535，写错退 64 且不写文件）
fushi_server serve [--scan] [--[no-]prune]   起服务（Ctrl-C / SIGTERM 优雅停）；--no-prune 对本进程所有扫描生效
fushi_server scan [--[no-]prune] [--[no-]scrape]   扫描 libraries[] 入库，随后同步补刮（不起服务）
fushi_server status                    打印库/配对概况
fushi_server pair ls | revoke <peerId> --yes   已配对设备（ls 里标 `[我的设备]`；revoke 同时清掉标记）；签给浏览器扩展的 token 也在这里（标 `[浏览器扩展]`），按 id 吊销
fushi_server admin reset-token         重生成 admin_token
fushi_server admin reset-tls           重签 TLS 证书（须先停服；旧版证书 Chrome 报 ERR_CERT_INVALID 时用，已配对设备需重新配对）
fushi_server models status | pull <lang|ocr>   模型状态 / 拉取
fushi_server transcribe <media> --language ja [-o x.srt] [--force] [--cpu]   本地跑一次 ASR（调试）；缺省写在媒体旁边的同名 .srt
fushi_server backup create -o <file> [--force] [--no-documents]   整机备份（服务停着时；在跑时用 ctl backup create）
fushi_server backup restore <file> --yes [--no-config] [--source-data-dir <dir>]  从备份还原（须先停服）
fushi_server backup status                              自动备份计划、上次结果、<data>/backups/ 里的备份
fushi_server backup run [--if-due]                      立即写一份自动备份并修剪（--if-due：没到期 / 没变化就不写，给 cron 用）
fushi_server backup settings [--interval …] [--time HH:MM] [--[no-]auto-documents] [--max-gb N]   看 / 改自动备份计划（须先停服）
```

所有子命令接受 `--config <path>`（默认当前目录 `fushi_server.yaml`）和 `--verbose`。
多给的位置参数一律是用法错误（64），`ctl` 也一样：`ctl dl rm 12 13` 不会只删 12，要逐个执行。

**写出的文件不会悄悄盖掉已有的**：`transcribe`、`video clip`、`export`、`backup create`、`subs download` / `sync -o` / `restore -o`、
`ctl jobs submit` / `result -o` 的输出（`transcribe` 还有同名 `.tokens.jsonl`）已存在时退 1，确认要换加 `--force`
（`subs sync` 是 `--overwrite`：它的 `--force` 只表示「待确认」档的对齐也应用）；检查在识别 / 导出 / 提交之前做，名字太长、目录只读
之类写不进去的也在这时退 1（`.tokens.jsonl` 写不进只提醒，`.srt` 照写）。
输出与输入是同一个文件（只差大小写、经链接指过去都算）或不是普通文件时退 64，加 `--force` 也一样。内容先写同目录的
`.fushi-*.partial*`，做成了才换上去，失败不动原来的文件；做成了却换不上去时草稿留着并报出路径。
中途强行结束会留下这个草稿，扫描不会把它入库，可以直接删。

### 备份与还原

备份的是这台服务端自己（换机 / 重装 / 回滚用），一个 zip：数据库的一致快照（`VACUUM INTO`，
serve 在跑也安全）、复习库 `srs.db` 的一致快照（有才带）、配置文件、数据目录里其余文件（互联身份与 TLS 证书、配对、词典、任务、寄存的
配置方案……）。不进包：`tmp/`、`cache/`、`logs/`、`backups/`、锁文件。`documents/`（书 / 封面 / 有声书 /
下载）默认带上，`--no-documents` 只留设置与状态（`documents/` 下的词典、手动添加的 .torrent、续传
数据照样带上）——还原后库里的条目会指向缺失文件，要重新扫描 / 下载。**备份里有 `admin_token`、
qBittorrent 密码、AI key 等凭据，要当密钥保管。**

包格式 3（数据库 schema 183 起）：库里的文件引用是逻辑路径（根 + 相对路径），还原到另一个 `data_dir`
不用改写；manifest 记下备份那台机器的绝对 `data_dir`。还原到另一个 `data_dir` 时只改两类仍存绝对路径
的东西：落在数据目录里的来源根（服务端自己的下载来源），和内置引擎续传文件（`.resume`）里的保存路径——
都按相对位置换到本机。旧版写的格式 2 包照样能还原：按包里配置记的源 `data_dir` 先把库升上来，旧布局的
目录在下次启动时搬到新布局；包里没有配置、或配置里的 `data_dir` 是相对路径时认不出源路径，拒绝还原，
用 `--source-data-dir <备份那台机器上 data_dir 的绝对路径>` 指定（原地还原就填本机的 data_dir）。

**数据目录布局（schema 183 起与桌面 / 移动端 app 相同）**：词典在 `documents/dictionaryResources/`、
下载在 `documents/anime_downloads/content/`、续传在 `documents/anime_downloads/resume/`、手动 .torrent 在
`documents/manual_torrents/`、互联身份与 WebDAV 根（`sync-data/`、`sync-tls/`）直接在 `support/` 下、本地
音频库在 `support/local_audio/`、可重建缓存在 `cache/`。旧版的 `interconnect/`、`support/dictionaries/`、
`support/manual_torrents/`、`support/torrent/`、`documents/downloads/` 在升级后第一次启动时自动搬过来（同盘改名，
不复制），内置引擎续传文件里的保存路径同时改到新位置；新位置上已有同名的不同文件时拒绝启动并在日志里写明
两边路径，手工处理后重启即可。**单独把 `documents/downloads` 挂成卷的部署要把挂载点改成
`documents/anime_downloads/content`。** **用过外接 qBittorrent 的部署**：qBittorrent 自己记着每个种子的
保存路径，服务端改不了它；只要旧版的下载任务记录表明 `documents/downloads` 里有交给 qBittorrent 的种子，或者
配置里配着 qBittorrent（`torrent.engine` 不是 `embedded` 且填了 `qbittorrent.url`）而远程引擎租约里有没有内置引擎
续传文件的种子，且那里还有文件，升级后的第一次启动就拒绝搬，并写明两边路径、是哪些种子（infohash）、
各凭什么判的（按旧版留下的记录判，与这次 `torrent.engine` 解析成哪个无关：`auto` 下旧版缺内置库用的是
qBittorrent、新版带上了内置库，照样拦）——先在 qBittorrent 里把这些种子「设置保存位置」到
`documents/anime_downloads/content`（连文件一起移；qBittorrent 里已经没有的下载任务就直接把文件移走；
qBittorrent 里没有的租约是删任务时没摘干净留下的悬空租约，从报错写明的 `peer_leases.json` 里删掉那几条），
再重启。没配 qBittorrent 的部署只可能用过内置引擎，悬空租约不会挡升级。

- 服务停着：`fushi_server backup create -o /backup/fushi.zip`。
- 服务在跑：`fushi_server ctl backup create [--no-documents]` 在后台生成到 `<data>/backups/`，
  `ctl backup ls` 看进度，下载走 `GET /api/admin/backups/<name>`（admin_token 鉴权），
  `ctl backup rm <name> --yes` 删除。`ctl backup run` 立即跑一次自动备份，`ctl backup schedule` 看计划与状态，
  `ctl backup schedule '{"interval":"weekly","time":"03:30"}'` 改计划（也可在 WebUI「备份」页改）。
- 不进包的：`tmp/`、`cache/`、`logs/`、`backups/`、`pre-restore/`，登记成缓存的目录，以及**能重新下载的模型**
  （`models pull` 与首次用到时自动下载的语音识别 / OCR / RWKV / 分格模型和 MOSS 运行库；手动、自动、更新前备份
  都一样）。没带的模型记在包的 `manifest.json`（`omittedModels`），`backup create` 也会列出来。你自己放进模型目录的
  文件（文件名或大小与下载清单对不上的）照常进包。
- 受管目录可以链接到别的盘（如 `<data_dir>/documents` 或 `documents/fushi_books` 是指向大容量盘的目录链接）：
  备份跟进去打包。断了的链接、绕回自己的链接、链到 `backups/`、`cache/`、`logs/`、`tmp/`、`pre-restore/` 本身的链接、
  以及不归 Fushi 管的链接不跟，列在 `skippedLinks`、日志与 `backup create` 的输出里；`documents` 自己没跟进去时，
  这份备份按「不含 `documents/`」算。受管目录链到（或自己就是）一块盘的根时，盘根里操作系统的 `lost+found`、
  `.Trashes`、`.fseventsd`、`.Spotlight-V100`、`System Volume Information`、`$RECYCLE.BIN` 不进包，还原也不碰（受管目录更深处单独挂的盘，这几个名字读不了才跳过）。还原时，`skippedLinks` 里的位置现场还有东西就原样留着。
- 还原（先停服）：`fushi_server backup restore fushi.zip --yes`。当前数据目录的内容整体挪到
  `<data_dir>/pre-restore/<时间>/`、配置存成 `<配置>.pre-restore-<时间>`，都不删除（确认无误后自己删；更早的版本
  放在数据目录旁边的 `<data_dir>.pre-restore-<时间>/`，同样可以自己删）；包里配置的
  `data_dir` 换成本机这份。`--no-config` 只还原数据。比本版本新的数据库 schema 拒绝还原（先升级）。
  中途失败会把原数据挪回去；换到一半进程被杀 / 断电，下次启动（或再跑一次还原）先挪回去，在那之前别用旧版程序
  打开这个数据目录。`data_dir` 本身是挂载点也可以。动手之前先查两件事，不过就报错、什么都不改：
  - **空间**：整包按解开后的大小（外加 64 MiB 余量）先放进 `data_dir` 所在的卷，放不下就拒绝。查不到可用空间的
    平台照常还原，中途写满会退回原样。
  - **挂载点**：要挪开的受管目录（`documents/`、`support/` 或其中的目录）自己是单独挂上来的盘 / 容器卷时挪不动，报错
    里写明是哪个。包不含 `documents/` 时它不用挪，照常还原。
- 书放在另一块大盘上（`documents/` 是链接或挂载点）时怎么还原：
  - 包不含 `documents/`（自动 / 更新前备份默认如此）：直接还原，书留在大盘上不动。
  - 完整的包：停服，把配置里的 `data_dir` 改成大盘上的一个新目录（如 `/mnt/big/fushi`），再跑
    `backup restore … --yes`，全部内容解到那里，以后就用这个 `data_dir`；原来的数据目录和书都不动，确认无误后自己删。
  - 完整的包、`data_dir` 所在的盘也放得下：是链接就直接还原；是挂载点就先卸载（容器里去掉那条挂载）再还原。
    书会落在 `data_dir` 里，停服后把目录挪到大盘、再链接或挂载回去。
- 还原之后：原来是目录链接的受管目录还原后是数据目录里的真实目录，链接指向的东西一样不动，输出里会写明；要继续放在大容量盘，
  停服后把目录挪过去再重新链接。本机现有的下载模型留着用，本机也没有的列在输出里，重新 `models pull` 即可。不在包里的几样留在现场：`<data>/backups/` 留在原处，还原之后所有备份照样都在；
  已配对设备复制来的备份（`interconnect/sync-data/fushi-data/__backups__/`）随新数据留在原位置
  （`support/` 或 `sync-data/` 是链接时拷一份过来，原件留在链接那头，输出里写明在哪，确认无误后自己删）；包不含
  `documents/`（自动 / 更新前备份默认如此）时，现有的 `documents/`（书 / 封面 / 有声书 / 下载）原地不动、
  不挪进 pre-restore 目录。

**自动备份**（默认开）：`serve` 在跑时按 `backup:` 段的计划（默认每天 04:00，服务端本地时间）在
`<data>/backups/` 写 `fushi_server-auto-<时间>.zip`（设置 + 数据，默认不带 `documents/`）。停机错过了时刻，
下次启动约 30 秒后补跑；与上次成功那份相比库文件与数据目录清单都没变（大小 + 修改时间）就跳过；复习库正在
换代迁移时跳过、15 分钟后再查。保留与 app 的定时还原点相同：48 小时内全留，之后 7 天每天、4 周每周、3 个月
每月各留一份，超过 `max_total_gb` 从最旧的删起，最新一份始终留。**手动备份（`fushi_server-backup-*`）与
更新前备份从不被它删除。** 状态（上次成功 / 失败 / 跳过原因 / 在跑）在 `<data>/backups/auto_backup_status.json`，
WebUI「备份」页、`ctl backup schedule`、`fushi_server backup status` 都能看。写到一半进程被杀，下次启动记成
「中断」、删掉半截文件，这一时段不再重跑。同一时刻只跑一份备份（手动 / 自动 / 更新前共用）。

**写之前查空间**：每份备份（手动 / 自动 / 更新前 / 离线 `backup create`）动笔之前先估这次要写多少（要进包的文件
按不压缩算、库的临时快照另算在 `tmp/` 那个卷上，外加 64 MiB 余量），比 `backups/` 所在卷的可用空间（按卷合计）大就不开始：
自动备份记失败 `not_enough_space`（状态 / 日志 / WebUI 都能看），WebUI「立即备份」「立即跑」与 admin API 回 **507**，
更新前备份跳过、更新照样进行，离线 `backup create` 报错退出。估算本身失败（数据目录里有读不了的子目录）回 500 +
`preflight_failed`。查不到可用空间时照常写。环境变量 `FUSHI_SERVER_FREE_BYTES_OVERRIDE=<字节数>` **只给测试 / 手工验证用**：
把所有卷的可用空间报成这个数（启动打警告、每次备份的日志里写明），别在正式部署里设。

**远程更新前备份**：互联远程更新把新版换进安装目录之前，先写一份 `fushi_server-pre_update-<时间>.zip`
（设置 + 数据，不带 `documents/`，留最新 3 份）。写失败只记进状态与日志，更新照样进行。新版首次启动会把数据库
迁移到新 schema；想回到旧版：停服 → 用**现在这版**程序
`fushi_server backup restore <data>/backups/fushi_server-pre_update-<时间>.zip --yes`（还原完先别启动；新版能读
旧版的包，还原时 `backups/`、设备备份、`documents/` 都留在原处）→ 把 `<data>/pre-restore/` 挪出数据目录（旧版程序
不认得它，会把它打进自己的备份）→ 装回旧版发布包 → 启动。还原到**原来那个 `data_dir`** 时包里的数据库原样放回、
不升级，旧版打得开；还原到别的 `data_dir` 要改写库里的路径，数据库随之升到现在这版，旧版打不开。顺序别反过来：
第 4B 期之前的旧程序还原时会把 `backups/` 与 `documents/` 一起挪进 `<data_dir>.pre-restore-<时间>/`。
（数据库另有更新前还原点 `support/restore_points/`，只含 `fushi.db`；整机回滚用这份 zip。）

### `ctl`：操作正在运行的 serve

上面的命令都是**离线**的（直接开数据目录）。`serve` 在跑时，用 `ctl` 经下面的 admin API
改它，不碰数据库；扫描进度、下载队列、订阅、模型下载这些运行时状态也只有 `ctl` 看得到。

```
fushi_server ctl status | logs | p2p
fushi_server ctl pairing [ls] | revoke <peerId> --yes | owner <peerId> on|off   已配对设备 / 标记「我的设备」
fushi_server ctl pairing link                                         出一次性配对链接（对端 `fushi_cli peer pair <链接> --yes`）
fushi_server ctl pairing extensions [ls] | add [名字] | revoke <id> --yes   浏览器扩展的 token（见「连接浏览器扩展」）；add 只把 token 显示这一次
fushi_server ctl lib [ls] | add <path> [--kind video|book|manga|audiobook] [--id x] | rm <id> [--purge --yes]
                  连本机时相对路径按当前目录补全；配 --url 时、以及 WebUI / admin API 里都要写服务端上的绝对路径
fushi_server ctl lib contents [ls] | contents rm book|video <id> --yes   服务端提供给配对设备的全部内容与来源；能删设备推送的，和已移除的库根留下的（库根里的原文件不删；同一本书若还在现有库根里，例如换了目录，下次扫描会重新入库，阅读进度从头开始）
fushi_server ctl scan [--prune|--no-prune]                             后台扫描，回包带 taskId
fushi_server ctl tasks [ls] | get <taskId>                            后台动作（扫描 / 补刮 / AI 识别 / 拉模型）的状态与终态；只在进程内，重启后清空
  终态口径（四个动作同一张表，按结果对象判、不只看有没有抛）：被取消 → failed `cancelled`；有出错 / 被跳过没真正跑、
  且一项都没成 → failed，summary 带错误摘要（资料源 5xx / 写库出错 / AniDB 封禁期间跳过、AI 请求失败或本机没配 AI、
  扫描一个条目都没处理成、拉完模型仍未就绪）；干净跑完只是没有收获 → succeeded（AI 没认出来 = `not identified`）；
  有成功也有出错 → succeeded，summary 带出错数（扫描是 `errors N`），明细在 result。补刮总闸 `scan_scrape` 关着 = failed。
  补刮撞上在跑的刮削批次时任务保持 running，等门空了、它自己的那一轮跑完才进终态；补刮 result.pending 是这一批跑完之后的数。
fushi_server ctl dl [ls] | cancel|retry <id> | rm <id> --yes | subtitles <id>（该任务的字幕行：来源 / 语言 / 原文件名 / 落盘路径 / 错误）
fushi_server ctl dl add --title t (<magnet> | --magnet m | --torrent <路径|URL>)
                  [--select <正则>]... [--index n]... [--year y]
                  [--provider anidb|mal|tmdb --external-id id] [--media-kind movie|tv]
                  [--subtitle-policy none|bestEffort|required]
fushi_server ctl dl add --torrent <路径|URL> --list-files  只列 .torrent 文件（下标 / 大小 / 路径），不投递
fushi_server ctl sub [ls] | add '<json>' | check [id] | enable|disable <id> | rm <id> --yes
fushi_server ctl models [ls] | pull <ja|…|ocr|ocr:key>
fushi_server ctl anki external on|off [--address url] [--with-key]   把卡发到你电脑上的 Anki
fushi_server ctl anki [status] | sync | login --user u（密码读 stdin / FUSHI_ANKI_PASSWORD）| …
fushi_server ctl srs [status] | profiles | add|remove|default <uid> | off | sync [<uid>]
fushi_server ctl srs ankiconnect on|off                  允许 Yomitan 等工具经 AnkiConnect 接口把卡加进这台服务端的 Fushi 复习（默认关；不往桌面 Anki 发卡，见下文「Fushi 复习」）
fushi_server ctl srs config '<json>'                     其余复习库配置，同 PUT /api/admin/srs，如 '{"ankiConnect":{"bind":"0.0.0.0","apiKey":"…"}}'
fushi_server ctl upload <文件…> --lib <id> [--path 目录]   分块断点续传（传完 scan）
fushi_server ctl logs -f                                 跟随日志
fushi_server ctl raw <METHOD> /api/admin/... ['<json>']   直调任意 admin 接口（DELETE 要加 --yes）

# 经互联接口（admin 以 host 身份代调 /api/admin/host/*，配对路由除外）
fushi_server ctl books|videos|audiobooks|dict|metadata [ls]   （books / videos ls 可加 --grep 子串）
fushi_server ctl books progress <key> [--set '<json>']   videos position|playback <id> …
fushi_server ctl videos rm <id> --yes
fushi_server ctl videos subtitle clear <id> [--which primary|secondary|all] [--all-sidecars]
fushi_server ctl videos subtitle backfill <id> [--lang ja]   立即补字幕（见下文「在线字幕来源」）
fushi_server ctl scrape pending | sweep | ai-identify <id> | search <bookUid> -q 词
                  | identify <bookUid> --provider anidb|mal|tmdb --external-id <id>
fushi_server ctl jobs submit asr <音频> -l ja -o out.srt [--force]   在运行中的服务上转录
fushi_server ctl assistant start --feature f | show <id> --wait | act <id> '<json>'
fushi_server ctl host <METHOD> <互联路径> ['<json>']       直调任意互联接口（DELETE 要加 --yes）
```

不能恢复的删除一律要 `--yes`，没给就按用法错误退出（64）、不发请求：删推送内容、备份、档案、词典、任务、下载、
订阅、单向进度，吊销设备（含离线的 `pair revoke <peerId>`、`sync forget <url>`），离线的 `leaderboard logout`、`dict rm`，`lib rm --purge`、`anki logout --discard-unsynced`、
`srs retained delete`，以及 `raw` / `host` 的 `DELETE`。只移除库根（不带 `--purge`）能原样加回来，不用加。
参数是空的（脚本里的变量没取到值）也按 64 拒绝。`ctl device-backups rm <设备键> <id>` 删一份，删整台设备的全部要写
`ctl device-backups rm <设备键> --all --yes`。

地址按配置的 `admin_bind` / `admin_port` / `tls` 推本机地址（通配 bind 换回环），token 读
`admin_token`；TLS 下按数据目录里服务端证书的指纹钉扎。远程用 `--url` / `--fingerprint` 指定，令牌放环境变量
`FUSHI_ADMIN_TOKEN`（只在给了 `--url` 时读；也可用 `--token`，但会留在进程列表与 shell 历史里）。`--json` 原样输出。退出码：0 成功、1 服务端拒绝、
12 会用到 AI、还没决定由谁做（见下一段）、
11 批量写操作只做成了一部分（离线的 `import` / `scan` 等同；`--json` 里
是 `partial: true` 而不是 `ok: false`；`ctl upload` 中途断线或鉴权失效仍退对应的原因码，已传完的
列在 `uploaded` 里；离线 `scan` 的补刮整个没做成也算一项失败）、64 用法错误、
69 连不上、75 冲突（409）、77 鉴权失败。完整动作表见 `fushi_server --help`。

命令中途遇到网络断开、超时、外部程序起不来退 69，文件读写失败退 1，只报一句原因，堆栈加 `--verbose` 看；程序自己的
错误不在此列，照旧带堆栈以 255 退出。

**外部 AI 操作时，用到 AI 的部分由谁做**：命令行和拿 `admin_token` 的调用都算外部 AI 发起。配了 `ai:` 段时，
会向提供商发请求的动作（`ctl` 的补字幕、带校对的字幕任务、助手会话、AI 代发，离线的 `subgen` 与
`ocr manga --ai-refine`）要先选定：`api` = 用配置的提供商，`agent` = 外部 AI 自己做、不发请求。没选定时什么都不执行，
退出码 12，`--json` 是 `{"ok":false,"code":"ai_route_required","details":{...}}`；admin 接口回 422，`reason` 与 `details` 同样。

```bash
fushi_server ctl ai route-set api        # serve 在跑：一次性选定，之后的脚本不再问
fushi_server ai route-set api            # serve 没在跑：写同一份决定
fushi_server subgen /media/show --ai-route api   # 只管这一次（--ai-route-scope feature|all 顺便记住）
fushi_server ctl ai                      # 看记住的决定；route-clear 忘掉
```

选 `agent` 时，补字幕、字幕校对和漫画识别照常出不经 AI 的结果，待判断的项放进 `aiPending`；助手会话与 AI 代发本身就是
AI，直接拒绝（退出码 1，`ai_route_agent`）。WebUI、已配对设备、定时任务和下载 / 刮削后的后续不受影响；没配 `ai:` 段也不会问。
`--ai-route-scope all` 这一次也管以前单独定过的功能，单独的决定本身不改。app 里长期记住 `api` 要在窗口里点一次确认，
服务端没有窗口，照命令给的记。
`ctl --interconnect` 直连时对端记不住选择，每次都要带 `--ai-route api`。

**`downloads add` 的 .torrent 与文件选择**：`--torrent` 是 http(s) 地址时 CLI 自己下载（走
`HTTPS_PROXY` / `HTTP_PROXY` / `NO_PROXY`），用引擎的同一个解析器读文件清单；`--select`（不区分大小写的
正则，匹配种子内路径，可重复）与 `--index`（可重复）取并集，只下选中的文件——下载后端（内置 libtorrent /
qBittorrent）里其余文件优先级设为「不下载」并回读核对。`--year` 与 `--provider` + `--external-id` 写进
任务行：入库后按这个身份直接刮削，不再按标题搜。正则写错 / 没匹配到 / 下标越界都是 64，不会退化成整颗下载。
选中的恰好是种子里的全部文件（单文件种子选 `0` 同理）时按整颗种子下载，不落「文件选择」。

**`POST /api/admin/downloads` 与互联 `POST /api/downloads` 的请求体**（同一个解析器
`HostDownloadAddRequest.fromJson`，非法一律 400 + 原因）：`magnet` 与 `torrent`（.torrent 字节的 base64）
恰好给一个；`title` 必填；`mediaKind` 只收 `movie` | `tv`（缺省 movie，其它值 400——WebUI / ctl /
app 客户端都只发这两个值，旧版 admin 把未知值静默当 movie，现在不再猜）；`discoveryKind` = 非视频域
（`novel` / `manga` / `audiobook` / `game`，host 不收的域 400）；`files`（旧字段名 `fileIndexes` 照认，
两个同给 400）= 只下这些种子文件下标，要求 `torrent`；`year`；`metadataProvider` + `externalId`
（`anidb` | `mal` | `tmdb` + 正整数，成对给，仅视频任务）；`subtitlePolicy` = `none` | `bestEffort` | `required`。

### 直连运行中的 Fushi app（`--interconnect`）

`ctl` 也能不经 fushi_server 的 admin 面，直接连一台**互联 host**——正在运行的 Fushi app（设置 → 互联 →
本机作为 host）或 fushi_server 的互联端口：

```
export FUSHI_HOST_URL=https://127.0.0.1:38765   # 或 --interconnect <url>
export FUSHI_HOST_PASSWORD=<host token>          # 互联设置里的密码；也可 --password <token>，但会留在进程列表与 shell 历史里

fushi_server ctl dl add --torrent https://example.com/download/1498115.torrent --list-files
fushi_server ctl dl add --torrent https://example.com/download/1498115.torrent \
    --select 'Doraemon Movie 10 \(1989\)' --title 'ドラえもん のび太の日本誕生' \
    --year 1989 --provider tmdb --external-id <TMDB 电影 id>
fushi_server ctl dl                      # 任务列表
fushi_server ctl dl subtitles <jobId>    # 该任务配上的字幕
fushi_server ctl videos ls --grep doraemon
fushi_server ctl videos subtitle clear <videoId> --which all --all-sidecars
fushi_server ctl videos subtitle backfill <videoId> --lang ja
```

鉴权是 Basic（密码 = host token）。路径映射：admin 代理路径 `/api/admin/host/<x>` 直接打 `/api/<x>`，
`/api/admin/downloads…` 打 `/api/downloads…`；只有 fushi_server 才有的 admin 动作（status / lib / models /
anki / upload…）在这个模式下本地报 64，不发请求。显式给 `--url` 时走 admin 模式，环境变量
`FUSHI_HOST_URL` 不生效。

**TLS**：app 的互联 host 开 TLS 时用的是自签证书。给了 `--fingerprint` 就按指纹钉扎（推荐，指纹在 host 的
互联设置 / 配对信息里）；没给时**只对命令行上点名的这一个 host:port** 放行证书校验失败——等价于互联
client 首次连接的 TOFU，其它主机名 / 端口的坏证书照样拒绝。不可信网络上请务必用 `--fingerprint`。

**字幕清理**：`videos subtitle clear` 清 DB 里的字幕源（`--which` 选主 / 副 / 全部，主字幕连同解析出的 cue），
文件侧只碰**这个视频自己的 sidecar**（同目录、`<视频文件名><字幕后缀>`），而且是改名成
`<原名>.fushi-bak`（已有备份时 `.2.fushi-bak`…）不是删除；别处的文件与视频本体永远不动。`--all-sidecars`
把视频旁全部 sidecar 字幕都挪走——自动补字幕把任何现存 sidecar 当「已有字幕」跳过，想重新补就得先清干净。
先挪文件、全部挪成才清 DB：某个 sidecar 改名失败（Windows 上被播放器 / 编辑器占用）时已挪的改回原名、DB
不动，接口回 **409** `{"error":"subtitle_sidecar_busy","path":…,"reason":…}`（ctl 退出码 75），关掉占用再试。
`videos subtitle backfill` 用的是 app 刮削后自动补字幕的同一个引擎服务，身份取已落库的刮削结论（没刮过回
`noIdentity`，先 `scrape identify`）；只补缺的——视频已有字幕源或目录里已有 sidecar 时回 `alreadyHasSubtitle`。
服务端一家字幕来源都没配时回 `unavailable`（见「在线字幕来源」）。

**数据目录互斥**：`serve` 与所有直接打开数据库的离线命令（`scan` / `status` / `import` /
`audiobook` / `dict` …）启动时都要拿 `<data_dir>/fushi_server.lock` 的排他 OS 文件锁（进程退出
自动释放，锁文件里记着持有者 pid 与 WebUI 地址）。serve 运行期间离线命令一律以 **75** 拒绝——
包括看似只读的 `status`：打开运行时就会跑 schema 迁移 / 补写偏好，和 serve 的写事务并发不安全；
运行中请用上面的 `ctl`。第二个 serve、或离线命令正在跑时启动 serve，同样 75。
锁不上但不是被占着（文件系统不支持文件锁的网络盘 / FUSE、数据目录或锁文件没有权限——例如用 sudo 跑过一次留下的）时以 **69** 拒绝并写明系统错误：没有锁就防不住
两个进程同开一份库，把 `data_dir` 放到支持锁的本地磁盘上。

**`--json` 的 stdout**：只有最终那一个 JSON 文档（Linux / macOS 在 fd 层把后台 isolate 与原生库的
打印整体改道 stderr），可直接 `| jq`；进度与诊断一律在 stderr。失败时那一份是 `{"ok": false, "exitCode": …, "error": …}`。
`ctl jobs submit` 给 `{"jobId": …}`，加 `-o` 时再带 `"file"`；`ctl jobs result` 的文本产物包成 `{"jobId", "result"}`。
唯一的例外是持续输出的 `ctl logs -f --json`：一行一个 `{"line": …}`，断开、或一开始就没连上时，最后一行是失败文档。

## admin API（WebUI 用的那套）

鉴权：`Authorization: Bearer <admin_token>`，或浏览器 `POST /login`（表单 `token=`）拿 cookie。全部 JSON，前缀 `/api/admin/`：

- cookie 里是随机会话值，不是 `admin_token`；30 天到期，重启不掉，登出立即作废，`admin reset-token` 之后全部作废。
  数据盘写满时照样能登录、登出：会话先只在内存里，每分钟重试写盘；还没写成就重启的话要重新登录，登出过的不会复活。
- 用 cookie 的请求只收 WebUI 自己页面发的：浏览器标明来自别的页面（同主机其他端口、同域其他子域也算）一律
  403 `cross_origin`。反向代理不需要额外配置；自己写的网页或脚本用 Bearer。

| 路由 | 说明 |
|---|---|
| `GET status` / `GET logs` | 运行状态、最近 500 行日志 |
| `GET pairing` / `DELETE pairing/peers/<id>` | 待输入 PIN + 已配对列表（每台带 `deviceKeyVerified` / `ownerDevice`，另有 `leaderboardLink` 开关状态）/ 吊销（同时清掉「我的设备」标记与设备钥匙指纹） |
| `PUT pairing/peers/<id>/owner {owner}` | 标记 / 取消「我的设备」；配对时没证明设备钥匙的 peer 回 409 `device_key_unverified`，不存在的 peer 404 |
| `GET pairing/extensions` / `POST pairing/extensions {name?}` / `DELETE pairing/extensions/<id>` | 浏览器扩展的 token（见「连接浏览器扩展」）：列表 `{tokens: [{id, name, createdAtMs}], connection: {running, tls, loopbackOnly, port, inContainer, publicUrls, ignoredUrls: [{url, reason}]}, mining: {destination, ready}}`，**不含 token**；`publicUrls` 是扩展可能用得上的公网地址，用不了的在 `ignoredUrls`（`path` 带路径 / `plain_http` 开着 TLS 却是 http / `ip_certificate` https + IP / `invalid`）；签发回 `{id, name, createdAtMs, token}`，token 只在这一次出现，没起名字（或名字里没有看得见的字符）时 `name` 为 null，名字超过 64 字或带控制字符回 400；吊销立即生效，没有这一枚 404。设备的 peerId 在这里删不掉，扩展的 id 在 `pairing/peers` 也删不掉 |
| `GET|POST libraries` / `DELETE libraries/<id>` / `POST scan` | 库根管理（写回 yaml）/ 触发扫描（单飞） |
| `GET library/contents` / `DELETE library/contents/books/<id>` / `DELETE library/contents/videos/<id>` | 库内容（WebUI「库 → 内容」）：服务端提供给配对设备的全部书 / 漫画 / PDF / 字幕书 / 视频，每条带 `source`（`root` 扫描根 + `libraryId` / `downloads` 代下载 / `removedRoot` 已移出配置的库根 / `device` 设备推送或 `import` 命令导入）、格式、进度、`deletable`。删除只收 `device` 与 `removedRoot` 来源（其余回 409 `not_device_content`：删了下次扫描会按源文件建回来；`removedRoot` 只删库里的条目，原文件不动；同一本书若还在现有库根里，例如换了目录，下次扫描会重新入库，阅读进度从头开始；视频按文件名认回观看进度），与 app 里「同时从 host 删除」同一份实现，写同步删除墓碑，其它已配对设备下次同步也会删除 |
| `GET jobs` / `DELETE jobs/<id>` | 互联任务（ASR 等） |
| `GET|POST downloads` / `POST downloads/<id>/cancel|retry` / `DELETE downloads/<id>` | 代下载 |
| `GET|POST subscriptions` / `POST subscriptions/check` / `POST subscriptions/<id>/enable|check` / `DELETE subscriptions/<id>` | 内容订阅（WebUI 只按搜索词建；客户端发现页建的带完整作品身份） |
| `GET\|PUT word-audio` | 单词发音来源：`{sources: [{id, kind: "local"\|"online", name, enabled, url?, usable}]}`，顺序即优先级；PUT 整表替换（`{kind: "online", name?, url, enabled?}` / `{kind: "local", id, enabled?}`；没列出来的本地音频库保持原样、排到最后）。在线地址必须含 `{term}` 或 `{reading}`、且不指向本机 / 局域网，任一条非法整个请求 400、不落半截。命令行：`fushi_server ctl word-audio [get]` / `set '<json>'` |
| `GET|PUT resource-indexers` | 资源索引器：GET 返回用户 BT 站列表（`btSites: [{id, name, host, displayName, domains, effectiveDomains, enabled, allowInsecureHttp, active}]`，只回显主机名，地址整串与站点接口格式不出境）+ Torznab indexer 清单；PUT 只改 Torznab（旧的 `builtin` 键已无内置源可开关，带了回 400）。Torznab indexer 清单（`torznab: [{id?, name, endpoint, apiKey?, clearApiKey?, enabled, priority, allowInsecureHttp, categories}]`，整表替换）；只改几条用 `torznabPatch: {<id>: {只给要改的字段} \| null = 删掉}` 与 `torznabAdd: [...]`，没点名的条目原样保留，`torznabPatch` 的 id 已不存在回 400；`torznabAdd` 的条目自带 `id` 时可安全重发，同 id 已在就整条覆盖（WebUI 用这两个）。API key 不回显（只报 `apiKeySet`），留空沿用同 id 旧值，但 endpoint 换了主机 / 端口 / 协议就清掉旧 key；endpoint 带 `?apikey=` 自动拆出。任一条非法整个请求 400、不落半截。保存后下载管线与订阅服务按新 registry 立即重启（torrent 后端不动），响应的 `providers` 即新的订阅能力位 |
| `POST resource-indexers/bt-sites` | 添加 BT 站：`{url, name?, domains?, enabled?, allowInsecureHttp?}`（`domains` 取 `anime` / `movie` / `tv` / `novel` / `audiobook` / `manga` / `game`，省略 = 全部）。服务端先自动检测站点，认得出才保存；认不出回 422 `{error, reason: unrecognized}`，超时 `timedOut`，地址非法 `invalidUrl`，明文 HTTP 未放行 `insecureHttp`。响应 = GET 的整份结果 + `site`（刚加的那条） |
| `PUT resource-indexers/bt-sites/<id>` | 改 BT 站：`{name?, domains?, enabled?, allowInsecureHttp?, url?}`，只改带了的字段；带非空 `url` 即换地址、重新检测（认不出 422、不改；换了主机 / 端口 / 协议又没给新 `cookie` 时，旧 Cookie 不随检测发出，保存后清掉；检测期间另一次保存换了地址 / 规则 / Cookie 回 409、不改） |
| `POST resource-indexers/bt-sites/<id>/reprobe` | 按已存地址重新检测（站点改版后用）；只更新检测得到的字段，检测期间的其他修改保留 |
| `DELETE resource-indexers/bt-sites/<id>` | 删除 BT 站；订阅改由同类其它站点接手，没有可用站点时暂停，加了站点后自动唤醒 |
| `GET models` / `POST models/pull {model}` | ASR 各语言 + OCR 模型状态 / 后台拉取 |
| `GET|PUT settings` | 配置读写（下节「远程访问三项」）。GET 另带 WebUI 下拉用的只读选项：`aiPresetOptions [{id, name, model}]`、`subtitleLanguageOptions` / `metadataLocaleOptions [{code, name}]`。PUT 缺键或 `null` = 不改；`ffmpeg` / `ffprobe` / `onnxruntimeLibrary` / `torrent.library` / `qbittorrent.url` / `qbittorrent.username` 传空串 = 清掉；`port` 须在 1-65535、`adminPort` 须在 0-65535（0 = 关闭 WebUI），越界或把两个端口改成同一个回 400、什么都不写 |
| `GET profiles` / `POST profiles/<id>/share` / `DELETE profiles/<id>` | 寄存的配置文件 + 开关状态 / 指定对端拉取时交出哪一份 / 删除（下节） |
| `GET p2p` | P2P 隧道状态（同 `settings.p2pStatus`，WebUI 轮询用） |
| `GET anki` / `POST anki/login|logout|sync|refresh|landing|run|retry` / `PUT anki/settings` | Anki 落地（下节）。`PUT anki/external {enabled?, url?, apiKey?}` 接用户电脑上的 Anki（连不上照样保存，回 `connected: false` 与原因）；`PUT anki/settings {deck?, noteType?, tags?, fieldMappings?, fieldMappingsPatch?}` 只改带了的键；`fieldMappings` 整份替换，`fieldMappingsPatch` 只改给了的字段（当前笔记类型没有的字段回 400） |
| `GET|PUT srs` / `GET srs/profiles` / `GET srs/decks?profile=<uid>` / `POST srs/sync {profile?}` | Fushi 复习：状态与配置 / 同步目录里能选的配置文件 / 那份已提供配置文件的牌组全名（`{decks}`，没提供 404 `profile_not_served`）/ 立即同步。PUT 只改带了的字段：`profiles`（整份）或 `addProfiles` / `removeProfiles`、`defaultProfile`、`rolloverHour`、`miningTarget`、`miningDecks`（整份替换）或 `miningDecksPatch`（只改给了的那几份，`""` 删掉那一项）、`profileNames`（整份替换，`""` = 不起名；最长 100 字符、不收控制字符）或 `profileNamesPatch`（只改给了的那几份，`""` 删掉那一项）、`ankiConnect {enabled, bind, port, apiKey, profileKeys, corsOrigins}`。key 不回显（只报 `apiKeySet` / `profileKeysSet`），`apiKey: ""` 清掉；AnkiConnect 配置起不来（非本机地址没 key、key 重复）回 409 `ankiconnect_invalid`，不落地 |
| `GET srs/retained` / `POST srs/retained/delete {confirm: true}` | 旧版本保留副本（换代迁移时原位封存的协议 3 `srs.db`）：`{copy: sealed|tombstone|absent|other, bytes, dueAtMs, due, error}` / 立即删除（不可撤销；先核对新代库，核对不过 409 `retained_copy_kept`、什么都不动；不带 `confirm: true` 400）。WebUI 复习页「删除保留副本」与 `ctl srs retained [status] | delete --yes` 走的就是它 |
| `GET|PUT upload?library=<id>&path=<相对路径>` / `GET upload/folders?library=<id>` | 分块上传 / 库根下已有子目录（下节） |
| `GET|PUT dictionaries` / `PUT dictionaries/order {names}` / `PATCH dictionaries/<名> {hidden}` / `DELETE dictionaries/<名>` / `GET dictionaries/lookup?q=` | 词典（WebUI「词典」页）：引擎状态（`engine.loadedCount` / `transformsLoaded` / `libraryPath`）+ 清单 / 正文为 Yomitan zip 的导入（同名视为更新；互联主机没在运行回 409，导入失败 422）/ 整份新顺序（必须恰好列全）/ 日语隐藏标记 / 删除 / 试查。改动与互联推送共用库锁，即时进引擎 |

### 连接浏览器扩展

浏览器里的 Fushi 扩展可以直接连服务端查词、制卡，不需要电脑上开着 Fushi app。WebUI →「配对」→「连接浏览器扩展」给出地址和 token：

1. 装扩展：电脑上有 Fushi 就在它的「浏览器扩展」页按引导安装；没有的话，在 Chrome / Edge 的扩展管理页
   （`chrome://extensions`）打开「开发者模式」，点「加载已解压的扩展程序」，选 Fushi 源码里的 `tools/browser-extension`
   文件夹。这样装的扩展不会自动更新：更新源码后要在扩展管理页点一次重新加载。
2. 给这个浏览器起个名字，点「签发 token」。token **只显示这一次**，丢了就吊销它再签一枚；每个浏览器签一枚，互不影响。
3. 在扩展的设置页打开「高级 › 连接与诊断 › 高级连接设置」：地址整条填进「主机或地址」，token 填进「Token（API 密钥）」，
   端口留空，点「保存并检测」。

不开 WebUI 时用 `fushi_server ctl pairing extensions add [名字]` 签发，`fushi_server ctl pairing extensions` 看该填的地址与连不上的原因。

**证书**：服务端默认用自签证书提供 HTTPS，而浏览器扩展只接受浏览器信任的证书——**在标签页里点过证书警告也没用**，扩展照样连不上。两种办法：

- 前面挂反向代理（Caddy、nginx……）或 Tailscale Serve，用浏览器信任的证书，再把那个 https 地址填进「设置 › 远程访问」的公网地址
  （`public_urls`），扩展就用它。代理的后端若是 HTTPS 自签证书，要让代理跳过校验。扩展只收根地址，不支持挂在子路径下。
  检查证书受不受信任：用无痕窗口打开那个地址，不能有证书警告，地址栏也不能显示「不安全」（以前点过「继续前往」的
  警告在普通窗口里不会再出现）。
- 只在可信的家庭网络里用：设 `tls: false` 并重启，扩展用 `http://<服务端 IP>:38765`。这时所有设备的流量都不加密，
  「仅 TLS 下可用」的功能（配置文件寄存、远程更新等）一并停用，已配对设备可能要重新填地址。WebUI 也从 https 变成
  http：重启后要打开 `http://<服务端 IP>:38780/` 重新登录。

**token 能做什么**：只到扩展自己用的那些接口（查词、制卡、词典媒体、扩展设置……）。库、同步数据、WebDAV 文件树、配对与设置一律 403
`credential_scope`；它也不算「已配对设备」。吊销后立即 401，由它派生的词典图片与音频链接一起失效。数据库里存的不是 token
本身，而是派生它的行密钥：拿 token 反推不出来，装回不认识扩展 token 的旧版时扩展一律 401（不会变成全权限口令），升回来照旧能用。

**卡片落到哪**：同「制卡到已配对设备」的默认落点——登录了「Anki 落地」的同步账号、或接了你电脑上的 Anki 就进 Anki，否则进 Fushi 复习；两边都没配好时只能查词。
带截图、动图或句子音频的卡服务端还做不了，回 `errorKind: permanent`、`errorCode: immersion_unsupported`；这类卡请连接电脑上的 Fushi。

### 远程访问三项

`PUT settings` 的 body 里可带（缺省 = 不改；与其它设置项可同一个请求）：

```json
{"publicUrls": ["https://nas.example.com:38765"], "p2p": true, "p2pRelays": ["https://relay.example.com"]}
```

- `publicUrls` / `p2pRelays` 必须是字符串数组；每条去首尾空白，空行与重复项丢弃；必须 `http://` 或 `https://` 且带主机名，任一条不合法整个请求 400、什么都不写。空数组 = 清空。
- `p2p` 必须是布尔。libfushi_p2p 是硬依赖（随包）：加载不了不是一种「不可用」状态，开启后端点启动失败，`p2pStatus.reason` 为 `start_failed`，`lastError` 带库名与试过的路径。
- 返回同 `GET settings`，其中 `p2pStatus`（也是 `GET p2p` 的返回）：

```json
{"enabled": true, "active": true, "nodeId": "…", "address": "p2p://…?tls=1&addr=…",
 "relayUrl": null, "directAddrs": ["192.168.1.30:50506"], "reason": null, "lastError": null}
```

`reason` 在未生效时说明原因：`disabled` / `host_stopped` / `loopback_bind`（`bind` 只监听本机）/ `start_failed`（看 `lastError` 与日志）。

### AI 下视频（`/api/assistant`）

手机「设置 → 下载 → 下载执行设备」选了这台服务端后，首页「AI 下视频」的整场对话都在服务端跑：
一句话交给**服务端自己配的** AI（`ai:` 段）解析，搜作品走服务端的资料源（同刮削：TMDB 需要 `tmdb_api_key`），
搜资源走服务端的索引器（内置 + Torznab），选定后直接进服务端下载管线（`<data>/documents/anime_downloads/content`）或建订阅。
手机只收与语言无关的快照、按自己的语言渲染，并按手机的界面语言写 AI 提示词。

- 没有 `ai:` 段或没配全（缺 key / 模型）时，能力位报 `no_provider`，手机据此提示去服务端配置；**不发任何 AI 请求**。
- 下载后端没起来（没内置引擎也没 qBittorrent）时报 `not_ready`。
- WebUI「设置」页的 AI 几项改完**保存即生效**，不用重启；API key 与 qBittorrent 密码同口径：不回显，留空不改；但请求要发去的地址换了主机 / 端口 / 协议又没给新的，旧的会清掉（不把凭据发给新地址）。
  admin API：`GET/PUT settings` 的 `ai` 对象（`preset` 置空即关；`apiKey` 只回 `apiKeySet`，留空的规则同上，换提供商也算换地址）。
- 服务端那一家 AI 指派给「AI 下载」「视频字幕 AI 校对」「AI 助手」和补字幕前的候选重排（app 的「视频搜索辅助」），
  打开 `library_organize` 时还有「AI 整理库」；刮削的 AI 身份识别等其它 AI 功能在服务端不装配。
- 选了「配字幕」时由服务端下载管线按「在线字幕来源」装字幕；每系列字幕语言选择记进偏好表，字幕阶段按它排首选。

### 在线字幕来源

代下载的字幕阶段（`subtitlePolicy` = `bestEffort` / `required`）与 `videos subtitle backfill` 用同一份来源装配
（`lib/src/server_subtitle_providers.dart`，`subs` 命令也用它）：OpenSubtitles / SubDL / Jimaku。

- 凭据：环境变量 `FUSHI_OPENSUBTITLES_API_KEY`（+ `_USERNAME` / `_PASSWORD`）、`FUSHI_SUBDL_API_KEY`、
  `FUSHI_JIMAKU_API_KEY`，其次是与 app 同名的偏好键。**环境变量给了 key 就压过偏好里存的 key**（偏好里的开关仍作数）。
- 偏好键在这几处存（同一个接口 `PUT /api/admin/settings` 的 `subtitleProviders`，保存即生效）：
  - WebUI「设置 → 在线字幕来源」：每家一个开关 + key（OpenSubtitles 另有用户名 / 密码）；
  - `fushi_server ctl settings subtitle-key opensubtitles|subdl|jimaku`：key 从 stdin 或同名 `FUSHI_*_API_KEY`
    环境变量读，不进 argv；末尾加 `clear` 清掉；`ctl settings subtitle-source <来源> on|off` 开关；
  - `ctl settings set '{"subtitleProviders":{"jimaku":{"apiKey":"…"}}}'`（会进 shell 历史，能用上面那条就别用这条）。

  规则与 TMDB key 同：key / 密码永不回显，`GET /api/admin/settings` 只报 `apiKeySet` / `passwordSet`，
  外加 `active`（下一轮字幕阶段会不会用这一家）与 `apiKeyFromEnv`（存的 key 此刻被环境变量盖住）；
  提交时留空 = 不改，`clearApiKey: true` / `clearPassword: true` 才清空；整批先校验，有一项不对就 400、什么都不写。
  AI 助手的设置操作（`server.settings.set`）只能改字幕语言等几项白名单，碰不到任何凭据。
- 无人值守路径只用**偏好开关开着且有 key** 的来源：偏好里关掉的来源，设了环境变量也不自动用
  （环境变量只在 `subs` 命令里临时启用）。一家都没有时下载的字幕阶段跳过（`required` 的任务报 needsAttention），
  补字幕回 `unavailable`。
- 来源按当前偏好每次现读：下载管线每个任务进字幕阶段时读一次（运行中改了 key / 开关，下一个任务就用新的，
  不用重启；正在跑的那一轮用到结束），补字幕每次请求读一次。
- 语言：`subtitle_language` 是显式字幕语言（硬过滤）；每系列记忆（`jimaku_pref_langs`）与默认内容语言
  （`default_content_language`）按 app 同一判据参与（这两项与来源一样每轮字幕阶段现读，WebUI 改完下一个任务生效）；写盘前按内嵌字幕轨对时间轴（`subtitle_reference_sync_enabled`，默认开）。
- Jimaku 与 app 用同一个 provider：按刮削身份里的 AniList id（真人剧按 TMDB id）直查条目，标题只是回退词，
  整季压缩包按集号解包。AJATT 只在 app 里有。
- 自动获取字幕（偏好 `video_subtitle_backfill_after_scrape`，与 app 同名，默认开；关了下面两条都不跑，
  一家来源都没配时同样不跑）：
  - 刮削后补字幕：下载导入的作品刮完后，给仍缺字幕的分集各补一条（与 app 一样只管下载来的文件；
    库根扫描刮出来的作品不自动补，免得第一次扫大库就逐集打一遍字幕站，要补用 `videos subtitle backfill`）。
  - 下载后缺字幕的定期重试：下载管线起着时，启动先看一轮、之后每 30 分钟看一眼；下载完成 14 天内、
    字幕行还是 `unavailable` 的分集每 6 小时重找一次（连载番字幕常晚一两天上传），装上了任务字幕行标 `placed`。
    停机会中断在途的那一次搜索 / 下载，被打断的分集不算试过。
- 补字幕前的 AI 候选重排：配了 `ai:` 段时，下载候选之前交那一家排「先试哪几条」（每次补字幕最多一次请求，
  失败按原序）；没有 `ai:` 段不发任何 AI 请求。

### 视频刮削

`video` 库根与 app 的本地视频来源同构：每个根登记一行来源，扫描时分集按作品归成合集、吃进
NFO sidecar，随后自动补刮一轮（`scan_scrape`，默认开）。补刮与 app「视频 → 媒体库 → 自动补刮」
是同一个组件：只刮**从未认领过规范身份**的作品，按作品落盘记账（`<data>/support/video_scrape_sweep_ledger.json`），
查无 / 歧义的作品 7 天内不再自动重试，所以重复扫描不会把整库重刮一遍。

- 资料源与 app 相同（默认主源 AniDB，TMDB 补充 / 兜底）。**TMDB 需要自己配 `tmdb_api_key`**
  （服务端没有 app 的内置 key）；AniDB 读偏好表里的账号 / 客户端，缺了就判不可用，不冒用别人的客户端标识。
- 没配置的资料源不算出错：配好的源都答「查无」、其余只是没配置 → 这部作品是查无（待确认清单里 `notFound`，
  补刮 / AI 识别任务照常 succeeded）。配好的源请求失败 / 被限流，或一家都没配，才是资料源不可用。
  之后配上 `tmdb_api_key` 重启，刮削配置变了，之前记成查无的作品不等 7 天、下一轮补刮就重试。
- 查无 / 歧义的作品留在待确认队列：在客户端经互联「手动指定身份 / 重新刮削」（以前服务端没接这条，恒返回空）。
- 下载管线导入后的刮削、客户端远程重刮与扫描补刮共用同一个协调器与同一把互斥门。
- WebUI 状态页「刮削」一行显示进度与上次结果；`GET status` 的 `scrape` 字段同源。

### 扫描对账（`scan_prune`）

文件被删掉的视频条目会在扫描后回收（行 + 刮削资料 + 封面；不删任何用户文件、不写跨设备删除墓碑）。
「哪个文件属于哪个条目」记在来源成员表 `source_entries`（每个成员文件一行，多集合集的各集共享同一条目），
扫描收尾整份对齐并标出缺失。判失效按库行：一行的**全部**成员（主文件加合集里每一集）都在本库根下且磁盘上
都不存在才回收——合集少了几集不动整行，全部集都没了才连行回收（以前的版本永不回收合集行）；有一集在库根外
（m3u 引用的外部路径、网络地址）就整行保留。护栏：库根不存在、库根下一个视频都没有（空挂载点）、失效占比超过一半且多于 10 条时拒绝；失效文件所在
目录只剩空壳或读不出来（子挂载点掉线）时这些行保留。拦下的原因在状态页可见。库根列表的「移除并清理」
是显式操作，越过这些推测性护栏；清理没做成（刮削资料清理在跑等）时返回 409、库根保留。

书 / 漫画根同样对账（同一套护栏，`library_prune_guard.dart`）：源 EPUB / `.mokuro` 卷 / 页图卷目录
被删掉后回收那本书（行 + 导入时拷进 `fushi_books/` 的正文副本；不删源文件、不写备份 / 跨设备墓碑，源文件
放回来下次扫描照常再导入）。因为这类导入把正文拷进数据目录、行里记不住源文件，服务端扫描时在来源成员表
`source_entries` 里记「源相对路径 → 书 uid」（每个书 / 漫画根登记一行 `media_sources`，与 app 来源库
同构；来源删除时成员行随外键级联清掉），并给书行写上 `sourceId`；已认领的源重扫时不再重复解压导入。
每轮扫描收尾把这轮没见到的成员标成缺失，对账只回收标了缺失的那些。判据只认**本服务端扫描认领过**的书：

- 旧版服务端扫描进来的存量书（没记来源）在下次扫描撞上同名时回填：EPUB 要求标题身份相同且行里记的
  源文件名一致，漫画卷按标题 + 格式认；属于别的库根的书绝不抢。
- 认领不上的（同名书是客户端上传 / 手动导入的，或存量书的源文件在升级前就已删掉）不进索引，永远不会被
  对账删掉——宁可留着，也不按猜测删用户的进度。
- 用户在客户端删掉的书，源文件还在时下次扫描照常重新导入（与以前一样）。
### 配置文件寄存（`profile_transfer`）

互联「配置文件」端点 `/api/interconnect/profile` 与 app 当 host 时同一条（TLS + 已配对 token +
host 开关三道门；开关关着回 403，能力位 `liveLibrary.profileTransfer` 仍报 true 好让客户端分清
「关着」与「不支持」）。服务端的语义是**寄存中转**，不是配置的消费者：

- `PUT`：对端推来的配置方案按 app 同一份解析 / 校验 / 准入判据（引擎 `profile/profile_document.dart`）
  校验后寄存为 `<data>/support/interconnect_profiles/<id>.fushiprofile.json`（可直接在 app「配置管理」
  导入）；重名加 ` (2)` 后缀；坏载荷 400、零落盘。
- `GET`：交出 WebUI 指定「分发中」的那一份，没指定就是最近收到的；一份都没有回 409。
- **不进 `profiles` 表、不应用到服务端**：服务端没有阅读器 / 制卡 / 快捷键可用这些设置；而且
  `profiles` 表非空会让统计分区键从 0 漂到寄存的 Profile、影响互联统计。
- 不从服务端自己的偏好生成配置，所以这条通道带不出服务端任何凭据；寄存物的凭据已由发送端剔除。
- 默认关：没开关的入站写就是隐形写入通道（与 app「允许已配对设备读写本机配置」同一默认）。
  WebUI「配对」页的「配置文件寄存」卡片可一键开关、指定分发、删除。

### 远程更新（`remote_update`）

已配对的手机 / 桌面可以在「互联」里看到服务端版本并让它自己更新，端点与 app 当 host 时同一条
（`/api/host/update`：只认已配对设备的专属 token、一次性 nonce、开关默认关；不按来源网络区分——
局域网、组网、公网、P2P 隧道进来的已配对设备权限相同）。同一时刻只跑一轮更新，重复触发回 `busy`。

- **只对发布包可用**：包根目录的 `release.json`（`release-server.yml` 打包时写入版本、发布序号、
  通道）是版本身份；本机 `dart run` / 自己 `dart build cli` 出的 bundle 没有它，端点回
  `platform_unsupported`。有发布包的平台：Linux x64、Windows x64。
- **更新源**：独立发布仓 `hajisensai/fushi-server` 的 Releases，新旧只比发布序号。beta 包跟最近的
  release（beta 与正式版都收），正式版只跟 Latest。
- **安装**：本平台包下载到安装目录里的 `.fushi_update/`，核对 GitHub 给资产算的 SHA-256（没有
  校验值或对不上一律不装），系统 `tar` 解包（Windows 用自带的 `System32\tar.exe`），然后逐个文件
  换进安装目录：旧文件先改名为 `*.fushi-old`（Windows 允许给运行中的 exe / DLL 改名，不允许
  覆盖），新文件再改名到位；中途失败整体还原。动文件前先写换包日志 `.fushi_update_journal.json`，
换完才删：换到一半进程被杀 / 断电，下次启动（拿到数据目录锁之后、**打开数据库之前**）按日志逆序
还原；若正在跑的已是没换完的新版可执行文件，还原后不开库、直接以退出码 10 退出，让服务管理器拉起
旧版（先开库的话新版会把库迁到旧版打不开的 schema）。下载正文 60 秒没有新数据即判失败、清掉暂存，可以
再触发。只动包里有的文件，安装目录里的配置与 `data/` 不碰；旧版有、新版包里没有的文件留在原处。
- **只进不退**：新版第一次启动可能把数据库迁到新 schema，之后再手动换回旧版二进制会被拒绝开库
  （`FushiDatabaseDowngradeException`）。要回退请连 `data/` 一起用更新前的备份。
- **重启**：换完进程以**退出码 10**（专用，不是冲突的 75）退出，由 systemd（`Restart=on-failure`）/ NSSM / WinSW
  （`<onfailure action="restart"/>`，见上文「Windows 服务」）拉起新版；
  新版启动时删掉 `*.fushi-old` 与暂存目录。手动在终端里跑的 `serve` 需要自己再起一次。
- 服务端进程要对安装目录有写权限（systemd 例子里 `User=fushi` 就要拥有 `/opt/fushi_server`）。
- **容器里不可用**：镜像设 `FUSHI_CONTAINER=1`，端点一律回 `platform_unsupported`（`remote_update: true`
  也一样）。程序文件属于镜像层，就地换包会在下次重建容器时丢掉；更新靠拉新镜像（见「Docker」）。

### 跟随已配对设备登录（`leaderboard_link`）

互联端点 `/api/interconnect/leaderboard-link` 与 app 当 host 时同一条（引擎
`sync/interconnect_leaderboard_link.dart`）：手机等新设备本机没有 Fushi 账户时，自己生成设备钥匙，
只把公钥 + 持有证明交给服务端；服务端用**自己的**设备钥匙签名调排行榜服务 `POST /v1/me/devices`，
把这把公钥挂到同一账户，再把账户公开资料与服务地址回给对端。私钥、恢复码从不经互联传输。

- 账户 = DB 当前激活 Profile 的本机排行榜账户（`leaderboard login / register / import` 建的那个，
  `<data>/support/leaderboard/profile_<id>.json`）；每次请求现读，没有账户回 409 `no_account`。
- 门：必须 TLS（明文下能力位 `leaderboardDeviceLinkV1` 不报、端点 403 `https_required`）；只认已配对
  设备的 per-peer 令牌（共享 token 403）；总闸 `leaderboard_link` 关着 403 `disabled`；对端没被标为
  「我的设备」403 `not_owner_device`。
- **与 app 的区别：配对从不授予「我的设备」。** app 在配对审批弹窗里有「允许 · 这是我的设备」，
  服务端没有审批按钮（PIN 只证明对方拿到了 PIN，借用服务端的朋友也拿得到），所以配对一律只落
  「仅互联」，由管理员之后在 WebUI「配对 → 已配对设备」或 `ctl pairing owner <peerId> on` 手动标
  ——与 app 在已配对设备列表里手动标记同一条路。代绑出去的钥匙在账户里是满权限，只标自己的设备。
- 只有配对时证明过设备钥匙的设备能标（升级前配对的 / 旧版客户端要升级后重新配对）；重新配对会清掉
  旧标记，吊销同时清掉标记与指纹。标记与指纹落 `preferences` 表（`interconnect_owner_device_peers` /
  `interconnect_peer_device_keys`），与 app 同键同形、同一份实现。
- 「我的设备」还可以再单独授权**远程永久删除笔记**（默认不行）：停掉 `serve` 后在这台机器上跑
  `pair allow-note-purge <peerId>`（收回用 `pair deny-note-purge <peerId>`，`pair ls` 看得到谁有）。它只在本机命令行
  给，WebUI 与 `ctl` 没有；要 TLS；取消标记、吊销或重新配对都会收回。落 `preferences` 表的
  `interconnect_srs_purge_peers`，与 app 同键。
- 总闸默认开（与 app「允许已配对设备自动登录我的账户」同一默认）：真正的门是逐台的手动标记，
  不标任何设备时这条端点对谁都是 403。

### 上传协议

`PUT /api/admin/upload?library=<id>&path=Season1/ep01.mkv`，body 是一段字节，头
`Content-Range: bytes <start>-<end>/<total>`。服务端追加到 `<目标>.part`，`start` 必须等于
已收字节数（否则 409），收齐 `total` 就原子改名（直接覆盖同名旧文件），不等正文流结束。
`GET` 同 URL 返回 `{"received": n}` 供断点续传；还没落地时另带 `"partial": true`，`n` 比实际收到的少 1：补传这个字节就会落地，
所以收满却没改名的 `.part`（服务进程恰好在那一刻被杀）不会被当成已经传完。`.part` 已经不短于 `total` 时也可以从 0 重传。
同一个目标的几路上传排队写，后到的轮到时偏移对不上就 409：重新 `GET` 再接着传。一段的正文 60 秒没来任何字节回 408，
已收的部分保留。
路径不得逃出库根（400）；累计超 `upload_quota_bytes` 拒收（413）。传完记得扫描库。
`GET /api/admin/upload/folders?library=<id>` 返回库根下两层内已有的子目录 `{"folders": ["Show", "Show/Season1"]}`
（跳过隐藏目录、不跟符号链接），WebUI 子目录框用它做建议。

## Anki 落地

没装 Anki 的手机也能把卡送进 Anki：手机把 Fushi 的同步后端设为本服务端（互联），制卡时
Anki 不可达 / 开了「批量制卡」的卡进待发队列，同步时经互联写进本机
`<data>/support/sync-data/fushi-data/__pending_mines__/`。本服务端当「落地设备」：
收下这些卡，用 WebUI 里配的牌组 / 笔记类型 / 字段映射渲染，写进本地 Anki 牌组集合，
再同步到 **自建 Anki 同步服务器** 或 **AnkiWeb**；落完写回执，手机下次同步出队。

- 需要随包的 `bin/fushi-anki-sync`（链接 Anki 官方 rslib 26.09.3，AGPL-3.0-or-later，
  源码说明见旁边的 `fushi-anki-sync.SOURCE.txt`）。没带时 WebUI 的 Anki 页如实显示不可用。
- WebUI → Anki：登录同步服务器（密码只用来换取凭据，不保存；AnkiWeb 登录前有条款风险确认）
  → 选牌组 / 笔记类型、填字段映射 → 打开「接收其他设备的卡片」。
- 数据在 `<data>/support/anki_sync/`（本地牌组集合 + 未同步日志 + 账号凭据）与
  `<data>/support/pending_mine_queue/`。同步成功才出日志；服务器要求整库**上传**时 Fushi
  不做，停在「被拦」，等你在官方 Anki 里同步一次。
- 登录后每 10 分钟自动同步一次（另外开机时、落完卡后各一次），所以在桌面 Anki / AnkiDroid
  里加的卡，最迟 10 分钟后互联查词的查重就看得见；急的话 WebUI 或 `ctl anki sync` 手动同步。
  被同步服务器限流时自动同步推迟到冷却结束。
- 同一时刻只有一台设备负责落地（最后打开开关的那台）。关掉时立刻撤认领。
- 协议、渲染、同步与 app 共用 fushi_engine 里的同一份代码（`anki_sync/`），设计见
  `docs/specs/2026-09-28-anki-pending-mining-and-sync.md`。

### 直接发到你电脑上的 Anki

不想用同步账号，也可以让服务端直接把卡写进你电脑上正在运行的 Anki：

1. 那台电脑装 AnkiConnect 插件（代码 2055492159）。它默认只听本机，要在插件设置里把 `webBindAddress` 改成服务端连得到的地址
   （如 `0.0.0.0`），并设一个 `apiKey`；防火墙放行 8765 端口。
2. WebUI → Anki →「直接连你电脑上的 Anki」填地址与密钥、打开开关，或
   `ctl anki external on --address http://192.168.1.5:8765 [--with-key]`（密钥读 stdin / `FUSHI_ANKI_CONNECT_KEY`，不进命令行）。
3. 连上后在同一页选牌组 / 笔记类型 / 字段映射。

- 打开后落进 Anki 的卡全部去那台电脑：扩展制的卡、手机互联制的卡、经同步送来的待发卡；查重与「在 Anki 里打开」也问那边。
  关掉就回到同步账号那份，两边的牌组与字段设置各存各的。不需要 `fushi-anki-sync`。
- 电脑关着时：经同步送来的待发卡留着，下一轮（30 秒）再试；扩展与手机直接制的卡回 `errorKind: transient`，由它们那边再试。
- 服务端在外网（VPS）时不要把 AnkiConnect 开到公网，用 VPN，或从电脑开 SSH 反向隧道（`ssh -R 8765:127.0.0.1:8765 <服务器>`，
  地址填 `http://127.0.0.1:8765`）。媒体一律传字节，不要求两边共用磁盘。
- 密钥存在服务端数据库里、不回显；换到另一台电脑的地址时旧密钥会清掉。地址与密钥不给 AI 助手。

## Fushi 复习（SRS）

服务端可以当一台「复习设备」，替已配对设备保管 Fushi 复习的收藏，设计见
`docs/specs/2026-11-05-server-srs-design.md`：

- **选配置文件**：手机把复习数据经互联同步到服务端之后，WebUI →「复习」页列出同步目录里的配置文件，勾选要提供的
  （每门语言一份，可以多选），再选一份默认。不勾选 = 关闭，什么都不开。服务端不会自己挑。
- **同步**：服务端用与 app 同一套同步引擎，读写自己的互联同步目录：设备写入后几秒内合并，自己写入（远程复习、
  制卡、AnkiConnect）后发出，另有每 30 分钟一次兜底；完成后叫醒客户端。
- **远程复习**：手机「远程复习」直接用服务端的收藏，优先打开手机当前那份配置文件，服务端没有就让你选。
- **制卡到已配对设备**：`mining_target` 决定转发来的卡进 Anki 落地还是复习库；手机可在「保存到」里另选
  某份配置文件 / 牌组或 Anki 牌组（`POST /api/mine/targets` 列出可选项）。查重按卡要去的那份判。
  卡要去的那份还在打开时（刚启动、刚勾选）服务端先等它最多 20 秒，仍没好就回可重试的失败（`errorCode: srs_opening`），
  不会改落到别的配置文件或 Anki；AnkiConnect 这时回 503。已确定用不了的（加密 / 要升级 / 打开失败）才退回默认那份。
- **AnkiConnect 兼容接口**：默认关。打开后 Yomitan 等支持 AnkiConnect 的工具可以把卡加进**这台服务端的 Fushi 复习**。它不会把卡
  发到你电脑上的桌面 Anki：卡要进桌面 Anki，走「Anki 落地」（登录 AnkiWeb / 自建同步服务器，或直接连你电脑上的 Anki）。Fushi 浏览器扩展也不走这里，见「连接浏览器扩展」。
  只听本机时可以不设 key，监听局域网地址必须设 key。
  共用 key 和各份专用 key 只要设了一个，所有请求（含本机）都必须带上其中一个，漏填会报 key 错误，不会落到默认那份。
  停止提供某份配置文件后，它的专用 key 不再算数（重新提供时接着用）：监听局域网地址而没有别的 key 时监听会关掉。
  把同一个 key 设给另一份或设成共用 key 时，停止提供的那份留下的会被删掉，重新提供后要给它另设。
  WebUI →「复习」页可以逐个清除 key，包括已停止提供的那些。
  每份配置文件可以有自己的 key，带共用 key 的请求落到默认那份。没有界面类动作（`guiBrowse` 等回「不支持」）。
- **原生库**：复习库与 FSRS 调度都在随包的 `libfushi_fsrs` 里（正式发布包已带；按 `FUSHI_FSRS_LIB` →
  `bin/../lib/` 定位）。没找到时各份配置文件显示出错，其余功能照常。
- **RWKV 调度**：算法是 RWKV 的牌组在服务端与在 app 上同一个出卡口径（按 RWKV 回忆率出卡），用随包的
  `libfushi_rwkv`（`FUSHI_RWKV_LIB` → `bin/../lib/`）。第一次用到时下载权重（默认档 239 KB，走全局代理设置）到
  `<data>/support/srs_rwkv/models/`；不能出网的机器把该档的权重文件（默认 `sm130io_weights.int8.bin`）手动放进
  这个目录即可（校验通过就用）。**模型档位**在 WebUI「复习 → RWKV 模型」里选
  （也可 `PUT /api/admin/srs {"rwkvModel":"small"}` 或 `fushi-server ctl srs config '{"rwkvModel":"small"}'`）：
  默认是六层 Tiny（sm130io，快照在 `<data>/support/srs_rwkv/state-tiny/`）；Small 是 sm113（权重
  `sm113_weights.int8.bin`，436 KB；准确度最好，每卡状态约大 40%；快照在 `state/`）。2026-11-27 起默认从
  Small 改成 Tiny，没有设置文件的机器随之换到 Tiny。选了当场生效，不用重启：首次会下载新权重，没有该档快照时全量重放一次。
  档位存在整台设备的设置文件 `<data>/support/srs_rwkv/model_size`（与 app 同一个文件、同一套读法），手改这个文件
  也会在下一次对齐配置（改任何复习配置，或兜底定时器）时生效。**RWKV 没准备好（权重没下到 / 正在回放历史 /
  出错）时这些牌组不出复习卡**，远程复习页显示「准备中」或错误与「重试」，不会退回按 FSRS 的到期日出卡；WebUI
  的配置文件状态与 admin API 各份配置文件的状态里有 `rwkv` 一项。`libfushi_rwkv` 是 AGPL-3.0-or-later：对外提供服务且改过这个库的运营者要向用户提供改动后的
  源码（未改动的源码就在本仓库）。
- 数据在 `<data>/support/srs.db` 与 `<data>/support/srs_media/<uid>/`，整机备份会带上 `srs.db` 的一致快照。
- **限制（v1）：同步位置开了端到端加密的配置文件不支持。** 这份配置文件显示「同步位置已加密」，服务端不同步它、
  也不提供远程复习 / 制卡 / AnkiConnect，其它配置文件不受影响。把口令存到服务端会削弱端到端加密，所以 v1 不做。

## 词典与远程查词

带上 `libfushidicts_ffi`（与 app 同一个 C++ 引擎，源码 `native/fushidicts/`）时，服务端提供互联查词：
`/api/lookup/dictionary`（含 `popupOnly`）、词典图片 `/api/media/dictionary`，以及查词历史（`record: true` 落服务端
DB 的 `dictionary_history` / `search_history_items`）。`/api/capabilities` 的 `lookup.dictionary` / `lookup.history`
恒为可用：词典引擎的原生库是硬依赖，加载失败时 serve 启动失败并报出库路径与修法（放到 `bin/../lib/`
或设 `FUSHI_DICTS_LIB`），不存在「起来了但查不了词」的状态。

- 简繁互查（中文查词时简体词也查繁體词头、反之亦然）：新版 app 每次查词带上**请求方自己的**开关（app「设置 › 查词 › 简繁互查」），以它为准；不带开关的请求方（浏览器扩展、旧客户端）用服务端配置 `lookup_chinese_script_variants`（默认关，WebUI「设置」页或 `fushi_server ctl settings set '{"lookupChineseScriptVariants":true}'` 改，保存即生效）。两种情况都只在请求声明的查词语言是中文时才互查，语言未知不互查。
- 原生库定位：`FUSHI_DICTS_LIB` 环境变量 → `bin/../lib/libfushidicts_ffi.so`（Windows `.dll`、macOS `.dylib`）。
  Windows 自编：`powershell -ExecutionPolicy Bypass -File native/fushidicts/build_windows_dll.ps1`（CMake + VS 2022），
  macOS 自编：`bash native/fushidicts/build_macos_dylib.sh`（CMake + Xcode），产物在 `native/fushidicts/prebuilt/<平台>/`。
  Linux 自编：`CC=gcc-14 CXX=g++-14 bash native/fushidicts/build_linux_so.sh`，产物
  `native/fushidicts/prebuilt/linux-x64/libfushidicts_ffi.so`（静态链 libstdc++，只动态依赖 glibc；需要支持
  `std::ranges::to` 的编译器，即 GCC 14+，GCC 13 编不过）。CI 的 `build-multiplatform.yml` linux-server 产物与正式发布包
  （`release-server.yml`）都在 ubuntu-22.04 上用 GCC 14 PPA 编译、出包前统一核 glibc 基线，都已随包这份 .so 与变形表；
  Windows 发布包随包 MSVC 编的 `lib/fushidicts_ffi.dll` 与同一份变形表（自编：`cmake -S native/fushidicts -B <短路径>
  -G "Visual Studio 17 2022" -A x64` 后 `cmake --build <短路径> --config Release --target fushidicts_ffi`）。
- 去屈折变形表：`FUSHI_TRANSFORMS_DIR` → `bin/../share/fushi/transforms/` → `bin/transforms/`（目录里要有
  `manifest.json`，内容即 `fushi/assets/transforms/`）。缺表时仍能查原形，但「食べた」查不到「食べる」。
- 词典来源：客户端「词典 · 传输」推送或 WebUI「词典」页导入（都即时生效；WebUI 页还能排序 / 隐藏 / 删除 / 试查，并显示引擎与变形表是否加载），或离线命令：

```
fushi_server dict ls [--json]
fushi_server dict add <yomitan.zip> [--json]   # 同名视为更新，保留排序与隐藏设置
fushi_server dict rm <词典名> --yes [--json]
```

  离线改动在 serve 重启后进引擎。退出码：用法错 64、词典包 / 配置不存在 66、原生库不可用 69、导入失败 1。

制卡转发（`/api/mine`、`/api/mine/forward`、`/api/duplicate`、`/api/mine/targets`）在服务端带 `fushi-anki-sync`
helper、接了你电脑上的 Anki，或者提供了复习库时接线：落到上面「Anki 落地」选定的那个 Anki，或复习库（见「Fushi 复习」）。都没有时
`/api/capabilities` 报 `mining: false`，路由 404；随配置即时变化。

## GPU（CUDA）

随包的是 CPU 版 onnxruntime。要 NVIDIA 加速：

1. 从 NuGet 下官方 GPU 包 [`Microsoft.ML.OnnxRuntime.Gpu.Linux` 1.22.0](https://www.nuget.org/packages/Microsoft.ML.OnnxRuntime.Gpu.Linux/1.22.0)（版本必须 ≥ 1.22，asr_onnx_ffi 要 API 22；`github.com/microsoft/onnxruntime` 的 release 自 2026-11-17 起 404），nupkg 就是 zip，把 `runtimes/linux-x64/native/` 下的 `.so` 全部解压到例如 `/opt/ort-gpu/lib`。
2. 装匹配的 CUDA 12.x + cuDNN 9，确保 `libcudart`、`libcudnn` 在 `LD_LIBRARY_PATH`（GPU 包里的 `libonnxruntime_providers_cuda.so` 要能被 dlopen）。
3. 配置 `onnxruntime_library: "/opt/ort-gpu/lib/libonnxruntime.so"`，重启。`fushi_server models status` 的 provider 列会显示 `cuda`；探测失败自动退回 CPU（日志里有原因）。

## 单词发音

浏览器扩展 / 配对设备经服务端查词的 ♪、「选择音频源」菜单与制卡的单词音频，由服务端按 WebUI「词典」页「单词发音」卡片里的顺序取第一个有发音的来源：

- **本地音频库**：客户端推上来的库（`/api/library/localaudio`，落 `<data_dir>/support/local_audio/local_audio_<n>.db`、登记进 `preferences` 表的 `local_audio_dbs`，与 app 同键同形；其它客户端也可列出 / 拉取 / 删除）。
- **在线来源**：Yomitan「Custom URL」/「Custom URL (JSON)」那种地址模板，存 `preferences` 表的 `audio_source_configs`（与 app「管理音频来源」同键同形）。Fushi 不内置任何在线来源。

在线请求由服务端代发，所以只连公网：来源地址、列表里第三方给的音频地址、每一跳重定向都先解析域名并核对，本机 / 局域网 / 链路本地地址一律不连。同时最多 6 个请求，每个站点每分钟最多 120 次；连不上的站点冷却 45 秒；结果在内存里缓存 10 分钟，不落盘。没有发音时不合成 TTS（服务端没有「兜底声音」设置）。

## 服务端**不**做什么

- 不做游戏串流：`/api/game-stream/*` 恒回 `501 {"error":"unsupported","feature":"gameStream"}`，`/api/capabilities` 报 `gameStream: false`。
- 不做浸入式制卡（`mineImmersion` 回错误）与笔记类型编辑 / 媒体去重。
- 不做发现页 UI：host 的订阅由客户端发现页（带作品身份）或 WebUI（只按搜索词）创建；host 自己搜用户添加的 BT 站与 Torznab（Fushi 不内置任何 BT 站；BT 站与 Torznab indexer 读同一张 `preferences` 表的 `resource_bt_sites` / `video_resource_torznab_config`，与 app 同一编码；旧的内置源停用清单键已冻结、不再读写；在 WebUI「订阅」页的「资源索引器」卡片编辑，保存即生效；不能经互联「配置文件」设——Torznab 配置含 API key，出境时按凭据剔除，服务端寄存的配置文件也不应用到自己身上）。
- 漫画根不扫 PDF（服务端没有 PDF 栅格化），这类漫画仍走客户端导入；`.mokuro` 卷、单文件卷（cbz / zip / cbr / rar / cb7）与纯页图目录都扫（压缩包由原生库解，不需要外部工具）。
- 书 / 漫画根的对账只认本服务端扫描认领过的书：客户端上传 / 手动导入的同名书、以及升级前源文件就已删掉的存量书，不会因源文件消失被回收（见「扫描对账」）。

## 开发

```bash
cd packages/fushi_server
dart analyze          # CI 用 dart analyze，info 也致命
dart test             # 配置往返 / 上传分块 / 随包库定位
```

引擎纯度：analyzer 规则 `fushi_pure_dart_package_imports`（`packages/fushi_lints`；`fushi_engine` / `fushi_server` / `fushi_core` / `fushi_audio` 不得 import
`package:flutter` / `dart:ui` / 插件 / `package:fushi`，沿传递闭包判定）；pubspec 不声明 Flutter 由 `fushi/test/build/fushi_engine_purity_guard_test.dart` 守。`dart build cli` 出 bundle 是最终门。
