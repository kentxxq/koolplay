import 'dart:async';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:material_ui/material_ui.dart';
import 'lyrics.dart';

class LyricView extends StatefulWidget {
  final Lyrics lyrics;
  final Duration position;
  final ValueChanged<Duration> seek;
  final bool compact;
  const LyricView({
    super.key,
    required this.lyrics,
    required this.position,
    required this.seek,
    required this.compact,
  });
  @override
  State<LyricView> createState() => _LyricViewState();
}

class _LyricViewState extends State<LyricView> {
  final controller = ScrollController();
  final marker = GlobalKey();
  int index = -1, word = -1;
  bool manual = false;
  Timer? timer;
  Size? viewport;
  Widget? content;

  @override
  void dispose() {
    timer?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    content = null;
  }

  @override
  void didUpdateWidget(LyricView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyrics != widget.lyrics) {
      timer?.cancel();
      manual = false;
      content = null;
      viewport = null;
      if (controller.hasClients) controller.jumpTo(0);
    }
    if ((oldWidget.position - widget.position).abs() >
        const Duration(milliseconds: 850)) {
      manual = false;
      timer?.cancel();
      viewport = null;
    }
  }

  void follow({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          manual ||
          !widget.lyrics.timed ||
          !controller.hasClients) {
        return;
      }
      final target = marker.currentContext?.findRenderObject();
      if (target == null) return;
      controller.position.ensureVisible(
        target,
        alignment: .44,
        duration: jump ? Duration.zero : const Duration(milliseconds: 390),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void resume() {
    timer?.cancel();
    if (!mounted) return;
    setState(() => manual = false);
    follow();
  }

  bool scroll(ScrollNotification event) {
    if (!widget.lyrics.timed) return false;
    if ((event is UserScrollNotification &&
            event.direction != ScrollDirection.idle) ||
        (event is ScrollUpdateNotification && event.dragDetails != null)) {
      timer?.cancel();
      if (!manual) setState(() => manual = true);
    }
    if (manual &&
        (event is ScrollEndNotification ||
            event is UserScrollNotification &&
                event.direction == ScrollDirection.idle)) {
      timer?.cancel();
      timer = Timer(const Duration(seconds: 4), resume);
    }
    return false;
  }

  Widget line(int i, ColorScheme c) {
    final l = widget.lyrics.lines[i];
    final active = i == index;
    final timed = widget.lyrics.timed;
    final align = widget.compact ? TextAlign.center : TextAlign.left;
    final color = active
        ? c.onSurface
        : c.onSurface.withValues(alpha: timed ? 0.43 : .82);
    final size = widget.compact ? 20.0 : 25.0;
    return InkWell(
      key: timed && i == (index < 0 ? 0 : index) ? marker : null,
      borderRadius: BorderRadius.circular(14),
      onTap: timed
          ? () {
              manual = false;
              timer?.cancel();
              widget.seek(Duration(milliseconds: l.time < 0 ? 0 : l.time));
              setState(() {});
              follow();
            }
          : null,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 12,
          vertical: widget.compact ? 10 : 14,
        ),
        child: Column(
          crossAxisAlignment: widget.compact
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 240),
              style: DefaultTextStyle.of(context).style.copyWith(
                fontSize: size,
                height: 1.38,
                fontWeight: FontWeight.w700,
                color: color,
              ),
              child: active && l.words.isNotEmpty
                  ? Text.rich(
                      TextSpan(
                        children: [
                          for (int j = 0; j < l.words.length; j++)
                            TextSpan(
                              text: l.words[j].$2,
                              style: TextStyle(
                                color: j <= word
                                    ? c.primary
                                    : c.onSurface.withValues(alpha: .54),
                              ),
                            ),
                        ],
                      ),
                      textAlign: align,
                    )
                  : Text(l.text.isEmpty ? '•  •  •' : l.text, textAlign: align),
            ),
            for (final t in l.translations)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  t,
                  textAlign: align,
                  style: TextStyle(
                    fontSize: size * .68,
                    height: 1.4,
                    color: color.withValues(alpha: active ? 0.76 : .4),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final time = widget.position.inMilliseconds;
        final next = widget.lyrics.indexAt(time);
        final w = next < 0
            ? -1
            : widget.lyrics.lines[next].words.lastIndexWhere(
                (e) => e.$1 <= time,
              );
        final resized = viewport != box.biggest;
        if (next != index || resized) {
          follow(jump: resized || (next - index).abs() > 3);
        }
        if (resized || index != next || word != w) content = null;
        viewport = box.biggest;
        index = next;
        word = w;
        final timed = widget.lyrics.timed;
        content ??= Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int i = 0; i < widget.lyrics.lines.length; i++) line(i, c),
          ],
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (r) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
                stops: [0, .13, .84, 1],
              ).createShader(r),
              child: NotificationListener<ScrollNotification>(
                onNotification: scroll,
                child: SingleChildScrollView(
                  controller: controller,
                  primary: false,
                  padding: EdgeInsets.only(
                    top: box.maxHeight * (timed ? 0.44 : .13),
                    bottom: box.maxHeight * (timed ? 0.56 : .16),
                  ),
                  child: content,
                ),
              ),
            ),
            if (manual)
              Align(
                alignment: Alignment.bottomCenter,
                child: FilledButton.tonalIcon(
                  onPressed: resume,
                  icon: const Icon(Icons.my_location_rounded, size: 16),
                  label: const Text('回到当前行'),
                ),
              ),
          ],
        );
      },
    );
  }
}
