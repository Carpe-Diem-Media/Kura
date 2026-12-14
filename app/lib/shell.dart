import 'package:material_ui/material_ui.dart';

import 'account.dart';
import 'branding.dart';
import 'downloads.dart';
import 'catalogue.dart';
import 'session.dart';

class LibraryShell extends StatefulWidget {
  const LibraryShell({
    super.key,
    required this.account,
    required this.session,
    required this.af,
    required this.setLanguage,
  });
  final Account account;
  final ReaderSession session;
  final bool af;
  final ValueChanged<bool> setLanguage;

  @override
  State<LibraryShell> createState() => _LibraryShellState();
}

class _LibraryShellState extends State<LibraryShell> {
  int destination = 0;
  int filter = 0;
  String query = '';
  String t(String en, String af) => widget.af ? af : en;
  Downloads get downloads => widget.session.downloads;
  AccountControls get controls => AccountControls(widget.account, widget.af);

  List<({Json book, PublicationFile file})> get editions => [
    for (final book in widget.account.books)
      for (final scope in book['scopes'] as List)
        if (scope['file'] != null)
          (
            book: book,
            file: PublicationFile(widget.account.enrollment!, scope),
          ),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.account, downloads]),
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const KuraLogo()),
      body: SafeArea(
        child: switch (destination) {
          0 => home(),
          1 => library(),
          2 => downloadList(),
          _ => profile(),
        },
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: destination,
        onDestinationSelected: (value) => setState(() {
          destination = value;
          if (value != 1) {
            query = '';
            filter = 0;
          }
        }),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home),
            label: t('Home', 'Tuis'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.library_books_outlined),
            selectedIcon: const Icon(Icons.library_books),
            label: t('Library', 'Biblioteek'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.download_outlined),
            selectedIcon: const Icon(Icons.download),
            label: t('Downloads', 'Aflaaie'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.person_outline),
            selectedIcon: const Icon(Icons.person),
            label: t('Profile', 'Profiel'),
          ),
        ],
      ),
    ),
  );

  Widget heading(String title) => Semantics(
    header: true,
    child: Text(title, style: Theme.of(context).textTheme.headlineMedium),
  );
  Widget page(List<Widget> children) =>
      ListView(padding: const EdgeInsets.all(24), children: children);

  Widget home() {
    final offline = downloads.files
        .where((file) => downloads.jobs[file.key]?.stage == Stage.ready)
        .length;
    final recent =
        editions
            .where(
              (e) =>
                  downloads.activity.containsKey(e.file.key) &&
                  downloads.jobs[e.file.key]?.stage == Stage.ready,
            )
            .toList()
          ..sort(
            (a, b) => downloads.activity[b.file.key]!.compareTo(
              downloads.activity[a.file.key]!,
            ),
          );
    return page([
      heading(t('Home', 'Tuis')),
      const SizedBox(height: 12),
      Semantics(liveRegion: true, child: Text(controls.message)),
      const SizedBox(height: 24),
      if (widget.account.authorized)
        Text(t('$offline available offline', '$offline vanlyn beskikbaar')),
      if (!widget.account.authorized) ...[
        Text(
          t(
            'Sign in or refresh to see your library.',
            'Meld aan of werk by om jou biblioteek te sien.',
          ),
        ),
        TextButton(
          onPressed: () => setState(() => destination = 3),
          child: Text(t('Go to profile', 'Gaan na profiel')),
        ),
      ] else if (recent.isEmpty) ...[
        Text(
          t(
            'Your reading and listening will appear here.',
            'Jou lees en luister sal hier verskyn.',
          ),
        ),
        TextButton(
          onPressed: () => setState(() => destination = 1),
          child: Text(t('Browse library', 'Blaai deur biblioteek')),
        ),
      ] else ...[
        Text(
          t('Continue', 'Gaan voort'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        editionTile(recent.first.book, recent.first.file),
        if (recent.length > 1) ...[
          const SizedBox(height: 20),
          Text(
            t('Recent', 'Onlangs'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          for (final item in recent.skip(1).take(5))
            editionTile(item.book, item.file),
        ],
      ],
    ]);
  }

  Widget library() {
    final books = widget.account.books.where((book) {
      final search = '${book['title']} ${book['author'] ?? ''}'.toLowerCase();
      final scopes = book['scopes'] as List;
      final matchesFilter = switch (filter) {
        1 => scopes.any((s) => s['format'] == 'epub' || s['format'] == 'pdf'),
        2 => scopes.any((s) => s['format'] == 'mp3'),
        3 => scopes.any(
          (s) =>
              s['file'] != null &&
              downloads
                      .jobs[PublicationFile(widget.account.enrollment!, s).key]
                      ?.stage ==
                  Stage.ready,
        ),
        _ => true,
      };
      return search.contains(query.toLowerCase()) && matchesFilter;
    }).toList();
    return page([
      heading(t('Library', 'Biblioteek')),
      const SizedBox(height: 16),
      TextField(
        decoration: InputDecoration(
          labelText: t('Search title or author', 'Soek titel of outeur'),
          prefixIcon: const Icon(Icons.search),
          border: const OutlineInputBorder(),
        ),
        onChanged: (value) => setState(() => query = value),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        children: [
          for (final (i, label) in [
            t('All', 'Almal'),
            t('E-books', 'E-boeke'),
            t('Audiobooks', 'Oudioboeke'),
            t('Downloaded', 'Afgelaai'),
          ].indexed)
            ChoiceChip(
              label: Text(label),
              selected: filter == i,
              onSelected: (_) => setState(() => filter = i),
            ),
        ],
      ),
      const SizedBox(height: 16),
      if (books.isEmpty &&
          widget.account.authorized &&
          query.isEmpty &&
          filter == 0)
        Text(
          t(
            'Missing a book? Refresh your library in Profile or contact Voelgoed support through its official website.',
            'Ontbreek ’n boek? Werk jou biblioteek by onder Profiel of kontak Voelgoed-ondersteuning deur die amptelike webwerf.',
          ),
        ),
      if (books.isEmpty)
        Text(
          widget.account.authorized
              ? t('No books found.', 'Geen boeke gevind nie.')
              : controls.message,
        ),
      for (final book in books)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: cover(book),
          title: Text(book['title']),
          subtitle: Text(
            [
              if (book['author'] != null) book['author'],
              (book['scopes'] as List)
                  .map((s) => s['format'].toString().toUpperCase())
                  .join(', '),
            ].join(' · '),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showDetails(book),
        ),
    ]);
  }

  Widget cover(Json book) {
    final fallback = Container(
      width: 48,
      height: 64,
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: const Icon(Icons.book_outlined),
    );
    final raw = book['cover_url'];
    final uri = raw is String ? Uri.tryParse(raw) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.origin != const String.fromEnvironment('KURA_COVER_ORIGIN') ||
        uri.hasQuery ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return fallback;
    }
    return Image.network(
      uri.toString(),
      width: 48,
      height: 64,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => fallback,
    );
  }

  void showDetails(Json book) {
    final id = book['id'];
    final enrollment = widget.account.enrollment;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(t('Book details', 'Boekbesonderhede'))),
          body: SafeArea(
            child: ListenableBuilder(
              listenable: Listenable.merge([widget.account, downloads]),
              builder: (context, _) {
                final matches = widget.account.books.where(
                  (item) => item['id'] == id,
                );
                if (!widget.account.authorized ||
                    widget.account.enrollment != enrollment ||
                    matches.isEmpty) {
                  return Center(
                    child: Text(t('Access locked', 'Toegang gesluit')),
                  );
                }
                final book = matches.first;
                return ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    cover(book),
                    const SizedBox(height: 16),
                    heading(book['title']),
                    if (book['author'] != null) Text(book['author']),
                    if (book['description'] != null) ...[
                      const SizedBox(height: 16),
                      Text(book['description']),
                    ],
                    const SizedBox(height: 24),
                    Text(
                      t('Your formats', 'Jou formate'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    for (final scope in book['scopes'] as List)
                      if (scope['file'] == null)
                        ListTile(
                          title: Text(scope['format'].toString().toUpperCase()),
                          subtitle: Text(
                            t('Unavailable', 'Nie beskikbaar nie'),
                          ),
                        )
                      else
                        Builder(
                          builder: (context) {
                            final file = PublicationFile(
                              widget.account.enrollment!,
                              scope,
                            );
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(file.format.toUpperCase()),
                                actions(context, file, book['title']),
                              ],
                            );
                          },
                        ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget editionTile(Json book, PublicationFile file) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: cover(book),
    title: Text(book['title']),
    subtitle: Text(
      '${book['author'] ?? ''} ${file.format.toUpperCase()}'.trim(),
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => widget.session.open(context, file, book['title'], widget.af),
  );

  Widget downloadList() {
    final keys = downloads.ownedKeys
        .where(
          (key) =>
              downloads.jobs[key] != null &&
              downloads.jobs[key]!.stage != Stage.removed,
        )
        .toList();
    final known = {for (final item in editions) item.file.key: item};
    return page([
      heading(t('Downloads', 'Aflaaie')),
      const SizedBox(height: 12),
      Text(
        '${t("Storage used", "Berging gebruik")} · ${size(keys.fold<int>(0, (total, key) => total + downloads.jobs[key]!.bytes))}',
      ),
      if (!widget.account.authorized || !widget.account.onlineSession)
        Text(controls.message),
      if (downloads.storageError)
        Text(
          t(
            'Check storage space and retry.',
            'Gaan bergingspasie na en probeer weer.',
          ),
        ),
      if (keys.isEmpty) Text(t('No downloads yet.', 'Nog geen aflaaie nie.')),
      for (final key in keys) ...[
        const Divider(),
        Builder(
          builder: (context) {
            final job = downloads.jobs[key]!;
            final item = known[key];
            final title =
                item?.book['title'] ?? t('Locked download', 'Geslote aflaai');
            final state = switch (job.stage) {
              Stage.queued => t('Queued', 'In tou'),
              Stage.downloading => t('Downloading', 'Laai af'),
              Stage.paused => t('Paused', 'Onderbreek'),
              Stage.failed => t('Failed', 'Misluk'),
              Stage.verifying => t('Verifying', 'Word nagegaan'),
              Stage.ready => t('Ready', 'Gereed'),
              Stage.locked => t('Locked', 'Gesluit'),
              Stage.removed => t('Removing', 'Word verwyder'),
            };
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(title),
                  subtitle: Text(
                    '${key.split('.').last.toUpperCase()} · $state · ${size(job.bytes)}${item == null ? '' : ' / ${size(item.file.size)}'}',
                  ),
                ),
                if (item != null &&
                    [Stage.queued, Stage.downloading].contains(job.stage))
                  LinearProgressIndicator(
                    value: (job.bytes / item.file.size).clamp(0.0, 1.0),
                    semanticsLabel: t('Download progress', 'Aflaaivordering'),
                  ),
                if (job.stage == Stage.failed)
                  Text(
                    t(
                      'Reconnect or free up space, then retry.',
                      'Koppel weer of maak ruimte beskikbaar en probeer weer.',
                    ),
                  ),
                if (item != null)
                  actions(context, item.file, title)
                else
                  TextButton(
                    onPressed: () => downloads.remove(key),
                    child: Text(t('Remove download', 'Verwyder aflaai')),
                  ),
              ],
            );
          },
        ),
      ],
    ]);
  }

  String size(int bytes) => bytes < 1024 * 1024
      ? '${(bytes / 1024).toStringAsFixed(1)} KB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  Widget profile() => page([
    heading(t('Profile', 'Profiel')),
    const SizedBox(height: 16),
    if (widget.account.account != null)
      Text('${t('Account', 'Rekening')}: ${widget.account.account}'),
    controls,
    const SizedBox(height: 24),
    Text(t('Language', 'Taal'), style: Theme.of(context).textTheme.titleLarge),
    RadioGroup<bool>(
      groupValue: widget.af,
      onChanged: (value) {
        if (value != null) widget.setLanguage(value);
      },
      child: Column(
        children: [
          const RadioListTile<bool>(value: false, title: Text('English')),
          const RadioListTile<bool>(value: true, title: Text('Afrikaans')),
        ],
      ),
    ),
    const SizedBox(height: 16),
    Text(
      t('Support and privacy', 'Ondersteuning en privaatheid'),
      style: Theme.of(context).textTheme.titleLarge,
    ),
    Text(
      t(
        'Signing out clears local downloads and reading or listening positions from this device.',
        'Afmelding verwyder plaaslike aflaaie en lees- of luisterposisies van hierdie toestel.',
      ),
    ),
    Text(
      t(
        'For support or privacy enquiries, contact Voelgoed through its official website.',
        'Kontak Voelgoed deur die amptelike webwerf vir ondersteuning of privaatheidsnavrae.',
      ),
    ),
  ]);
  Widget actions(BuildContext context, PublicationFile file, String title) {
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
            () => widget.session.open(context, file, title, widget.af),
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
            widget.account.onlineSession ? () => downloads.start(file) : null,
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

class AccountControls extends StatelessWidget {
  final Account model;
  final bool af;
  const AccountControls(this.model, this.af, {super.key});
  String t(String en, String alternate) => af ? alternate : en;

  String get message => switch (model.status) {
    Status.ready =>
      model.phase == Phase.signingIn
          ? t('Enter your email code.', 'Voer jou e-poskode in.')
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
    listenable: model,
    builder: (context, _) {
      final signingIn = model.phase == Phase.signingIn;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: true, child: Text(message)),
          const SizedBox(height: 20),
          if (model.status == Status.cleanupRequired)
            FilledButton(
              onPressed: model.logout,
              child: Text(t('Retry sign-out', 'Probeer weer afmeld')),
            )
          else if (model.status == Status.clearing)
            Center(child: KuraLoading(af: af, size: 48))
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
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OtpPage(model, af),
                      ),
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
                if (model.onlineSession)
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OtpPage(model, af, change: true),
                      ),
                    ),
                    child: Text(t('Change email', 'Verander e-pos')),
                  ),
                if (model.account != null)
                  OutlinedButton(
                    onPressed: model.logout,
                    child: Text(t('Sign out', 'Meld af')),
                  ),
              ],
            ),
        ],
      );
    },
  );
}

