/// 歌词动画样式素材包的操作声明：列出、导入本机图片（BUG-5123 第三批）。实现在 app
/// `fushi/lib/src/ops/ctl_music_visualizer_routes.dart`（与歌词动画面板「添加图片」同一个
/// `LyricVisualizerAssetStore`），CLI 命令 `music visualizer-assets` / `music visualizer-import`
/// 在 `commands/music_commands.dart`。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class MusicVisualizerOps {
  static const String _root = '/api/admin/music/visualizer/assets';

  static const OpParam listStyle = OpParam.string(
    'style',
    description:
        'Only this style. Leave out for every style that takes images.',
  );

  static const OpParam listPack = OpParam.string(
    'pack',
    description: 'List the images of this pack; needs style.',
  );

  static const OpParam style = OpParam.string(
    'style',
    description: 'Style that takes images, from music.visualizer.assets.',
    required: true,
  );

  static const OpParam pack = OpParam.string(
    'pack',
    description:
        'Pack name, letters, digits, _ and - only. Created when missing; the '
        'pack a style shows is chosen in its settings, "default" at first.',
    required: true,
  );

  static const OpParam paths = OpParam.readPath(
    'paths',
    description:
        'Absolute paths of the images to copy in (png, jpg, jpeg, webp, gif, '
        'bmp).',
    required: true,
    type: OpParamType.stringList,
  );

  static const OpSpec assets = OpSpec(
    id: 'music.visualizer.assets',
    method: 'GET',
    pattern: _root,
    summary:
        'User image packs of the lyric visualizer styles: each style with its '
        'packs and image limit, or the images of one pack.',
    params: <OpParam>[listStyle, listPack],
  );

  static const OpSpec importImages = OpSpec(
    id: 'music.visualizer.import',
    method: 'POST',
    pattern: _root,
    summary:
        'Copy local images into a lyric visualizer pack. Existing images are '
        'never replaced; all of them are copied or none.',
    risk: OpRisk.write,
    params: <OpParam>[style, pack, paths],
  );
}
