import 'dart:convert';
import 'package:http/http.dart' as http;

class EmailService {
  // ── Brevo API Config ──────────────────────────────────────────────────
  // Get your API key from: https://app.brevo.com/settings/keys/api
  static const String _apiKey      = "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"; // starts with xkeysib-
  static const String _fromEmail   = "neurowatchai03@gmail.com";
  static const String _fromName    = "ScreeBit";

  // ══════════════════════════════════════════════════════════════════════
  // SEND OTP EMAIL (for email verification during registration)
  // ══════════════════════════════════════════════════════════════════════
  static Future<bool> sendOtpEmail({
    required String email,
    required String otp,
  }) async {
    print('[EmailService] Attempting to send OTP: $otp to: $email');

    try {
      final response = await http.post(
        Uri.parse('https://api.brevo.com/v3/smtp/email'),
        headers: {
          'api-key': _apiKey,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'sender': {
            'name':  _fromName,
            'email': _fromEmail,
          },
          'to': [
            {'email': email}
          ],
          'subject': 'ScreeBit – Your Verification Code',
          'htmlContent': _buildOtpHtml(otp, email),
        }),
      );

      if (response.statusCode == 201) {
        print('[EmailService] Sent successfully');
        return true;
      }

      print('[EmailService] Failed: ${response.statusCode} ${response.body}');
      return false;
    } catch (e) {
      print('[EmailService] Exception: $e');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════
  // SEND RESET CODE EMAIL (for password reset)
  // ══════════════════════════════════════════════════════════════════════
  static Future<bool> sendResetCodeEmail({
    required String email,
    required String code,
  }) async {
    print('[EmailService] Attempting to send Reset Code: $code to: $email');

    try {
      final response = await http.post(
        Uri.parse('https://api.brevo.com/v3/smtp/email'),
        headers: {
          'api-key': _apiKey,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'sender': {
            'name':  _fromName,
            'email': _fromEmail,
          },
          'to': [
            {'email': email}
          ],
          'subject': 'ScreeBit – Your Password Reset Code',
          'htmlContent': _buildResetHtml(code, email),
        }),
      );

      if (response.statusCode == 201) {
        print('[EmailService] Reset code sent successfully');
        return true;
      }

      print('[EmailService] Failed: ${response.statusCode} ${response.body}');
      return false;
    } catch (e) {
      print('[EmailService] Exception: $e');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════
  // SEND SHARE-INVITE EMAIL (for Loved Ones: sharer's target isn't registered yet)
  // ══════════════════════════════════════════════════════════════════════
  static Future<bool> sendShareInviteEmail({
    required String toEmail,
    required String sharerName,
    required String sharerEmail,
  }) async {
    print('[EmailService] Attempting to send share invite to: $toEmail (from $sharerName)');

    try {
      final response = await http.post(
        Uri.parse('https://api.brevo.com/v3/smtp/email'),
        headers: {
          'api-key': _apiKey,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'sender': {
            'name':  _fromName,
            'email': _fromEmail,
          },
          'to': [
            {'email': toEmail}
          ],
          'subject': '$sharerName shared their ScreeBit report with you',
          'htmlContent': _buildShareInviteHtml(
            sharerName: sharerName,
            sharerEmail: sharerEmail,
            toEmail: toEmail,
          ),
        }),
      );

      if (response.statusCode == 201) {
        print('[EmailService] Share invite sent successfully');
        return true;
      }

      print('[EmailService] Failed: ${response.statusCode} ${response.body}');
      return false;
    } catch (e) {
      print('[EmailService] Exception: $e');
      return false;
    }
  }

  // ══════════════════════════════════════════════════════════════════════
  // HTML TEMPLATES
  // ══════════════════════════════════════════════════════════════════════

  /// HTML template for OTP verification email
  static String _buildOtpHtml(String otp, String email) => """
<!DOCTYPE html>
<html>
<body style="margin:0;padding:0;background:#f4f4f4;font-family:Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0">
    <tr>
      <td align="center" style="padding:40px 0;">
        <table width="480" cellpadding="0" cellspacing="0"
               style="background:#ffffff;border-radius:12px;
                      box-shadow:0 2px 8px rgba(0,0,0,0.08);
                      padding:40px 36px;">
          <tr>
            <td align="center" style="padding-bottom:6px;">
              <div style="font-size:14px;font-weight:700;letter-spacing:2px;
                          color:#48249A;text-transform:uppercase;">
                ScreeBit
              </div>
            </td>
          </tr>
          <tr>
            <td align="center" style="padding-bottom:24px;">
              <div style="font-size:26px;font-weight:700;color:#48249A;">
                Verify Your ScreeBit Email
              </div>
            </td>
          </tr>
          <tr>
            <td style="font-size:15px;color:#444444;line-height:1.6;padding-bottom:28px;">
              Hi there,<br><br>
              Thanks for signing up for <strong>ScreeBit</strong>. Enter the code
              below in the app to verify <strong>$email</strong>.
              It expires in <strong>10 minutes</strong>.
            </td>
          </tr>
          <tr>
            <td align="center" style="padding-bottom:28px;">
              <div style="display:inline-block;
                          background:#f0ebff;
                          border:2px dashed #48249A;
                          border-radius:12px;
                          padding:18px 40px;
                          font-size:36px;
                          font-weight:700;
                          letter-spacing:10px;
                          color:#48249A;">
                $otp
              </div>
            </td>
          </tr>
          <tr>
            <td style="font-size:13px;color:#888888;line-height:1.5;padding-bottom:20px;">
              If you didn't create a ScreeBit account, you can safely ignore
              this email.
            </td>
          </tr>
          <tr>
            <td style="font-size:12px;color:#aaaaaa;border-top:1px solid #eeeeee;padding-top:16px;">
              This email was sent by ScreeBit because this address was used to
              register.
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
""";
  /// HTML template for password reset code email
  static String _buildResetHtml(String code, String email) => """
<!DOCTYPE html>
<html>
<body style="margin:0;padding:0;background:#f4f4f4;font-family:Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0">
    <tr>
      <td align="center" style="padding:40px 0;">
        <table width="480" cellpadding="0" cellspacing="0"
               style="background:#ffffff;border-radius:12px;
                      box-shadow:0 2px 8px rgba(0,0,0,0.08);
                      padding:40px 36px;">
          <tr>
            <td align="center" style="padding-bottom:6px;">
              <div style="font-size:14px;font-weight:700;letter-spacing:2px;
                          color:#48249A;text-transform:uppercase;">
                ScreeBit
              </div>
            </td>
          </tr>
          <tr>
            <td align="center" style="padding-bottom:24px;">
              <div style="font-size:26px;font-weight:700;color:#48249A;">
                Reset Your ScreeBit Password
              </div>
            </td>
          </tr>
          <tr>
            <td style="font-size:15px;color:#444444;line-height:1.6;padding-bottom:28px;">
              Hi there,<br><br>
              We received a request to reset the password of the
              <strong>ScreeBit</strong> account linked to <strong>$email</strong>.
              Enter the code below in the ScreeBit app to continue.
              It expires in <strong>10 minutes</strong>.
            </td>
          </tr>
          <tr>
            <td align="center" style="padding-bottom:28px;">
              <div style="display:inline-block;
                          background:#f0ebff;
                          border:2px dashed #48249A;
                          border-radius:12px;
                          padding:18px 40px;
                          font-size:36px;
                          font-weight:700;
                          letter-spacing:10px;
                          color:#48249A;">
                $code
              </div>
            </td>
          </tr>
          <tr>
            <td style="font-size:13px;color:#888888;line-height:1.5;padding-bottom:20px;">
              <strong>Didn't request a ScreeBit password reset?</strong><br>
              You can safely ignore this email. Your ScreeBit password will
              remain unchanged.
            </td>
          </tr>
          <tr>
            <td style="font-size:12px;color:#aaaaaa;border-top:1px solid #eeeeee;padding-top:16px;">
              This email was sent by ScreeBit because a password reset was
              requested for this address.
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
""";

  /// HTML template for the Loved Ones share-invite email
  static String _buildShareInviteHtml({
    required String sharerName,
    required String sharerEmail,
    required String toEmail,
  }) => """
<!DOCTYPE html>
<html>
<body style="margin:0;padding:0;background:#f4f4f4;font-family:Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0">
    <tr>
      <td align="center" style="padding:40px 0;">
        <table width="480" cellpadding="0" cellspacing="0"
               style="background:#ffffff;border-radius:12px;
                      box-shadow:0 2px 8px rgba(0,0,0,0.08);
                      padding:40px 36px;">
          <tr>
            <td align="center" style="padding-bottom:6px;">
              <div style="font-size:14px;font-weight:700;letter-spacing:2px;
                          color:#48249A;text-transform:uppercase;">
                ScreeBit
              </div>
            </td>
          </tr>
          <tr>
            <td align="center" style="padding-bottom:24px;">
              <div style="font-size:26px;font-weight:700;color:#48249A;">
                You've Been Invited to ScreeBit
              </div>
            </td>
          </tr>
          <tr>
            <td style="font-size:15px;color:#444444;line-height:1.6;padding-bottom:24px;">
              Hi there,<br><br>
              <strong>$sharerName</strong> ($sharerEmail) wants to share their
              digital wellbeing report with you on <strong>ScreeBit</strong>.
            </td>
          </tr>
          <tr>
            <td align="center" style="padding-bottom:24px;">
              <div style="display:inline-block;
                          background:#f0ebff;
                          border-radius:12px;
                          padding:16px 28px;
                          font-size:14px;
                          color:#48249A;
                          line-height:1.6;">
                Download ScreeBit and register with<br>
                <strong>$toEmail</strong><br>
                to see their report automatically.
              </div>
            </td>
          </tr>
          <tr>
            <td style="font-size:13px;color:#888888;line-height:1.5;padding-bottom:20px;">
              If you weren't expecting this, you can safely ignore this email.
            </td>
          </tr>
          <tr>
            <td style="font-size:12px;color:#aaaaaa;border-top:1px solid #eeeeee;padding-top:16px;">
              This email was sent by ScreeBit on behalf of $sharerName.
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
""";
}