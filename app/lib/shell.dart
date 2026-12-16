import 'package:url_launcher/url_launcher.dart';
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

  Widget panel(Widget child) => Material(
    color: Colors.white,
    borderRadius: BorderRadius.circular(16),
    clipBehavior: Clip.antiAlias,
    child: child,
  );

  Widget resume(Json book, PublicationFile file) {
    final audio = file.format == 'mp3';
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: panel(
        Padding(
          padding: const EdgeInsets.all(14),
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
                      style: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(color: bronze),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      book['title'],
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    if (book['author'] != null) Text(book['author']),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: () => widget.session.open(
                        context,
                        file,
                        book['title'],
                        widget.af,
                      ),
                      icon: Icon(
                        audio
                            ? Icons.play_arrow_rounded
                            : Icons.menu_book_outlined,
                        size: 19,
                      ),
                      label: Text(
                        audio ? t('Listen', 'Luister') : t('Read', 'Lees'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Stage? stageFor(Json scope) => scope['file'] == null
      ? null
      : downloads
            .jobs[PublicationFile(widget.account.enrollment!, scope).key]
            ?.stage;

  bool availableOffline(Json book) =>
      (book['scopes'] as List).any((scope) => stageFor(scope) == Stage.ready);

  Widget home() {
    final offline = widget.account.books.where(availableOffline).length;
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
      if (widget.account.onlineSession &&
          (!widget.account.connected ||
              widget.account.connection == 'connected'))
        panel(ConnectPurchases(widget.account, widget.af)),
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
          child: Text(t('Go to Profile', 'Gaan na Profiel')),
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
                    'Update your library in Profile.',
                    'Werk jou biblioteek onder Profiel by.',
                  )
                : t(
                    'Open a book. Next time, you can continue where you left off.',
                    'Maak ’n boek oop. Volgende keer kan jy aangaan waar jy opgehou het.',
                  ),
          ),
          TextButton(
            onPressed: () => openLibrary(0),
            child: Text(t('Browse your library', 'Blaai deur jou biblioteek')),
          ),
        ],
        for (final e in featured) resume(e.book, e.file),
        const SizedBox(height: 16),
        ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          tileColor: const Color(0xffe3ebe7),
          leading: const Icon(Icons.offline_pin_outlined, color: ink),
          title: Text(t('Available offline', 'Vanlyn beskikbaar')),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$offline', style: Theme.of(context).textTheme.titleLarge),
              const Icon(Icons.chevron_right),
            ],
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
    Stage.queued => t('Waiting to start', 'Wag om te begin'),
    Stage.downloading => t(
      'Preparing for offline use',
      'Berei voor vir vanlyn gebruik',
    ),
    Stage.paused => t('Paused', 'Onderbreek'),
    Stage.failed => t('Preparation failed', 'Voorbereiding het misluk'),
    Stage.verifying => t('Checking file', 'Lêer word nagegaan'),
    Stage.ready => t('Available offline', 'Vanlyn beskikbaar'),
    Stage.locked => t('Access unavailable', 'Toegang nie beskikbaar nie'),
    Stage.removed => t('Removing…', 'Word verwyder…'),
  };

  Widget bookRow(Json book) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: panel(
      InkWell(
        onTap: () => showDetails(book),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              cover(book, width: 62),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book['title'],
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    if (book['author'] != null) Text(book['author']),
                    const SizedBox(height: 6),
                    for (final scope in book['scopes'] as List)
                      formatStatus(scope),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: slate),
            ],
          ),
        ),
      ),
    ),
  );

  Widget formatStatus(Json scope) {
    final stage = stageFor(scope);
    final format = scope['format'].toString().toUpperCase();
    final ready = stage == Stage.ready;
    final color = ready
        ? const Color(0xff326252)
        : stage == Stage.failed
        ? Theme.of(context).colorScheme.error
        : slate;
    return Row(
      children: [
        Icon(
          ready
              ? Icons.offline_pin_outlined
              : scope['format'] == 'mp3'
              ? Icons.headphones_outlined
              : Icons.menu_book_outlined,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            stage == null || stage == Stage.removed
                ? format
                : '$format · ${stageLabel(stage)}',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: color, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }

  Widget library() {
    final books = widget.account.books.where((book) {
      final search = '${book['title']} ${book['author'] ?? ''}'.toLowerCase();
      final scopes = book['scopes'] as List;
      final matchesFilter = switch (filter) {
        1 => scopes.any((s) => s['format'] == 'epub' || s['format'] == 'pdf'),
        2 => scopes.any((s) => s['format'] == 'mp3'),
        3 => availableOffline(book),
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
          label: Text(
            t('Search by title or author', 'Soek volgens titel of skrywer'),
          ),
          prefixIcon: const Icon(Icons.search),
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        onChanged: (value) => setState(() => query = value),
      ),
      const SizedBox(height: 12),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (i, label) in [
              t('All', 'Alles'),
              t('E-books', 'E-boeke'),
              t('Audiobooks', 'Luisterboeke'),
              t('Offline', 'Vanlyn'),
            ].indexed)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(label),
                  showCheckmark: false,
                  selected: filter == i,
                  selectedColor: slate,
                  backgroundColor: Colors.white,
                  labelStyle: TextStyle(
                    color: filter == i ? Colors.white : ink,
                    fontWeight: FontWeight.w600,
                  ),
                  side: BorderSide.none,
                  shape: const StadiumBorder(),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                  onSelected: (_) => setState(() => filter = i),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      if (books.isEmpty &&
          widget.account.authorized &&
          query.isEmpty &&
          filter == 0)
        Text(
          t(
            "Can't find a book? Update your library in Profile or contact Voelgoed through its official website.",
            'Kan jy nie ’n boek vind nie? Werk jou biblioteek onder Profiel by of kry hulp op Voelgoed se amptelike webwerf.',
          ),
        ),
      if (books.isEmpty)
        Text(
          widget.account.authorized
              ? t('No books found.', 'Geen boeke gevind nie.')
              : controls.message,
        ),
      for (final book in books) bookRow(book),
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
          color: const Color(0xffede8df),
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
                    child: Text(
                      t('Access unavailable', 'Toegang nie beskikbaar nie'),
                    ),
                  );
                }
                final book = matches.first;
                return ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Stack(
                      alignment: Alignment.bottomCenter,
                      children: [
                        Container(
                          width: 254,
                          height: 127,
                          decoration: const BoxDecoration(
                            color: sand,
                            borderRadius: BorderRadius.vertical(
                              top: Radius.circular(127),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              boxShadow: [
                                BoxShadow(
                                  color: Color(0x3429343d),
                                  blurRadius: 16,
                                  offset: Offset(0, 7),
                                ),
                              ],
                            ),
                            child: cover(book, width: 148),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Center(
                      child: Semantics(
                        header: true,
                        child: Text(
                          book['title'],
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                      ),
                    ),
                    if (book['author'] != null)
                      Center(
                        child: Text(
                          book['author'],
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(color: bronze),
                        ),
                      ),
                    section(t('Your formats', 'Jou beskikbare formate')),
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
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: panel(
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    16,
                                    16,
                                    4,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      formatStatus(scope),
                                      const SizedBox(height: 12),
                                      actions(context, file, book['title']),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                    if (availableOffline(book)) removalNote(),
                    if (book['description'] != null &&
                        book['description'].toString().trim().isNotEmpty) ...[
                      section(t('About this book', 'Meer oor die boek')),
                      Text(
                        book['description'],
                        style: Theme.of(context).textTheme.bodyLarge
                            ?.copyWith(height: 1.5),
                      ),
                    ],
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
    var preparing = 0;
    var attention = 0;
    for (final key in downloads.ownedKeys) {
      switch (downloads.jobs[key]!.stage) {
        case Stage.downloading || Stage.queued || Stage.verifying:
          preparing++;
        case Stage.failed || Stage.paused || Stage.locked:
          attention++;
        case Stage.ready || Stage.removed:
          break;
      }
    }
    final summary = [
      if (preparing > 0)
        t('Preparing · $preparing', 'Word voorberei · $preparing'),
      if (attention > 0)
        t('Needs attention · $attention', 'Aandag nodig · $attention'),
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.storage_outlined),
      title: Text(t('Kura storage', 'Kura-berging')),
      subtitle: summary.isEmpty ? null : Text(summary.join('   ')),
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
        '${t("Storage used", "Bergruimte gebruik")} · ${size(keys.fold<int>(0, (total, key) => total + downloads.jobs[key]!.bytes))}',
      ),
      if (!widget.account.authorized || !widget.account.onlineSession)
        Text(controls.message),
      if (downloads.storageError)
        Text(
          t(
            'Check your available storage and try again.',
            'Gaan jou beskikbare bergruimte na en probeer weer.',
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
                item?.book['title'] ??
                t(
                  'Copy not currently accessible',
                  'Kopie nie tans toeganklik nie',
                );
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
                      'Vordering met voorbereiding vir vanlyn gebruik',
                    ),
                  ),
                if (job.stage == Stage.failed)
                  Text(
                    t(
                      'Check your internet connection or free up storage, then try again.',
                      'Gaan jou internetverbinding na of maak bergruimte beskikbaar. Probeer dan weer.',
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
      'Removing an offline copy frees up space on your device. You still own the book.',
      'Wanneer jy ’n vanlyn kopie verwyder, maak jy bergruimte op jou toestel beskikbaar. Die boek bly joune.',
    ),
  );

  Widget profile() => page([
    heading(t('Profile', 'Profiel')),
    section(t('My account', 'My rekening')),
    panel(
      Column(
        children: [
          if (widget.account.account != null)
            ExpansionTile(
              leading: const Icon(Icons.person_outline),
              title: Text(t('Kura ID', 'Kura-ID')),
              children: [SelectableText(widget.account.account!)],
            ),
          controls,
          if (widget.account.onlineSession)
            ConnectPurchases(widget.account, widget.af),
        ],
      ),
    ),
    section(t('Preferences', 'Voorkeure')),
    panel(
      Column(
        children: [
          ExpansionTile(
            leading: const Icon(Icons.language),
            title: Text(t('Language', 'Taal')),
            subtitle: Text(widget.af ? 'Afrikaans' : 'English'),
            children: [
              RadioGroup<bool>(
                groupValue: widget.af,
                onChanged: (value) {
                  if (value != null) widget.setLanguage(value);
                },
                child: const Column(
                  children: [
                    RadioListTile<bool>(value: false, title: Text('English')),
                    RadioListTile<bool>(value: true, title: Text('Afrikaans')),
                  ],
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: storageLink(),
          ),
        ],
      ),
    ),
    section(t('Voelgoed and support', 'Voelgoed en hulp')),
    panel(
      Column(
        children: [
          ListTile(
            leading: const Icon(Icons.support_agent),
            title: Text(t('Get help', 'Kry hulp')),
            subtitle: const SelectableText(
              'navrae@voelgoed.co.za\n016 982 3617',
            ),
          ),
          ExpansionTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: Text(t('Privacy', 'Privaatheid')),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Text(
                t(
                  'Signing out removes your offline copies and saved reading and listening positions from this device. Contact Voelgoed for privacy enquiries.',
                  'Wanneer jy afmeld, word jou vanlyn kopieë en gestoorde lees- en luisterplekke van hierdie toestel verwyder. Kontak Voelgoed vir privaatheidsnavrae.',
                ),
              ),
            ],
          ),
        ],
      ),
    ),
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
    final openLabel = audio ? t('Listen', 'Luister') : t('Read', 'Lees');
    Widget button(String label, VoidCallback? callback) => TextButton(
      onPressed: callback,
      child: Text(
        label,
        semanticsLabel: '$label · $title · ${file.format.toUpperCase()}',
      ),
    );
    final children = <Widget>[
      if (stage == Stage.ready)
        FilledButton.icon(
          onPressed: () => widget.session.open(context, file, title, widget.af),
          icon: Icon(audio ? Icons.play_arrow : Icons.menu_book_outlined),
          label: Text(
            openLabel,
            semanticsLabel:
                '$openLabel · $title · ${file.format.toUpperCase()}',
          ),
        )
      else if (stage == Stage.queued || stage == Stage.downloading) ...[
        Text('${job!.bytes * 100 ~/ file.size}%'),
        button(t('Pause', 'Onderbreek'), () => downloads.pause(file.key)),
      ] else if (![
        Stage.locked,
        Stage.verifying,
        Stage.removed,
      ].contains(stage)) ...[
        if (!inStorage && stage == Stage.failed)
          Text(
            t(
              'Could not prepare the offline copy.',
              'Kon nie die vanlyn kopie voorberei nie.',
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
    ];
    return inStorage
        ? Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: children,
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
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
          ? t(
              'Enter the code sent to your email address.',
              'Voer die kode in wat na jou e-posadres gestuur is.',
            )
          : model.account == null
          ? t('Sign in to see your books.', 'Meld aan om jou boeke te sien.')
          : '',
    Status.syncing => t(
      'Updating your library…',
      'Jou biblioteek word bygewerk…',
    ),
    Status.accessRemoved => t(
      'Your library has been updated. One or more formats are no longer available to you.',
      'Jou biblioteek is bygewerk. Jy het nie meer toegang tot een of meer formate nie.',
    ),
    Status.current => t('Up to date', 'Op datum'),
    Status.offline =>
      model.authorized
          ? t(
              'Could not update your library. Your last saved library is still available.',
              'Kon jou biblioteek nie bywerk nie. Jou bestaande biblioteek is steeds beskikbaar.',
            )
          : t(
              'Could not update your library. Check your internet connection and try again.',
              'Kon jou biblioteek nie bywerk nie. Gaan jou internetverbinding na en probeer weer.',
            ),
    Status.expired =>
      model.onlineSession
          ? t(
              'Your offline access has expired. Update your library while connected to the internet to regain access.',
              'Jou vanlyn toegang het verval. Werk jou biblioteek by terwyl jy aan die internet gekoppel is om weer toegang te kry.',
            )
          : !model.authorized
          ? t(
              'Your offline access has expired. Sign in again to regain access.',
              'Jou vanlyn toegang het verval. Meld weer aan om toegang te kry.',
            )
          : t(
              'Sign in again to update your library.',
              'Meld weer aan om jou biblioteek by te werk.',
            ),
    Status.denied => t(
      'Access denied. Please sign in again.',
      'Toegang geweier. Meld asseblief weer aan.',
    ),
    Status.failed => t(
      'Verification failed. Please try again.',
      'Verifiëring het misluk. Probeer asseblief weer.',
    ),
    Status.clock => t(
      'Check the date and time on your device, then update your library.',
      'Gaan die datum en tyd op jou toestel na en werk dan jou biblioteek by.',
    ),
    Status.clearing => t('Signing out…', 'Besig om af te meld…'),
    Status.cleanupRequired => t(
      'Sign-out is incomplete. Check your device storage and try signing out again before closing the app.',
      'Jy is nog nie volledig afgemeld nie. Gaan jou toestel se bergruimte na en probeer weer afmeld voordat jy die toepassing toemaak.',
    ),
    Status.storage => t(
      'Check your device storage and try again.',
      'Gaan jou toestel se bergruimte na en probeer weer.',
    ),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) {
      final signingIn = model.phase == Phase.signingIn;
      final syncStatus =
          model.onlineSession &&
          !signingIn &&
          (model.status == Status.current || model.status == Status.syncing);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!syncStatus && message.isNotEmpty)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  message,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: slate),
                ),
              ),
            ),
          if (model.status == Status.cleanupRequired)
            FilledButton(
              onPressed: model.logout,
              child: Text(t('Try signing out again', 'Probeer weer afmeld')),
            )
          else if (model.status == Status.clearing)
            Center(child: KuraLoading(af: af, size: 48))
          else if (signingIn)
            OutlinedButton(
              onPressed: model.cancel,
              child: Text(t('Cancel', 'Kanselleer')),
            )
          else ...[
            if (!model.onlineSession)
              ListTile(
                leading: const Icon(Icons.login),
                title: Text(t('Sign in', 'Meld aan')),
                onTap: () => _openOtp(context),
              )
            else ...[
              ListTile(
                leading: const Icon(Icons.sync),
                title: Text(t('Update library', 'Werk biblioteek by')),
                subtitle: syncStatus
                    ? Semantics(liveRegion: true, child: Text(message))
                    : null,
                onTap: model.status == Status.syncing ? null : model.refresh,
              ),
              ListTile(
                leading: const Icon(Icons.alternate_email),
                title: Text(t('Change email address', 'Verander e-posadres')),
                onTap: () => _openOtp(context, change: true),
              ),
            ],
            if (model.account != null)
              ListTile(
                leading: const Icon(Icons.logout),
                title: Text(t('Sign out', 'Meld af')),
                onTap: model.logout,
              ),
          ],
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
  bool recover = false;
  String t(String en, String af) => widget.af ? af : en;
  @override
  void dispose() {
    email.dispose();
    otp.dispose();
    oldOtp.dispose();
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
      return Scaffold(
        appBar: AppBar(
          title: Text(
            widget.change
                ? t('Change email address', 'Verander e-posadres')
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
                        "We'll send a verification code to each of your current and new email addresses.",
                        'Ons stuur ’n bevestigingskode na jou huidige e-posadres en ’n aparte kode na jou nuwe e-posadres.',
                      )
                    : t(
                        "We'll send you a six-digit code by email. The code is valid for five minutes.",
                        'Ons stuur vir jou ’n kode met ses syfers per e-pos. Die kode is vyf minute lank geldig.',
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
                CheckboxListTile(
                  value: recover,
                  onChanged: model.authBusy
                      ? null
                      : (v) => setState(() => recover = v ?? false),
                  title: Text(
                    t(
                      'Sign me out of other sessions',
                      'Meld my op ander toestelle af',
                    ),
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
                      label: Text(
                        t(
                          'Code sent to current email address',
                          'Kode gestuur na huidige e-posadres',
                        ),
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
                    label: Text(
                      widget.change
                          ? t(
                              'Code sent to new email address',
                              'Kode gestuur na nuwe e-posadres',
                            )
                          : t('Six-digit code', 'Kode met ses syfers'),
                    ),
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
                      "Check your internet connection and use the most recent code. If you've requested three codes, wait 15 minutes before trying again. Contact Voelgoed if you have trouble linking your account.",
                      'Gaan jou internetverbinding na en gebruik die jongste kode. As jy drie kodes aangevra het, wag 15 minute voordat jy weer probeer. Kontak Voelgoed as jy sukkel om jou rekening te koppel.',
                    ),
                  ),
                ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed:
                    model.authBusy ||
                        !validEmail ||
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
                  child: Text(t('Send a new code', 'Stuur ’n nuwe kode')),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class ConnectPurchases extends StatefulWidget {
  const ConnectPurchases(this.model, this.af, {super.key});
  final Account model;
  final bool af;

  @override
  State<ConnectPurchases> createState() => _ConnectPurchasesState();
}

class _ConnectPurchasesState extends State<ConnectPurchases> {
  final code = TextEditingController();
  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String t(String en, String af) => widget.af ? af : en;
    final model = widget.model;
    final message = switch (model.connection) {
      'connected' => t(
        'Voelgoed purchases connected.',
        'Voelgoed-aankope is gekoppel.',
      ),
      'cancelled' => t('Connection cancelled.', 'Koppeling gekanselleer.'),
      'expired' => t(
        'Connection expired. Start again.',
        'Koppeling het verval. Begin weer.',
      ),
      'failed' => t(
        'Could not connect. Check the code and try again.',
        'Kon nie koppel nie. Gaan die kode na en probeer weer.',
      ),
      'support' => t(
        'These accounts need review. Contact Voelgoed support.',
        'Hierdie rekeninge moet nagegaan word. Kontak Voelgoed-ondersteuning.',
      ),
      'pending' => t(
        'Return here within 90 seconds of confirming on Voelgoed. Enter the new code sent to your Kura email.',
        'Kom binne 90 sekondes ná bevestiging op Voelgoed hierheen terug. Voer die nuwe kode in wat na jou Kura-e-posadres gestuur is.',
      ),
      _ =>
        model.connected
            ? t('Voelgoed already connected.', 'Voelgoed is reeds gekoppel.')
            : t('Voelgoed is not connected.', 'Voelgoed is nie gekoppel nie.'),
    };
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: true, child: Text(message)),
          const SizedBox(height: 8),
          if (model.pendingConnection) ...[
            Text(
              t(
                'If your Kura account is unused, your login will move to your existing Voelgoed library and the empty account will close.',
                'As jou Kura-rekening ongebruik is, skuif jou aanmelding na jou bestaande Voelgoed-biblioteek en sluit die leë rekening.',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: code,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: InputDecoration(
                labelText: t('Six-digit code', 'Sessyferkode'),
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
            FilledButton(
              onPressed:
                  model.authBusy || !RegExp(r'^\d{6}$').hasMatch(code.text)
                  ? null
                  : () => model.connect('confirm', otp: code.text),
              child: Text(t('Confirm connection', 'Bevestig koppeling')),
            ),
            TextButton(
              onPressed: model.authBusy ? null : () => model.connect('cancel'),
              child: Text(t('Cancel', 'Kanselleer')),
            ),
          ] else if (!model.connected)
            FilledButton.tonalIcon(
              onPressed: model.authBusy
                  ? null
                  : () {
                      code.clear();
                      model.connect(
                        'start',
                        open: (url) => launchUrl(
                          url,
                          mode: LaunchMode.externalApplication,
                        ),
                      );
                    },
              icon: const Icon(Icons.link),
              label: Text(
                t('Connect Voelgoed purchases', 'Koppel Voelgoed-aankope'),
              ),
            ),
        ],
      ),
    );
  }
}
