// lib/screens/dashboard_screen.dart
//
// Drop this file into your existing Flutter project.
// It reads from:
//   /households/{householdId}/sensor_data
//
// Make sure your pubspec.yaml has:
//   firebase_database: ^10.x.x
//
// Usage — navigate here after login and pass the household ID:
//   Navigator.pushReplacement(context, MaterialPageRoute(
//     builder: (_) => DashboardScreen(householdId: 'F6IqArgQRDg67nk8DKWQjrlkAcJ2'),
//   ));

import 'dart:async';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// ─────────────────────────────────────────────
// DATA MODEL
// ─────────────────────────────────────────────
class SensorData {
  final double voltage;
  final double current1;
  final double power1;
  final double energy1;
  final double current2;
  final double power2;
  final double energy2;
  final double energyTotal;
  final double bill1;
  final double bill2;
  final double billTotal;
  final double rate;

  const SensorData({
    this.voltage = 0,
    this.current1 = 0,
    this.power1 = 0,
    this.energy1 = 0,
    this.current2 = 0,
    this.power2 = 0,
    this.energy2 = 0,
    this.energyTotal = 0,
    this.bill1 = 0,
    this.bill2 = 0,
    this.billTotal = 0,
    this.rate = 15,
  });

  factory SensorData.fromMap(Map<dynamic, dynamic> m) {
    double g(String k) => (m[k] as num?)?.toDouble() ?? 0.0;
    
    Map<dynamic, dynamic> slot1 = m['slot1'] is Map ? m['slot1'] : {};
    Map<dynamic, dynamic> slot2 = m['slot2'] is Map ? m['slot2'] : {};
    Map<dynamic, dynamic> summary = m['summary'] is Map ? m['summary'] : m;

    double s1(String k) => (slot1[k] as num?)?.toDouble() ?? g('${k}_1');
    double s2(String k) => (slot2[k] as num?)?.toDouble() ?? g('${k}_2');
    double sum(String k, [String? fallback]) => (summary[k] as num?)?.toDouble() ?? (fallback != null ? g(fallback) : 0.0);

    double energy1 = s1('energy');
    double energy2 = s2('energy');
    double rate = sum('electricity_rate', 'rate');
    if (rate == 0) rate = 15.0; // fallback

    return SensorData(
      voltage: sum('voltage', 'voltage'),
      current1: s1('current'),
      power1: s1('power'),
      energy1: energy1,
      current2: s2('current'),
      power2: s2('power'),
      energy2: energy2,
      energyTotal: sum('energy_total', 'energy_total'),
      bill1: g('bill_1') > 0 ? g('bill_1') : (energy1 * rate),
      bill2: g('bill_2') > 0 ? g('bill_2') : (energy2 * rate),
      billTotal: sum('bill_total', 'bill_total'),
      rate: rate,
    );
  }
}

// ─────────────────────────────────────────────
// SCREEN
// ─────────────────────────────────────────────
class DashboardScreen extends StatefulWidget {
  final String householdId;
  final String householdName;

  const DashboardScreen({
    super.key,
    required this.householdId,
    this.householdName = 'My Household',
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with TickerProviderStateMixin {
  SensorData _data = const SensorData();
  bool _loading = true;
  bool _online = false;

  late StreamSubscription<DatabaseEvent> _sub;
  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;

  // Colour palette
  static const _bg = Color(0xFF0A0E1A);
  static const _surface = Color(0xFF111827);
  static const _card = Color(0xFF1A2235);
  static const _accent = Color(0xFF00D4FF);
  static const _accentGreen = Color(0xFF00E5A0);
  static const _accentOrange = Color(0xFFFF8C42);
  static const _accentRed = Color(0xFFFF4D6D);
  static const _textPrimary = Color(0xFFE8F0FE);
  static const _textSecondary = Color(0xFF8A99B3);

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
    ));

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );

