import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'core.dart';

Future<void> openUrl(String u) => launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication);

String fmtBytes(int b) {
  if (b < 1024) return '$b B';
  const u = ['KB', 'MB', 'GB'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(1)} ${u[i]}';
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late int tab = store.token == null ? 2 : 0;

  @override
  Widget build(BuildContext context) {
    const pages = [UploadPage(), HistoryPage(), SettingsPage()];
    return Scaffold(
      body: SafeArea(child: IndexedStack(index: tab, children: pages)),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.rocket_launch_outlined), selectedIcon: Icon(Icons.rocket_launch), label: 'Ship'),
          NavigationDestination(icon: Icon(Icons.history), label: 'History'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ upload

class UploadPage extends StatefulWidget {
  const UploadPage({super.key});
  @override
  State<UploadPage> createState() => _UploadPageState();
}

class _UploadPageState extends State<UploadPage> {
  String? zipPath;
  int zipSize = 0;
  final repo = TextEditingController();
  final branch = TextEditingController(text: 'main');
  final message = TextEditingController(text: 'Upload via Gitdrop');
  final tag = TextEditingController();
  bool private = true;
  bool mirror = false;
  bool running = false;
  String stage = '';
  double? prog;
  String? error;
  PushResult? result;
  List<Map<String, dynamic>> runs = [];
  Timer? _poll;
  int _pollTicks = 0;

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _pick() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
    final f = r?.files.single;
    if (f?.path == null) return;
    setState(() {
      zipPath = f!.path;
      zipSize = f.size;
      if (repo.text.trim().isEmpty || result != null) repo.text = sanitizeRepoName(p.basename(f.path!));
      result = null;
      error = null;
      runs = [];
    });
  }

  Future<void> _go() async {
    final gh = store.gh;
    if (gh == null || store.login == null) return;
    if (zipPath == null) {
      setState(() => error = 'Choose a zip first.');
      return;
    }
    final name = sanitizeRepoName(repo.text.trim());
    repo.text = name;
    setState(() {
      running = true;
      error = null;
      result = null;
      runs = [];
      stage = 'Starting\u2026';
      prog = null;
    });
    try {
      final res = await pushZip(
        gh,
        store.login!,
        zipPath!,
        PushOptions(
          repo: name,
          private: private,
          branch: branch.text.trim().isEmpty ? 'main' : branch.text.trim(),
          message: message.text.trim().isEmpty ? 'Upload via Gitdrop' : message.text.trim(),
          mirror: mirror,
          tag: tag.text.trim().isEmpty ? null : tag.text.trim(),
        ),
        (s, v) {
          if (mounted) setState(() {
            stage = s;
            prog = v;
          });
        },
      );
      await store.addHistory(HistoryItem('${res.owner}/${res.repo}', res.commitUrl, res.files, DateTime.now().millisecondsSinceEpoch));
      if (mounted) setState(() => result = res);
      _startPolling(res);
    } on GhError catch (e) {
      var m = e.message;
      if (e.status == 404 || (e.status == 403 && m.toLowerCase().contains('workflow'))) {
        m += '\n\nIf the zip contains .github/workflows, your token needs the "workflow" permission.';
      }
      if (mounted) setState(() => error = m);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  void _startPolling(PushResult r) {
    _poll?.cancel();
    _pollTicks = 0;
    Future<void> tick() async {
      _pollTicks++;
      try {
        final l = await store.gh!.runs(r.owner, r.repo, r.sha);
        if (!mounted) return;
        setState(() => runs = l);
        final finished = l.isNotEmpty && l.every((e) => e['status'] == 'completed');
        if (finished || _pollTicks > 400) _poll?.cancel();
      } catch (_) {}
    }

    tick();
    _poll = Timer.periodic(const Duration(seconds: 6), (_) => tick());
  }

  Future<void> _runWorkflow() async {
    final r = result!;
    try {
      final wfs = await store.gh!.workflows(r.owner, r.repo);
      if (!mounted) return;
      if (wfs.isEmpty) {
        _snack('This repo has no workflows.');
        return;
      }
      final pick = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final w in wfs)
              ListTile(
                leading: const Icon(Icons.play_circle_outline),
                title: Text(w['name'].toString()),
                subtitle: Text(w['path'].toString()),
                onTap: () => Navigator.pop(c, w),
              ),
          ]),
        ),
      );
      if (pick == null) return;
      await store.gh!.dispatch(r.owner, r.repo, pick['id'] as int, r.branch);
      _snack('Workflow started.');
      Future.delayed(const Duration(seconds: 5), () {
        if (mounted) _startPolling(r);
      });
    } on GhError catch (e) {
      _snack(e.message.contains('workflow_dispatch') ? 'That workflow has no manual trigger (workflow_dispatch).' : e.message);
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (store.token == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.vpn_key_outlined, size: 56, color: cs.primary),
            const SizedBox(height: 12),
            const Text('Connect your GitHub account in Settings first.', textAlign: TextAlign.center),
          ]),
        ),
      );
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
      Text('Gitdrop', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
      Text('Signed in as ${store.login}', style: TextStyle(color: cs.onSurfaceVariant)),
      const SizedBox(height: 16),
      InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: running ? null : _pick,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
          decoration: BoxDecoration(
            color: cs.primary.withAlpha(zipPath == null ? 18 : 30),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: cs.primary.withAlpha(110), width: 1.5),
          ),
          child: Column(children: [
            Icon(zipPath == null ? Icons.folder_zip_outlined : Icons.check_circle_outline, size: 44, color: cs.primary),
            const SizedBox(height: 8),
            Text(zipPath == null ? 'Choose a zip file' : p.basename(zipPath!),
                textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
            if (zipPath != null) Text(fmtBytes(zipSize), style: TextStyle(color: cs.onSurfaceVariant)),
          ]),
        ),
      ),
      const SizedBox(height: 16),
      TextField(
        controller: repo,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'Repository name', prefixIcon: Icon(Icons.inventory_2_outlined)),
      ),
      const SizedBox(height: 4),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Private repository'),
        subtitle: const Text('Only used when a new repo is created'),
        value: private,
        onChanged: (v) => setState(() => private = v),
      ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('Advanced'),
        childrenPadding: const EdgeInsets.only(bottom: 8),
        children: [
          TextField(controller: branch, autocorrect: false, decoration: const InputDecoration(labelText: 'Branch')),
          const SizedBox(height: 12),
          TextField(controller: message, decoration: const InputDecoration(labelText: 'Commit message')),
          const SizedBox(height: 12),
          TextField(
            controller: tag,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Release tag (optional, e.g. v1.0.0)', helperText: 'Starts workflows that run on tags'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Mirror mode'),
            subtitle: const Text('Delete repo files that are not in the zip'),
            value: mirror,
            onChanged: (v) => setState(() => mirror = v),
          ),
        ],
      ),
      const SizedBox(height: 8),
      FilledButton.icon(
        onPressed: running ? null : _go,
        icon: running
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.rocket_launch),
        label: Padding(padding: const EdgeInsets.symmetric(vertical: 14), child: Text(running ? 'Working\u2026' : 'Upload to GitHub')),
      ),
      if (running) ...[
        const SizedBox(height: 16),
        Text(stage),
        const SizedBox(height: 6),
        LinearProgressIndicator(value: prog, borderRadius: BorderRadius.circular(4)),
        const SizedBox(height: 4),
        Text('Keep the app open until this finishes.', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
      ],
      if (error != null) ...[
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: cs.errorContainer, borderRadius: BorderRadius.circular(14)),
          child: Text(error!, style: TextStyle(color: cs.onErrorContainer)),
        ),
      ],
      if (result != null) _resultCard(context, result!),
    ]);
  }

  Widget _resultCard(BuildContext context, PushResult r) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 18),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.check_circle, color: cs.primary),
            const SizedBox(width: 8),
            Expanded(child: Text('Uploaded ${r.files} files to ${r.owner}/${r.repo}', style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          if (r.skipped.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Skipped: ${r.skipped.join(', ')}', style: TextStyle(color: cs.error, fontSize: 12)),
          ],
          const SizedBox(height: 12),
          Text('Workflow runs', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          if (runs.isEmpty)
            Text(r.hasWorkflows ? 'Waiting for GitHub to start the workflow\u2026' : 'No workflow ran for this commit yet.',
                style: TextStyle(color: cs.onSurfaceVariant)),
          for (final w in runs)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: _statusIcon(w),
              title: Text(w['name'].toString()),
              subtitle: Text(w['status'] == 'completed' ? w['conclusion'].toString() : w['status'].toString()),
              onTap: () => openUrl(w['html_url'].toString()),
            ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(onPressed: () => openUrl(r.repoUrl), icon: const Icon(Icons.open_in_new, size: 18), label: const Text('Repo')),
            OutlinedButton.icon(onPressed: () => openUrl(r.actionsUrl), icon: const Icon(Icons.bolt, size: 18), label: const Text('Actions')),
            OutlinedButton.icon(onPressed: () => openUrl('${r.repoUrl}/releases'), icon: const Icon(Icons.download_outlined, size: 18), label: const Text('Releases')),
            FilledButton.tonalIcon(onPressed: _runWorkflow, icon: const Icon(Icons.play_arrow, size: 18), label: const Text('Run workflow')),
          ]),
        ]),
      ),
    );
  }

  Widget _statusIcon(Map<String, dynamic> w) {
    if (w['status'] != 'completed') {
      return const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2));
    }
    return switch (w['conclusion']) {
      'success' => const Icon(Icons.check_circle, color: Color(0xFF2E9E6B)),
      'failure' => const Icon(Icons.cancel, color: Color(0xFFE5484D)),
      _ => const Icon(Icons.remove_circle_outline),
    };
  }
}

