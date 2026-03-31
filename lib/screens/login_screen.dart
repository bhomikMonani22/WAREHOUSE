// lib/screens/login_screen.dart
import 'package:flutter/material.dart';
import '../services/db_service.dart';
import '../main.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override State<LoginScreen> createState() => _State();
}
class _State extends State<LoginScreen> {
  final _email = TextEditingController();
  final _pass  = TextEditingController();
  bool  _busy  = false;
  String? _err;

  @override
  void dispose() { _email.dispose(); _pass.dispose(); super.dispose(); }

  Future<void> _login() async {
    setState(() { _busy = true; _err = null; });
    try {
      await DbService.signIn(_email.text.trim(), _pass.text.trim());
    } catch (_) {
      setState(() { _err = 'Invalid email or password'; });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kDark,
    body: SafeArea(child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.warehouse_rounded, color: kYellow, size: 44),
        const SizedBox(height: 14),
        const Text('Yantrayug\nWarehouse',
            style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800,
                color: Colors.white, height: 1.2)),
        const SizedBox(height: 6),
        Text('Stock Count & GRN',
            style: TextStyle(fontSize: 13,
                color: Colors.white.withValues(alpha: 0.4))),
        const SizedBox(height: 36),
        _lbl('Email'),
        const SizedBox(height: 6),
        _tf(_email, 'email@yantrayug.com',
            type: TextInputType.emailAddress),
        const SizedBox(height: 14),
        _lbl('Password'),
        const SizedBox(height: 6),
        _tf(_pass, '••••••••', obscure: true),
        if (_err != null) ...[
          const SizedBox(height: 10),
          Text(_err!, style: const TextStyle(
              color: Colors.redAccent, fontSize: 13)),
        ],
        const SizedBox(height: 24),
        SizedBox(width: double.infinity,
          child: ElevatedButton(
            onPressed: _busy ? null : _login,
            style: ElevatedButton.styleFrom(
              backgroundColor: kYellow, foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              elevation: 0,
            ),
            child: _busy
                ? const SizedBox(width: 20, height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.black))
                : const Text('Sign In', style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w700)),
          ),
        ),
      ]),
    )),
  );

  Widget _lbl(String t) => Text(t, style: const TextStyle(
      fontSize: 12, color: Colors.white60, fontWeight: FontWeight.w500));

  Widget _tf(TextEditingController c, String hint,
      {bool obscure = false,
       TextInputType type = TextInputType.text}) =>
    TextField(
      controller: c, obscureText: obscure, keyboardType: type,
      style: const TextStyle(color: Colors.white, fontSize: 15),
      onSubmitted: (_) => _login(),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.2)),
        filled: true,
        fillColor: Colors.white.withValues(alpha: 0.07),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: kYellow, width: 1.5)),
        contentPadding: const EdgeInsets.symmetric(
            horizontal: 16, vertical: 14),
      ),
    );
}
