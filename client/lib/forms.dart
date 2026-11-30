import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'api.dart';
import 'design.dart';

typedef Field = ({String id, String label, bool required, int lines});
Field field(String id, String label, {bool required = true, int lines = 1}) =>
    (id: id, label: label, required: required, lines: lines);

Future<bool?> entryForm(
  BuildContext context, {
  required String title,
  required List<Field> fields,
  required Future<void> Function(Json data, String key) save,
  Json defaults = const {},
  List<Json> directions = const [],
  bool chooseDirection = false,
  bool probability = false,
  bool toggle = false,
  String? resolutionKind,
  String action = '保存',
}) => showDialog<bool>(
  context: context,
  builder: (_) => _EntryForm(
    title: title,
    fields: fields,
    save: save,
    defaults: defaults,
    directions: directions,
    chooseDirection: chooseDirection,
    probability: probability,
    toggle: toggle,
    resolutionKind: resolutionKind,
    action: action,
  ),
);

class _EntryForm extends StatefulWidget {
  final String title;
  final List<Field> fields;
  final Json defaults;
  final List<Json> directions;
  final bool chooseDirection, probability, toggle;
  final String? resolutionKind;
  final String action;
  final Future<void> Function(Json, String) save;
  const _EntryForm({
    required this.title,
    required this.fields,
    required this.save,
    required this.defaults,
    required this.directions,
    required this.chooseDirection,
    required this.probability,
    required this.toggle,
    required this.resolutionKind,
    required this.action,
  });
  @override
  State<_EntryForm> createState() => _EntryFormState();
}

class _EntryFormState extends State<_EntryForm> {
  final form = GlobalKey<FormState>();
  late final controllers = {
    for (final spec in widget.fields)
      spec.id: TextEditingController(text: valueOf(widget.defaults, spec.id)),
  };
  late String direction = valueOf(widget.defaults, 'direction_id');
  late double confidence = (widget.defaults['probability'] as num? ?? 60)
      .toDouble();
  late bool enabled = widget.defaults['enabled'] != false;
  String outcome = 'yes';
  bool saving = false;
  String? error, previousPayload, key;

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> submit() async {
    if (saving || !form.currentState!.validate()) return;
    final data = <String, dynamic>{
      for (final item in controllers.entries)
        if (item.value.text.trim().isNotEmpty) item.key: item.value.text.trim(),
      if (widget.chooseDirection)
        'direction_id': direction.isEmpty ? null : direction,
      if (widget.probability) 'probability': confidence.round(),
      if (widget.toggle) 'enabled': enabled,
      if (widget.resolutionKind != null) 'outcome': outcome,
    };
    final payload = jsonEncode(data);
    if (payload != previousPayload) {
      previousPayload = payload;
      key = requestKey();
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.save(data, key!);
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (mounted) {
        setState(() {
          saving = false;
          error = failure.toString();
        });
      }
    }
  }

  Future<void> selectDate(TextEditingController controller) async {
    final value = await showDatePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
      initialDate: DateTime.tryParse(controller.text) ?? DateTime.now(),
    );
    if (mounted && value != null) {
      setState(() => controller.text = value.toString().substring(0, 10));
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 470,
        child: Form(
          key: form,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.chooseDirection)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: DropdownButtonFormField<String>(
                      initialValue: direction,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '研究方向'),
                      items: [
                        const DropdownMenuItem(value: '', child: Text('未归类')),
                        for (final item in widget.directions)
                          DropdownMenuItem(
                            value: valueOf(item, 'id'),
                            child: Text(valueOf(item, 'name')),
                          ),
                      ],
                      onChanged: saving
                          ? null
                          : (value) => setState(() => direction = value ?? ''),
                    ),
                  ),
                if (widget.resolutionKind != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: DropdownButtonFormField<String>(
                      initialValue: outcome,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '判定结果'),
                      items: [
                        for (final code in [
                          'yes',
                          'no',
                          'insufficient',
                          'changed',
                        ])
                          if (code != 'changed' ||
                              widget.resolutionKind == 'experiment')
                            DropdownMenuItem(
                              value: code,
                              child: Text(
                                outcomeLabel(code, widget.resolutionKind!),
                              ),
                            ),
                      ],
                      onChanged: saving
                          ? null
                          : (value) => setState(() => outcome = value ?? 'yes'),
                    ),
                  ),
                for (final spec in widget.fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      controller: controllers[spec.id],
                      enabled: !saving,
                      maxLines: spec.lines,
                      readOnly: spec.id.endsWith('_on'),
                      onTap: spec.id.endsWith('_on')
                          ? () => selectDate(controllers[spec.id]!)
                          : null,
                      keyboardType: spec.id.endsWith('url')
                          ? TextInputType.url
                          : null,
                      decoration: InputDecoration(
                        labelText: spec.label,
                        suffixIcon: spec.id.endsWith('_on')
                            ? const Icon(LucideIcons.calendarDays, size: 18)
                            : null,
                      ),
                      validator: (input) {
                        final required =
                            spec.required ||
                            (spec.id == 'evidence_url' &&
                                widget.resolutionKind == 'experiment' &&
                                const ['yes', 'no'].contains(outcome));
                        if (required && (input ?? '').trim().isEmpty) {
                          return '请填写${spec.label}';
                        }
                        return null;
                      },
                    ),
                  ),
                if (widget.probability) ...[
                  Text(
                    '成立概率 · ${confidence.round()}%',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Slider(
                    value: confidence,
                    max: 100,
                    divisions: 100,
                    label: '${confidence.round()}%',
                    onChanged: saving
                        ? null
                        : (value) => setState(() => confidence = value),
                  ),
                ],
                if (widget.toggle)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('接收此方向的新论文'),
                    value: enabled,
                    onChanged: saving
                        ? null
                        : (value) => setState(() => enabled = value),
                  ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: saving ? null : submit,
          child: Text(saving ? '保存中…' : widget.action),
        ),
      ],
    ),
  );
}

List<Field> predictionFields(bool experiment) => [
  field('proposition', '可判定的命题', lines: 2),
  field('reason', '预测理由', lines: 2),
  if (experiment) ...[
    field('baseline', '对照基线'),
    field('conditions', '实验条件'),
    field('metric', '衡量指标'),
    field('threshold', '判定阈值'),
    field('due_on', '计划回填日'),
  ],
];
