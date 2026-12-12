/// fushi_torrent 原生库的全部 C 导出：与 ffigen 生成的 `fushi_torrent_bindings.dart` 里 lookup 的符号逐项
/// 相等（守卫 `fushi/test/build/native_library_spec_registry_guard_test.dart` 核对）。
///
/// 生成的绑定是惰性 lookup：库比绑定旧、缺符号时加载不报，第一次调用才抛 [ArgumentError]。本库是 C++
/// 模块、没有 ABI 握手，所以把整张符号表交给 `NativeLibrarySpec.commonSymbols`：加载器逐个候选查齐，缺
/// 符号记成这个候选的失败原因（`tryOpen` 返回 null、`open` 抛 `NativeLibraryUnavailableError`），不再带着
/// 半张表的库跑到下载中途才崩。
const List<String> kFushiTorrentSymbols = <String>[
  'ht_libtorrent_version',
  'ht_session_create',
  'ht_session_destroy',
  'ht_session_listen_port',
  'ht_session_set_rate_limits',
  'ht_apply_limits',
  'ht_apply_limits_ex',
  'ht_set_upload_mode',
  'ht_set_unchoke_slots',
  'ht_pause_torrent',
  'ht_set_torrent_upload_blocked',
  'ht_apply_memory_settings',
  'ht_apply_session_settings',
  'ht_apply_proxy',
  'ht_apply_proxy_mode',
  'ht_add_magnet',
  'ht_add_torrent_file',
  'ht_make_torrent',
  'ht_connect_peer',
  'ht_list_torrents',
  'ht_torrent_files',
  'ht_torrent_pieces',
  'ht_poll_piece_events',
  'ht_set_piece_deadline',
  'ht_apply_first_last_priority',
  'ht_torrent_peers',
  'ht_apply_ip_filter',
  'ht_remove_torrent',
  'ht_rename_file',
  'ht_move_storage',
  'ht_save_resume_data',
  'ht_load_resume_dir',
  'ht_torrent_trackers',
  'ht_add_trackers',
  'ht_add_dht_nodes',
  'ht_get_file_priorities',
  'ht_get_piece_priorities',
  'ht_set_file_priority',
  'ht_session_status',
  'ht_free_string',
];
