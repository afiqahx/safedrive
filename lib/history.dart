import 'package:flutter/material.dart';
import 'services/api_service.dart';
import 'template.dart';
import 'package:video_player/video_player.dart';

class HistoryPage extends StatefulWidget {
  final int userID;

  const HistoryPage({
    super.key,
    required this.userID,
  });

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  List<Map<String, dynamic>> trips = [];
  bool isLoading = true;

  String selectedDateFilter = 'All Dates';
  DateTime? customDate;
  String selectedCameraFilter = 'All Cameras';
  final List<String> cameraFilterOptions = [
    'All Cameras',
    'RPi Cam',
    'Phone Cam',
  ];

  final List<String> dateFilterOptions = [
    'All Dates',
    'Today',
    'This Week',
    'This Month',
    'Custom Date',
  ];

  DateTime? parseDatabaseDate(dynamic value) {
    if (value == null) return null;

    try {
      return DateTime.parse(
        value.toString().replaceFirst(' ', 'T'),
      );
    } catch (e) {
      return null;
    }
  }

  bool isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  String getCameraType(Map<String, dynamic> trip) {
    final source = (trip['cameraType'] ?? trip['cameraSource'] ?? '')
        .toString()
        .toLowerCase();

    if (source.contains('rpi') || source.contains('raspberry')) {
      return 'RPi Cam';
    }

    if (source.contains('phone') || source.contains('mobile')) {
      return 'Phone Cam';
    }

    return 'Unknown';
  }

  List<Map<String, dynamic>> get filteredTrips {
    final now = DateTime.now();

    return trips.where((trip) {
      final tripDate = parseDatabaseDate(trip['startTime']);

      if (tripDate == null) return false;

      // DATE FILTER
      bool dateMatches = true;

      switch (selectedDateFilter) {
        case 'Today':
          dateMatches = isSameDay(tripDate, now);
          break;

        case 'This Week':
          final startOfWeek = DateTime(
            now.year,
            now.month,
            now.day,
          ).subtract(Duration(days: now.weekday - 1));

          final endOfWeek = startOfWeek.add(
            const Duration(days: 7),
          );

          dateMatches =
              !tripDate.isBefore(startOfWeek) && tripDate.isBefore(endOfWeek);
          break;

        case 'This Month':
          dateMatches =
              tripDate.year == now.year && tripDate.month == now.month;
          break;

        case 'Custom Date':
          dateMatches = customDate != null && isSameDay(tripDate, customDate!);
          break;
      }

      // CAMERA FILTER
      final camera = getCameraType(trip);

      final cameraMatches = selectedCameraFilter == 'All Cameras' ||
          camera == selectedCameraFilter;

      return dateMatches && cameraMatches;
    }).toList();
  }

  @override
  void initState() {
    super.initState();
    loadTrips();
  }

  //trip history
  Future<void> loadTrips() async {
    setState(() {
      isLoading = true;
    });

    final result = await ApiService.getTrips(widget.userID);

    if (!mounted) return;

    setState(() {
      trips = result;
      isLoading = false;
    });
  }

  //date format
  String formatDate(dynamic value) {
    final date = parseDatabaseDate(value);

    if (date == null) return 'Unknown';

    return '${date.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/'
        '${date.year}';
  }

  String formatTime(dynamic value) {
    final date = parseDatabaseDate(value);

    if (date == null) return '--:--';

    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';

    return '$hour:$minute $period';
  }

  //duration format
  String formatDuration(dynamic value) {
    final seconds = int.tryParse(value?.toString() ?? '') ?? 0;
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;

    if (hours > 0) {
      return '${hours}h ${minutes}m';
    }

    return '${minutes}m';
  }

