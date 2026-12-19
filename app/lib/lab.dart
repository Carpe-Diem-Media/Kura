import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_readium/flutter_readium.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';

import 'branding.dart';
import 'library.dart';
import 'navigation.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'za.co.kura.reader_lab.audio',
    androidNotificationChannelName: 'Kura Leeslab',
    androidNotificationOngoing: true,
  );
  runApp(const Lab());
}

class Lab extends StatelessWidget {
  const Lab({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff15584e)),
      scaffoldBackgroundColor: const Color(0xfffaf8f1),
      appBarTheme: const AppBarTheme(backgroundColor: Color(0xfffaf8f1)),
    ),
    home: const Shelf(),
  );
}

class Shelf extends StatefulWidget {
  const Shelf({super.key});
  @override
  State<Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<Shelf> {
  int profile = 1;
  Sample? opening;
  String? error;
  final reader = FlutterReadium();
  final player = AudioPlayer();

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  Future<void> open(Sample sample) async {
    if (opening != null) return;
    setState(() {
      opening = sample;
      error = null;
    });
    final watch = Stopwatch()..start();
    final audio = sample.format == 'MP3';
    try {
      final root = await getApplicationCacheDirectory();
      final edition = await Edition.verify(root, profile, sample);
      final positions = await Positions.open(root);
      final saved = await positions.read(edition.key);
      Future<void> save(String value) => positions.save(edition.key, value);
      Object? metadata;
      final index = File('${edition.file.path}.json');
      if (await index.exists()) {
        try {
          if (await index.length() <= 1024 * 1024) {
            metadata = jsonDecode(await index.readAsString());
          }
        } on FileSystemException {
          // A missing sidecar does not invalidate the verified publication.
        } on FormatException {
          // An invalid optional index leaves native navigation available.
        }
      }
      final supplement = Supplement.match(
        metadata,
        sample.file,
        1,
        edition.key.split('/').last,
      );
      Widget page;
      if (audio) {
        final source = AudioSource.uri(
          edition.file.uri,
          tag: MediaItem(id: edition.key, title: sample.title),
        );
        await player.setAudioSource(
          source,
          initialPosition: Duration(
            milliseconds: int.tryParse(saved ?? '') ?? 0,
          ),
        );
        page = Listening(player, save, sample.title, supplement: supplement);
      } else {
        final layout = ReadingLayout(positions.db);
        final vertical = await layout.read();
        final publication = await reader.openPublication(
          edition.file.uri.toString(),
        );
        final initial = saved == null
            ? null
            : Locator.fromJson(jsonDecode(saved));
        page = Reading(
          publication,
          initial,
          save,
          watch,
          supplement: supplement,
          vertical: vertical,
          saveLayout: layout.save,
        );
      }
      if (!mounted) return;
      debugPrint('LAB ${sample.file} prepared ${watch.elapsedMilliseconds} ms');
      final route = MaterialPageRoute<void>(builder: (_) => page);
      await Navigator.push(context, route);
      // Let the platform view and position subscription detach before reuse.
      await route.completed;
      if (audio) await save(player.position.inMilliseconds.toString());
    } on FileSystemException {
      error = 'Die lêer ontbreek. Laai die toetsstel vir profiel $profile.';
    } catch (_) {
      error = 'Kan nie die lêer lees nie. Kontroleer die toetsstel en probeer weer.';
    } finally {
      try {
        if (audio) {
          await player.stop();
          await player.clearAudioSources();
        } else {
          await reader.closePublication();
        }
      } finally {
        if (mounted) setState(() => opening = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 24),
          const Text(
            'KURA   /   LEESLAB',
            style: TextStyle(
              letterSpacing: 2,
              fontWeight: FontWeight.bold,
              color: Color(0xff15584e),
            ),
          ),
          const SizedBox(height: 22),
          const Text(
            'Op my toestel',
            style: TextStyle(fontFamily: 'serif', fontSize: 38),
          ),
          const SizedBox(height: 20),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 1, label: Text('Profiel 1')),
              ButtonSegment(value: 2, label: Text('Profiel 2')),
            ],
            selected: {profile},
            onSelectionChanged: opening == null
                ? (v) => setState(() {
                    profile = v.single;
                    error = null;
                  })
                : null,
          ),
          const SizedBox(height: 32),
          for (final sample in Sample.values) ...[
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(switch (sample) {
                Sample.book || Sample.bible => Icons.menu_book,
                Sample.guide || Sample.album => Icons.picture_as_pdf_outlined,
                Sample.short || Sample.sound => Icons.headphones,
              }, size: 30),
              title: Text(
                sample.title,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(sample.format),
              trailing: opening == sample
                  ? const KuraLoading(af: true, size: 40)
                  : const Icon(Icons.chevron_right),
              onTap: opening == null ? () => open(sample) : null,
            ),
          ],
          if (error != null)
            Semantics(
              liveRegion: true,
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
  );
}

class ReadingLayoutMenu extends StatelessWidget {
  const ReadingLayoutMenu({
    required this.af,
    required this.vertical,
    required this.enabled,
    required this.onSelected,
    super.key,
  });

