import 'dart:async';

import 'package:flutter/material.dart';

import 'services/api_service.dart';

class ForgotPasswordPage extends StatefulWidget {
  const ForgotPasswordPage({super.key});

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  static const _navy = Color(0xFF142B4A);
  static const _blue = Color(0xFF2878D0);

  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

  bool _codeSent = false;
  bool _sendingCode = false;
  bool _resetting = false;
  bool _hidePassword = true;
  bool _hideConfirm = true;
  int _resendSeconds = 0;
  Timer? _resendTimer;

  @override
  void dispose() {
    _emailController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    _resendTimer?.cancel();
    super.dispose();
  }

  Future<void> _sendCode() async {
    final email = _emailController.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      _showMessage('Enter a valid email address.');
      return;
    }
    if (_resendSeconds > 0) {
      _showMessage(
          'Please wait $_resendSeconds seconds before requesting another code.');
      return;
    }
    setState(() => _sendingCode = true);
    final result = await ApiService.requestPasswordReset(
      email: _emailController.text,
    );
    if (!mounted) return;
    setState(() => _sendingCode = false);
    if (result['success'] == true) {
      setState(() {
        _codeSent = true;
        _resendSeconds = 60;
      });
      _resendTimer?.cancel();
      _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        if (_resendSeconds <= 1) {
          timer.cancel();
          setState(() => _resendSeconds = 0);
        } else {
          setState(() => _resendSeconds--);
        }
      });
    }
    _showMessage(
        result['message']?.toString() ?? 'Could not request a reset code.');
  }

  Future<void> _resetPassword() async {
    if (!_formKey.currentState!.validate()) return;
    if (_passwordController.text != _confirmController.text) {
      _showMessage('The passwords do not match.');
      return;
    }

    setState(() => _resetting = true);
    final result = await ApiService.confirmPasswordReset(
      email: _emailController.text,
      code: _codeController.text,
      password: _passwordController.text,
    );
    if (!mounted) return;
    setState(() => _resetting = false);
    if (result['success'] == true) {
      Navigator.pop(context, true);
    } else {
      _showMessage(
          result['message']?.toString() ?? 'Could not reset the password.');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reset password'),
        foregroundColor: _navy,
        backgroundColor: Colors.transparent,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.mark_email_read_outlined,
                        size: 56, color: _blue),
                    const SizedBox(height: 18),
                    Text(
                      _codeSent ? 'Check your email' : 'Forgot your password?',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: _navy,
                        fontSize: 23,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _codeSent
                          ? 'Enter the 6-digit code we sent to your email, then choose a new password.'
                          : 'Enter your account email and we’ll send you a reset code.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Color(0xFF7A8795)),
                    ),
                    const SizedBox(height: 28),
                    TextFormField(
                      controller: _emailController,
                      enabled: !_codeSent,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email],
                      decoration: const InputDecoration(
                        labelText: 'Email address',
                        prefixIcon: Icon(Icons.email_outlined),
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) {
                        final email = value?.trim() ?? '';
                        if (email.isEmpty || !email.contains('@')) {
                          return 'Enter a valid email address.';
                        }
                        return null;
                      },
                    ),
                    if (_codeSent) ...[
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _codeController,
                        keyboardType: TextInputType.number,
                        maxLength: 6,
                        decoration: const InputDecoration(
                          labelText: '6-digit reset code',
                          prefixIcon: Icon(Icons.password_outlined),
                          border: OutlineInputBorder(),
                          counterText: '',
                        ),
                        validator: (value) => value?.trim().length == 6
                            ? null
                            : 'Enter the 6-digit code.',
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _passwordController,
                        obscureText: _hidePassword,
                        decoration: InputDecoration(
                          labelText: 'New password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            onPressed: () =>
                                setState(() => _hidePassword = !_hidePassword),
                            icon: Icon(_hidePassword
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined),
                          ),
                        ),
                        validator: (value) => (value?.length ?? 0) >= 6
                            ? null
                            : 'Password must be at least 6 characters.',
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _confirmController,
                        obscureText: _hideConfirm,
                        decoration: InputDecoration(
                          labelText: 'Confirm new password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            onPressed: () =>
                                setState(() => _hideConfirm = !_hideConfirm),
                            icon: Icon(_hideConfirm
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined),
                          ),
                        ),
                        validator: (value) => value == _passwordController.text
                            ? null
                            : 'The passwords do not match.',
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _sendingCode || _resetting
                          ? null
                          : (_codeSent ? _resetPassword : _sendCode),
                      style: FilledButton.styleFrom(
                        backgroundColor: _navy,
                        minimumSize: const Size.fromHeight(52),
                      ),
                      child: _sendingCode || _resetting
                          ? const SizedBox(
                              height: 22,
                              width: 22,
                              child: CircularProgressIndicator(
                                  color: Colors.white, strokeWidth: 2.5),
                            )
                          : Text(
                              _codeSent ? 'RESET PASSWORD' : 'SEND RESET CODE'),
                    ),
                    if (_codeSent) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _sendingCode || _resendSeconds > 0
                            ? null
                            : _sendCode,
                        child: Text(_resendSeconds > 0
                            ? 'Send another code in ${_resendSeconds}s'
                            : 'Send another code'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
