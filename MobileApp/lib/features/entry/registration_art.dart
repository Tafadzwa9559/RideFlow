part of 'entry.dart';

class _RegistrationBrand extends StatelessWidget {
  const _RegistrationBrand();

  @override
  Widget build(BuildContext context) => const Brand();
}

class _RegistrationHero extends StatefulWidget {
  const _RegistrationHero();

  @override
  State<_RegistrationHero> createState() => _RegistrationHeroState();
}

class _RegistrationHeroState extends State<_RegistrationHero>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _fade = CurvedAnimation(parent: _controller, curve: Curves.easeOut);
    _slide = Tween<Offset>(
      begin: const Offset(0, .08),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final height = (constraints.maxWidth * .48).clamp(150.0, 210.0);
        return FadeTransition(
          opacity: _fade,
          child: SlideTransition(
            position: _slide,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: SizedBox(
                height: height,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.asset(
                      'assets/images/onboarding/trivia_onboarding_2.png',
                      fit: BoxFit.cover,
                      alignment: const Alignment(0, -.28),
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x22075C3B), Color(0xD9075C3B)],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 18,
                      right: 18,
                      bottom: 16,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: const [
                          Text(
                            'Drive with Trivia',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              height: 1.1,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -.4,
                            ),
                          ),
                          SizedBox(height: 5),
                          Text(
                            'Turn your journey into opportunity',
                            style: TextStyle(
                              color: Color(0xFFF3FAF6),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _RegistrationFooter extends StatelessWidget {
  const _RegistrationFooter();

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const ExcludeSemantics(
        child: SizedBox(
          width: double.infinity,
          height: 25,
          child: CustomPaint(painter: _SkylinePainter()),
        ),
      ),
      const SizedBox(height: 5),
      Text(
        'Developed by MOrdec Solutions (Private) Limited',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );
}

class _SkylinePainter extends CustomPainter {
  const _SkylinePainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100, size.height / 25);
    final skyline = Paint()..color = emerald.withValues(alpha: .18);
    for (final (x, width, top) in [
      (62.0, 4.0, 14.0),
      (67.0, 4.0, 9.0),
      (72.0, 5.0, 12.0),
      (78.0, 4.0, 3.0),
      (83.0, 5.0, 8.0),
      (89.0, 5.0, 13.0),
    ]) {
      canvas.drawRect(Rect.fromLTRB(x, top, x + width, 24), skyline);
    }
    final curve = Path()
      ..moveTo(0, 24)
      ..cubicTo(30, 25, 60, 10, 100, 23)
      ..lineTo(100, 25)
      ..lineTo(0, 25)
      ..close();
    canvas.drawPath(curve, Paint()..color = darkGreen);
    canvas.drawPath(
      Path()
        ..moveTo(68, 17)
        ..quadraticBezierTo(84, 14, 99, 20),
      Paint()
        ..color = darkGreen
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SkylinePainter oldDelegate) => false;
}
