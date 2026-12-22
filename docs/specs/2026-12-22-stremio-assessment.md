# 视频库接入 Stremio 的可行性评估

拍板台 `389yzk8_ZS` 批准的是评估。结论是现有播放器可以消费获授权的直链，现有远端库接口不适合直接表示只有播放权的扩展。此次不安装、不启用扩展，不请求第三方清单，也不改变商店版能力。

## 协议与现有代码

按 [Stremio 协议](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/protocol.md)、[Manifest](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/manifest.md) 和 [Stream](https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/stream.md) 核对。下列路径相对 `fushi/lib/src/`。

| 场景 | 可以复用 | 接入前还缺什么 |
|---|---|---|
| 读取清单与授权 | `models/store_compliance.dart` 的 `onlineVideoSource` | `media/online/host/online_source_kind.dart` 的 anime 平台判断绑定 Mihon。Stremio 是 HTTP 资源协议，需要单独的宿主可用性判据。iOS 商店版不展示入口，也不允许从链接、CLI 或恢复记录跳过限制。 |
| 目录、搜索与详情 | `sync/remote_video_client.dart` 的 `RemoteVideoInfo` 消费链适合已选中的一集，`media/video/online/anime_source_video_client.dart` 展示了按集映射的方式 | 清单可能只声明某种资源。先检查 type、idPrefixes 和每个目录支持的 extra，只有声明 search 的目录才提供搜索。按需请求 catalog 和 meta，区分作品 id 与视频 id。不能把任意外部 id 当成 TMDB 或 AniDB 身份。 |
| 选择播放流 | `RemoteVideoStreamUrls` 与 `RemoteVideoStreamHeaders` 可传通常的播放 URL 和请求头 | 选播放时才解析 stream。仅接受有使用授权、播放器能直接打开的 HTTPS URL。响应头改写需求无法由请求头接口完成，应标为不支持。外部跳转、infoHash、打包文件与需代理的流不按直链播放。 |
| 下载、进度与字幕 | 本地按视频身份记进度 | `RemoteVideoSource` 要求全量列表和整片下载，`RemoteVideoClient` 还要求字幕及远端进度读写。扩展未必有这些能力，不能用空实现充数。先拆出最小播放能力，再按实际授权挂载其他能力。 |

## 如果继续开发

1. 用户显式添加清单，预览主机和所声明资源，再单独确认启用。每个来源独立授权。只向用户选中的来源发请求，不把库里的片名或观看记录广播给目录外的服务。元数据只用于该来源的展示，动画刮削保持原有规则。
2. 同一来源配置内用类型、作品和视频 id 定位进度。播放地址和授权请求头短期使用，避免将含凭据的清单路径、查询串、Cookie 或跳转目标写进书库、日志和同步。逐跳校验请求目标与授权范围，不把扩展提供的任意头原样转发给其他主机。
3. 用本地固定响应验证仅目录、仅流、空结果、缺集、地址过期、拒绝跨域带凭据、禁用来源和平台门控。再用维护者授权的样例测实际播放及重开续播。未做过实站、账号同步、字幕扩展或下载验证。

下一步需另行决定是否开发上述直链子集，以及第一批可用于验收的授权来源。
