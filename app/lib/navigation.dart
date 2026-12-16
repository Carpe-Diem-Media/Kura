import 'package:flutter_readium/flutter_readium.dart';
import 'package:material_ui/material_ui.dart';

import 'nnt_index.dart';

sealed class ContentLocator {}

final class ReadingTarget extends ContentLocator {
  ReadingTarget(Locator locator) : this._deferred(() => locator);
  ReadingTarget._deferred(this._resolve);

  final Locator Function() _resolve;
  late final Locator locator = _resolve();
}

final class AudioTarget extends ContentLocator {
  AudioTarget(this.offset);
  final Duration offset;
}

class NavigationNode {
  const NavigationNode(
    this.id,
    this.label,
    this.target, [
    this.children = const [],
    this.aliases = const [],
  ]);
  final String id, label;
  final ContentLocator? target;
  final List<NavigationNode> children;
  final List<String> aliases;
}

// Call only after the downloaded file or lab fixture passes SHA-256 verification.
class Supplement {
  const Supplement._(this.data, {this.verifiedNnt = false});
  final bool verifiedNnt;
  final Map data;
  static Supplement? match(
    Object? input,
    String id,
    int version,
    String digest,
  ) {
    if (version == 1 && digest == nntDigest) {
      return Supplement._(
        Map.unmodifiable({'file_id': id, 'version': version, 'sha256': digest}),
        verifiedNnt: true,
      );
    }
    return input is Map &&
            input['file_id'] == id &&
            input['version'] is int &&
            input['version'] == version &&
            input['sha256'] == digest
        ? Supplement._(input)
        : null;
  }

  List<NavigationNode> chapters(Duration? duration) {
    final entries = data['chapters'];
    if (duration == null || entries is! Map) return const [];
    final nodes = <NavigationNode>[];
    final offsets = <int>{};
    for (final entry in entries.entries) {
      final ms = entry.value;
      if (!_label(entry.key) ||
          ms is! int ||
          ms < 0 ||
          ms >= duration.inMilliseconds ||
          !offsets.add(ms)) {
        return const [];
      }
      nodes.add(
        NavigationNode(
          'audio/$ms',
          entry.key,
          AudioTarget(Duration(milliseconds: ms)),
        ),
      );
    }
    nodes.sort(
      (a, b) => (a.target as AudioTarget).offset.compareTo(
        (b.target as AudioTarget).offset,
      ),
    );
    return nodes;
  }

  bool _label(Object? value) => value is String && value.trim().isNotEmpty;

  List<NavigationNode> references(Map<String, ReadingTarget> destinations) {
    List<NavigationNode>? level(Object? entries, int depth, String path) {
      if (entries is! Map || entries.isEmpty) return null;
      final nodes = <NavigationNode>[];
      for (final entry in entries.entries) {
        if (!_label(entry.key)) return null;
        final id = '$path/${Uri.encodeComponent(entry.key)}';
        if (depth == 3) {
          final target = destinations[entry.value];
          if (target == null) return null;
          nodes.add(NavigationNode(id, entry.key, target));
        } else {
          final children = level(entry.value, depth + 1, id);
          if (children == null) return null;
          nodes.add(NavigationNode(id, entry.key, null, children));
        }
      }
      return nodes;
    }

    return level(data['references'], 1, 'reference') ?? const [];
  }
}

class PublicationNavigation {
  PublicationNavigation(this.publication, [Supplement? supplement]) {
    final native = _nodes(publication.tableOfContents, 'toc');
    contents = native.isEmpty && !pdf
        ? _nodes(publication.readingOrder, 'spine')
        : native;
    references = pdf
        ? const []
        : supplement?.verifiedNnt == true
        ? _verifiedReferences()
        : supplement?.references(_anchors) ?? const [];
  }

