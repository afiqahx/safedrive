import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'dart:typed_data';

class ApiService {
  static const String _configuredBaseUrl =
      String.fromEnvironment('API_BASE_URL');

  static const String _configuredCameraBaseUrl =
      String.fromEnvironment('CAMERA_BASE_URL');

  static String get baseUrl {
    if (_configuredBaseUrl.isNotEmpty) {
      return _configuredBaseUrl;
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return 'http://10.0.2.2:3000';
    }

    return 'http://localhost:3000';
  }

  static String get cameraBaseUrl {
    if (_configuredCameraBaseUrl.isNotEmpty) {
      return _configuredCameraBaseUrl;
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return 'http://10.0.2.2:5000';
    }

    return 'http://localhost:5000';
  }

  // Send a JPEG frame from the phone camera to Python.
  static Future<bool> sendPhoneFrame(Uint8List jpegBytes) async {
    try {
      final response = await http
          .post(
            Uri.parse('$cameraBaseUrl/phone/frame'),
            headers: {
              'Content-Type': 'image/jpeg',
            },
            body: jpegBytes,
          )
          .timeout(const Duration(seconds: 3));

      return response.statusCode == 200;
    } catch (e) {
      debugPrint('PHONE CAMERA FRAME ERROR: $e');
      return false;
    }
  }

  // Test backend connection
  static Future<bool> testConnection() async {
    try {
      final response = await http
          .get(Uri.parse('$baseUrl/health'))
          .timeout(const Duration(seconds: 10));

      return response.statusCode == 200;
    } catch (e) {
      print('Connection failed: $e');
      return false;
    }
  }

  static Future<Map<String, dynamic>> getCameraStatus() async {
    final url = Uri.parse('$cameraBaseUrl/status');

    try {
      debugPrint('========== CAMERA STATUS API ==========');
      debugPrint('CAMERA STATUS URL: $url');

      final response = await http.get(url).timeout(const Duration(seconds: 5));

      debugPrint('CAMERA HTTP STATUS: ${response.statusCode}');
      debugPrint('CAMERA HTTP RESPONSE: ${response.body}');

      if (response.statusCode != 200) {
        throw Exception(
          'Camera server returned HTTP ${response.statusCode}',
        );
      }

      final decoded = jsonDecode(response.body);

      if (decoded is! Map) {
        throw Exception('Invalid camera status response.');
      }

      final data = Map<String, dynamic>.from(decoded);

      // Accept boolean or string online values.
      final onlineValue = data['online'];

      final bool online =
          onlineValue == true || onlineValue.toString().toLowerCase() == 'true';

      debugPrint('NORMALIZED CAMERA ONLINE: $online');
      debugPrint('======================================');

      return {
        ...data,
        'online': online,
      };
    } on TimeoutException {
      debugPrint('CAMERA STATUS ERROR: Request timed out.');
      rethrow;
    } catch (e) {
      debugPrint('CAMERA STATUS ERROR: $e');
      rethrow;
    }
  }

  // Login
  static Future<Map<String, dynamic>> login({
    required String email,
    required String password,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/login'),
            headers: {
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'email': email.trim().toLowerCase(),
              'password': password,
            }),
          )
          .timeout(const Duration(seconds: 10));

      final data = jsonDecode(response.body);

      if (data is! Map<String, dynamic>) {
        return {
          'success': false,
          'message': 'Unexpected response from server.',
        };
      }

      if (response.statusCode == 200) {
        final user = data['user'];

        if (user is! Map<String, dynamic>) {
          return {
            'success': false,
            'message': 'User information is missing from the server response.',
          };
        }

        return {
          'success': true,
          'user': user,
        };
      }

