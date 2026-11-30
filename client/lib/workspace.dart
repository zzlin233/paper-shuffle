import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'api.dart';
import 'design.dart';
import 'forms.dart';
import 'paper.dart';

const destinations = [
  (title: '每日论文', icon: LucideIcons.library),
  (title: '预测台账', icon: LucideIcons.notebookPen),
  (title: '复盘', icon: LucideIcons.chartNoAxesCombined),
  (title: '研究方向', icon: LucideIcons.slidersHorizontal),
];

class Workspace extends StatefulWidget {
  final PaperApi api;
  final String username;
  final bool demo;
  final Future<void> Function({bool revoke}) signOut;
  const Workspace(
    this.api, {
    super.key,
    required this.username,
    required this.demo,
    required this.signOut,
  });

  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> with WidgetsBindingObserver {
  int current = 0;
  String direction = '', kind = '';
  Json feed = {}, review = {};
  Json? selected;
  int revision = 0, loadSequence = 0;
  bool loading = true;
  String? error;
  PaperApi get api => widget.api;
  List<Json> get sections => records(feed['sections']);
  List<Json> get directions =>
      sections.map((row) => row['direction'] as Json).toList();
  List<Json> get visibleSections => sections
      .where(
        (row) =>
            direction.isEmpty || (row['direction'] as Json)['id'] == direction,
      )
      .toList();
  List<Json> get manual =>
      records(feed['manual'])
          .where((row) => direction.isEmpty || row['direction_id'] == direction)
          .toList();
  List<Json> get allPapers => [
    for (final section in visibleSections) ...records(section['items']),
    ...manual,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  Future<void> refresh() async {
    final sequence = ++loadSequence;
    try {
      final values = await Future.wait([
        api.get('/feed'),
        api.get('/review', {
          'days': current == 2 ? '90' : '36500',
          if (direction.isNotEmpty && (current == 1 || current == 2))
            'direction_id': direction,
          if (kind.isNotEmpty && (current == 1 || current == 2)) 'kind': kind,
        }),
      ]);
      if (!mounted || sequence != loadSequence) return;
      setState(() {
        feed = values.first;
        review = values.last;
        error = null;
        loading = false;
        if (selected != null) {
          final updated = allPapers
              .where((item) => item['id'] == selected!['id'])
              .firstOrNull;
          if (updated != null) selected = updated;
        }
        revision++;
      });
    } catch (failure) {
      if (!mounted || sequence != loadSequence) return;
      if (failure is ApiError && failure.status == 401) {
        await widget.signOut(revoke: false);
        return;
      }
      setState(() {
        error = failure is ApiError ? failure.message : '无法连接服务，请检查网络后刷新';
        loading = false;
      });
    }
  }

  void showMessage(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  void navigate(int index) {
    if (index == current) return;
    setState(() {
      current = index;
      selected = null;
      direction = '';
      kind = '';
    });
    refresh();
  }

  void selectDirection(String value) {
    setState(() {
      direction = value;
      selected = null;
    });
    if (current == 1 || current == 2) refresh();
  }

  Future<void> editDirection([Json? item]) async {
    final result = await entryForm(
      context,
      title: item == null ? '新增研究方向' : '编辑研究方向',
      fields: [
        field('name', '方向名称'),
        field('categories', 'arXiv 分类，以逗号分隔'),
        field('keywords', '关键词，以逗号分隔', required: false),
      ],
      defaults: {
        ...?item,
        'categories': (item?['categories'] as List?)?.join(', ') ?? '',
        'keywords': (item?['keywords'] as List?)?.join(', ') ?? '',
      },
      toggle: true,
      save: (data, key) async {
        for (final name in ['categories', 'keywords']) {
          data[name] = valueOf(data, name)
              .split(RegExp('[,，\\n]+'))
              .map((value) => value.trim())
              .where((value) => value.isNotEmpty)
              .toList();
        }
        if (item == null) {
          await api.post('/directions', data, key);
        } else {
          await api.request('PUT', '/directions/${item['id']}', body: data);
        }
      },
    );
    if (result == true) await refresh();
  }

  Future<void> addPaper() async {
    final result = await entryForm(
      context,
      title: '手动添加论文',
      fields: [
        field('title', '论文标题'),
        field('url', '原文链接', required: false),
        field('published_on', '发表日期', required: false),
        field('abstract', '摘要', required: false, lines: 3),
      ],
      directions: directions,
      chooseDirection: true,
      defaults: {'direction_id': direction},
      save: (data, key) => api.post('/papers', data, key),
    );
    if (result == true) await refresh();
  }

  Future<void> experiment([Json? parent]) async {
    final result = await entryForm(
      context,
      title: '新建实验预测',
      fields: predictionFields(true),
      directions: directions,
      chooseDirection: true,
      probability: true,
      defaults: {
        'direction_id': parent?['direction_id'] ?? direction,
        if (parent != null) ...{
          'proposition': parent['proposition'],
          'reason': parent['reason'],
        },
      },
      save: (data, key) => api.post('/predictions', {
        ...data,
        'kind': 'experiment',
        if (parent != null) 'parent_id': parent['id'],
      }, key),
    );
    if (result == true) await refresh();
  }

  Future<void> resolve(Json entry) async {
    final result = await entryForm(
      context,
      title: '回填预测结果',
      resolutionKind: valueOf(entry, 'kind'),
      fields: [
        field('evidence', '实测结果或原文证据', lines: 3),
        field('evidence_url', '原文或实验记录链接', required: false),
        field('reflection', '下次补什么', required: false, lines: 2),
      ],
      save: (data, key) =>
          api.post('/predictions/${entry['id']}/resolutions', data, key),
    );
    if (result == true) await refresh();
  }

  void onOpen(Json paper, bool wide) {
    if (wide) {
      setState(() => selected = paper);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('论文阅读'), backgroundColor: page),
            body: SafeArea(child: detail(paper)),
          ),
        ),
      );
    }
  }

  Widget detail(Json paper) => PaperDetail(
    key: ValueKey(paper['id']),
    api: api,
    summary: paper,
    revision: revision,
    onChange: refresh,
    resolve: resolve,
    experiment: experiment,
    onSessionExpired: () => widget.signOut(revoke: false),
  );

  Future<void> openOriginal(String version) async {
    try {
      final paper = await api.get('/papers/$version');
      if (mounted) onOpen(paper, false);
    } catch (failure) {
      if (mounted) showMessage(failure.toString());
    }
  }

  Future<void> export(String format) async {
    try {
      final bytes = await api.bytes('/export', {'format': format});
      final name = 'paper-shuffle.$format';
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final saved = await const MethodChannel('paper_shuffle/files')
            .invokeMethod<bool>('export', {
              'name': name,
              'mime': format == 'csv' ? 'text/csv' : 'application/json',
              'bytes': bytes,
            });
        if (saved != true) return;
      } else {
        final location = await getSaveLocation(suggestedName: name);
        if (location == null) return;
        await XFile.fromData(bytes, name: name).saveTo(location.path);
      }
      if (mounted) showMessage('已导出台账');
    } catch (failure) {
      if (mounted) showMessage('导出失败 · $failure');
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1000;
      final papers = allPapers;
      final visiblePaper = selected ?? papers.firstOrNull;
      return Scaffold(
        body: SafeArea(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide) desktopRail(),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    appBar(wide),
                    if (loading) const LinearProgressIndicator(minHeight: 2),
                    if (error != null)
                      MaterialBanner(
                        content: Text(error!),
                        actions: [
                          TextButton(
                            onPressed: refresh,
                            child: const Text('重试'),
                          ),
                        ],
                      ),
                    Expanded(
                      child: switch (current) {
                        0 => paperPage(wide, visiblePaper),
                        1 || 2 => ledgerPage(wide),
                        _ => directionsPage(wide),
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                height: 66,
                selectedIndex: current,
                onDestinationSelected: navigate,
                backgroundColor: rail,
                indicatorColor: greenWash,
                destinations: [
                  for (final item in destinations)
                    NavigationDestination(
                      icon: Icon(item.icon, size: 21),
                      label: item.title,
                    ),
                ],
              ),
      );
    },
  );

  Widget desktopRail() => Container(
    width: 220,
    decoration: const BoxDecoration(
      color: rail,
      border: Border(right: BorderSide(color: line)),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(17, 24, 17, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(padding: EdgeInsets.only(left: 3), child: Brand()),
          const SizedBox(height: 34),
          for (var index = 0; index < destinations.length; index++)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Material(
                color: current == index
                    ? const Color(0xffdce9db)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                child: ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                  selected: current == index,
                  selectedColor: darkGreen,
                  iconColor: muted,
                  dense: true,
                  minTileHeight: 43,
                  minLeadingWidth: 20,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  leading: Icon(destinations[index].icon, size: 17),
                  title: Text(
                    destinations[index].title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () => navigate(index),
                ),
              ),
            ),
          const SizedBox(height: 15),
          const Divider(),
          const SizedBox(height: 14),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '研究方向',
                  style: TextStyle(
                    color: muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: '新增研究方向',
                icon: const Icon(LucideIcons.plus, size: 16),
                onPressed: editDirection,
              ),
            ],
          ),
          Expanded(
            child: ListView(
              children: [
                for (final item in directions)
                  ListTile(
                    dense: true,
                    minTileHeight: 36,
                    contentPadding: const EdgeInsets.only(left: 4),
                    leading: Icon(
                      LucideIcons.hash,
                      size: 15,
                      color: item['enabled'] == true ? darkGreen : muted,
                    ),
                    minLeadingWidth: 13,
                    selected: current != 3 && direction == item['id'],
                    title: Text(
                      valueOf(item, 'name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () {
                      if (current == 3) {
                        editDirection(item);
                      } else {
                        selectDirection(valueOf(item, 'id'));
                      }
                    },
                  ),
              ],
            ),
          ),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            minLeadingWidth: 20,
            leading: const CircleAvatar(
              radius: 15,
              backgroundColor: greenWash,
              child: Icon(LucideIcons.userRound, size: 16, color: darkGreen),
            ),
            title: Text(
              widget.username,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              widget.demo ? '演示工作区' : '自托管工作区',
              style: const TextStyle(fontSize: 11),
            ),
            trailing: accountMenu(),
          ),
        ],
      ),
    ),
  );

  Widget appBar(bool wide) => Container(
    constraints: const BoxConstraints(minHeight: 62),
    padding: EdgeInsets.symmetric(horizontal: wide ? 29 : 16, vertical: 7),
    decoration: const BoxDecoration(
      color: white,
      border: Border(bottom: BorderSide(color: line)),
    ),
    child: Row(
      children: [
        if (wide)
          Expanded(
            child: Row(
              children: [
                Text('工作区', style: const TextStyle(color: muted, fontSize: 13)),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: Icon(LucideIcons.chevronRight, size: 14, color: muted),
                ),
                Flexible(
                  child: Text(
                    destinations[current].title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          )
        else
          const Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Brand(compact: true),
            ),
          ),
        if (widget.demo && wide) const Tag('演示数据'),
        IconButton(
          tooltip: '刷新',
          onPressed: refresh,
          icon: const Icon(LucideIcons.refreshCw, size: 19),
        ),
        if (!wide) accountMenu(),
      ],
    ),
  );

  Widget accountMenu() => PopupMenuButton<String>(
    tooltip: '账户',
    icon: const Icon(LucideIcons.ellipsisVertical, size: 19),
    onSelected: (action) {
      if (action == 'license') {
        showLicensePage(context: context, applicationName: 'Paper Shuffle');
      } else {
        widget.signOut();
      }
    },
    itemBuilder: (_) => const [
      PopupMenuItem(value: 'license', child: Text('开源许可')),
      PopupMenuItem(value: 'logout', child: Text('退出登录')),
    ],
  );

  Widget heading(String title, String subtitle, Widget action) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.headlineLarge),
            const SizedBox(height: 6),
            Text(subtitle, style: const TextStyle(color: muted)),
          ],
        ),
      ),
      const SizedBox(width: 10),
      action,
    ],
  );

  Widget directionFilters() => Wrap(
    spacing: 7,
    runSpacing: 5,
    children: [
      for (final item in [
        {'id': '', 'name': '全部'},
        ...directions,
      ])
        ChoiceChip(
          label: Text(valueOf(item, 'name')),
          selected: direction == item['id'],
          showCheckmark: false,
          labelStyle: TextStyle(
            fontSize: 12,
            color: direction == item['id'] ? darkGreen : muted,
            fontWeight: FontWeight.w600,
          ),
          backgroundColor: white,
          selectedColor: greenWash,
          side: const BorderSide(color: line),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
          onSelected: (_) => selectDirection(valueOf(item, 'id')),
        ),
    ],
  );

  Widget paperPage(bool wide, Json? visiblePaper) {
    final counts = allPapers.map((paper) => paper['id']).toSet().length;
    final list = ListView(
      padding: EdgeInsets.fromLTRB(
        wide ? 28 : 17,
        wide ? 27 : 22,
        wide ? 24 : 17,
        25,
      ),
      children: [
        heading(
          '每日论文',
          '${dateLabel(DateTime.now().toUtc().toString())}  ·  $counts 篇论文',
          wide
              ? OutlinedButton.icon(
                  onPressed: addPaper,
                  icon: const Icon(LucideIcons.plus, size: 16),
                  label: const Text('添加论文'),
                )
              : IconButton.outlined(
                  tooltip: '添加论文',
                  onPressed: addPaper,
                  icon: const Icon(LucideIcons.plus, size: 19),
                ),
        ),
        const SizedBox(height: 18),
        directionFilters(),
        const SizedBox(height: 17),
        if (allPapers.isEmpty && !loading)
          EmptyState(
            LucideIcons.library,
            '暂无论文',
            action: TextButton(
              onPressed: directions.isEmpty ? editDirection : addPaper,
              child: Text(directions.isEmpty ? '新增研究方向' : '手动添加论文'),
            ),
          ),
        for (final section in visibleSections)
          if (records(section['items']).isNotEmpty) ...[
            sectionTitle(
              valueOf(section['direction'] as Json, 'name'),
              valueOf(section, 'day'),
            ),
            for (final paper in records(section['items']))
              paperRow(paper, visiblePaper, wide),
            const SizedBox(height: 13),
          ],
        if (manual.isNotEmpty) ...[
          sectionTitle('手动收藏', '${manual.length} 篇'),
          for (final paper in manual) paperRow(paper, visiblePaper, wide),
        ],
      ],
    );
    if (!wide) return list;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: MediaQuery.sizeOf(context).width >= 1250 ? 420 : 355,
          child: list,
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: ColoredBox(
            color: white,
            child: visiblePaper == null
                ? const EmptyState(LucideIcons.fileText, '论文阅读')
                : detail(visiblePaper),
          ),
        ),
      ],
    );
  }

  Widget sectionTitle(String text, String note) => Padding(
    padding: const EdgeInsets.only(bottom: 10, top: 6),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ),
        Text(note, style: const TextStyle(fontSize: 11, color: muted)),
      ],
    ),
  );

  Widget paperRow(Json paper, Json? visiblePaper, bool wide) {
    final active = wide && visiblePaper?['id'] == paper['id'];
    final tags = (paper['categories'] as List? ?? []);
    final revealed = paper['revealed'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Material(
        color: active ? const Color(0xffeef4ec) : white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
          side: BorderSide(color: active ? const Color(0xff9db9a2) : line),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: () => onOpen(paper, wide),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Icon(
                    LucideIcons.fileText,
                    color: active ? darkGreen : muted,
                    size: 17,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        valueOf(paper, 'title'),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          height: 1.28,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final tag in tags.take(2)) Tag(tag.toString()),
                          if (tags.isEmpty) const Tag('手动添加'),
                          Text(
                            revealed ? '已揭晓' : '待读',
                            style: const TextStyle(color: muted, fontSize: 11),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  LucideIcons.chevronRight,
                  size: 15,
                  color: active ? darkGreen : muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget ledgerPage(bool wide) {
    final overview = current == 2;
    final entries = records(review['entries']);
    final misses = records(review['misses']);
    return ListView(
      padding: EdgeInsets.fromLTRB(wide ? 29 : 17, 26, wide ? 29 : 17, 28),
      children: [
        heading(
          overview ? '判断复盘' : '预测台账',
          overview
              ? '最近 90 天'
              : '${entries.length} 条预测 · ${review['pending'] ?? 0} 条待回填',
          overview
              ? PopupMenuButton<String>(
                  tooltip: '导出台账',
                  onSelected: export,
                  icon: const Icon(LucideIcons.download, size: 20),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'csv', child: Text('导出 CSV')),
                    PopupMenuItem(value: 'json', child: Text('导出 JSON')),
                  ],
                )
              : FilledButton.icon(
                  onPressed: experiment,
                  icon: const Icon(LucideIcons.plus, size: 17),
                  label: Text(wide ? '实验预测' : '实验'),
                ),
        ),
        const SizedBox(height: 17),
        directionFilters(),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            selected: {kind},
            segments: const [
              ButtonSegment(value: '', label: Text('全部类型')),
              ButtonSegment(value: 'reading', label: Text('读前')),
              ButtonSegment(value: 'experiment', label: Text('实验')),
            ],
            onSelectionChanged: (values) {
              setState(() => kind = values.first);
              refresh();
            },
          ),
        ),
        if (overview) ...[
          const SizedBox(height: 20),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              metric('待回填', '${review['pending'] ?? 0}'),
              metric('已判定', '${review['scored'] ?? 0}'),
              metric('Brier 分数', '${review['brier'] ?? '—'}'),
              metric('高置信度误判', '${misses.length}'),
            ],
          ),
          const SizedBox(height: 17),
          sectionTitle('高置信度误判', '${misses.length} 条'),
          if (misses.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('暂无记录', style: TextStyle(color: muted)),
            ),
          for (final entry in misses)
            PredictionTile(
              entry,
              onResolve: resolve,
              onExperiment: experiment,
              onPaper: openOriginal,
            ),
        ],
        const SizedBox(height: 17),
        sectionTitle(overview ? '近期预测' : '预测记录', '${entries.length} 条'),
        if (entries.isEmpty && !loading)
          const EmptyState(LucideIcons.notebookPen, '暂无预测'),
        for (final entry in entries)
          PredictionTile(
            entry,
            onResolve: resolve,
            onExperiment: experiment,
            onPaper: openOriginal,
          ),
      ],
    );
  }

  Widget metric(String title, String value) => Container(
    width: 145,
    padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 15),
    decoration: BoxDecoration(
      color: white,
      border: Border.all(color: line),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(color: muted, fontSize: 12)),
        const SizedBox(height: 5),
        Text(value, style: Theme.of(context).textTheme.headlineSmall),
      ],
    ),
  );

  Widget directionsPage(bool wide) => ListView(
    padding: EdgeInsets.fromLTRB(wide ? 29 : 17, 26, wide ? 29 : 17, 28),
    children: [
      heading(
        '研究方向',
        '${directions.length} 个方向',
        FilledButton.icon(
          onPressed: editDirection,
          icon: const Icon(LucideIcons.plus, size: 17),
          label: const Text('新增方向'),
        ),
      ),
      const SizedBox(height: 20),
      if (directions.isEmpty && !loading)
        const EmptyState(LucideIcons.slidersHorizontal, '暂无研究方向'),
      for (final item in directions)
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: white,
            border: Border.all(color: line),
            borderRadius: BorderRadius.circular(7),
          ),
          child: ListTile(
            leading: const Icon(LucideIcons.hash, color: darkGreen),
            title: Text(valueOf(item, 'name')),
            subtitle: Text(
              [
                ...(item['categories'] as List),
                ...(item['keywords'] as List),
                if (item['enabled'] != true) '已暂停',
              ].join(' · '),
            ),
            trailing: IconButton(
              tooltip: '编辑方向',
              icon: const Icon(LucideIcons.pencil, size: 17),
              onPressed: () => editDirection(item),
            ),
          ),
        ),
    ],
  );
}
