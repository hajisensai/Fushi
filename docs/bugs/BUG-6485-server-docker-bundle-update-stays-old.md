## BUG-6485 · 发布包方式的 Docker 部署照文档更新后仍是旧版
- **报告**：https://github.com/hajisensai/Fushi/issues/5751
- **真实性**：✅ 真 bug。`packages/fushi_server/docker/Dockerfile` 的「查最新 release 并下载」是一条 `RUN`，指令文本、`FUSHI_SERVER_REPO` / `FUSHI_SERVER_TAG` 与 `dist/` 都没变时一直命中构建缓存；`docker-compose.bundle.yml` 和两份 README 却只写了 `up -d --build`。
- **[x] ① 已修复** — 更新步骤改成 `build --no-cache` 再 `up -d`，写进 compose 文件头、Dockerfile 头、`docker/README.md`（更新 / 排错）与 `packages/fushi_server/README.md`，并说明设 `FUSHI_SERVER_TAG` 或往 `dist/` 放新包时照旧 `up -d --build` 即可。构建步骤没有改。
- **[ ] ② 自动化测试** — 没有：改的是文档与注释，缓存行为要真的跑两次 docker 构建才看得到。
- **备注**：没做「自动失效」。让缓存随新版本变，只能每次构建先联网问一次最新版（`ADD <GitHub API>`）；`ADD` 取不到就整个构建失败，没有可忽略的写法，离线用 `dist/` 本地包、指定 `FUSHI_SERVER_TAG`、GitHub API 限流时都会坏。compose 的 `build.no_cache: true` 同样会让离线构建每次重跑 `apt-get`。
