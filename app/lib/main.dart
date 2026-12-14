import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account.dart';
import 'downloads.dart';
import 'reader_api.dart';
import 'session.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'za.co.kura.reader_lab.audio',
    androidNotificationChannelName: 'Kura',
    androidNotificationOngoing: true,
  );
  runApp(const Reader());
}

class Reader extends StatefulWidget {
  const Reader({super.key});
  @override
  State<Reader> createState() => _ReaderState();
}

class _ReaderState extends State<Reader> {
  Account? account;
  ReaderSession? session;
  bool failed = false;
  bool af = false;
  StreamSubscription<String>? links;
  AppLifecycleListener? lifecycle;
  Timer? clock;

  @override
  void initState() {
    super.initState();
    af = WidgetsBinding.instance.platformDispatcher.locale.languageCode == 'af';
    open();
  }

  Future<void> open() async {
    setState(() => failed = false);
    try {
      final dir = await getApplicationSupportDirectory();
      final library = await Directory('${dir.path}/KuraLibrary')
          .create(recursive: true);
      final db = await openDatabase('${library.path}/kura.sqlite');
      final model = Account(
        ReaderApi(
          Uri.parse(
            const String.fromEnvironment(
              'KURA_API',
              defaultValue: 'https://api.invalid',
            ),
          ),
        ),
        db,
        const FlutterSecureStorage(
          iOptions: IOSOptions(
            accessibility: KeychainAccessibility.unlocked_this_device,
          ),
        ),
        const String.fromEnvironment('KURA_OFFLINE_PUBLIC_KEY'),
        () => DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      final downloads = Downloads(model, library);
      await downloads.init();
      await model.restore();
      downloads.reconcile();
      session = ReaderSession(downloads);
      if (!mounted) return;
      links = AppLinks().stringLinkStream.listen(
        model.callback,
        onError: (_) => model.cancel(failed: true),
      );
      lifecycle = AppLifecycleListener(
        onResume: model.refresh,
        onPause: model.checkTime,
      );
      clock = Timer.periodic(
        const Duration(minutes: 1),
        (_) => model.checkTime(),
      );
      setState(() => account = model);
      WidgetsBinding.instance.addPostFrameCallback((_) => model.refresh());
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    clock?.cancel();
    links?.cancel();
    lifecycle?.dispose();
    session?.dispose();
    session?.downloads.dispose();
    account?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff15584e)),
      scaffoldBackgroundColor: const Color(0xfffaf8f1),
    ),
    home: Scaffold(
      appBar: AppBar(
        title: const Text('Kura'),
        actions: [
          TextButton(
            onPressed: () => setState(() => af = !af),
            child: Text(af ? 'English' : 'Afrikaans'),
          ),
        ],
      ),
      body: SafeArea(
        child: account != null
            ? Shelf(account!, af, session: session)
            : Center(
                child: failed
                    ? FilledButton(
                        onPressed: open,
                        child: Text(af ? 'Probeer weer' : 'Try again'),
                      )
                    : const CircularProgressIndicator(),
              ),
      ),
    ),
  );
}

class Shelf extends StatelessWidget {
  final Account model;
  final bool af;
  final ReaderSession? session;
  const Shelf(this.model, this.af, {super.key, this.session});
  String t(String en, String alternate) => af ? alternate : en;

