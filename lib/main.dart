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

const List<Map<String, String>> kDiceColors = [
  {'name': 'Red', 'hex': '#FF0000'},
  {'name': 'Orange', 'hex': '#FF7F00'},
  {'name': 'Yellow', 'hex': '#FFFF00'},
  {'name': 'Green', 'hex': '#00FF00'},
  {'name': 'Blue', 'hex': '#0000FF'},
  {'name': 'Indigo', 'hex': '#4B0082'},
  {'name': 'Violet', 'hex': '#9400D3'},
  {'name': 'Pink', 'hex': '#FF1493'},
  {'name': 'Cyan', 'hex': '#00FFFF'},
  {'name': 'White', 'hex': '#FFFFFF'},
  {'name': 'Brown', 'hex': '#8B4513'},
  {'name': 'Grey', 'hex': '#808080'},
];

const String kSaveKey = 'diceDuelSave';
const String kMuteKey = 'diceDuelMute';

int calcMaxOutcomes(int n) => n <= 2 ? 1 : max(1, (n / 2).ceil() - 1);

String calcWinChance(int n, int faces) {
  final l = calcMaxOutcomes(max(1, n));
  final avg = l > 1 ? 0.6 + 0.4 * (l + 1) / 2.0 : 1.0;
  return '${(100.0 * avg / max(1, faces)).toStringAsFixed(2)}%';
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

  // Offline engine timers
  final List<Timer> _offlineTimers = [];
  Timer? _offlineTurnTimer;
  Timer? _offlineDrawTimer;

  bool _manualLeave = false;
  bool _wsConnected = false;
  String _homeTab = 'create'; // create | join | bot | local
  bool _showNamesInMatch = true;
  bool _muted = false;
  bool _endSheetShown = false;
  String? _lastEndKey;

  String _homeType = 'num';
  int _homeFaces = 6;
  int _homeEntry = 50;
  int _homeRounds = 5;
  int _homeTurnTime = 10;
  int _botCount = 1;
  String _botLevel = 'smart';
  final List<String> _localNames = ['Player 1', 'Player 2'];

  Map<String, dynamic>? _offlineMatch; // non-null while playing vs Bot or Same Device
  Map<String, dynamic>? _savedOfflineSummary;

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

  // 3-Section Hub (0 = Dice Duel, 1 = Live Cricket, 2 = Cricket Arena)
  int _hubIndex = 0;
  Timer? _cricketPollTimer;
  String _cricketFilter = 'live';
  List<dynamic> _cricketMatches = [];
  Map<String, dynamic> _cricketStatus = {};
  Map<String, dynamic>? _arenaState;
  String? _selectedArenaMatchId;
  int _arenaSubtab = 0; // 0 = Ball, 1 = Winner, 2 = 2P Duel
  int _arenaBallStake = 50;
  int _arenaWinStake = 100;
  bool _loadingCricket = false;

  // Special-rules 0–6 Cricket Duel state (vs Bot / Same Device)
  String _cricDuelMode = 'bot'; // bot | local
  int _duelInning = 1;
  String _duelRole = 'bat'; // bat | bowl
  int _duelRuns = 0;
  int _duelWickets = 0;
  int _duelBalls = 0;
  int? _duelTarget;
  int? _duelPendingBat;
  bool _duelOver = false;
  bool _duelPredictSix = false;
  String _duelBanner = 'Pick 0–6! Exact match with Bowler = OUT. Predict & hit 6 = Instant Win!';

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
    _cricketPollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_hubIndex == 1) _fetchCricketMatches();
      if (_hubIndex == 2 || _hubIndex == 0) _fetchArenaState();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    _rollAnimTimer?.cancel();
    _durationTimer?.cancel();
    _cricketPollTimer?.cancel();
    _cancelOfflineTimers();
    _wsSub?.cancel();
    _channel?.sink.close();
    _nameCtrl.dispose();
    _codeCtrl.dispose();
    _chatCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _offlineMatch == null &&
        !_manualLeave &&
        _roomCode != null &&
        !_wsConnected) {
      _connectWs();
    }
  }

  Future<void> _initPrefsAndConnect() async {
    final prefs = await SharedPreferences.getInstance();
    final savedName = prefs.getString('dd_name') ?? '';
    final savedSkin = prefs.getString('dd_skin') ?? 'classic';
    final savedTheme = prefs.getString('dd_theme') ?? 'midnight';
    final savedMute = prefs.getBool(kMuteKey) ?? false;
    Map<String, dynamic>? savedOffline;
    final rawSave = prefs.getString(kSaveKey);
    if (rawSave != null && rawSave.isNotEmpty) {
      try {
        savedOffline = jsonDecode(rawSave) as Map<String, dynamic>;
      } catch (_) {}
    }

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
      _muted = savedMute;
      _savedOfflineSummary = savedOffline;
      _buyerId = buyerId;
    });

    await _loadShopCatalog();
    _fetchArenaState();
    _fetchCricketMatches();
    _connectWs();
  }

  void _sfxClick() {
    if (_muted) return;
    SystemSound.play(SystemSoundType.click);
  }

  Future<void> _toggleMute() async {
    setState(() => _muted = !_muted);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kMuteKey, _muted);
    _showToast(_muted ? 'Sound muted' : 'Sound unmuted');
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
    if (_offlineMatch != null) return;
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
        _lastEndKey = null;
        _endSheetShown = false;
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
      if (phase == 'lobby') {
        _lastEndKey = null;
        _endSheetShown = false;
      }
      setState(() => _gameState = nextState);
      _maybeShowEndSummary(nextState);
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

  // --- OFFLINE ENGINE (VS COMPUTER & SAME-DEVICE PASS & PLAY) ---
  void _cancelOfflineTimers() {
    for (final t in _offlineTimers) {
      t.cancel();
    }
    _offlineTimers.clear();
    _offlineTurnTimer?.cancel();
    _offlineTurnTimer = null;
    _offlineDrawTimer?.cancel();
    _offlineDrawTimer = null;
  }

  void _offLater(VoidCallback fn, Duration d) {
    _offlineTimers.add(Timer(d, fn));
  }

  List<Map<String, dynamic>> _buildPool(Map<String, dynamic> cfg) {
    final faces = (cfg['faces'] as num).toInt();
    final type = cfg['type'].toString();
    final mixSplit = type == 'mix' ? min(kDiceColors.length, (faces - 1) ~/ 2) : 0;
    final pool = <Map<String, dynamic>>[];
    for (int n = 1; n <= faces; n++) {
      String itemType = 'num';
      if (type == 'col') {
        itemType = 'col';
      } else if (type == 'mix' && n > faces - mixSplit) {
        itemType = 'col';
      }
      Map<String, String>? color;
      if (itemType == 'col') {
        final colIdx = type == 'mix' ? n - (faces - mixSplit) - 1 : n - 1;
        color = kDiceColors[colIdx % kDiceColors.length];
      }
      pool.add({'val': n, 'type': itemType, 'color': color});
    }
    return pool;
  }

  Future<void> _saveOfflineMatch() async {
    final o = _offlineMatch;
    if (o == null || o['phase'] == 'ended') return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final started = o['matchStartedAt'] as int?;
      final snapshot = {
        'mode': o['mode'],
        'botLevel': o['botLevel'],
        'config': o['config'],
        'players': o['players'],
        'pool': o['pool'],
        'bet': o['bet'],
        'round': o['round'],
        'history': o['history'],
        'elapsedMs': started != null ? DateTime.now().millisecondsSinceEpoch - started : 0,
      };
      await prefs.setString(kSaveKey, jsonEncode(snapshot));
      if (mounted) setState(() => _savedOfflineSummary = snapshot);
    } catch (_) {}
  }

  Future<void> _clearOfflineSave() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kSaveKey);
      if (mounted) setState(() => _savedOfflineSummary = null);
    } catch (_) {}
  }

  Map<String, dynamic> _buildOfflineSnapshot() {
    final o = _offlineMatch!;
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    final cfg = o['config'] as Map<String, dynamic>;
    final phase = o['phase'].toString();
    final activeIdx = (o['activeIdx'] as num).toInt();
    final showNames = phase == 'ended' || cfg['showNamesInMatch'] == true;
    final activeCount = players.where((p) => p['forfeit'] != true).length;
    final bet = (o['bet'] as num).toInt();
    final historyRaw = (o['history'] as List).cast<Map<String, dynamic>>();

    return {
      'isOffline': true,
      'offlineMode': o['mode'],
      'code': o['mode'] == 'bot' ? 'VS-BOT' : 'LOCAL',
      'phase': phase,
      'config': cfg,
      'isHost': true,
      'youToken': activeIdx < players.length ? players[activeIdx]['token'] : 'local',
      'pool': o['pool'],
      'round': o['round'],
      'bet': bet,
      'pot': bet * activeCount,
      'activeIdx': activeIdx,
      'timer': o['timer'],
      'turnSeconds': (cfg['turnTime'] as num?)?.toInt() ?? 10,
      'matchStartedAt': o['matchStartedAt'],
      'matchDurationSec': o['matchDurationSec'] ?? 0,
      'matchResult': o['matchResult'],
      'lastRoll': o['lastRoll'],
      'tossData': o['tossData'],
      'drawData': o['drawData'],
      'vote': null,
      'players': players.asMap().entries.map((e) {
        final i = e.key;
        final p = e.value;
        final isBot = p['isBot'] == true;
        return {
          'idx': i,
          'id': p['id'],
          'name': 'ID #${(p['id'] as int) + 1}',
          'displayName': showNames ? p['realName'] : 'ID #${(p['id'] as int) + 1}',
          'realName': p['realName'],
          'isBot': isBot,
          'isYou': o['mode'] == 'bot'
              ? !isBot
              : (i == activeIdx && phase == 'picking' && p['forfeit'] != true),
          'isHost': i == 0,
          'connected': true,
          'ready': true,
          'bal': p['bal'],
          'pick': p['pick'],
          'forfeit': p['forfeit'] == true,
          'usedPicks': List<int>.from((p['usedPicks'] as List?) ?? []),
          'diceSkin': isBot ? 'classic' : _equippedSkin,
          'isVip': !isBot && _hasItem('vip_host_pass'),
        };
      }).toList(),
      'picks': Map<String, dynamic>.from(o['picks'] as Map),
      'pickLimit': max(1, max(1, players.length) ~/ 2),
      'history': historyRaw.map((h) {
        final picksById = h['picksById'] as Map<String, dynamic>?;
        String? summary;
        if (picksById != null) {
          summary = players
              .where((p) => picksById.containsKey('ID #${(p['id'] as int) + 1}'))
              .map((p) =>
                  '${showNames ? p['realName'] : 'ID #${(p['id'] as int) + 1}'}: ${picksById['ID #${(p['id'] as int) + 1}']}')
              .join(' · ');
        }
        return {...h, 'picksSummary': summary};
      }).toList(),
      'chat': o['chat'],
    };
  }

  void _emitOffline() {
    if (_offlineMatch == null || !mounted) return;
    final snap = _buildOfflineSnapshot();
    setState(() => _gameState = snap);
    _maybeShowEndSummary(snap);
  }

  Future<void> _startBotMatch() async {
    await _saveName();
    final yourName = _nameCtrl.text.trim().isEmpty ? 'You' : _nameCtrl.text.trim();
    final maxCol = _homeType == 'col' ? 12 : 20;
    final faces = _homeFaces.clamp(2, maxCol);
    final rounds = _homeType == 'elim' ? min(_homeRounds, faces) : _homeRounds;
    final cfg = {
      'type': _homeType,
      'faces': faces,
      'startStake': _homeEntry,
      'rounds': rounds,
      'turnTime': _homeTurnTime,
      'showNamesInMatch': true,
    };
    const botNames = ['Alpha Bot', 'Nova AI', 'Turbo Bot', 'Zen AI', 'Rex Bot'];
    final count = _botCount.clamp(1, min(5, faces - 1));
    final players = <Map<String, dynamic>>[
      {'id': 0, 'token': 'p0', 'realName': yourName, 'isBot': false, 'bal': 0, 'pick': null, 'forfeit': false, 'usedPicks': <int>[]},
      for (int i = 0; i < count; i++)
        {'id': i + 1, 'token': 'bot_${i + 1}', 'realName': botNames[i], 'isBot': true, 'bal': 0, 'pick': null, 'forfeit': false, 'usedPicks': <int>[]},
    ];
    _launchOfflineGame(mode: 'bot', botLevel: _botLevel, config: cfg, players: players);
  }

  void _startLocalMatch() {
    final maxCol = _homeType == 'col' ? 12 : 20;
    final faces = _homeFaces.clamp(2, maxCol);
    final rounds = _homeType == 'elim' ? min(_homeRounds, faces) : _homeRounds;
    final cfg = {
      'type': _homeType,
      'faces': faces,
      'startStake': _homeEntry,
      'rounds': rounds,
      'turnTime': _homeTurnTime,
      'showNamesInMatch': _showNamesInMatch,
    };
    final cleaned = _localNames.take(faces).toList();
    if (cleaned.length < 2) {
      _showToast('Add at least 2 players for Pass & Play.');
      return;
    }
    final players = <Map<String, dynamic>>[];
    for (int i = 0; i < cleaned.length; i++) {
      final nm = cleaned[i].trim().isEmpty ? 'Player ${i + 1}' : cleaned[i].trim();
      players.add({
        'id': i,
        'token': 'local_$i',
        'realName': nm,
        'isBot': false,
        'bal': 0,
        'pick': null,
        'forfeit': false,
        'usedPicks': <int>[],
      });
    }
    _launchOfflineGame(mode: 'local', botLevel: 'smart', config: cfg, players: players);
  }

  void _resumeSavedOfflineMatch() {
    final saved = _savedOfflineSummary;
    if (saved == null) return;
    final cfg = Map<String, dynamic>.from(saved['config'] as Map);
    final players = (saved['players'] as List)
        .map((p) => Map<String, dynamic>.from(p as Map))
        .toList();
    _launchOfflineGame(
      mode: (saved['mode'] ?? 'local').toString(),
      botLevel: (saved['botLevel'] ?? 'smart').toString(),
      config: cfg,
      players: players,
      saved: saved,
    );
    _showToast('Resumed saved offline match!');
  }

  void _launchOfflineGame({
    required String mode,
    required String botLevel,
    required Map<String, dynamic> config,
    required List<Map<String, dynamic>> players,
    Map<String, dynamic>? saved,
  }) {
    _cancelOfflineTimers();
    _lastEndKey = null;
    _endSheetShown = false;
    final rand = Random.secure();
    final pool = saved != null && saved['pool'] != null
        ? (saved['pool'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList()
        : _buildPool(config);

    _offlineMatch = {
      'mode': mode,
      'botLevel': botLevel,
      'config': config,
      'pool': pool,
      'players': players,
      'bet': (saved?['bet'] as num?)?.toInt() ?? (config['startStake'] as num).toInt(),
      'round': (saved?['round'] as num?)?.toInt() ?? 1,
      'activeIdx': 0,
      'queue': <int>[],
      'picks': <String, int>{},
      'history': saved != null && saved['history'] != null
          ? (saved['history'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList()
          : <Map<String, dynamic>>[],
      'chat': [
        {
          'id': 'sys0',
          'system': true,
          'text': mode == 'bot'
              ? 'Offline vs Computer match started!'
              : 'Offline Same-Device Pass & Play started!',
          'time': 'Now',
        }
      ],
      'phase': 'toss',
      'timer': (config['turnTime'] as num?)?.toInt() ?? 10,
      'lastRoll': null,
      'tossData': null,
      'drawData': null,
      'matchResult': null,
      'matchStartedAt': null,
      'matchDurationSec': 0,
    };

    if (saved != null) {
      final elapsed = (saved['elapsedMs'] as num?)?.toInt() ?? 0;
      _offlineMatch!['matchStartedAt'] = DateTime.now().millisecondsSinceEpoch - elapsed;
      _offlineInitRound();
      return;
    }

    final showNames = config['showNamesInMatch'] == true;
    final wIdx = rand.nextInt(players.length);
    if (players.length == 2) {
      final isHeads = rand.nextBool();
      final wName = showNames ? players[wIdx]['realName'] : 'ID #${(players[wIdx]['id'] as int) + 1}';
      _offlineMatch!['phase'] = 'toss';
      _offlineMatch!['tossData'] = {
        'winnerIdx': wIdx,
        'winnerName': wName,
        'side': isHeads ? 'HEADS' : 'TAILS',
        'done': false,
      };
      _emitOffline();
      _offLater(() {
        final o = _offlineMatch;
        if (o == null) return;
        final ps = (o['players'] as List).cast<Map<String, dynamic>>();
        final starter = ps.removeAt(wIdx);
        ps.insert(0, starter);
        o['tossData'] = {...(o['tossData'] as Map<String, dynamic>), 'winnerIdx': 0, 'done': true};
        _sfxClick();
        _emitOffline();
        _offLater(() {
          if (_offlineMatch == null) return;
          _offlineMatch!['tossData'] = null;
          _offlineMatch!['matchStartedAt'] = DateTime.now().millisecondsSinceEpoch;
          _offlineInitRound();
        }, const Duration(milliseconds: 1400));
      }, const Duration(milliseconds: 1900));
    } else {
      final labels = players
          .map((p) => showNames ? p['realName'].toString() : 'ID #${(p['id'] as int) + 1}')
          .toList();
      _offlineMatch!['phase'] = 'draw';
      _offlineMatch!['drawData'] = {'currentLabel': labels[0], 'done': false};
      _emitOffline();
      int ticks = 0;
      _offlineDrawTimer = Timer.periodic(const Duration(milliseconds: 95), (t) {
        final o = _offlineMatch;
        if (o == null) {
          t.cancel();
          return;
        }
        ticks++;
        if (ticks <= 18) {
          o['drawData'] = {'currentLabel': labels[rand.nextInt(labels.length)], 'done': false};
          _emitOffline();
        } else {
          t.cancel();
          final ps = (o['players'] as List).cast<Map<String, dynamic>>();
          final wName = labels[wIdx];
          final starter = ps.removeAt(wIdx);
          ps.insert(0, starter);
          o['drawData'] = {'currentLabel': wName, 'done': true, 'winnerName': wName};
          _sfxClick();
          _emitOffline();
          _offLater(() {
            if (_offlineMatch == null) return;
            _offlineMatch!['drawData'] = null;
            _offlineMatch!['matchStartedAt'] = DateTime.now().millisecondsSinceEpoch;
            _offlineInitRound();
          }, const Duration(milliseconds: 1400));
        }
      });
    }
  }

  List<int> _offlineAvailableValues(int pIdx) {
    final o = _offlineMatch!;
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    final p = players[pIdx];
    final cfg = o['config'] as Map<String, dynamic>;
    final used = ((p['usedPicks'] as List?) ?? []).cast<int>();
    final picks = o['picks'] as Map<String, int>;
    final limit = max(1, players.length ~/ 2);
    return (o['pool'] as List).map((raw) => (raw['val'] as num).toInt()).where((v) {
      if (cfg['type'] == 'elim' && used.contains(v)) return false;
      if ((picks['$v'] ?? 0) >= limit) return false;
      return true;
    }).toList();
  }

  void _offlineInitRound() {
    final o = _offlineMatch;
    if (o == null) return;
    final cfg = o['config'] as Map<String, dynamic>;
    final round = (o['round'] as num).toInt();
    final totalRounds = (cfg['rounds'] as num).toInt();
    if (round > totalRounds) {
      _offlineEndGame();
      return;
    }
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    if (players.where((p) => p['forfeit'] != true).length <= 1) {
      _offlineEndGame();
      return;
    }
    o['phase'] = 'picking';
    o['picks'] = <String, int>{};
    o['lastRoll'] = null;
    for (final p in players) {
      p['pick'] = null;
    }
    _saveOfflineMatch();
    final startIdx = (round - 1) % players.length;
    o['queue'] = List<int>.generate(players.length, (i) => (startIdx + i) % players.length);
    _offlineNextTurn();
  }

  void _offlineNextTurn() {
    final o = _offlineMatch;
    if (o == null) return;
    _offlineTurnTimer?.cancel();
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    if (players.where((p) => p['forfeit'] != true).length <= 1) {
      _offlineEndGame();
      return;
    }
    final queue = o['queue'] as List<int>;
    while (queue.isNotEmpty) {
      final idx = queue.removeAt(0);
      final cand = players[idx];
      if (cand['forfeit'] == true) continue;
      final avail = _offlineAvailableValues(idx);
      if (avail.isEmpty) {
        _showToast('${cand['realName']} has no available picks — skipped.');
        continue;
      }
      o['activeIdx'] = idx;
      o['phase'] = 'picking';
      final cfg = o['config'] as Map<String, dynamic>;
      _offlineStartTurnTimer((cfg['turnTime'] as num?)?.toInt() ?? 10);
      if (cand['isBot'] == true) {
        _offlineBotTurn(idx, avail);
      }
      return;
    }
    _offlineStartRoll();
  }

  void _offlineStartTurnTimer(int sec) {
    _offlineTurnTimer?.cancel();
    _offlineMatch!['timer'] = sec;
    _emitOffline();
    _offlineTurnTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      final o = _offlineMatch;
      if (o == null || o['phase'] != 'picking') {
        t.cancel();
        return;
      }
      final next = ((o['timer'] as num?)?.toInt() ?? 1) - 1;
      o['timer'] = next;
      if (next <= 3 && next > 0) _sfxClick();
      if (next <= 0) {
        t.cancel();
        final players = (o['players'] as List).cast<Map<String, dynamic>>();
        final idx = (o['activeIdx'] as num).toInt();
        _showToast('${players[idx]['realName']} timed out — sitting out.');
        _offlineNextTurn();
      } else {
        _emitOffline();
      }
    });
  }

  void _offlineBotTurn(int idx, List<int> avail) {
    final rand = Random.secure();
    final ms = 650 + rand.nextInt(480);
    _offLater(() {
      final o = _offlineMatch;
      if (o == null || o['phase'] != 'picking' || o['activeIdx'] != idx) return;
      final picks = o['picks'] as Map<String, int>;
      int chosen;
      if (o['botLevel'] == 'smart') {
        final unpicked = avail.where((v) => (picks['$v'] ?? 0) == 0).toList();
        final pool = unpicked.isNotEmpty ? unpicked : avail;
        chosen = pool[rand.nextInt(pool.length)];
      } else {
        chosen = avail[rand.nextInt(avail.length)];
      }
      _offlinePick(chosen, fromBot: true);
    }, Duration(milliseconds: ms));
  }

  void _offlinePick(int val, {bool fromBot = false}) {
    final o = _offlineMatch;
    if (o == null || o['phase'] != 'picking') return;
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    final idx = (o['activeIdx'] as num).toInt();
    final p = players[idx];
    if (p['forfeit'] == true || (p['isBot'] == true && !fromBot)) return;
    final avail = _offlineAvailableValues(idx);
    if (!avail.contains(val)) {
      _showToast('That option is locked or already used.');
      return;
    }
    final picks = o['picks'] as Map<String, int>;
    picks['$val'] = (picks['$val'] ?? 0) + 1;
    p['pick'] = val;
    final cfg = o['config'] as Map<String, dynamic>;
    if (cfg['type'] == 'elim') {
      final used = ((p['usedPicks'] as List?) ?? []).cast<int>();
      if (!used.contains(val)) used.add(val);
      p['usedPicks'] = used;
    }
    _offlineTurnTimer?.cancel();
    _sfxClick();
    _offlineNextTurn();
  }

  void _offlineStartRoll() {
    final o = _offlineMatch;
    if (o == null) return;
    o['phase'] = 'rolling';
    _startRollVisual(1400);
    _emitOffline();
    _offLater(() => _offlineResolve(), const Duration(milliseconds: 1450));
  }

  void _offlineResolve() {
    final o = _offlineMatch;
    if (o == null) return;
    final rand = Random.secure();
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    final pool = (o['pool'] as List).cast<Map<String, dynamic>>();
    final cfg = o['config'] as Map<String, dynamic>;
    final faces = (cfg['faces'] as num).toInt();
    final showNames = cfg['showNamesInMatch'] == true;
    final activeCount = players.where((p) => p['forfeit'] != true).length;
    final limit = calcMaxOutcomes(activeCount);
    int outcomeCount = 1;
    if (limit > 1 && rand.nextInt(5) < 2) outcomeCount = rand.nextInt(limit) + 1;
    outcomeCount = min(outcomeCount, faces);

    final results = <int>[];
    while (results.length < outcomeCount) {
      final v = rand.nextInt(faces) + 1;
      if (!results.contains(v)) results.add(v);
    }

    String pickLabel(int val) {
      final found = pool.where((x) => x['val'] == val).firstOrNull;
      if (found == null) return '$val';
      if (found['type'] == 'col') return (found['color'] as Map)['name'].toString();
      return '${found['val']}';
    }

    final displayVals = results.map(pickLabel).join(' & ');
    final bet = (o['bet'] as num).toInt();
    final winners = players.where((p) => p['forfeit'] != true && p['pick'] != null && results.contains(p['pick'])).toList();
    final losers = players.where((p) => p['forfeit'] != true && p['pick'] != null && !results.contains(p['pick'])).toList();

    String wTxt = 'NO WINNER';
    String wReal = 'NO WINNER';
    int pot = 0;
    int split = 0;
    int extra = 0;

    if (winners.isEmpty) {
      _showToast('RESULT: $displayVals — POINTS RETURNED');
    } else {
      wTxt = winners.map((p) => showNames ? p['realName'].toString() : 'ID #${(p['id'] as int) + 1}').join(', ');
      wReal = winners.map((p) => p['realName'].toString()).join(', ');
      pot = losers.length * bet;
      split = pot ~/ winners.length;
      extra = pot - split * winners.length;
      for (final p in losers) {
        p['bal'] = ((p['bal'] as num).toInt()) - bet;
      }
      for (int i = 0; i < winners.length; i++) {
        winners[i]['bal'] = ((winners[i]['bal'] as num).toInt()) + split + (i < extra ? 1 : 0);
      }
      _showToast('🎉 $wTxt WINS!');
    }

    final picksById = <String, String>{};
    for (final p in players) {
      final key = 'ID #${(p['id'] as int) + 1}';
      picksById[key] = p['forfeit'] == true
          ? '-'
          : (p['pick'] == null ? 'none' : pickLabel((p['pick'] as num).toInt()));
    }

    final history = (o['history'] as List).cast<Map<String, dynamic>>();
    history.add({
      'round': o['round'],
      'time': 'Offline',
      'bet': bet,
      'roll': displayVals,
      'winner': wTxt,
      'winnerReal': wReal,
      'picksById': picksById,
    });

    o['lastRoll'] = {
      'results': results,
      'displayVals': displayVals,
      'winners': winners.map((p) => p['id']).toList(),
      'pot': pot,
      'split': split,
      'extra': extra,
      'noWinner': winners.isEmpty,
    };
    o['phase'] = 'result';
    o['round'] = ((o['round'] as num).toInt()) + 1;
    _saveOfflineMatch();
    _rollAnimTimer?.cancel();
    _isRollingVisual = false;
    _emitOffline();

    _offLater(() {
      if (_offlineMatch != null) _offlineInitRound();
    }, const Duration(milliseconds: 2400));
  }

  void _offlineSurrender() {
    final o = _offlineMatch;
    if (o == null || o['phase'] != 'picking') return;
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    final idx = (o['activeIdx'] as num).toInt();
    final p = players[idx];
    if (p['forfeit'] == true || p['isBot'] == true) return;
    p['forfeit'] = true;
    p['pick'] = null;
    _offlineTurnTimer?.cancel();
    final alive = players.where((x) => x['forfeit'] != true).toList();
    if (alive.length < 2) {
      _offlineEndGame(reason: 'surrender', leftName: p['realName'].toString());
    } else {
      _showToast('${p['realName']} gave up!');
      _saveOfflineMatch();
      _offlineNextTurn();
    }
  }

  void _offlineEndGame({String reason = 'completed', String? leftName}) {
    _cancelOfflineTimers();
    _clearOfflineSave();
    final o = _offlineMatch;
    if (o == null) return;
    final started = o['matchStartedAt'] as int?;
    if (started != null) {
      o['matchDurationSec'] = max(0, (DateTime.now().millisecondsSinceEpoch - started) ~/ 1000);
    }
    o['phase'] = 'ended';
    final players = (o['players'] as List).cast<Map<String, dynamic>>();
    final live = players.where((p) => p['forfeit'] != true).toList();
    if (live.isEmpty) {
      o['matchResult'] = {
        'reason': 'dismissed',
        'winnerIds': <int>[],
        'winnerNames': <String>[],
        'message': 'Match dismissed — no active players remaining.',
      };
    } else if (live.length == 1) {
      o['matchResult'] = {
        'reason': reason,
        'winnerIds': [live.first['id']],
        'winnerNames': [live.first['realName']],
        'offlineName': leftName,
        'message': leftName != null
            ? '🏆 ${live.first['realName']} WINS! $leftName surrendered.'
            : '🏆 ${live.first['realName']} is the last one standing!',
      };
    } else {
      final top = live.map((p) => (p['bal'] as num).toInt()).reduce(max);
      final winners = live.where((p) => (p['bal'] as num).toInt() == top).toList();
      o['matchResult'] = {
        'reason': 'completed',
        'winnerIds': winners.map((p) => p['id']).toList(),
        'winnerNames': winners.map((p) => p['realName']).toList(),
        'message': winners.length == 1
            ? '🏆 ${winners.first['realName']} WINS (${top >= 0 ? '+' : ''}$top PTS)!'
            : '🤝 TIE: ${winners.map((p) => p['realName']).join(', ')} (${top >= 0 ? '+' : ''}$top PTS)',
      };
    }
    _sfxClick();
    _emitOffline();
  }

  void _exitOfflineToHome() {
    _cancelOfflineTimers();
    _rollAnimTimer?.cancel();
    setState(() {
      _offlineMatch = null;
      _gameState = null;
      _isRollingVisual = false;
      _lastEndKey = null;
      _endSheetShown = false;
    });
  }

  void _handleRematch() {
    final o = _offlineMatch;
    if (o != null) {
      final ps = (o['players'] as List)
          .cast<Map<String, dynamic>>()
          .asMap()
          .entries
          .map((e) => {
                ...e.value,
                'id': e.key,
                'bal': 0,
                'pick': null,
                'forfeit': false,
                'usedPicks': <int>[],
              })
          .toList();
      _launchOfflineGame(
        mode: o['mode'].toString(),
        botLevel: o['botLevel'].toString(),
        config: Map<String, dynamic>.from(o['config'] as Map),
        players: ps,
      );
      return;
    }
    _send({'type': 'rematch'});
  }

  List<Map<String, dynamic>> _computeSettlement(List players) {
    final owe = players
        .where((p) => ((p['bal'] as num?)?.toInt() ?? 0) < 0)
        .map((p) => {'p': p, 'amt': -((p['bal'] as num).toInt())})
        .toList();
    final get = players
        .where((p) => ((p['bal'] as num?)?.toInt() ?? 0) > 0)
        .map((p) => {'p': p, 'amt': (p['bal'] as num).toInt()})
        .toList();
    final out = <Map<String, dynamic>>[];
    while (owe.isNotEmpty && get.isNotEmpty) {
      owe.sort((a, b) => (b['amt'] as int).compareTo(a['amt'] as int));
      get.sort((a, b) => (b['amt'] as int).compareTo(a['amt'] as int));
      final amt = min(owe[0]['amt'] as int, get[0]['amt'] as int);
      out.add({'from': owe[0]['p'], 'to': get[0]['p'], 'amt': amt});
      owe[0]['amt'] = (owe[0]['amt'] as int) - amt;
      get[0]['amt'] = (get[0]['amt'] as int) - amt;
      if (owe[0]['amt'] == 0) owe.removeAt(0);
      if (get[0]['amt'] == 0) get.removeAt(0);
    }
    return out;
  }

  void _maybeShowEndSummary(Map<String, dynamic> s) {
    if (s['phase'] != 'ended') return;
    final key = '${s['code']}_${s['matchDurationSec']}_${(s['history'] as List?)?.length ?? 0}_${s['matchResult']?['reason'] ?? ''}';
    if (_lastEndKey == key || _endSheetShown) return;
    _lastEndKey = key;
    _endSheetShown = true;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final res = (s['matchResult'] as Map<String, dynamic>?) ?? {};
      final players = (s['players'] as List?) ?? [];
      final trades = _computeSettlement(players);
      final sorted = [...players]..sort((a, b) {
          final fa = a['forfeit'] == true ? 1 : 0;
          final fb = b['forfeit'] == true ? 1 : 0;
          if (fa != fb) return fa - fb;
          return ((b['bal'] as num?)?.toInt() ?? 0).compareTo((a['bal'] as num?)?.toInt() ?? 0);
        });
      final canRematch = s['isHost'] == true || s['isOffline'] == true;

      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _pal.surface,
          title: Text(
            res['reason'] == 'opponent_offline'
                ? 'MATCH DISMISSED'
                : 'MATCH SUMMARY',
            style: TextStyle(color: _pal.gold, fontWeight: FontWeight.w900),
            textAlign: TextAlign.center,
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  res['message']?.toString() ?? 'Match over!',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                const SizedBox(height: 12),
                ...sorted.asMap().entries.map((e) {
                  final i = e.key;
                  final p = e.value as Map<String, dynamic>;
                  final bal = (p['bal'] as num?)?.toInt() ?? 0;
                  final f = p['forfeit'] == true;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: (i == 0 && !f && bal > 0)
                          ? _pal.gold.withValues(alpha: 0.16)
                          : Colors.white.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('${i + 1}. ${p['displayName']}${f ? ' (out)' : ''}',
                            style: TextStyle(
                              fontWeight: i == 0 ? FontWeight.bold : FontWeight.normal,
                              color: (i == 0 && !f && bal > 0) ? _pal.gold : Colors.white,
                            )),
                        Text(f ? 'OUT' : '${bal > 0 ? '+' : ''}$bal PTS',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: f ? _pal.red : (bal >= 0 ? _pal.green : _pal.red),
                            )),
                      ],
                    ),
                  );
                }),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _pal.accent.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: _pal.accent.withValues(alpha: 0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('VIRTUAL POINTS SUMMARY (PLAY COINS)',
                          style: TextStyle(color: _pal.gold, fontSize: 10, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 4),
                      if (trades.isEmpty)
                        const Text('All players are even (0 PTS net).', style: TextStyle(fontSize: 12))
                      else
                        ...trades.map((x) => Text(
                              '${(x['from'] as Map)['displayName']} → ${(x['to'] as Map)['displayName']}: ${x['amt']} PTS',
                              style: const TextStyle(fontSize: 12),
                            )),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
            if (canRematch)
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: _pal.green, foregroundColor: Colors.black),
                onPressed: () {
                  Navigator.pop(ctx);
                  _handleRematch();
                },
                child: const Text('🔄 Rematch'),
              ),
          ],
        ),
      ).whenComplete(() => _endSheetShown = false);
    });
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
        'turnTime': _homeTurnTime,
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
    if (_offlineMatch != null) {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: _pal.surface,
          title: const Text('Leave Offline Match?'),
          content: const Text('Your progress is saved so you can resume anytime from Home.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _pal.red, foregroundColor: Colors.white),
              onPressed: () {
                Navigator.pop(ctx);
                _exitOfflineToHome();
              },
              child: const Text('Home'),
            ),
          ],
        ),
      );
      return;
    }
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
              if (amt <= 0) return;
              if (_offlineMatch != null) {
                _offlineMatch!['bet'] = amt;
                _saveOfflineMatch();
                _showToast('Round entry updated to $amt PTS');
                _emitOffline();
              } else {
                _send({'type': 'requestStake', 'amount': amt});
              }
            },
            child: Text(_offlineMatch != null ? 'Update' : 'Request Vote'),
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
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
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
                                            if (h['picksSummary'] != null && h['picksSummary'].toString().isNotEmpty) ...[
                                              const SizedBox(height: 5),
                                              Text(
                                                '${h['picksSummary']}',
                                                style: const TextStyle(color: Colors.white60, fontSize: 11),
                                              ),
                                            ],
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

  // --- CRICPULSE LIVE CRICKET & ARENA ---
  Future<void> _fetchCricketMatches({bool force = false}) async {
    if (_loadingCricket) return;
    _loadingCricket = true;
    try {
      final uri = Uri.parse('$kBaseHttpUrl/api/cricket/matches${force ? '?force=1' : ''}');
      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        if (!mounted) return;
        setState(() {
          _cricketStatus = data;
          _cricketMatches = (data['matches'] as List?) ?? [];
        });
      }
    } catch (_) {} finally {
      _loadingCricket = false;
    }
  }

  Future<void> _fetchArenaState({bool forceRefresh = false}) async {
    try {
      if (forceRefresh) {
        await http.get(Uri.parse('$kBaseHttpUrl/api/cricket/matches?force=1')).timeout(const Duration(seconds: 8));
      }
      final name = _nameCtrl.text.trim().isEmpty ? 'Player' : _nameCtrl.text.trim();
      final uri = Uri.parse(
        '$kBaseHttpUrl/api/cricket-arena/state?playerId=${Uri.encodeComponent(_buyerId)}&name=${Uri.encodeComponent(name)}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        if (!mounted) return;
        setState(() {
          _arenaState = data;
          final live = (data['liveMatches'] as List?) ?? [];
          if (live.isNotEmpty &&
              (_selectedArenaMatchId == null || !live.any((m) => m['id'] == _selectedArenaMatchId))) {
            _selectedArenaMatchId = live.first['id'].toString();
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _submitBallPick(String pick) async {
    if (_selectedArenaMatchId == null) return _showToast('No live match right now.');
    final name = _nameCtrl.text.trim().isEmpty ? 'Player' : _nameCtrl.text.trim();
    try {
      final res = await http.post(
        Uri.parse('$kBaseHttpUrl/api/cricket-arena/predict-ball'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'playerId': _buyerId,
          'name': name,
          'matchId': _selectedArenaMatchId,
          'pick': pick,
          'stake': _arenaBallStake,
        }),
      );
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) {
        _sfxClick();
        _showToast('Locked next ball: $pick ($_arenaBallStake PTS)!');
        _fetchArenaState();
      } else {
        _showToast(data['error']?.toString() ?? 'Could not place pick.');
      }
    } catch (_) {
      _showToast('Network error placing pick.');
    }
  }

  Future<void> _submitWinnerPick(String teamCode) async {
    if (_selectedArenaMatchId == null) return _showToast('No live match right now.');
    final name = _nameCtrl.text.trim().isEmpty ? 'Player' : _nameCtrl.text.trim();
    try {
      final res = await http.post(
        Uri.parse('$kBaseHttpUrl/api/cricket-arena/predict-winner'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'playerId': _buyerId,
          'name': name,
          'matchId': _selectedArenaMatchId,
          'teamCode': teamCode,
          'stake': _arenaWinStake,
        }),
      );
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) {
        _sfxClick();
        _showToast('Picked $teamCode to win ($_arenaWinStake PTS)!');
        _fetchArenaState();
      } else {
        _showToast(data['error']?.toString() ?? 'Could not lock winner pick.');
      }
    } catch (_) {
      _showToast('Network error placing pick.');
    }
  }

  Future<void> _reportDuelResult(bool won, {int bonusPts = 60}) async {
    try {
      final name = _nameCtrl.text.trim().isEmpty ? 'Player' : _nameCtrl.text.trim();
      await http.post(
        Uri.parse('$kBaseHttpUrl/api/cricket-arena/duel-result'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'playerId': _buyerId, 'name': name, 'won': won, 'bonusPts': bonusPts}),
      );
      _fetchArenaState();
    } catch (_) {}
  }

  void _resetCricketDuel() {
    setState(() {
      _duelInning = 1;
      _duelRole = 'bat';
      _duelRuns = 0;
      _duelWickets = 0;
      _duelBalls = 0;
      _duelTarget = null;
      _duelPendingBat = null;
      _duelOver = false;
      _duelPredictSix = false;
      _duelBanner = 'Pick 0–6! Exact match with Bowler = OUT. Predict & hit 6 = Instant Win!';
    });
  }

  void _playCricketDuelBall(int num) {
    if (_duelOver) return;
    _sfxClick();
    int batPick;
    int bowlPick;
    if (_cricDuelMode == 'local') {
      if (_duelPendingBat == null) {
        setState(() {
          _duelPendingBat = num;
          _duelBanner = 'Batter locked secretly! Pass device to Bowler and pick 0–6.';
        });
        return;
      }
      batPick = _duelPendingBat!;
      bowlPick = num;
      _duelPendingBat = null;
    } else {
      final botNum = Random.secure().nextInt(7);
      if (_duelRole == 'bat') {
        batPick = num;
        bowlPick = botNum;
      } else {
        batPick = botNum;
        bowlPick = num;
      }
    }

    final predSix = _duelPredictSix;
    _duelPredictSix = false;

    setState(() {
      if (batPick == bowlPick) {
        _duelWickets += 1;
        _duelBalls += 1;
        _duelBanner = 'OUT! Both picked $batPick — Bowled!';
      } else {
        int runsAdd = batPick;
        bool countBall = true;
        if (batPick == 0) {
          _duelBanner = 'DOT BALL (Bat 0 vs Bowl $bowlPick)';
        } else if (batPick == 1) {
          _duelBanner = '1 RUN / WIDE (Bat 1 vs Bowl $bowlPick)';
        } else if (batPick == 2) {
          _duelBanner = 'DOUBLE! +2 runs';
        } else if (batPick == 3) {
          _duelBanner = 'TRIPLE! +3 runs';
        } else if (batPick == 4) {
          _duelBanner = 'FOUR! Boundary +4 runs';
        } else if (batPick == 5) {
          runsAdd = 5;
          countBall = false;
          _duelBanner = '4 + NO BALL! +5 runs (extra ball!)';
        } else {
          _duelBanner = 'SIX!! Huge hit +6 runs!';
        }
        _duelRuns += runsAdd;
        if (countBall) _duelBalls += 1;

        if (batPick == 6 && predSix && (_cricDuelMode == 'local' || _duelRole == 'bat')) {
          _duelOver = true;
          _duelBanner = '🎉 PREDICTED SIX HIT! INSTANT WIN (+100 PTS)!';
          _reportDuelResult(true, bonusPts: 100);
          return;
        }
      }

      if (_duelInning == 2 && _duelTarget != null && _duelRuns >= _duelTarget!) {
        _duelOver = true;
        final p1Won = _duelRole == 'bat';
        _duelBanner = _cricDuelMode == 'local'
            ? '🏆 ${p1Won ? 'Player 1' : 'Player 2'} chased $_duelTarget and WON!'
            : (p1Won ? '🏆 YOU chased $_duelTarget and WON (+60 PTS)!' : 'Computer chased $_duelTarget and won.');
        if (_cricDuelMode == 'bot') _reportDuelResult(p1Won, bonusPts: 60);
        return;
      }

      if (_duelWickets >= 2 || _duelBalls >= 12) {
        if (_duelInning == 1) {
          _duelTarget = _duelRuns + 1;
          _duelInning = 2;
          _duelRole = _duelRole == 'bat' ? 'bowl' : 'bat';
          _duelRuns = 0;
          _duelWickets = 0;
          _duelBalls = 0;
          _duelBanner = 'Innings break! Target: $_duelTarget. Roles swapped!';
        } else {
          _duelOver = true;
          final target = _duelTarget ?? 1;
          if (_duelRuns == target - 1) {
            _duelBanner = '🤝 MATCH TIED at $_duelRuns!';
          } else {
            final defended = _duelRuns < target - 1;
            final p1Won = defended ? (_duelRole == 'bowl') : false;
            _duelBanner = _cricDuelMode == 'local'
                ? '🏆 ${defended ? (_duelRole == 'bowl' ? 'Player 1' : 'Player 2') : 'Chasing team'} WON!'
                : (p1Won ? '🏆 YOU defended & WON (+60 PTS)!' : 'Computer won the match!');
            if (_cricDuelMode == 'bot') _reportDuelResult(p1Won, bonusPts: 60);
          }
        }
      }
    });
  }

  Widget _buildCricketScreen() {
    final status = _cricketStatus;
    final liveCount = (status['liveMatchCount'] as num?)?.toInt() ?? 0;
    final modeLabel = status['mode'] == 'demo' ? 'Demo Live' : (status['provider']?.toString() ?? 'Live');
    final filtered = _cricketMatches.where((raw) {
      final m = raw as Map<String, dynamic>;
      if (_cricketFilter == 'all') return true;
      return m['status'] == _cricketFilter;
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('🏏 LIVE CRICKET', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, letterSpacing: 1)),
                    Text('CricPulse · 5-min smart cache', style: TextStyle(color: Colors.grey, fontSize: 11)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (liveCount > 0 ? _pal.green : Colors.grey).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: liveCount > 0 ? _pal.green : Colors.grey),
                ),
                child: Text('$modeLabel ($liveCount)', style: TextStyle(color: liveCount > 0 ? _pal.green : Colors.grey, fontSize: 11, fontWeight: FontWeight.bold)),
              ),
              IconButton(
                onPressed: () => _fetchCricketMatches(force: true),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            children: [
              for (final f in const ['live', 'completed', 'upcoming', 'all'])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(f == 'completed' ? 'Results' : '${f[0].toUpperCase()}${f.substring(1)}'),
                    selected: _cricketFilter == f,
                    onSelected: (_) => setState(() => _cricketFilter = f),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: Text(
                    _cricketMatches.isEmpty ? 'Loading matches...' : 'No $_cricketFilter matches right now.',
                    style: const TextStyle(color: Colors.grey),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
                    final m = filtered[i] as Map<String, dynamic>;
                    final innings = (m['innings'] as List?) ?? [];
                    final balls = (m['recentBalls'] as List?) ?? [];
                    final priority = m['priority'] as Map<String, dynamic>?;
                    final isLive = m['status'] == 'live';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: isLive ? _pal.green.withValues(alpha: 0.6) : Colors.white12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text('${m['series']}', style: const TextStyle(color: Colors.grey, fontSize: 11), overflow: TextOverflow.ellipsis),
                              ),
                              if (priority?['label'] != null)
                                _miniChip('${priority!['label']}', _pal.gold),
                              const SizedBox(width: 6),
                              _miniChip(m['status'].toString().toUpperCase(), isLive ? _pal.green : Colors.grey),
                            ],
                          ),
                          const SizedBox(height: 6),
                          if (innings.isEmpty)
                            Text(
                              '${((m['teams'] as List?)?.map((t) => (t as Map)['code']).join(' vs ')) ?? 'Match'}',
                              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
                            )
                          else
                            ...innings.map((raw) {
                              final inn = raw as Map<String, dynamic>;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('${inn['teamCode']}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                                    Text(
                                      '${inn['runs']}/${inn['wickets']} (${inn['overs']} ov)',
                                      style: TextStyle(color: _pal.green, fontWeight: FontWeight.w900, fontSize: 16),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          const SizedBox(height: 4),
                          Text('${m['statusText'] ?? ''}', style: TextStyle(color: _pal.gold, fontSize: 12, fontWeight: FontWeight.bold)),
                          if (balls.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 4,
                              children: balls.reversed.take(6).toList().reversed.map((b) {
                                final s = b.toString().toUpperCase();
                                final col = s == '6'
                                    ? Colors.purpleAccent
                                    : s == '4'
                                        ? Colors.blueAccent
                                        : s == 'W'
                                            ? _pal.red
                                            : Colors.white54;
                                return _miniChip(s, col);
                              }).toList(),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildArenaScreen() {
    final s = _arenaState;
    final isOnline = s?['isOnline'] == true;
    final profile = s?['profile'] as Map<String, dynamic>?;
    final pts = (profile?['pts'] as num?)?.toInt() ?? 500;
    final liveMatches = (s?['liveMatches'] as List?) ?? [];
    final match = liveMatches.cast<Map<String, dynamic>>().where((m) => m['id'] == _selectedArenaMatchId).firstOrNull ??
        (liveMatches.isNotEmpty ? liveMatches.first as Map<String, dynamic> : null);
    final leaderboard = (s?['leaderboard'] as List?) ?? [];

    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: isOnline ? _pal.green : Colors.grey),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('⚡ CRICKET ARENA', style: TextStyle(color: _pal.gold, fontWeight: FontWeight.w900, fontSize: 17)),
                      Text(
                        isOnline ? '${liveMatches.length} live match(es) · Play Coins only' : 'Offline until next live match',
                        style: const TextStyle(color: Colors.grey, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                _miniChip(isOnline ? '● ONLINE' : '● OFFLINE', isOnline ? _pal.green : Colors.grey),
                const SizedBox(width: 6),
                _miniChip('🪙 $pts', _pal.gold),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _fetchArenaState(forceRefresh: true),
                  icon: const Icon(Icons.refresh, size: 19),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (!isOnline || match == null) ...[
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                children: [
                  const Text('⏸', style: TextStyle(fontSize: 36)),
                  const SizedBox(height: 8),
                  const Text('Cricket Arena Is Offline', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                  const SizedBox(height: 6),
                  const Text(
                    'This section automatically turns ONLINE when a cricket match is live.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: () => setState(() => _hubIndex = 0),
                    child: const Text('🎲 Play Dice Duel'),
                  ),
                ],
              ),
            ),
          ] else ...[
            // Live match selector
            DropdownButtonFormField<String>(
              initialValue: match['id'].toString(),
              dropdownColor: _pal.surface,
              decoration: const InputDecoration(
                labelText: 'Live Match',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: liveMatches.map((raw) {
                final m = raw as Map<String, dynamic>;
                final teams = (m['teams'] as List?) ?? [];
                final label = teams.map((t) => (t as Map)['code']).join(' vs ');
                return DropdownMenuItem<String>(value: m['id'].toString(), child: Text('$label (${m['format']})'));
              }).toList(),
              onChanged: (v) => setState(() => _selectedArenaMatchId = v),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${match['series']}', style: const TextStyle(color: Colors.grey, fontSize: 11)),
                  const SizedBox(height: 4),
                  Text('${match['statusText'] ?? ''}', style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold, fontSize: 13)),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: _tabPill('🎯 Ball', _arenaSubtab == 0, () => setState(() => _arenaSubtab = 0))),
                const SizedBox(width: 6),
                Expanded(child: _tabPill('🏆 Winner', _arenaSubtab == 1, () => setState(() => _arenaSubtab = 1))),
                const SizedBox(width: 6),
                Expanded(child: _tabPill('🏏 2P Duel', _arenaSubtab == 2, () => setState(() => _arenaSubtab = 2))),
              ],
            ),
            const SizedBox(height: 10),
            if (_arenaSubtab == 0) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final st in const [25, 50, 100])
                    ChoiceChip(
                      label: Text('$st PTS'),
                      selected: _arenaBallStake == st,
                      onSelected: (_) => setState(() => _arenaBallStake = st),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 4,
                crossAxisSpacing: 6,
                mainAxisSpacing: 6,
                childAspectRatio: 1.4,
                children: [
                  for (final opt in const [
                    ('0', 'Dot ×2'),
                    ('1', '1/Wd ×2'),
                    ('2', '2 ×3'),
                    ('3', '3 ×5'),
                    ('4', '4 ×4'),
                    ('5', '4+NB ×6'),
                    ('6', 'Six ×5'),
                    ('W', 'Out ×5'),
                  ])
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(2)),
                      onPressed: () => _submitBallPick(opt.$1),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(opt.$1, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                          Text(opt.$2, style: TextStyle(color: _pal.gold, fontSize: 9)),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              ...(((s?['myBallPicks'] as List?) ?? []).take(5)).map((raw) {
                final p = raw as Map<String, dynamic>;
                final status = p['status'].toString();
                final col = status == 'won' ? _pal.green : (status == 'lost' ? _pal.red : _pal.gold);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${p['matchLabel']} · Pick ${p['pick']} (${p['stake']} PTS)', style: const TextStyle(fontSize: 12)),
                      Text(
                        status == 'open' ? '⏳ Live' : (status == 'won' ? '✅ +${p['payout']}' : '❌ ${p['outcome']}'),
                        style: TextStyle(color: col, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ],
                  ),
                );
              }),
            ] else if (_arenaSubtab == 1) ...[
              Wrap(
                spacing: 6,
                children: [
                  for (final st in const [50, 100, 200])
                    ChoiceChip(
                      label: Text('$st PTS'),
                      selected: _arenaWinStake == st,
                      onSelected: (_) => setState(() => _arenaWinStake = st),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: ((match['teams'] as List?) ?? []).map((raw) {
                  final t = raw as Map<String, dynamic>;
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: parseHexColor(t['color']?.toString(), fallback: _pal.accent),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        onPressed: () => _submitWinnerPick(t['code'].toString()),
                        child: Text('${t['code']}\n(×2 PTS)', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w900)),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ] else ...[
              Row(
                children: [
                  ChoiceChip(
                    label: const Text('vs Bot'),
                    selected: _cricDuelMode == 'bot',
                    onSelected: (_) {
                      _cricDuelMode = 'bot';
                      _resetCricketDuel();
                    },
                  ),
                  const SizedBox(width: 6),
                  ChoiceChip(
                    label: const Text('2P Same Device'),
                    selected: _cricDuelMode == 'local',
                    onSelected: (_) {
                      _cricDuelMode = 'local';
                      _resetCricketDuel();
                    },
                  ),
                  const Spacer(),
                  IconButton(onPressed: _resetCricketDuel, icon: const Icon(Icons.refresh)),
                ],
              ),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF14532D),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.greenAccent.withValues(alpha: 0.4)),
                ),
                child: Column(
                  children: [
                    Text(
                      'Score: $_duelRuns/$_duelWickets (${_duelBalls ~/ 6}.${_duelBalls % 6}/2.0 ov)  ${_duelTarget != null ? '· Target $_duelTarget' : ''}',
                      style: const TextStyle(fontWeight: FontWeight.w900, color: Colors.white),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _cricDuelMode == 'local'
                          ? (_duelPendingBat == null
                              ? (_duelRole == 'bat' ? 'P1 Batting' : 'P2 Batting')
                              : 'Pass to Bowler!')
                          : (_duelRole == 'bat' ? 'You are Batting!' : 'You are Bowling!'),
                      style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                    const SizedBox(height: 4),
                    Text(_duelBanner, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: Colors.white)),
                  ],
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _duelPredictSix,
                onChanged: (v) => setState(() => _duelPredictSix = v ?? false),
                title: const Text('Call "PREDICT 6" (hit 6 = instant win +100 PTS!)', style: TextStyle(fontSize: 12)),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: [
                  for (int n = 0; n <= 6; n++)
                    SizedBox(
                      width: 44,
                      child: FilledButton(
                        style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 10)),
                        onPressed: _duelOver ? null : () => _playCricketDuelBall(n),
                        child: Text('$n', style: const TextStyle(fontWeight: FontWeight.w900)),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('🏅 ARENA LEADERBOARD', style: TextStyle(color: _pal.gold, fontSize: 11, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 4),
                  if (leaderboard.isEmpty)
                    const Text('No entries yet — make a pick or win a duel!', style: TextStyle(color: Colors.grey, fontSize: 12))
                  else
                    ...leaderboard.asMap().entries.map((e) {
                      final i = e.key;
                      final r = e.value as Map<String, dynamic>;
                      return Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('${i + 1}. ${r['name']} (${r['wins']}W/${r['losses']}L)', style: const TextStyle(fontSize: 12)),
                          Text('${r['pts']} PTS', style: TextStyle(color: i == 0 ? _pal.gold : _pal.green, fontWeight: FontWeight.bold, fontSize: 12)),
                        ],
                      );
                    }),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _gameState;
    final phase = s?['phase']?.toString();
    final arenaOnline = _arenaState?['isOnline'] == true;
    final inDiceMatch = s != null && phase != 'lobby';

    return Scaffold(
      bottomNavigationBar: inDiceMatch
          ? null
          : NavigationBar(
              backgroundColor: _pal.surface,
              indicatorColor: _pal.accent.withValues(alpha: 0.2),
              selectedIndex: _hubIndex,
              onDestinationSelected: (idx) {
                setState(() => _hubIndex = idx);
                if (idx == 1) _fetchCricketMatches();
                if (idx == 2) _fetchArenaState();
              },
              destinations: [
                const NavigationDestination(icon: Text('🎲', style: TextStyle(fontSize: 19)), label: 'Dice Duel'),
                const NavigationDestination(icon: Text('🏏', style: TextStyle(fontSize: 19)), label: 'Live Cricket'),
                NavigationDestination(
                  icon: Badge(
                    backgroundColor: arenaOnline ? _pal.green : Colors.grey,
                    smallSize: 8,
                    child: const Text('⚡', style: TextStyle(fontSize: 19)),
                  ),
                  label: 'Arena',
                ),
              ],
            ),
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
              if (_hubIndex == 1 && !inDiceMatch)
                _buildCricketScreen()
              else if (_hubIndex == 2 && !inDiceMatch)
                _buildArenaScreen()
              else if (s == null)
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
    final pCount = _homeTab == 'bot'
        ? (1 + _botCount)
        : (_homeTab == 'local' ? _localNames.length : 2);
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
              const SizedBox(width: 6),
              IconButton(
                onPressed: _toggleMute,
                icon: Text(_muted ? '🔇' : '🔊', style: const TextStyle(fontSize: 18)),
                tooltip: 'Sound',
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.black38,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: _wsConnected ? _pal.green : Colors.orange),
                ),
                child: Text(
                  _wsConnected ? '● ONLINE' : '● OFFLINE OK',
                  style: TextStyle(
                    color: _wsConnected ? _pal.green : Colors.orange,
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
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
            child: Column(
              children: [
                Text(
                  'DICE DUEL',
                  style: TextStyle(
                    fontSize: 36,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 5,
                    color: Colors.white,
                    shadows: [Shadow(color: _pal.accent.withValues(alpha: 0.7), blurRadius: 24)],
                  ),
                ),
                const SizedBox(height: 3),
                const Text(
                  'ONLINE MULTIPLAYER · VS BOT · PASS & PLAY',
                  style: TextStyle(color: Colors.grey, letterSpacing: 1.5, fontSize: 11),
                ),
                const SizedBox(height: 14),
                if (_savedOfflineSummary != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: _pal.green.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _pal.green.withValues(alpha: 0.45)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Unfinished Offline Match',
                                  style: TextStyle(color: _pal.green, fontWeight: FontWeight.bold, fontSize: 12)),
                              Text(
                                '${_savedOfflineSummary!['mode'] == 'bot' ? 'vs Computer' : 'Same Device'} · Round ${_savedOfflineSummary!['round']}',
                                style: const TextStyle(color: Colors.white70, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: _pal.green,
                            foregroundColor: Colors.black,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          onPressed: _resumeSavedOfflineMatch,
                          child: const Text('Resume', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                        IconButton(
                          onPressed: _clearOfflineSave,
                          icon: Icon(Icons.close, size: 18, color: _pal.red),
                        ),
                      ],
                    ),
                  ),
                ],
                GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: 4,
                  crossAxisSpacing: 6,
                  mainAxisSpacing: 6,
                  childAspectRatio: 2.1,
                  children: [
                    _tabPill('🌐 Create', _homeTab == 'create', () => setState(() => _homeTab = 'create')),
                    _tabPill('🔑 Join', _homeTab == 'join', () => setState(() => _homeTab = 'join')),
                    _tabPill('🤖 Bot', _homeTab == 'bot', () => setState(() => _homeTab = 'bot')),
                    _tabPill('📱 Local', _homeTab == 'local', () => setState(() => _homeTab = 'local')),
                  ],
                ),
                const SizedBox(height: 14),
                if (_homeTab != 'local') ...[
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
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_homeTab != 'join') ...[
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
                    childAspectRatio: 3.2,
                    children: [
                      _modeTile('num', '🔢 NUMBERS'),
                      _modeTile('col', '🎨 COLORS'),
                      _modeTile('mix', '🔀 MIXED'),
                      _modeTile('elim', '🚫 ELIMINATION'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _stepperCard(
                          'FACES',
                          '$_homeFaces',
                          () => setState(() {
                            _homeFaces = max(2, _homeFaces - 1);
                            _botCount = min(_botCount, max(1, _homeFaces - 1));
                            while (_localNames.length > _homeFaces) {
                              _localNames.removeLast();
                            }
                          }),
                          () => setState(() => _homeFaces = min(maxCol, _homeFaces + 1)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _stepperCard(
                          'ENTRY (PTS)',
                          '$_homeEntry',
                          () => setState(() => _homeEntry = max(1, _homeEntry - 10)),
                          () => setState(() => _homeEntry = min(100000, _homeEntry + 10)),
                        ),
                      ),
                      const SizedBox(width: 8),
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
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text('TURN TIME:  ', style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold)),
                      for (final sec in const [5, 10, 15, 30])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text('${sec}s', style: const TextStyle(fontSize: 11)),
                            selected: _homeTurnTime == sec,
                            selectedColor: _pal.accent.withValues(alpha: 0.3),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => setState(() => _homeTurnTime = sec),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Win chance: ${calcWinChance(pCount, _homeFaces)} ($pCount players)${_homeType == 'mix' ? ' · ${_homeFaces - min(kDiceColors.length, (_homeFaces - 1) ~/ 2)}N+${min(kDiceColors.length, (_homeFaces - 1) ~/ 2)}C' : ''}',
                    style: TextStyle(color: _pal.accent, fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                ],
                if (_homeTab == 'create')
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: _pal.accent,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: _createRoom,
                      child: const Text('CREATE ONLINE ROOM', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15, letterSpacing: 1.2)),
                    ),
                  )
                else if (_homeTab == 'join') ...[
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
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: _pal.green,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: _joinRoom,
                      child: const Text('JOIN ROOM', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15, letterSpacing: 1.2)),
                    ),
                  ),
                ] else if (_homeTab == 'bot') ...[
                  Row(
                    children: [
                      Expanded(
                        child: _stepperCard(
                          'BOT OPPONENTS',
                          '$_botCount',
                          () => setState(() => _botCount = max(1, _botCount - 1)),
                          () => setState(() => _botCount = min(min(5, _homeFaces - 1), _botCount + 1)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Column(
                            children: [
                              const Text('BOT STYLE', style: TextStyle(color: Colors.grey, fontSize: 10, fontWeight: FontWeight.bold)),
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  ChoiceChip(
                                    label: const Text('Normal', style: TextStyle(fontSize: 11)),
                                    selected: _botLevel == 'normal',
                                    visualDensity: VisualDensity.compact,
                                    onSelected: (_) => setState(() => _botLevel = 'normal'),
                                  ),
                                  const SizedBox(width: 6),
                                  ChoiceChip(
                                    label: const Text('Smart', style: TextStyle(fontSize: 11)),
                                    selected: _botLevel == 'smart',
                                    visualDensity: VisualDensity.compact,
                                    onSelected: (_) => setState(() => _botLevel = 'smart'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: _pal.accent,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: _startBotMatch,
                      child: const Text('🤖 PLAY VS COMPUTER (OFFLINE)', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14, letterSpacing: 1)),
                    ),
                  ),
                ] else ...[
                  ..._localNames.asMap().entries.map((entry) {
                    final idx = entry.key;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          _miniChip('P${idx + 1}', _pal.accent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextFormField(
                              key: ValueKey('local_p_${idx}_${_localNames.length}'),
                              initialValue: _localNames[idx],
                              maxLength: 20,
                              decoration: const InputDecoration(
                                counterText: '',
                                isDense: true,
                                filled: true,
                                fillColor: Colors.black54,
                                border: OutlineInputBorder(),
                              ),
                              onChanged: (v) => _localNames[idx] = v,
                            ),
                          ),
                          if (_localNames.length > 2)
                            IconButton(
                              onPressed: () => setState(() => _localNames.removeAt(idx)),
                              icon: Icon(Icons.close, color: _pal.red, size: 18),
                            ),
                        ],
                      ),
                    );
                  }),
                  OutlinedButton.icon(
                    onPressed: _localNames.length < _homeFaces
                        ? () => setState(() => _localNames.add('Player ${_localNames.length + 1}'))
                        : null,
                    icon: const Icon(Icons.person_add, size: 16),
                    label: const Text('Add Local Player'),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: _showNamesInMatch,
                    onChanged: (v) => setState(() => _showNamesInMatch = v ?? true),
                    title: const Text('Show player names during match', style: TextStyle(fontSize: 12)),
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: _pal.green,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: _startLocalMatch,
                      child: const Text('📱 START PASS & PLAY (OFFLINE)', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14, letterSpacing: 1)),
                    ),
                  ),
                ],
                if (_homeError != null && _homeError!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(_homeError!, style: TextStyle(color: _pal.red, fontWeight: FontWeight.bold)),
                ],
                const SizedBox(height: 14),
                const Text(
                  'Play Coins only (no real-money wagering). Offline modes work with no internet. In online matches, if a player goes offline the match is dismissed and the remaining player wins.',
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
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        decoration: BoxDecoration(
          color: active ? _pal.accent.withValues(alpha: 0.14) : Colors.black38,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? _pal.accent : Colors.white24),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: active ? _pal.accent : Colors.grey,
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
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
                  'MATCH RULES · ${cfg['type'].toString().toUpperCase()} · $faces Faces · $entry PTS · $rounds Rounds · ${cfg['turnTime'] ?? 10}s Turn',
                  style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Text(
                  'Win chance per pick: ${calcWinChance(players.length, faces)} (${players.length} players)',
                  style: TextStyle(color: _pal.accent, fontSize: 11),
                ),
                if (isHost) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text('Turn:', style: TextStyle(color: Colors.grey, fontSize: 11)),
                      for (final sec in const [5, 10, 15, 30])
                        ChoiceChip(
                          label: Text('${sec}s', style: const TextStyle(fontSize: 11)),
                          selected: ((cfg['turnTime'] as num?)?.toInt() ?? 10) == sec,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => _send({'type': 'updateConfig', 'config': {'turnTime': sec}}),
                        ),
                    ],
                  ),
                ],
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

    final isOffline = s['isOffline'] == true;
    final offlineMode = s['offlineMode']?.toString();
    final activePlayer = (activeIdx >= 0 && activeIdx < players.length)
        ? players[activeIdx] as Map<String, dynamic>
        : null;
    final you = players.cast<Map<String, dynamic>>().where((p) => p['isYou'] == true).firstOrNull;
    final canAct = phase == 'picking' &&
        you != null &&
        you['forfeit'] != true &&
        (!isOffline || activePlayer?['isBot'] != true);
    final liveCount = players.where((p) => p['forfeit'] != true).length;
    final faces = (cfg['faces'] as num?)?.toInt() ?? 6;

    String statusTxt;
    if (phase == 'picking' && activePlayer != null) {
      if (isOffline && offlineMode == 'bot') {
        statusTxt = activePlayer['isBot'] == true
            ? '🤖 ${activePlayer['displayName']} thinking...'
            : '🟢 YOUR TURN — PICK!';
      } else if (isOffline) {
        statusTxt = '📱 ${activePlayer['displayName']}\'s TURN';
      } else {
        statusTxt = activePlayer['isYou'] == true
            ? '🟢 YOUR TURN — PICK!'
            : "${activePlayer['displayName']}'s TURN";
      }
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
                    onTap: () {
                      if (isOffline) {
                        _showToast(offlineMode == 'bot' ? 'Offline vs Computer match' : 'Offline Pass & Play match');
                      } else {
                        _copyText('$kBaseHttpUrl/?room=$code', 'Invite link copied!');
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Text(
                        isOffline ? (offlineMode == 'bot' ? '🤖 VS BOT' : '📱 LOCAL') : code,
                        style: TextStyle(color: _pal.green, fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 1.2),
                      ),
                    ),
                  ),
                  const Spacer(),
                  Text(_matchDurationText, style: TextStyle(color: _pal.gold, fontSize: 12, fontFamily: 'monospace')),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: _toggleMute,
                    icon: Text(_muted ? '🔇' : '🔊', style: const TextStyle(fontSize: 15)),
                  ),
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
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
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
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            'Win chance per pick: ${calcWinChance(liveCount, faces)}',
            style: TextStyle(color: _pal.accent.withValues(alpha: 0.9), fontSize: 11),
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
                                if (p['isBot'] == true) _miniChip('BOT', Colors.purpleAccent),
                                if (p['isYou'] == true && p['isBot'] != true && !isOffline) _miniChip('YOU', _pal.green),
                                if (p['isYou'] == true && isOffline && offlineMode == 'bot') _miniChip('YOU', _pal.green),
                                if (p['isYou'] == true && isOffline && offlineMode == 'local') _miniChip('PICK', _pal.green),
                                if (p['isHost'] == true && !isOffline) _miniChip('HOST', _pal.gold),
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
                                final canTap = isTurn &&
                                    p['isYou'] == true &&
                                    p['isBot'] != true &&
                                    !isElim &&
                                    !isLocked &&
                                    !forfeit;
                                final colName = (item['color'] as Map?)?['name']?.toString();

                                return InkWell(
                                  onTap: canTap
                                      ? () {
                                          if (isOffline) {
                                            _offlinePick(val);
                                          } else {
                                            _send({'type': 'pick', 'val': val});
                                          }
                                        }
                                      : null,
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
                                          color: isSelected
                                              ? Colors.white
                                              : (colName == 'White' ? Colors.grey : Colors.white30),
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
                        : 'Rolled ${lastRoll['displayVals']} — +${lastRoll['split']} PTS${((lastRoll['extra'] as num?)?.toInt() ?? 0) > 0 ? ' (+${lastRoll['extra']} rem)' : ''}',
                    style: TextStyle(color: _pal.gold, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxWidth: 320),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Column(
                    children: [
                      const Text('LIVE STANDINGS',
                          style: TextStyle(color: Colors.grey, fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 1.2)),
                      const SizedBox(height: 6),
                      ...([...players]..sort((a, b) {
                        final fa = a['forfeit'] == true ? 1 : 0;
                        final fb = b['forfeit'] == true ? 1 : 0;
                        if (fa != fb) return fa - fb;
                        return ((b['bal'] as num?)?.toInt() ?? 0).compareTo((a['bal'] as num?)?.toInt() ?? 0);
                      }))
                          .asMap()
                          .entries
                          .map((entry) {
                        final i = entry.key;
                        final p = entry.value as Map<String, dynamic>;
                        final bal = (p['bal'] as num?)?.toInt() ?? 0;
                        final f = p['forfeit'] == true;
                        final isTop = i == 0 && !f && bal > 0;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 3),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: isTop ? _pal.gold.withValues(alpha: 0.14) : Colors.white.withValues(alpha: 0.03),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('${i + 1}. ${p['displayName']}${f ? ' (out)' : (p['isBot'] == true ? ' 🤖' : '')}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isTop ? _pal.gold : (f ? _pal.red : Colors.white),
                                    fontWeight: isTop ? FontWeight.bold : FontWeight.normal,
                                  )),
                              Text(f ? 'OUT' : '${bal > 0 ? '+' : ''}$bal PTS',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: isTop ? _pal.gold : (f ? _pal.red : (bal >= 0 ? _pal.green : _pal.red)),
                                  )),
                            ],
                          ),
                        );
                      }),
                    ],
                  ),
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
                    onPressed: (isHost || isOffline) ? _handleRematch : null,
                    child: Text((isHost || isOffline) ? '🔄 REMATCH' : 'WAIT HOST',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                )
              else
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: _pal.red, side: BorderSide(color: _pal.red)),
                    onPressed: canAct
                        ? () {
                            if (isOffline) {
                              _offlineSurrender();
                            } else {
                              _send({'type': 'requestSurrender'});
                            }
                          }
                        : null,
                    child: const Text('🏳️ SURRENDER'),
                  ),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: isOffline
                      ? _confirmLeaveRoom
                      : ((isHost || phase == 'ended') ? () => _send({'type': 'returnToLobby'}) : null),
                  child: Text(isOffline ? '🏠 HOME' : '⬅ LOBBY'),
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
