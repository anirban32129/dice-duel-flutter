import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const String kBaseHttpUrl = 'https://diceduel-arena.cloud.run';
const String kBaseWsUrl = 'wss://diceduel-arena.cloud.run';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const DiceDuelApp());
}

class ThemePalette {
  final Color bgTop;
  final Color bgBottom;
  final Color surface;
  final Color accent;
  final Color green;
  final Color gold;
  final Color red;

  const ThemePalette({
    required this.bgTop,
    required this.bgBottom,
    required this.surface,
    required this.accent,
    required this.green,
    required this.gold,
    required this.red,
  });

  static ThemePalette fromKey(String key) {
    switch (key) {
      case 'emerald':
        return const ThemePalette(
          bgTop: Color(0xFF154635),
          bgBottom: Color(0xFF030A07),
          surface: Color(0xFF0B1F18),
          accent: Color(0xFF2EF2A4),
          green: Color(0xFF00FF9D),
          gold: Color(0xFFFFD45C),
          red: Color(0xFFFF2B5C),
        );
      case 'vaporwave':
        return const ThemePalette(
          bgTop: Color(0xFF401357),
          bgBottom: Color(0xFF07020E),
          surface: Color(0xFF180A2B),
          accent: Color(0xFFFF6AD5),
          green: Color(0xFF00F0FF),
          gold: Color(0xFFFFCF48),
          red: Color(0xFFFF2B5C),
        );
      default:
        return const ThemePalette(
          bgTop: Color(0xFF16202A),
          bgBottom: Color(0xFF020305),
          surface: Color(0xFF0D1117),
          accent: Color(0xFF00F3FF),
          green: Color(0xFF00FF9D),
          gold: Color(0xFFFFD700),
          red: Color(0xFFFF003C),
        );
    }
  }
}

Color parseHexColor(String? hex, {Color fallback = Colors.white}) {
  if (hex == null || hex.isEmpty) return fallback;
  final clean = hex.replaceAll('#', '').trim();
  if (clean.length == 6) {
    return Color(int.parse('FF$clean', radix: 16));
  }
  return fallback;
}

class DiceDuelApp extends StatelessWidget {
  const DiceDuelApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Dice Duel Online',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF05070A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF00F3FF),
          secondary: Color(0xFF00FF9D),
          surface: Color(0xFF0D1117),
        ),
      ),
      home: const DiceDuelHome(),
    );
  }
}

class DiceDuelHome extends StatefulWidget {
  const DiceDuelHome({super.key});

  @override
  State<DiceDuelHome> createState() => _DiceDuelHomeState();
}

class _DiceDuelHomeState extends State<DiceDuelHome> with WidgetsBindingObserver {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  final TextEditingController _chatCtrl = TextEditingController();

  WebSocketChannel? _channel;
  StreamSubscription? _wsSub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  Timer? _rollAnimTimer;
  Timer? _durationTimer;

  bool _manualLeave = false;
  bool _wsConnected = false;
  bool _createTab = true;
  final bool _showNamesInMatch = false;

  String _homeType = 'num';
  int _homeFaces = 6;
  int _homeEntry = 50;
  int _homeRounds = 5;

  String? _roomCode;
  String? _playerToken;
  String _buyerId = '';
  String _equippedSkin = 'classic';
  String _equippedTheme = 'midnight';
  String? _homeError;

  Map<String, dynamic>? _gameState;
  Map<String, dynamic> _shopCatalog = {
    'items': <dynamic>[],
    'ownedItems': <dynamic>[],
    'coins': 0,
  };

  int _lastChatCount = 0;
  int _unreadChat = 0;
  bool _isRollingVisual = false;
  String _rollingDisplay = '?';
  Color? _rollingColor;
  String _matchDurationText = '00:00:00';
  int _toastSeq = 0;
  String? _bannerToast;

