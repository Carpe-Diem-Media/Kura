import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

const _maxBytes = 2 * 1024 * 1024;
const _maxEntries = 50;

class CoverCache {
  CoverCache({
    this.origin = const String.fromEnvironment('KURA_COVER_ORIGIN'),
    this.directory,
    this.fetch,
  });
  final String origin;
  final Future<Directory> Function()? directory;
  final Future<Uint8List?> Function(Uri)? fetch;

  Uri? allowed(String? url) {
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.origin != origin ||
        uri.hasQuery ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    return uri;
  }

  Future<Uint8List?> load(String? url) async {
    final uri = allowed(url);
    if (uri == null) return null;
    try {
      final root = await (directory?.call() ?? getTemporaryDirectory());
      final dir = Directory('${root.path}/kura-covers');
      await dir.create(recursive: true);
      final name = sha256.convert(utf8.encode(uri.toString())).toString();
      final file = File('${dir.path}/$name');
      if (await file.exists()) {
        final length = await file.length();
        if (length > 0 && length <= _maxBytes) {
          final bytes = await file.readAsBytes();
          await file.setLastModified(DateTime.now());
          return bytes;
        }
        await file.delete();
      }
      final bytes = await (fetch?.call(uri) ?? _download(uri));
      if (bytes == null || bytes.isEmpty || bytes.length > _maxBytes) {
        return null;
      }
      final tempDir = await dir.createTemp('partial-');
      final temp = File('${tempDir.path}/cover');
      try {
        await temp.writeAsBytes(bytes, flush: true);
        await temp.rename(file.path);
      } finally {
        await tempDir.delete(recursive: true);
      }
      final files = <File>[];
      await for (final entry in dir.list()) {
        if (entry is File &&
            RegExp(r'^[0-9a-f]{64}$').hasMatch(entry.uri.pathSegments.last)) {
          files.add(entry);
        }
      }
      if (files.length > _maxEntries) {
        final dated = await Future.wait(
          files.map((f) async => (f, await f.lastModified())),
        );
        dated.sort((a, b) => a.$2.compareTo(b.$2));
        for (final item in dated.take(files.length - _maxEntries)) {
          await item.$1.delete();
        }
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _download(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 10));
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode != HttpStatus.ok ||
          response.contentLength > _maxBytes) {
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        if (builder.length + chunk.length > _maxBytes) return null;
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }
}

final _covers = CoverCache();

class PublicationCover extends StatefulWidget {
  const PublicationCover({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    required this.fallback,
  });
  final String? url;
  final double width;
  final double height;
  final Widget fallback;
  @override
  State<PublicationCover> createState() => _PublicationCoverState();
}

class _PublicationCoverState extends State<PublicationCover> {
  late Future<Uint8List?> bytes;
  @override
  void initState() {
    super.initState();
    bytes = _covers.load(widget.url);
  }

  @override
  void didUpdateWidget(PublicationCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) bytes = _covers.load(widget.url);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: bytes,
    builder: (context, snapshot) =>
        snapshot.connectionState != ConnectionState.done ||
            snapshot.data == null
        ? widget.fallback
        : Image.memory(
            snapshot.data!,
            width: widget.width,
            height: widget.height,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => widget.fallback,
          ),
  );
}
