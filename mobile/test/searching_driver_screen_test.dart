import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:payano_mobile/core/theme/app_theme.dart';
import 'package:payano_mobile/features/ride/presentation/searching_driver_screen.dart';

void main() {
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('SearchingDriverScreen stays pure white in $mode', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: mode,
            home: const SearchingDriverScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, Colors.white);

      final heading = tester.widget<Text>(find.text('Finding Nearby Driver'));
      expect(heading.style?.color, const Color(0xFF0F172A));

      expect(find.text('Cancel Request'), findsOneWidget);
      expect(find.byIcon(Icons.two_wheeler), findsNWidgets(2));
    });
  }
}
