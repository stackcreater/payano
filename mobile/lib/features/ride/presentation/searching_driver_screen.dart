import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../domain/ride_notifier.dart';

class SearchingDriverScreen extends ConsumerStatefulWidget {
  const SearchingDriverScreen({super.key});

  @override
  ConsumerState<SearchingDriverScreen> createState() => _SearchingDriverScreenState();
}

class _SearchingDriverScreenState extends ConsumerState<SearchingDriverScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;

  static const Color _headingNavy = Color(0xFF0F172A);
  static const Color _subtitleGrey = Color(0xFF475569);
  static const Color _addressText = Color(0xFF334155);
  static const Color _cardBorder = Color(0xFFE2E8F0);

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rideState = ref.watch(rideNotifierProvider);

    // Auto navigate to active ride when driver is assigned
    if (rideState.assignedDriver != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go('/active-ride');
      });
    }

    final pickupAddress = rideState.currentRide?.pickup.address ??
        rideState.pickup?.address ??
        'Pickup location';
    final destinationAddress = rideState.currentRide?.destination.address ??
        rideState.destination?.address ??
        'Destination';

    return Theme(
      data: AppTheme.lightTheme.copyWith(
        scaffoldBackgroundColor: Colors.white,
        colorScheme: AppTheme.lightTheme.colorScheme.copyWith(
          surface: Colors.white,
        ),
      ),
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(
            children: [
              const SizedBox(height: 40),
              // Header Title
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  'Finding Nearby Driver',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: _headingNavy,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  'Connecting with top rated Payano two-wheeler riders...',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: _subtitleGrey,
                  ),
                ),
              ),

              const Spacer(),

              // Radar Pulse Animation Circle
              Center(
                child: AnimatedBuilder(
                  animation: _pulseController,
                  builder: (context, child) {
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        // Outer Pulse Ring
                        Container(
                          width: 220 * _pulseController.value,
                          height: 220 * _pulseController.value,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.primary.withAlpha(
                              (90 * (1 - _pulseController.value)).toInt(),
                            ),
                          ),
                        ),
                        // Inner Pulse Ring
                        Container(
                          width: 140 * _pulseController.value,
                          height: 140 * _pulseController.value,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.primary.withAlpha(
                              (160 * (1 - _pulseController.value)).toInt(),
                            ),
                          ),
                        ),
                        // Center Brand Icon
                        Container(
                          width: 90,
                          height: 90,
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.primary.withAlpha(110),
                                blurRadius: 20,
                                spreadRadius: 4,
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.two_wheeler,
                            size: 50,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),

              const Spacer(),

              // Ride Details Card Overlay
              Container(
                margin: const EdgeInsets.all(20),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: AppRadius.borderLg,
                  border: Border.all(color: _cardBorder, width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Icon(
                                rideState.selectedCategory.iconData,
                                color: AppColors.primary,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  rideState.selectedCategory.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: _headingNavy,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          '₹${rideState.currentRide?.finalFare.toStringAsFixed(0) ?? "45"}',
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: _headingNavy,
                          ),
                        ),
                      ],
                    ),
                    const Divider(height: 24, color: _cardBorder),
                    Row(
                      children: [
                        const Icon(Icons.my_location, color: AppColors.success, size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            pickupAddress,
                            style: const TextStyle(
                              fontSize: 13,
                              color: _addressText,
                              fontWeight: FontWeight.w500,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const Icon(Icons.location_on, color: AppColors.primary, size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            destinationAddress,
                            style: const TextStyle(
                              fontSize: 13,
                              color: _addressText,
                              fontWeight: FontWeight.w500,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    AppButton(
                      text: 'Cancel Request',
                      variant: AppButtonVariant.danger,
                      onPressed: () {
                        ref.read(rideNotifierProvider.notifier).cancelRide('User cancelled');
                        context.go('/home');
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
