import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// 「去验证」按钮：[error] 里有 [solver] 能解的 Cloudflare 挑战时才显示。
///
/// A challenge is opened only by this explicit user action, never by a fetch.
class OnlineMangaChallengeAction extends StatefulWidget {
  const OnlineMangaChallengeAction({
    required this.solver,
    required this.error,
    required this.onVerified,
    this.compact = false,
    super.key,
  });

  final OnlineMangaChallengeSolver? solver;
  final Object? error;
  final Future<void> Function() onVerified;
  final bool compact;

  @override
  State<OnlineMangaChallengeAction> createState() =>
      _OnlineMangaChallengeActionState();
}

class _OnlineMangaChallengeActionState
    extends State<OnlineMangaChallengeAction> {
  bool _busy = false;
  Object? _failure;

  OnlineMangaChallengeSolver? get _usableSolver {
    final OnlineMangaChallengeSolver? solver = widget.solver;
    return solver != null && solver.canSolveChallenge(widget.error)
        ? solver
        : null;
  }

  Future<void> _verify() async {
    final OnlineMangaChallengeSolver? solver = _usableSolver;
    if (_busy || solver == null) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final bool solved = await solver.solveChallenge(widget.error);
      if (solved && mounted) await widget.onVerified();
    } on Object catch (error) {
      if (mounted) setState(() => _failure = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_usableSolver == null) return const SizedBox.shrink();
    final String label = t.manga_source_cloudflare_verify_title;
    final Widget action = widget.compact
        ? FushiIconButtonControl(
            tooltip: label,
            onPressed: _busy ? null : _verify,
            icon: const FushiIcon(FushiIcons.verifiedUser),
          )
        : FushiTextButton.icon(
            onPressed: _busy ? null : _verify,
            icon: const FushiIcon(FushiIcons.verifiedUser),
            label: Text(label),
          );
    if (_failure == null) return action;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        action,
        Text('$_failure', maxLines: 3, overflow: TextOverflow.ellipsis),
      ],
    );
  }
}