      return {
        'success': false,
        'message': data['message'] ?? 'Login failed.',
      };
    } on TimeoutException {
      return {
        'success': false,
        'message': 'Server timeout. Please try again.',
      };
    } catch (e) {
      debugPrint('LOGIN API ERROR: $e');

      return {
        'success': false,
        'message': 'Unable to connect to the server.',
      };
    }
  }

  static Future<Map<String, dynamic>> requestPasswordReset({
    required String email,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/password-reset/request'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email.trim()}),
          )
          .timeout(const Duration(seconds: 15));
      final data = jsonDecode(response.body);
      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Could not request a reset code.',
      };
    } catch (_) {
      return {'success': false, 'message': 'Unable to connect to the server.'};
    }
  }

  static Future<Map<String, dynamic>> confirmPasswordReset({
    required String email,
    required String code,
    required String password,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/password-reset/confirm'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'email': email.trim(),
              'code': code.trim(),
              'password': password,
            }),
          )
          .timeout(const Duration(seconds: 15));
      final data = jsonDecode(response.body);
      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Could not reset the password.',
      };
    } catch (_) {
      return {'success': false, 'message': 'Unable to connect to the server.'};
    }
  }

  static Future<Map<String, dynamic>> changePassword({
    required int userID,
    required String currentPassword,
    required String newPassword,
  }) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/change-password'),
        headers: {
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'userID': userID,
          'currentPassword': currentPassword,
          'newPassword': newPassword,
        }),
      );

      return jsonDecode(response.body);
    } catch (e) {
      return {
        'success': false,
        'message': 'Unable to connect to server.',
      };
    }
  }

  static Future<Map<String, dynamic>> register({
    required String username,
    required String email,
    required String phone,
    required String password,
    required String vehicleType,
    required String plateNumber,
  }) async {
    final response = await http.post(
      Uri.parse('$baseUrl/register'),
      headers: {
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'username': username,
        'email': email,
        'phone': phone,
        'password': password,
        'vehicle_type': vehicleType,
        'plate_number': plateNumber,
      }),
    );

    final data = jsonDecode(response.body);

    if (response.statusCode == 200 || response.statusCode == 201) {
      return {
        'success': true,
        'message': data['message'] ?? 'Registration successful!',
      };
    }

    return {
      'success': false,
      'message': data['message'] ?? 'Registration failed.',
    };
  }

  static Future<Map<String, dynamic>> addFamilyMember({
    required int parentUserID,
    required String inviteCode,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/family-circle/$parentUserID/members'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'inviteCode': inviteCode.trim().toUpperCase()}),
          )
          .timeout(const Duration(seconds: 10));
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return {
          'success': false,
          'message':
              'The backend returned an unexpected response. Restart safedrive_backend and try again.',
        };
      }
      final data = decoded;
      return {
        'success': response.statusCode == 201,
        'message': data['message'] ?? 'Could not add family member.',
      };
    } on http.ClientException {
      return {
        'success': false,
        'message':
            'Cannot reach ${ApiService.baseUrl}. Make sure the backend is running.',
      };
    } on FormatException {
      return {
        'success': false,
        'message':
            'The backend route is missing. Restart safedrive_backend, then try again.',
      };
    } on TimeoutException {
      return {
        'success': false,
        'message':
            'The server did not respond. Check that it is running and try again.',
      };
    } catch (_) {
      return {
        'success': false,
        'message':
            'The add-member request failed. Check the backend and database setup.',
      };
    }
  }

  static Future<Map<String, dynamic>> removeFamilyMember({
    required int parentUserID,
    required int memberUserID,
  }) async {
    try {
      final response = await http
          .delete(Uri.parse(
              '$baseUrl/family-circle/$parentUserID/members/$memberUserID'))
          .timeout(const Duration(seconds: 10));
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Could not remove family member.',
      };
    } on http.ClientException {
      return {
        'success': false,
        'message': 'Cannot reach $baseUrl. Make sure the backend is running.',
      };
    } on FormatException {
      return {
        'success': false,
        'message':
            'The backend route is missing. Restart safedrive_backend, then try again.',
      };
    } on TimeoutException {
      return {
        'success': false,
        'message':
            'The server did not respond. Check that it is running and try again.',
      };
    } catch (_) {
      return {
        'success': false,
        'message': 'Could not remove family member. Please try again.',
      };
    }
  }

  static Future<List<Map<String, dynamic>>> getFamilyMembers(
    int parentUserID,
  ) async {
    try {
      final response = await http
          .get(Uri.parse('$baseUrl/family-circle/$parentUserID/members'))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return [];
      final List<dynamic> rows = jsonDecode(response.body);
      return rows.map((row) => Map<String, dynamic>.from(row)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<bool> updateLiveLocation({
    required int userID,
    required double latitude,
    required double longitude,
    required double speedKmh,
    required String locationName,
    String driverStatus = 'Attentive',
    int? tripID,
    bool isSharing = true,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/live-location'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'userID': userID,
              'tripID': tripID,
              'latitude': latitude,
              'longitude': longitude,
              'speedKmh': speedKmh,
              'locationName': locationName,
              'driverStatus': driverStatus,
              'isSharing': isSharing,
            }),
          )
          .timeout(const Duration(seconds: 10));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setLocationSharing({
    required int userID,
    required bool isSharing,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/live-location/$userID/sharing'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'isSharing': isSharing}),
          )
          .timeout(const Duration(seconds: 10));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

// READ: GET ALL TRIPS FOR A USER
  static Future<List<Map<String, dynamic>>> getTrips(int userID) async {
    try {
      final response = await http.get(
        Uri.parse('$baseUrl/trips/$userID'),
      );

      if (response.statusCode == 200) {
        final List data = jsonDecode(response.body);

        return data.map((trip) => Map<String, dynamic>.from(trip)).toList();
      }

      return [];
    } catch (e) {
      print('Get trips error: $e');
      return [];
    }
  }

// READ: GET ALERTS FOR A SPECIFIC TRIP
  static Future<List<Map<String, dynamic>>> getTripAlerts(
    int tripID,
  ) async {
    try {
      final response = await http
          .get(Uri.parse('$baseUrl/trips/$tripID/alerts'))
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);

        return data.map((alert) => Map<String, dynamic>.from(alert)).toList();
      }

      print('Get trip alerts failed: ${response.body}');
      return [];
    } catch (e) {
      print('Get trip alerts error: $e');
      return [];
    }
  }

  // GET VIDEO FOR A SPECIFIC MICROSLEEP ALERT
  static Future<Map<String, dynamic>?> getAlertVideo(
    int alertID,
  ) async {
    try {
      final response = await http
          .get(Uri.parse('$baseUrl/alerts/$alertID/video'))
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = Map<String, dynamic>.from(
          jsonDecode(response.body),
        );

        if (data['videoURL'] == null) {
          return null;
        }

        // Convert relative URL into an absolute URL.
        final videoURL =
            Uri.parse(baseUrl).resolve(data['videoURL'].toString()).toString();

        data['videoURL'] = videoURL;

        return data;
      }

      debugPrint('GET ALERT VIDEO FAILED: ${response.body}');
      return null;
    } catch (e) {
      debugPrint('GET ALERT VIDEO ERROR: $e');
      return null;
    }
  }

  // CREATE: ADD NEW TRIP
  static Future<Map<String, dynamic>> createTrip({
    required int userID,
    required String cameraType,
    String? startTime,
  }) async {
    try {
      final url = Uri.parse('$baseUrl/trips');

      debugPrint('CREATE TRIP URL: $url');

      final response = await http
          .post(
            url,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'userID': userID,
              'cameraType': cameraType,
              if (startTime != null) 'startTime': startTime,
            }),
          )
          .timeout(const Duration(seconds: 10));

      debugPrint('CREATE TRIP STATUS: ${response.statusCode}');
      debugPrint('CREATE TRIP RESPONSE: ${response.body}');

      // Check whether the response is JSON.
      final contentType = response.headers['content-type'] ?? '';

      if (!contentType.contains('application/json')) {
        throw Exception(
          'Backend returned HTML/non-JSON response '
          '(HTTP ${response.statusCode}). Check POST /trips in server.js.',
        );
      }

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw Exception('Invalid response format from backend.');
      }

      if (response.statusCode == 201) {
        return decoded;
      }

      throw Exception(
        decoded['message'] ?? 'Failed to start monitoring.',
      );
    } on TimeoutException {
      throw Exception('Backend request timed out. Check your connection.');
    } catch (e) {
      debugPrint('CREATE TRIP ERROR: $e');
      rethrow;
    }
  }

  // Save eye-state detection
  static Future<Map<String, dynamic>> saveEyeLog({
    required int tripID,
    required String eyeState,
    double? confidence,
    double closureDuration = 0,
  }) async {
    final response = await http.post(
      Uri.parse('$baseUrl/trips/$tripID/eye-logs'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'eyeState': eyeState,
        'confidence': confidence,
        'closureDuration': closureDuration,
      }),
    );

    final data = jsonDecode(response.body);

    if (response.statusCode == 201) {
      return data;
    }

    throw Exception(data['message'] ?? 'Failed to save eye-state log.');
  }

  // Save drowsiness or microsleep alert
  static Future<Map<String, dynamic>> saveAlert({
    required int tripID,
    required String alertType,
    required String drowsinessLevel,
    required String message,
    int? logID,
  }) async {
    final response = await http.post(
      Uri.parse('$baseUrl/trips/$tripID/alerts'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'alertType': alertType,
        'drowsinessLevel': drowsinessLevel,
        'message': message,
        'logID': logID,
      }),
    );

    final data = jsonDecode(response.body);

    if (response.statusCode == 201) {
      return data;
    }

    throw Exception(data['message'] ?? 'Failed to save alert.');
  }

  // PAUSE MONITORING SESSION
  static Future<Map<String, dynamic>> pauseMonitoringSession(
    int tripID,
  ) async {
    final response = await http.put(
      Uri.parse('$baseUrl/camera/session/$tripID/pause'),
      headers: {'Content-Type': 'application/json'},
    ).timeout(const Duration(seconds: 10));

    final data = jsonDecode(response.body);

    if (response.statusCode == 200) {
      return data;
    }

    throw Exception(
      data['message'] ?? 'Failed to pause monitoring session.',
    );
  }

  // RESUME MONITORING SESSION
  static Future<Map<String, dynamic>> resumeMonitoringSession(
    int tripID,
  ) async {
    final response = await http.put(
      Uri.parse('$baseUrl/camera/session/$tripID/resume'),
      headers: {'Content-Type': 'application/json'},
    ).timeout(const Duration(seconds: 10));

    final data = jsonDecode(response.body);

    if (response.statusCode == 200) {
      return data;
    }

    throw Exception(
      data['message'] ?? 'Failed to resume monitoring session.',
    );
  }

  // Finish monitoring session
  static Future<Map<String, dynamic>> finishTrip({
    required int tripID,
  }) async {
    final response = await http.put(
      Uri.parse('$baseUrl/trips/$tripID/finish'),
      headers: {'Content-Type': 'application/json'},
    );

    final data = jsonDecode(response.body);

    if (response.statusCode == 200) {
      return data;
    }

    throw Exception(data['message'] ?? 'Failed to finish monitoring.');
  }

