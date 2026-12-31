part of '../sync_orchestrator.dart';

/// 词典域 .fushidict 包在云通道（staged）与互联 live 通道同步的私有实现（B2 按域拆出）。
/// 公开入口 [SyncOrchestrator.syncDictionaries] 留在本体；方法逐字搬自 SyncOrchestrator。

/// 本机词典在同步眼里的样子：登记的元数据行 + 磁盘文件状态（[localDictionaryFileStates]）。
///
/// 反馈 ujt4V8GdT8：此前「本机有没有这本」只看元数据，文件丢了（外部书库被整树删掉）的
/// 词典既拉不回来（同名 = 已装），还会被当成本机独有打成空包推给别人。
class _LocalDictionaries {
  _LocalDictionaries(this.rows, this.files, this.editions);

  /// 按名的元数据行。
  final Map<String, DictionaryMetaRow> rows;
  final LocalDictionaryFileStates files;

  /// 按名的版次（登记的每一本都有）。
  final Map<String, DictionaryEdition> editions;

  /// 本机真有这本：登记了，且不是「文件丢了、可以从别处恢复」的那种。资源根读不到时
  /// 登记的都算有（读不到不等于没了，不拉不覆盖）。
  bool has(String name) =>
      rows.containsKey(name) && !files.restorable.contains(name);

  /// 可以打包推出去：文件齐全。
  bool canPush(String name) => files.complete.contains(name);

  /// 登记着、文件丢了、要从别处拉回来恢复的那些。
  Set<String> get lost => files.restorable;
}

extension _SyncOrchestratorDictionaries on SyncOrchestrator {
  /// 读本机词典的元数据与文件状态（[_LocalDictionaries]）。
  Future<_LocalDictionaries> _localDictionaries() async {
    final Map<String, DictionaryMetaRow> rows = <String, DictionaryMetaRow>{
      for (final DictionaryMetaRow d in await _db.getAllDictionaryMetadata())
        d.name: d,
    };
    return _LocalDictionaries(
      rows,
      await localDictionaryFileStates(_dictionaryResourceRoot, rows.keys),
      <String, DictionaryEdition>{
        for (final DictionaryMetaRow row in rows.values)
          row.name: await DictionaryEdition.readInstalled(
            row,
            _dictionaryResourceRoot,
          ),
      },
    );
  }

  /// host 上那份 [name] 相对本机那份的先后；任何一边没有为 null。
  DictionaryEditionOrder? _hostEditionOrder(
    String name,
    _LocalDictionaries local,
    List<RemoteDictionaryInfo> remote,
  ) {
    final DictionaryEdition? mine = local.editions[name];
    if (mine == null) return null;
    for (final RemoteDictionaryInfo d in remote) {
      if (d.name == name) return d.knownEdition.orderAgainst(mine);
    }
    return null;
  }

  /// host 收到同名新版会整本换掉旧版吗。不会的（老 host）记一条「对端版本过旧」，不推：
  /// 它会把新文件摊在旧文件上。
  Future<bool> _hostTakesDictionaryUpdates(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    if ((await _roundHostCapabilities(
      report,
      backend,
    )).has(HostCapability.dictionaryEditions)) {
      return true;
    }
    await _notePeerGapLive(
      report,
      backend,
      SyncPeerGapDimension.dictionaryEditions,
    );
    return false;
  }

