import 'package:flutter/material.dart';

import '../api/cloud_api.dart';
import '../api/courses.dart';
import '../core/http.dart';
import '../state/accounts.dart';
import '../state/cloud_config.dart';
import 'widgets.dart';

/// 一个签到时间表任务：星期 + 时间 + 课程。
class ScheduleTask {
  ScheduleTask({
    required this.id,
    required this.time,
    required this.weekdays,
    required this.courseIds,
    required this.courseNames,
    this.leadMinutes = 5,
    this.lagMinutes = 5,
    this.enabled = true,
  });

  final String id;
  String time;
  List<int> weekdays;
  List<String> courseIds;
  List<String> courseNames;
  int leadMinutes;
  int lagMinutes;
  bool enabled;

  static ScheduleTask fromJson(Map<String, dynamic> json) => ScheduleTask(
        id: (json['id'] ?? '').toString(),
        time: (json['time'] ?? '08:00').toString(),
        weekdays: ((json['weekdays'] as List?) ?? const []).map((e) => (e as num).toInt()).toList(),
        courseIds: ((json['courseIds'] as List?) ?? const []).map((e) => e.toString()).toList(),
        courseNames: ((json['courseNames'] as List?) ?? const []).map((e) => e.toString()).toList(),
        leadMinutes: (json['leadMinutes'] is num) ? (json['leadMinutes'] as num).toInt() : 5,
        lagMinutes: (json['lagMinutes'] is num) ? (json['lagMinutes'] as num).toInt() : 5,
        enabled: json['enabled'] != false,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'time': time,
        'weekdays': weekdays,
        'courseIds': courseIds,
        'courseNames': courseNames,
        'leadMinutes': leadMinutes,
        'lagMinutes': lagMinutes,
        'enabled': enabled,
      };

  String get weekdayLabel {
    if (weekdays.isEmpty || weekdays.length == 7) return '每天';
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final sorted = [...weekdays]..sort();
    return '周${sorted.map((d) => names[(d - 1).clamp(0, 6)]).join('、')}';
  }

  String get courseLabel => courseNames.isEmpty ? '全部课程' : courseNames.join('、');
}

/// 时间表编辑页。
class ScheduleTaskPage extends StatefulWidget {
  const ScheduleTaskPage({super.key, required this.config, required this.initial});

  final CloudConfig config;
  final ScheduleTask? initial;

  @override
  State<ScheduleTaskPage> createState() => _ScheduleTaskPageState();
}

class _ScheduleTaskPageState extends State<ScheduleTaskPage> {
  late String _time = widget.initial?.time ?? '08:00';
  late List<int> _weekdays = widget.initial?.weekdays.toList() ?? [1, 2, 3, 4, 5, 6, 7];
  late Set<String> _courseIds = widget.initial?.courseIds.toSet() ?? {};
  late List<({String id, String name})> _courses = [
    for (var i = 0; i < (widget.initial?.courseIds.length ?? 0); i++)
      (
        id: widget.initial!.courseIds[i],
        name: i < widget.initial!.courseNames.length ? widget.initial!.courseNames[i] : widget.initial!.courseIds[i],
      ),
  ];
  late int _lead = widget.initial?.leadMinutes ?? 5;
  late int _lag = widget.initial?.lagMinutes ?? 5;
  bool _loadingCourses = false;
  String? _courseError;

  @override
  void initState() {
    super.initState();
    _loadCourses();
  }

  Future<void> _loadCourses() async {
    final user = AccountStore.instance.current;
    if (user == null) return;
    setState(() {
      _loadingCourses = true;
      _courseError = null;
    });
    try {
      final http = await RainHttp.forUser(user.server, user.uid);
      final list = await fetchCourseList(http, user.uid);
      if (!mounted) return;
      setState(() {
        final existing = {for (final c in _courses) c.id: c.name};
        _courses = [
          for (final item in list)
            (id: item.courseId, name: existing[item.courseId] ?? item.courseName),
        ];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _courseError = '$e');
    } finally {
      if (mounted) setState(() => _loadingCourses = false);
    }
  }

  Future<void> _pickTime() async {
    final parts = _time.split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: int.tryParse(parts.first) ?? 8,
        minute: int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0,
      ),
    );
    if (picked == null) return;
    setState(() {
      _time = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    });
  }

  void _toggleWeekday(int day) {
    setState(() {
      if (_weekdays.contains(day)) {
        _weekdays.remove(day);
      } else {
        _weekdays.add(day);
      }
    });
  }

  void _save() {
    if (_weekdays.isEmpty) {
      showMessage(context, '至少选一个星期');
      return;
    }
    final names = [
      for (final id in _courseIds)
        _courses.firstWhere((c) => c.id == id, orElse: () => (id: id, name: id)).name,
    ];
    Navigator.of(context).pop(
      ScheduleTask(
        id: widget.initial?.id ?? '${DateTime.now().millisecondsSinceEpoch}',
        time: _time,
        weekdays: _weekdays,
        courseIds: _courseIds.toList(),
        courseNames: names,
        leadMinutes: _lead,
        lagMinutes: _lag,
        enabled: widget.initial?.enabled ?? true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const weekdayNames = ['一', '二', '三', '四', '五', '六', '日'];
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.initial == null ? '新增签到时间' : '编辑签到时间'),
        actions: [TextButton(onPressed: _save, child: const Text('保存'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.schedule),
            title: const Text('时间'),
            subtitle: Text(_time, style: theme.textTheme.titleMedium),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _pickTime,
          ),
          const SizedBox(height: 8),
          Text('星期', style: theme.textTheme.titleSmall),
          Wrap(
            spacing: 8,
            children: [
              for (var day = 1; day <= 7; day++)
                FilterChip(
                  label: Text(weekdayNames[day - 1]),
                  selected: _weekdays.contains(day),
                  onSelected: (_) => _toggleWeekday(day),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Text('课程（不选=全部）', style: theme.textTheme.titleSmall),
              const Spacer(),
              if (_loadingCourses)
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              else
                TextButton(onPressed: _loadCourses, child: const Text('刷新')),
            ],
          ),
          if (_courseError != null)
            Text(_courseError!, style: TextStyle(color: theme.colorScheme.error, fontSize: 12)),
          const SizedBox(height: 8),
          for (final course in _courses)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _courseIds.contains(course.id),
              title: Text(course.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              onChanged: (value) {
                setState(() {
                  if (value == true) {
                    _courseIds.add(course.id);
                  } else {
                    _courseIds.remove(course.id);
                  }
                });
              },
            ),
          if (_courses.isEmpty && !_loadingCourses)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('没取到课程列表，可以不选课程（对全部课程生效）', style: theme.textTheme.bodySmall),
            ),
          const SizedBox(height: 16),
          Text('检查窗口', style: theme.textTheme.titleSmall),
          Text(
            '在这个时间点前后各留几分钟检查（服务器每分钟查一次，窗口短了可能错过）。',
            style: theme.textTheme.bodySmall,
          ),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('提前 $_lead 分钟'),
                    Slider(
                      value: _lead.toDouble(),
                      max: 30,
                      divisions: 30,
                      label: '$_lead',
                      onChanged: (v) => setState(() => _lead = v.round()),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('延后 $_lag 分钟'),
                    Slider(
                      value: _lag.toDouble(),
                      max: 30,
                      divisions: 30,
                      label: '$_lag',
                      onChanged: (v) => setState(() => _lag = v.round()),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 把任务列表推给服务器。
Future<void> saveTasks(CloudConfig config, List<ScheduleTask> tasks) async {
  await CloudApi(config).setTasks(tasks.map((e) => e.toJson()).toList());
}
