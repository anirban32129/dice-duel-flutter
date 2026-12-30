import 'package:flutter_test/flutter_test.dart';
import 'package:dice_duel_online/main.dart';

void main() {
  testWidgets('DiceDuelApp renders online and offline modes', (WidgetTester tester) async {
    await tester.pumpWidget(const DiceDuelApp());
    expect(find.text('DICE DUEL'), findsOneWidget);
    expect(find.text('CREATE ONLINE ROOM'), findsOneWidget);
    expect(find.text('🤖 Bot'), findsOneWidget);
    expect(find.text('📱 Local'), findsOneWidget);

    await tester.tap(find.text('🤖 Bot'));
    await tester.pump();
    expect(find.text('🤖 PLAY VS COMPUTER (OFFLINE)'), findsOneWidget);

    await tester.tap(find.text('📱 Local'));
    await tester.pump();
    expect(find.text('📱 START PASS & PLAY (OFFLINE)'), findsOneWidget);
  });
}