  final bool af;
  final bool vertical;
  final bool enabled;
  final ValueChanged<bool> onSelected;

  @override
  Widget build(BuildContext context) => PopupMenuButton<bool>(
    tooltip: af ? 'Leesrigting' : 'Reading layout',
    enabled: enabled,
    initialValue: vertical,
    onSelected: onSelected,
    itemBuilder: (_) => [
      PopupMenuItem(
        value: true,
        child: Text(af ? 'Blaai vertikaal' : 'Vertical scrolling'),
      ),
      PopupMenuItem(
        value: false,
        child: Text(af ? 'Blaai horisontaal' : 'Horizontal pages'),
      ),
    ],
    icon: const Icon(Icons.view_agenda_outlined),
  );
}

class Reading extends StatefulWidget {
  const Reading(
    this.publication,
    this.initial,
    this.save,
    this.watch, {
    this.af = true,
    this.supplement,
    this.valid,
    required this.vertical,
    required this.saveLayout,
    super.key,
  });
  final bool vertical;
  final Future<void> Function(bool) saveLayout;
  final Publication publication;
  final Locator? initial;
  final Future<void> Function(String) save;
  final Stopwatch watch;
  final bool af;
  final Supplement? supplement;
  final bool Function()? valid;
  @override
  State<Reading> createState() => _ReadingState();
}

class _ReadingState extends State<Reading> {
  final reader = FlutterReadium();
  late final StreamSubscription<Locator> subscription;
  late final StreamSubscription<ReadiumReaderStatus> status;
  bool failed = false;
  late Locator? current = widget.initial;
  bool dark = false;
  double size = 1;
  late bool vertical = widget.vertical;
  bool changingLayout = false;
  bool ready = false;

  @override
  void initState() {
    super.initState();
    reader.setDefaultPreferences(EPUBPreferences(scroll: vertical));
    reader.setDefaultPDFPreferences(
      PDFPreferences(
        layout: vertical ? PDFLayout.scrollVertical : PDFLayout.paginated,
      ),
    );
    status = reader.onReaderStatusChanged.listen((event) {
      if (event == ReadiumReaderStatus.error && mounted) {
        setState(() => failed = true);
      }
      if (event.isReady && mounted) setState(() => ready = true);
      if (event.isReady && widget.watch.isRunning) {
        widget.watch.stop();
        debugPrint('LAB reader ready ${widget.watch.elapsedMilliseconds} ms');
      }
    });
    subscription = reader.onTextLocatorChanged.listen((locator) {
      if (mounted) setState(() => current = locator);
      widget.save(jsonEncode(locator.toJson()));
    });
  }

  @override
  void dispose() {
    subscription.cancel();
    status.cancel();
    super.dispose();
  }

  late final navigation = PublicationNavigation(
    widget.publication,
    widget.supplement,
  );