  //delete trip
  Future<void> deleteTrip(int tripID) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Trip'),
        content: const Text(
          'Are you sure you want to delete this trip?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              'Delete',
              style: TextStyle(color: Colors.red),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final result = await ApiService.deleteTrip(tripID);

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result['message']),
      ),
    );

    if (result['success'] == true) {
      loadTrips();
    }
  }

  // EDIT TRIP TITLE
  Future<void> editTrip(Map<String, dynamic> trip) async {
    final tripID = int.parse(trip['tripID'].toString());

    final titleController = TextEditingController(
      text: trip['tripTitle']?.toString() ?? 'Trip #$tripID',
    );

    final formKey = GlobalKey<FormState>();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit Trip Title'),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: titleController,
            maxLength: 100,
            decoration: const InputDecoration(
              labelText: 'Trip Title',
              hintText: 'Enter your trip title',
              border: OutlineInputBorder(),
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Trip title cannot be empty.';
              }

              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                Navigator.pop(dialogContext, true);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (confirmed != true) {
      titleController.dispose();
      return;
    }

    final result = await ApiService.updateTripTitle(
      tripID: tripID,
      tripTitle: titleController.text.trim(),
    );

    titleController.dispose();

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result['message']),
      ),
    );

    if (result['success'] == true) {
      loadTrips();
    }
  }

  //trip card widget
  Widget buildTripCard(Map<String, dynamic> trip) {
    final tripID = int.parse(trip['tripID'].toString());
    final tripTitle = trip['tripTitle']?.toString() ?? 'Trip #$tripID';
    final duration = formatDuration(
      trip['durationSeconds'],
    );
    final alerts = trip['totalAlerts'] ?? 0;
    final status = trip['tripStatus'] ?? 'Completed';

    return Card(
      color: Colors.white,
      elevation: 1,
      margin: const EdgeInsets.only(bottom: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => TripDetailPage(
                trip: trip,
              ),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: AppColors.blue.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.directions_car,
                      color: AppColors.blue,
                      size: 25,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tripTitle,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          formatDate(trip['startTime']),
                          style: TextStyle(
                            color: Colors.grey.shade600,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 6),
                        buildCameraBadge(trip),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (value) {
                      if (value == 'edit') {
                        editTrip(trip);
                      } else if (value == 'delete') {
                        deleteTrip(tripID);
                      }
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            Icon(Icons.edit, size: 18),
                            SizedBox(width: 8),
                            Text('Edit'),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete,
                              color: Colors.red,
                              size: 18,
                            ),
                            SizedBox(width: 8),
                            Text('Delete'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _tripInfo(
                      Icons.access_time,
                      'Duration',
                      duration,
                    ),
                  ),
                  Expanded(
                    child: _tripInfo(
                      Icons.warning_amber_rounded,
                      'Alerts',
                      alerts.toString(),
                    ),
                  ),
                  Expanded(
                    child: _tripInfo(
                      Icons.flag_outlined,
                      'Status',
                      status.toString(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    'View Details',
                    style: TextStyle(
                      color: AppColors.blue,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    Icons.arrow_forward_ios,
                    size: 13,
                    color: AppColors.blue,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget buildDateFilter() {
    return SizedBox(
      width: 165,
      child: DropdownButtonFormField<String>(
        value: selectedDateFilter,
        isExpanded: true,
        decoration: InputDecoration(
          prefixIcon: const Icon(
            Icons.filter_list,
            size: 20,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 10,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: Colors.grey.shade400,
            ),
          ),
        ),
        items: dateFilterOptions.map((option) {
          return DropdownMenuItem<String>(
            value: option,
            child: Text(
              option,
              style: const TextStyle(fontSize: 13),
            ),
          );
        }).toList(),
        onChanged: (value) async {
          if (value == null) return;

          if (value == 'Custom Date') {
            final pickedDate = await showDatePicker(
              context: context,
              initialDate: customDate ?? DateTime.now(),
              firstDate: DateTime(2020),
              lastDate: DateTime.now(),
            );

            if (pickedDate == null) return;

            setState(() {
              selectedDateFilter = value;
              customDate = pickedDate;
            });
          } else {
            setState(() {
              selectedDateFilter = value;
              customDate = null;
            });
          }
        },
      ),
    );
  }

  Widget buildCameraFilter() {
    return Wrap(
      spacing: 8,
      children: cameraFilterOptions.map((option) {
        final isSelected = selectedCameraFilter == option;

        Color selectedColor;

        switch (option) {
          case 'RPi Cam':
            selectedColor = Colors.deepPurple;
            break;

          case 'Phone Cam':
            selectedColor = Colors.green;
            break;

          default:
            selectedColor = AppColors.blue;
        }

        return ChoiceChip(
          label: Text(option),
          selected: isSelected,
          selectedColor: selectedColor,
          backgroundColor: Colors.white,
          labelStyle: TextStyle(
            color: isSelected ? Colors.white : selectedColor,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
          side: BorderSide(
            color: selectedColor,
          ),
          onSelected: (_) {
            setState(() {
              selectedCameraFilter = option;
            });
          },
        );
      }).toList(),
    );
  }

  Widget buildCameraBadge(Map<String, dynamic> trip) {
    final camera = getCameraType(trip);

    final isRpi = camera == 'RPi Cam';
    final isPhone = camera == 'Phone Cam';

    final color = isRpi
        ? Colors.deepPurple
        : isPhone
            ? Colors.green
            : Colors.grey;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isRpi ? Icons.videocam : Icons.phone_android,
            size: 13,
            color: color,
          ),
          const SizedBox(width: 5),
          Text(
            camera,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _tripInfo(
    IconData icon,
    String label,
    String value,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              icon,
              size: 15,
              color: Colors.grey.shade600,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey.shade600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          value,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
      ],
    );
  }

  Widget buildSummary() {
    final totalAlerts = trips.fold<int>(
      0,
      (sum, trip) =>
          sum +
          (int.tryParse(
                trip['totalAlerts']?.toString() ?? '0',
              ) ??
              0),
    );

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.navy,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Expanded(
            child: _summaryItem(
              'Total Trips',
              trips.length.toString(),
              Icons.directions_car,
            ),
          ),
          Container(
            width: 1,
            height: 45,
            color: Colors.white24,
          ),
          Expanded(
            child: _summaryItem(
              'Total Alerts',
              totalAlerts.toString(),
              Icons.warning_amber_rounded,
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryItem(
    String title,
    String value,
    IconData icon,
  ) {
    return Column(
      children: [
        Icon(
          icon,
          color: Colors.white70,
          size: 23,
        ),
        const SizedBox(height: 8),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 22,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          title,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 12,
          ),
        ),
      ],
    );
  }

  Widget buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.history,
              size: 65,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 16),
            const Text(
              'No Trip History Yet',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Your completed driving sessions will appear here.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.grey.shade600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  //histry page
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: RefreshIndicator(
        onRefresh: loadTrips,
        child: isLoading
            ? const Center(
                child: CircularProgressIndicator(),
              )
            : trips.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 100),
                      buildEmptyState(),
                    ],
                  )
                : ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      const Text(
                        'Trip History',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          color: AppColors.navy,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Review your previous driving sessions.',
                        style: TextStyle(
                          color: Colors.grey.shade600,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 20),
                      buildSummary(),
                      const SizedBox(height: 24),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Recent Trips',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          // DATE FILTER
                          buildDateFilter(),
                          const SizedBox(height: 12),
                          // CAMERA FILTER
                          buildCameraFilter(),

                          const SizedBox(height: 12),
                          Text(
                            '${filteredTrips.length} trip(s) found',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.grey,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (filteredTrips.isEmpty)
                            const Center(
                              child: Padding(
                                padding: EdgeInsets.all(20),
                                child: Text('No trips found for this date.'),
                              ),
                            )
                          else
                            ...filteredTrips.map(buildTripCard),
                        ],
                      )
                    ],
                  ),
      ),
    );
  }
}

