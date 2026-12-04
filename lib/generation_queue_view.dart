import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'generation_queue.dart';
import 'i18n.dart';
import 'media_download.dart';
import 'media_image.dart';
import 'utils.dart' show snackBarAlert;
import 'vits.dart' show playAudio, stopAudio;

/// Dedicated page for the live generation queue and logs.
class GenerationQueuePage extends StatelessWidget {
  final ValueChanged<String>? onSetBackground;

  const GenerationQueuePage({super.key, this.onSetBackground});

  Future<void> _copyLog(BuildContext context) async {
    await Clipboard.setData(
      ClipboardData(text: GenerationQueue.instance.describe()),
    );
    if (!context.mounted) return;
    snackBarAlert(context, I18n.t('generation_log_copied'));
  }

  @override
  Widget build(BuildContext context) {
    final queue = GenerationQueue.instance;
    return Scaffold(
      appBar: AppBar(
        title: Text(I18n.t('generation_queue')),
        backgroundColor: const Color(0xfff2a0ac),
        foregroundColor: Colors.white,
        actions: [
          ListenableBuilder(
            listenable: queue,
            builder: (context, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: I18n.t('generation_copy_log'),
                  icon: const Icon(Icons.copy_all),
                  onPressed: queue.isEmpty ? null : () => _copyLog(context),
                ),
                IconButton(
                  tooltip: I18n.t('generation_clear_log'),
                  icon: const Icon(Icons.delete_sweep),
                  onPressed: queue.isEmpty ? null : queue.clear,
                ),
              ],
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
          children: [GenerationQueuePanel(onSetBackground: onSetBackground)],
        ),
      ),
    );
  }
}

/// Live queue/log panel used by [GenerationQueuePage].
class GenerationQueuePanel extends StatefulWidget {
  final ValueChanged<String>? onSetBackground;

  const GenerationQueuePanel({super.key, this.onSetBackground});

  @override
  State<GenerationQueuePanel> createState() => _GenerationQueuePanelState();
}

class _GenerationQueuePanelState extends State<GenerationQueuePanel> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Keeps the elapsed time of running tasks ticking.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (GenerationQueue.instance.activeCount == 0) return;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final queue = GenerationQueue.instance;
    return ListenableBuilder(
      listenable: queue,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final task in queue.tasks)
              Card(
                key: ValueKey(task.id),
                elevation: 2,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12.0),
                ),
                child: _GenerationTaskTile(
                  task: task,
                  onSetBackground: widget.onSetBackground,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _GenerationTaskTile extends StatelessWidget {
  final GenerationTask task;
  final ValueChanged<String>? onSetBackground;

  const _GenerationTaskTile({required this.task, this.onSetBackground});

  @override
  Widget build(BuildContext context) {
    final kindLabel = task.kind == GenerationKind.drawing
        ? I18n.t('generation_kind_drawing')
        : I18n.t('generation_kind_voice');
    final elapsed =
        '${(task.duration.inMilliseconds / 1000).toStringAsFixed(1)}s';
    final details = <String>[
      _statusLabel(task.status),
      if (task.detail.isNotEmpty) task.detail,
      elapsed,
    ].join(' · ');
    final log =
        task.log.where((line) => !task.mediaLinks.containsKey(line)).join('\n');

    return ExpansionTile(
      dense: true,
      leading: Icon(
        task.kind == GenerationKind.drawing
            ? Icons.image
            : Icons.record_voice_over,
        color: _statusColor(task.status),
      ),
      title: Text(
        '$kindLabel · ${task.backend}',
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (task.title.isNotEmpty)
            Text(
              task.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          Text(
            details,
            style: TextStyle(
              fontSize: 12,
              color: _statusColor(task.status),
            ),
          ),
          if (task.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${I18n.t('generation_error')}: ${task.error}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.red),
              ),
            ),
        ],
      ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        for (final media in task.mediaLinks.entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _GenerationMediaPreview(
              key: ValueKey(media.key),
              reference: media.value,
              task: task,
              onSetBackground: onSetBackground,
            ),
          ),
        if (log.isEmpty && task.mediaLinks.isEmpty && task.error == null)
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              I18n.t('generation_no_details'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (log.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: SelectableText(
              log,
              style: const TextStyle(fontSize: 12, fontFamily: 'Courier'),
            ),
          ),
        if (task.error != null)
          Align(
            alignment: Alignment.centerLeft,
            child: SelectableText(
              task.error!,
              style: const TextStyle(fontSize: 12, color: Colors.red),
            ),
          ),
      ],
    );
  }

  String _statusLabel(GenerationStatus status) {
    switch (status) {
      case GenerationStatus.queued:
        return I18n.t('generation_status_queued');
      case GenerationStatus.running:
        return I18n.t('generation_status_running');
      case GenerationStatus.completed:
        return I18n.t('generation_status_completed');
      case GenerationStatus.failed:
        return I18n.t('generation_status_failed');
      case GenerationStatus.cancelled:
        return I18n.t('generation_status_cancelled');
    }
  }

  Color _statusColor(GenerationStatus status) {
    switch (status) {
      case GenerationStatus.queued:
        return Colors.orange;
      case GenerationStatus.running:
        return Colors.blue;
      case GenerationStatus.completed:
        return Colors.green;
      case GenerationStatus.failed:
        return Colors.red;
      case GenerationStatus.cancelled:
        return Colors.grey;
    }
  }
}