// ----------------------------------------------------------------- history

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          child: Row(children: [
            Expanded(child: Text('History', style: Theme.of(c).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800))),
            if (store.history.isNotEmpty) TextButton(onPressed: store.clearHistory, child: const Text('Clear')),
          ]),
        ),
        Expanded(
          child: store.history.isEmpty
              ? const Center(child: Text('Nothing shipped yet.'))
              : ListView(children: [
                  for (final h in store.history)
                    ListTile(
                      leading: const Icon(Icons.commit),
                      title: Text(h.repo),
                      subtitle: Text('${h.files} files \u2022 ${DateFormat('d MMM yyyy, h:mm a').format(DateTime.fromMillisecondsSinceEpoch(h.time))}'),
                      onTap: () => openUrl(h.url),
                    ),
                ]),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- settings

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final tokenCtl = TextEditingController();
  bool busy = false;
  bool hide = true;
  String? error;

  Future<void> _save() async {
    final t = tokenCtl.text.trim();
    if (t.isEmpty) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final u = await GitHub(t).user();
      await store.saveToken(t, u['login'].toString());
      tokenCtl.clear();
    } on GhError catch (e) {
      setState(() => error = e.status == 401 ? 'GitHub rejected this token.' : e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        Text('Settings', style: Theme.of(c).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('GitHub', style: Theme.of(c).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (store.token != null) ...[
                Row(children: [
                  Icon(Icons.verified_user_outlined, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Connected as ${store.login}')),
                  TextButton(onPressed: store.signOut, child: const Text('Disconnect')),
                ]),
              ] else ...[
                const Text('Paste a GitHub personal access token with the "repo" and "workflow" permissions.'),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => openUrl('https://github.com/settings/tokens/new?scopes=repo,workflow&description=Gitdrop'),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Create token on GitHub'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: tokenCtl,
                  obscureText: hide,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'Access token',
                    prefixIcon: const Icon(Icons.key_outlined),
                    suffixIcon: IconButton(
                      icon: Icon(hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                      onPressed: () => setState(() => hide = !hide),
                    ),
                  ),
                ),
                if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: cs.error))),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: busy ? null : _save,
                  child: Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(busy ? 'Checking\u2026' : 'Connect')),
                ),
              ],
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Appearance', style: Theme.of(c).textTheme.titleMedium),
              const SizedBox(height: 12),
              SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_outlined), label: Text('Light')),
                  ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_outlined), label: Text('Dark')),
                  ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto_outlined), label: Text('Auto')),
                ],
                selected: {store.themeMode},
                onSelectionChanged: (s) => store.setTheme(s.first),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 20),
        Center(child: Text('Gitdrop 1.0 \u2022 not affiliated with GitHub', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12))),
      ]),
    );
  }
}
