import 'dart:async';
import 'dart:io' as io;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:flutter/foundation.dart';

import 'firebase_options.dart';
import 'services/auth_service.dart';
import 'services/prefs_service.dart';
import 'services/notification_service.dart';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  debugPrint('🔔 Notification background : ${message.notification?.title}');
}

final ValueNotifier<ThemeMode> themeModeNotifier =
    ValueNotifier(ThemeMode.light);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  NotificationService.initialize().catchError((e) {
  debugPrint('Notification init error: $e');
});
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  runApp(const AddhaibyApp());
}

class AddhaibyApp extends StatelessWidget {
  const AddhaibyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (_, mode, __) => MaterialApp(
        title: 'ADDHAIBY',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme:
              ColorScheme.fromSeed(seedColor: const Color(0xFFD4A017)),
          useMaterial3: true,
          brightness: Brightness.light,
          scaffoldBackgroundColor: const Color(0xFFF5F5F5),
          cardColor: Colors.white,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFFD4A017),
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: const Color(0xFF121212),
          cardColor: const Color(0xFF1E1E1E),
        ),
        themeMode: mode,
        home: const HomeScreen(),
      ),
    );
  }
}

class PriceEntry {
  final String date;
  final double buyPrice;
  final double sellPrice;
  final DateTime? createdAt;

  PriceEntry({
    required this.date,
    required this.buyPrice,
    required this.sellPrice,
    this.createdAt,
  });
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedTab = 0;
  bool _isBuy = true;
  int _selectedNav = 0;
  bool _isAdminLoggedIn = false;
  bool _isDarkMode = false;
  String _selectedLanguage = 'Français';
  // Historique par métal : gold, silver, louis10, louis20
  Map<String, List<PriceEntry>> _histAll = {};
  Map<String, List<PriceEntry>> _histRecent = {};

  // ✅ karat sélectionné (18 ou 24), défaut = 18
  int _selectedKarat = 18;

  // ✅ Louis sélectionné (10 ou 20 FRANC), défaut = 10
  int _selectedLouis = 10;

  Map<String, Map<String, double>> _prices = {
    'gold': {'buy': 0, 'sell': 0},
    'silver': {'buy': 0, 'sell': 0},
    'louis10': {'buy': 0, 'sell': 0},
    'louis20': {'buy': 0, 'sell': 0},
  };

  // ✅ Anciens prix pour calculer la tendance (flèche verte/rouge)
  Map<String, Map<String, double>> _prevPrices = {
    'gold': {'buy': -1, 'sell': -1},
    'silver': {'buy': -1, 'sell': -1},
    'louis10': {'buy': -1, 'sell': -1},
    'louis20': {'buy': -1, 'sell': -1},
  };

  // ✅ Flash du prix : vert = hausse, rouge = baisse (clé = 'metal:buy|sell')
  final Map<String, bool> _flashUp = {};
  final Set<String> _flashOn = {};
  final Map<String, Timer> _flashTimers = {};

  // ✅ Calculateur de titre
  final TextEditingController _calcWeightCtrl = TextEditingController();
  final TextEditingController _calcTitreCtrl = TextEditingController();

