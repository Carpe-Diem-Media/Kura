import 'package:flutter_readium/flutter_readium.dart';
import 'package:material_ui/material_ui.dart';

sealed class ContentLocator {}

final class ReadingTarget extends ContentLocator {
  ReadingTarget(this.locator);
  final Locator locator;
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
  ]);
  final String id, label;
  final ContentLocator? target;
  final List<NavigationNode> children;
}

// Only the signed catalogue (or the standalone synthetic lab) supplies indexes.
class Supplement {
  const Supplement._(this.data);
  final Map data;
  static Supplement? match(
    Object? input,
    String id,
    int version,
    String digest,
  ) =>
      input is Map &&
          input['file_id'] == id &&
          input['version'] is int &&
          input['version'] == version &&
          input['sha256'] == digest
      ? Supplement._(input)
      : null;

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
    references = pdf ? const [] : supplement?.references(_anchors) ?? const [];
  }

  final Publication publication;
  late final List<NavigationNode> contents, references;
  late final bool pdf = publication.conformsToReadiumPDF;
  late final _spine = {
    for (final item in publication.readingOrder)
      item.href.split('#').first: item,
  };
  final _anchors = <String, ReadingTarget>{};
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
    final locator = publication.locatorFromLink(link);
    if (locator == null) return null;
    final target = ReadingTarget(locator);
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
}) {
  return showModalBottomSheet<ContentLocator>(
    context: context,
    useSafeArea: true,
    builder: (sheet) {
      void go(ContentLocator target) => Navigator.pop(sheet, target);
      Widget row(NavigationNode node) {
        final target = node.target;
        if (node.children.isEmpty) {
          return ListTile(title: Text(node.label), onTap: () => go(target!));
        }
        return ExpansionTile(
          key: PageStorageKey(node.id),
          leading: target == null
              ? null
              : IconButton(
                  tooltip: '${af ? "Gaan na" : "Go to"} ${node.label}',
                  onPressed: () => go(target),
                  icon: const Icon(Icons.arrow_forward),
                ),
          title: Text(node.label),
          childrenPadding: const EdgeInsets.only(left: 12),
          children: node.children.map(row).toList(),
        );
      }

      final count = pages?.pageCount ?? 0;
      return SafeArea(
        child: ListView.builder(
          itemCount: nodes.length + count,
          itemBuilder: (_, i) {
            if (i < nodes.length) return row(nodes[i]);
            final number = i - nodes.length + 1;
            return ListTile(
              title: Text('${af ? "Bladsy" : "Page"} $number'),
              onTap: () => go(pages!.page(number)!),
            );
          },
        ),
      );
    },
  );
}
