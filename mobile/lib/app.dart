import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/theme/app_theme.dart';
import 'routing/app_router.dart';

class PayanoApp extends ConsumerWidget {
  const PayanoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Build router once; pass ProviderContainer so the redirect guard
    // can read authStateProvider synchronously.
    final container = ProviderScope.containerOf(context);
    final router = AppRouter.buildRouter(container);

    return MaterialApp.router(
      title: 'Payano',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.system,
      routerConfig: router,
    );
  }
}
