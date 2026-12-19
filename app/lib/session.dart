import 'dart:async';
import 'dart:convert';

import 'package:flutter_readium/flutter_readium.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:material_ui/material_ui.dart';

import 'downloads.dart';
import 'lab.dart' show Listening, Reading;
import 'library.dart';
import 'navigation.dart';

class ReaderSession {
  ReaderSession(this.downloads);
  final Downloads downloads;
  final reader = FlutterReadium();
  final player = AudioPlayer();
  bool busy = false;
  void Function()? interrupt;

  Future<void> open(
    BuildContext context,
    PublicationFile file,
    String title,
    bool af,
  ) async {
    if (busy) return;
    busy = true;
    final watch = Stopwatch()..start();
    final account = downloads.account;
    final generation = account.generation;
    final authorized = downloads.readerGuard(file);
    final audio = file.format == 'mp3';
    final positions = Positions(account.db);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    MaterialPageRoute<void>? route;
    bool stopped = false;
    bool valid() => !stopped && authorized();
    void stop() {
      if (stopped) return;
      stopped = true;
      if (audio) unawaited(player.stop());
      final page = route;
      if (page != null && page.isActive) {
        navigator.popUntil((r) => r == page);
        navigator.removeRoute(page);
      }
    }

    interrupt = stop;
    void check() {
      if (!valid()) stop();
    }

    downloads.addListener(check);
    final timer = Timer.periodic(const Duration(seconds: 1), (_) => check());
    void report(String message) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(message)));
      }
    }

    Future<void> save(String value) async {
      if (!valid()) return;
      try {
        await positions.save(file.key, value);
      } catch (_) {
        if (valid()) {
          report(
            af
                ? 'Kon nie jou lees- of luisterplek stoor nie.'
                : 'Could not save your reading or listening position.',
          );
        }
      }
    }

    try {
      await account.checkTime();
      if (!valid()) return;
      final local = await downloads.open(file);
      final saved = await positions.read(file.key);
      if (!valid()) return;
      final supplement = Supplement.match(
        file.navigation,
        file.id,
        file.version,
        file.digest,
      );
      Widget page;
      if (audio) {
        await player.setAudioSource(
          AudioSource.uri(
            local.uri,
            tag: MediaItem(id: file.key, title: title),
          ),
          initialPosition: Duration(
            milliseconds: int.tryParse(saved ?? '') ?? 0,
          ),
        );
        page = Listening(
          player,
          save,
          title,
          af: af,
          supplement: supplement,
          valid: valid,
        );
      } else {
        final layout = ReadingLayout(account.db);
        final vertical = await layout.read();
        final publication = await reader.openPublication(local.uri.toString());
        final locator = saved == null
            ? null
            : Locator.fromJson(jsonDecode(saved));
        page = Reading(
          publication,
          locator,
          save,
          watch,
          af: af,
          supplement: supplement,
          valid: valid,
          vertical: vertical,
          saveLayout: layout.save,
        );
      }
      if (!valid() || !navigator.mounted) return;
      try {
        await downloads.opened(file);
      } catch (_) {
        if (valid()) {
          report(
            af
                ? 'Kon nie jou onlangse aktiwiteit stoor nie.'
                : 'Could not save your recent activity.',
          );
        }
      }
      if (!valid() || !navigator.mounted) return;
      route = MaterialPageRoute<void>(builder: (_) => page);
      await navigator.push(route);
      await route.completed;
      if (audio) await save(player.position.inMilliseconds.toString());
    } catch (_) {
      if (generation == account.generation) {
        report(
          af
              ? 'Kon nie die lêer oopmaak nie. Probeer asseblief weer.'
              : 'Could not open this file. Please try again.',
        );
      }
    } finally {
      timer.cancel();
      downloads.removeListener(check);
      stopped = true;
      interrupt = null;
      try {
        if (audio) {
          await player.stop();
          await player.clearAudioSources();
        } else {
          await reader.closePublication();
        }
      } finally {
        busy = false;
      }
    }
  }

  void dispose() {
    interrupt?.call();
    player.dispose();
  }
}
