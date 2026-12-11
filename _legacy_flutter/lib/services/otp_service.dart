import 'dart:convert';
import 'package:http/http.dart' as http;

class OtpService {
  static const _functionUrl =
      'https://buivmfbeycazvxwbiwuy.supabase.co/functions/v1/send-otp';
  static const _anonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJ1aXZtZmJleWNhenZ4d2Jpd3V5Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTIyNTAzODgsImV4cCI6MjEwNzgyNjM4OH0.-PNCXYHsvQ4onvdh0JjxSwvUklIsWKo-MK0O7edrKIE';

  static final _headers = {
    'Content-Type': 'application/json',
    'Authorization': 'Bearer $_anonKey',
  };

  static Future<void> sendOtp(String email, {String? companyName, String? companyLogoUrl}) async {
    final res = await http.post(
      Uri.parse(_functionUrl),
      headers: _headers,
      body: jsonEncode({
        'email': email,
        'companyName': companyName ?? '',
        'companyLogoUrl': companyLogoUrl ?? '',
        'action': 'send',
      }),
    );

    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['error'] != null) {
      throw Exception(body['error'] ?? 'No se pudo enviar el correo.');
    }
  }

  static Future<void> sendOrderConfirmation({
    required String email,
    required String? companyName,
    String? companyLogoUrl,
    required int? orderNum,
    required String? clientName,
    required List<Map<String, dynamic>> items,
    required String total,
    required String? notes,
  }) async {
    await http.post(
      Uri.parse(_functionUrl),
      headers: _headers,
      body: jsonEncode({
        'action': 'order-confirm',
        'email': email,
        'companyName': companyName ?? '',
        'companyLogoUrl': companyLogoUrl ?? '',
        'orderNum': orderNum,
        'clientName': clientName ?? '',
        'items': items,
        'total': total,
        'notes': notes ?? '',
      }),
    );
  }

  static Future<bool> verify(String email, String code) async {
    final res = await http.post(
      Uri.parse(_functionUrl),
      headers: _headers,
      body: jsonEncode({
        'email': email,
        'code': code,
        'action': 'verify',
      }),
    );

    if (res.statusCode != 200) return false;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    return body['valid'] == true;
  }
}