  Future<void> contents({bool references = false}) async {
    final target = await chooseDestination(
      context,
      references ? navigation.references : navigation.contents,
      widget.af,
      references: references && navigation.supportsLookup ? navigation : null,
      pages: navigation.pdf ? navigation : null,
    );
    if (target is! ReadingTarget || !mounted || widget.valid?.call() == false) {
      return;
    }
    try {
      if (await reader.goToLocator(target.locator)) return;
    } catch (_) {
      // The native navigator can reject a destination during interruption.
    }
    if (mounted && widget.valid?.call() != false) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.af
                ? 'Hierdie leesplek is nie beskikbaar nie.'
                : 'This reading location is unavailable.',
          ),
        ),
      );
    }
  }

  Future<void> preferences({bool? scroll}) async {
    await reader.setEPUBPreferences(
      EPUBPreferences(
        scroll: scroll ?? vertical,
        fontSize: size,
        backgroundColor: dark ? Colors.black : Colors.white,
        textColor: dark ? Colors.white : Colors.black,
      ),
    );
  }

  Future<void> changeLayout(bool value) async {
    if (changingLayout || value == vertical) return;
    setState(() => changingLayout = true);
    try {
      if (widget.valid?.call() == false) return;
      if (navigation.pdf) {
        await reader.setPDFPreferences(
          PDFPreferences(
            layout: value ? PDFLayout.scrollVertical : PDFLayout.paginated,
          ),
        );
      } else {
        await preferences(scroll: value);
      }
      if (!mounted || widget.valid?.call() == false) return;
      vertical = value;
      await widget.saveLayout(value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.af
                  ? 'Kon nie jou leesvoorkeur toepas nie.'
                  : 'Could not apply your reading preference.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => changingLayout = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      actions: [
        ReadingLayoutMenu(
          af: widget.af,
          vertical: vertical,
          enabled: ready && !changingLayout,
          onSelected: changeLayout,
        ),
        if (navigation.references.isNotEmpty)
          IconButton(
            tooltip: widget.af
                ? 'Boek, hoofstuk en vers'
                : 'Book, chapter and verse',
            onPressed: () => contents(references: true),
            icon: const Icon(Icons.menu_book),
          ),
        if (navigation.contents.isNotEmpty ||
            (navigation.pdf && navigation.pageCount > 0))
          IconButton(
            tooltip: widget.af ? 'Inhoudsopgawe' : 'Contents',
            onPressed: contents,
            icon: const Icon(Icons.toc),
          ),
        if (!widget.publication.conformsToReadiumPDF) ...[
          IconButton(
            tooltip: widget.af ? 'Lettergrootte' : 'Font size',
            onPressed: () {
              size = size >= 1.6 ? 1 : size + .3;
              preferences();
            },
            icon: const Icon(Icons.text_fields),
          ),
          IconButton(
            tooltip: widget.af ? 'Nagmodus' : 'Night mode',
            onPressed: () {
              dark = !dark;
              preferences();
            },
            icon: const Icon(Icons.contrast),
          ),
        ],
      ],
    ),
    body: SafeArea(
      child: failed
          ? Center(
              child: Text(
                widget.af
                    ? 'Kon nie die boek oopmaak nie. Gaan terug en probeer weer.'
                    : 'Could not open this book. Go back and try again.',
              ),
            )
          : ReadiumReaderWidget(
              publication: widget.publication,
              initialLocator: widget.initial,
              allowScreenReaderNavigation: true,
              goBackwardSemanticLabel: widget.af
                  ? 'Vorige bladsy'
                  : 'Previous page',
              goForwardSemanticLabel: widget.af
                  ? 'Volgende bladsy'
                  : 'Next page',
              loadingWidget: Center(child: KuraLoading(af: widget.af)),
            ),
    ),
    bottomNavigationBar: SafeArea(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          IconButton(
            tooltip: widget.af ? 'Vorige bladsy' : 'Previous page',
            onPressed: reader.goBackward,
            icon: Icon(vertical ? Icons.arrow_upward : Icons.arrow_back),
          ),
          if (navigation.pdf && current?.locations?.position != null)
            Flexible(
              child: Text(
                '${widget.af ? "Bladsy" : "Page"} ${current!.locations!.position}',
              ),
            )
          else if (current?.locations?.totalProgression != null)
            Text('${(current!.locations!.totalProgression! * 100).round()}%'),
          IconButton(
            tooltip: widget.af ? 'Volgende bladsy' : 'Next page',
            onPressed: reader.goForward,
            icon: Icon(vertical ? Icons.arrow_downward : Icons.arrow_forward),
          ),
        ],
      ),
    ),
  );
}