enum _MediaAction { save, setBackground }

class _GenerationMediaPreview extends StatelessWidget {
  final String reference;
  final GenerationTask task;
  final ValueChanged<String>? onSetBackground;

  const _GenerationMediaPreview({
    super.key,
    required this.reference,
    required this.task,
    this.onSetBackground,
  });

  bool get _isImage => task.kind == GenerationKind.drawing;

  Future<void> _showActions(BuildContext context) async {
    final action = await showModalBottomSheet<_MediaAction>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.download),
              title: Text(I18n.t('save')),
              onTap: () => Navigator.pop(context, _MediaAction.save),
            ),
            if (_isImage && onSetBackground != null)
              ListTile(
                leading: const Icon(Icons.wallpaper),
                title: Text(I18n.t('set_background')),
                onTap: () => Navigator.pop(context, _MediaAction.setBackground),
              ),
          ],
        ),
      ),
    );
    if (!context.mounted || action == null) return;

    if (action == _MediaAction.setBackground) {
      onSetBackground?.call(reference);
      snackBarAlert(context, I18n.t('generation_background_set'));
      return;
    }

    try {
      final saved = await saveMediaReference(
        reference,
        fileName: 'MoeTalk_${_isImage ? 'image' : 'audio'}_'
            '${task.startedAt.millisecondsSinceEpoch}_${task.id}',
        dialogTitle: I18n.t('save'),
        isImage: _isImage,
      );
      if (saved && context.mounted) snackBarAlert(context, I18n.t('saved'));
    } catch (error) {
      debugPrint('Could not save generated media: $error');
      if (context.mounted) snackBarAlert(context, I18n.t('download_failed'));
    }
  }

  void _showImage(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 5,
                child: MediaImage(reference),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filledTonal(
                tooltip: I18n.t('cancel'),
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isImage) {
      return _GenerationAudioPreview(
        reference: reference,
        onLongPress: () => _showActions(context),
      );
    }
    return InkWell(
      onTap: () => _showImage(context),
      onLongPress: () => _showActions(context),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: 64,
          minHeight: 64,
          maxHeight: 320,
        ),
        child: MediaImage(reference),
      ),
    );
  }
}

class _GenerationAudioPreview extends StatefulWidget {
  final String reference;
  final VoidCallback onLongPress;

  const _GenerationAudioPreview({
    required this.reference,
    required this.onLongPress,
  });

  @override
  State<_GenerationAudioPreview> createState() =>
      _GenerationAudioPreviewState();
}

class _GenerationAudioPreviewState extends State<_GenerationAudioPreview> {
  bool _playing = false;

  Future<void> _togglePlayback() async {
    if (_playing) {
      await stopAudio(owner: this);
      return;
    }
    setState(() => _playing = true);
    try {
      await playAudio(context, widget.reference, owner: this);
    } finally {
      if (mounted) setState(() => _playing = false);
    }
  }

  @override
  void dispose() {
    unawaited(stopAudio(owner: this));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(_playing ? Icons.stop_circle : Icons.play_circle),
        title: Text(I18n.t(
            _playing ? 'generation_stop_audio' : 'generation_play_audio')),
        onTap: _togglePlayback,
        onLongPress: widget.onLongPress,
      );
}
