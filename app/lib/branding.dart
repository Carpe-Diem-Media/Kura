import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lottie/lottie.dart';

class KuraLogo extends StatelessWidget {
  const KuraLogo({super.key});

  @override
  Widget build(BuildContext context) => SvgPicture.asset(
    'assets/brand/kura-logo-horizontal.svg',
    height: 52,
    semanticsLabel: 'Kura',
  );
}

class KuraLoading extends StatelessWidget {
  const KuraLoading({
    super.key,
    required this.af,
    this.opening = false,
    this.size = 96,
  });

  final bool af;
  final bool opening;
  final double size;

  @override
  Widget build(BuildContext context) {
    final symbol = SvgPicture.asset('assets/brand/kura-symbol.svg');
    return Semantics(
      label: af ? 'Besig om te laai' : 'Loading',
      image: true,
      child: SizedBox.square(
        dimension: size,
        child: MediaQuery.disableAnimationsOf(context)
            ? symbol
            : Lottie.asset(
                opening
                    ? 'assets/brand/kura-opening.json'
                    : 'assets/brand/kura-loading.json',
                repeat: !opening,
                errorBuilder: (_, _, _) => symbol,
              ),
      ),
    );
  }
}