  bool _loading = true;
  DateTime? _filterDate;
  String? _adImageUrl;
  String? _adLinkUrl;
  bool _adActive = false;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
    _listenToPrices();
    _listenToHistory();
    _listenToAd();
  }

  @override
  void dispose() {
    for (final t in _flashTimers.values) {
      t.cancel();
    }
    _calcWeightCtrl.dispose();
    _calcTitreCtrl.dispose();
    super.dispose();
  }

  void _loadPreferences() async {
    final prefs = await PrefsService.load();
    setState(() {
      _isDarkMode = prefs['isDarkMode'] as bool;
      _selectedLanguage = prefs['language'] as String;
      _isAdminLoggedIn = AuthService.isLoggedIn;
    });
    themeModeNotifier.value =
        _isDarkMode ? ThemeMode.dark : ThemeMode.light;
  }

  void _toggleDarkMode(bool value) {
    setState(() => _isDarkMode = value);
    themeModeNotifier.value = value ? ThemeMode.dark : ThemeMode.light;
    PrefsService.saveDarkMode(value);
  }

  void _triggerFlash(String metalKey, String side, bool up) {
    final key = '$metalKey:$side';
    _flashUp[key] = up;
    _flashOn.add(key);
    _flashTimers[key]?.cancel();
    _flashTimers[key] = Timer(const Duration(milliseconds: 1800), () {
      if (!mounted) return;
      setState(() => _flashOn.remove(key));
    });
  }

  void _listenToPrices() {
    FirebaseFirestore.instance
        .collection('prices')
        .snapshots()
        .listen((snapshot) {
      setState(() {
        for (var doc in snapshot.docs) {
          final data = doc.data();
          final buy = (data['buy'] as num?)?.toDouble() ?? 0;
          final sell = (data['sell'] as num?)?.toDouble() ?? 0;
          final oldBuy = _prices[doc.id]?['buy'] ?? -1;
          final oldSell = _prices[doc.id]?['sell'] ?? -1;

          // Ancien prix (flèche verte/rouge) + flash : seulement si le prix a changé
          final prev = _prevPrices[doc.id] ?? {'buy': -1.0, 'sell': -1.0};
          if (oldBuy > 0 && oldBuy != buy) {
            prev['buy'] = oldBuy;
            _triggerFlash(doc.id, 'buy', buy > oldBuy);
          }
          if (oldSell > 0 && oldSell != sell) {
            prev['sell'] = oldSell;
            _triggerFlash(doc.id, 'sell', sell > oldSell);
          }
          _prevPrices[doc.id] = prev;
          _prices[doc.id] = {'buy': buy, 'sell': sell};
          _loading = false;
        }
      });
    });
  }

  void _listenToHistory() {
    FirebaseFirestore.instance
        .collection('history')
        .orderBy('createdAt', descending: true)
        .snapshots()
        .listen((snapshot) {
      final all = <String, List<PriceEntry>>{};
      final recent = <String, List<PriceEntry>>{};
      final limit = DateTime.now().subtract(const Duration(days: 2));

      for (var doc in snapshot.docs) {
        final d = doc.data();
        DateTime? createdAt;
        final ts = d['createdAt'];
        if (ts is Timestamp) createdAt = ts.toDate();

        final entry = PriceEntry(
          date: d['date'] as String? ?? '',
          buyPrice: (d['buy'] as num?)?.toDouble() ?? 0,
          sellPrice: (d['sell'] as num?)?.toDouble() ?? 0,
          createdAt: createdAt,
        );

        // gold / louis10 / louis20 ; tout le reste = argent (comme avant)
        final raw = d['metal'] as String? ?? 'silver';
        final key = (raw == 'gold' || raw == 'louis10' || raw == 'louis20')
            ? raw
            : 'silver';

        all.putIfAbsent(key, () => <PriceEntry>[]).add(entry);
        if (createdAt == null || createdAt.isAfter(limit)) {
          recent.putIfAbsent(key, () => <PriceEntry>[]).add(entry);
        }
      }
      setState(() {
        _histAll = all;
        _histRecent = recent;
      });
    });
  }

  void _listenToAd() {
    FirebaseFirestore.instance
        .collection('config')
        .doc('ad')
        .snapshots()
        .listen((doc) {
      if (doc.exists) {
        final img = (doc.data()?['imageUrl'] as String? ?? '')
            .replaceAll('"', '')
            .trim();
        final lnk = (doc.data()?['linkUrl'] as String? ?? '')
            .replaceAll('"', '')
            .trim();
        setState(() {
          _adImageUrl = img;
          _adLinkUrl = lnk;
          _adActive = doc.data()?['active'] as bool? ?? false;
        });
      }
    });
  }

  bool get _isAr => _selectedLanguage == 'العربية';
  String _tr(String fr, String ar) => _isAr ? ar : fr;

  // 0 = or, 1 = argent, 2 = louis
  String get _metal => _selectedTab == 0
      ? 'gold'
      : _selectedTab == 1
          ? 'silver'
          : (_selectedLouis == 20 ? 'louis20' : 'louis10');

  String get _priceUnit => _selectedTab == 2 ? 'MAD/pièce' : 'MAD/g';

  // 24k = 18k × 1.3333 (uniquement pour l'or)
  double get _priceMult =>
      (_selectedTab == 0 && _selectedKarat == 24) ? 1.3333 : 1.0;

  // Prix de base (18k pour l'or) selon Buy/Sell
  double get _basePrice18k => _isBuy
      ? (_prices[_metal]?['buy'] ?? 0)
      : (_prices[_metal]?['sell'] ?? 0);

  // ✅ Prix affiché selon karat / louis sélectionné
  double get _currentPrice => _basePrice18k * _priceMult;

  bool? get _isPriceUp {
    final currRaw = _basePrice18k;
    final prevLive = _isBuy
        ? (_prevPrices[_metal]?['buy'] ?? -1)
        : (_prevPrices[_metal]?['sell'] ?? -1);
    final mult = _priceMult;

    final curr = currRaw * mult;
    double prev;

    if (prevLive > 0) {
      prev = prevLive * mult;
    } else {
      final allHistory = _histAll[_metal] ?? const <PriceEntry>[];
      if (allHistory.isEmpty) return null;
      final h0Raw = _isBuy ? allHistory[0].buyPrice : allHistory[0].sellPrice;
      prev = h0Raw * mult;
      if (curr == prev && allHistory.length >= 2) {
        final h1Raw =
            _isBuy ? allHistory[1].buyPrice : allHistory[1].sellPrice;
        prev = h1Raw * mult;
      }
    }

    if (curr > prev) return true;
    if (curr < prev) return false;
    return null;
  }

  List<PriceEntry> get _currentHistory =>
      _histRecent[_metal] ?? const <PriceEntry>[];

  List<PriceEntry> get _filteredHistory {
    if (_filterDate == null) return _currentHistory;
    final allHistory = _histAll[_metal] ?? const <PriceEntry>[];
    return allHistory.where((e) {
      if (e.createdAt == null) return false;
      return e.createdAt!.year == _filterDate!.year &&
          e.createdAt!.month == _filterDate!.month &&
          e.createdAt!.day == _filterDate!.day;
    }).toList();
  }

  Future<void> _pickFilterDate() async {
    final now = DateTime.now();
    final pick = await showDatePicker(
      context: context,
      initialDate: _filterDate ?? now,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now,
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.light(
            primary: Color(0xFFD4A017),
            onPrimary: Colors.white,
          ),
        ),
        child: child!,
      ),
    );
    if (pick != null) setState(() => _filterDate = pick);
  }

  String _translate(String key) {
    if (_selectedLanguage == 'العربية') {
      switch (key) {
        case 'ADDHAIBY':                            return 'ADDHAIBY';
        case 'Accueil':                             return 'الرئيسية';
        case 'Acheter de l\'or':                    return 'شراء الذهب';
        case 'Paramètres':                          return 'الإعدادات';
        case 'Or (ذهب)':                            return 'ذهب';
        case 'Silver / Argent (فضة)':               return 'فضة';
        case 'Buy (شراء)':                          return 'شراء';
        case 'Sell (بيع)':                          return 'بيع';
        case 'Recent rates':                        return 'آخر الأسعار';
        case 'Filtrer par date':                    return 'تصفية حسب التاريخ';
        case 'Affichage des 2 derniers jours':      return 'عرض آخر يومين';
        case 'Aucun prix pour cette date':          return 'لا توجد أسعار لهذا التاريخ';
        case 'Aucun historique disponible':         return 'لا يوجد سجل متاح';
        case 'Voir tout':                           return 'عرض الكل';
        case 'Actuel':                              return 'الحالي';
        case 'Achat':                               return 'شراء';
        case 'Vente':                               return 'بيع';
        case 'Apparence':                           return 'المظهر';
        case 'Langue':                              return 'اللغة';
        case 'Admin':                               return 'مدير';
        case 'Ouvrir le panneau admin':             return 'فتح لوحة التحكم';
        case 'Modifier les prix':                   return 'تعديل الأسعار';
        case 'Gérer la publicité':                  return 'إدارة الإعلانات';
        case 'Se déconnecter':                      return 'تسجيل الخروج';
        case 'Jour':                                return 'نهار';
        case 'Nuit':                                return 'ليل';
        case 'Connexion Admin':                     return 'تسجيل دخول المدير';
        case 'Espace Publicitaire':                 return 'مساحة إعلانية';
        case 'Contactez-nous pour annoncer ici':    return 'اتصل بنا للإعلان هنا';
        case "Or d'occasion\npour investissement":  return 'ذهب مستعمل\nللاستثمار';
        case 'Bijoux en or':                        return 'مجوهرات ذهبية';
        case 'Bijoux en platine':                   return 'مجوهرات بلاتينية';
        case 'Bijoux en argent':                    return 'مجوهرات فضية';
        case 'Contactez-nous via nos réseaux sociaux pour ces catégories': return 'اتصل بنا عبر شبكاتنا الاجتماعية لهذه الفئات';
        case 'Louis (اللويز)':                      return 'اللويز';
        case 'Calculateur':                         return 'الحاسبة';
        default: return key;
      }
    }
    return key;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor:
          _isDarkMode ? const Color(0xFF121212) : const Color(0xFFF5F5F5),
      body: _selectedNav == 0
          ? _buildHomeBody()
          : _selectedNav == 1
              ? _buildBuyBody()
              : _selectedNav == 2
                  ? _buildCalculatorBody()
                  : _buildSettingsBody(),
      bottomNavigationBar: _buildBottomNav(),
    );
  }

  Widget _buildHomeBody() {
    return Column(children: [
      _buildHeader(),
      Expanded(
        child: _loading
            ? const Center(
                child: CircularProgressIndicator(color: Color(0xFFD4A017)))
            : SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildMetalTabs(),
                      const SizedBox(height: 12),
                      _buildBuySellAndKaratRow(),
                      const SizedBox(height: 20),
                      _buildPriceCard(),
                      if (_adActive) ...[
                        const SizedBox(height: 20),
                        _buildAdBanner(),
                      ],
                      const SizedBox(height: 24),
                      _buildHistorySection(),
                      const SizedBox(height: 16),
                    ]),
              ),
      ),
    ]);
  }

  Widget _buildHeader() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 50, 20, 20),
      color: const Color(0xFFD4A017),
      child: Column(
        children: [
          const Text(
            'ADDHAIBY',
            style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: Colors.white,
                letterSpacing: 2),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 2),
          const Text(
            ' ',
            style: TextStyle(
                fontSize: 13,
                color: Colors.white70,
                fontWeight: FontWeight.w400,
                letterSpacing: 1),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildMetalTabs() {
    void select(int i) => setState(() {
          _selectedTab = i;
          _selectedKarat = 18;
        });
    const gold = Color(0xFFD4A017);
    return Wrap(spacing: 10, runSpacing: 8, children: [
      _chipTab(_tr('Or', 'ذهب'), 0, _selectedTab, select, gold),
      _chipTab(
          _tr('Argent', 'فضة'), 1, _selectedTab, select, gold),
      _chipTab(_tr('Louis', 'اللويز'), 2, _selectedTab, select, gold),
    ]);
  }

  Widget _chipTab(String label, int index, int current, Function(int) onTap,
      Color color) {
    final selected = current == index;
    return GestureDetector(
      onTap: () => onTap(index),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? color
              : (_isDarkMode ? const Color(0xFF1E1E1E) : Colors.white),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color),
        ),
        child: Text(label,
            style: TextStyle(
                color: selected ? Colors.white : color,
                fontWeight: FontWeight.w600,
                fontSize: 13)),
      ),
    );
  }

  Widget _buildBuySellAndKaratRow() {
    final left = Row(mainAxisSize: MainAxisSize.min, children: [
      _buySellChip(_tr('Achat', 'شراء'), true),
      const SizedBox(width: 10),
      _buySellChip(_tr('Vente', 'بيع'), false),
    ]);

    // À droite : 18k / 24k (or) ou 10 FRANC / 20 FRANC (louis)
    Widget? right;
    if (_selectedTab == 0) {
      right = Row(mainAxisSize: MainAxisSize.min, children: [
        _karatBtn(18),
        const SizedBox(width: 8),
        _karatBtn(24),
      ]);
    } else if (_selectedTab == 2) {
      right = Row(mainAxisSize: MainAxisSize.min, children: [
        _pillBtn('10 FRANC', _selectedLouis == 10,
            () => setState(() => _selectedLouis = 10),
            compact: true),
        const SizedBox(width: 6),
        _pillBtn('20 FRANC', _selectedLouis == 20,
            () => setState(() => _selectedLouis = 20),
            compact: true),
      ]);
    }

    if (right == null) return Row(children: [left]);

    // Même ligne si la place suffit ; sinon le groupe de droite passe dessous
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 10,
        children: [left, right],
      ),
    );
  }

  Widget _karatBtn(int karat) => _pillBtn('${karat}k',
      _selectedKarat == karat, () => setState(() => _selectedKarat = karat));

  Widget _pillBtn(String label, bool selected, VoidCallback onTap,
      {bool compact = false}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFFD4A017)
              : (_isDarkMode ? const Color(0xFF1E1E1E) : Colors.white),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xFFD4A017)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : const Color(0xFFD4A017),
            fontWeight: FontWeight.bold,
            fontSize: compact ? 12 : 13,
          ),
        ),
      ),
    );
  }

  Widget _buySellChip(String label, bool isBuy) {
    final selected = _isBuy == isBuy;
    final color = isBuy ? Colors.green : Colors.red;
    return GestureDetector(
      onTap: () => setState(() => _isBuy = isBuy),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? color
              : (_isDarkMode ? const Color(0xFF1E1E1E) : Colors.white),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color),
        ),
        child: Row(children: [
          if (selected) const Icon(Icons.check, size: 14, color: Colors.white),
          if (selected) const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  color: selected ? Colors.white : color,
                  fontWeight: FontWeight.w600,
                  fontSize: 13)),
        ]),
      ),
    );
  }

  Widget _buildPriceCard() {
    final isUp = _isPriceUp;
    final isAr = _isAr;
    final isLouis = _selectedTab == 2;

    // ✅ Flash vert/rouge quand le prix change
    final flashKey = '$_metal:${_isBuy ? 'buy' : 'sell'}';
    final flashing = _flashOn.contains(flashKey);
    final flashColor =
        (_flashUp[flashKey] ?? true) ? Colors.green : Colors.red;

    // ✅ Phrase du prix (dans la langue de l'app)
    String priceLabel;
    if (_selectedTab == 0) {
      final k = _selectedKarat;
      if (isAr) {
        priceLabel = _isBuy
            ? 'سعر الذهب التقريبي لليوم (عيار $k) هو'
            : 'سعر بيع الذهب التقريبي لليوم (عيار $k) هو';
      } else {
        priceLabel = _isBuy
            ? "Prix approximatif de l'or aujourd'hui (${k}k)"
            : "Prix approximatif de vente de l'or aujourd'hui (${k}k)";
      }
    } else if (_selectedTab == 1) {
      if (isAr) {
        priceLabel = _isBuy
            ? 'سعر الفضة التقريبي لليوم هو'
            : 'سعر بيع الفضة التقريبي لليوم هو';
      } else {
        priceLabel = _isBuy
            ? "Prix approximatif de l'argent aujourd'hui"
            : "Prix approximatif de vente de l'argent aujourd'hui";
      }
    } else {
      final n = _selectedLouis;
      if (isAr) {
        priceLabel = _isBuy
            ? 'سعر اللويز $n فرنك التقريبي لليوم هو'
            : 'سعر بيع اللويز $n فرنك التقريبي لليوم هو';
      } else {
        priceLabel = _isBuy
            ? 'Prix approximatif du Louis $n francs aujourd\'hui'
            : 'Prix approximatif de vente du Louis $n francs aujourd\'hui';
      }
    }

    final normalPriceColor =
        _isDarkMode ? Colors.white : const Color(0xFF1A1A1A);

    // Partie gauche : phrase + prix + unité
    final info = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        priceLabel,
        style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color:
                _isDarkMode ? Colors.grey.shade300 : Colors.grey.shade700),
        textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
        textAlign: isAr ? TextAlign.right : TextAlign.left,
      ),
      const SizedBox(height: 10),
      FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 350),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              decoration: BoxDecoration(
                color: flashColor.withValues(alpha: flashing ? 1.0 : 0.0),
                borderRadius: BorderRadius.circular(10),
              ),
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 350),
                style: TextStyle(
                    fontSize: 42,
                    fontWeight: FontWeight.bold,
                    color: flashing ? Colors.white : normalPriceColor),
                child: Text(_currentPrice.toStringAsFixed(2)),
              ),
            ),
            const SizedBox(width: 10),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Icon(
                isUp == null
                    ? Icons.trending_flat
                    : (isUp ? Icons.trending_up : Icons.trending_down),
                color: isUp == null
                    ? Colors.grey
                    : (isUp ? Colors.green : Colors.red),
                size: 36,
              ),
            ),
          ],
        ),
      ),
      Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(_priceUnit,
              style: TextStyle(
                  fontSize: 14,
                  color:
                      _isDarkMode ? Colors.grey.shade400 : Colors.grey)),
          if (_selectedTab == 0 || isLouis)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFFD4A017).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                    color: const Color(0xFFD4A017).withValues(alpha: 0.4)),
              ),
              child: Text(
                _selectedTab == 0
                    ? '${_selectedKarat}k'
                    : '$_selectedLouis FRANC',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFD4A017),
                ),
              ),
            ),
        ],
      ),
    ]);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: _isDarkMode
                ? Colors.black.withValues(alpha: 0.3)
                : Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // ✅ Louis : photo de la pièce à droite du prix
        if (isLouis)
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(child: info),
            const SizedBox(width: 12),
            Image.asset(
              'assets/louis${_selectedLouis}.png',
              width: 88,
              height: 88,
              fit: BoxFit.contain,
              errorBuilder: (c, e, s) => const SizedBox.shrink(),
            ),
          ])
        else
          info,
        const SizedBox(height: 14),
        // ✅ Avertissement
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline,
              size: 14,
              color: _isDarkMode
                  ? Colors.orange.shade300
                  : Colors.orange.shade800),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _tr("Nous n'achetons ni ne vendons d'or brut.",
                  'نحن لا نبيع ولا نشتري أي ذهب خام'),
              textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
              style: TextStyle(
                fontSize: 11.5,
                fontStyle: FontStyle.italic,
                color: _isDarkMode
                    ? Colors.orange.shade200
                    : Colors.orange.shade900,
              ),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _buildHistorySection() {
    final displayed = _filteredHistory;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(_translate('Recent rates'),
            style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color:
                    _isDarkMode ? Colors.white : const Color(0xFF1A1A1A))),
        Text('${displayed.length} entrée(s)',
            style: TextStyle(
                fontSize: 12,
                color:
                    _isDarkMode ? Colors.grey.shade400 : Colors.grey)),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: GestureDetector(
            onTap: _pickFilterDate,
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: _filterDate != null
                    ? const Color(0xFFD4A017).withValues(alpha: 0.12)
                    : (_isDarkMode ? const Color(0xFF1E1E1E) : Colors.white),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _filterDate != null
                      ? const Color(0xFFD4A017)
                      : (_isDarkMode
                          ? Colors.grey.shade700
                          : Colors.grey.shade300),
                ),
              ),
              child: Row(children: [
                Icon(Icons.calendar_today,
                    size: 16,
                    color: _filterDate != null
                        ? const Color(0xFFD4A017)
                        : (_isDarkMode
                            ? Colors.grey.shade400
                            : Colors.grey)),
                const SizedBox(width: 8),
                Text(
                  _filterDate != null
                      ? '${_filterDate!.day.toString().padLeft(2, '0')}/'
                          '${_filterDate!.month.toString().padLeft(2, '0')}/'
                          '${_filterDate!.year}'
                      : _translate('Filtrer par date'),
                  style: TextStyle(
                    color: _filterDate != null
                        ? const Color(0xFFD4A017)
                        : (_isDarkMode
                            ? Colors.grey.shade400
                            : Colors.grey),
                    fontWeight: _filterDate != null
                        ? FontWeight.w600
                        : FontWeight.normal,
                    fontSize: 13,
                  ),
                ),
              ]),
            ),
          ),
        ),
        if (_filterDate != null) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () => setState(() => _filterDate = null),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.red.shade200),
              ),
              child:
                  Icon(Icons.close, size: 16, color: Colors.red.shade400),
            ),
          ),
        ],
      ]),
      const SizedBox(height: 10),
      if (_filterDate == null)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.blue.shade50,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            Icon(Icons.info_outline,
                size: 14, color: Colors.blue.shade400),
            const SizedBox(width: 6),
            Text(_translate('Affichage des 2 derniers jours'),
                style: TextStyle(
                    fontSize: 11, color: Colors.blue.shade600)),
          ]),
        ),
      if (_filterDate != null)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0xFFD4A017).withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            const Icon(Icons.filter_list,
                size: 14, color: Color(0xFFD4A017)),
            const SizedBox(width: 6),
            Text(
              'Résultats pour le ${_filterDate!.day.toString().padLeft(2, '0')}/'
              '${_filterDate!.month.toString().padLeft(2, '0')}/'
              '${_filterDate!.year}',
              style: const TextStyle(
                  fontSize: 11, color: Color(0xFFD4A017)),
            ),
          ]),
        ),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFD4A017).withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Date',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: Color(0xFF8B6914))),
              Row(children: [
                const Icon(Icons.arrow_downward,
                    size: 13, color: Colors.green),
                const SizedBox(width: 4),
                Text(_translate('Achat'),
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: Colors.green)),
                const SizedBox(width: 16),
                const Icon(Icons.arrow_upward,
                    size: 13, color: Colors.red),
                const SizedBox(width: 4),
                Text(_translate('Vente'),
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: Colors.red)),
              ]),
            ]),
      ),
      const SizedBox(height: 8),
      if (displayed.isEmpty)
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
              color: _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
              borderRadius: BorderRadius.circular(12)),
          child: Center(
            child: Column(children: [
              Icon(Icons.search_off,
                  size: 40, color: Colors.grey.shade300),
              const SizedBox(height: 8),
              Text(
                _filterDate != null
                    ? _translate('Aucun prix pour cette date')
                    : _translate('Aucun historique disponible'),
                style: const TextStyle(color: Colors.grey),
              ),
              if (_filterDate != null)
                TextButton.icon(
                  onPressed: () => setState(() => _filterDate = null),
                  icon: const Icon(Icons.refresh, size: 14),
                  label: Text(_translate('Voir tout'),
                      style: const TextStyle(fontSize: 12)),
                ),
            ]),
          ),
        )
      else
        ...displayed.map((e) => _buildHistoryRow(e, displayed)),
    ]);
  }

  Widget _buildHistoryRow(PriceEntry e, List<PriceEntry> list) {
    final idx = list.indexOf(e);
    final isLatest = idx == 0 && _filterDate == null;

    bool? buyTrend;
    bool? sellTrend;
    if (idx < list.length - 1) {
      final prev = list[idx + 1];
      if (e.buyPrice > prev.buyPrice) buyTrend = true;
      if (e.buyPrice < prev.buyPrice) buyTrend = false;
      if (e.sellPrice > prev.sellPrice) sellTrend = true;
      if (e.sellPrice < prev.sellPrice) sellTrend = false;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isLatest
            ? const Color(0xFFD4A017).withValues(alpha: 0.08)
            : (_isDarkMode ? const Color(0xFF1E1E1E) : Colors.white),
        borderRadius: BorderRadius.circular(12),
        border: isLatest
            ? Border.all(
                color: const Color(0xFFD4A017).withValues(alpha: 0.3))
            : null,
      ),
      child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (isLatest)
                Container(
                  margin: const EdgeInsets.only(bottom: 4),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFD4A017),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(_translate('Actuel'),
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold)),
                ),
              Text(e.date,
                  style: TextStyle(
                      color: isLatest
                          ? const Color(0xFF8B6914)
                          : (_isDarkMode
                              ? Colors.grey.shade400
                              : Colors.grey),
                      fontSize: 13,
                      fontWeight: isLatest
                          ? FontWeight.w600
                          : FontWeight.normal)),
            ]),
            Row(children: [
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Row(children: [
                  Icon(
                    buyTrend == null
                        ? Icons.arrow_downward
                        : (buyTrend ? Icons.arrow_upward : Icons.arrow_downward),
                    size: 13,
                    color: buyTrend == null
                        ? Colors.green
                        : (buyTrend ? Colors.green : Colors.red),
                  ),
                  Text(' ${e.buyPrice.toStringAsFixed(2)}',
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.green)),
                ]),
                Text(_priceUnit,
                    style:
                        const TextStyle(fontSize: 10, color: Colors.grey)),
              ]),
              const SizedBox(width: 16),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Row(children: [
                  Icon(
                    sellTrend == null
                        ? Icons.arrow_upward
                        : (sellTrend ? Icons.arrow_upward : Icons.arrow_downward),
                    size: 13,
                    color: sellTrend == null
                        ? Colors.red
                        : (sellTrend ? Colors.green : Colors.red),
                  ),
                  Text(' ${e.sellPrice.toStringAsFixed(2)}',
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.red)),
                ]),
                Text(_priceUnit,
                    style:
                        const TextStyle(fontSize: 10, color: Colors.grey)),
              ]),
            ]),
          ]),
    );
  }

  Widget _buildAdBanner() {
    return GestureDetector(
      onTap: () async {
        if (_adLinkUrl != null && _adLinkUrl!.isNotEmpty) {
          final uri = Uri.tryParse(_adLinkUrl!);
          if (uri != null && await canLaunchUrl(uri)) {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          }
        }
      },
      child: Container(
        width: double.infinity,
        height: 130,
        decoration: BoxDecoration(
          color: _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 12,
                offset: const Offset(0, 4))
          ],
          border: Border.all(
              color: const Color(0xFFD4A017).withValues(alpha: 0.25),
              width: 1.2),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(15),
          child: (_adImageUrl != null &&
                  _adImageUrl!.isNotEmpty &&
                  _adImageUrl!.startsWith('http'))
              ? Image.network(
                  _adImageUrl!,
                  fit: BoxFit.cover,
                  width: double.infinity,
                  loadingBuilder: (_, child, progress) {
                    if (progress == null) return child;
                    return const Center(
                        child: CircularProgressIndicator(
                            color: Color(0xFFD4A017)));
                  },
                  errorBuilder: (_, __, ___) => _adPlaceholder(),
                )
              : _adPlaceholder(),
        ),
      ),
    );
  }

  Widget _adPlaceholder() {
    return Container(
      color: const Color(0xFFFDF6E3),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.campaign,
            size: 40,
            color: const Color(0xFFD4A017).withValues(alpha: 0.45)),
        const SizedBox(height: 8),
        Text(_translate('Espace Publicitaire'),
            style: const TextStyle(
                color: Color(0xFFD4A017),
                fontWeight: FontWeight.w600,
                fontSize: 14)),
        Text(_translate('Contactez-nous pour annoncer ici'),
            style: TextStyle(color: Colors.grey.shade400, fontSize: 11)),
      ]),
    );
  }

  Widget _buildBuyBody() {
    final cats = [
      {
        'label': _translate("Or d'occasion\npour investissement"),
        'icon': Icons.savings
      },
      {'label': _translate('Bijoux en or'), 'icon': Icons.diamond},
      {
        'label': _translate('Bijoux en platine'),
        'icon': Icons.circle_outlined
      },
      {
        'label': _translate('Bijoux en argent'),
        'icon': Icons.radio_button_unchecked
      },
    ];

    return Column(children: [
      _buildHeader(),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                children: cats.map((c) => _buildCategoryCard(c)).toList(),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _translate('Contactez-nous via nos réseaux sociaux pour ces catégories'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: _isDarkMode ? Colors.grey.shade400 : Colors.grey.shade600,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _socialBtn(
                    FontAwesomeIcons.facebookF,
                    const Color(0xFF1877F2),
                    "https://www.facebook.com/share/1Cm6RexgVS/?mibextid=wwXIfr"),
                const SizedBox(width: 24),
                _socialBtn(
                    FontAwesomeIcons.instagram,
                    const Color(0xFFE1306C),
                    "https://www.instagram.com/addhaiby?igsh=MWs4aG1qZmNrZXVncQ=="),
                const SizedBox(width: 24),
                _socialBtn(FontAwesomeIcons.whatsapp,
                    const Color(0xFF25D366), "https://wa.me/212678660346"),
              ],
            ),
            const SizedBox(height: 16),
          ]),
        ),
      ),
    ]);
  }

 Widget _buildCategoryCard(Map<String, dynamic> cat) {
  return GestureDetector(
    onTap: () => _showCategoryContactSheet(cat['label'] as String),
    child: Container(
      decoration: BoxDecoration(
        color: _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: (_isDarkMode ? Colors.grey.shade700 : Colors.grey.shade200),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(cat['icon'] as IconData,
              size: 48, color: const Color(0xFFD4A017)),
          const SizedBox(height: 12),
          Text(
            cat['label'] as String,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: _isDarkMode ? Colors.white : Colors.black87,
            ),
          ),
        ],
      ),
    ),
  );
}

