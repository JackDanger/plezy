import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../media/media_item.dart';
import '../../utils/app_logger.dart';
import 'music_playback_service.dart';
import 'music_queue_controller.dart';

/// What this app sent a speaker's queue, kept so a relaunch can recognise it.
///
/// The speaker keeps playing after the app is killed, and its queue holds
/// nothing but the URLs it was sent. Without this record a fresh process can
/// match none of them to a track: the transport shows nothing playing over a
/// room that is.
class RemoteQueueSnapshot {
  const RemoteQueueSnapshot({
    required this.queue,
    required this.sentHandles,
    required this.sentIndices,
    this.playContext,
  });

  final MusicQueueState queue;

  /// Each handle sent, in the server's queue order.
  final List<String> sentHandles;

  /// The playback-order index in [queue] each of [sentHandles] came from.
  final List<int> sentIndices;

  final MusicPlayContext? playContext;

  Map<String, dynamic> toJson() => {
    'version': 1,
    'items': [for (final item in queue.items) item.toJson()],
    'order': queue.order,
    'cursor': queue.cursor,
    'shuffled': queue.shuffled,
    'repeat': queue.repeatMode.name,
    'handles': sentHandles,
    'indices': sentIndices,
    if (playContext case final context?) 'context': {'title': context.title, 'kind': context.kind.name},
  };

  /// Null for anything this build did not write, or wrote inconsistently.
  static RemoteQueueSnapshot? fromJson(Object? json) {
    if (json is! Map<String, dynamic> || json['version'] != 1) return null;
    try {
      final handles = [for (final handle in json['handles'] as List<dynamic>) handle as String];
      final indices = [for (final index in json['indices'] as List<dynamic>) index as int];
      if (handles.isEmpty || handles.length != indices.length) return null;
      final context = json['context'] as Map<String, dynamic>?;
      return RemoteQueueSnapshot(
        queue: MusicQueueState(
          items: [for (final item in json['items'] as List<dynamic>) MediaItem.fromJson(item as Map<String, dynamic>)],
          order: [for (final index in json['order'] as List<dynamic>) index as int],
          cursor: json['cursor'] as int,
          shuffled: json['shuffled'] as bool,
          repeatMode: MusicRepeatMode.values.byName(json['repeat'] as String),
        ),
        sentHandles: handles,
        sentIndices: indices,
        playContext: context == null
            ? null
            : MusicPlayContext(
                title: context['title'] as String,
                kind: MusicPlayContextKind.values.byName(context['kind'] as String),
              ),
      );
    } catch (e) {
      appLogger.d('Discarding an unreadable speaker queue: $e');
      return null;
    }
  }
}

/// One small file per speaker, under the app's support directory.
///
/// A file rather than a database row: it belongs to one speaker rather than a
/// profile, and is thrown away whenever that speaker's queue is.
class RemoteQueueStore {
  RemoteQueueStore({Future<Directory> Function()? directory})
    : _directory = directory ?? (() async => Directory('${(await getApplicationSupportDirectory()).path}/speakers'));

  final Future<Directory> Function() _directory;

  Future<File> _file(String outputId) async {
    final safe = outputId.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return File('${(await _directory()).path}/$safe.json');
  }

  Future<RemoteQueueSnapshot?> load(String outputId) async {
    try {
      final file = await _file(outputId);
      if (!await file.exists()) return null;
      return RemoteQueueSnapshot.fromJson(jsonDecode(await file.readAsString()));
    } catch (e) {
      appLogger.d('Could not read the speaker queue for $outputId: $e');
      return null;
    }
  }

  Future<void> save(String outputId, RemoteQueueSnapshot snapshot) async {
    try {
      final file = await _file(outputId);
      await file.parent.create(recursive: true);
      // Written aside and renamed, so a kill mid-write leaves the last good one.
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(snapshot.toJson()), flush: true);
      await temp.rename(file.path);
    } catch (e) {
      appLogger.w('Could not save the speaker queue for $outputId: $e');
    }
  }

  Future<void> clear(String outputId) async {
    try {
      final file = await _file(outputId);
      if (await file.exists()) await file.delete();
    } catch (e) {
      appLogger.d('Could not clear the speaker queue for $outputId: $e');
    }
  }
}
