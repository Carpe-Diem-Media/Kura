import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:reader_lab/branding.dart';

void main() {
  testWidgets('Opening plays once and loading loops', (tester) async {
    for (final opening in [true, false]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: KuraLoading(af: false, opening: opening),
        ),
      );
      final builder = tester.widget<LottieBuilder>(find.byType(LottieBuilder));
      expect(builder.repeat, !opening);
      final composition = await tester.runAsync(() => builder.lottie.load());
      expect(
        composition?.duration,
        Duration(milliseconds: opening ? 1750 : 1600),
      );
      await tester.pump();
      expect(find.byType(Lottie), findsOneWidget);
    }
  });

  testWidgets('Reduced motion keeps the loading label and static symbol', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: KuraLoading(af: true),
        ),
      ),
    );
    expect(find.bySemanticsLabel('Besig om te laai'), findsOneWidget);
    expect(find.byType(SvgPicture), findsOneWidget);
    expect(find.byType(LottieBuilder), findsNothing);
  });
}