    _listenToFirebase();
  }

  void _listenToFirebase() {
    final ref = FirebaseDatabase.instance
        .ref('households/${widget.householdId}/sensor_data');

    _sub = ref.onValue.listen(
      (event) {
        if (!mounted) return;
        final raw = event.snapshot.value;
        setState(() {
          _loading = false;
          if (raw != null && raw is Map) {
            _data = SensorData.fromMap(raw);
            _online = true;
          } else {
            _online = false;
          }
        });
      },
      onError: (_) {
        if (!mounted) return;
        setState(() { _loading = false; _online = false; });
      },
    );
  }

  @override
  void dispose() {
    _sub.cancel();
    _pulseCtrl.dispose();
    super.dispose();
  }

  // ───────────────── BUILD ─────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: _loading
            ? _buildLoader()
            : CustomScrollView(
                physics: const BouncingScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(child: _buildHeader()),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList(
                      delegate: SliverChildListDelegate([
                        _buildVoltageCard(),
                        const SizedBox(height: 14),
                        _buildBillSummary(),
                        const SizedBox(height: 14),
                        _buildSlotsRow(),
                        const SizedBox(height: 14),
                        _buildEnergyRow(),
                        const SizedBox(height: 24),
                      ]),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  // ──────────── LOADER ────────────
  Widget _buildLoader() {
    return const Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CircularProgressIndicator(color: _accent),
          SizedBox(height: 16),
          Text('Connecting to device…',
              style: TextStyle(color: _textSecondary, fontSize: 14)),
        ],
      ),
    );
  }

  // ──────────── HEADER ────────────
  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF111827), _bg],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: Row(
        children: [
          // Icon
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _accent.withValues(alpha: 0.3)),
            ),
            child: const Icon(Icons.bolt_rounded, color: _accent, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.householdName,
                  style: const TextStyle(
                    color: _textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Energy Monitor',
                  style: TextStyle(
                    color: _textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          // Live badge
          AnimatedBuilder(
            animation: _pulseAnim,
            builder: (_, _) => Opacity(
              opacity: _online ? _pulseAnim.value : 0.4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: _online
                      ? _accentGreen.withValues(alpha: 0.15)
                      : _accentRed.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: _online
                        ? _accentGreen.withValues(alpha: 0.5)
                        : _accentRed.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: _online ? _accentGreen : _accentRed,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _online ? 'LIVE' : 'OFFLINE',
                      style: TextStyle(
                        color: _online ? _accentGreen : _accentRed,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ──────────── VOLTAGE CARD ────────────
  Widget _buildVoltageCard() {
    return _GlowCard(
      glowColor: _accent,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _label('SUPPLY VOLTAGE'),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      _data.voltage.toStringAsFixed(1),
                      style: const TextStyle(
                        color: _accent,
                        fontSize: 48,
                        fontWeight: FontWeight.w800,
                        height: 1.0,
                        letterSpacing: -2,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8, left: 4),
                      child: Text('V',
                          style: TextStyle(
                              color: _accent,
                              fontSize: 20,
                              fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Rate: ₱${_data.rate.toStringAsFixed(2)}/kWh',
                  style: const TextStyle(color: _textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          // Voltage gauge ring
          _VoltageRing(voltage: _data.voltage),
        ],
      ),
    );
  }

  // ──────────── BILL SUMMARY ────────────
  Widget _buildBillSummary() {
    return _GlowCard(
      glowColor: _accentOrange,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label('TOTAL BILL ESTIMATE'),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('₱',
                  style: TextStyle(
                      color: _accentOrange,
                      fontSize: 28,
                      fontWeight: FontWeight.w600)),
              const SizedBox(width: 2),
              Text(
                _data.billTotal.toStringAsFixed(2),
                style: const TextStyle(
                  color: _accentOrange,
                  fontSize: 44,
                  fontWeight: FontWeight.w800,
                  height: 1.0,
                  letterSpacing: -2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _miniStat(
                    'Slot 1', '₱${_data.bill1.toStringAsFixed(2)}', _accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _miniStat(
                    'Slot 2', '₱${_data.bill2.toStringAsFixed(2)}', _accentGreen),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _miniStat(
                    'Total kWh',
                    '${_data.energyTotal.toStringAsFixed(3)} kWh',
                    _accentOrange),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ──────────── SLOT CARDS ────────────
  Widget _buildSlotsRow() {
    return Row(
      children: [
        Expanded(
          child: _SlotCard(
            label: 'SLOT 1',
            subtitle: '5A Sensor',
            current: _data.current1,
            power: _data.power1,
            energy: _data.energy1,
            bill: _data.bill1,
            color: _accent,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _SlotCard(
            label: 'SLOT 2',
            subtitle: '20A Sensor',
            current: _data.current2,
            power: _data.power2,
            energy: _data.energy2,
            bill: _data.bill2,
            color: _accentGreen,
          ),
        ),
      ],
    );
  }

  // ──────────── ENERGY ROW ────────────
  Widget _buildEnergyRow() {
    return _GlowCard(
      glowColor: _accentGreen,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label('ENERGY CONSUMPTION'),
          const SizedBox(height: 14),
          _EnergyBar(
            label: 'Slot 1 (5A)',
            value: _data.energy1,
            total: _data.energyTotal == 0 ? 1 : _data.energyTotal,
            color: _accent,
          ),
          const SizedBox(height: 10),
          _EnergyBar(
            label: 'Slot 2 (20A)',
            value: _data.energy2,
            total: _data.energyTotal == 0 ? 1 : _data.energyTotal,
            color: _accentGreen,
          ),
          const SizedBox(height: 14),
          Divider(color: Colors.white10),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Total Consumption',
                  style: TextStyle(color: _textSecondary, fontSize: 13)),
              Text(
                '${_data.energyTotal.toStringAsFixed(4)} kWh',
                style: const TextStyle(
                    color: _textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ──────────── HELPERS ────────────
  static Widget _label(String text) => Text(
        text,
        style: const TextStyle(
          color: _textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.2,
        ),
      );

  static Widget _miniStat(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  color: color.withValues(alpha: 0.7),
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8)),
          const SizedBox(height: 3),
          Text(value,
              style: TextStyle(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// SLOT CARD WIDGET
// ─────────────────────────────────────────────
class _SlotCard extends StatelessWidget {
  final String label;
  final String subtitle;
  final double current;
  final double power;
  final double energy;
  final double bill;
  final Color color;

  const _SlotCard({
    required this.label,
    required this.subtitle,
    required this.current,
    required this.power,
    required this.energy,
    required this.bill,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final bool noLoad = current == 0;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2235),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withValues(alpha: 0.25)),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.08),
            blurRadius: 16,
            spreadRadius: 0,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label,
                  style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.2)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: noLoad
                      ? Colors.white.withValues(alpha: 0.05)
                      : color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  noLoad ? 'NO LOAD' : 'ACTIVE',
                  style: TextStyle(
                    color: noLoad ? const Color(0xFF8A99B3) : color,
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(subtitle,
              style: const TextStyle(
                  color: Color(0xFF8A99B3), fontSize: 10)),
          const SizedBox(height: 14),

          // Current
          _row(Icons.electric_meter_rounded, 'Current',
              '${current.toStringAsFixed(3)} A', color),
          const SizedBox(height: 8),
          _row(Icons.flash_on_rounded, 'Power',
              '${power.toStringAsFixed(1)} W', color),
          const SizedBox(height: 8),
          _row(Icons.battery_charging_full_rounded, 'Energy',
              '${energy.toStringAsFixed(4)} kWh', color),
          const SizedBox(height: 10),
          Divider(color: Colors.white10, height: 1),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Est. Bill',
                  style: TextStyle(color: Color(0xFF8A99B3), fontSize: 12)),
              Text('₱${bill.toStringAsFixed(2)}',
                  style: TextStyle(
                      color: color,
                      fontSize: 16,
                      fontWeight: FontWeight.w700)),
            ],
          ),
        ],
      ),
    );
  }

  static Widget _row(IconData icon, String label, String value, Color color) {
    return Row(
      children: [
        Icon(icon, color: color.withValues(alpha: 0.6), size: 14),
        const SizedBox(width: 6),
        Text(label,
            style: const TextStyle(
                color: Color(0xFF8A99B3), fontSize: 11)),
        const Spacer(),
        Text(value,
            style: const TextStyle(
                color: Color(0xFFE8F0FE),
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      ],
    );
  }
}

// ─────────────────────────────────────────────
// GLOW CARD
// ─────────────────────────────────────────────
class _GlowCard extends StatelessWidget {
  final Widget child;
  final Color glowColor;

  const _GlowCard({required this.child, required this.glowColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2235),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glowColor.withValues(alpha: 0.2)),
        boxShadow: [
          BoxShadow(
            color: glowColor.withValues(alpha: 0.07),
            blurRadius: 20,
            spreadRadius: 0,
          ),
        ],
      ),
      child: child,
    );
  }
}

// ─────────────────────────────────────────────
// VOLTAGE RING
// ─────────────────────────────────────────────
class _VoltageRing extends StatelessWidget {
  final double voltage;
  const _VoltageRing({required this.voltage});

  @override
  Widget build(BuildContext context) {
    // 200–260 V is the "normal" range for PH
    final double pct = ((voltage - 180) / (280 - 180)).clamp(0.0, 1.0);
    return SizedBox(
      width: 80,
      height: 80,
      child: Stack(
        alignment: Alignment.center,
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: pct),
            duration: const Duration(milliseconds: 800),
            curve: Curves.easeOut,
            builder: (_, v, _) => CircularProgressIndicator(
              value: v,
              strokeWidth: 6,
              backgroundColor: Colors.white10,
              valueColor: const AlwaysStoppedAnimation(
                  DashboardScreen._accent),
              strokeCap: StrokeCap.round,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${(pct * 100).round()}%',
                style: const TextStyle(
                  color: DashboardScreen._accent,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Text('norm',
                  style: TextStyle(
                      color: DashboardScreen._textSecondary,
                      fontSize: 9)),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────
// ENERGY BAR
// ─────────────────────────────────────────────
class _EnergyBar extends StatelessWidget {
  final String label;
  final double value;
  final double total;
  final Color color;

  const _EnergyBar({
    required this.label,
    required this.value,
    required this.total,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final pct = (value / total).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: const TextStyle(
                    color: DashboardScreen._textSecondary, fontSize: 12)),
            Text('${value.toStringAsFixed(4)} kWh',
                style: TextStyle(
                    color: color, fontSize: 12, fontWeight: FontWeight.w600)),
          ],
        ),
        const SizedBox(height: 6),
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: pct),
          duration: const Duration(milliseconds: 900),
          curve: Curves.easeOut,
          builder: (_, v, _) => ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: v,
              minHeight: 8,
              backgroundColor: Colors.white10,
              valueColor: AlwaysStoppedAnimation(color),
            ),
          ),
        ),
      ],
    );
  }
}
