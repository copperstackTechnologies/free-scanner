import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/scan_doc.dart';

/// Scan pages stay on-device and use the public folder when file access is allowed.
class Storage {
  static const MethodChannel _deviceDocuments = MethodChannel(
    'free_scanner/device_documents',
  );
  static late Directory root;
  static late Directory _privateRoot;
  static bool get isUsingPublicFolder => root.path != _privateRoot.path;
  static List<ScanDoc> docs = [];
  static int _counter = 0;

  static File get _index => File(p.join(root.path, 'index.json'));

  static Future<void> init() async {
    final base = await getApplicationDocumentsDirectory();
    _privateRoot = Directory(p.join(base.path, 'scans'))
      ..createSync(recursive: true);
    root = _privateRoot;
    if (_index.existsSync()) {
      try {
        final list = jsonDecode(_index.readAsStringSync()) as List;
        docs = list
            .map((e) => ScanDoc.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {
        docs = [];
      }
    }
    await moveToPublicFolderIfAvailable();
  }

  static Future<bool> moveToPublicFolderIfAvailable() async {
    try {
      final publicPath = await _deviceDocuments.invokeMethod<String>(
        'getPublicScansDirectory',
      );
      if (publicPath == null || publicPath.isEmpty) return false;
      final publicRoot = Directory(publicPath)..createSync(recursive: true);
      if (p.equals(root.path, publicRoot.path)) return true;

      final publicIndex = File(p.join(publicRoot.path, 'index.json'));
      if (publicIndex.existsSync()) {
        try {
          final saved = (jsonDecode(publicIndex.readAsStringSync()) as List)
              .map((entry) => ScanDoc.fromJson(entry as Map<String, dynamic>))
              .toList();
          final savedIds = saved.map((doc) => doc.id).toSet();
          docs = [...saved, ...docs.where((doc) => !savedIds.contains(doc.id))];
        } catch (_) {
          // Keep the readable index and replace a damaged public index below.
        }
      }

      for (final doc in docs) {
        final oldDirectory = Directory(p.join(_privateRoot.path, doc.id));
        if (!oldDirectory.existsSync()) continue;
        final newDirectory = Directory(p.join(publicRoot.path, doc.id))
          ..createSync(recursive: true);
        await for (final entity in oldDirectory.list(recursive: true)) {
          final relative = p.relative(entity.path, from: oldDirectory.path);
          final destination = p.join(newDirectory.path, relative);
          if (entity is Directory) {
            Directory(destination).createSync(recursive: true);
          } else if (entity is File) {
            final target = File(destination);
            target.parent.createSync(recursive: true);
            if (!target.existsSync()) await entity.copy(destination);
          }
        }
      }

      root = publicRoot;
      await save();
      if (_privateRoot.existsSync()) {
        try {
          await _privateRoot.delete(recursive: true);
        } on FileSystemException {
          // The public copy is now authoritative; cleanup can be retried later.
        }
      }
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  static Future<void> save() =>
      _index.writeAsString(jsonEncode(docs.map((d) => d.toJson()).toList()));

  static String pagePath(ScanDoc d, String page) =>
      p.join(root.path, d.id, page);

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String defaultName(DateTime t) =>
      'Scan ${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}';

  static Future<List<String>> _copyIn(ScanDoc d, List<String> srcs) async {
    final dir = Directory(p.join(root.path, d.id))..createSync(recursive: true);
    final names = <String>[];
    for (final s in srcs) {
      final name =
          'page_${DateTime.now().microsecondsSinceEpoch}_${_counter++}.jpg';
      await File(s).copy(p.join(dir.path, name));
      names.add(name);
    }
    return names;
  }

  static Future<ScanDoc> createDoc(List<String> srcs) async {
    final now = DateTime.now();
    final d = ScanDoc(
      id: now.microsecondsSinceEpoch.toString(),
      name: defaultName(now),
      created: now,
      pages: [],
    );
    d.pages.addAll(await _copyIn(d, srcs));
    docs.insert(0, d);
    await save();
    return d;
  }

  static Future<void> addPages(ScanDoc d, List<String> srcs) async {
    d.pages.addAll(await _copyIn(d, srcs));
    await save();
  }

  static Future<void> duplicatePage(ScanDoc d, int index) async {
    if (index < 0 || index >= d.pages.length) {
      throw RangeError.index(index, d.pages, 'index');
    }
    final copies = await _copyIn(d, [pagePath(d, d.pages[index])]);
    d.pages.insert(index + 1, copies.single);
    await save();
  }

  static Future<void> removePage(ScanDoc d, int index) async {
    final name = d.pages.removeAt(index);
    final f = File(pagePath(d, name));
    if (f.existsSync()) f.deleteSync();
    await save();
  }

  static Future<void> deleteDoc(ScanDoc d) async {
    final dir = Directory(p.join(root.path, d.id));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    docs.removeWhere((x) => x.id == d.id);
    await save();
  }
}
