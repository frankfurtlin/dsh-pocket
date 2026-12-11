import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import '../../state/app_info.dart';
import '../theme/theme.dart';

/// The app's mark: 噜噜's face (the pet's own headshot, `assets/brand/lulu.png`).
///
/// 2026-12-10 the user picked this art and asked that the app icon, the drawer
/// mark and the splash/about tile all use it, with no icon switching. The PNGs
/// come from `docs/icons/lulu/gen_lulu_icons.py` (the source crop is
/// `docs/icons/lulu/lulu-art.png`).
///
/// - By default the colour mark: the face on the mist gradient, cut round.
/// - [color]: one flat tint, from [luluMono] (a white silhouette of the same
///   head), for the quiet footers that used to tint the glyph.
/// - [tile]: the launcher tile (splash, about, update) — the same art, drawn
///   square; the launcher itself bakes the circle/rounded square.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 28, this.color, this.tile = false});

  /// Side of the mark; it is square.
  final double size;

  /// A flat tint instead of the colour mark.
  final Color? color;

  /// Draw the launcher tile (splash, about, update).
  final bool tile;

  /// Width / height of the mark: square.
  static const aspect = 1.0;

  /// The mark's visual centre, as fractions of its box.
  static final visualCentre = const Offset(0.5, 0.5);

  /// How far to move a mark of side [size] so its visual centre sits on the
  /// centre of the space it is centred in (it is already centred).
  static Offset opticalShift(double size) => Offset.zero;

  static const colourAsset = 'assets/brand/lulu.png';
  static const monoAsset = 'assets/brand/lulu_mono.png';

  @override
  Widget build(BuildContext context) {
    final image = Image.asset(
      color == null ? colourAsset : monoAsset,
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      isAntiAlias: true,
    );
    return Semantics(
      label: AppInfo.wordmark,
      image: true,
      child: color == null
          ? image
          : ColorFiltered(
              colorFilter: ColorFilter.mode(color!, BlendMode.srcIn),
              child: image,
            ),
    );
  }
}


/// The mark and a wordmark on one line.
///
/// Everything follows the word's size (0.95 × [height] by default, times the app's
/// text scale):
/// - the mark is [glyphScale] × the word's size tall;
/// - its visual centre sits on the centre of the word's main band: the x-height
///   for a lowercase word, the cap height for capitals;
/// - [gapScale] × the word's size separates the mark from the word.
class BrandLockup extends StatelessWidget {
  const BrandLockup({
    super.key,
    this.height = 20,
    this.fontSize,
    this.label = AppInfo.wordmark,
    this.color,
    this.glyphColor,
  });

  /// The lockup's size; the word is set at 0.95 × this unless [fontSize] is given.
  final double height;

  /// The word's size, overriding the one derived from [height].
  final double? fontSize;

  final String label;

  /// The word's colour (default: onSurface).
  final Color? color;

  /// A flat tint for the mark instead of the colour art.
  final Color? glyphColor;

  /// Mark height / word size.
  static const glyphScale = 1.25;

  /// Gap between the mark and the word / word size.
  static const gapScale = 0.36;

  /// x-height and cap height of the system sans, in ems (Roboto: 1082 and 1456 of
  /// 2048 units).
  static const xHeight = 0.528;
  static const capHeight = 0.711;

  /// Height above the baseline of the line the mark centres on, for [label] set at
  /// [size].
  static double centreRise(String label, double size) =>
      (label.contains(RegExp('[a-z]')) ? xHeight : capHeight) * size / 2;

  /// Where the word starts, from the lockup's left edge, for a word drawn at [size]
  /// (after text scaling): mark width + gap.
  static double wordInset(double size) => size * glyphScale * BrandMark.aspect + size * gapScale;

  double get _size => fontSize ?? height * 0.95;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // The word's drawn size: the mark and the gap scale with the text.
    final drawn = MediaQuery.textScalerOf(context).scale(_size);
    final glyph = drawn * glyphScale;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        _GlyphBaseline(
          // A baseline this far below the mark's top puts its visual centre on the
          // word's x-height (or cap-height) centre when the row aligns baselines.
          baseline: glyph * BrandMark.visualCentre.dy + centreRise(label, drawn),
          child: BrandMark(size: glyph, color: glyphColor),
        ),
        SizedBox(width: drawn * gapScale),
        Text(
          label,
          style: AppType.wordmark(size: _size, color: color ?? scheme.onSurface),
        ),
      ],
    );
  }
}

/// Reports [baseline] as its child's alphabetic baseline.
class _GlyphBaseline extends SingleChildRenderObjectWidget {
  const _GlyphBaseline({required this.baseline, required super.child});

  final double baseline;

  @override
  _GlyphBaselineRender createRenderObject(BuildContext context) => _GlyphBaselineRender(baseline);

  @override
  void updateRenderObject(BuildContext context, _GlyphBaselineRender renderObject) {
    renderObject.baseline = baseline;
  }
}

class _GlyphBaselineRender extends RenderBox
    with RenderObjectWithChildMixin<RenderBox> {
  _GlyphBaselineRender(this.baseline);

  double baseline;

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    size = child.size;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) context.paintChild(child!, offset);
  }

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) => this.baseline;

  @override
  bool get sizedByParent => false;
}
