import 'package:material_ui/material_ui.dart';

import 'account.dart';
import 'branding.dart';
import 'theme.dart';
import 'cover.dart';

import 'package:flutter_svg/flutter_svg.dart';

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
  Widget page(List<Widget> children) => ListView(
    key: ValueKey(destination),
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
    children: children,
  );

  void openLibrary(int index) => setState(() {
    destination = 1;
    query = '';
    filter = index;
  });

  Widget section(String title) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 10),
    child: Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleLarge),
    ),
  );

  Widget resume(Json book, PublicationFile file) {
    final audio = file.format == 'mp3';
    final color = audio ? ink : violet;
    final accent = audio ? turquoise : gold;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () =>
              widget.session.open(context, file, book['title'], widget.af),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                cover(book, width: 88),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        audio
                            ? t('Continue listening', 'Luister verder')
                            : t('Continue reading', 'Lees verder'),
                        style: TextStyle(
                          color: audio
                              ? const Color(0xff83eeeb)
                              : const Color(0xffffd58a),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        book['title'],
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 21,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (book['author'] != null)
                        Text(
                          book['author'],
                          style: const TextStyle(color: Colors.white),
                        ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 17,
                            backgroundColor: accent,
                            child: Icon(
                              audio ? Icons.play_arrow : Icons.menu_book,
                              size: 20,
                              color: ink,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              file.format.toUpperCase(),
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget home() {
    final offline = downloads.files
        .where((file) => downloads.jobs[file.key]?.stage == Stage.ready)
        .length;
    final recent =
        editions
            .where((e) => downloads.activity.containsKey(e.file.key))
            .toList()
          ..sort(
            (a, b) => downloads.activity[b.file.key]!.compareTo(
              downloads.activity[a.file.key]!,
            ),
          );
    final ready = recent.where(
      (e) => downloads.jobs[e.file.key]?.stage == Stage.ready,
    );
    final featured = [
      for (final audio in [false, true])
        ...ready.where((e) => (e.file.format == 'mp3') == audio).take(1),
    ];
    final history = recent.where((e) => !featured.contains(e)).take(5);
    return page([
      heading(t('Welcome to Kura', 'Welkom by Kura')),
      if (controls.message.isNotEmpty &&
          widget.account.status != Status.current)
        Semantics(liveRegion: true, child: Text(controls.message)),
      if (!widget.account.authorized) ...[
        const SizedBox(height: 24),
        SvgPicture.asset(
          'assets/brand/kura-logo-stacked.svg',
          height: 128,
          excludeFromSemantics: true,
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: () => setState(() => destination = 2),
          child: Text(t('Go to profile', 'Gaan na profiel')),
        ),
      ] else ...[
        if (featured.isEmpty) ...[
          section(
            widget.account.books.isEmpty
                ? t('Your library is empty', 'Jou biblioteek is leeg')
                : t('Find your next book', 'Kies jou volgende boek'),
          ),
          Text(
            widget.account.books.isEmpty
                ? t(
                    'Refresh your library in Profile or check your store claim.',
                    'Werk jou biblioteek in Profiel by of kontroleer jou winkeleis.',
                  )
                : t(
                    'Open a book to pick up here next time.',
                    'Maak ’n boek oop om volgende keer hier voort te gaan.',
                  ),
          ),
          TextButton(
            onPressed: () => openLibrary(0),
            child: Text(t('Browse library', 'Blaai deur biblioteek')),
          ),
        ],
        for (final e in featured) resume(e.book, e.file),
        const SizedBox(height: 16),
        ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          tileColor: const Color(0xffdef6f4),
          leading: const Icon(Icons.offline_pin_outlined, color: ink),
          title: Text(t('Available offline', 'Vanlyn beskikbaar')),
          trailing: Text(
            '$offline  ›',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          onTap: () => openLibrary(3),
        ),
        if (history.isNotEmpty) ...[
          section(t('Recently opened', 'Onlangs oopgemaak')),
          for (final item in history) editionTile(item.book, item.file),
        ],
      ],
    ]);
  }

  String stageLabel(Stage stage) => switch (stage) {
    Stage.queued => t('Queued', 'In tou'),
    Stage.downloading => t(
      'Preparing for offline use',
      'Berei voor vir vanlyn gebruik',
    ),
    Stage.paused => t('Paused', 'Onderbreek'),
    Stage.failed => t('Failed', 'Misluk'),
    Stage.verifying => t('Verifying', 'Word nagegaan'),
    Stage.ready => t('Available offline', 'Vanlyn beskikbaar'),
    Stage.locked => t('Locked', 'Gesluit'),
    Stage.removed => t('Removing', 'Word verwyder'),
  };

  String formatLabel(Json scope) {
    final format = scope['format'].toString().toUpperCase();
    if (scope['file'] == null) return format;
    final key = PublicationFile(widget.account.enrollment!, scope).key;
    final stage = downloads.jobs[key]?.stage;
    return stage == null || stage == Stage.removed
        ? format
        : '$format · ${stageLabel(stage)}';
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
      storageLink(),
      if (widget.account.authorized &&
          [
            Status.offline,
            Status.accessRemoved,
          ].contains(widget.account.status))
        Text(controls.message),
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
            t('Available offline', 'Vanlyn beskikbaar'),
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
          leading: cover(book, width: 38),
          title: Text(book['title']),
          subtitle: Text(
            [
              if (book['author'] != null) book['author'],
              (book['scopes'] as List).map((s) => formatLabel(s)).join(', '),
            ].join(' · '),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showDetails(book),
        ),
    ]);
  }

  Widget cover(Json book, {double width = 48}) {
    final height = width * 1.45;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: PublicationCover(
        url: book['cover_url'] is String ? book['cover_url'] : null,
        width: width,
        height: height,
        fallback: Container(
          width: width,
          height: height,
          color: const Color(0xffffe4ee),
          alignment: Alignment.center,
          child: SvgPicture.asset(
            'assets/brand/kura-symbol.svg',
            width: width * .62,
            excludeFromSemantics: true,
          ),
        ),
      ),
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
                    Center(child: cover(book, width: 132)),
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
                    removalNote(),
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
    leading: cover(book, width: 38),
    title: Text(book['title']),
    subtitle: Text(
      '${book['author'] ?? ''} ${file.format.toUpperCase()}'.trim(),
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => showDetails(book),
  );

  Widget storageLink() {
    final pending = downloads.ownedKeys
        .where(
          (key) => ![
            Stage.ready,
            Stage.removed,
          ].contains(downloads.jobs[key]?.stage),
        )
        .length;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SvgPicture.asset(
        'assets/brand/kura-app-badge.svg',
        width: 32,
        height: 32,
        excludeFromSemantics: true,
      ),
      title: Text(t('Kura storage', 'Kura-berging')),
      subtitle: pending == 0
          ? null
          : Text(
              t(
                '$pending unfinished or locked',
                '$pending onvoltooid of gesluit',
              ),
            ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(t('Kura storage', 'Kura-berging'))),
            body: SafeArea(
              child: ListenableBuilder(
                listenable: Listenable.merge([widget.account, downloads]),
                builder: (_, _) => downloadList(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget downloadList() {
    final keys = downloads.ownedKeys
        .where(
          (key) =>
              downloads.jobs[key] != null &&
              downloads.jobs[key]!.stage != Stage.removed,
        )
        .toList();
    // Keep interrupted copies above the ready collection.
    final active = keys.where(
      (key) => downloads.jobs[key]!.stage != Stage.ready,
    );
    final ready = keys.where(
      (key) => downloads.jobs[key]!.stage == Stage.ready,
    );
    final known = {for (final item in editions) item.file.key: item};
    return page([
      removalNote(),
      const SizedBox(height: 12),
      Text(
        '${t("Storage used", "Berging gebruik")} · ${size(keys.fold<int>(0, (total, key) => total + downloads.jobs[key]!.bytes))}',
      ),
      if (!widget.account.authorized || !widget.account.onlineSession)
        Text(controls.message),
      if (downloads.storageError)
        Text(
          t(
            'Check storage space and try again.',
            'Gaan bergingspasie na en probeer weer.',
          ),
        ),
      if (keys.isEmpty)
        Text(t('No offline copies yet.', 'Nog geen vanlyn kopieë nie.')),
      for (final key in active.followedBy(ready)) ...[
        const Divider(),
        Builder(
          builder: (context) {
            final job = downloads.jobs[key]!;
            final item = known[key];
            final title =
                item?.book['title'] ?? t('Locked copy', 'Geslote kopie');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(title),
                  subtitle: Text(
                    '${key.split('.').last.toUpperCase()} · ${stageLabel(job.stage)} · ${size(job.bytes)}${item == null ? '' : ' / ${size(item.file.size)}'}',
                  ),
                ),
                if (item != null &&
                    [Stage.queued, Stage.downloading].contains(job.stage))
                  LinearProgressIndicator(
                    value: (job.bytes / item.file.size).clamp(0.0, 1.0),
                    semanticsLabel: t(
                      'Offline preparation progress',
                      'Vordering met vanlyn voorbereiding',
                    ),
                  ),
                if (job.stage == Stage.failed)
                  Text(
                    t(
                      'Reconnect or free up space, then try again.',
                      'Koppel weer of maak ruimte beskikbaar en probeer weer.',
                    ),
                  ),
                if (item != null)
                  actions(context, item.file, title, inStorage: true)
                else
                  TextButton(
                    onPressed: () => downloads.remove(key),
                    child: Text(
                      t('Remove offline copy', 'Verwyder vanlyn kopie'),
                    ),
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

  Widget removalNote() => Text(
    t(
      'Removing an offline copy frees space. You still own the book.',
      'As jy ’n vanlyn kopie verwyder, maak jy ruimte beskikbaar. Die boek bly joune.',
    ),
  );

  Widget profile() => page([
    heading(t('Profile', 'Profiel')),
    section(t('My account', 'My rekening')),
    if (widget.account.account != null)
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.person_outline),
        title: const Text('Kura ID'),
        children: [SelectableText(widget.account.account!)],
      ),
    controls,
    const SizedBox(height: 12),
    Text(
      t(
        'Use the email code at sign-in to recover access or claim store purchases.',
        'Gebruik die e-poskode by aanmelding om toegang te herstel of winkelaankope op te eis.',
      ),
    ),
    section(t('Preferences', 'Voorkeure')),
    storageLink(),
    Text(t('Language', 'Taal'), style: Theme.of(context).textTheme.titleMedium),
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
    section(t('Voelgoed and support', 'Voelgoed en ondersteuning')),
    Text(
      t(
        'Signing out clears offline copies and reading or listening positions from this device.',
        'Afmelding verwyder vanlyn kopieë en lees- of luisterposisies van hierdie toestel.',
      ),
    ),
    const SizedBox(height: 12),
    Text(
      t(
        'Contact Voelgoed for support or privacy enquiries.',
        'Kontak Voelgoed vir hulp of privaatheidsnavrae.',
      ),
    ),
    const SelectableText('navrae@voelgoed.co.za\n016 982 3617'),
  ]);
  Widget actions(
    BuildContext context,
    PublicationFile file,
    String title, {
    bool inStorage = false,
  }) {
    final job = downloads.jobs[file.key];
    final stage = job?.stage;
    final audio = file.format == 'mp3';
    final format = file.format.toUpperCase();
    Widget button(String label, VoidCallback? callback) =>
        TextButton(onPressed: callback, child: Text('$label $format'));
    return Wrap(
      spacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!inStorage &&
            stage != null &&
            stage != Stage.failed &&
            stage != Stage.verifying &&
            stage != Stage.locked)
          Text(stageLabel(stage)),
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
          if (!inStorage && stage == Stage.failed)
            Text(
              t(
                'Could not prepare offline copy.',
                'Kon nie vanlyn kopie voorberei nie.',
              ),
            ),
          button(
            job == null
                ? t('Make available offline', 'Maak vanlyn beskikbaar')
                : stage == Stage.paused
                ? t('Resume', 'Hervat')
                : t('Try again', 'Probeer weer'),
            widget.account.onlineSession ? () => downloads.start(file) : null,
          ),
        ],
        if (job != null)
          button(
            [
                  Stage.queued,
                  Stage.downloading,
                  Stage.paused,
                  Stage.failed,
                ].contains(stage)
                ? t('Cancel', 'Kanselleer')
                : t('Remove offline copy', 'Verwyder vanlyn kopie'),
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

  Future<void> _openOtp(BuildContext context, {bool change = false}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OtpPage(model, af, change: change),
      ),
    );
    model.cancel();
  }

  String get message => switch (model.status) {
    Status.ready =>
      model.phase == Phase.signingIn
          ? t('Enter your email code.', 'Voer jou e-poskode in.')
          : model.account == null
          ? t('Sign in to see your books.', 'Meld aan om jou boeke te sien.')
          : '',
    Status.syncing => t('Updating library…', 'Biblioteek word bygewerk…'),
    Status.accessRemoved => t(
      'Library updated. You no longer have access to one or more formats.',
      'Biblioteek bygewerk. Jy het nie meer toegang tot een of meer formate nie.',
    ),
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
              'Offline access expired. Refresh online to unlock your books.',
              'Vanlyn toegang het verval. Werk aanlyn by om jou boeke te ontsluit.',
            )
          : !model.authorized
          ? t(
              'Offline access expired. Sign in again.',
              'Vanlyn toegang het verval. Meld weer aan.',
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
      'Sign-out incomplete. Check device storage and try again before closing the app.',
      'Afmelding is onvolledig. Gaan jou toestel se berging na en probeer weer voor jy die toepassing sluit.',
    ),
    Status.storage => t(
      'Check device storage and try again.',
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
                    onPressed: () => _openOtp(context),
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
                    onPressed: () => _openOtp(context, change: true),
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
                            ModalRoute.of(context)?.isCurrent == true &&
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