class Listening extends StatefulWidget {
  const Listening(
    this.player,
    this.save,
    this.title, {
    super.key,
    this.af = true,
    this.supplement,
    this.valid,
  });
  final String title;
  final bool af;
  final Supplement? supplement;
  final bool Function()? valid;
  final AudioPlayer player;
  final Future<void> Function(String) save;
  @override
  State<Listening> createState() => _ListeningState();
}

class _ListeningState extends State<Listening> with WidgetsBindingObserver {
  late final Timer timer;
  late final StreamSubscription<PlayerEvent> playback;
  AudioPlayer get player => widget.player;
  List<NavigationNode> get chapters =>
      widget.supplement?.chapters(player.duration) ?? const [];
  void persist() => widget.save(player.position.inMilliseconds.toString());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (player.playing) persist();
    });
    // A remote pause can update the play flag before the final position arrives.
    playback = player.playerEventStream.listen((event) {
      if (!event.playing) persist();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => persist();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer.cancel();
    playback.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        if (chapters.isNotEmpty)
          IconButton(
            tooltip: widget.af ? 'Hoofstukke' : 'Chapters',
            icon: const Icon(Icons.toc),
            onPressed: () async {
              final target = await chooseDestination(
                context,
                chapters,
                widget.af,
              );
              if (target is! AudioTarget ||
                  !mounted ||
                  widget.valid?.call() == false) {
                return;
              }
              await player.seek(target.offset);
              if (mounted && widget.valid?.call() != false) persist();
            },
          ),
      ],
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 60),
          const Icon(Icons.graphic_eq, size: 96),
          const SizedBox(height: 48),
          StreamBuilder<Duration>(
            stream: player.positionStream,
            builder: (_, snapshot) {
              final position = snapshot.data ?? player.position;
              final total = player.duration?.inMilliseconds ?? 1;
              return Column(
                children: [
                  Text(
                    '${position.toString().split('.').first} / ${player.duration.toString().split('.').first}',
                  ),
                  Slider(
                    semanticFormatterCallback: (value) {
                      final time = Duration(milliseconds: value.round())
                          .toString()
                          .split('.')
                          .first;
                      return widget.af
                          ? 'Speelposisie: $time'
                          : 'Playback position: $time';
                    },
                    max: total.toDouble(),
                    value: position.inMilliseconds.clamp(0, total).toDouble(),
                    onChanged: (value) =>
                        player.seek(Duration(milliseconds: value.round())),
                    onChangeEnd: (value) =>
                        widget.save(value.round().toString()),
                  ),
                ],
              );
            },
          ),
          Center(
            child: StreamBuilder<bool>(
              stream: player.playingStream,
              builder: (_, snapshot) => IconButton.filled(
                iconSize: 48,
                tooltip: player.playing
                    ? (widget.af ? 'Pouseer' : 'Pause')
                    : (widget.af ? 'Speel af' : 'Play'),
                onPressed: player.playing ? player.pause : player.play,
                icon: Icon(player.playing ? Icons.pause : Icons.play_arrow),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            children: [
              for (final speed in [1.0, 1.25, 1.5, 2.0])
                ChoiceChip(
                  label: Text(
                    '$speed×',
                    semanticsLabel: widget.af
                        ? 'Speelspoed: ${speed.toString().replaceAll(".", ",")} keer'
                        : 'Playback speed: $speed times',
                  ),
                  selected: player.speed == speed,
                  onSelected: (_) async {
                    await player.setSpeed(speed);
                    if (mounted) setState(() {});
                  },
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
