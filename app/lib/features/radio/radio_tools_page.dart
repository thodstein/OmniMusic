import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database_repo.dart';
import '../player/player_controller.dart';
import 'radio_tools_controller.dart';

class RadioToolsPage extends ConsumerStatefulWidget {
  const RadioToolsPage({super.key});

  @override
  ConsumerState<RadioToolsPage> createState() => _RadioToolsPageState();
}

class _RadioToolsPageState extends ConsumerState<RadioToolsPage> {
  final _query = TextEditingController();
  final _tag = TextEditingController();
  final _country = TextEditingController();
  final _customName = TextEditingController();
  final _customUrl = TextEditingController();
  final _customTags = TextEditingController();
  final _icyRaw = TextEditingController();
  final _playlistInput = TextEditingController();
  final _playlistBase = TextEditingController();
  final _alarmLabel = TextEditingController(text: 'Подъём');
  final _alarmTime = TextEditingController(text: '07:30');
  final _alarmSource = TextEditingController();
  final _recordingPath = TextEditingController();
  bool _splitByTrack = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(radioToolsControllerProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    for (final c in [
      _query,
      _tag,
      _country,
      _customName,
      _customUrl,
      _customTags,
      _icyRaw,
      _playlistInput,
      _playlistBase,
      _alarmLabel,
      _alarmTime,
      _alarmSource,
      _recordingPath,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(radioToolsControllerProvider);
    final controller = ref.read(radioToolsControllerProvider.notifier);
    final player = ref.watch(playerControllerProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Радио: каталог, запись и будильники'),
        actions: [
          IconButton(
            tooltip: 'Обновить сохранённые',
            onPressed: controller.refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (state.error != null)
            _Banner(text: state.error!, color: Colors.redAccent),
          if (state.info != null)
            _Banner(text: state.info!, color: scheme.primary),
          _Card(
            title: 'Каталог Radio Browser',
            subtitle: 'Поиск по названию/тегам/стране. Станция РФ идёт DIRECT, остальные — через VPN-прокси (если включён).',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('radio-browser-query'),
                  controller: _query,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Название или жанр',
                  ),
                  onSubmitted: (_) => controller.search(
                    query: _query.text,
                    tag: _tag.text,
                    country: _country.text,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _tag,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Тег',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: _country,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Страна (RU)',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('radio-browser-search'),
                      onPressed: state.busy
                          ? null
                          : () => controller.search(
                              query: _query.text,
                              tag: _tag.text,
                              country: _country.text,
                            ),
                      child: const Text('Найти'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (state.results.isEmpty)
                  const Text(
                    'Введите запрос и нажмите «Найти».',
                    style: TextStyle(fontSize: 12),
                  ),
                for (final station in state.results.take(30))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      station.name,
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text(
                      '${station.countryCode} · ${station.codec} ${station.bitrateKbps} kbps · '
                      '${station.tags.take(3).join(', ')}',
                      style: const TextStyle(fontSize: 11),
                    ),
                    trailing: Wrap(
                      spacing: 0,
                      children: [
                        IconButton(
                          tooltip: 'Сохранить',
                          onPressed: () => controller.saveStation(station),
                          icon: const Icon(
                            Icons.bookmark_add_outlined,
                            size: 19,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Слушать',
                          onPressed: () => controller.play(station),
                          icon: const Icon(Icons.play_arrow_rounded, size: 21),
                        ),
                      ],
                    ),
                    onTap: () => controller.select(station),
                  ),
              ],
            ),
          ),
          _Card(
            title: 'Своя станция',
            subtitle: 'Добавьте любой прямой поток (MP3/AAC/OGG/FLAC) или плейлист .pls/.m3u.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('radio-custom-name'),
                  controller: _customName,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Название',
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('radio-custom-url'),
                  controller: _customUrl,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'URL потока',
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _customTags,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Теги через запятую',
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('radio-custom-add'),
                  onPressed: state.busy
                      ? null
                      : () => controller.addCustom(
                          name: _customName.text,
                          streamUrl: _customUrl.text,
                          tags: _customTags.text,
                        ),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Сохранить и включить'),
                ),
              ],
            ),
          ),
          if (state.saved.isNotEmpty)
            _Card(
              title: 'Сохранённые станции (${state.saved.length})',
              child: Column(
                children: [
                  for (final station in state.saved)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        station.name,
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        '${station.countryCode} · ${station.codec} ${station.bitrateKbps} kbps'
                        '${station.isCustom ? ' · своя' : ''}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: ValueKey('radio-fav-${station.id}'),
                            tooltip: 'Избранное',
                            onPressed: () =>
                                controller.toggleFavorite(station.id),
                            icon: Icon(
                              state.favorites.contains(station.id)
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              size: 19,
                              color: state.favorites.contains(station.id)
                                  ? Colors.pinkAccent
                                  : null,
                            ),
                          ),
                          if (station.isCustom)
                            IconButton(
                              tooltip: 'Удалить',
                              onPressed: () =>
                                  controller.deleteCustom(station.id),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 19,
                              ),
                            ),
                          IconButton(
                            tooltip: 'Слушать',
                            onPressed: () => controller.play(station),
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 21,
                            ),
                          ),
                        ],
                      ),
                      onTap: () => controller.select(station),
                    ),
                ],
              ),
            ),
          _Card(
            title: 'ICY-метаданные и разбор плейлиста',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('radio-icy-raw'),
                  controller: _icyRaw,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'StreamTitle=... (сырой ICY)',
                  ),
                ),
                const SizedBox(height: 6),
                OutlinedButton(
                  key: const ValueKey('radio-icy-parse'),
                  onPressed: () => controller.parseIcy(
                    _icyRaw.text,
                    stationName: state.selected?.name,
                  ),
                  child: const Text('Разобрать ICY'),
                ),
                if (state.icy != null)
                  Text(
                    'Исполнитель: ${state.icy!.parsedArtist ?? '—'} · Трек: ${state.icy!.parsedTrack ?? state.icy!.rawTitle}',
                    style: const TextStyle(fontSize: 12),
                  ),
                const Divider(height: 20),
                TextField(
                  controller: _playlistInput,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Содержимое .pls / .m3u',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _playlistBase,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Базовый URL (для относительных)',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () => controller.parsePlaylist(
                        _playlistInput.text,
                        baseUrl: _playlistBase.text.trim().isEmpty
                            ? null
                            : _playlistBase.text.trim(),
                      ),
                      child: const Text('Разобрать'),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton(
                      onPressed: state.busy
                          ? null
                          : () => controller.resolvePlaylist(
                              _playlistBase.text.trim().isEmpty
                                  ? _playlistInput.text.trim()
                                  : _playlistBase.text.trim(),
                            ),
                      child: const Text('Resolve URL'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _Card(
            title: 'Запись эфира',
            subtitle: 'Запись потока в папку recordings. При включённой нарезке части сохраняются по трекам ICY.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  state.selected == null
                      ? 'Станция не выбрана — нажмите на станцию в списке или сохраните свою.'
                      : 'Выбрана: ${state.selected!.name} · ${state.selected!.streamUrl}',
                  style: const TextStyle(fontSize: 12),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Нарезать по трекам'),
                  value: _splitByTrack,
                  onChanged: (v) => setState(() => _splitByTrack = v),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('radio-record-start'),
                      onPressed: state.busy || state.selected == null
                          ? null
                          : () => controller.startRecording(
                              station: state.selected!,
                              splitByTrack: _splitByTrack,
                            ),
                      icon: const Icon(
                        Icons.fiber_manual_record_rounded,
                        size: 18,
                      ),
                      label: const Text('Начать запись'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('radio-record-stop'),
                      onPressed: state.selected == null
                          ? null
                          : () => controller.stopRecording(state.selected!.id),
                      icon: const Icon(Icons.stop_rounded, size: 18),
                      label: const Text('Остановить'),
                    ),
                  ],
                ),
                if (state.recording != null)
                  Text(
                    'Запись: ${state.recording!.active ? 'идёт' : 'остановлена'} · '
                    '${state.recording!.path} · ${state.recording!.bytes} байт',
                    style: const TextStyle(fontSize: 11.5),
                  ),
              ],
            ),
          ),
          _Card(
            title: 'Сейчас в эфире и фингерпринтинг',
            subtitle:
                'ICY-трек можно добавить в медиатеку или скачать найденную версию. '
                'Распознавание записи: внешний fpcalc (Chromaprint) + AcoustID API (ключ в настройках).',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (state.icy != null)
                  Text(
                    '${state.icy!.parsedArtist ?? ''} — ${state.icy!.parsedTrack ?? state.icy!.rawTitle}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                else
                  const Text(
                    'Нет ICY-события: разберите метаданные выше или включите станцию.',
                    style: TextStyle(fontSize: 12),
                  ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton(
                      key: const ValueKey('radio-add-to-library'),
                      onPressed: state.busy || state.icy == null
                          ? null
                          : () => controller.addCurrentToLibrary(
                              station: state.selected,
                            ),
                      child: const Text('В медиатеку'),
                    ),
                    OutlinedButton(
                      key: const ValueKey('radio-download-track'),
                      onPressed: state.busy || state.icy == null
                          ? null
                          : () => controller.downloadCurrentTrack(
                              station: state.selected,
                            ),
                      child: const Text('Скачать версию'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('radio-record-path'),
                        controller: _recordingPath,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Путь к записи эфира для распознавания',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      key: const ValueKey('radio-recognize'),
                      onPressed: state.busy
                          ? null
                          : () => controller.recognizeRecording(
                              _recordingPath.text.trim(),
                            ),
                      child: const Text('Распознать'),
                    ),
                  ],
                ),
                if (state.lastRecognized != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '${state.lastRecognized!['title']} — ${state.lastRecognized!['artist_text']} '
                      '(score ${state.lastRecognized!['score']})',
                      key: const ValueKey('radio-recognized'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                const Divider(height: 18),
                Text(
                  'Что играло (${state.nowPlaying.length})',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                for (final entry in state.nowPlaying.take(8))
                  Text(
                    '${entry.artist == null ? '' : '${entry.artist} — '}${entry.title} '
                    '(${entry.source})',
                    style: const TextStyle(fontSize: 11.5),
                  ),
              ],
            ),
          ),
          _Card(
            title: 'Таймер сна',
            subtitle:
                'Остановить воспроизведение через заданное время или после текущего трека. '
                '${player.hasSleepTimer ? 'Активен: осталось ${player.sleepEndsAtMs == null ? 'до конца трека' : '${((player.sleepEndsAtMs! - DateTime.now().millisecondsSinceEpoch).clamp(0, 1 << 50)) ~/ 1000} с'}' : 'Не активен'}',
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton(
                  key: const ValueKey('radio-sleep-15'),
                  onPressed: () => ref
                      .read(playerControllerProvider.notifier)
                      .setSleepTimer(const Duration(minutes: 15)),
                  child: const Text('15 мин'),
                ),
                OutlinedButton(
                  key: const ValueKey('radio-sleep-30'),
                  onPressed: () => ref
                      .read(playerControllerProvider.notifier)
                      .setSleepTimer(const Duration(minutes: 30)),
                  child: const Text('30 мин'),
                ),
                OutlinedButton(
                  key: const ValueKey('radio-sleep-60'),
                  onPressed: () => ref
                      .read(playerControllerProvider.notifier)
                      .setSleepTimer(const Duration(minutes: 60)),
                  child: const Text('60 мин'),
                ),
                OutlinedButton(
                  key: const ValueKey('radio-sleep-track'),
                  onPressed: () => ref
                      .read(playerControllerProvider.notifier)
                      .setSleepTimer(
                        const Duration(hours: 1),
                        afterCurrentTrack: true,
                      ),
                  child: const Text('После трека'),
                ),
                TextButton(
                  key: const ValueKey('radio-sleep-cancel'),
                  onPressed: () => ref
                      .read(playerControllerProvider.notifier)
                      .cancelSleepTimer(),
                  child: const Text('Отменить'),
                ),
              ],
            ),
          ),
          _Card(
            title: 'Будильники',
            subtitle: 'Системный AlarmManager/notification на Android (GMS-free) + резервная проверка в приложении каждые 20 с.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('radio-alarm-label'),
                        controller: _alarmLabel,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Название',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 90,
                      child: TextField(
                        key: const ValueKey('radio-alarm-time'),
                        controller: _alarmTime,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'ЧЧ:ММ',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('radio-alarm-source'),
                  controller: _alarmSource,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'URL потока или пусто = выбранная станция',
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('radio-alarm-save'),
                  onPressed: () {
                    final parts = _alarmTime.text.split(':');
                    final hour = int.tryParse(parts.first) ?? 7;
                    final minute = parts.length > 1
                        ? int.tryParse(parts[1]) ?? 0
                        : 0;
                    controller.saveAlarm(
                      label: _alarmLabel.text,
                      hour: hour,
                      minute: minute,
                      sourceType: 'radio',
                      sourceRef: _alarmSource.text.trim().isEmpty
                          ? state.selected?.streamUrl
                          : _alarmSource.text.trim(),
                    );
                  },
                  icon: const Icon(Icons.alarm_add_rounded, size: 18),
                  label: const Text('Сохранить будильник'),
                ),
                for (final alarm in state.alarms)
                  _AlarmTile(
                    alarm: alarm,
                    onDelete: () => controller.deleteAlarm(alarm.id),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AlarmTile extends StatelessWidget {
  const _AlarmTile({required this.alarm, required this.onDelete});

  final DbAlarm alarm;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(
        '${alarm.hour.toString().padLeft(2, '0')}:${alarm.minute.toString().padLeft(2, '0')} · ${alarm.label}',
        style: const TextStyle(fontSize: 13),
      ),
      subtitle: Text(
        '${alarm.enabled ? 'вкл' : 'выкл'} · дней: ${alarm.daysMask} · '
        '${alarm.sourceRef == null ? 'текущая станция' : 'источник задан'}'
        '${alarm.lastFiredDate == null ? '' : ' · последний запуск ${alarm.lastFiredDate}'}',
        style: const TextStyle(fontSize: 11),
      ),
      trailing: IconButton(
        tooltip: 'Удалить',
        onPressed: onDelete,
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, this.subtitle, required this.child});

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: const Color(0xFF0B0F17),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 12)),
    );
  }
}
