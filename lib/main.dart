import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_cubit.dart';
import 'features/navigation/main_navigation_screen.dart';
import 'features/server_sync/data/config_repository.dart';
import 'features/server_sync/presentation/cubit/server_cubit.dart';
import 'features/speed_test/data/speed_test_service.dart';
import 'features/speed_test/presentation/cubit/speed_test_cubit.dart';
import 'features/vpn/data/wireguard_repository.dart';
import 'features/vpn/presentation/cubit/vpn_cubit.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // No global orientation lock: tablets, foldables and desktop targets need
  // both orientations. Individual screens lay out with SafeArea + flex.
  runApp(const PawxyApp());
}

class PawxyApp extends StatelessWidget {
  const PawxyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider(create: (_) => ConfigRepository()),
        RepositoryProvider(create: (_) => WireGuardRepository()),
        RepositoryProvider(create: (_) => SpeedTestService()),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => ThemeCubit()),
          BlocProvider(
            create: (context) => ServerCubit(
              configRepository: context.read<ConfigRepository>(),
            )..loadServers(),
          ),
          BlocProvider(
            create: (context) => VpnCubit(
              vpnRepository: context.read<WireGuardRepository>(),
            ),
          ),
          BlocProvider(
            create: (context) => SpeedTestCubit(
              speedTestService: context.read<SpeedTestService>(),
            ),
          ),
        ],
        child: BlocBuilder<ThemeCubit, ThemeMode>(
          builder: (context, themeMode) {
            final bool isDark = themeMode == ThemeMode.dark ||
                (themeMode == ThemeMode.system &&
                    MediaQuery.of(context).platformBrightness == Brightness.dark);
            SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness:
                  isDark ? Brightness.light : Brightness.dark,
              systemNavigationBarColor:
                  isDark ? const Color(0xFF111318) : const Color(0xFFF6F8FC),
              systemNavigationBarIconBrightness:
                  isDark ? Brightness.light : Brightness.dark,
            ));

            return MaterialApp(
              title: 'Pawxy VPN',
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              themeMode: themeMode,
              home: const MainNavigationScreen(),
            );
          },
        ),
      ),
    );
  }
}