  ThemePalette get _pal => ThemePalette.fromKey(_equippedTheme);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initPrefsAndConnect();
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final s = _gameState;
      if (s == null) return;
      final startedAt = s['matchStartedAt'];
      final phase = s['phase'];
      if (startedAt is int && phase != 'ended' && phase != 'lobby') {
        final sec = max(0, (DateTime.now().millisecondsSinceEpoch - startedAt) ~/ 1000);
        if (mounted) setState(() => _matchDurationText = _formatDur(sec));
      } else if (phase == 'ended') {
        final dur = (s['matchDurationSec'] as num?)?.toInt() ?? 0;
        if (mounted) setState(() => _matchDurationText = _formatDur(dur));
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    _rollAnimTimer?.cancel();
    _durationTimer?.cancel();
    _wsSub?.cancel();
    _channel?.sink.close();
    _nameCtrl.dispose();
    _codeCtrl.dispose();
    _chatCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_manualLeave && _roomCode != null && !_wsConnected) {
      _connectWs();
    }
  }

  Future<void> _initPrefsAndConnect() async {
    final prefs = await SharedPreferences.getInstance();
    final savedName = prefs.getString('dd_name') ?? '';
    final savedSkin = prefs.getString('dd_skin') ?? 'classic';
    final savedTheme = prefs.getString('dd_theme') ?? 'midnight';
    String buyerId = prefs.getString('dd_buyer_id') ?? '';
    if (buyerId.isEmpty) {
      final rand = Random.secure();
      final bytes = List<int>.generate(12, (_) => rand.nextInt(256));
      buyerId = 'buyer_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
      await prefs.setString('dd_buyer_id', buyerId);
    }

    if (!mounted) return;
    setState(() {
      _nameCtrl.text = savedName;
      _equippedSkin = savedSkin;
      _equippedTheme = savedTheme;
      _buyerId = buyerId;
    });

    await _loadShopCatalog();
    _connectWs();
  }

  Future<void> _saveName() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dd_name', name);
  }

  Future<void> _saveCosmetics() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dd_skin', _equippedSkin);
    await prefs.setString('dd_theme', _equippedTheme);
  }

  bool _hasItem(String itemId) {
    final owned = (_shopCatalog['ownedItems'] as List?) ?? [];
    return owned.contains(itemId) || owned.contains('vip_host_pass');
  }

  Future<void> _loadShopCatalog() async {
    try {
      final uri = Uri.parse('$kBaseHttpUrl/api/shop/catalog?buyerId=${Uri.encodeComponent(_buyerId)}');
      final res = await http.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        if (!mounted) return;
        setState(() {
          _shopCatalog = data;
          if (_equippedSkin == 'gold' && !_hasItem('skin_cyber_gold')) _equippedSkin = 'classic';
          if (_equippedSkin == 'obsidian' && !_hasItem('skin_crimson_obsidian')) _equippedSkin = 'classic';
          if (_equippedSkin == 'aurora' && !_hasItem('skin_neon_aurora')) _equippedSkin = 'classic';
          if (_equippedTheme == 'emerald' && !_hasItem('theme_royal_emerald')) _equippedTheme = 'midnight';
          if (_equippedTheme == 'vaporwave' && !_hasItem('theme_vaporwave')) _equippedTheme = 'midnight';
        });
      }
    } catch (_) {}
  }

  void _connectWs({VoidCallback? onOpen}) {
    _wsSub?.cancel();
    _pingTimer?.cancel();
    try {
      final ch = WebSocketChannel.connect(Uri.parse(kBaseWsUrl));
      _channel = ch;
      _wsConnected = true;
      if (mounted) setState(() {});

      _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        _send({'type': 'ping'});
      });

      if (_roomCode != null && _playerToken != null && !_manualLeave) {
        _send({
          'type': 'joinRoom',
          'code': _roomCode,
          'token': _playerToken,
          'buyerId': _buyerId,
          'diceSkin': _equippedSkin,
        });
      }
      onOpen?.call();

      _wsSub = ch.stream.listen(
        (raw) => _handleMessage(raw),
        onError: (_) => _handleDisconnect(),
        onDone: () => _handleDisconnect(),
        cancelOnError: false,
      );
    } catch (_) {
      _handleDisconnect();
    }
  }

  void _handleDisconnect() {
    _pingTimer?.cancel();
    if (mounted) setState(() => _wsConnected = false);
    if (_roomCode != null && !_manualLeave) {
      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && !_manualLeave && _roomCode != null) {
          _connectWs();
        }
      });
    }
  }

  void _send(Map<String, dynamic> payload) {
    final ch = _channel;
    if (ch == null || !_wsConnected) {
      _connectWs(onOpen: () {
        try {
          _channel?.sink.add(jsonEncode(payload));
        } catch (_) {}
      });
      return;
    }
    try {
      ch.sink.add(jsonEncode(payload));
    } catch (_) {
      _handleDisconnect();
    }
  }

  void _handleMessage(dynamic raw) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final type = msg['type'];
    if (type == 'pong') return;

    if (type == 'joined') {
      setState(() {
        _roomCode = msg['code']?.toString();
        _playerToken = msg['token']?.toString();
        _manualLeave = false;
        _homeError = null;
      });
    } else if (type == 'left') {
      _rollAnimTimer?.cancel();
      setState(() {
        _roomCode = null;
        _playerToken = null;
        _gameState = null;
        _lastChatCount = 0;
        _unreadChat = 0;
        _isRollingVisual = false;
      });
    } else if (type == 'error') {
      final m = msg['message']?.toString() ?? 'Connection error';
      setState(() => _homeError = m);
      _showToast(m);
    } else if (type == 'toast') {
      _showToast(msg['message']?.toString() ?? '');
    } else if (type == 'rollStart') {
      _startRollVisual((msg['duration'] as num?)?.toInt() ?? 1500);
    } else if (type == 'state') {
      final nextState = msg['state'] as Map<String, dynamic>;
      final chatList = (nextState['chat'] as List?) ?? [];
      if (chatList.length > _lastChatCount && _lastChatCount > 0) {
        _unreadChat += (chatList.length - _lastChatCount);
      }
      _lastChatCount = chatList.length;

      final phase = nextState['phase'];
      if (phase != 'rolling') {
        _rollAnimTimer?.cancel();
        _isRollingVisual = false;
      }
      setState(() => _gameState = nextState);
    }
  }

  void _startRollVisual(int durationMs) {
    _rollAnimTimer?.cancel();
    setState(() => _isRollingVisual = true);
    final pool = (_gameState?['pool'] as List?) ?? [];
    final rand = Random();
    int elapsed = 0;
    _rollAnimTimer = Timer.periodic(const Duration(milliseconds: 95), (t) {
      elapsed += 95;
      if (elapsed >= durationMs || !mounted) {
        t.cancel();
        if (mounted) setState(() => _isRollingVisual = false);
        return;
      }
      if (pool.isNotEmpty) {
        final item = pool[rand.nextInt(pool.length)] as Map<String, dynamic>;
        setState(() {
          if (item['type'] == 'col') {
            _rollingDisplay = '';
            _rollingColor = parseHexColor((item['color'] as Map?)?['hex']?.toString());
          } else {
            _rollingDisplay = item['val'].toString();
            _rollingColor = null;
          }
        });
      }
    });
  }

  void _showToast(String message) {
    if (message.isEmpty || !mounted) return;
    final id = ++_toastSeq;
    setState(() => _bannerToast = message);
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted && _toastSeq == id) {
        setState(() => _bannerToast = null);
      }
    });
  }

  String _formatDur(int sec) {
    final h = (sec ~/ 3600).toString().padLeft(2, '0');
    final m = ((sec % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  Future<void> _createRoom() async {
    await _saveName();
    final name = _nameCtrl.text.trim().isEmpty ? 'Host' : _nameCtrl.text.trim();
    _manualLeave = false;
    setState(() => _homeError = null);
    _send({
      'type': 'createRoom',
      'name': name,
      'buyerId': _buyerId,
      'diceSkin': _equippedSkin,
      'config': {
        'type': _homeType,
        'faces': _homeFaces,
        'startStake': _homeEntry,
        'rounds': _homeRounds,
        'showNamesInMatch': _showNamesInMatch,
      },
    });
  }

  Future<void> _joinRoom() async {
    await _saveName();
    final name = _nameCtrl.text.trim().isEmpty ? 'Player' : _nameCtrl.text.trim();
    final code = _codeCtrl.text.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (code.length < 4) {
      setState(() => _homeError = 'Enter a valid 6-character room code.');
      return;
    }
    _manualLeave = false;
    setState(() => _homeError = null);
    _send({
      'type': 'joinRoom',
      'code': code,
      'name': name,
      'buyerId': _buyerId,
      'diceSkin': _equippedSkin,
    });
  }

  void _confirmLeaveRoom() {
    showDialog<void>(
      context: context,
      builder: (ctx) {
        final inMatch = _gameState != null &&
            _gameState!['phase'] != 'lobby' &&
            _gameState!['phase'] != 'ended';
        return AlertDialog(
          backgroundColor: _pal.surface,
          title: const Text('Leave Room?'),
          content: Text(
            inMatch
                ? 'Leaving an active match will dismiss the game and award the win to your online opponent.'
                : 'Leave this room and return home?',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _pal.red, foregroundColor: Colors.white),
              onPressed: () {
                Navigator.pop(ctx);
                _manualLeave = true;
                _send({'type': 'leaveRoom'});
              },
              child: const Text('Leave'),
            ),
          ],
        );
      },
    );
  }

  void _copyText(String text, String toast) {
    Clipboard.setData(ClipboardData(text: text));
    _showToast(toast);
  }

  void _openEditEntryDialog(int currentBet) {
    final ctrl = TextEditingController(text: currentBet.toString());
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _pal.surface,
        title: const Text('Change Round Entry'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Round Entry (Play Coins / PTS)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final amt = int.tryParse(ctrl.text.trim()) ?? 0;
              Navigator.pop(ctx);
              if (amt > 0) _send({'type': 'requestStake', 'amount': amt});
            },
            child: const Text('Request Vote'),
          ),
        ],
      ),
    );
  }

  void _openChatHistorySheet() {
    setState(() => _unreadChat = 0);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _pal.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return DefaultTabController(
          length: 2,
          child: StatefulBuilder(
            builder: (ctx, setSheetState) {
              final s = _gameState;
              final history = ((s?['history'] as List?) ?? []).reversed.toList();
              final chat = (s?['chat'] as List?) ?? [];
              return Padding(
                padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
                child: SizedBox(
                  height: MediaQuery.of(ctx).size.height * 0.62,
                  child: Column(
                    children: [
                      TabBar(
                        indicatorColor: _pal.accent,
                        labelColor: _pal.accent,
                        tabs: const [
                          Tab(text: 'History'),
                          Tab(text: 'Room Chat'),
                        ],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            history.isEmpty
                                ? const Center(child: Text('No rounds yet.', style: TextStyle(color: Colors.grey)))
                                : ListView.builder(
                                    padding: const EdgeInsets.all(12),
                                    itemCount: history.length,
                                    itemBuilder: (_, i) {
                                      final h = history[i] as Map<String, dynamic>;
                                      return Container(
                                        margin: const EdgeInsets.only(bottom: 8),
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(alpha: 0.05),
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(color: Colors.white12),
                                        ),
                                        child: Row(
                                          children: [
                                            Text('#${h['round']}', style: const TextStyle(color: Colors.grey, fontWeight: FontWeight.bold)),
                                            const SizedBox(width: 10),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: Colors.white12,
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text('${h['roll']}', style: const TextStyle(fontWeight: FontWeight.bold)),
                                            ),
                                            const Spacer(),
                                            Flexible(
                                              child: Text(
                                                '${h['winner']}',
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                            Column(
                              children: [
                                Expanded(
                                  child: ListView.builder(
                                    padding: const EdgeInsets.all(12),
                                    itemCount: chat.length,
                                    itemBuilder: (_, i) {
                                      final m = chat[i] as Map<String, dynamic>;
                                      final isSys = m['system'] == true;
                                      return Container(
                                        margin: const EdgeInsets.only(bottom: 6),
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                        decoration: BoxDecoration(
                                          color: isSys
                                              ? _pal.accent.withValues(alpha: 0.1)
                                              : Colors.white.withValues(alpha: 0.05),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: isSys
                                            ? Text(
                                                '${m['text']}',
                                                style: TextStyle(color: _pal.accent, fontStyle: FontStyle.italic, fontSize: 12),
                                              )
                                            : RichText(
                                                text: TextSpan(
                                                  children: [
                                                    TextSpan(
                                                      text: '${m['sender']}: ',
                                                      style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold),
                                                    ),
                                                    TextSpan(text: '${m['text']}', style: const TextStyle(color: Colors.white)),
                                                  ],
                                                ),
                                              ),
                                      );
                                    },
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _chatCtrl,
                                          maxLength: 140,
                                          decoration: const InputDecoration(
                                            counterText: '',
                                            hintText: 'Message friends...',
                                            border: OutlineInputBorder(),
                                            isDense: true,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      FilledButton(
                                        style: FilledButton.styleFrom(
                                          backgroundColor: _pal.accent,
                                          foregroundColor: Colors.black,
                                        ),
                                        onPressed: () {
                                          final text = _chatCtrl.text.trim();
                                          if (text.isEmpty) return;
                                          _send({'type': 'chat', 'text': text});
                                          _chatCtrl.clear();
                                          setSheetState(() {});
                                        },
                                        child: const Text('SEND', style: TextStyle(fontWeight: FontWeight.bold)),
                                      ),
                                    ],
                                  ),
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
            },
          ),
        );
      },
    );
  }

  Future<void> _openShopSheet() async {
    await _loadShopCatalog();
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _pal.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final coins = (_shopCatalog['coins'] as num?)?.toInt() ?? 0;
          final items = (_shopCatalog['items'] as List?) ?? [];

          Future<void> claimDemoAd() async {
            int rem = 5;
            bool canceled = false;
            await showDialog<void>(
              context: ctx,
              barrierDismissible: false,
              builder: (dCtx) {
                return StatefulBuilder(
                  builder: (dCtx, setDCtx) {
                    if (rem == 5) {
                      Timer.periodic(const Duration(seconds: 1), (t) {
                        if (canceled || !dCtx.mounted) {
                          t.cancel();
                          return;
                        }
                        rem -= 1;
                        if (rem <= 0) {
                          t.cancel();
                          Navigator.pop(dCtx);
                        } else {
                          setDCtx(() {});
                        }
                      });
                    }
                    return AlertDialog(
                      backgroundColor: _pal.surface,
                      title: const Text('Rewarded Ad Preview'),
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Earn +50 free Cosmetic Coins when the countdown finishes.'),
                          const SizedBox(height: 14),
                          LinearProgressIndicator(value: (5 - rem) / 5, color: _pal.green),
                          const SizedBox(height: 10),
                          Text('${rem}s remaining...', style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold)),
                        ],
                      ),
                      actions: [
                        TextButton(
                          onPressed: () {
                            canceled = true;
                            Navigator.pop(dCtx);
                          },
                          child: const Text('Cancel'),
                        ),
                      ],
                    );
                  },
                );
              },
            );
            if (canceled) return;
            try {
              final res = await http.post(
                Uri.parse('$kBaseHttpUrl/api/rewards/claim-ad'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'buyerId': _buyerId}),
              );
              final data = jsonDecode(res.body) as Map<String, dynamic>;
              if (res.statusCode == 200) {
                setState(() => _shopCatalog['coins'] = data['coins']);
                setSheetState(() {});
                _showToast('+${data['awarded']} Cosmetic Coins earned!');
              } else {
                _showToast(data['error']?.toString() ?? 'Wait before claiming again.');
              }
            } catch (_) {
              _showToast('Could not claim reward.');
            }
          }

          Future<void> unlockItem(String itemId) async {
            try {
              final res = await http.post(
                Uri.parse('$kBaseHttpUrl/api/shop/unlock-with-coins'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'buyerId': _buyerId, 'itemId': itemId}),
              );
              final data = jsonDecode(res.body) as Map<String, dynamic>;
              if (res.statusCode == 200) {
                setState(() {
                  _shopCatalog['ownedItems'] = data['ownedItems'];
                  _shopCatalog['coins'] = data['coins'];
                });
                setSheetState(() {});
                _showToast('Unlocked ${data['itemName']}!');
              } else {
                _showToast(data['error']?.toString() ?? 'Not enough coins.');
              }
            } catch (_) {}
          }

          return SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.78,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '🎨 COSMETICS & THEMES',
                          style: TextStyle(color: _pal.gold, fontWeight: FontWeight.w900, fontSize: 17),
                        ),
                      ),
                      IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _pal.green.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _pal.green.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '🪙 $coins Cosmetic Coins',
                            style: TextStyle(color: _pal.green, fontWeight: FontWeight.w900, fontSize: 15),
                          ),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: _pal.green, foregroundColor: Colors.black),
                          onPressed: claimDemoAd,
                          child: const Text('🎬 +50 Coins', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: ListView(
                      children: [
                        _shopFreeRow(
                          title: 'Classic White Dice',
                          active: _equippedSkin == 'classic',
                          onTap: () {
                            setState(() => _equippedSkin = 'classic');
                            _saveCosmetics();
                            if (_gameState != null) _send({'type': 'setCosmetics', 'buyerId': _buyerId, 'diceSkin': 'classic'});
                            setSheetState(() {});
                          },
                        ),
                        _shopFreeRow(
                          title: 'Midnight Neon Table',
                          active: _equippedTheme == 'midnight',
                          onTap: () {
                            setState(() => _equippedTheme = 'midnight');
                            _saveCosmetics();
                            setSheetState(() {});
                          },
                        ),
                        ...items.map((raw) {
                          final item = raw as Map<String, dynamic>;
                          final id = item['id'].toString();
                          final owned = _hasItem(id);
                          final cost = (item['coinCost'] as num?)?.toInt() ?? 100;
                          final cat = item['category'].toString();
                          final key = cat == 'skin' ? item['skinKey']?.toString() : item['themeKey']?.toString();
                          final equipped = (cat == 'skin' && _equippedSkin == key) || (cat == 'theme' && _equippedTheme == key);

                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: owned ? _pal.green : Colors.white12),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(item['name'].toString(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                      const SizedBox(height: 2),
                                      Text(item['description'].toString(), style: const TextStyle(color: Colors.grey, fontSize: 11)),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (owned)
                                  cat == 'pass'
                                      ? Text('✓ VIP', style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold))
                                      : OutlinedButton(
                                          onPressed: () {
                                            setState(() {
                                              if (cat == 'skin' && key != null) {
                                                _equippedSkin = key;
                                                if (_gameState != null) _send({'type': 'setCosmetics', 'buyerId': _buyerId, 'diceSkin': key});
                                              } else if (cat == 'theme' && key != null) {
                                                _equippedTheme = key;
                                              }
                                            });
                                            _saveCosmetics();
                                            setSheetState(() {});
                                          },
                                          child: Text(equipped ? 'Equipped' : 'Equip'),
                                        )
                                else
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: coins >= cost ? _pal.green : Colors.grey.shade800,
                                      foregroundColor: coins >= cost ? Colors.black : Colors.white70,
                                    ),
                                    onPressed: coins >= cost ? () => unlockItem(id) : null,
                                    child: Text('🪙 $cost'),
                                  ),
                              ],
                            ),
                          );
                        }),
                        const SizedBox(height: 6),
                        const Text(
                          'Cosmetics and themes only — zero real-money value, wagering, or payouts.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _shopFreeRow({required String title, required bool active, required VoidCallback onTap}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: active ? _pal.accent : Colors.white12),
      ),
      child: Row(
        children: [
          Expanded(child: Text('$title (FREE)', style: const TextStyle(fontWeight: FontWeight.bold))),
          OutlinedButton(onPressed: onTap, child: Text(active ? 'Equipped' : 'Equip')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _gameState;
    final phase = s?['phase']?.toString();

    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.6),
            radius: 1.3,
            colors: [_pal.bgTop, _pal.bgBottom],
          ),
        ),
        child: SafeArea(
          child: Stack(
            children: [
              if (s == null)
                _buildHomeScreen()
              else if (phase == 'lobby')
                _buildLobbyScreen(s)
              else
                _buildGameScreen(s),
              if (s != null && (phase == 'toss' || phase == 'draw')) _buildStarterOverlay(s),
              if (s != null && phase == 'voting' && s['vote'] != null) _buildVoteOverlay(s),
              if (_bannerToast != null)
                Positioned(
                  bottom: 18,
                  left: 16,
                  right: 16,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xEE0B1016),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: _pal.accent),
                        ),
                        child: Text(
                          _bannerToast!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: _pal.accent, fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHomeScreen() {
    final maxCol = _homeType == 'col' ? 12 : 20;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: _pal.gold,
                  side: BorderSide(color: _pal.gold.withValues(alpha: 0.6)),
                ),
                onPressed: _openShopSheet,
                icon: const Text('🎨'),
                label: const Text('Shop', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.black38,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: _wsConnected ? _pal.green : _pal.red),
                ),
                child: Text(
                  _wsConnected ? '● ONLINE' : '● CONNECTING',
                  style: TextStyle(
                    color: _wsConnected ? _pal.green : _pal.red,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Column(
              children: [
                Text(
                  'DICE DUEL',
                  style: TextStyle(
                    fontSize: 38,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 5,
                    color: Colors.white,
                    shadows: [Shadow(color: _pal.accent.withValues(alpha: 0.7), blurRadius: 24)],
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'FREE-TO-PLAY MULTIPLAYER ROOMS',
                  style: TextStyle(color: Colors.grey, letterSpacing: 2, fontSize: 12),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: _tabPill('Create Room', _createTab, () => setState(() => _createTab = true)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _tabPill('Join Room', !_createTab, () => setState(() => _createTab = false)),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _nameCtrl,
                  maxLength: 24,
                  textAlign: TextAlign.center,
                  decoration: const InputDecoration(
                    counterText: '',
                    labelText: 'Your Name',
                    filled: true,
                    fillColor: Colors.black54,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                if (_createTab) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text('GAME TYPE', style: TextStyle(color: Colors.grey.shade400, fontSize: 11, letterSpacing: 1)),
                  ),
                  const SizedBox(height: 6),
                  GridView.count(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 3.1,
                    children: [
                      _modeTile('num', '🔢 NUMBERS'),
                      _modeTile('col', '🎨 COLORS'),
                      _modeTile('mix', '🔀 MIXED'),
                      _modeTile('elim', '🚫 ELIMINATION'),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: _stepperCard(
                          'DICE FACES',
                          '$_homeFaces',
                          () => setState(() => _homeFaces = max(2, _homeFaces - 1)),
                          () => setState(() => _homeFaces = min(maxCol, _homeFaces + 1)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _stepperCard(
                          'ENTRY (PTS)',
                          '$_homeEntry',
                          () => setState(() => _homeEntry = max(1, _homeEntry - 10)),
                          () => setState(() => _homeEntry = min(100000, _homeEntry + 10)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _stepperCard(
                          'ROUNDS',
                          '$_homeRounds',
                          () => setState(() => _homeRounds = max(1, _homeRounds - 1)),
                          () => setState(() => _homeRounds = min(50, _homeRounds + 1)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Max $_homeFaces players · Win chance ${(100 / _homeFaces).toStringAsFixed(1)}%',
                    style: TextStyle(color: _pal.accent, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: _pal.accent,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: _createRoom,
                      child: const Text('CREATE ROOM', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, letterSpacing: 1.5)),
                    ),
                  ),
                ] else ...[
                  TextField(
                    controller: _codeCtrl,
                    maxLength: 6,
                    textCapitalization: TextCapitalization.characters,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 6,
                      color: _pal.green,
                    ),
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: 'ABC123',
                      labelText: 'Room Code',
                      filled: true,
                      fillColor: Colors.black54,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: _pal.green,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: _joinRoom,
                      child: const Text('JOIN ROOM', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, letterSpacing: 1.5)),
                    ),
                  ),
                ],
                if (_homeError != null && _homeError!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(_homeError!, style: TextStyle(color: _pal.red, fontWeight: FontWeight.bold)),
                ],
                const SizedBox(height: 16),
                const Text(
                  'Play Coins only (no real-money wagering). If an online player goes offline during a match, the game is dismissed and the remaining player wins.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _tabPill(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: active ? _pal.accent.withValues(alpha: 0.14) : Colors.black38,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? _pal.accent : Colors.white24),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: active ? _pal.accent : Colors.grey,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Widget _modeTile(String key, String label) {
    final active = _homeType == key;
    return GestureDetector(
      onTap: () => setState(() {
        _homeType = key;
        if (key == 'col' && _homeFaces > 12) _homeFaces = 8;
      }),
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? _pal.accent.withValues(alpha: 0.16) : Colors.black45,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? _pal.accent : Colors.white24),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.white : Colors.grey,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _stepperCard(String title, String val, VoidCallback onMinus, VoidCallback onPlus) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black45,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        children: [
          Text(title, style: const TextStyle(color: Colors.grey, fontSize: 10, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              InkWell(
                onTap: onMinus,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.remove, size: 18),
                ),
              ),
              Text(val, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
              InkWell(
                onTap: onPlus,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.add, size: 18),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLobbyScreen(Map<String, dynamic> s) {
    final code = s['code'].toString();
    final cfg = s['config'] as Map<String, dynamic>;
    final players = (s['players'] as List?) ?? [];
    final isHost = s['isHost'] == true;
    final faces = (cfg['faces'] as num?)?.toInt() ?? 6;
    final entry = (cfg['startStake'] as num?)?.toInt() ?? 50;
    final rounds = (cfg['rounds'] as num?)?.toInt() ?? 5;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('MULTIPLAYER LOBBY', style: TextStyle(color: _pal.accent, fontWeight: FontWeight.w900, fontSize: 18, letterSpacing: 1.5)),
              const Spacer(),
              IconButton(onPressed: _openShopSheet, icon: const Text('🎨', style: TextStyle(fontSize: 20))),
              IconButton(
                onPressed: _openChatHistorySheet,
                icon: Badge(
                  isLabelVisible: _unreadChat > 0,
                  label: Text('$_unreadChat'),
                  child: const Icon(Icons.chat_bubble_outline),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _pal.green),
            ),
            child: Column(
              children: [
                const Text('SHARE THIS ROOM CODE', style: TextStyle(color: Colors.grey, fontSize: 11, letterSpacing: 1.5)),
                const SizedBox(height: 4),
                Text(
                  code,
                  style: TextStyle(color: _pal.green, fontSize: 34, fontWeight: FontWeight.w900, letterSpacing: 8),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _copyText(code, 'Room code $code copied!'),
                        icon: const Icon(Icons.copy, size: 16),
                        label: const Text('Copy Code'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _copyText('$kBaseHttpUrl/?room=$code', 'Invite link copied!'),
                        icon: const Icon(Icons.link, size: 16),
                        label: const Text('Invite Link'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text('PLAYERS JOINED (${players.length}/$faces)', style: const TextStyle(color: Colors.grey, fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ...players.map((raw) {
            final p = raw as Map<String, dynamic>;
            final online = p['connected'] == true;
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p['isVip'] == true ? _pal.gold : Colors.white12),
              ),
              child: Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: online ? _pal.green : _pal.red,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text('${p['displayName']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                  const SizedBox(width: 8),
                  if (p['isYou'] == true) _miniChip('YOU', _pal.green),
                  if (p['isVip'] == true) _miniChip('VIP', _pal.gold),
                  const Spacer(),
                  if (p['isHost'] == true)
                    _miniChip('HOST', _pal.gold)
                  else
                    const Text('READY', style: TextStyle(color: Colors.grey, fontSize: 11)),
                ],
              ),
            );
          }),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.black38,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MATCH RULES · ${cfg['type'].toString().toUpperCase()} · $faces Faces · $entry PTS · $rounds Rounds',
                  style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: cfg['showNamesInMatch'] == true,
                  onChanged: isHost
                      ? (v) => _send({'type': 'updateConfig', 'config': {'showNamesInMatch': v ?? false}})
                      : null,
                  title: const Text('Show real names during match', style: TextStyle(fontSize: 13)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (isHost)
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: _pal.accent,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 15),
              ),
              onPressed: players.length >= 2 ? () => _send({'type': 'startMatch'}) : null,
              child: Text(
                players.length < 2 ? 'WAITING FOR 1+ FRIEND...' : 'START MATCH (${players.length} PLAYERS)',
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('Waiting for the host to start...', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
            ),
          const SizedBox(height: 8),
          OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: _pal.red, side: BorderSide(color: _pal.red)),
            onPressed: _confirmLeaveRoom,
            child: const Text('Leave Room'),
          ),
        ],
      ),
    );
  }

  Widget _buildGameScreen(Map<String, dynamic> s) {
    final code = s['code'].toString();
    final phase = s['phase'].toString();
    final cfg = s['config'] as Map<String, dynamic>;
    final players = (s['players'] as List?) ?? [];
    final pool = (s['pool'] as List?) ?? [];
    final picksMap = (s['picks'] as Map?) ?? {};
    final pickLimit = (s['pickLimit'] as num?)?.toInt() ?? 1;
    final activeIdx = (s['activeIdx'] as num?)?.toInt() ?? 0;
    final timer = (s['timer'] as num?)?.toInt() ?? 0;
    final turnSeconds = (s['turnSeconds'] as num?)?.toInt() ?? 10;
    final round = (s['round'] as num?)?.toInt() ?? 1;
    final totalRounds = (cfg['rounds'] as num?)?.toInt() ?? 5;
    final bet = (s['bet'] as num?)?.toInt() ?? 50;
    final pot = (s['pot'] as num?)?.toInt() ?? 0;
    final isHost = s['isHost'] == true;
    final matchResult = s['matchResult'] as Map<String, dynamic>?;
    final lastRoll = s['lastRoll'] as Map<String, dynamic>?;

    final activePlayer = (activeIdx >= 0 && activeIdx < players.length)
        ? players[activeIdx] as Map<String, dynamic>
        : null;
    final you = players.cast<Map<String, dynamic>>().where((p) => p['isYou'] == true).firstOrNull;
    final canAct = phase == 'picking' && you != null && you['forfeit'] != true;

    String statusTxt;
    if (phase == 'picking' && activePlayer != null) {
      statusTxt = activePlayer['isYou'] == true
          ? '🟢 YOUR TURN — PICK!'
          : "${activePlayer['displayName']}'s TURN";
    } else if (phase == 'rolling') {
      statusTxt = 'ROLLING...';
    } else if (phase == 'result') {
      statusTxt = 'ROUND RESULT';
    } else if (phase == 'voting') {
      statusTxt = 'VOTE IN PROGRESS';
    } else if (phase == 'ended') {
      statusTxt = matchResult?['reason'] == 'opponent_offline'
          ? 'DISMISSED — OPPONENT OFFLINE'
          : 'MATCH OVER';
    } else {
      statusTxt = phase.toUpperCase();
    }

    final skinSource = (activePlayer != null &&
            activePlayer['diceSkin'] != null &&
            activePlayer['diceSkin'] != 'classic')
        ? activePlayer['diceSkin'].toString()
        : _equippedSkin;

    return Column(
      children: [
        // Compact Top Bar
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: const BoxDecoration(
            color: Color(0xD9080B10),
            border: Border(bottom: BorderSide(color: Colors.white12)),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Text('R${min(round, totalRounds)}/$totalRounds', style: TextStyle(color: _pal.gold, fontWeight: FontWeight.w900, fontSize: 16)),
                  const SizedBox(width: 8),
                  InkWell(
                    onTap: () => _copyText('$kBaseHttpUrl/?room=$code', 'Invite link copied!'),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Text(code, style: TextStyle(color: _pal.green, fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 1.5)),
                    ),
                  ),
                  const Spacer(),
                  Text(_matchDurationText, style: TextStyle(color: _pal.gold, fontSize: 12, fontFamily: 'monospace')),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: _openShopSheet,
                    icon: const Text('🎨', style: TextStyle(fontSize: 16)),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: _openChatHistorySheet,
                    icon: Badge(
                      isLabelVisible: _unreadChat > 0,
                      label: Text('$_unreadChat'),
                      child: const Icon(Icons.chat_bubble_outline, size: 19),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: _confirmLeaveRoom,
                    icon: Icon(Icons.logout, size: 19, color: _pal.red),
                  ),
                ],
              ),
              Text(
                statusTxt,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _pal.accent, fontWeight: FontWeight.w900, fontSize: 13, letterSpacing: 0.8),
              ),
            ],
          ),
        ),

        // Single-row HUD Strip
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 48,
                height: 48,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CircularProgressIndicator(
                      value: phase == 'picking' ? (timer / max(1, turnSeconds)).clamp(0.0, 1.0) : 0,
                      strokeWidth: 4.5,
                      backgroundColor: Colors.white12,
                      color: (phase == 'picking' && timer <= 3) ? _pal.red : _pal.accent,
                    ),
                    Text(
                      phase == 'picking' ? '$timer' : '-',
                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white12),
                ),
                child: Text('POOL: $pot PTS', style: TextStyle(color: _pal.gold, fontWeight: FontWeight.w900, fontSize: 14)),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: canAct ? () => _openEditEntryDialog(bet) : null,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: canAct ? _pal.gold.withValues(alpha: 0.6) : Colors.white12),
                  ),
                  child: Text('ENTRY $bet ✏️', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                ),
              ),
            ],
          ),
        ),

        // Main Arena + Dice
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Column(
              children: [
                if (phase == 'ended' && matchResult != null) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: _pal.gold.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: _pal.gold, width: 2),
                    ),
                    child: Column(
                      children: [
                        Text(
                          matchResult['reason'] == 'opponent_offline'
                              ? 'MATCH DISMISSED — OPPONENT OFFLINE'
                              : 'MATCH OVER',
                          style: TextStyle(color: _pal.gold, fontWeight: FontWeight.w900, fontSize: 12, letterSpacing: 1.2),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          matchResult['message']?.toString() ?? 'Match ended!',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 17),
                        ),
                      ],
                    ),
                  ),
                ],
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: players.asMap().entries.map((entry) {
                    final i = entry.key;
                    final p = entry.value as Map<String, dynamic>;
                    final isTurn = phase == 'picking' && i == activeIdx && p['forfeit'] != true;
                    final isWinner = phase == 'ended' && matchResult != null
                        ? ((matchResult['winnerIds'] as List?) ?? []).contains(p['id'])
                        : (lastRoll != null && ((lastRoll['winners'] as List?) ?? []).contains(p['id']));
                    final forfeit = p['forfeit'] == true;
                    final online = p['connected'] == true;
                    final bal = (p['bal'] as num?)?.toInt() ?? 0;
                    final balTxt = forfeit
                        ? (!online ? 'OFFLINE' : 'FORFEIT')
                        : (bal == 0 ? '0 PTS' : '${bal > 0 ? '+' : '-'}${bal.abs()} PTS');
                    final balCol = forfeit ? _pal.red : (bal > 0 ? _pal.green : (bal < 0 ? _pal.red : Colors.white));

                    return SizedBox(
                      width: (MediaQuery.of(context).size.width - 28) / (players.length <= 2 ? 2 : (MediaQuery.of(context).size.width > 520 ? 3 : 2)),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: isWinner
                              ? _pal.gold.withValues(alpha: 0.12)
                              : isTurn
                                  ? _pal.accent.withValues(alpha: 0.1)
                                  : Colors.white.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isWinner
                                ? _pal.gold
                                : forfeit
                                    ? _pal.red
                                    : isTurn
                                        ? _pal.accent
                                        : (p['isVip'] == true ? _pal.gold : Colors.white12),
                            width: isTurn || isWinner ? 2 : 1,
                          ),
                        ),
                        child: Column(
                          children: [
                            Wrap(
                              spacing: 4,
                              alignment: WrapAlignment.center,
                              children: [
                                if (p['isYou'] == true) _miniChip('YOU', _pal.green),
                                if (p['isHost'] == true) _miniChip('HOST', _pal.gold),
                                if (p['isVip'] == true) _miniChip('VIP', _pal.gold),
                                if (!online) _miniChip('OFFLINE', _pal.red),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${p['displayName']}',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _pal.accent,
                                fontWeight: FontWeight.w900,
                                decoration: forfeit ? TextDecoration.lineThrough : null,
                              ),
                            ),
                            Text(balTxt, style: TextStyle(color: balCol, fontWeight: FontWeight.w900, fontSize: 16)),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 5,
                              runSpacing: 5,
                              alignment: WrapAlignment.center,
                              children: pool.map((rawItem) {
                                final item = rawItem as Map<String, dynamic>;
                                final val = (item['val'] as num).toInt();
                                final isCol = item['type'] == 'col';
                                final used = ((p['usedPicks'] as List?) ?? []).contains(val);
                                final isElim = cfg['type'] == 'elim' && used && p['pick'] != val;
                                final isSelected = p['pick'] == val;
                                final count = (picksMap['$val'] as num?)?.toInt() ?? 0;
                                final isLocked = isTurn && !isElim && !isSelected && count >= pickLimit;
                                final canTap = isTurn && p['isYou'] == true && !isElim && !isLocked && !forfeit;

                                return InkWell(
                                  onTap: canTap ? () => _send({'type': 'pick', 'val': val}) : null,
                                  child: Opacity(
                                    opacity: isElim ? 0.18 : (isLocked ? 0.3 : 1),
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: isCol
                                            ? parseHexColor((item['color'] as Map?)?['hex']?.toString())
                                            : (isSelected ? _pal.accent : Colors.black54),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: isSelected ? Colors.white : Colors.white30,
                                          width: isSelected ? 2.5 : 1,
                                        ),
                                      ),
                                      child: isCol
                                          ? null
                                          : Text(
                                              '$val',
                                              style: TextStyle(
                                                color: isSelected ? Colors.black : Colors.white,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 13,
                                              ),
                                            ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                _buildDiceCube(phase, lastRoll, pool, skinSource),
                const SizedBox(height: 8),
                if (phase == 'result' && lastRoll != null)
                  Text(
                    lastRoll['noWinner'] == true
                        ? 'Rolled ${lastRoll['displayVals']} — Points returned'
                        : 'Rolled ${lastRoll['displayVals']} — +${lastRoll['split']} PTS each!',
                    style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                const SizedBox(height: 14),
              ],
            ),
          ),
        ),

        // Bottom Controls
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: Row(
            children: [
              if (phase == 'ended')
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: _pal.green, foregroundColor: Colors.black),
                    onPressed: isHost ? () => _send({'type': 'rematch'}) : null,
                    child: Text(isHost ? '🔄 REMATCH' : 'WAIT HOST', style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                )
              else
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: _pal.red, side: BorderSide(color: _pal.red)),
                    onPressed: canAct ? () => _send({'type': 'requestSurrender'}) : null,
                    child: const Text('🏳️ SURRENDER'),
                  ),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: (isHost || phase == 'ended') ? () => _send({'type': 'returnToLobby'}) : null,
                  child: const Text('⬅ LOBBY'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDiceCube(String phase, Map<String, dynamic>? lastRoll, List pool, String skin) {
    BoxDecoration dec;
    Color txtCol = Colors.black;
    if (skin == 'gold') {
      dec = BoxDecoration(
        gradient: const LinearGradient(colors: [Color(0xFFFFF3A1), Color(0xFFFFD700), Color(0xFFB8860B)]),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFFFE875), width: 3),
        boxShadow: [BoxShadow(color: const Color(0xFFFFD700).withValues(alpha: 0.4), blurRadius: 20)],
      );
      txtCol = const Color(0xFF2C1F00);
    } else if (skin == 'obsidian') {
      dec = BoxDecoration(
        color: const Color(0xFF121218),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFFF003C), width: 3),
        boxShadow: [BoxShadow(color: const Color(0xFFFF003C).withValues(alpha: 0.4), blurRadius: 18)],
      );
      txtCol = const Color(0xFFFF2B5C);
    } else if (skin == 'aurora') {
      dec = BoxDecoration(
        gradient: const LinearGradient(colors: [Color(0xFF00F3FF), Color(0xFF7C3AED), Color(0xFF00FF9D)]),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white, width: 3),
      );
      txtCol = const Color(0xFF050814);
    } else {
      dec = BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.black, width: 4),
      );
    }

    String faceText = '?';
    Color? colorOverride;
    if (_isRollingVisual) {
      faceText = _rollingDisplay;
      colorOverride = _rollingColor;
    } else if (phase == 'result' && lastRoll != null) {
      final results = (lastRoll['results'] as List?) ?? [];
      if (results.length == 1) {
        final found = pool.cast<Map<String, dynamic>>().where((x) => x['val'] == results.first).firstOrNull;
        if (found != null && found['type'] == 'col') {
          faceText = '';
          colorOverride = parseHexColor((found['color'] as Map?)?['hex']?.toString());
        } else {
          faceText = '${results.first}';
        }
      } else {
        faceText = results.join('+');
      }
    }

    if (colorOverride != null) {
      dec = BoxDecoration(
        color: colorOverride,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white, width: 3),
      );
    }

    return AnimatedRotation(
      turns: _isRollingVisual ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 700),
      child: Container(
        width: 96,
        height: 96,
        alignment: Alignment.center,
        decoration: dec,
        child: Text(
          faceText,
          style: TextStyle(color: txtCol, fontSize: faceText.length > 2 ? 26 : 38, fontWeight: FontWeight.w900),
        ),
      ),
    );
  }

  Widget _buildStarterOverlay(Map<String, dynamic> s) {
    final isToss = s['phase'] == 'toss';
    final data = (isToss ? s['tossData'] : s['drawData']) as Map<String, dynamic>?;
    final done = data?['done'] == true;
    return Container(
      color: Colors.black.withValues(alpha: 0.88),
      alignment: Alignment.center,
      child: Container(
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(26),
        decoration: BoxDecoration(
          color: _pal.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: isToss ? _pal.gold : _pal.green, width: 2),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              isToss ? 'COIN TOSS' : 'RANDOM SELECTION',
              style: TextStyle(color: isToss ? _pal.gold : _pal.green, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 2),
            ),
            const SizedBox(height: 18),
            Text(
              isToss
                  ? (done ? '${data?['side'] ?? ''}' : 'FLIPPING...')
                  : '${data?['currentLabel'] ?? '...'}',
              style: TextStyle(color: _pal.accent, fontSize: 28, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            Text(
              done ? '${data?['winnerName'] ?? ''} starts first!' : 'Deciding who picks first...',
              style: const TextStyle(color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVoteOverlay(Map<String, dynamic> s) {
    final v = s['vote'] as Map<String, dynamic>;
    final voters = (v['voters'] as List?) ?? [];
    final eligible = (v['eligibleTokens'] as List?) ?? [];
    final votes = (v['votes'] as Map?) ?? {};
    final youTok = s['youToken']?.toString();
    final isEligible = eligible.contains(youTok);
    final myChoice = youTok != null ? votes[youTok] : null;

    return Container(
      color: Colors.black.withValues(alpha: 0.88),
      alignment: Alignment.center,
      child: Container(
        margin: const EdgeInsets.all(22),
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: _pal.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _pal.accent),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${v['title']}', style: TextStyle(color: _pal.accent, fontSize: 18, fontWeight: FontWeight.w900), textAlign: TextAlign.center),
            const SizedBox(height: 4),
            Text('${v['desc']}', style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 4),
            Text('Time left: ${v['timer']}s', style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            ...voters.map((raw) {
              final vr = raw as Map<String, dynamic>;
              final ch = vr['choice'];
              final label = vr['isYou'] == true ? '${vr['displayName']} (You)' : '${vr['displayName']}';
              final status = ch == 'y' ? '✅ YES' : (ch == 'n' ? '❌ NO' : '⏳ Waiting...');
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [Text(label), Text(status, style: const TextStyle(fontWeight: FontWeight.bold))],
                ),
              );
            }),
            const SizedBox(height: 14),
            if (isEligible && myChoice == null)
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: _pal.green, foregroundColor: Colors.black),
                      onPressed: () => _send({'type': 'castVote', 'vote': 'y'}),
                      child: const Text('YES'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: _pal.red, foregroundColor: Colors.white),
                      onPressed: () => _send({'type': 'castVote', 'vote': 'n'}),
                      child: const Text('NO'),
                    ),
                  ),
                ],
              )
            else
              const Text('Waiting for other players to vote...', style: TextStyle(color: Colors.grey)),
          ],
        ),
      ),
    );
  }

  Widget _miniChip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color),
      ),
      child: Text(text, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w900)),
    );
  }
}
