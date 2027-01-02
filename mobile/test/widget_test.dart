import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/main.dart';
import 'package:bitchat_messenger/features/auth/screens/onboarding_screen.dart';

void main() {
  testWidgets('App initializes', (WidgetTester tester) async {
    await tester.pumpWidget(const BitChatApp());
    // Splash while services start up.
    expect(find.byType(ReachLogo), findsOneWidget);
  });
}
