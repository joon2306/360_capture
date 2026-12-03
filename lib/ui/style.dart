import 'package:flutter/material.dart';

const ink = Color(0xFF14201D);
const muted = Color(0xFF76817B);
const lime = Color(0xFFD6F28B);
const paper = Color(0xFFF7F7F2);
const panel = Color(0xFF1D2C27);
const panelLine = Color(0xFF2E3F39);
const dim = Color(0xFFADB9B2);
const danger = Color(0xFFE56B59);

ButtonStyle inkButton() => FilledButton.styleFrom(
      backgroundColor: ink,
      foregroundColor: Colors.white,
      minimumSize: const Size.fromHeight(54),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17)),
    );

ButtonStyle limeButton() => FilledButton.styleFrom(
      backgroundColor: lime,
      foregroundColor: ink,
      minimumSize: const Size.fromHeight(54),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    );

/// A light card used on the setup screens.
class SetupCard extends StatelessWidget {
  const SetupCard({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFE8EAE4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title.toUpperCase(),
              style: const TextStyle(
                color: muted,
                fontSize: 11,
                letterSpacing: 1.4,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      );
}

/// Shows an error or warning line in the same style everywhere.
class NoticeText extends StatelessWidget {
  const NoticeText(this.text, {super.key, this.error = false});

  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          text,
          style: TextStyle(
            color: error ? const Color(0xFFB3412F) : const Color(0xFF6B5B1F),
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
}

/// Draws the rule-of-thirds grid (kept from the original camera screen).
class GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: .2)
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = size.width * i / 3;
      final y = size.height * i / 3;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
