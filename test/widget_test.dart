import 'package:flutter_test/flutter_test.dart';
import 'package:dice_duel_online/main.dart';

void main() {
  testWidgets('DiceDuelApp renders home screen', (WidgetTester tester) async {
    await tester.pumpWidget(const DiceDuelApp());
    expect(find.text('DICE DUEL'), findsOneWidget);
    expect(find.text('CREATE ROOM'), findsOneWidget);
  });
}
