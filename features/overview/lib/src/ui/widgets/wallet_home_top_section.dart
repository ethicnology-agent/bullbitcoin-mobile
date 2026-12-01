import 'package:bull_ui/app_theme.dart';
import 'package:bitcoin_price/bitcoin_price.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show BoxParentData, RenderShiftedBox;
import 'package:bull_ui/bull_ui.dart'
    show
        BullAmount,
        BullHeaderBackground,
        BullQuickActionBar,
        BullShimmerBox,
        BullTypographyX,
        Gap;

class WalletHomeTopSection extends StatelessWidget {
  const WalletHomeTopSection({
    super.key,
    required this.actions,
    required this.background,
    this.darkBackground,
    required this.totalSat,
    required this.isLoading,
    required this.hideAmounts,
    required this.onCurrencyChanged,
    required this.showChart,
    required this.chart,
    required this.onCloseChart,
    required this.closeChartLabel,
    this.title,
  });

  final Widget actions;
  final ImageProvider background;

  /// Shown instead of [background] in a dark theme, when given.
  final ImageProvider? darkBackground;

  final int? totalSat;
  final bool isLoading;
  final bool? hideAmounts;
  final void Function(BuildContext, String) onCurrencyChanged;
  final bool showChart;
  final Widget chart;
  final VoidCallback onCloseChart;
  final String closeChartLabel;

  /// Optional row under the app bar, above the balance, such as the switcher
  /// of the view in use. Its text and icons default to the `onPrimary` token,
  /// the colour of the balance on this background. Without it the layout is
  /// the historical one; a title that draws nothing leaves the balance where
  /// it was.
  final Widget? title;

  /// Minimum height of the dark area behind the balance.
  static const double _balanceAreaHeight = 208;

  /// Height of the price chart when it replaces the balance.
  static const double _chartHeight = 224;

  /// Distance from the top of the dark area down to the balance.
  static const double _balanceTopSpacing = 112;

  /// Backdrop kept visible between the balance and the quick actions card.
  static const double _actionsTopSpacing = 25;

  /// How far the quick actions card hangs below the background: half of it
  /// straddles the bottom edge, while the balance above is never covered.
  static double _actionsOverhang(BuildContext context) =>
      BullQuickActionBar.heightOf(context) / 2;

  /// Minimum height of the background image; anything painted behind this
  /// section must stay within it.
  static double minBackgroundHeight(BuildContext context) =>
      _balanceAreaHeight + _actionsTopSpacing + _actionsOverhang(context);

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          bottom: _actionsOverhang(context),
          child: BullHeaderBackground(background, darkImage: darkBackground),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: _balanceAreaHeight),
              child: _content(context),
            ),
            const SizedBox(height: _actionsTopSpacing),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13.0),
              child: actions,
            ),
          ],
        ),
      ],
    );
  }

  Widget _content(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      transitionBuilder: (child, animation) {
        return SlideTransition(
          position:
              Tween<Offset>(
                begin: const Offset(1.0, 0.0),
                end: Offset.zero,
              ).animate(
                CurvedAnimation(parent: animation, curve: Curves.easeInOut),
              ),
          child: child,
        );
      },
      child: showChart
          ? SizedBox(
              key: const ValueKey('chart'),
              height: _chartHeight,
              child: Stack(
                children: [
                  Positioned.fill(child: chart),
                  Positioned(
                    top: MediaQuery.paddingOf(context).top + kToolbarHeight,
                    left: 8,
                    child: IconButton(
                      tooltip: closeChartLabel,
                      icon: Icon(
                        Icons.arrow_back,
                        color: context.appColors.onPrimary,
                      ),
                      onPressed: onCloseChart,
                    ),
                  ),
                ],
              ),
            )
          : _amounts(context),
    );
  }

  Widget _amounts(BuildContext context) {
    final total = totalSat;
    return Column(
      key: const ValueKey('amounts'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title case final title?)
          _TitleRow(minHeight: _balanceTopSpacing, child: title)
        else
          const Gap(_balanceTopSpacing),
        if (isLoading || hideAmounts == null)
          const BullShimmerBox(
            width: 200,
            height: 40,
            padding: EdgeInsets.zero,
            margin: EdgeInsets.zero,
          )
        else if (total == null)
          // A balance still being produced is loading, never a failure: the
          // header does not report errors, the home warnings do.
          const BullShimmerBox(
            width: 200,
            height: 40,
            padding: EdgeInsets.zero,
            margin: EdgeInsets.zero,
          )
        else
          BullAmount.signedSats(
            total,
            forceHideAmounts: hideAmounts == true,
            style: context.bullType.headline,
            color: context.appColors.onPrimary,
          ),
        if (total != null) ...[
          const Gap(6),
          HomeFiatBalance(
            balanceSat: total,
            showBalanceLoading: isLoading,
            forceHideAmounts: hideAmounts ?? true,
            onCurrencyChanged: onCurrencyChanged,
          ),
        ],
      ],
    );
  }
}

/// Places [child] right under the app bar and keeps the balance at least
/// [minHeight] from the top, lower only when [child] needs the room. A child
/// that draws nothing takes exactly [minHeight], the historical gap.
class _TitleRow extends StatelessWidget {
  const _TitleRow({required this.minHeight, required this.child});

  final double minHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final foreground = context.appColors.onPrimary;
    return _TitleRowLayout(
      minHeight: minHeight,
      top: MediaQuery.paddingOf(context).top + kToolbarHeight,
      child: IconTheme.merge(
        data: IconThemeData(color: foreground),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: foreground),
          child: child,
        ),
      ),
    );
  }
}

class _TitleRowLayout extends SingleChildRenderObjectWidget {
  const _TitleRowLayout({
    required this.minHeight,
    required this.top,
    required super.child,
  });

  final double minHeight;
  final double top;

  @override
  _RenderTitleRow createRenderObject(BuildContext context) =>
      _RenderTitleRow(minHeight: minHeight, top: top);

  @override
  void updateRenderObject(BuildContext context, _RenderTitleRow renderObject) {
    renderObject
      ..minHeight = minHeight
      ..top = top;
  }
}

class _RenderTitleRow extends RenderShiftedBox {
  _RenderTitleRow({required this._minHeight, required this._top}) : super(null);

  double _minHeight;
  double _top;

  set minHeight(double value) {
    if (value == _minHeight) return;
    _minHeight = value;
    markNeedsLayout();
  }

  set top(double value) {
    if (value == _top) return;
    _top = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.constrain(Size(constraints.maxWidth, _minHeight));
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    final childHeight = child.size.height;
    final height = childHeight <= 0
        ? _minHeight
        : (_top + childHeight).clamp(_minHeight, double.infinity);
    size = constraints.constrain(Size(constraints.maxWidth, height));
    if (child.parentData case final BoxParentData data) {
      data.offset = Offset((size.width - child.size.width) / 2, _top);
    }
  }
}
