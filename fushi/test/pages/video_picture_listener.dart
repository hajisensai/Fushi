import 'package:analyzer/dart/ast/ast.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

/// 以画面抬起回调定位唯一的 Listener，只读取它自己的参数，排除嵌套控件。
Map<String, Expression> videoPictureListener() {
  final DartSource layout = DartSource.file(
    '$kVideoFushiPartDir/layout.part.dart',
  );
  return callsNamed(layout.unit, 'Listener')
      .map(namedArgumentsOf)
      .singleWhere(
        (Map<String, Expression> args) =>
            args['onPointerUp']?.toSource() == '_handleVideoPointerUp',
      );
}