///trip detail page
class TripDetailPage extends StatefulWidget {
  final Map<String, dynamic> trip;

  const TripDetailPage({
    super.key,
    required this.trip,
  });

  @override
  State<TripDetailPage> createState() => _TripDetailPageState();
}

class _TripDetailPageState extends State<TripDetailPage> {
  List<Map<String, dynamic>> alerts = [];

  bool isLoading = true;

  int get tripID => int.parse(widget.trip['tripID'].toString());

  DateTime? parseDatabaseDate(dynamic value) {
    if (value == null) return null;

    try {
      return DateTime.parse(
        value.toString().replaceFirst(' ', 'T'),
      );
    } catch (e) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    loadAlerts();
  }

  //alert history
  Future<void> loadAlerts() async {
    setState(() {
      isLoading = true;
    });

    final result = await ApiService.getTripAlerts(tripID);

    if (!mounted) return;

    setState(() {
      alerts = result;
      isLoading = false;
    });
  }

  String formatDateTime(dynamic value) {
    final date = parseDatabaseDate(value);

    if (date == null) return 'Unknown';

    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';

    return '${date.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/'
        '${date.year}  $hour:$minute $period';
  }

  String formatDuration(dynamic value) {
    final seconds = int.tryParse(value?.toString() ?? '') ?? 0;

    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;

    if (hours > 0) {
      return '${hours}h ${minutes}m';
    }

    return '${minutes}m';
  }

