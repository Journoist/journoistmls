// Read-only reference file copied from the Flutter app's chat settings screen
// (Release 059). Import paths are adjusted for this package; logic is
// unchanged. It depends on Flutter plugins and is excluded from `dart analyze`
// and the pure-Dart test suite. App-only imports (chat_service.dart,
// chat_access_settings_screen.dart, chat_inbox_screen.dart) are intentionally
// not copied into this package. Review it by reading the code.
import 'package:flutter/material.dart';

import '../data/chat_service.dart';
import 'chat_access_settings_screen.dart';
import 'chat_inbox_screen.dart';
import 'disappearing_messages.dart';
import 'local_chat_settings.dart';

class ChatSettingsScreen extends StatefulWidget {
  const ChatSettingsScreen({super.key, this.accountUid});

  /// Optional account UID override used for deterministic widget tests.
  final String? accountUid;

  @override
  State<ChatSettingsScreen> createState() => _ChatSettingsScreenState();
}

class _ChatSettingsScreenState extends State<ChatSettingsScreen> {
  LocalChatSettings? _settings;
  bool _saving = false;
  bool? _peerScreenshotSetting;
  bool? _showActive;
  bool _savingActive = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    _loadActive();
    _loadScreenshotSetting();
  }

  Future<void> _load() async {
    try {
      final settings = await LocalChatSettings.load(uid: widget.accountUid);
      if (mounted) {
        setState(() {
          _settings = settings;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load chat settings.');
    }
  }

  Future<void> _save({
    DisappearMode? mode,
    bool? blockScreenshots,
    bool? readReceipts,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await LocalChatSettings.save(
        mode: mode,
        blockScreenshots: blockScreenshots,
        readReceipts: readReceipts,
        uid: widget.accountUid,
      );
      await _load();
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save chat settings.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _loadScreenshotSetting([bool? enabled]) async {
    try {
      var value = await ChatService.screenshotPreference(enabled: enabled);
      if (value == null &&
          (await LocalChatSettings.load(
            uid: widget.accountUid,
          )).blockScreenshots) {
        value = await ChatService.screenshotPreference(
          enabled: true,
          initialize: true,
        );
      }
      if (mounted) setState(() => _peerScreenshotSetting = value ?? false);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not load or save screenshot settings.');
      }
    }
  }

  Future<void> _loadActive([bool? enabled]) async {
    if (_savingActive) return;
    setState(() => _savingActive = true);
    try {
      final status = await ChatService.activeStatus(
        action: enabled == null ? 'get' : 'set',
        enabled: enabled,
      );
      if (mounted) {
        setState(() => _showActive = status['global_enabled'] == true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not load or save active status.');
      }
    } finally {
      if (mounted) setState(() => _savingActive = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return Scaffold(
      appBar: AppBar(title: const Text('Chat Settings')),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.forum_outlined),
            title: const Text('Open private chats'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const ChatInboxScreen()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Default Disappearing Messages'),
            subtitle: const Text(
              'Applies when no timer has been set for a conversation',
            ),
            trailing: DropdownButton<DisappearMode>(
              value: settings?.mode,
              items: [
                for (final mode in DisappearMode.values)
                  DropdownMenuItem(value: mode, child: Text(mode.label)),
              ],
              onChanged: settings == null || _saving
                  ? null
                  : (mode) {
                      if (mode != null) _save(mode: mode);
                    },
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.done_all_rounded),
            title: const Text('Read receipts'),
            subtitle: const Text(
              'When off, you won\'t send read receipts. Messages stay end-to-end encrypted.',
            ),
            value: settings?.readReceipts ?? true,
            onChanged: settings == null || _saving
                ? null
                : (value) => _save(readReceipts: value),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.visibility_outlined),
            title: const Text('Show Active Status'),
            subtitle: const Text(
              'Share your recent activity with accepted private chats.',
            ),
            value: _showActive ?? false,
            onChanged: _savingActive || _showActive == null
                ? null
                : _loadActive,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.screenshot_monitor_outlined),
            title: const Text('Block Screenshots'),
            subtitle: const Text(
              'Prevent other people from capturing your chats on Android. Your screenshots follow the other person?s setting.',
            ),
            value: _peerScreenshotSetting ?? false,
            onChanged: _peerScreenshotSetting == null || _saving
                ? null
                : (value) async {
                    setState(() => _saving = true);
                    await _loadScreenshotSetting(value);
                    if (mounted) setState(() => _saving = false);
                  },
          ),
          ListTile(
            leading: const Icon(Icons.mark_chat_read_outlined),
            title: const Text('Who can message me?'),
            subtitle: const Text('Control new chat requests'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => const ChatAccessSettingsScreen(),
              ),
            ),
          ),
          if (_error case final error?)
            ListTile(
              title: Text(error),
              trailing: TextButton(
                onPressed: () {
                  _load();
                  _loadActive();
                  _loadScreenshotSetting();
                },
                child: const Text('Retry'),
              ),
            ),
        ],
      ),
    );
  }
}
