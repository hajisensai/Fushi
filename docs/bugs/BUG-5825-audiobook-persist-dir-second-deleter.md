## BUG-5825 · audiobook-persist-dir-second-deleter
- **报告**：2026-12-03（第 3 批 D3 PR #4843 复审修复时盘点「受管区域只有一个删除者」发现）
- **真实性**：✅ 真遗留。`audiobooks` 区域已进受管文件账本（`audio_root` 按目录、`audio_paths_json` / `alignment_path` 按文件登记，由 `ManagedFileKeeper` 回收），但删书仍直接递归删有声书持久目录：`fushi/lib/src/media/sources/reader_fushi_source.dart:1204`、`:1353` 调 `AudiobookStorage.deleteBookAudioPersistDirs` → `packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart:745` `deletePersistDir`。根因是持久目录 `audiobooks/<fnv1a32(bookUid)>` 只由书键哈希派生地认领（`AudiobookStorage.persistDirPathUnder`，存储页 `fushi/lib/src/settings/storage_owners.dart:322`），不在任何路径列上，账本登记不到「目录本身」，于是保留了第二个删除者。
- **[ ] ① 未修复** — 根本方案：导入时把持久目录作为目录型受管文件登记到属主（有声书 / 字幕书行写 `audio_root` 指向持久目录，或在账本声明里加「派生目录」登记口：属主行写入时按书键哈希派生出目录键一起入队），删书不再调 `deletePersistDir`，存储页按账本认领；旧数据由 d3 回填 / 首轮对账补登记。跨 fushi_audio 导入、删书两条路径与存储页，单独一个 PR。
- **[ ] ② 未加自动化测试** — 删书后持久目录由回收器删掉、`deletePersistDir` 不再被调用（守卫：全仓无受管区域的直接递归删）。
- **备注**：