  /// 互联直读对端实时词典：缺的互补、同名的按版次换新（[planDictionaryTransfer]），绝不
  /// 创建/读写 __dictionaries__。
  Future<void> _syncDictionariesLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
    SyncAssetDirection direction,
  ) async {
    final _LocalDictionaries local = await _localDictionaries();
    final List<RemoteDictionaryInfo> remoteDicts = await backend
        .listRemoteDictionaries();
    // 服务器托管词典目录（v153）：连接中这台 host 的清单已经拿在手上，顺手对账进
    // `remote_dictionary_metadata`，不另发请求。对账失败只记进报告，不影响词典同步。
    try {
      await SyncRepository(_db).updateHostKeyedState(
        await backend.connectedHostIdentity(),
        (HostKeyedScope scope) => RemoteDictionaryCatalogService.reconcileHost(
          scope,
          infos: remoteDicts,
          now: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    } catch (e) {
      _noteDimensionError(report, 'refresh server dictionary catalog', e);
    }

    // 拉 / 推哪些由版次定；只剩元数据的那本绝不推（推出去是空包）。
    final DictionaryTransferPlan plan = planDictionaryTransfer(
      local: local.editions,
      lost: local.lost,
      remote: <String, DictionaryEdition>{
        for (final RemoteDictionaryInfo d in remoteDicts)
          d.name: d.knownEdition,
      },
    );
    report.dictionariesUndecided.addAll(plan.undecided);

    // 方向裁剪放在**循环之外**：total 从一开始就是这次真正要做的量，循环体一行不
    // 改。把 if 塞进循环里只会让进度分母撒谎（显示 0/5 却只做 2 件事）。
    final List<String> pulls = <String>[if (direction.pulls) ...plan.pulls];
    final List<String> pushes = <String>[
      if (direction.pushes) ...plan.pushes.where(local.canPush),
    ];
    if (pushes.any(plan.updatesRemote.contains) &&
        !await _hostTakesDictionaryUpdates(report, backend)) {
      pushes.removeWhere(plan.updatesRemote.contains);
    }
    final int total = pulls.length + pushes.length;
    int index = 0;

    for (final String name in pulls) {
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      try {
        await _pullLiveDictionary(
          backend,
          name,
          itemIndex: index,
          itemTotal: total,
        );
        report.dictionariesImported++;
      } catch (e) {
        _noteDimensionError(report, 'pull dictionary "$name"', e);
      }
      index++;
    }

    for (final String name in pushes) {
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      try {
        await _pushLiveDictionary(
          backend,
          name,
          itemIndex: index,
          itemTotal: total,
        );
        report.dictionariesExported++;
      } catch (e) {
        _noteDimensionError(report, 'push dictionary "$name"', e);
      }
      index++;
    }
  }

  /// 从互联对端拉一本词典包并导入本机（同步阶段与按 host 的单本下载共用这一份）。
  /// 失败原样抛出，由调用方决定记账还是上屏。
  ///
  /// 导入后本机这份接替管理页上那条服务器目录行的位置与开关
  /// （[DictionaryRepository.adoptCatalogPlacement]）：包里带的是 host 自己词典表的
  /// `order` / 开关（另一条数轴、另一个配置）。放在这里而不是各调用方，整轮同步的
  /// 拉取与单本「下载到本机」就不会一条接替、一条照搬。在后置钩子重载词典之前写，
  /// 重载读到的就是最终值。
  ///
  /// 换掉了本机旧版、或恢复文件丢了的那本时不接替目录行：本机原来的位置 / 开关已经由包服务
  /// 继承下来。
  Future<void> _pullLiveDictionary(
    InterconnectSyncBackend backend,
    String name, {
    required int itemIndex,
    required int itemTotal,
    void Function()? onImporting,
  }) async {
    _emit(
      SyncPhase.dictionaries,
      itemIndex: itemIndex,
      itemTotal: itemTotal,
      title: name,
    );
    File? tmp;
    try {
      tmp = resumableTmpFile('dictionary', name, kCloudDictionarySuffix);
      await backend.getRemoteDictionary(
        name,
        tmp,
        onProgress: (double f, [int? b]) => _emit(
          SyncPhase.dictionaries,
          itemIndex: itemIndex,
          itemTotal: itemTotal,
          title: name,
          fileFraction: f,
          fileBytes: b,
        ),
      );
      onImporting?.call();
      if (await _importDictionaryPackage(tmp) == null) {
        await SyncRepository(_db).updateHostKeyedState(
          await backend.connectedHostIdentity(),
          (HostKeyedScope scope) =>
              DictionaryRepository.adoptCatalogPlacement(scope, name: name),
        );
      }
    } finally {
      _safeDelete(tmp);
    }
  }

  /// 导入一本同步拉来的词典包，返回被它换掉的那本的真名（全新的一本为 null）。
  Future<String?> _importDictionaryPackage(File packageFile) =>
      _packages.importDictionaryPackage(
        packageFile: packageFile,
        dictionaryResourceRoot: _dictionaryResourceRoot,
        reloadEngine: onDictionaryReplaced,
      );

  /// 把本机一本词典打包推到互联对端（同步阶段与按 host 的单本推送共用这一份）。
  /// 失败原样抛出。
  Future<void> _pushLiveDictionary(
    InterconnectSyncBackend backend,
    String name, {
    required int itemIndex,
    required int itemTotal,
  }) async {
    _emit(
      SyncPhase.dictionaries,
      itemIndex: itemIndex,
      itemTotal: itemTotal,
      title: name,
    );
    File? tmp;
    try {
      tmp = _tmpFile(kCloudDictionarySuffix);
      await _packages.exportDictionaryPackage(
        dictionaryName: name,
        dictionaryResourceRoot: _dictionaryResourceRoot,
        outputFile: tmp,
      );
      await backend.putRemoteDictionary(
        name,
        tmp,
        onProgress: (double f, [int? b]) => _emit(
          SyncPhase.dictionaries,
          itemIndex: itemIndex,
          itemTotal: itemTotal,
          title: name,
          fileFraction: f,
          fileBytes: b,
        ),
      );
    } finally {
      _safeDelete(tmp);
    }
  }

  /// 云盘 `__dictionaries__` 的词典同步：缺的互补、同名的按版次换新
  /// （[planDictionaryTransfer]）；上传方向在新版落到云端之后，删掉它替代的旧版。
  Future<void> _syncDictionariesStaged(
    SyncRunReport report,
    SyncAssetDirection direction,
  ) async {
    final String ns = await _backend.ensureNamespace(kSyncDictionaryNamespace);
    final _LocalDictionaries local = await _localDictionaries();
    final CloudDictionaries cloud = await CloudDictionaries.read(
      _backend,
      ns,
      local: local.editions,
      tempFile: () => _tmpFile(kCloudDictionarySuffix),
      onError: (String what, Object error) =>
          _noteDimensionError(report, what, error),
    );
    final DictionaryTransferPlan plan = planDictionaryTransfer(
      local: local.editions,
      lost: local.lost,
      remote: cloud.editions,
      unread: cloud.unread,
    );
    report.dictionariesUndecided.addAll(plan.undecided);

    // Resolve both sides' work first so progress has a real denominator.
    final List<String> toPush = <String>[
      if (direction.pushes) ...plan.pushes.where(local.canPush),
    ];
    // 远端有、但只有半个的包（旧版本 SFTP / FTP 传一半断线留下的，BUG-6811）按原名重传。
    final Set<String> repairs = <String>{};
    if (direction.pushes) {
      for (final CloudDictionary c in cloud.packages.values) {
        if (!local.canPush(c.name) || toPush.contains(c.name)) continue;
        try {
          if (!await isTruncatedRemotePackage(
            _backend,
            assetId: c.asset.id,
            remoteBytes: c.asset.sizeBytes,
          )) {
            continue;
          }
        } catch (error) {
          // 查不了的（没有读权限等）记这一个、按完好算，其余词典包照常。
          _noteDimensionError(
            report,
            'verify remote package "${c.asset.name}"',
            error,
          );
          continue;
        }
        toPush.add(c.name);
        repairs.add(c.name);
      }
    }
    final List<CloudDictionary> toPull = <CloudDictionary>[
      if (direction.pulls)
        for (final String name in plan.pulls)
          if (!repairs.contains(name)) cloud.packages[name]!,
    ];
    final int total = toPush.length + toPull.length;
    int index = 0;

    // 本机与云端此刻是同一份的：它们替代过的旧版可以从云端退场。
    final Set<String> settled = <String>{
      for (final MapEntry<String, DictionaryEdition> r
          in cloud.editions.entries)
        if (!cloud.unread.contains(r.key) &&
            local.has(r.key) &&
            r.value.orderAgainst(local.editions[r.key]!) ==
                DictionaryEditionOrder.same)
          r.key,
    };

    for (final String name in toPush) {
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.dictionaries,
        itemIndex: index,
        itemTotal: total,
        title: name,
      );
      File? tmp;
      try {
        tmp = _tmpFile(kCloudDictionarySuffix);
        await _packages.exportDictionaryPackage(
          dictionaryName: name,
          dictionaryResourceRoot: _dictionaryResourceRoot,
          outputFile: tmp,
        );
        await cloud.replacePackage(
          name,
          assetName: repairs.contains(name)
              ? cloud.packages[name]!.asset.name
              : '$name$kCloudDictionarySuffix',
          package: tmp,
          edition: local.editions[name]!,
          onProgress: (double f, [int? b]) => _emit(
            SyncPhase.dictionaries,
            itemIndex: index,
            itemTotal: total,
            title: name,
            fileFraction: f,
            fileBytes: b,
          ),
        );
        settled.add(name);
        report.dictionariesExported++;
      } catch (e) {
        _noteDimensionError(report, 'export dictionary "$name"', e);
      } finally {
        _safeDelete(tmp);
      }
      index++;
    }

    if (direction.pushes) {
      for (final CloudDictionary old in cloud.packages.values) {
        final DictionaryEdition? edition = cloud.editions[old.name];
        // 本机还留着的那本是用户自己要的，云端那份也留着。
        if (edition == null ||
            cloud.unread.contains(old.name) ||
            settled.contains(old.name) ||
            local.has(old.name)) {
          continue;
        }
        final bool replaced = settled.any((String name) {
          final DictionaryEdition mine = local.editions[name]!;
          return mine.mayRemove(edition) && !edition.supersedesEdition(mine);
        });
        if (!replaced) continue;
        try {
          await cloud.remove(old);
        } catch (e) {
          _noteDimensionError(
            report,
            'remove replaced dictionary "${old.asset.name}"',
            e,
          );
        }
      }
    }

    for (final CloudDictionary c in toPull) {
      // 安全检查点：上一项已完整落地，这一项还没开始。
      _checkpoint();
      _emit(
        SyncPhase.dictionaries,
        itemIndex: index,
        itemTotal: total,
        title: c.name,
      );
      File? tmp;
      try {
        tmp = _tmpFile(kCloudDictionarySuffix);
        await _backend.getAsset(
          c.asset.id,
          tmp,
          onProgress: (double f, [int? b]) => _emit(
            SyncPhase.dictionaries,
            itemIndex: index,
            itemTotal: total,
            title: c.name,
            fileFraction: f,
            fileBytes: b,
          ),
        );
        await _importDictionaryPackage(tmp);
        report.dictionariesImported++;
      } catch (err) {
        _noteDimensionError(report, 'import dictionary "${c.asset.name}"', err);
      } finally {
        _safeDelete(tmp);
      }
      index++;
    }
  }
}
