import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class GhError implements Exception {
  GhError(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

class GitHub {
  GitHub(this.token);
  final String token;
  final _c = http.Client();

  Future<dynamic> _req(String method, String path, {Object? body}) async {
    final uri = Uri.parse(path.startsWith('http') ? path : 'https://api.github.com$path');
    for (var attempt = 0;; attempt++) {
      try {
        final req = http.Request(method, uri)
          ..headers.addAll({
            'Authorization': 'Bearer $token',
            'Accept': 'application/vnd.github+json',
            'X-GitHub-Api-Version': '2022-11-28',
            if (body != null) 'Content-Type': 'application/json',
          });
        if (body != null) req.body = jsonEncode(body);
        final res = await http.Response.fromStream(await _c.send(req).timeout(const Duration(minutes: 3)));
        if (res.statusCode >= 200 && res.statusCode < 300) {
          return res.body.isEmpty ? null : jsonDecode(res.body);
        }
        var msg = res.body;
        try {
          msg = (jsonDecode(res.body) as Map)['message'].toString();
        } catch (_) {}
        final lower = msg.toLowerCase();
        final limited = (res.statusCode == 403 || res.statusCode == 429) &&
            (res.headers['x-ratelimit-remaining'] == '0' ||
                res.headers.containsKey('retry-after') ||
                lower.contains('rate limit') ||
                lower.contains('secondary'));
        if ((limited || res.statusCode >= 500) && attempt < 4) {
          final ra = int.tryParse(res.headers['retry-after'] ?? '') ?? (5 * (attempt + 1));
          await Future.delayed(Duration(seconds: ra.clamp(2, 60)));
          continue;
        }
        throw GhError(res.statusCode, msg);
      } on GhError {
        rethrow;
      } catch (e) {
        if (attempt >= 4) throw GhError(0, 'Network error: $e');
        await Future.delayed(Duration(seconds: 2 * (attempt + 1)));
      }
    }
  }

  Future<Map<String, dynamic>> user() async => Map<String, dynamic>.from(await _req('GET', '/user') as Map);

  Future<Map<String, dynamic>?> repo(String owner, String name) async {
    try {
      return Map<String, dynamic>.from(await _req('GET', '/repos/$owner/$name') as Map);
    } on GhError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> createRepo(String name, {required bool private}) async =>
      Map<String, dynamic>.from(await _req('POST', '/user/repos', body: {
        'name': name,
        'private': private,
        'auto_init': true,
        'description': 'Uploaded with Gitdrop',
      }) as Map);

  Future<String?> refSha(String owner, String repo, String branch) async {
    try {
      final j = await _req('GET', '/repos/$owner/$repo/git/ref/heads/$branch') as Map;
      return (j['object'] as Map)['sha'] as String;
    } on GhError catch (e) {
      if (e.status == 404 || e.status == 409) return null;
      rethrow;
    }
  }

  Future<bool> isEmpty(String owner, String repo) async {
    try {
      await _req('GET', '/repos/$owner/$repo/commits?per_page=1');
      return false;
    } on GhError catch (e) {
      if (e.status == 409) return true;
      rethrow;
    }
  }

  Future<void> initEmpty(String owner, String repo, String branch) => _req('PUT', '/repos/$owner/$repo/contents/README.md',
      body: {'message': 'Initialize repository', 'content': base64Encode(utf8.encode('# $repo\n')), 'branch': branch});

  Future<void> createRef(String owner, String repo, String ref, String sha) =>
      _req('POST', '/repos/$owner/$repo/git/refs', body: {'ref': ref, 'sha': sha});

  Future<String> commitTree(String owner, String repo, String sha) async {
    final j = await _req('GET', '/repos/$owner/$repo/git/commits/$sha') as Map;
    return (j['tree'] as Map)['sha'] as String;
  }

  Future<String> blob(String owner, String repo, List<int> bytes) async {
    final j = await _req('POST', '/repos/$owner/$repo/git/blobs',
        body: {'content': base64Encode(bytes), 'encoding': 'base64'}) as Map;
    return j['sha'] as String;
  }

  Future<String> tree(String owner, String repo, List<Map<String, String>> entries, String? base) async {
    final j = await _req('POST', '/repos/$owner/$repo/git/trees',
        body: {'tree': entries, if (base != null) 'base_tree': base}) as Map;
    return j['sha'] as String;
  }

  Future<String> commit(String owner, String repo, String message, String tree, String parent) async {
    final j = await _req('POST', '/repos/$owner/$repo/git/commits',
        body: {'message': message, 'tree': tree, 'parents': [parent]}) as Map;
    return j['sha'] as String;
  }

  Future<void> moveBranch(String owner, String repo, String branch, String sha) =>
      _req('PATCH', '/repos/$owner/$repo/git/refs/heads/$branch', body: {'sha': sha, 'force': false});

  Future<void> setTag(String owner, String repo, String tag, String sha) async {
    try {
      await createRef(owner, repo, 'refs/tags/$tag', sha);
    } on GhError catch (e) {
      if (e.status != 422) rethrow;
      await _req('PATCH', '/repos/$owner/$repo/git/refs/tags/$tag', body: {'sha': sha, 'force': true});
    }
  }

  Future<List<Map<String, dynamic>>> workflows(String owner, String repo) async {
    final j = await _req('GET', '/repos/$owner/$repo/actions/workflows') as Map;
    return (j['workflows'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<void> dispatch(String owner, String repo, int id, String ref) =>
      _req('POST', '/repos/$owner/$repo/actions/workflows/$id/dispatches', body: {'ref': ref});

  Future<List<Map<String, dynamic>>> runs(String owner, String repo, String sha) async {
    final j = await _req('GET', '/repos/$owner/$repo/actions/runs?head_sha=$sha&per_page=20') as Map;
    return (j['workflow_runs'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }
}

class PushOptions {
  PushOptions({
    required this.repo,
    required this.private,
    required this.branch,
    required this.message,
    required this.mirror,
    this.tag,
  });
  final String repo;
  final bool private;
  final String branch;
  final String message;
  final bool mirror;
  final String? tag;
}

class PushResult {
  PushResult(this.owner, this.repo, this.branch, this.sha, this.files, this.skipped, this.hasWorkflows);
  final String owner, repo, branch, sha;
  final int files;
  final List<String> skipped;
  final bool hasWorkflows;
  String get repoUrl => 'https://github.com/$owner/$repo';
  String get commitUrl => '$repoUrl/commit/$sha';
  String get actionsUrl => '$repoUrl/actions';
}

typedef Progress = void Function(String stage, double? value);

class _Item {
  _Item(this.path, this.file);
  final String path;
  final ArchiveFile file;
}

String sanitizeRepoName(String s) {
  var r = s.replaceAll(RegExp(r'\.zip$', caseSensitive: false), '');
  r = r.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  return r.isEmpty ? 'my-project' : r;
}

Future<PushResult> pushZip(GitHub gh, String owner, String zipPath, PushOptions o, Progress onProgress) async {
  onProgress('Reading zip\u2026', null);
  final archive = ZipDecoder().decodeBytes(await File(zipPath).readAsBytes());

  final items = <_Item>[];
  for (final f in archive.files) {
    if (!f.isFile) continue;
    var n = f.name.replaceAll('\\', '/');
    while (n.startsWith('./') || n.startsWith('/')) {
      n = n.startsWith('./') ? n.substring(2) : n.substring(1);
    }
    final segs = n.split('/');
    if (n.isEmpty || segs.contains('..') || segs.contains('__MACOSX') || segs.contains('.git')) continue;
    final last = segs.last;
    if (last == '.DS_Store' || last == 'Thumbs.db') continue;
    items.add(_Item(n, f));
  }
  if (items.isEmpty) throw GhError(0, 'The zip has no files to upload.');

  // Strip a single wrapper folder (e.g. project-main/...).
  final roots = items.map((e) => e.path.split('/').first).toSet();
  final allNested = items.every((e) => e.path.contains('/'));
  final strip = roots.length == 1 && allNested;
  final entries = [
    for (final i in items) _Item(strip ? i.path.substring(i.path.indexOf('/') + 1) : i.path, i.file),
  ];
  final hasWorkflows = entries.any((e) => e.path.startsWith('.github/workflows/'));

  onProgress('Preparing repository\u2026', null);
  final repoName = o.repo;
  var info = await gh.repo(owner, repoName);
  if (info == null) {
    info = await gh.createRepo(repoName, private: o.private);
    await Future.delayed(const Duration(seconds: 2));
  }
  var head = await gh.refSha(owner, repoName, o.branch);
  if (head == null) {
    if (await gh.isEmpty(owner, repoName)) {
      await gh.initEmpty(owner, repoName, o.branch);
      head = await gh.refSha(owner, repoName, o.branch);
    } else {
      final def = (info['default_branch'] ?? 'main').toString();
      final defSha = await gh.refSha(owner, repoName, def);
      if (defSha == null) throw GhError(0, 'Could not find the default branch.');
      await gh.createRef(owner, repoName, 'refs/heads/${o.branch}', defSha);
      head = defSha;
    }
  }
  if (head == null) throw GhError(0, 'Could not prepare the branch.');
  final baseTree = await gh.commitTree(owner, repoName, head);

  // Upload blobs, 4 at a time.
  final skipped = <String>[];
  final treeEntries = <Map<String, String>>[];
  final queue = List<_Item>.from(entries);
  var done = 0;
  final total = queue.length;
  Future<void> worker() async {
    while (queue.isNotEmpty) {
      final it = queue.removeLast();
      final bytes = it.file.content as List<int>;
      if (bytes.length > 95 * 1024 * 1024) {
        skipped.add('${it.path} (over 95 MB)');
      } else {
        final sha = await gh.blob(owner, repoName, bytes);
        treeEntries.add({
          'path': it.path,
          'mode': (it.file.mode & 0x40) != 0 ? '100755' : '100644',
          'type': 'blob',
          'sha': sha,
        });
      }
      it.file.clear();
      done++;
      onProgress('Uploading files $done / $total', done / total);
    }
  }

  await Future.wait(List.generate(4, (_) => worker()));
  if (treeEntries.isEmpty) throw GhError(0, 'Nothing could be uploaded.');

  onProgress('Creating commit\u2026', null);
  String? base = o.mirror ? null : baseTree;
  for (var i = 0; i < treeEntries.length; i += 1000) {
    final chunk = treeEntries.sublist(i, i + 1000 > treeEntries.length ? treeEntries.length : i + 1000);
    base = await gh.tree(owner, repoName, chunk, base);
  }
  final commitSha = await gh.commit(owner, repoName, o.message, base!, head);
  await gh.moveBranch(owner, repoName, o.branch, commitSha);

  if (o.tag != null && o.tag!.isNotEmpty) {
    onProgress('Tagging ${o.tag}\u2026', null);
    await gh.setTag(owner, repoName, o.tag!, commitSha);
  }
  onProgress('Done', 1);
  return PushResult(owner, repoName, o.branch, commitSha, treeEntries.length, skipped, hasWorkflows);
}

// ---------------------------------------------------------------- store

class HistoryItem {
  HistoryItem(this.repo, this.url, this.files, this.time);
  final String repo, url;
  final int files, time;
  Map<String, dynamic> toJson() => {'r': repo, 'u': url, 'f': files, 't': time};
  factory HistoryItem.fromJson(Map<String, dynamic> j) =>
      HistoryItem(j['r'] as String, j['u'] as String, j['f'] as int, j['t'] as int);
}

class Store extends ChangeNotifier {
  late SharedPreferences prefs;
  String? token;
  String? login;
  ThemeMode themeMode = ThemeMode.system;
  List<HistoryItem> history = [];

  Future<void> init() async {
    prefs = await SharedPreferences.getInstance();
    token = prefs.getString('token');
    login = prefs.getString('login');
    themeMode = ThemeMode.values.byName(prefs.getString('theme') ?? 'system');
    try {
      history = (jsonDecode(prefs.getString('history') ?? '[]') as List)
          .map((e) => HistoryItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {}
  }

  GitHub? get gh => token == null ? null : GitHub(token!);

  Future<void> saveToken(String t, String l) async {
    token = t;
    login = l;
    await prefs.setString('token', t);
    await prefs.setString('login', l);
    notifyListeners();
  }

  Future<void> signOut() async {
    token = null;
    login = null;
    await prefs.remove('token');
    await prefs.remove('login');
    notifyListeners();
  }

  void setTheme(ThemeMode m) {
    themeMode = m;
    prefs.setString('theme', m.name);
    notifyListeners();
  }

  Future<void> addHistory(HistoryItem h) async {
    history.insert(0, h);
    if (history.length > 100) history = history.sublist(0, 100);
    await prefs.setString('history', jsonEncode(history.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  Future<void> clearHistory() async {
    history = [];
    await prefs.remove('history');
    notifyListeners();
  }
}

final store = Store();