// UPDATE: EDIT TRIP TITLE ONLY
  static Future<Map<String, dynamic>> updateTripTitle({
    required int tripID,
    required String tripTitle,
  }) async {
    try {
      final requestBody = {
        'tripTitle': tripTitle.trim(),
      };

      print('UPDATE TRIP TITLE REQUEST: $requestBody');

      final response = await http
          .put(
            Uri.parse('$baseUrl/trips/$tripID/title'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(requestBody),
          )
          .timeout(const Duration(seconds: 10));

      print('UPDATE TRIP TITLE STATUS: ${response.statusCode}');
      print('UPDATE TRIP TITLE RESPONSE: ${response.body}');

      final data = jsonDecode(response.body);

      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Failed to update trip title.',
        'error': data['error'] ?? '',
      };
    } catch (e) {
      print('UPDATE TRIP TITLE ERROR: $e');

      return {
        'success': false,
        'message': 'Unable to connect to server.',
        'error': e.toString(),
      };
    }
  }

  // DELETE: REMOVE TRIP
  static Future<Map<String, dynamic>> deleteTrip(int tripID) async {
    try {
      final response = await http.delete(
        Uri.parse('$baseUrl/trips/$tripID'),
      );

      final data = jsonDecode(response.body);

      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Failed to delete trip.',
      };
    } catch (e) {
      return {
        'success': false,
        'message': 'Unable to connect to server.',
      };
    }
  }

  static Future<Map<String, dynamic>> getProfile(int userID) async {
    try {
      final url = Uri.parse('$baseUrl/users/$userID/profile');

      print('PROFILE URL: $url');

      final response = await http.get(url).timeout(const Duration(seconds: 15));

      print('PROFILE STATUS: ${response.statusCode}');
      print('PROFILE RESPONSE: ${response.body}');

      final data = Map<String, dynamic>.from(
        jsonDecode(response.body),
      );

      if (response.statusCode == 200) {
        return {'success': true, ...data};
      }

      return {
        'success': false,
        'message': data['message'] ?? 'Could not load profile.',
      };
    } catch (e) {
      print('PROFILE ERROR DETAILS: $e');

      return {
        'success': false,
        'message': 'Profile error: $e',
      };
    }
  }

  static Future<Map<String, dynamic>> updateProfile({
    required int userID,
    required String username,
    required String email,
    required String phone,
    int? vehicleID,
    String? vehicleType,
    String? plateNumber,
  }) async {
    try {
      final response = await http
          .put(
            Uri.parse('$baseUrl/users/$userID/profile'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'username': username,
              'email': email,
              'phone': phone,
              'vehicleID': vehicleID,
              'vehicleType': vehicleType,
              'plateNumber': plateNumber,
            }),
          )
          .timeout(const Duration(seconds: 10));
      final data = Map<String, dynamic>.from(jsonDecode(response.body));
      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Could not save profile.',
      };
    } catch (e) {
      return {'success': false, 'message': 'Unable to connect to the server.'};
    }
  }

  static Future<Map<String, dynamic>> activateVehicle({
    required int userID,
    required int vehicleID,
  }) async {
    try {
      final response = await http
          .put(Uri.parse('$baseUrl/users/$userID/vehicles/$vehicleID/active'))
          .timeout(const Duration(seconds: 10));
      final data = Map<String, dynamic>.from(jsonDecode(response.body));
      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Could not update active vehicle.',
      };
    } catch (e) {
      return {'success': false, 'message': 'Unable to connect to the server.'};
    }
  }

  static Future<Map<String, dynamic>> getEmergencyContacts(int userID) async {
    try {
      final response = await http
          .get(Uri.parse('$baseUrl/users/$userID/emergency-contacts'))
          .timeout(const Duration(seconds: 15));
      final data = Map<String, dynamic>.from(jsonDecode(response.body));
      return {
        'success': response.statusCode == 200,
        'contacts': data['contacts'] ?? const [],
        'message': data['message'] ?? 'Could not load emergency contacts.',
      };
    } catch (_) {
      return {
        'success': false,
        'message': 'Unable to connect to the server.',
      };
    }
  }

  static Future<Map<String, dynamic>> saveEmergencyContact({
    required int userID,
    int? contactID,
    required String name,
    required String phone,
    String? relationship,
  }) async {
    try {
      final isUpdate = contactID != null;
      final uri = Uri.parse(
        '$baseUrl/users/$userID/emergency-contacts${isUpdate ? '/$contactID' : ''}',
      );
      final response = await (isUpdate
              ? http.put(uri,
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'name': name,
                    'phone': phone,
                    'relationship': relationship,
                  }))
              : http.post(uri,
                  headers: {'Content-Type': 'application/json'},
                  body: jsonEncode({
                    'name': name,
                    'phone': phone,
                    'relationship': relationship,
                  })))
          .timeout(const Duration(seconds: 10));
      final data = Map<String, dynamic>.from(jsonDecode(response.body));
      return {
        'success': response.statusCode == (isUpdate ? 200 : 201),
        'message': data['message'] ?? 'Could not save emergency contact.',
      };
    } catch (_) {
      return {'success': false, 'message': 'Unable to connect to the server.'};
    }
  }

  static Future<Map<String, dynamic>> deleteEmergencyContact({
    required int userID,
    required int contactID,
  }) async {
    try {
      final response = await http
          .delete(
              Uri.parse('$baseUrl/users/$userID/emergency-contacts/$contactID'))
          .timeout(const Duration(seconds: 10));
      final data = Map<String, dynamic>.from(jsonDecode(response.body));
      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Could not delete emergency contact.',
      };
    } catch (_) {
      return {'success': false, 'message': 'Unable to connect to the server.'};
    }
  }

  static Future<Map<String, dynamic>> getReport(
    int userID, {
    required bool allRecords,
  }) async {
    try {
      final url = Uri.parse(
        '$baseUrl/reports/$userID?range=${allRecords ? 'all' : '7'}',
      );

      print('REPORT URL: $url');

      final response = await http.get(url).timeout(const Duration(seconds: 15));

      print('REPORT STATUS: ${response.statusCode}');
      print('REPORT RESPONSE: ${response.body}');

      final data = Map<String, dynamic>.from(
        jsonDecode(response.body),
      );

      if (response.statusCode == 200) {
        return {'success': true, ...data};
      }

      return {
        'success': false,
        'message': data['message'] ?? 'Could not load report.',
      };
    } catch (e) {
      print('REPORT ERROR DETAILS: $e');

      return {
        'success': false,
        'message': 'Report error: $e',
      };
    }
  }

  static Future<Map<String, dynamic>> deleteAccount({
    required int userID,
    required String password,
  }) async {
    try {
      final response = await http
          .delete(
            Uri.parse('$baseUrl/users/$userID'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'password': password}),
          )
          .timeout(const Duration(seconds: 10));
      final data = Map<String, dynamic>.from(jsonDecode(response.body));
      return {
        'success': response.statusCode == 200,
        'message': data['message'] ?? 'Could not delete account.',
      };
    } catch (e) {
      return {'success': false, 'message': 'Unable to connect to the server.'};
    }
  }
}
