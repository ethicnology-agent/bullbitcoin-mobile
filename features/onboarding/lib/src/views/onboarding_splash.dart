import 'package:onboarding/src/onboarding_l10n.dart';
import 'package:onboarding/src/onboarding_navigation.dart';
import 'package:onboarding/src/presentation/bloc/onboarding_bloc.dart';
import 'package:onboarding/src/onboarding_setup_scene.dart';
import 'package:bull_ui/pages.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

/// The splash route.
///
/// Resolves the onboarding state and the callbacks it triggers, and renders the
/// presentational [OnboardingSplashPage].
class OnboardingSplash extends StatelessWidget {
  const OnboardingSplash({
    super.key,
    required this.loading,
    required this.logo,
  });

  final bool loading;
  final Widget logo;

  @override
  Widget build(BuildContext context) {
    final provisioning =
        !loading &&
        context.select(
          (OnboardingBloc bloc) =>
              bloc.state.step == OnboardingStep.create &&
              (bloc.state.onboardingStepStatus ==
                      OnboardingStepStatus.loading ||
                  bloc.state.onboardingStepStatus ==
                      OnboardingStepStatus.success ||
                  bloc.state.onboardingStepStatus ==
                      OnboardingStepStatus.failed),
        );
    // `loadingCreate` covers the create step itself, so the create button
    // disables itself through the same flag the progress line is drawn from.
    final creating =
        !loading &&
        context.select((OnboardingBloc bloc) => bloc.state.loadingCreate);

    return OnboardingSplashPage(
      loading: loading,
      creating: creating,
      provisioning: provisioning,
      setupScene: const OnboardingSetupScene(),
      headline: context.loc.onboardingOwnYourMoney,
      logo: logo,
      createLabel: context.loc.onboardingStartCreateWallet,
      recoverLabel: context.loc.onboardingStartImportWallet,
      onCreate: () =>
          context.read<OnboardingBloc>().add(const OnboardingCreateNewWallet()),
      onRecover: () => context.goNamed(OnboardingRoute.recoverOptions.name),
    );
  }
}