  String get message => switch (model.status) {
    Status.ready =>
      model.phase == Phase.signingIn
          ? t('Complete sign-in in your browser.', 'Meld in jou blaaier aan.')
          : model.account == null
          ? t('Sign in to see your books.', 'Meld aan om jou boeke te sien.')
          : '',
    Status.syncing => t('Updating library…', 'Biblioteek word bygewerk…'),
    Status.current => t('Up to date', 'Op datum'),
    Status.offline =>
      model.authorized
          ? t(
              'Update failed. Showing saved books.',
              'Kon nie bywerk nie. Hier is jou gestoorde boeke.',
            )
          : t(
              'Could not update. Try again online.',
              'Kon nie bywerk nie. Probeer weer aanlyn.',
            ),
    Status.expired =>
      model.onlineSession
          ? t(
              'Refresh online to unlock your books.',
              'Werk aanlyn by om jou boeke te ontsluit.',
            )
          : t(
              'Sign in again to update your library.',
              'Meld weer aan om jou biblioteek by te werk.',
            ),
    Status.denied => t(
      'Access denied. Sign in again.',
      'Toegang geweier. Meld weer aan.',
    ),
    Status.failed => t(
      'Could not verify. Try again.',
      'Kon nie bevestig nie. Probeer weer.',
    ),
    Status.clock => t(
      'Check your device clock and refresh.',
      'Gaan jou toestel se tyd na en werk weer by.',
    ),
    Status.clearing => t(
      'Clearing local access…',
      'Plaaslike toegang word verwyder…',
    ),
    Status.cleanupRequired => t(
      'Sign-out incomplete. Check device storage and retry before closing the app.',
      'Afmelding is onvolledig. Gaan jou toestel se berging na en probeer weer voor jy die toepassing sluit.',
    ),
    Status.storage => t(
      'Check device storage and retry.',
      'Gaan jou toestel se berging na en probeer weer.',
    ),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([model, session?.downloads]),
    builder: (context, _) {
      final signingIn = model.phase == Phase.signingIn;
      final books = model.books;
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Semantics(
            header: true,
            child: Text(
              t('My library', 'My biblioteek'),
              style: Theme.of(context).textTheme.headlineMedium,
            ),
          ),
          const SizedBox(height: 16),
          Semantics(liveRegion: true, child: Text(message)),
          const SizedBox(height: 20),
          if (model.status == Status.cleanupRequired)
            FilledButton(
              onPressed: model.logout,
              child: Text(t('Retry sign-out', 'Probeer weer afmeld')),
            )
          else if (model.status == Status.clearing)
            const LinearProgressIndicator()
          else if (signingIn)
            OutlinedButton(
              onPressed: model.cancel,
              child: Text(t('Cancel', 'Kanselleer')),
            )
          else
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                if (!model.onlineSession)
                  FilledButton(
                    onPressed: () => model.start(
                      (url) =>
                          launchUrl(url, mode: LaunchMode.externalApplication),
                    ),
                    child: Text(t('Sign in', 'Meld aan')),
                  )
                else
                  FilledButton(
                    onPressed: model.status == Status.syncing
                        ? null
                        : model.refresh,
                    child: Text(t('Refresh', 'Werk by')),
                  ),
                if (model.account != null)
                  OutlinedButton(
                    onPressed: model.logout,
                    child: Text(t('Sign out', 'Meld af')),
                  ),
              ],
            ),
          const SizedBox(height: 24),
          if (model.authorized && books.isEmpty)
            Text(t('Your library is empty.', 'Jou biblioteek is leeg.')),
          if (model.phase == Phase.locked && model.account != null)
            Text(t('Downloads locked', 'Aflaaie gesluit')),
          if (session?.downloads.storageError == true)
            Text(
              t(
                'Check storage space and retry.',
                'Gaan bergingspasie na en probeer weer.',
              ),
            ),
          for (final book in books) ...[
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(book['title']),
              subtitle: Text(
                (book['scopes'] as List)
                    .map((s) {
                      final format = s['format'].toString().toUpperCase();
                      return s['file'] == null
                          ? '$format ${t("(unavailable)", "(nie beskikbaar nie)")}'
                          : format;
                    })
                    .join(', '),
              ),
            ),
            if (session != null)
              for (final scope in book['scopes'] as List)
                if (scope['file'] != null)
                  actions(
                    context,
                    PublicationFile(model.enrollment!, scope),
                    book['title'],
                  ),
          ],
        ],
      );
    },
  );

  Widget actions(BuildContext context, PublicationFile file, String title) {
    final downloads = session!.downloads;
    final job = downloads.jobs[file.key];
    final stage = job?.stage;
    final audio = file.format == 'mp3';
    final format = file.format.toUpperCase();
    Widget button(String label, VoidCallback? callback) =>
        TextButton(onPressed: callback, child: Text('$label $format'));
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (stage == Stage.ready)
          button(
            audio ? t('Listen', 'Luister') : t('Read', 'Lees'),
            () => session!.open(context, file, title, af),
          )
        else if (stage == Stage.queued || stage == Stage.downloading) ...[
          Text('${job!.bytes * 100 ~/ file.size}%'),
          button(t('Pause', 'Pouse'), () => downloads.pause(file.key)),
        ] else if (stage == Stage.verifying)
          Text(t('Verifying…', 'Word nagegaan…'))
        else if (stage == Stage.locked)
          Text(t('Locked', 'Gesluit'))
        else if (stage != Stage.removed) ...[
          if (stage == Stage.failed)
            Text(t('Download failed.', 'Aflaai het misluk.')),
          button(
            job == null ? t('Download', 'Laai af') : t('Retry', 'Probeer weer'),
            model.onlineSession ? () => downloads.start(file) : null,
          ),
        ],
        if (job != null)
          button(
            t('Remove download', 'Verwyder aflaai'),
            () => downloads.remove(file.key),
          ),
      ],
    );
  }
}
