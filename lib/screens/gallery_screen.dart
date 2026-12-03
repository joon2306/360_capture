import 'package:flutter/material.dart';

import '../models/gallery.dart';
import '../models/video_item.dart';
import '../services/app_services.dart';
import '../ui/style.dart';
import '../ui/video_thumbnail.dart';
import '../util.dart';
import 'video_viewer_screen.dart';

/// The in-app gallery (v2 section 5): the videos of an event, newest first,
/// with their upload and Photos status. Opened from the Launch event screen
/// (current event) or from Home (the last event, or a chosen one).
class GalleryScreen extends StatefulWidget {
  const GalleryScreen({super.key, this.eventId});

  /// The event to show. Null means the running event, or else the last one.
  final String? eventId;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  final _services = AppServices.instance;
  String? _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.eventId;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _services.uploads,
      builder: (context, _) {
        final all = _services.uploads.items;
        final events = eventSummaries(all);
        final running = _services.session.event;
        if (running != null && !events.any((event) => event.id == running.id)) {
          events.insert(0, EventSummary(
            id: running.id,
            name: running.name,
            newest: running.startedAt,
            count: 0,
          ));
        }
        final selected = events.any((event) => event.id == _selected)
            ? _selected
            : running?.id ?? events.firstOrNull?.id;
        final videos = selected == null ? const <VideoItem>[] : eventVideos(all, selected);
        final name = events.where((e) => e.id == selected).firstOrNull?.name ??
            _services.session.event?.name ??
            'Gallery';

        return Scaffold(
          backgroundColor: paper,
          appBar: AppBar(
            title: const Text('Gallery'),
            backgroundColor: paper,
            surfaceTintColor: Colors.transparent,
          ),
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                  child: _Header(
                    name: name,
                    count: videos.length,
                    summary: UploadSummary.of(videos),
                    events: events,
                    selected: selected,
                    onPick: (id) => setState(() => _selected = id),
                  ),
                ),
                Expanded(
                  child: videos.isEmpty
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(28),
                            child: Text(
                              'No videos yet – spin the arm to record the first one.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: muted),
                            ),
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 9 / 16,
                          ),
                          itemCount: videos.length,
                          itemBuilder: (context, index) => _Tile(
                            item: videos[index],
                            onTap: () => Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => VideoViewerScreen(
                                eventId: selected!,
                                initialMediaId: videos[index].mediaId,
                              ),
                            )),
                          ),
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.name,
    required this.count,
    required this.summary,
    required this.events,
    required this.selected,
    required this.onPick,
  });

  final String name;
  final int count;
  final UploadSummary summary;
  final List<EventSummary> events;
  final String? selected;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) => SetupCard(
        title: 'Event',
        children: [
          Text(name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: ink)),
          const SizedBox(height: 4),
          Text('$count video${count == 1 ? '' : 's'} · ${summary.text}',
              style: const TextStyle(color: muted, fontSize: 13)),
          if (events.length > 1) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              key: ValueKey(selected),
              initialValue: selected,
              isDense: true,
              decoration: const InputDecoration(labelText: 'Event', border: OutlineInputBorder()),
              items: [
                for (final event in events)
                  DropdownMenuItem(
                    value: event.id,
                    child: Text('${event.name} (${event.count})', overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (id) {
                if (id != null) onPick(id);
              },
            ),
          ],
        ],
      );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.item, required this.onTap});

  final VideoItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final local = item.recordedAt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final length = formatLength(item.lengthSeconds);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: ink,
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            VideoThumbnail(path: item.thumbPath ?? item.finalPath ?? item.rawPath),
            Positioned(
              top: 6,
              right: 6,
              child: _MarkBadge(kind: markFor(item)),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(6, 14, 6, 6),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
                child: Text(
                  '#${item.number} · ${two(local.hour)}:${two(local.minute)}'
                  '${length.isEmpty ? '' : ' · $length'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MarkBadge extends StatelessWidget {
  const _MarkBadge({required this.kind});

  final MarkKind kind;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color color, String label) = switch (kind) {
      MarkKind.uploaded => (Icons.check_circle, const Color(0xFF9BD36B), 'Uploaded'),
      MarkKind.pending => (Icons.cloud_upload_outlined, Colors.white70, 'Uploading or queued'),
      MarkKind.waiting => (Icons.schedule, Colors.white70, 'Waiting'),
      MarkKind.failed => (Icons.error, const Color(0xFFE56B59), 'Failed'),
      MarkKind.notInPhotos => (Icons.warning_amber_rounded, const Color(0xFFFFC857), 'Not in Photos'),
      MarkKind.notFinished => (Icons.error_outline, const Color(0xFFE56B59), 'Could not be finished'),
    };
    return Tooltip(
      message: label,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
        child: Icon(icon, color: color, size: 16),
      ),
    );
  }
}
