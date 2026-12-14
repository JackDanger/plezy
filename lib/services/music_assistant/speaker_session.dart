import 'dart:async';

import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../../database/app_database.dart';
import '../../media/ids.dart';
import '../../providers/multi_server_provider.dart';
import '../music/audio_route_service.dart';
import '../music/music_output_controller.dart';
import '../music/music_playback_service.dart';
import '../music/remote_music_playback_service.dart';
import '../music/remote_now_playing.dart';
import '../music/remote_queue_store.dart';
import '../music/remote_track_url_resolver.dart';
import '../music/remote_volume_buttons.dart';
import '../music/routed_music_playback_service.dart';
import 'music_assistant_link.dart';

/// What a profile session adds to play music on speakers in other rooms.
///
/// Kept here, not in the profile session screen, so that screen carries two
/// lines of it and none of its own change: [speakerOutputProviders] before
/// the music session and [speakerSessionProviders] straight after it.
abstract final class SpeakerSession {
  /// Where audio comes out, and the system audio route. Eager and ahead of
  /// the music session, because the session is routed by them: built lazily,
  /// the first thing to read the controller would be the picker, and by then
  /// a track would already be playing out of the wrong speaker. The route
  /// observer is eager for the same reason: a lazily built one would report
  /// "iPhone Speaker" over a pair of connected AirPods until first read.
  static List<SingleChildWidget> speakerOutputProviders() => [
    ChangeNotifierProvider<MusicOutputController>(
      lazy: false,
      create: (context) => MusicOutputController(link: context.read<MusicAssistantLink>())..start(),
    ),
    ChangeNotifierProvider<AudioRouteService>(lazy: false, create: (_) => AudioRouteService()..start()),
  ];

  /// The music session routed to speakers, then the hardware volume buttons
  /// and the lock screen while a speaker plays. Eager: the buttons and lock
  /// screen are read by nothing, their whole job is to follow the output
  /// selection from the moment a speaker is chosen.
  ///
  /// First among them, the music session as everything below sees it: the
  /// profile session's own engine, read from the provider just above and put
  /// behind the routing façade. That engine still runs whenever the output is
  /// this device; the façade lets picking a speaker swap the engine underneath
  /// a UI that holds the service by identity (see [RoutedMusicPlaybackService]).
  /// The engine's own provider still disposes of it.
  static List<SingleChildWidget> speakerSessionProviders() => [
    ChangeNotifierProvider<MusicPlaybackService>(
      lazy: false,
      create: (context) {
        final serverManager = context.read<MultiServerProvider>().serverManager;
        final database = context.read<AppDatabase>();
        final speakers = context.read<MusicAssistantLink>();
        final queues = RemoteQueueStore();
        return RoutedMusicPlaybackService(
          local: context.read<MusicPlaybackService>(),
          ownsLocal: false,
          outputs: context.read<MusicOutputController>(),
          remoteFactory: (output) => RemoteMusicPlaybackService(
            output: output,
            players: musicAssistantPlayersFor(speakers, output),
            resolver: ServerRemoteTrackUrlResolver(serverManager: serverManager, database: database),
            serverManager: serverManager,
            store: queues,
          ),
        );
      },
    ),
    Provider<RemoteVolumeButtons>(
      lazy: false,
      create: (context) => RemoteVolumeButtons(
        outputs: context.read<MusicOutputController>(),
        playback: context.read<MusicPlaybackService>(),
      )..start(),
      dispose: (_, buttons) => unawaited(buttons.dispose()),
    ),
    Provider<RemoteNowPlaying>(
      lazy: false,
      create: (context) {
        final serverManager = context.read<MultiServerProvider>().serverManager;
        return RemoteNowPlaying(
          outputs: context.read<MusicOutputController>(),
          playback: context.read<MusicPlaybackService>(),
          clientFor: (track) {
            final serverId = serverIdOrNull(track.serverId);
            return serverId == null ? null : serverManager.getClient(serverId);
          },
        )..start();
      },
      dispose: (_, nowPlaying) => unawaited(nowPlaying.dispose()),
    ),
  ];
}
