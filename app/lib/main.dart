import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'account.dart';
import 'branding.dart';
import 'downloads.dart';
import 'reader_api.dart';
import 'session.dart';
import 'shell.dart';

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
  final messenger = GlobalKey<ScaffoldMessengerState>();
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
      await db.execute(
        'CREATE TABLE IF NOT EXISTS preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
      );
      final language = await db.query(
        'preferences',
        where: 'key = ?',
        whereArgs: ['language'],
      );
      if (language.isNotEmpty) af = language.single['value'] == 'af';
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
    scaffoldMessengerKey: messenger,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff15584e)),
      scaffoldBackgroundColor: const Color(0xfffaf8f1),
    ),
    home: account != null && session != null
        ? LibraryShell(
            account: account!,
            session: session!,
            af: af,
            setLanguage: (value) async {
              try {
                await account!.db.insert('preferences', {
                  'key': 'language',
                  'value': value ? 'af' : 'en',
                }, conflictAlgorithm: ConflictAlgorithm.replace);
                if (mounted) setState(() => af = value);
              } catch (_) {
                if (mounted) {
                  messenger.currentState?.showSnackBar(
                    SnackBar(
                      content: Text(
                        af
                            ? 'Kon nie taal stoor nie.'
                            : 'Could not save language.',
                      ),
                    ),
                  );
                }
              }
            },
          )
        : Scaffold(
            body: SafeArea(
              child: Center(
                child: failed
                    ? FilledButton(
                        onPressed: open,
                        child: Text(af ? 'Probeer weer' : 'Try again'),
                      )
                    : KuraLoading(af: af, opening: true, size: 180),
              ),
            ),
          ),
  );
}
