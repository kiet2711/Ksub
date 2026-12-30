import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/stt/tinyasr_model_manager.dart';
import '../../domain/stt/tinyasr_models.dart';
import '../../domain/stt/tinyasr_stt_service.dart';
import '../theme/app_theme.dart';

/// Bảng quản lý tải, kiểm tra và xóa các gói ngôn ngữ TinyASR Offline dùng chung cho mọi tab.
class TinyAsrModelManagerSheet extends StatefulWidget {
  final Color? accentColor;
  final String? highlightPackId;

  const TinyAsrModelManagerSheet({
    super.key,
    this.accentColor,
    this.highlightPackId,
  });

  static Future<void> show(
    BuildContext context, {
    Color? accentColor,
    String? highlightPackId,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TinyAsrModelManagerSheet(
        accentColor: accentColor,
        highlightPackId: highlightPackId,
      ),
    );
  }

  @override
  State<TinyAsrModelManagerSheet> createState() =>
      _TinyAsrModelManagerSheetState();
}

class _TinyAsrModelManagerSheetState extends State<TinyAsrModelManagerSheet> {
  final _manager = TinyAsrModelManager.instance;
  final _searchController = TextEditingController();

  Set<String> _installedPacks = <String>{};
  bool _vadInstalled = false;
  bool _lidInstalled = false;
  bool _vadBundled = false;
  bool _lidBundled = false;
  int _totalBytes = 0;
  TinyAsrAvailability? _availability;
  String? _statusMessage;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _manager.revision.addListener(_onManagerRevision);
    _refreshStatus();
  }

  @override
  void dispose() {
    _manager.revision.removeListener(_onManagerRevision);
    _searchController.dispose();
    super.dispose();
  }

  void _onManagerRevision() {
    if (!mounted) return;
    _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    try {
      final results = await Future.wait<dynamic>([
        _manager.getInstalledPackIds(),
        _manager.isVadInstalled(),
        _manager.isLidInstalled(),
        _manager.isVadBundled(),
        _manager.isLidBundled(),
        _manager.getTotalInstalledBytes(),
        TinyAsrSttService.instance.checkAvailability(),
      ]);
      if (!mounted) return;
      setState(() {
        _installedPacks = results[0] as Set<String>;
        _vadInstalled = results[1] as bool;
        _lidInstalled = results[2] as bool;
        _vadBundled = results[3] as bool;
        _lidBundled = results[4] as bool;
        _totalBytes = results[5] as int;
        _availability = results[6] as TinyAsrAvailability;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
    }
  }

  Future<void> _downloadPack(TinyAsrModelPack pack) async {
    HapticFeedback.lightImpact();
    setState(() => _statusMessage = null);
    try {
      await _manager.ensurePackReady(
        pack,
        onProgress: (_, msg) {
          if (mounted) setState(() => _statusMessage = msg);
        },
      );
      if (mounted) {
        setState(() => _statusMessage = 'Đã tải xong gói ${pack.displayName}.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusMessage = 'Lỗi tải ${pack.displayName}: $e');
      }
    }
  }

  Future<void> _downloadLid() async {
    HapticFeedback.lightImpact();
    setState(() => _statusMessage = 'Đang tải TinyLID...');
    try {
      await _manager.ensureVadReady();
      await _manager.ensureLidReady();
      if (mounted) {
        setState(() => _statusMessage = 'Đã tải xong TinyLID (tự nhận diện ngôn ngữ).');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusMessage = 'Lỗi tải TinyLID: $e');
      }
    }
  }

  Future<void> _deletePack(TinyAsrModelPack pack) async {
    HapticFeedback.mediumImpact();
    await _manager.deletePack(pack.id);
    if (mounted) {
      setState(() => _statusMessage = 'Đã xóa gói ${pack.displayName}.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent = widget.accentColor ?? const Color(0xFF0EA5E9);
    final readableAccent = palette.readableAccent(accent);
    final query = _searchController.text.trim().toLowerCase();

    final filteredPacks = TinyAsrCatalog.packs.where((p) {
      if (query.isEmpty) return true;
      return p.displayName.toLowerCase().contains(query) ||
          p.subtitle.toLowerCase().contains(query) ||
          p.id.toLowerCase().contains(query) ||
          p.tinyAsrLangCodes.any((c) => c.toLowerCase().contains(query));
    }).toList();

    // Đưa gói highlight (nếu có) và gói đã tải lên trước để tiện quản lý
    filteredPacks.sort((a, b) {
      final aHi = a.id == widget.highlightPackId ? 0 : 1;
      final bHi = b.id == widget.highlightPackId ? 0 : 1;
      if (aHi != bHi) return aHi.compareTo(bHi);
      final aInst = _installedPacks.contains(a.id) ? 0 : 1;
      final bInst = _installedPacks.contains(b.id) ? 0 : 1;
      if (aInst != bInst) return aInst.compareTo(bInst);
      final aFeat = a.isFeatured ? 0 : 1;
      final bFeat = b.isFeatured ? 0 : 1;
      return aFeat.compareTo(bFeat);
    });

    final bottomPad = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      padding: EdgeInsets.fromLTRB(18, 12, 18, 16 + bottomPad),
      decoration: palette.sheetDecorationFor(AppTabId.settings),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: palette.textMuted.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.memory_rounded,
                    color: readableAccent,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Model TinyASR Offline',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'Đã tải ${_installedPacks.length} gói • ${TinyAsrModelManager.formatBytes(_totalBytes)}',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_totalBytes > 0)
                  TextButton(
                    onPressed: () async {
                      await TinyAsrSttService.instance.unloadModels();
                      await _manager.deleteAllModels();
                      if (mounted) {
                        setState(() => _statusMessage = 'Đã dọn sạch bộ nhớ model TinyASR.');
                      }
                    },
                    child: const Text(
                      'Xóa hết',
                      style: TextStyle(
                        color: Colors.redAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                IconButton(
                  icon: Icon(Icons.close_rounded, color: palette.textPrimary),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),

            const SizedBox(height: 10),

            // Banner trạng thái native iOS / nền tảng
            _buildRuntimeBanner(palette, accent, readableAccent),

            if (_statusMessage != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: accent.withValues(alpha: 0.3)),
                ),
                child: Text(
                  _statusMessage!,
                  style: TextStyle(
                    color: readableAccent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],

            const SizedBox(height: 10),

            // Thành phần lõi: Silero VAD + TinyLID
            _buildCoreComponentsRow(palette, accent, readableAccent),

            const SizedBox(height: 10),

            // Ô tìm kiếm ngôn ngữ
            TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              style: TextStyle(color: palette.textPrimary, fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Tìm ngôn ngữ (Trung, Việt, Anh, Nhật, Hàn, Thái...)',
                hintStyle: TextStyle(color: palette.textMuted, fontSize: 12.5),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: palette.textMuted,
                ),
                suffixIcon: query.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.clear_rounded,
                          size: 16,
                          color: palette.textMuted,
                        ),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {});
                        },
                      )
                    : null,
                filled: true,
                fillColor: palette.surfaceAlt,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: accent, width: 1.4),
                ),
              ),
            ),

            const SizedBox(height: 10),

            Expanded(
              child: _loading
                  ? Center(child: CircularProgressIndicator(color: accent))
                  : ListView.separated(
                      physics: const BouncingScrollPhysics(),
                      itemCount: filteredPacks.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final pack = filteredPacks[i];
                        return _buildPackTile(
                          pack: pack,
                          palette: palette,
                          accent: accent,
                          readableAccent: readableAccent,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRuntimeBanner(
    AppThemePalette palette,
    Color accent,
    Color readableAccent,
  ) {
    final avail = _availability;
    final isReady = avail?.available == true;
    final color = isReady ? AppTheme.primaryEmerald : const Color(0xFFD97706);
    final text = isReady
        ? 'Engine TinyASR iOS sẵn sàng (v${avail!.version} • ${avail.perfCores} nhân hiệu năng Apple GCD).'
        : (Platform.isIOS
              ? 'Bản build iOS hiện tại chưa đính kèm libtinyasr.a (hãy build qua GitHub Actions hoặc chạy ios/KsubTinyAsr/build_ios.sh).'
              : 'TinyASR Native hiện được tối ưu cho iOS. Bạn vẫn có thể xem trước danh sách model tại đây.');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(
            isReady ? Icons.verified_rounded : Icons.info_outline_rounded,
            color: color,
            size: 17,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 11.5,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCoreComponentsRow(
    AppThemePalette palette,
    Color accent,
    Color readableAccent,
  ) {
    final lidProgress = _manager.activeDownloadProgress(
      TinyAsrCatalog.lidLocalFileName,
    );
    final lidBusy = _manager.isDownloading(TinyAsrCatalog.lidLocalFileName);

    return Row(
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: palette.surfaceAlt,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: palette.border),
            ),
            child: Row(
              children: [
                Icon(
                  _vadInstalled
                      ? Icons.check_circle_rounded
                      : Icons.graphic_eq_rounded,
                  size: 16,
                  color: _vadInstalled
                      ? AppTheme.primaryEmerald
                      : palette.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Silero VAD',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        _vadBundled
                            ? 'Tích hợp sẵn (1.9 MB)'
                            : (_vadInstalled ? 'Đã có (1.9 MB)' : 'Tự tải kèm'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: (lidBusy || _lidBundled)
                ? null
                : () async {
                    if (_lidInstalled) {
                      await _manager.deleteLid();
                    } else {
                      await _downloadLid();
                    }
                  },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: palette.surfaceAlt,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: _lidInstalled
                      ? AppTheme.primaryEmerald.withValues(alpha: 0.45)
                      : palette.border,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _lidInstalled
                        ? Icons.check_circle_rounded
                        : Icons.language_rounded,
                    size: 16,
                    color: _lidInstalled
                        ? AppTheme.primaryEmerald
                        : readableAccent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'TinyLID (Auto)',
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          lidBusy
                              ? 'Đang tải ${((lidProgress ?? 0) * 100).round()}%'
                              : (_lidBundled
                                    ? 'Tích hợp sẵn (3.8 MB)'
                                    : (_lidInstalled
                                          ? 'Đã có • Chạm để xóa'
                                          : '3.8 MB • Chạm để tải')),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.textSecondary,
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPackTile({
    required TinyAsrModelPack pack,
    required AppThemePalette palette,
    required Color accent,
    required Color readableAccent,
  }) {
    final installed = _installedPacks.contains(pack.id);
    final isHighlighted = pack.id == widget.highlightPackId;
    final downloading = _manager.isDownloading(pack.localFileName);
    final progress = _manager.activeDownloadProgress(pack.localFileName);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isHighlighted
            ? accent.withValues(alpha: 0.10)
            : palette.surfaceAlt,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: installed
              ? AppTheme.primaryEmerald.withValues(alpha: 0.45)
              : (isHighlighted ? accent : palette.border),
          width: (installed || isHighlighted) ? 1.25 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            pack.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: (installed
                                    ? AppTheme.primaryEmerald
                                    : palette.textMuted)
                                .withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            installed ? 'Đã tải' : pack.formattedSize,
                            style: TextStyle(
                              color: installed
                                  ? AppTheme.primaryEmerald
                                  : palette.textSecondary,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      pack.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (downloading)
                SizedBox(
                  width: 44,
                  child: Text(
                    '${((progress ?? 0) * 100).round()}%',
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      color: readableAccent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                )
              else if (installed)
                IconButton(
                  tooltip: 'Xóa model khỏi máy',
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    color: Colors.redAccent,
                    size: 20,
                  ),
                  onPressed: () => _deletePack(pack),
                )
              else
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    backgroundColor: accent.withValues(alpha: 0.15),
                    foregroundColor: readableAccent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 32),
                  ),
                  onPressed: () => _downloadPack(pack),
                  icon: const Icon(Icons.download_rounded, size: 15),
                  label: const Text(
                    'Tải',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
          if (downloading) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress != null && progress > 0 ? progress : null,
                minHeight: 4,
                backgroundColor: palette.border,
                valueColor: AlwaysStoppedAnimation<Color>(accent),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
