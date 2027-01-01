import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/ads/presentation/rewarded_ads_screen.dart';
import '../../features/auth/application/auth_controller.dart';
import '../../features/auth/presentation/sign_in_screen.dart';
import '../../features/auth/presentation/splash_screen.dart';
import '../../features/home/presentation/home_screen.dart';
import '../../features/onboarding/presentation/onboarding_quiz_screen.dart';
import '../../features/plan/presentation/ai_plan_screen.dart';
import '../../features/player/presentation/player_card_screen.dart';
import '../../features/quests/presentation/quest_log_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';
import '../../features/subscription/presentation/subscription_screen.dart';
import '../../features/workouts/presentation/log_workout_screen.dart';
import '../config/feature_flags.dart';
import '../widgets/app_shell.dart';
import 'routes.dart';

final Provider<GoRouter> routerProvider = Provider<GoRouter>((Ref ref) {
  final _RouterRefresh refresh = _RouterRefresh(ref);
  ref.onDispose(refresh.dispose);

  final GoRouter router = GoRouter(
    initialLocation: Routes.splash,
    refreshListenable: refresh,
    redirect: (BuildContext context, GoRouterState state) {
      final AuthState auth = ref.read(authControllerProvider);
      final String loc = state.matchedLocation;

      if (auth.status == AuthStatus.bootstrapping) {
        return loc == Routes.splash ? null : Routes.splash;
      }

      if (auth.status == AuthStatus.signedOut) {
        if (!auth.onboardingDone) {
          return loc == Routes.onboarding ? null : Routes.onboarding;
        }
        return loc == Routes.signIn ? null : Routes.signIn;
      }

      // Signed in: splash, sign-in and onboarding are not reachable.
      if (loc == Routes.splash ||
          loc == Routes.signIn ||
          loc == Routes.onboarding) {
        return Routes.home;
      }

      // Monetization off (testing phase): the ads and subscription screens
      // stay in the app but are unreachable. Set FeatureFlags.monetizationEnabled
      // to true to open them again.
      if (!FeatureFlags.monetizationEnabled &&
          (loc == Routes.ads || loc == Routes.subscription)) {
        return Routes.home;
      }
      return null;
    },
    routes: <RouteBase>[
      GoRoute(
        path: Routes.splash,
        builder: (BuildContext context, GoRouterState state) =>
            const SplashScreen(),
      ),
      GoRoute(
        path: Routes.onboarding,
        builder: (BuildContext context, GoRouterState state) =>
            const OnboardingQuizScreen(),
      ),
      GoRoute(
        path: Routes.signIn,
        builder: (BuildContext context, GoRouterState state) =>
            const SignInScreen(),
      ),
      StatefulShellRoute.indexedStack(
        builder:
            (
              BuildContext context,
              GoRouterState state,
              StatefulNavigationShell navigationShell,
            ) => AppShell(navigationShell: navigationShell),
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: Routes.home,
                builder: (BuildContext context, GoRouterState state) =>
                    const HomeScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: Routes.quests,
                builder: (BuildContext context, GoRouterState state) =>
                    const QuestLogScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: Routes.log,
                builder: (BuildContext context, GoRouterState state) =>
                    const LogWorkoutScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: Routes.player,
                builder: (BuildContext context, GoRouterState state) =>
                    const PlayerCardScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: Routes.settings,
                builder: (BuildContext context, GoRouterState state) =>
                    const SettingsScreen(),
              ),
            ],
          ),
        ],
      ),
      // Full-screen routes above the shell (back returns to the active tab).
      GoRoute(
        path: Routes.plan,
        builder: (BuildContext context, GoRouterState state) =>
            const AiPlanScreen(),
      ),
      // Monetization screens. Registered always (code intact), but the redirect
      // above blocks them while FeatureFlags.monetizationEnabled is false.
      GoRoute(
        path: Routes.ads,
        builder: (BuildContext context, GoRouterState state) =>
            const RewardedAdsScreen(),
      ),
      GoRoute(
        path: Routes.subscription,
        builder: (BuildContext context, GoRouterState state) =>
            const SubscriptionScreen(),
      ),
    ],
  );

  ref.onDispose(router.dispose);
  return router;
});

/// Bridges Riverpod auth state changes into GoRouter's refreshListenable.
class _RouterRefresh extends ChangeNotifier {
  _RouterRefresh(Ref ref) {
    _sub = ref.listen<AuthState>(authControllerProvider, (_, __) {
      notifyListeners();
    });
  }

  late final ProviderSubscription<AuthState> _sub;

  @override
  void dispose() {
    _sub.close();
    super.dispose();
  }
}
