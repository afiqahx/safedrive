import 'package:flutter/material.dart';
import 'services/api_service.dart';

class ReportPage extends StatefulWidget {
  final int userID;

  const ReportPage({super.key, required this.userID});

  @override
  State<ReportPage> createState() => _ReportPageState();
}

class _ReportPageState extends State<ReportPage> {
  List<Map<String, dynamic>> trips = [];
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadTrips();
  }

  Future<void> _loadTrips() async {
    final result = await ApiService.getTrips(widget.userID);
    if (!mounted) return;
    setState(() {
      trips = result;
      isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final warnings = trips.fold<int>(
      0,
      (sum, trip) => sum + (int.tryParse('${trip['totalAlerts']}') ?? 0),
    );
    final seconds = trips.fold<int>(
      0,
      (sum, trip) => sum + (int.tryParse('${trip['durationSeconds']}') ?? 0),
    );
    final driveTime = seconds >= 3600
        ? '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m'
        : '${seconds ~/ 60}m';
    final stats = [
      _StatCard(label: 'Trips', value: '${trips.length}'),
      _StatCard(label: 'Warnings', value: '$warnings'),
      _StatCard(label: 'Driving time', value: driveTime),
    ];

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Driving Report',
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF142B4A),
                ),
              ),
              const SizedBox(height: 16),
              if (isLoading)
                const Expanded(
                    child: Center(child: CircularProgressIndicator()))
              else
                Expanded(
                  child: GridView.count(
                    crossAxisCount: 2,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    children: stats,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    super.key,
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Colors.black12,
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            value,
            style: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.bold,
              color: Color(0xFF142B4A),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: const TextStyle(
              fontSize: 14,
              color: Color(0xFF7A8795),
            ),
          ),
        ],
      ),
    );
  }
}
