import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../player/super_resolution.dart';
import '../theme/app_colors.dart';
import 'player_sheet_header.dart';

/// 超分辨率底部弹窗内容；容器与标题样式由 `_showPlayerSheet` 统一提供。
/// 切换模式提交并关闭；非关闭模式切档位提交并关闭；关闭模式切档位只提交不关闭；
/// 点击已选中项不响应。
class SuperResolutionSheet extends StatefulWidget {
  const SuperResolutionSheet({
    super.key,
    required this.initialMode,
    required this.initialTier,
    required this.onChanged,
    this.modeListenable,
    this.tierListenable,
  });

  final SuperResolutionMode initialMode;
  final SuperResolutionTier initialTier;
  final void Function(SuperResolutionMode mode, SuperResolutionTier tier)
  onChanged;

  /// 外部回退（如 ArtCNN 编译失败）时同步弹窗选中态。
  final ValueListenable<String>? modeListenable;
  final ValueListenable<String>? tierListenable;

  @override
  State<SuperResolutionSheet> createState() => _SuperResolutionSheetState();
}

class _SuperResolutionSheetState extends State<SuperResolutionSheet> {
  late SuperResolutionMode _mode = widget.initialMode;
  late SuperResolutionTier _tier = widget.initialTier;

  @override
  void initState() {
    super.initState();
    widget.modeListenable?.addListener(_onExternalModeChanged);
    widget.tierListenable?.addListener(_onExternalTierChanged);
  }

  void _onExternalModeChanged() {
    final SuperResolutionMode mode = SuperResolutionMode.fromStorage(
      widget.modeListenable?.value,
    );
    if (mode != _mode) {
      setState(() => _mode = mode);
    }
  }

  void _onExternalTierChanged() {
    final SuperResolutionTier tier = SuperResolutionTier.fromStorage(
      widget.tierListenable?.value,
    );
    if (tier != _tier) {
      setState(() => _tier = tier);
    }
  }

  @override
  void dispose() {
    widget.modeListenable?.removeListener(_onExternalModeChanged);
    widget.tierListenable?.removeListener(_onExternalTierChanged);
    super.dispose();
  }

  List<SuperResolutionMode> _availableModes() => <SuperResolutionMode>[
    SuperResolutionMode.off,
    for (final SuperResolutionMode mode in SuperResolutionMode.values)
      if (mode != SuperResolutionMode.off &&
          superResolutionModeSupportedForPlatform(defaultTargetPlatform, mode))
        mode,
  ];

  void _pickMode(SuperResolutionMode mode) {
    if (mode == _mode) return;
    setState(() => _mode = mode);
    widget.onChanged(_mode, _tier);
    Navigator.of(context).pop();
  }

  void _pickTier(SuperResolutionTier tier) {
    if (tier == _tier) return;
    setState(() => _tier = tier);
    widget.onChanged(_mode, _tier);
    if (_mode != SuperResolutionMode.off) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final double maxHeight = MediaQuery.sizeOf(context).height * 0.62;
    final List<SuperResolutionMode> modes = _availableModes();
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        // heightFactor 必须为 1：默认 null 会把弹窗撑满 maxHeight 并把内容
        // 垂直居中，造成顶部和底部大片空白。
        child: Align(
          alignment: Alignment.topCenter,
          widthFactor: 1,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const PlayerSheetHeader(title: '超分辨率', subtitle: '选择后应用'),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                  child: Row(
                    children: <Widget>[
                      Text(
                        '档位',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.white.withValues(alpha: 0.86),
                        ),
                      ),
                      const SizedBox(width: 12),
                      _TierSwitch(value: _tier, onChanged: _pickTier),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '图形性能不足时可能卡顿',
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.4,
                            color: Colors.white.withValues(alpha: 0.58),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: GridView.builder(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                    shrinkWrap: true,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          mainAxisExtent: 56,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                    itemCount: modes.length,
                    itemBuilder: (BuildContext context, int index) {
                      final SuperResolutionMode mode = modes[index];
                      final bool selected = mode == _mode;
                      return Semantics(
                        button: true,
                        selected: selected,
                        label: '${mode.label}，${mode.cardSubtitle}',
                        child: Material(
                          key: ValueKey<String>('sr-mode-${mode.storageValue}'),
                          color: selected
                              ? AppTokens.immersiveAccent
                              : Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(8),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _pickMode(mode),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: <Widget>[
                                Text(
                                  mode.label,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.2,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    color: selected
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.88),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  mode.cardSubtitle,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    height: 1.2,
                                    color: selected
                                        ? Colors.white.withValues(alpha: 0.88)
                                        : Colors.white.withValues(alpha: 0.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 2, 18, 16),
                  child: Text(
                    _mode.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: Colors.white.withValues(alpha: 0.58),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TierSwitch extends StatelessWidget {
  const _TierSwitch({required this.value, required this.onChanged});

  final SuperResolutionTier value;
  final ValueChanged<SuperResolutionTier> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('sr-tier-frame'),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final SuperResolutionTier tier in SuperResolutionTier.values)
            Material(
              key: ValueKey<String>('sr-tier-${tier.storageValue}'),
              color: tier == value
                  ? AppTokens.immersiveAccent
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => onChanged(tier),
                child: SizedBox(
                  width: 54,
                  height: 28,
                  child: Center(
                    child: Text(
                      tier.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: tier == value
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: tier == value
                            ? Colors.white
                            : Colors.white.withValues(alpha: 0.78),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