void _showCategoryContactSheet(String category) {
  showModalBottomSheet(
    context: context,
    backgroundColor: _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 16),
          const Icon(Icons.diamond, size: 40, color: Color(0xFFD4A017)),
          const SizedBox(height: 12),
          Text(
            category.replaceAll('\n', ' '),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: _isDarkMode ? Colors.white : Colors.black87,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _translate(
                'Contactez-nous via nos réseaux sociaux pour ces catégories'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
          ),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _socialBtn(FontAwesomeIcons.facebookF, const Color(0xFF1877F2),
                  "https://www.facebook.com/share/1Cm6RexgVS/?mibextid=wwXIfr"),
              const SizedBox(width: 24),
              _socialBtn(FontAwesomeIcons.instagram, const Color(0xFFE1306C),
                  "https://www.instagram.com/addhaiby?igsh=MWs4aG1qZmNrZXVncQ=="),
              const SizedBox(width: 24),
              _socialBtn(FontAwesomeIcons.whatsapp, const Color(0xFF25D366),
                  "https://wa.me/212678660346"),
            ],
          ),
          const SizedBox(height: 12),
        ],
      ),
    ),
  );
}

  Widget _socialBtn(dynamic icon, Color color, String url) {
    return GestureDetector(
      onTap: () async {
        final Uri uri = Uri.parse(url);
        if (await canLaunchUrl(uri)) {
          await launchUrl(uri, mode: LaunchMode.externalApplication);
        }
      },
      child: Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Center(
          child: icon is IconData
              ? Icon(icon, color: Colors.white, size: 24)
              : FaIcon(icon, color: Colors.white, size: 24),
        ),
      ),
    );
  }

  Widget _buildSettingsBody() {
    return Column(children: [
      _buildHeader(),
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_translate('Apparence'),
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: _isDarkMode
                            ? Colors.white
                            : Colors.black87)),
                const SizedBox(height: 8),
                Row(children: [
                  _toggleBtn(_translate('Jour'), true),
                  const SizedBox(width: 8),
                  _toggleBtn(_translate('Nuit'), false),
                ]),
                const SizedBox(height: 20),
                Text(_translate('Langue'),
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: _isDarkMode
                            ? Colors.white
                            : Colors.black87)),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                      border: Border.all(
                          color: _isDarkMode
                              ? Colors.grey.shade700
                              : Colors.grey.shade300),
                      borderRadius: BorderRadius.circular(8)),
                  child: DropdownButton<String>(
                    value: _selectedLanguage,
                    underline: const SizedBox(),
                    dropdownColor: _isDarkMode
                        ? const Color(0xFF1E1E1E)
                        : Colors.white,
                    style: TextStyle(
                        color: _isDarkMode
                            ? Colors.white
                            : Colors.black87),
                    items: const [
                      DropdownMenuItem(
                          value: 'Français', child: Text('Français')),
                      DropdownMenuItem(
                          value: 'العربية', child: Text('العربية')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _selectedLanguage = value);
                        PrefsService.saveLanguage(value);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 30),
                Text(_translate('Admin'),
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: _isDarkMode
                            ? Colors.white
                            : Colors.black87)),
                const SizedBox(height: 12),
                if (!_isAdminLoggedIn)
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: () => _showLoginDialog(context),
                      icon: const Icon(Icons.admin_panel_settings),
                      label: Text(_translate('Ouvrir le panneau admin')),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF8B4513),
                        foregroundColor: Colors.white,
                        padding:
                            const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30)),
                      ),
                    ),
                  )
                else ...[
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: () => _showAdminPanel(context),
                      icon: const Icon(Icons.edit),
                      label: Text(_translate('Modifier les prix')),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFD4A017),
                        foregroundColor: Colors.white,
                        padding:
                            const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: () => _showAdDialog(context),
                      icon: const Icon(Icons.campaign),
                      label: Text(_translate('Gérer la publicité')),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF4CAF50),
                        foregroundColor: Colors.white,
                        padding:
                            const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton.icon(
                      onPressed: () async {
                        await AuthService.signOut();
                        setState(() => _isAdminLoggedIn = false);
                        if (mounted) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            const SnackBar(
                                content: Text('👋 Déconnecté'),
                                backgroundColor: Colors.grey),
                          );
                        }
                      },
                      icon: const Icon(Icons.logout, color: Colors.red),
                      label: Text(_translate('Se déconnecter'),
                          style:
                              const TextStyle(color: Colors.red)),
                    ),
                  ),
                ],
                const SizedBox(height: 20),
              ]),
        ),
      ),
    ]);
  }

  Widget _toggleBtn(String label, bool isDay) {
    final isSelected = (isDay && !_isDarkMode) || (!isDay && _isDarkMode);
    return GestureDetector(
      onTap: () => _toggleDarkMode(!isDay),
      child: Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? const Color(0xFFD4A017)
              : (_isDarkMode ? const Color(0xFF1E1E1E) : Colors.white),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
              color: _isDarkMode
                  ? Colors.grey.shade700
                  : Colors.grey.shade300),
        ),
        child: Row(children: [
          if (isSelected)
            const Icon(Icons.check, size: 14, color: Colors.white),
          if (isSelected) const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  color: isSelected
                      ? Colors.white
                      : (_isDarkMode
                          ? Colors.white70
                          : Colors.black87),
                  fontWeight: FontWeight.w500)),
        ]),
      ),
    );
  }

  void _showLoginDialog(BuildContext context) {
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    bool obscure = true;
    String? error;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setD) => AlertDialog(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20)),
          backgroundColor:
              _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
          title: Column(children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(
                  color: Color(0xFFD4A017), shape: BoxShape.circle),
              child: const Icon(Icons.admin_panel_settings,
                  color: Colors.white, size: 30),
            ),
            const SizedBox(height: 8),
            Text(_translate('Connexion Admin'),
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: _isDarkMode
                        ? Colors.white
                        : Colors.black87)),
            const Text('ADDHAIBY',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: emailCtrl,
              keyboardType: TextInputType.emailAddress,
              style: TextStyle(
                  color:
                      _isDarkMode ? Colors.white : Colors.black87),
              decoration: InputDecoration(
                labelText: 'Email',
                prefixIcon: const Icon(Icons.email_outlined),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: passCtrl,
              obscureText: obscure,
              style: TextStyle(
                  color:
                      _isDarkMode ? Colors.white : Colors.black87),
              decoration: InputDecoration(
                labelText: 'Mot de passe',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  icon: Icon(obscure
                      ? Icons.visibility_off
                      : Icons.visibility),
                  onPressed: () => setD(() => obscure = !obscure),
                ),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Row(children: [
                  const Icon(Icons.error_outline,
                      color: Colors.red, size: 16),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(error!,
                          style: const TextStyle(
                              color: Colors.red, fontSize: 12))),
                ]),
              ),
            ],
          ]),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuler',
                  style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () async {
                final email = emailCtrl.text.trim();
                final pass = passCtrl.text;
                if (email.isEmpty || pass.isEmpty) {
                  setD(() =>
                      error = 'Veuillez remplir tous les champs.');
                  return;
                }
                setD(() => error = null);
                final errMsg = await AuthService.signIn(email, pass);
                if (errMsg != null) {
                  setD(() => error = errMsg);
                } else {
                  setState(() => _isAdminLoggedIn = true);
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (context.mounted) _showAdminPanel(context);
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD4A017),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text('Se connecter'),
            ),
          ],
        ),
      ),
    );
  }

  // Clé Firestore selon le choix du menu admin
  String _adminKey(String label) {
    if (label.startsWith('Louis 10')) return 'louis10';
    if (label.startsWith('Louis 20')) return 'louis20';
    return label.contains('gold') ? 'gold' : 'silver';
  }

  void _showAdminPanel(BuildContext context) {
    String selectedMetal = 'Or (gold)';
    final buyCtrl = TextEditingController(
        text: _prices['gold']!['buy']!.toStringAsFixed(2));
    final sellCtrl = TextEditingController(
        text: _prices['gold']!['sell']!.toStringAsFixed(2));
    bool saving = false;
    bool sendNotif = true; // ✅ l'admin choisit : notifier les clients ou non

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setD) => AlertDialog(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20)),
          backgroundColor:
              _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
          title: Row(children: [
            const Icon(Icons.edit, color: Color(0xFFD4A017)),
            const SizedBox(width: 8),
            Text('Admin — Saisie des prix',
                style: TextStyle(
                    color: _isDarkMode
                        ? Colors.white
                        : Colors.black87)),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              value: selectedMetal,
              dropdownColor:
                  _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
              style: TextStyle(
                  color:
                      _isDarkMode ? Colors.white : Colors.black87),
              decoration: InputDecoration(
                labelText: 'Métal',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              items: const [
                DropdownMenuItem(
                    value: 'Or (gold)', child: Text('Or (gold)')),
                DropdownMenuItem(
                    value: 'Argent (silver)',
                    child: Text('Argent (silver)')),
                DropdownMenuItem(
                    value: 'Louis 10 FRANC',
                    child: Text('Louis 10 FRANC')),
                DropdownMenuItem(
                    value: 'Louis 20 FRANC',
                    child: Text('Louis 20 FRANC')),
              ],
              onChanged: (val) {
                setD(() {
                  selectedMetal = val!;
                  final k = _adminKey(val);
                  buyCtrl.text =
                      _prices[k]!['buy']!.toStringAsFixed(2);
                  sellCtrl.text =
                      _prices[k]!['sell']!.toStringAsFixed(2);
                });
              },
            ),
            const SizedBox(height: 16),
            TextField(
              controller: buyCtrl,
              keyboardType: TextInputType.number,
              style: TextStyle(
                  color:
                      _isDarkMode ? Colors.white : Colors.black87),
              decoration: InputDecoration(
                labelText: selectedMetal.startsWith('Louis')
                    ? "Prix d'achat (MAD/pièce)"
                    : selectedMetal.contains('gold')
                        ? "Prix d'achat (MAD/g) — 18k"
                        : "Prix d'achat (MAD/g)",
                prefixIcon: const Icon(Icons.arrow_downward,
                    color: Colors.green),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: sellCtrl,
              keyboardType: TextInputType.number,
              style: TextStyle(
                  color:
                      _isDarkMode ? Colors.white : Colors.black87),
              decoration: InputDecoration(
                labelText: selectedMetal.startsWith('Louis')
                    ? 'Prix de vente (MAD/pièce)'
                    : selectedMetal.contains('gold')
                        ? 'Prix de vente (MAD/g) — 18k'
                        : 'Prix de vente (MAD/g)',
                prefixIcon: const Icon(Icons.arrow_upward,
                    color: Colors.red),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 10),
            if (selectedMetal.contains('gold'))
            StatefulBuilder(builder: (ctx2, setD2) {
              buyCtrl.addListener(() => setD2(() {}));
              sellCtrl.addListener(() => setD2(() {}));
              final buy24 =
                  (double.tryParse(buyCtrl.text) ?? 0) * 1.3333;
              final sell24 =
                  (double.tryParse(sellCtrl.text) ?? 0) * 1.3333;
              return Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFD4A017)
                      .withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: const Color(0xFFD4A017)
                          .withValues(alpha: 0.3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                        '24k (calculé automatiquement × 1.3333)',
                        style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFF8B6914))),
                    const SizedBox(height: 4),
                    Text(
                      'Achat: ${buy24.toStringAsFixed(2)} MAD/g  |  Vente: ${sell24.toStringAsFixed(2)} MAD/g',
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFD4A017)),
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: sendNotif,
              activeThumbColor: const Color(0xFFD4A017),
              onChanged: (v) => setD(() => sendNotif = v),
              title: Text(
                'Envoyer une notification aux clients',
                style: TextStyle(
                    fontSize: 14,
                    color: _isDarkMode ? Colors.white : Colors.black87),
              ),
              subtitle: Text(
                sendNotif
                    ? 'Les clients seront notifiés du nouveau prix'
                    : 'Le prix sera mis à jour sans notification',
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
          ]),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuler',
                  style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton.icon(
              onPressed: saving
                  ? null
                  : () async {
                      final k = _adminKey(selectedMetal);
                      final buy =
                          double.tryParse(buyCtrl.text) ??
                              _prices[k]!['buy']!;
                      final sell =
                          double.tryParse(sellCtrl.text) ??
                              _prices[k]!['sell']!;
                      final now = DateTime.now();
                      final date =
                          '${now.day.toString().padLeft(2, '0')}/'
                          '${now.month.toString().padLeft(2, '0')}/'
                          '${now.year}  '
                          '${now.hour.toString().padLeft(2, '0')}:'
                          '${now.minute.toString().padLeft(2, '0')}';
                      setD(() => saving = true);
                      final db = FirebaseFirestore.instance;
                      await db
                          .collection('prices')
                          .doc(k)
                          .set({
                        'buy': buy,
                        'sell': sell,
                        'updatedAt': date,
                      }, SetOptions(merge: true));
                      await db.collection('history').add({
                        'metal': k,
                        'buy': buy,
                        'sell': sell,
                        'date': date,
                        'createdAt': FieldValue.serverTimestamp(),
                      });
                      final notifError = sendNotif
                          ? await NotificationService.sendPriceNotification(
                              metal: k,
                              buyPrice: buy,
                              sellPrice: sell,
                            )
                          : null;
                      setD(() => saving = false);
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        if (notifError == null) {
                          // Succès réel
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            SnackBar(
                              content: Text(sendNotif
                                  ? '✅ Prix mis à jour et notification envoyée !'
                                  : '✅ Prix mis à jour (sans notification)'),
                              backgroundColor: Colors.green,
                              duration: Duration(seconds: 4),
                            ),
                          );
                        } else {
                          // Échec : afficher l'erreur réelle dans un dialogue lisible
                          showDialog(
                            context: context,
                            builder: (dctx) => AlertDialog(
                              title: const Text('⚠️ Prix mis à jour, MAIS notification non envoyée'),
                              content: SingleChildScrollView(
                                child: SelectableText(
                                  'Le prix a bien été enregistré.\n\n'
                                  'Mais l\'envoi de la notification a échoué :\n\n'
                                  '$notifError',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dctx),
                                  child: const Text('Fermer'),
                                ),
                              ],
                            ),
                          );
                        }
                      }
                    },
              icon: saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.save),
              label: Text(
                  saving ? 'Enregistrement...' : 'Enregistrer'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD4A017),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showAdDialog(BuildContext context) {
    final rawImage = (_adImageUrl ?? '').replaceAll('"', '').trim();
    final rawLink = (_adLinkUrl ?? '').replaceAll('"', '').trim();
    final imageCtrl = TextEditingController(text: rawImage);
    final linkCtrl = TextEditingController(text: rawLink);
    bool adEnabled = _adActive;
    bool saving = false;
    bool showPreview = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setD) => AlertDialog(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20)),
          backgroundColor:
              _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
          title: Row(children: [
            const Icon(Icons.campaign, color: Color(0xFF4CAF50)),
            const SizedBox(width: 8),
            Text(_translate('Gérer la publicité'),
                style: TextStyle(
                    color: _isDarkMode
                        ? Colors.white
                        : Colors.black87)),
          ]),
          content: SingleChildScrollView(
            child:
                Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: adEnabled
                      ? Colors.green.shade50
                      : (_isDarkMode
                          ? const Color(0xFF2C2C2C)
                          : Colors.grey.shade100),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: adEnabled
                          ? Colors.green.shade200
                          : (_isDarkMode
                              ? Colors.grey.shade700
                              : Colors.grey.shade300)),
                ),
                child: Row(
                    mainAxisAlignment:
                        MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                          crossAxisAlignment:
                              CrossAxisAlignment.start,
                          children: [
                            Text(
                                adEnabled
                                    ? 'Publicité activée'
                                    : 'Publicité désactivée',
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: adEnabled
                                        ? Colors.green.shade700
                                        : (_isDarkMode
                                            ? Colors.white70
                                            : Colors.grey))),
                            Text(
                                "Visible sur l'écran d'accueil",
                                style: TextStyle(
                                    fontSize: 11,
                                    color: _isDarkMode
                                        ? Colors.grey.shade400
                                        : Colors.grey.shade500)),
                          ]),
                      Switch(
                        value: adEnabled,
                        activeColor: Colors.green,
                        onChanged: (v) =>
                            setD(() => adEnabled = v),
                      ),
                    ]),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: imageCtrl,
                keyboardType: TextInputType.url,
                style: TextStyle(
                    color: _isDarkMode
                        ? Colors.white
                        : Colors.black87),
                onChanged: (_) =>
                    setD(() => showPreview = false),
                decoration: InputDecoration(
                  labelText: "URL de l'image",
                  hintText: 'https://exemple.com/pub.jpg',
                  prefixIcon: const Icon(Icons.image_outlined,
                      color: Color(0xFFD4A017)),
                  suffixIcon: imageCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear,
                              color: Colors.grey),
                          onPressed: () {
                            imageCtrl.clear();
                            setD(() => showPreview = false);
                          })
                      : null,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: linkCtrl,
                keyboardType: TextInputType.url,
                style: TextStyle(
                    color: _isDarkMode
                        ? Colors.white
                        : Colors.black87),
                decoration: InputDecoration(
                  labelText: 'Lien de redirection (clic)',
                  hintText: 'https://votresite.com',
                  prefixIcon: const Icon(Icons.link,
                      color: Color(0xFFD4A017)),
                  suffixIcon: linkCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear,
                              color: Colors.grey),
                          onPressed: () {
                            linkCtrl.clear();
                            setD(() {});
                          })
                      : null,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 16),
              if (imageCtrl.text.trim().startsWith('http'))
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () =>
                        setD(() => showPreview = !showPreview),
                    icon: Icon(
                        showPreview
                            ? Icons.visibility_off
                            : Icons.visibility,
                        color: const Color(0xFFD4A017)),
                    label: Text(
                        showPreview
                            ? 'Masquer aperçu'
                            : 'Voir aperçu',
                        style: const TextStyle(
                            color: Color(0xFFD4A017))),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(
                          color: Color(0xFFD4A017)),
                      shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(12)),
                    ),
                  ),
                ),
              if (showPreview &&
                  imageCtrl.text.trim().startsWith('http')) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(
                    imageCtrl.text.trim(),
                    height: 90,
                    width: double.infinity,
                    fit: BoxFit.cover,
                    loadingBuilder: (_, child, progress) {
                      if (progress == null) return child;
                      return const SizedBox(
                          height: 90,
                          child: Center(
                              child: CircularProgressIndicator(
                                  color: Color(0xFFD4A017))));
                    },
                    errorBuilder: (_, __, ___) => Container(
                      height: 90,
                      color: Colors.grey.shade100,
                      child: const Center(
                          child: Column(
                        mainAxisAlignment:
                            MainAxisAlignment.center,
                        children: [
                          Icon(Icons.broken_image,
                              color: Colors.grey),
                          SizedBox(height: 4),
                          Text('Image introuvable',
                              style: TextStyle(
                                  color: Colors.grey,
                                  fontSize: 12)),
                        ],
                      )),
                    ),
                  ),
                ),
              ],
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuler',
                  style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton.icon(
              onPressed: saving
                  ? null
                  : () async {
                      setD(() => saving = true);
                      await FirebaseFirestore.instance
                          .collection('config')
                          .doc('ad')
                          .set({
                        'imageUrl': imageCtrl.text.trim(),
                        'linkUrl': linkCtrl.text.trim(),
                        'active': adEnabled,
                        'updatedAt':
                            DateTime.now().toIso8601String(),
                      }, SetOptions(merge: true));
                      setD(() => saving = false);
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        ScaffoldMessenger.maybeOf(context)
                            ?.showSnackBar(SnackBar(
                          content: Text(adEnabled
                              ? '✅ Publicité activée !'
                              : '🚫 Publicité désactivée.'),
                          backgroundColor: adEnabled
                              ? Colors.green
                              : Colors.grey,
                        ));
                      }
                    },
              icon: saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.save),
              label: Text(
                  saving ? 'Enregistrement...' : 'Enregistrer'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF4CAF50),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ───────────────────────── Calculateur de titre ─────────────────────────
  double? _parseNum(String s) => double.tryParse(s.trim().replaceAll(',', '.'));

  // 2 chiffres après la virgule, SANS arrondir (73.66848 -> 73.66)
  String _fmtTrunc2(double v) {
    final str = v.toStringAsFixed(8);
    final dot = str.indexOf('.');
    return str.substring(0, dot + 3);
  }

  Widget _buildCalculatorBody() {
    final w = _parseNum(_calcWeightCtrl.text);
    final t = _parseNum(_calcTitreCtrl.text);
    final hasInput = _calcWeightCtrl.text.trim().isNotEmpty ||
        _calcTitreCtrl.text.trim().isNotEmpty;
    final titreInvalid = t != null && (t <= 0 || t > 1000);
    final valid = w != null && w > 0 && t != null && t > 0 && t <= 1000;

    // 18k = poids ÷ 750 × titre   |   24k = résultat 18k ÷ 24 × 18
    final eq18 = valid ? w / 750 * t : 0.0;
    final eq24 = eq18 / 24 * 18;

    final textColor = _isDarkMode ? Colors.white : const Color(0xFF1A1A1A);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => FocusScope.of(context).unfocus(),
      child: Column(children: [
        _buildHeader(),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _tr('Calculateur de titre', 'حاسبة العيار'),
                          style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: textColor),
                        ),
                        if (hasInput)
                          TextButton.icon(
                            onPressed: () => setState(() {
                              _calcWeightCtrl.clear();
                              _calcTitreCtrl.clear();
                            }),
                            icon: const Icon(Icons.refresh, size: 16),
                            label: Text(_tr('Effacer', 'مسح')),
                            style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFFD4A017)),
                          ),
                      ]),
                  const SizedBox(height: 12),
                  _calcField(_calcWeightCtrl, _tr('Poids (g)', 'الوزن (غ)'),
                      'ex: 75,48', Icons.scale),
                  const SizedBox(height: 12),
                  _calcField(
                      _calcTitreCtrl,
                      _tr('Titre / Dowa9', 'العيار'),
                      _tr('ex: 732', 'مثال: 732'),
                      Icons.percent),
                  const SizedBox(height: 20),
                  if (valid) ...[
                    _calcResultCard(
                        _tr('Équivalent 750 (18k)', 'ما يعادل 750 (عيار 18)'),
                        _tr('poids ÷ 750 × titre', 'الوزن ÷ 750 × العيار'),
                        eq18),
                    const SizedBox(height: 12),
                    _calcResultCard(
                        _tr('Équivalent 1000 (24k)',
                            'ما يعادل 1000 (عيار 24)'),
                        _tr('résultat 18k ÷ 24 × 18',
                            'نتيجة عيار 18 ÷ 24 × 18'),
                        eq24),
                  ] else
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: titreInvalid
                            ? Colors.red.withValues(alpha: 0.08)
                            : const Color(0xFFD4A017).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        titreInvalid
                            ? _tr('Titre invalide (entre 1 et 1000).',
                                'العيار غير صحيح (بين 1 و 1000).')
                            : _tr(
                                'Entrez le poids et le titre pour voir le résultat.',
                                'أدخل الوزن والعيار لعرض النتيجة.'),
                        textDirection:
                            _isAr ? TextDirection.rtl : TextDirection.ltr,
                        style: TextStyle(
                            fontSize: 13,
                            color: titreInvalid
                                ? Colors.red.shade400
                                : const Color(0xFF8B6914)),
                      ),
                    ),
                ]),
          ),
        ),
      ]),
    );
  }

  Widget _calcField(TextEditingController c, String label, String hint,
      IconData icon) {
    return TextField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      onChanged: (_) => setState(() {}),
      style: TextStyle(
          fontSize: 18,
          color: _isDarkMode ? Colors.white : Colors.black87),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, color: const Color(0xFFD4A017)),
        filled: true,
        fillColor: _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFD4A017), width: 2),
        ),
      ),
    );
  }

  Widget _calcResultCard(String label, String formula, double value) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: const Color(0xFFD4A017).withValues(alpha: 0.5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: _isDarkMode ? 0.3 : 0.06),
            blurRadius: 10,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: _isDarkMode
                    ? Colors.grey.shade300
                    : Colors.grey.shade700)),
        const SizedBox(height: 6),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(_fmtTrunc2(value),
              style: const TextStyle(
                  fontSize: 38,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFD4A017))),
          const SizedBox(width: 8),
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('g',
                style: TextStyle(fontSize: 16, color: Colors.grey)),
          ),
        ]),
        const SizedBox(height: 2),
        Text(formula,
            style: TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: _isDarkMode ? Colors.grey.shade500 : Colors.grey)),
      ]),
    );
  }

  Widget _buildBottomNav() {
    return BottomNavigationBar(
      currentIndex: _selectedNav,
      onTap: (i) => setState(() => _selectedNav = i),
      selectedItemColor: const Color(0xFFD4A017),
      unselectedItemColor:
          _isDarkMode ? Colors.grey.shade400 : Colors.grey,
      backgroundColor:
          _isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
      type: BottomNavigationBarType.fixed,
      items: [
        BottomNavigationBarItem(
            icon: const Icon(Icons.home),
            label: _translate('Accueil')),
        BottomNavigationBarItem(
            icon: const Icon(Icons.store),
            label: _translate("Acheter de l'or")),
        BottomNavigationBarItem(
            icon: const Icon(Icons.calculate),
            label: _translate('Calculateur')),
        BottomNavigationBarItem(
            icon: const Icon(Icons.settings),
            label: _translate('Paramètres')),
      ],
    );
  }
}