  final Publication publication;
  late final List<NavigationNode> contents, references;
  late final bool pdf = publication.conformsToReadiumPDF;
  late final _spine = {
    for (final item in publication.readingOrder)
      item.href.split('#').first: item,
  };
  // In a flat, typed spine every exact match resolves. For richer manifests
  // let Readium check alternate and child links before offering a destination.
  late final _flatSpine = publication.readingOrder.every(
    (item) =>
        item.type != null &&
        !item.href.contains('#') &&
        item.alternates.isEmpty &&
        item.children.isEmpty,
  );
  final _anchors = <String, ReadingTarget>{};
  bool get supportsLookup =>
      references.isNotEmpty && references.first.aliases.isNotEmpty;

  // The generator verified every ID in this exact archive. Its NCX only
  // links to books. Never treat arbitrary sidecar fragments as verified IDs.
  List<NavigationNode> _verifiedReferences() {
    final books = <NavigationNode>[];
    for (final (slug, aliases, chapters) in nntBooks) {
      final path = 'OEBPS/Text/$slug.xhtml';
      final resource = _spine[path];
      if (resource?.type != 'application/xhtml+xml') return const [];
      final start = _target(resource!);
      if (start == null) return const [];
      NavigationNode entry(
        String id,
        int number, [
        List<NavigationNode> children = const [],
      ]) {
        // An ID that begins with a digit is not a valid bare CSS selector.
        final locator = start.locator.copyWith(
          locations: Locations(fragments: [id], cssSelector: '[id="$id"]'),
        );
        return NavigationNode(id, '$number', ReadingTarget(locator), children);
      }

      final sections = <NavigationNode>[];
      for (final (i, verses) in chapters.indexed) {
        final chapter = '$slug-${i + 1}';
        sections.add(
          entry(chapter, i + 1, [
            for (final v in verses) entry('$chapter-$v', v),
          ]),
        );
      }
      books.add(NavigationNode(slug, aliases.first, start, sections, aliases));
    }
    return books;
  }

  ReadingTarget? lookup(String input) {
    if (!supportsLookup || input.length > 100) return null;
    final query = input.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final match = RegExp(r'^(.+) ([0-9]+)(?::([0-9]+))?$').firstMatch(query);
    if (match == null) return null;
    final book = references
        .where((b) => b.aliases.any((name) => name.toLowerCase() == match[1]))
        .firstOrNull;
    NavigationNode? numbered(NavigationNode? parent, String digits) {
      final number = int.tryParse(digits);
      if (number == null) return null;
      return parent?.children.where((n) => n.label == '$number').firstOrNull;
    }

    final chapter = numbered(book, match[2]!);
    final verse = match[3];
    return (verse == null ? chapter : numbered(chapter, verse))?.target
        as ReadingTarget?;
  }

  int get pageCount {
    final count = publication.metadata.numberOfPages ?? 0;
    return pdf && _spine.isNotEmpty && count > 0 ? count : 0;
  }

  ReadingTarget? page(int number) {
    if (!pdf || number < 1 || number > pageCount || _spine.isEmpty) return null;
    return ReadingTarget(
      Locator(
        href: _spine.keys.first,
        type: 'application/pdf',
        locations: Locations(position: number, fragments: ['page=$number']),
      ),
    );
  }

  ReadingTarget? _target(Link link) {
    final parts = link.href.split('#');
    final resource = _spine[parts.first];
    if (parts.length > 2 || (parts.length == 2 && parts.last.isEmpty)) {
      return null;
    }
    if (pdf) {
      if (parts.first.isNotEmpty && resource == null) return null;
      if (parts.length != 2 || !parts.last.startsWith('page=')) return null;
      return page(int.tryParse(parts.last.substring(5)) ?? 0);
    }
    if (resource == null || parts.first.isEmpty || resource.type == null) {
      return null;
    }
    final uri = Uri.tryParse(parts.first);
    if (uri == null || uri.hasScheme || uri.hasAuthority) return null;
    // Readium scans the spine for each locator. Resolve only the chosen link
    // instead of scanning thousands of times before the first reader frame.
    final ReadingTarget target;
    if (_flatSpine) {
      target = ReadingTarget._deferred(
        () => publication.locatorFromLink(link)!,
      );
    } else {
      final locator = publication.locatorFromLink(link);
      if (locator == null) return null;
      target = ReadingTarget(locator);
    }
    if (parts.length == 2) _anchors[link.href] = target;
    return target;
  }