class OtpPage extends StatefulWidget {
  const OtpPage(this.model, this.af, {super.key, this.change = false});
  final Account model;
  final bool af;
  final bool change;
  @override
  State<OtpPage> createState() => _OtpPageState();
}

class _OtpPageState extends State<OtpPage> {
  final email = TextEditingController();
  final otp = TextEditingController();
  final oldOtp = TextEditingController();
  final claim = TextEditingController();
  bool recover = false;
  String t(String en, String af) => widget.af ? af : en;
  @override
  void dispose() {
    if (widget.model.phase == Phase.signingIn) widget.model.cancel();
    email.dispose();
    otp.dispose();
    oldOtp.dispose();
    claim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.model,
    builder: (context, _) {
      final model = widget.model;
      final sent = model.codeSent;
      final validEmail = email.text.trim().contains('@');
      final validCode = RegExp(r'^\d{6}$').hasMatch(otp.text);
      final validOld = RegExp(r'^\d{6}$').hasMatch(oldOtp.text);
      final validClaim =
          claim.text.isEmpty ||
          RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(claim.text);
      return Scaffold(
        appBar: AppBar(
          title: Text(
            widget.change
                ? t('Change email', 'Verander e-pos')
                : t('Sign in', 'Meld aan'),
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                widget.change
                    ? t(
                        'We will send a code to your current and new email addresses.',
                        'Ons stuur ’n kode na jou huidige en nuwe e-posadresse.',
                      )
                    : t(
                        'We will email you a six-digit code. It expires after five minutes.',
                        'Ons e-pos vir jou ’n sessyferkode. Dit verval ná vyf minute.',
                      ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: email,
                enabled: !sent && !model.authBusy,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                decoration: InputDecoration(
                  labelText: widget.change
                      ? t('New email address', 'Nuwe e-posadres')
                      : t('Email address', 'E-posadres'),
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
              if (!widget.change) ...[
                const SizedBox(height: 16),
                Text(
                  t(
                    'Already bought books? Get a one-time code from your store account for this email. Paste it here within 90 seconds.',
                    'Het jy reeds boeke gekoop? Kry ’n eenmalige kode vir dié e-posadres in jou winkelrekening. Plak dit binne 90 sekondes hier.',
                  ),
                ),
                TextField(
                  controller: claim,
                  autocorrect: false,
                  enableSuggestions: false,
                  enabled: !model.authBusy,
                  decoration: InputDecoration(
                    labelText: t(
                      'Store claim (optional)',
                      'Winkelkode (opsioneel)',
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                CheckboxListTile(
                  value: recover,
                  onChanged: model.authBusy
                      ? null
                      : (v) => setState(() => recover = v ?? false),
                  title: Text(
                    t('Sign out other sessions', 'Meld ander sessies af'),
                  ),
                ),
              ],
              if (sent) ...[
                const SizedBox(height: 16),
                if (widget.change)
                  TextField(
                    controller: oldOtp,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    decoration: InputDecoration(
                      labelText: t(
                        'Code sent to current email',
                        'Kode na huidige e-pos gestuur',
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                TextField(
                  controller: otp,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  decoration: InputDecoration(
                    labelText: widget.change
                        ? t(
                            'Code sent to new email',
                            'Kode na nuwe e-pos gestuur',
                          )
                        : t('Six-digit code', 'Sessyferkode'),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ],
              if (model.authBusy)
                Center(child: KuraLoading(af: widget.af, size: 48)),
              if (model.status == Status.failed)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    t(
                      'Check your connection and use the latest code. After three sends, wait 15 minutes. Contact support if accounts conflict.',
                      'Kontroleer jou verbinding en gebruik die nuutste kode. Wag 15 minute ná drie versoeke. Kontak ondersteuning as rekeninge bots.',
                    ),
                  ),
                ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed:
                    model.authBusy ||
                        !validEmail ||
                        !validClaim ||
                        (sent && (!validCode || (widget.change && !validOld)))
                    ? null
                    : () async {
                        if (!sent) {
                          await model.requestCode(
                            email.text,
                            change: widget.change,
                          );
                        } else {
                          await model.verifyCode(
                            email.text,
                            otp.text,
                            oldOtp: oldOtp.text,
                            storeClaim: claim.text,
                            recover: recover,
                          );
                        }
                        if (context.mounted &&
                            sent &&
                            model.phase != Phase.signingIn) {
                          Navigator.of(context).pop();
                        }
                      },
                child: Text(
                  sent
                      ? t('Verify code', 'Bevestig kode')
                      : t('Send code', 'Stuur kode'),
                ),
              ),
              if (sent)
                TextButton(
                  onPressed: model.authBusy
                      ? null
                      : () => model.requestCode(
                          email.text,
                          change: widget.change,
                        ),
                  child: Text(t('Send another code', 'Stuur nog ’n kode')),
                ),
            ],
          ),
        ),
      );
    },
  );
}
