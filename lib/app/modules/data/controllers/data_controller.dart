import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:spacetime/app/config/app_fonts.dart';
import 'package:spacetime/app/l10n/l10n_loader.dart';
import 'package:spacetime/app/modules/ui/controllers/ui_controller.dart';
import 'package:spacetime/app/modules/data/services/full_backup_service.dart';
import 'package:spacetime/app/modules/gpx_kmz_upload/bindings/gpx_kmz_upload_binding.dart';
import 'package:spacetime/app/modules/gpx_kmz_upload/views/gpx_kmz_upload_view.dart';
import 'package:spacetime/app/modules/gpx_kmz_upload/services/track_import_deletion_refresh.dart';
import 'package:spacetime/app/modules/media_gps_upload/bindings/media_gps_upload_binding.dart';
import 'package:spacetime/app/modules/media_gps_upload/views/media_gps_upload_view.dart';
import 'package:spacetime/app/modules/memories/views/mini_widgets/video_thumbnail_widget.dart';
import 'package:spacetime/app/services/memory_db.dart';
import 'package:spacetime/app/utils/memory_media_image_cache.dart';
import 'package:spacetime/services/app_lock_controller.dart';

class DataController extends GetxController {
  final RxBool isBusy = false.obs;

  Future<bool?> _showThemedConfirmDialog({
    required String title,
    required String body,
    required String cancelLabel,
    required String confirmLabel,
    bool destructiveButtons = false,
  }) {
    return Get.dialog<bool>(
      Obx(() {
        final ui = Get.find<UiController>();
        final isDark = ui.darkMode.value;
        final accent =
            isDark ? ui.currentMainColor : (ui.primaryColor ?? Colors.blue);
        final confirmColor = destructiveButtons ? Colors.red : accent;
        final titleColor = isDark ? Colors.white : Colors.black87;
        final bodyColor = isDark ? Colors.white70 : Colors.black87;
        return AlertDialog(
          backgroundColor: isDark ? Colors.grey.shade800 : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            title,
            style: AppFonts.bold(18, color: titleColor),
          ),
          content: Text(
            body,
            style: AppFonts.medium(15, color: bodyColor).copyWith(height: 1.35),
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              style: TextButton.styleFrom(foregroundColor: accent),
              child: Text(
                cancelLabel,
                style: AppFonts.medium(16, color: accent),
              ),
            ),
            TextButton(
              onPressed: () => Get.back(result: true),
              style: TextButton.styleFrom(foregroundColor: confirmColor),
              child: Text(
                confirmLabel,
                style: AppFonts.medium(16, color: confirmColor),
              ),
            ),
          ],
        );
      }),
    );
  }

  Future<void> exportFullData() async {
    if (isBusy.value) return;
    isBusy.value = true;
    try {
      final res = await FullBackupService.exportFullBackup();
      if (!res.ok) {
        showTrSnackbar(
          res.messageKey,
          args: res.messageArgs,
          backgroundColor: Colors.red.shade700,
          colorText: Colors.white,
          duration: const Duration(seconds: 5),
        );
        return;
      }
      // Android Downloads vs iOS/app Documents — match where the zip actually landed.
      final snackKey = res.messageKey == 'backup_ok_export_downloads'
          ? 'backup_snackbar_saved_download_folder'
          : 'backup_snackbar_saved_documents_folder';
      showTrSnackbar(
        snackKey,
        backgroundColor: Colors.green.shade700,
        colorText: Colors.white,
        duration: const Duration(seconds: 4),
      );
    } catch (e, st) {
      debugPrint('[DataController] exportFullData: $e\n$st');
      showTrSnackbar(
        'backup_err_export_failed',
        args: [e],
        backgroundColor: Colors.red.shade700,
        colorText: Colors.white,
        duration: const Duration(seconds: 6),
      );
    } finally {
      isBusy.value = false;
    }
  }

  Future<void> importFullData() async {
    if (isBusy.value) return;
    final confirm = await _showThemedConfirmDialog(
      title: 'backup_dialog_import_title'.tr,
      body: 'backup_dialog_import_body'.tr,
      cancelLabel: 'text_cancel'.tr,
      confirmLabel: 'backup_confirm_import'.tr,
    );
    if (confirm != true) return;

    final appLock = Get.isRegistered<AppLockController>()
        ? Get.find<AppLockController>()
        : null;
    appLock?.beginExternalPickerSession();
    try {
      // Pick before showing the busy overlay so the file picker stays usable.
      final zipPath = await FullBackupService.pickBackupZipPath();
      if (zipPath == null) return;

      isBusy.value = true;
      final res = await FullBackupService.importFullBackupFromPath(zipPath);
      if (res.ok) {
        try {
          await refreshConsumersAfterDatabaseRestore();
        } catch (e, st) {
          debugPrint('[DataController] post-import refresh: $e\n$st');
        }
      }
      showTrSnackbar(
        res.messageKey,
        args: res.messageArgs,
        backgroundColor: res.ok ? Colors.green.shade700 : Colors.red.shade700,
        colorText: Colors.white,
        duration: const Duration(seconds: 5),
      );
    } catch (e, st) {
      debugPrint('[DataController] importFullData: $e\n$st');
      showTrSnackbar(
        'backup_err_import_failed',
        args: [e],
        backgroundColor: Colors.red.shade700,
        colorText: Colors.white,
        duration: const Duration(seconds: 6),
      );
    } finally {
      appLock?.endExternalPickerSession();
      isBusy.value = false;
    }
  }

  void openKmzGpxUpload() {
    Get.to(
      () => const GpxKmzUploadView(),
      binding: GpxKmzUploadBinding(),
    );
  }

  void openMediaGpsUpload() {
    Get.to(
      () => const MediaGpsUploadView(),
      binding: MediaGpsUploadBinding(),
    );
  }

  Future<void> eraseAllMemories() async {
    if (isBusy.value) return;
    final confirm = await _showThemedConfirmDialog(
      title: 'backup_dialog_erase_title'.tr,
      body: 'backup_dialog_erase_body'.tr,
      cancelLabel: 'text_cancel'.tr,
      confirmLabel: 'backup_confirm_erase'.tr,
      destructiveButtons: true,
    );
    if (confirm != true) return;

    isBusy.value = true;
    try {
      // Release file handles before deleting media (open thumbs/images can block).
      MemoryMediaImageProviderCache.instance.clear();
      await VideoThumbnailWidget.clearCachedThumbnails();
      imageCache.clear();
      imageCache.clearLiveImages();

      await DatabaseHelper.instance.clearAllMemories();
      await refreshConsumersAfterEraseAll();

      showTrSnackbar(
        'backup_snackbar_erase_success',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.green.shade700,
        colorText: Colors.white,
      );
    } catch (e) {
      showTrSnackbar(
        'backup_snackbar_erase_failed',
        args: [e],
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red.shade700,
        colorText: Colors.white,
      );
    } finally {
      isBusy.value = false;
    }
  }
}