  //alert card
  Widget buildAlertCard(Map<String, dynamic> alert) {
    final level = alert['drowsinessLevel']?.toString() ?? 'Unknown';
    final alertType = alert['alertType']?.toString() ?? 'Alert';
    final eyeState = alert['eyeState']?.toString() ?? 'Not available';
    final alertID = alert['alertID'];

    return Card(
      color: Colors.white,
      elevation: 1,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => AlertVideoPage(
                tripID: tripID,
                alert: alert,
              ),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    color: Colors.orange,
                    size: 25,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$alertType - $level',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  Text(
                    '#$alertID',
                    style: TextStyle(
                      color: Colors.grey.shade500,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                alert['message']?.toString() ?? 'Drowsiness detected.',
                style: TextStyle(
                  color: Colors.grey.shade700,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 12),
              _detailRow(
                'Alert Time',
                formatDateTime(alert['alertTime']),
              ),
              _detailRow(
                'Eye State',
                eyeState,
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    'View Video Details',
                    style: TextStyle(
                      color: AppColors.blue,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    Icons.play_circle_outline,
                    color: AppColors.blue,
                    size: 18,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 115,
            child: Text(
              label,
              style: TextStyle(
                color: Colors.grey.shade600,
                fontSize: 12,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  //trip details
  @override
  Widget build(BuildContext context) {
    final trip = widget.trip;
    final tripTitle = trip['tripTitle']?.toString() ?? 'Trip #$tripID';

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text(
          'Trip Details',
          style: TextStyle(
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.navy,
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: AppColors.navy,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tripTitle,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 16),
                _whiteDetail(
                  'Start Time',
                  formatDateTime(trip['startTime']),
                ),
                _whiteDetail(
                  'End Time',
                  formatDateTime(trip['endTime']),
                ),
                _whiteDetail(
                  'Duration',
                  formatDuration(trip['durationSeconds']),
                ),
                _whiteDetail(
                  'Total Alerts',
                  '${trip['totalAlerts'] ?? 0}',
                ),
                _whiteDetail(
                  'Status',
                  '${trip['tripStatus'] ?? 'Unknown'}',
                ),
              ],
            ),
          ),
          const SizedBox(height: 25),
          const Text(
            'Detection & Alert History',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            'Review drowsiness alerts detected during this trip.',
            style: TextStyle(
              color: Colors.grey.shade600,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 16),
          if (isLoading)
            const Center(
              child: CircularProgressIndicator(),
            )
          else if (alerts.isEmpty)
            Container(
              padding: const EdgeInsets.all(25),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    color: Colors.green.shade400,
                    size: 40,
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'No Alerts Recorded',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'No drowsiness alerts were recorded for this trip.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.grey.shade600,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            )
          else
            ...alerts.map(buildAlertCard),
        ],
      ),
    );
  }

  Widget _whiteDetail(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// alert video page
class AlertVideoPage extends StatefulWidget {
  final int tripID;
  final Map<String, dynamic> alert;

  const AlertVideoPage({
    super.key,
    required this.tripID,
    required this.alert,
  });

  @override
  State<AlertVideoPage> createState() => _AlertVideoPageState();
}

class _AlertVideoPageState extends State<AlertVideoPage> {
  Map<String, dynamic>? videoData;
  bool isLoading = true;
  VideoPlayerController? _videoController;
  String? videoError;
  DateTime? parseDatabaseDate(dynamic value) {
    if (value == null) return null;

    try {
      return DateTime.parse(
        value.toString().replaceFirst(' ', 'T'),
      );
    } catch (e) {
      return null;
    }
  }

  @override
  void dispose() {
    _videoController?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    loadVideo();
  }

  //load video data for the trip
  Future<void> loadVideo() async {
    try {
      final alertID = int.tryParse(
        widget.alert['alertID'].toString(),
      );

      if (alertID == null) {
        setState(() {
          videoError = 'Invalid alert ID.';
          isLoading = false;
        });
        return;
      }
      final result = await ApiService.getAlertVideo(alertID);

      if (result == null || result['videoURL'] == null) {
        if (!mounted) return;

        setState(() {
          videoData = null;
          isLoading = false;
        });
        return;
      }

      final videoUrl = result['videoURL'].toString();

      if (videoUrl.isEmpty) {
        if (!mounted) return;

        setState(() {
          videoData = null;
          isLoading = false;
        });
        return;
      }

      final controller = VideoPlayerController.networkUrl(
        Uri.parse(videoUrl),
      );

      await controller.initialize();

      if (!mounted) {
        await controller.dispose();
        return;
      }

      setState(() {
        videoData = result;
        _videoController = controller;
        isLoading = false;
      });
    } catch (e) {
      debugPrint('LOAD VIDEO ERROR: $e');

      if (!mounted) return;

      setState(() {
        videoError = 'Unable to load video. Please try again.';
        isLoading = false;
      });
    }
  }

  //alert time offset from video start
  String getVideoOffset() {
    if (videoData == null ||
        videoData!['videoStartTime'] == null ||
        widget.alert['alertTime'] == null) {
      return 'Not available';
    }

    try {
      final videoStart = parseDatabaseDate(
        videoData!['videoStartTime'],
      );

      final alertTime = parseDatabaseDate(
        widget.alert['alertTime'],
      );

      if (videoStart == null || alertTime == null) {
        return 'Not available';
      }

      final difference = alertTime.difference(videoStart);

      if (difference.isNegative) {
        return 'Alert occurred before video start';
      }

      final minutes = difference.inMinutes;
      final seconds = difference.inSeconds % 60;

      return '${minutes}m ${seconds}s';
    } catch (e) {
      return 'Not available';
    }
  }

  String formatDateTime(dynamic value) {
    if (value == null) return 'Unknown';

    try {
      final date = DateTime.parse(value.toString()).toLocal();

      final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
      final minute = date.minute.toString().padLeft(2, '0');
      final period = date.hour >= 12 ? 'PM' : 'AM';

      return '${date.day.toString().padLeft(2, '0')}/'
          '${date.month.toString().padLeft(2, '0')}/'
          '${date.year}  $hour:$minute $period';
    } catch (e) {
      return value.toString();
    }
  }

  //video placement
  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text(
          'Alert Video',
          style: TextStyle(
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: Colors.white,
        foregroundColor: AppColors.navy,
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _buildVideoPlayer(),
          const SizedBox(height: 22),
          const Text(
            'Alert Information',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 15),
          _videoDetail(
            'Alert Type',
            alert['alertType']?.toString() ?? 'Unknown',
          ),
          _videoDetail(
            'Drowsiness Level',
            alert['drowsinessLevel']?.toString() ?? 'Unknown',
          ),
          _videoDetail(
            'Alert Time',
            formatDateTime(alert['alertTime']),
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _videoDetail(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 125,
            child: Text(
              label,
              style: TextStyle(
                color: Colors.grey.shade600,
                fontSize: 12,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoPlayer() {
    if (isLoading) {
      return const SizedBox(
        height: 210,
        child: Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    if (videoError != null) {
      return Container(
        height: 210,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.navy,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          videoError!,
          style: const TextStyle(color: Colors.white),
        ),
      );
    }

    if (_videoController == null || !_videoController!.value.isInitialized) {
      return Container(
        height: 210,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.navy,
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.video_library_outlined,
              size: 55,
              color: Colors.white,
            ),
            SizedBox(height: 10),
            Text(
              'No video recording available',
              style: TextStyle(color: Colors.white),
            ),
          ],
        ),
      );
    }

    final controller = _videoController!;

    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: AspectRatio(
              aspectRatio: controller.value.aspectRatio,
              child: VideoPlayer(controller),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                iconSize: 35,
                color: Colors.white,
                icon: Icon(
                  controller.value.isPlaying
                      ? Icons.pause_circle
                      : Icons.play_circle,
                ),
                onPressed: () {
                  setState(() {
                    controller.value.isPlaying
                        ? controller.pause()
                        : controller.play();
                  });
                },
              ),
              Expanded(
                child: VideoProgressIndicator(
                  controller,
                  allowScrubbing: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