  List<NavigationNode> _nodes(List<Link> links, String path) {
    final nodes = <NavigationNode>[];
    for (final (index, link) in links.indexed) {
      final id = '$path/$index';
      final children = _nodes(link.children, id);
      final target = _target(link);
      if (target != null || children.isNotEmpty) {
        nodes.add(
          NavigationNode(id, link.title ?? link.href, target, children),
        );
      }
    }
    return nodes;
  }
}

Future<ContentLocator?> chooseDestination(
  BuildContext context,
  List<NavigationNode> nodes,
  bool af, {
  PublicationNavigation? pages,
  PublicationNavigation? references,
}) {
  return showModalBottomSheet<ContentLocator>(
    context: context,
    useSafeArea: true,
    isScrollControlled: references != null,
    builder: (sheet) {
      void go(ContentLocator target) => Navigator.pop(sheet, target);
      Widget row(NavigationNode node, [int depth = 0]) {
        final label = switch (depth) {
          1 when references != null =>
            '${af ? "Hoofstuk" : "Chapter"} ${node.label}',
          2 when references != null => '${af ? "Vers" : "Verse"} ${node.label}',
          _ => node.label,
        };
        final target = node.target;
        if (node.children.isEmpty) {
          return ListTile(title: Text(label), onTap: () => go(target!));
        }
        return ExpansionTile(
          key: PageStorageKey(node.id),
          leading: target == null
              ? null
              : IconButton(
                  tooltip: '${af ? "Gaan na" : "Go to"} $label',
                  onPressed: () => go(target),
                  icon: const Icon(Icons.arrow_forward),
                ),
          title: Text(label),
          childrenPadding: const EdgeInsets.only(left: 12),
          children: node.children
              .map((child) => row(child, depth + 1))
              .toList(),
        );
      }

      final count = pages?.pageCount ?? 0;
      final list = ListView.builder(
        itemCount: nodes.length + count,
        itemBuilder: (_, i) {
          if (i < nodes.length) return row(nodes[i]);
          final number = i - nodes.length + 1;
          return ListTile(
            title: Text('${af ? "Bladsy" : "Page"} $number'),
            onTap: () => go(pages!.page(number)!),
          );
        },
      );
      if (references == null) return SafeArea(child: list);
      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: FractionallySizedBox(
            heightFactor: .9,
            child: Column(
              children: [
                _ReferenceField(af, references, go),
                Expanded(child: list),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _ReferenceField extends StatefulWidget {
  const _ReferenceField(this.af, this.navigation, this.go);
  final bool af;
  final PublicationNavigation navigation;
  final ValueChanged<ContentLocator> go;
  @override
  State<_ReferenceField> createState() => _ReferenceFieldState();
}

class _ReferenceFieldState extends State<_ReferenceField> {
  String query = '';
  bool invalid = false;

  void submit(String value) {
    final target = widget.navigation.lookup(value);
    if (target == null) {
      setState(() => invalid = true);
    } else {
      widget.go(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final af = widget.af;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 16, 8),
      child: TextField(
        maxLength: 100,
        textInputAction: TextInputAction.search,
        onSubmitted: submit,
        onChanged: (value) {
          query = value;
          if (invalid) setState(() => invalid = false);
        },
        decoration: InputDecoration(
          counterText: '',
          labelText: af ? 'Skrifverwysing' : 'Scripture reference',
          hintText: af ? 'Joh 3:16' : 'John 3:16',
          errorText: invalid
              ? (af
                    ? 'Hierdie verwysing kom nie in die uitgawe voor nie.'
                    : 'Reference not found in this edition.')
              : null,
          errorMaxLines: 2,
          suffixIcon: IconButton(
            tooltip: af ? 'Gaan na' : 'Go to',
            icon: const Icon(Icons.search),
            onPressed: () => submit(query),
          ),
        ),
      ),
    );
  }
}
