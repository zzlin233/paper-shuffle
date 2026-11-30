import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'design.dart';
import 'forms.dart';

class PaperDetail extends StatefulWidget {
  final PaperApi api;
  final Json summary;
  final int revision;
  final Future<void> Function() onChange, onSessionExpired;
  final Future<void> Function(Json) resolve, experiment;
  const PaperDetail({
    super.key,
    required this.api,
    required this.summary,
    required this.revision,
    required this.onChange,
    required this.resolve,
    required this.experiment,
    required this.onSessionExpired,
  });
  @override
  State<PaperDetail> createState() => _PaperDetailState();
}

class _PaperDetailState extends State<PaperDetail> with WidgetsBindingObserver {
  late Json paper = widget.summary;
  List<Json> exchanges = [], predictions = [];
  final question = TextEditingController();
  final pdfController = PdfViewerController();
  Timer? pdfCheck;
  Future<Uint8List>? pdfBytes;
  int? inlinePdfPage;
  int tab = 0, loadSequence = 0;
  bool busy = false, asking = false;
  String? error;
  String get id => valueOf(widget.summary, 'id');
  String get path => '/papers/$id';
  PaperApi get api => widget.api;
  bool get revealed => paper['revealed'] == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void didUpdateWidget(covariant PaperDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) load();
  }

  @override
  void dispose() {
    pdfCheck?.cancel();
    question.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> load() async {
    final sequence = ++loadSequence;
    try {
      final result = await api.get(path);
      if (!mounted || sequence != loadSequence) return;
      setState(() {
        paper = result;
        error = null;
      });
      pdfCheck?.cancel();
      if (result['pdf_status'] == 'queued') {
        pdfCheck = Timer(const Duration(seconds: 3), load);
      }
      if (result['revealed'] != true) return;
      final history = await Future.wait<dynamic>([
        api.request('GET', '$path/predictions'),
        api.request('GET', '$path/chat'),
      ]);
      if (!mounted || sequence != loadSequence) return;
      setState(() {
        predictions = records(history.first);
        exchanges = records(history.last);
      });
    } catch (failure) {
      if (!mounted || sequence != loadSequence) return;
      if (failure is ApiError && failure.status == 401) {
        await widget.onSessionExpired();
      } else {
        setState(() => error = failure.toString());
      }
    }
  }

  Future<void> afterChange() async {
    await load();
    if (mounted) await widget.onChange();
  }

  Future<void> predict() async {
    final done = await entryForm(
      context,
      title: '提交读前预测',
      fields: predictionFields(false),
      probability: true,
      action: '保存并揭晓',
      save: (data, key) => api.post('/predictions', {
        ...data,
        'kind': 'reading',
        'paper_version_id': id,
        'direction_id': widget.summary['direction_id'],
      }, key),
    );
    if (done == true && mounted) await afterChange();
  }

  Future<void> skip() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('标记为已读'),
        content: const Text('揭晓后，这篇论文将不再接受读前预测。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('揭晓论文'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await update(() => api.post('$path/reveal'));
  }

  Future<void> update(Future<dynamic> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await task();
      if (mounted) await afterChange();
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> upload() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'PDF',
            extensions: ['pdf'],
            mimeTypes: ['application/pdf'],
          ),
        ],
      );
      if (file == null || !mounted) return;
      if (await file.length() > 20 * 1024 * 1024) {
        setState(() => error = 'PDF 不能超过 20 MB');
        return;
      }
      if (mounted) {
        await update(
          () async => api.upload(id, file.name, await file.readAsBytes()),
        );
      }
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    }
  }

  Future<void> openPdf({required bool inline, int at = 1}) async {
    if (inline) {
      if (inlinePdfPage != null && pdfController.isReady) {
        await pdfController.goToPage(pageNumber: at);
      } else {
        setState(() {
          pdfBytes ??= api.bytes('$path/pdf');
          inlinePdfPage = at;
        });
      }
      return;
    }
    final future = pdfBytes ??= api.bytes('$path/pdf');
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: 1000,
          height: MediaQuery.sizeOf(context).height - 40,
          child: pdfPane(
            future: future,
            at: at,
            close: () => Navigator.pop(context),
          ),
        ),
      ),
    );
    if (mounted && inlinePdfPage == null) pdfBytes = null;
  }

  Widget pdfPane({
    required Future<Uint8List> future,
    required int at,
    required VoidCallback close,
    PdfViewerController? controller,
  }) => ColoredBox(
    color: page,
    child: Column(
      children: [
        ListTile(
          title: Text(
            valueOf(paper, 'title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            tooltip: '关闭 PDF',
            onPressed: close,
            icon: const Icon(LucideIcons.x),
          ),
        ),
        Expanded(
          child: FutureBuilder<Uint8List>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const EmptyState(LucideIcons.fileWarning, '无法加载 PDF');
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              return PdfViewer.data(
                snapshot.data!,
                sourceName: '$id.pdf',
                controller: controller,
                initialPageNumber: at,
              );
            },
          ),
        ),
      ],
    ),
  );

  Future<void> ask([String? override]) async {
    final text = override ?? question.text.trim();
    if (text.isEmpty || asking) return;
    setState(() {
      asking = true;
      error = null;
    });
    try {
      final response = await api.ask(id, text);
      if (!mounted) return;
      if (override == null && question.text.trim() == text) question.clear();
      setState(() {
        if (!exchanges.any((item) => item['id'] == response['id'])) {
          exchanges = [...exchanges, response];
        }
      });
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => asking = false);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final inline = constraints.maxWidth >= 680;
      final showingPdf = inline && inlinePdfPage != null;
      final padding = constraints.maxWidth < 480 || showingPdf ? 18.0 : 32.0;
      final column = ListView(
        padding: EdgeInsets.fromLTRB(padding, 26, padding, 29),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Tag(switch (paper['source']) {
                'arxiv' => 'arXiv',
                'demo' => '演示论文',
                _ => '手动添加',
              }),
              for (final tag in (paper['categories'] as List? ?? []).take(4))
                Text(
                  tag.toString(),
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              Text(
                '${dateLabel(valueOf(paper, 'published_at'))}  ·  v${paper['version']}',
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 13),
          Text(
            valueOf(paper, 'title'),
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: showingPdf ? 23 : 29,
              height: 1.18,
            ),
          ),
          const SizedBox(height: 21),
          if (error != null) ...[
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            TextButton(onPressed: load, child: const Text('刷新论文')),
          ],
          if (!revealed) ...[
            const Divider(),
            const SizedBox(height: 20),
            Row(
              children: [
                Container(
                  width: 45,
                  height: 45,
                  decoration: BoxDecoration(
                    color: greenWash,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: const Icon(
                    LucideIcons.bookOpenCheck,
                    color: darkGreen,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '读前预测',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const Icon(LucideIcons.lockKeyhole, color: muted, size: 17),
              ],
            ),
            const SizedBox(height: 15),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: busy ? null : predict,
                  icon: const Icon(LucideIcons.pencil, size: 16),
                  label: const Text('写下预测'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : skip,
                  icon: const Icon(LucideIcons.eye, size: 16),
                  label: const Text('标记为已读'),
                ),
              ],
            ),
            const SizedBox(height: 21),
            const Divider(),
            const SizedBox(height: 13),
            const Text(
              '摘要与问答待揭晓',
              style: TextStyle(color: muted, fontSize: 13),
            ),
          ] else ...[
            SegmentedButton<int>(
              showSelectedIcon: false,
              selected: {tab},
              segments: const [
                ButtonSegment(value: 0, label: Text('原文')),
                ButtonSegment(value: 1, label: Text('问答')),
                ButtonSegment(value: 2, label: Text('关联预测')),
              ],
              onSelectionChanged: (values) =>
                  setState(() => tab = values.first),
            ),
            const SizedBox(height: 18),
            if (tab == 0) ...reading(inline),
            if (tab == 1) ...chat(inline),
            if (tab == 2)
              if (predictions.isEmpty)
                const EmptyState(LucideIcons.notebookPen, '暂无关联预测')
              else
                for (final entry in predictions)
                  PredictionTile(
                    entry,
                    onResolve: (entry) async {
                      await widget.resolve(entry);
                      if (mounted) await load();
                    },
                    onExperiment: (entry) async {
                      await widget.experiment(entry);
                      if (mounted) await load();
                    },
                  ),
          ],
        ],
      );
      return ColoredBox(
        color: white,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 45, child: column),
            if (showingPdf) ...[
              const VerticalDivider(width: 1),
              Expanded(
                flex: 55,
                child: pdfPane(
                  future: pdfBytes!,
                  at: inlinePdfPage!,
                  controller: pdfController,
                  close: () => setState(() {
                    inlinePdfPage = null;
                    pdfBytes = null;
                  }),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );

  List<Widget> reading(bool inline) {
    final status = valueOf(paper, 'pdf_status');
    final authors = (paper['authors'] as List? ?? []).join('，');
    return [
      if (authors.isNotEmpty) ...[
        Text(authors, style: const TextStyle(color: muted)),
        const SizedBox(height: 11),
      ],
      Wrap(
        spacing: 7,
        runSpacing: 7,
        children: [
          if (valueOf(paper, 'url').isNotEmpty)
            OutlinedButton.icon(
              onPressed: () => launchUrl(
                Uri.parse(valueOf(paper, 'url')),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(LucideIcons.externalLink, size: 16),
              label: const Text('原文链接'),
            ),
          if (const ['ready', 'scanned', 'queued'].contains(status))
            OutlinedButton.icon(
              onPressed: () => openPdf(inline: inline),
              icon: const Icon(LucideIcons.fileText, size: 16),
              label: const Text('打开 PDF'),
            ),
          if (const ['none', 'failed'].contains(status))
            OutlinedButton.icon(
              onPressed: busy ? null : upload,
              icon: const Icon(LucideIcons.upload, size: 16),
              label: const Text('上传 PDF'),
            ),
        ],
      ),
      if (status == 'queued')
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('正在提取 PDF 文本'),
        ),
      if (status == 'scanned')
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('扫描件可阅读，全文检索需要文本层'),
        ),
      if (status == 'failed')
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('无法解析此 PDF，可重新上传'),
        ),
      const SizedBox(height: 18),
      Text('摘要', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 9),
      SelectableText(
        valueOf(paper, 'abstract').isEmpty
            ? '暂无摘要'
            : valueOf(paper, 'abstract'),
      ),
    ];
  }

  List<Widget> chat(bool inline) {
    final enabled = paper['llm_enabled'] == true;
    return [
      if (paper['pdf_status'] != 'ready')
        const Align(alignment: Alignment.centerLeft, child: Tag('摘要问答')),
      if (!enabled)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Text('尚未配置模型'),
        ),
      for (final exchange in exchanges) ...[
        const SizedBox(height: 12),
        Text(
          valueOf(exchange, 'question'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 6),
        answer(exchange['answer'] as Json, inline),
        const Divider(),
      ],
      const SizedBox(height: 12),
      TextField(
        controller: question,
        enabled: enabled && !asking,
        maxLines: 3,
        maxLength: 2000,
        decoration: const InputDecoration(
          labelText: '向这篇论文提问',
          alignLabelWithHint: true,
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 7,
        children: [
          FilledButton.icon(
            onPressed: enabled && !asking ? ask : null,
            icon: const Icon(LucideIcons.send, size: 16),
            label: Text(asking ? '检索中…' : '发送'),
          ),
          OutlinedButton.icon(
            onPressed: enabled && !asking
                ? () => ask('检查当前资料中的基线、消融实验和实验条件。哪些对照可从原文确认，哪些仍需查证？')
                : null,
            icon: const Icon(LucideIcons.listChecks, size: 16),
            label: const Text('检查缺失对照'),
          ),
        ],
      ),
    ];
  }

  Widget answer(Json data, bool inline) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (key, label) in [
        ('reported', '作者报告'),
        ('inference', '模型推断'),
        ('insufficient', '证据不足'),
      ])
        if (valueOf(data, key).isNotEmpty) ...[
          const SizedBox(height: 7),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          SelectableText(valueOf(data, key)),
        ],
      for (final citation in records(data['citations']))
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextButton(
                onPressed: () {
                  if (citation['page'] is int) {
                    openPdf(inline: inline, at: citation['page'] as int);
                  } else {
                    setState(() => tab = 0);
                  }
                },
                child: Text(
                  citation['page'] == null ? '摘要' : '第 ${citation['page']} 页',
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SelectableText(
                    valueOf(citation, 'quote'),
                    style: const TextStyle(color: muted),
                  ),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

class PredictionTile extends StatelessWidget {
  final Json entry;
  final Future<void> Function(Json) onResolve, onExperiment;
  final Future<void> Function(String)? onPaper;
  const PredictionTile(
    this.entry, {
    super.key,
    required this.onResolve,
    required this.onExperiment,
    this.onPaper,
  });

  @override
  Widget build(BuildContext context) {
    final kind = valueOf(entry, 'kind');
    final history = records(entry['resolutions']);
    final outcome = history.isEmpty ? '' : valueOf(history.last, 'outcome');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
          side: const BorderSide(color: line),
        ),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 13),
          shape: const Border(),
          collapsedShape: const Border(),
          leading: const Icon(
            LucideIcons.notebookPen,
            size: 18,
            color: darkGreen,
          ),
          title: Text(
            valueOf(entry, 'proposition'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${kind == 'reading' ? '读前' : '实验'} · ${entry['probability']}% · ${dateLabel(valueOf(entry, 'created_at'))}',
                ),
                Tag(
                  outcomeLabel(outcome, kind),
                  color: outcome.isEmpty ? amber : darkGreen,
                  background: outcome.isEmpty ? amberWash : greenWash,
                ),
              ],
            ),
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (key, label) in [
                    ('reason', '预测理由'),
                    ('baseline', '对照基线'),
                    ('conditions', '实验条件'),
                    ('metric', '指标'),
                    ('threshold', '判定阈值'),
                    ('due_on', '计划回填日'),
                  ])
                    if (valueOf(entry, key).isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        label,
                        style: const TextStyle(
                          color: muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SelectableText(valueOf(entry, key)),
                    ],
                  for (final item in history) ...[
                    const SizedBox(height: 11),
                    Text(
                      '回填 ${item['revision']} · ${outcomeLabel(valueOf(item, 'outcome'), kind)} · ${dateLabel(valueOf(item, 'created_at'))}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    SelectableText(valueOf(item, 'evidence')),
                    if (valueOf(item, 'reflection').isNotEmpty)
                      SelectableText('下次补什么：${item['reflection']}'),
                    if (valueOf(item, 'evidence_url').isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          icon: const Icon(LucideIcons.externalLink, size: 14),
                          onPressed: () => launchUrl(
                            Uri.parse(valueOf(item, 'evidence_url')),
                            mode: LaunchMode.externalApplication,
                          ),
                          label: const Text('查看证据链接'),
                        ),
                      ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => onResolve(entry),
                        icon: const Icon(LucideIcons.clipboardCheck, size: 16),
                        label: Text(history.isEmpty ? '回填结果' : '追加更正'),
                      ),
                      if (onPaper != null &&
                          valueOf(entry, 'paper_version_id').isNotEmpty)
                        OutlinedButton.icon(
                          onPressed: () =>
                              onPaper!(valueOf(entry, 'paper_version_id')),
                          icon: const Icon(LucideIcons.fileText, size: 16),
                          label: const Text('查看原论文'),
                        ),
                      if (kind == 'reading' && outcome == 'insufficient')
                        FilledButton.icon(
                          onPressed: () => onExperiment(entry),
                          icon: const Icon(LucideIcons.flaskConical, size: 16),
                          label: const Text('转为实验预测'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
