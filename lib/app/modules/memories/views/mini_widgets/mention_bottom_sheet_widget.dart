import 'dart:convert';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spacetime/app/config/app_colors.dart';
import 'package:spacetime/app/modules/ui/controllers/ui_controller.dart';
import 'package:spacetime/app/services/hashtag_group_service.dart';
import 'package:spacetime/app/services/contact_group_service.dart';
import 'package:spacetime/app/services/memory_db.dart';
import 'package:spacetime/app/models/hashtag_group_model.dart';
import 'package:spacetime/app/models/contact_group_model.dart';
import 'package:spacetime/app/modules/add_memories/controllers/add_memories_controller.dart';
import 'package:spacetime/app/modules/memories/helpers/tagmention_helper.dart';
import 'package:spacetime/app/shared/widgets/searchable_hashtag_widget.dart';
import 'package:spacetime/app/shared/widgets/searchable_contact_widget.dart';
import 'package:spacetime/app/widgets/right_nav_trailing_icon.dart';

import '../../controllers/memory_controller.dart';
import 'package:spacetime/app/l10n/l10n_loader.dart';

class TagMentionBottomSheet extends StatefulWidget {
  final Function(String) onItemSelected;
  final bool isTagMode;
  final String initialKeyword;
  final ValueNotifier<String> searchNotifier;
  final VoidCallback? onEditingComplete;
  final VoidCallback? onSeeListTapped;
  final VoidCallback? onSeeListCancelled;
  final List<String>? excludedItems;
  final bool isEditingExisting;

  const TagMentionBottomSheet({
    super.key,
    required this.onItemSelected,
    required this.initialKeyword,
    required this.searchNotifier,
    this.isTagMode = true,
    this.onEditingComplete,
    this.onSeeListTapped,
    this.onSeeListCancelled,
    this.excludedItems,
    this.isEditingExisting = false,
  });

  @override
  State<TagMentionBottomSheet> createState() => _TagMentionBottomSheetState();
}

class _TagMentionBottomSheetState extends State<TagMentionBottomSheet> {
  final TextEditingController editController = TextEditingController();
  final TextEditingController searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  late TagMentionController controller;
  bool _isUpdatingFromNotifier = false; // Flag to prevent circular updates

  bool _dismissingFromEmptyDelete = false;

  /// iOS soft keyboard does not emit KeyEvents when deleting in an already-empty
  /// field. Keep a zero-width space so the next backspace produces a text change
  /// we can observe and use to dismiss (Android KeyEvent path still works too).
  static const String _emptySentinel = '\u200B';

  String _visibleSearch(String raw) => raw.replaceAll(_emptySentinel, '');

  bool get _searchIsEmpty =>
      _visibleSearch(searchController.text).isEmpty &&
      _visibleSearch(widget.searchNotifier.value).isEmpty;

  void _dismissFromEmptyDelete() {
    if (_dismissingFromEmptyDelete) return;
    _dismissingFromEmptyDelete = true;
    widget.onEditingComplete?.call();
  }

  void _plantEmptySentinel() {
    if (_dismissingFromEmptyDelete) return;
    _isUpdatingFromNotifier = true;
    searchController.value = const TextEditingValue(
      text: _emptySentinel,
      selection: TextSelection.collapsed(offset: 1),
    );
    _isUpdatingFromNotifier = false;
  }

  void _onSearchFieldChanged(String value) {
    if (_isUpdatingFromNotifier) return;

    final visible = _visibleSearch(value);

    // Sentinel was the only char and user deleted it (iOS empty backspace).
    if (visible.isEmpty && !value.contains(_emptySentinel)) {
      _dismissFromEmptyDelete();
      return;
    }

    widget.searchNotifier.value = visible;
    controller.filterItems(visible);

    if (visible.isEmpty) {
      // Re-plant so the next iOS backspace is observable again.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _dismissingFromEmptyDelete) return;
        if (_visibleSearch(searchController.text).isEmpty) {
          _plantEmptySentinel();
        }
      });
    }
  }

  /// Soft/hardware delete with empty search → remove `@`/`#` and dismiss popup.
  KeyEventResult _onSearchKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey != LogicalKeyboardKey.backspace &&
        event.logicalKey != LogicalKeyboardKey.delete) {
      return KeyEventResult.ignored;
    }
    if (!_searchIsEmpty) return KeyEventResult.ignored;
    if (!_searchFocusNode.hasFocus) return KeyEventResult.ignored;
    _dismissFromEmptyDelete();
    return KeyEventResult.handled;
  }

  bool _onHardwareKey(KeyEvent event) {
    if (!_searchFocusNode.hasFocus) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.backspace &&
        event.logicalKey != LogicalKeyboardKey.delete) {
      return false;
    }
    if (!_searchIsEmpty) return false;
    _dismissFromEmptyDelete();
    return true;
  }

  /// Custom text input formatter that denies spaces and shows a popup
  TextInputFormatter _createNoSpaceFormatter() {
    return TextInputFormatter.withFunction((oldValue, newValue) {
      // Check if the new value contains a space that wasn't in the old value
      if (newValue.text.contains(' ')) {
        // Show popup message
        showTrSnackbar('snackbar_spaces_not_allowed',
          args: [widget.isTagMode ? 'Hashtags' : 'Mentions'],
          backgroundColor: Colors.orange,
          colorText: Colors.white,
          duration: const Duration(seconds: 2),
          snackPosition: SnackPosition.TOP,
          margin: const EdgeInsets.all(16),
        );
        // Return the old value (reject the change)
        return oldValue;
      }
      // Accept the change
      return newValue;
    });
  }

  @override
  void initState() {
    super.initState();

    debugPrint('[TagMentionBottomSheet] initState - initialKeyword: "${widget.initialKeyword}"');

    controller = Get.put(TagMentionController(
      isTagMode: widget.isTagMode,
      excludedItems: widget.excludedItems,
      initialKeyword: widget.initialKeyword,
      isEditingExisting: widget.isEditingExisting,
    ));

    // Set initial search text (sentinel when empty so iOS can delete-to-dismiss).
    final initial = widget.initialKeyword;
    if (initial.isEmpty) {
      searchController.value = const TextEditingValue(
        text: _emptySentinel,
        selection: TextSelection.collapsed(offset: 1),
      );
    } else {
      searchController.text = initial;
    }

    // Load saved items - this will automatically filter by initialKeyword if provided
    controller.loadSavedItems();

    // Add listener to searchNotifier to update when search changes
    widget.searchNotifier.addListener(_onSearchChanged);
    _searchFocusNode.onKeyEvent = _onSearchKeyEvent;
    // Android soft-IME backspace on empty field often bypasses Focus.onKeyEvent.
    HardwareKeyboard.instance.addHandler(_onHardwareKey);

    // Listen to editing state changes
    ever(controller.isEditing, (isEditing) {
      if (isEditing) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          editController.text = controller.editingItem.value;
          // Position cursor at the end of the text
          editController.selection = TextSelection.fromPosition(
            TextPosition(offset: editController.text.length),
          );
        });
      }
    });
  }

  void _onSearchChanged() {
    final searchText = _visibleSearch(widget.searchNotifier.value);
    controller.filterItems(searchText);

    // Update search controller if needed
    if (_visibleSearch(searchController.text) != searchText) {
      _isUpdatingFromNotifier = true;
      if (searchText.isEmpty) {
        searchController.value = const TextEditingValue(
          text: _emptySentinel,
          selection: TextSelection.collapsed(offset: 1),
        );
      } else {
        searchController.text = searchText;
      }
      _isUpdatingFromNotifier = false;
    }
  }

  /// Helper function to check if an item is already added (excluded)
  /// Returns true if the item is in the excluded items list
  bool isItemAlreadyAdded(String itemName) {
    if (widget.excludedItems == null || widget.excludedItems!.isEmpty) {
      return false;
    }

    return widget.excludedItems!.any(
      (excluded) => excluded.toLowerCase() == itemName.toLowerCase()
    );
  }

  void _showAddGroupPopup(BuildContext context, String searchText) {
    showDialog(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return _AddGroupPopupDialog(
          isTagMode: widget.isTagMode,
          initialName: searchText,
          onItemSelected: widget.onItemSelected,
          onComplete: _onPopupCompleted,
          onCancel: _onPopupCancelled,
        );
      },
    );
  }

  void _showEditGroupPopup(BuildContext context, Map<String, dynamic> item) {
    showDialog(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return _AddGroupPopupDialog(
          isTagMode: widget.isTagMode,
          initialName: item['name'],
          onItemSelected: widget.onItemSelected,
          onComplete: _onPopupCompleted,
          onCancel: _onPopupCancelled,
          editItemId: item['id'],
          editParentId: item['parentId']?.toString(),
        );
      },
    );
  }

  void _onPopupCompleted() {
    // This will be called when the add/edit popup is completed successfully
    // Just close the popup without clearing text (text was already inserted by onItemSelected)
    // Don't call widget.onEditingComplete here as it would clear the inserted text
  }

  void _onPopupCancelled() {
    // This will be called when the add/edit popup is cancelled
    // The parent widget (MemoryDescriptionField) will handle clearing the incomplete text
    widget.onEditingComplete?.call();
  }

  /// Called when keyboard done button is pressed
  Future<void> _onKeyboardDonePressed() async {

        final prefixChar = widget.isTagMode ? '#' : '@';

    debugPrint('[TagMentionBottomSheet] Keyboard done button pressed');
   final trimmedSearchText = controller.searchQuery.value.trim();

                    debugPrint('[TickButton] searchText: "$trimmedSearchText"');
                    debugPrint('[TickButton] filteredItems count: ${controller.filteredItems.length}');

                    // Check if there's an exact match in the filtered items
                    final exactMatchItem = controller.filteredItems.firstWhereOrNull(
                      (item) => item['name'].toString().toLowerCase() == trimmedSearchText.toLowerCase()
                    );

                    debugPrint('[TickButton] exactMatchItem: ${exactMatchItem?['name']}');

                    final hasExactMatch = exactMatchItem != null && trimmedSearchText.isNotEmpty;

                    debugPrint('[TickButton] hasExactMatch: $hasExactMatch');

                    if (hasExactMatch) {
                        await _saveItemToRecents(exactMatchItem);

                            // Call the same function as list item click
                            widget.onItemSelected(
                              '${prefixChar}${exactMatchItem['name']}',
                            );
                    }

                   }

  void _navigateToGroupsScreen(String groupName) {
    // Close the current popup first
    widget.onEditingComplete?.call();

    // Navigate to the appropriate groups screen
    if (widget.isTagMode) {
      Get.toNamed('/hashtag-groups', arguments: {'newGroupName': groupName});
    } else {
      Get.toNamed('/contact-groups', arguments: {'newGroupName': groupName});
    }
  }

  /// Save hashtag or contact to recents with parent group information
  Future<void> _saveItemToRecents(Map<String, dynamic> item) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      if (widget.isTagMode) {
        // Save hashtag with parent information
        final recentHashtagsJson = prefs.getStringList('recent_individual_hashtags_filter') ?? [];

        // Create hashtag data with parent information
        final hashtagData = {
          'name': item['name'],
          'parentId': item['parentId'],
          'parentName': item['parentName'] ?? '',
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        };

        // Remove if already exists
        recentHashtagsJson.removeWhere((jsonItem) {
          try {
            final data = json.decode(jsonItem);
            return data['name'] == item['name'];
          } catch (e) {
            return false;
          }
        });

        // Add to beginning
        recentHashtagsJson.insert(0, json.encode(hashtagData));

        // Keep only last 10 items
        if (recentHashtagsJson.length > 10) {
          recentHashtagsJson.removeRange(10, recentHashtagsJson.length);
        }

        await prefs.setStringList('recent_individual_hashtags_filter', recentHashtagsJson);
        debugPrint('[TagMentionBottomSheet] Saved hashtag "${item['name']}" with parent "${item['parentName']}" to recents');
      } else {
        // Save contact with parent information
        final recentContactsJson = prefs.getStringList('recent_individual_contacts_filter') ?? [];

        // Create contact data with parent information
        final contactData = {
          'name': item['name'],
          'parentId': item['parentId'],
          'parentName': item['parentName'] ?? '',
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        };

        // Remove if already exists
        recentContactsJson.removeWhere((jsonItem) {
          try {
            final data = json.decode(jsonItem);
            return data['name'] == item['name'];
          } catch (e) {
            return false;
          }
        });

        // Add to beginning
        recentContactsJson.insert(0, json.encode(contactData));

        // Keep only last 10 items
        if (recentContactsJson.length > 10) {
          recentContactsJson.removeRange(10, recentContactsJson.length);
        }

        await prefs.setStringList('recent_individual_contacts_filter', recentContactsJson);
        debugPrint('[TagMentionBottomSheet] Saved contact "${item['name']}" with parent "${item['parentName']}" to recents');
      }
    } catch (e) {
      debugPrint('[TagMentionBottomSheet] Error saving item to recents: $e');
    }
  }

  @override
  void dispose() {
    widget.searchNotifier.removeListener(_onSearchChanged);
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _searchFocusNode.onKeyEvent = null;
    _searchFocusNode.dispose();
    editController.dispose();
    searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final uiController = Get.find<UiController>();
    final prefixChar = widget.isTagMode ? '#' : '@';

    return Obx(
      () => Container(
        height: MediaQuery.of(context).size.height * 0.35,
        decoration: BoxDecoration(
          color: uiController.darkMode.value ? Colors.black : Colors.white,
          // borderRadius: const BorderRadius.all(Radius.circular(12)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.1),
              blurRadius: 10,
              offset: const Offset(0, -2),
            ),
          ],
        ),
        child: Column(
          children: [
            // Header
            Container(
              height: 40,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color:

                       
                            (uiController.darkMode.value
                                ? Colors.black
                                :  (widget.isTagMode
                                                          ? AppColors.green.withValues(alpha: 0.05)
                                                          : AppColors.blue).withValues(alpha: 0.05)),
                border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Row(
                children: [
                  Text(
                    widget.isTagMode ? '#' : '@',
                    style: GoogleFonts.kumbhSans(
                      color:
                          (
                                  uiController.darkMode.value)
                              ? Colors.white
                              : Colors.black,
                      fontSize: 16,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: ValueListenableBuilder<String>(
                      valueListenable: widget.searchNotifier,
                      builder: (context, searchText, child) {
                        return TextField(
                          controller: searchController,
                          focusNode: _searchFocusNode,
                          autofocus: true,
                          textInputAction: TextInputAction.done,
                          inputFormatters: [
                            _createNoSpaceFormatter(),
                          ],
                          onChanged: _onSearchFieldChanged,
                          onSubmitted: (value) {
                            // Called when keyboard done button is pressed
                            _onKeyboardDonePressed();
                          },
                          style: GoogleFonts.kumbhSans(
                            color: uiController.darkMode.value
                                ? Colors.white
                                : Colors.black,
                            fontSize: 16,
                            fontWeight: FontWeight.w400,
                          ),
                          decoration: InputDecoration(
                            hintText: 'hinttext_search'.tr,
                            hintStyle: GoogleFonts.kumbhSans(
                              color: uiController.darkMode.value
                                  ? Colors.grey
                                  : Colors.black.withValues(alpha: 0.5),
                              fontSize: 16,
                              fontWeight: FontWeight.w400,
                            ),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                        );
                      },
                    ),
                  ),
                    GestureDetector(
                    onTap: () {
                      widget.onEditingComplete?.call();
                    },
                   child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Image.asset(
                            'assets/images/ic_cross.png',
                            width: 24,
                            height: 24,
                            color: Colors.red,
                          ),
                        ),
                  ),

                
                  // Tick button (shown when there's an exact match)
                  Obx(() {
                    // Access controller.searchQuery to make Obx react to search changes
                    final trimmedSearchText = controller.searchQuery.value.trim();

                    debugPrint('[TickButton] searchText: "$trimmedSearchText"');
                    debugPrint('[TickButton] filteredItems count: ${controller.filteredItems.length}');

                    // Check if there's an exact match in the filtered items
                    final exactMatchItem = controller.filteredItems.firstWhereOrNull(
                      (item) => item['name'].toString().toLowerCase() == trimmedSearchText.toLowerCase()
                    );

                    debugPrint('[TickButton] exactMatchItem: ${exactMatchItem?['name']}');

                    final hasExactMatch = exactMatchItem != null && trimmedSearchText.isNotEmpty;

                    debugPrint('[TickButton] hasExactMatch: $hasExactMatch');

                    if (!hasExactMatch) {
                      return const SizedBox.shrink();
                    }

                    return Row(
                      children: [
                        const SizedBox(width: 5),
                        GestureDetector(
                          onTap: () async {
                            // Save to recents with parent information
                            await _saveItemToRecents(exactMatchItem);

                            // Call the same function as list item click
                            widget.onItemSelected(
                              '$prefixChar${exactMatchItem['name']}',
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Image.asset(
                              'assets/images/ic_tick.png',
                              width: 24,
                              height: 24,
                              color: AppColors.green,
                            ),
                          ),
                        ),
                      ],
                    );
                  }),
                  // Close button
                
                ],
              ),
            ),

            Obx(
              () =>
                  controller.isEditing.value
                      ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Column(
                          children: [
                            TextField(
                              controller: editController,
                              autofocus: true,
                              inputFormatters: [
                                FilteringTextInputFormatter.deny(RegExp(r'\s')), // Deny all whitespace
                              ],
                              style: GoogleFonts.kumbhSans(
                                color: uiController.darkMode.value ? Colors.white : Colors.black,
                                fontSize: 16,
                              ),
                              onChanged:
                                  (val) => controller.editingItem.value = val,
                            ),
                            const SizedBox(height: 16),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                TextButton(
                                  onPressed: () {
                                    controller.cancelEditing();
                                    widget.onEditingComplete?.call();
                                  },
                                  child: Text(
                                    'text_cancel_8'.tr,
                                    style: GoogleFonts.kumbhSans(),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ElevatedButton(
                                  onPressed: () {
                                    controller.saveEditedItem(
                                      controller.editingItem.value,
                                    );
                                    // Remove the callback to keep popup open and show updated list
                                    // widget.onEditingComplete?.call();
                                  },
                                  style: ElevatedButton.styleFrom(
                                    // backgroundColor:
                                    //     Colors.blue, // Button background color
                                    backgroundColor:
                                        uiController.darkMode.value
                                            ? uiController.mainColor.value ==
                                                    'blue'
                                                ? Colors.black
                                                : uiController.primaryColorDark
                                            : uiController.mainColor.value ==
                                                'blue'
                                            ? AppColors.blue
                                            : uiController.secondaryColor,
                                    foregroundColor: Colors.white, // Text color
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 15,
                                      vertical: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                  ),
                                  child: Text(
                                    'text_save'.tr,
                                    style: GoogleFonts.kumbhSans(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      )
                      : Expanded(
                        child: ValueListenableBuilder<String>(
                          valueListenable: widget.searchNotifier,
                          builder: (context, searchText, child) {
                            final trimmedSearchText = searchText.trim();

                            // Check if there's an exact match in the filtered items
                            final hasExactMatch = controller.filteredItems
                                .any((item) => item['name'].toString().toLowerCase() == trimmedSearchText.toLowerCase());

                            // Check if the search text is already added (in excluded items)
                            final isSearchTextAlreadyAdded = isItemAlreadyAdded(trimmedSearchText);

                            // Show "add" button only if there's no exact match AND the item is not already added
                            final shouldShowAddButton = trimmedSearchText.isNotEmpty &&
                                                        !hasExactMatch &&
                                                        !isSearchTextAlreadyAdded;

                            return Obx(() {
                              return controller.filteredItems.isEmpty &&
                                      trimmedSearchText.isEmpty
                                  ? Center(
                                    child: Text(
                                      trKey('text_no_widget_istagmode', [
                                        widget.isTagMode
                                            ? 'l10n_lc_hashtag'.tr
                                            : 'l10n_lc_contact'.tr,
                                      ]),
                                      style: GoogleFonts.kumbhSans(
                                        color: Colors.grey.shade600,
                                        fontSize: 16,
                                      ),
                                    ),
                                  )
                                  : ListView.separated(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 2,
                                    ),
                                    itemCount:
                                        (shouldShowAddButton ? 1 : 0) +
                                        controller.filteredItems.length,
                                    separatorBuilder:
                                        (context, index) =>
                                            const Divider(height: 0.1),
                                    itemBuilder: (context, index) {
                                      // Handle "add new item" case
                                      if (shouldShowAddButton && index == 0) {
                                        return Container(
                                          height: 40,
                                          margin: const EdgeInsets.symmetric(
                                            vertical: 2,
                                          ),
                                          child: InkWell(
                                            onTap: () {
                                              _showAddGroupPopup(context, trimmedSearchText);
                                            },
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    // vertical: 12,
                                                  ),
                                              child: Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment
                                                        .spaceBetween,
                                                children: [
                                                  Text(
                                                    '$prefixChar$trimmedSearchText',
                                                    style: GoogleFonts.kumbhSans(
                                                      color:
                                                          uiController
                                                                  .darkMode
                                                                  .value
                                                              ? Colors.white
                                                              : Colors.black,
                                                      fontWeight:
                                                          FontWeight.w400,
                                                      fontSize: 16,
                                                    ),
                                                  ),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 12,
                                                      vertical: 6,
                                                    ),
                                              
                                                    child: Text(
                                                      'text_add'.tr,
                                                      style: GoogleFonts.kumbhSans(
                                                        color:
                                                            widget.isTagMode
                                                                ? Colors.green
                                                                : Colors.blue,
                                                        fontSize: 14,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        );
                                      }

                                      // Handle existing items
                                      final itemIndex = shouldShowAddButton ? index - 1 : index;
                                      final item = controller.filteredItems[itemIndex];

                                      // Skip main groups (they're just for organization)
                                      if (item['type'] == 'main_group') {
                                        return const SizedBox.shrink();
                                      }

                                      return Container(
                                        height: 40,
                                        margin: const EdgeInsets.symmetric(
                                          vertical: 2,
                                        ),
                                        child: InkWell(
                                          onTap: () async {
                                            // Save to recents with parent information
                                            await _saveItemToRecents(item);

                                            widget.onItemSelected(
                                              '$prefixChar${item['name']}',
                                            );
                                          },
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 8,
                                            ),
                                            child: Row(
                                              children: [
                                                // Left side: Item name with prefix
                                                Expanded(
                                                  flex: 2,
                                                  child: Text(
                                                    '$prefixChar${item['name']}',
                                                    style: GoogleFonts.kumbhSans(
                                                      color:
                                                          widget.isTagMode
                                                              ? AppColors.green
                                                              : AppColors.blue,
                                                      fontSize: 16,
                                                      fontWeight: item['type'] == 'main_group'
                                                          ? FontWeight.w600
                                                          : FontWeight.w500,
                                                    ),
                                                  ),
                                                ),
                                                // Right side: Parent group name (only for subcategories)
                                                if (item['type'] == 'subgroup' &&
                                                    item['parentName'] != null &&
                                                    item['parentName'].toString().isNotEmpty)
                                                  Expanded(
                                                    flex: 1,
                                                    child: Text(
                                                      item['parentName'].toString(),
                                                      textAlign: TextAlign.end,
                                                      style: GoogleFonts.kumbhSans(
                                                        color: Colors.grey.shade600,
                                                        fontSize: 14,
                                                        fontWeight: FontWeight.w400,
                                                      ),
                                                    ),
                                                  ),
                                                // For main groups, show a small indicator
                                                if (item['type'] == 'main_group')
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: (widget.isTagMode
                                                          ? AppColors.green
                                                          : AppColors.blue).withValues(alpha: 0.1),
                                                      borderRadius: BorderRadius.circular(8),
                                                    ),
                                                    child: Text(
                                                      'text_group'.tr,
                                                      style: GoogleFonts.kumbhSans(
                                                        color: widget.isTagMode
                                                            ? AppColors.green
                                                            : AppColors.blue,
                                                        fontSize: 12,
                                                        fontWeight: FontWeight.w500,
                                                      ),
                                                    ),
                                                  ),
                                                // Green tick icon for already selected items
                                               
                                                // Edit icon
                                                const SizedBox(width: 8),
                                                GestureDetector(
                                                  onTap: () {
                                                    _showEditGroupPopup(context, item);
                                                  },
                                                  child: Image.asset(
                                                    'assets/images/edit_pencil_1.png',
                                                    width: 18,
                                                    height: 18,
                                                    color: uiController.darkMode.value
                                                        ? Colors.white.withValues(alpha: 0.7)
                                                        : Colors.grey[600],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  );
                            });
                          },
                        ),
                      ),
            ),

            // See List button at bottom
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: Colors.grey.shade300, width: 1),
                ),
              ),
              child: GestureDetector(
                onTap: () async {
                  // Close the current popup WITHOUT removing text
                  widget.onSeeListTapped?.call();

                  // Navigate to the appropriate groups screen
                  final result = widget.isTagMode
                      ? await Get.toNamed('/hashtag-groups')
                      : await Get.toNamed('/contact-groups');

                  if (result != null) {
                    final prefixChar = widget.isTagMode ? '#' : '@';
                    String itemName = '';

                    if (widget.isTagMode && result is HashtagGroup) {
                      itemName = result.name;
                    } else if (!widget.isTagMode && result is ContactGroup) {
                      itemName = result.name;
                    }

                    if (itemName.isNotEmpty) {
                      widget.onItemSelected('$prefixChar$itemName');
                    }
                  } else {
                    widget.onSeeListCancelled?.call();
                  }
                },
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      'text_see_list'.tr,
                      style: GoogleFonts.kumbhSans(
                        color: widget.isTagMode ? AppColors.green : AppColors.blue,
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 8),
                    RightNavTrailingIcon(
                      size: 16,
                      color:
                          widget.isTagMode ? AppColors.green : AppColors.blue,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddGroupPopupDialog extends StatefulWidget {
  final bool isTagMode;
  final String initialName;
  final Function(String) onItemSelected;
  final VoidCallback? onComplete;
  final VoidCallback? onCancel;
  final int? editItemId;
  final String? editParentId;

  const _AddGroupPopupDialog({
    required this.isTagMode,
    required this.initialName,
    required this.onItemSelected,
    this.onComplete,
    this.onCancel,
    this.editItemId,
    this.editParentId,
  });

  @override
  State<_AddGroupPopupDialog> createState() => _AddGroupPopupDialogState();
}

class _AddGroupPopupDialogState extends State<_AddGroupPopupDialog> {
  final TextEditingController _nameController = TextEditingController();
  String? _selectedCategoryId;
  List<Map<String, dynamic>> _categories = [];
  bool _isLoading = true;
  bool _showNewCategoryInput = false;
  final TextEditingController _newCategoryController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _nameController.text = widget.initialName;
    _selectedCategoryId = widget.editParentId;
    _loadCategories();
  }



  Future<void> _loadCategories() async {
    try {
      if (widget.isTagMode) {
        final hashtagGroupService = HashtagGroupService();
        final mainGroups = await hashtagGroupService.getMainGroups();
        _categories = mainGroups.map((group) => {
          'id': group.id.toString(),
          'name': group.name,
        }).toList();
      } else {
        final contactGroupService = ContactGroupService();
        final mainGroups = await contactGroupService.getMainGroups();
        _categories = mainGroups.map((group) => {
          'id': group.id.toString(),
          'name': group.name,
        }).toList();
      }
    } catch (e) {
      debugPrint('Error loading categories: $e');
      _categories = [];
    }

    setState(() {
      _isLoading = false;
    });
  }

  Future<void> _addSubcategory() async {
    // Validation: Check if subcategory name is provided
    if (_nameController.text.trim().isEmpty) {
      if (true) {
        showOverlaySnackText(
          widget.isTagMode
              ? 'l10n_please_enter_name_h'.tr
              : 'l10n_please_enter_name_m'.tr,
          duration: const Duration(seconds: 2),
          backgroundColor: Colors.red,
          colorText: Colors.white,
        );
      }
      return;
    }

    // If editing, update the name and parent category
    if (widget.editItemId != null) {
      // Validation: Check if category is selected when editing
      if (_selectedCategoryId == null) {
        if (true) {
          showOverlaySnackText(
            widget.isTagMode
                ? 'l10n_please_select_group_h'.tr
                : 'l10n_please_select_group_c'.tr,
            duration: const Duration(seconds: 2),
            backgroundColor: Colors.red,
            colorText: Colors.white,
          );
        }
        return;
      }

      if (_selectedCategoryId == 'add_new_category' && _newCategoryController.text.trim().isEmpty) {
        if (true) {
          showOverlaySnackText(
            widget.isTagMode
                ? 'l10n_enter_new_group_name_h'.tr
                : 'l10n_enter_new_group_name_c'.tr,
            duration: const Duration(seconds: 2),
            backgroundColor: Colors.red,
            colorText: Colors.white,
          );
        }
        return;
      }

      try {
        final newName = _nameController.text.trim();
        final oldName = widget.initialName; // Store old name for memory updates
        int parentId;

        // Handle creating new category if "Add New Category" was selected
        if (_selectedCategoryId == 'add_new_category') {
          final newCategoryName = _newCategoryController.text.trim();

          if (widget.isTagMode) {
            final hashtagGroupService = HashtagGroupService();
            final newGroup = await hashtagGroupService.addCustomGroup(newCategoryName);
            if (newGroup == null) {
              throw Exception('Failed to create new hashtag group');
            } else if (newGroup.id == -1) {
              // Duplicate hashtag group name
              if (true) {
                showTrSnackbar('snackbar_duplicate_hashtag_3',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
              }
              return;
            } else if (newGroup.id == -3) {
              // Main group name conflicts with existing subgroup
              if (true) {
                showTrSnackbar('snackbar_name_conflict_10',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
              }
              return;
            }
            parentId = newGroup.id!;
          } else {
            final contactGroupService = ContactGroupService();
            final newGroup = await contactGroupService.addCustomGroup(newCategoryName);
            if (newGroup == null) {
              throw Exception('Failed to create new contact group');
            } else if (newGroup.id == -1) {
              // Duplicate contact group name
              if (true) {
                showTrSnackbar('snackbar_duplicate_contact_3',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
              }
              return;
            } else if (newGroup.id == -3) {
              // Main group name conflicts with existing subgroup
              if (true) {
                showTrSnackbar('snackbar_name_conflict_15',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
              }
              return;
            }
            parentId = newGroup.id!;
          }
        } else {
          parentId = int.parse(_selectedCategoryId!);
        }

        // Update the item with new name and parent category
        if (widget.isTagMode) {
          final hashtagGroupService = HashtagGroupService();
          // First update the group name (this will check for duplicates)
          await hashtagGroupService.updateGroup(widget.editItemId!, newName);

          // Then update the parent category
          final databaseHelper = DatabaseHelper.instance;
          await databaseHelper.updateHashtagGroup(widget.editItemId!, {
            'hashtag_group_parent_id': parentId,
            'hashtag_group_updated_at': DateTime.now().toIso8601String(),
          });

          // Update in recents if it exists (including parent information)
          await SearchableHashtagWidget.updateHashtagGroupInRecents(
            widget.editItemId!,
            newName,
            newParentId: parentId,
          );
        } else {
          final contactGroupService = ContactGroupService();
          // First update the group name (this will check for duplicates)
          await contactGroupService.updateGroup(widget.editItemId!, newName);

          // Then update the parent category
          final databaseHelper = DatabaseHelper.instance;
          await databaseHelper.updateContactGroup(widget.editItemId!, {
            'contact_group_parent_id': parentId,
            'contact_group_updated_at': DateTime.now().toIso8601String(),
          });

          // Update in recents if it exists (including parent information)
          await SearchableContactWidget.updateContactGroupInRecents(
            widget.editItemId!,
            newName,
            newParentId: parentId,
          );
        }

        // Call the onItemSelected callback with the updated item
        final prefixChar = widget.isTagMode ? '#' : '@';
        widget.onItemSelected('$prefixChar$newName');

        // Close the dialog
        if (true) {
          Navigator.of(context).pop();
        }
        widget.onComplete?.call();
        return;
      } catch (e) {
        debugPrint('Error updating item: $e');
        if (e.toString().contains('DUPLICATE_HASHTAG_NAME')) {
          if (true) {
            showTrSnackbar(
              widget.editParentId == null
                  ? 'snackbar_duplicate_hashtag_3'
                  : 'snackbar_duplicate_hashtag_5',
              duration: const Duration(seconds: 2),
              backgroundColor: Colors.orange,
              colorText: Colors.white,
            );
          }
        } else if (e.toString().contains('MAIN_GROUP_CONFLICTS_WITH_SUBGROUP')) {
          if (true) {
            showTrSnackbar('snackbar_name_conflict_11',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
          }
        } else if (e.toString().contains('SUBGROUP_CONFLICTS_WITH_PARENT')) {
          if (true) {
            showTrSnackbar('snackbar_name_conflict',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
          }
        } else if (e.toString().contains('DUPLICATE_CONTACT_NAME')) {
          if (true) {
            showTrSnackbar(
              widget.editParentId == null
                  ? 'snackbar_duplicate_contact_3'
                  : 'snackbar_duplicate_contact',
              duration: const Duration(seconds: 2),
              backgroundColor: Colors.orange,
              colorText: Colors.white,
            );
          }
        } else {
          if (true) {
            showOverlaySnackText(
              trKey('dialog_content_failed_to_update_widget_istagmode', [
                widget.isTagMode
                    ? 'l10n_lc_hashtag'.tr
                    : 'l10n_lc_contact'.tr,
              ]),
              duration: const Duration(seconds: 2),
              backgroundColor: Colors.red,
              colorText: Colors.white,
            );
          }
        }
        return;
      }
    }

    // Validation: Check if category is selected or new category name is provided
    if (_selectedCategoryId == null) {
      if (true) {
        showOverlaySnackText(
          widget.isTagMode
              ? 'l10n_please_select_or_add_h'.tr
              : 'l10n_please_select_or_add_c'.tr,
          duration: const Duration(seconds: 2),
          backgroundColor: Colors.red,
          colorText: Colors.white,
        );
      }
      return;
    }

    if (_selectedCategoryId == 'add_new_category' && _newCategoryController.text.trim().isEmpty) {
      if (true) {
        showOverlaySnackText(
          widget.isTagMode
              ? 'l10n_enter_new_group_name_h'.tr
              : 'l10n_enter_new_group_name_c'.tr,
          duration: const Duration(seconds: 2),
          backgroundColor: Colors.red,
          colorText: Colors.white,
        );
      }
      return;
    }

    try {
      final subcategoryName = _nameController.text.trim();
      int parentId;

      // Handle creating new category if "Add New Category" was selected
      if (_selectedCategoryId == 'add_new_category') {
        final newCategoryName = _newCategoryController.text.trim();

        if (widget.isTagMode) {
          final hashtagGroupService = HashtagGroupService();
          // Create new main category
          final newGroup = await hashtagGroupService.addCustomGroup(newCategoryName);
          if (newGroup == null) {
            throw Exception('Failed to create new hashtag group');
          } else if (newGroup.id == -1) {
            // Duplicate hashtag group name
            if (true) {
              showTrSnackbar('snackbar_duplicate_hashtag_4',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
            }
            return;
          } else if (newGroup.id == -3) {
            // Main group name conflicts with existing subgroup
            if (true) {
              showTrSnackbar('snackbar_name_conflict_14',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
            }
            return;
          }
          parentId = newGroup.id!;
        } else {
          final contactGroupService = ContactGroupService();
          // Create new main category
          final newGroup = await contactGroupService.addCustomGroup(newCategoryName);
          if (newGroup == null) {
            throw Exception('Failed to create new contact group');
          } else if (newGroup.id == -1) {
            // Duplicate contact group name
            if (true) {
              showTrSnackbar('snackbar_duplicate_contact_4',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
            }
            return;
          } else if (newGroup.id == -3) {
            // Main group name conflicts with existing subgroup
            if (true) {
              showTrSnackbar('snackbar_name_conflict_19',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
            }
            return;
          }
          parentId = newGroup.id!;
        }
      } else {
        // Use existing category
        parentId = int.parse(_selectedCategoryId!);
      }

      // Add subcategory under the parent category
      if (widget.isTagMode) {
        final hashtagGroupService = HashtagGroupService();
        final newSubgroup = await hashtagGroupService.addCustomGroup(subcategoryName, parentId: parentId);
        if (newSubgroup == null) {
          throw Exception('Failed to add hashtag subcategory');
        } else if (newSubgroup.id == -1) {
          // Duplicate hashtag subcategory name
          if (true) {
            showTrSnackbar('snackbar_duplicate_hashtag',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
          }
          return;
        } else if (newSubgroup.id == -4) {
          // Subcategory name conflicts with parent group
          if (true) {
            showTrSnackbar('snackbar_name_conflict_12',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
          }
          return;
        }
      } else {
        final contactGroupService = ContactGroupService();
        final newSubgroup = await contactGroupService.addCustomGroup(subcategoryName, parentId: parentId);
        if (newSubgroup == null) {
          throw Exception('Failed to add contact subcategory');
        } else if (newSubgroup.id == -1) {
          // Duplicate contact subcategory name
          if (true) {
            showTrSnackbar('snackbar_duplicate_contact',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
          }
          return;
        } else if (newSubgroup.id == -4) {
          // Subcategory name conflicts with parent group
          if (true) {
            showTrSnackbar('snackbar_name_conflict_17',
                  duration: const Duration(seconds: 2),
                  backgroundColor: Colors.orange,
                  colorText: Colors.white,
                );
          }
          return;
        }
      }

      // Call the onItemSelected callback with the new item
      final prefixChar = widget.isTagMode ? '#' : '@';
      widget.onItemSelected('$prefixChar$subcategoryName');

      // Close the dialog
      if (true) {
        Navigator.of(context).pop();
      }
      widget.onComplete?.call();

    } catch (e) {
      debugPrint('Error adding subcategory: $e');
      // Show error message
      if (true) {
        showOverlaySnackText(
          widget.isTagMode
              ? (_selectedCategoryId == 'add_new_category'
                  ? 'l10n_fail_add_h_full'.tr
                  : 'l10n_fail_add_h'.tr)
              : (_selectedCategoryId == 'add_new_category'
                  ? 'l10n_fail_add_c_full'.tr
                  : 'l10n_fail_add_c'.tr),
          duration: const Duration(seconds: 2),
          backgroundColor: Colors.red,
          colorText: Colors.white,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final uiController = Get.find<UiController>();
    final lang = uiController.selectedLanguage.value;
    final prefixChar = widget.isTagMode ? '#' : '@';

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 10),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: uiController.darkMode.value ? Colors.grey[900] : Colors.white,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header with close and check buttons
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Close button
                GestureDetector(
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onCancel?.call();
                  },
                  child: Image.asset(
                    'assets/images/ic_cross.png',
                    width: 28,
                    height: 28,
                    color: Colors.red,
                  ),
                ),
                // Title
                Text(
                  widget.editItemId != null
                      ? '$prefixChar ${widget.isTagMode ? 'l10n_title_edit_h'.tr : 'l10n_title_edit_m'.tr}'
                      : '$prefixChar ${widget.isTagMode ? 'l10n_title_new_h'.tr : 'l10n_title_new_m'.tr}',
                  style: GoogleFonts.kumbhSans(
                    color: uiController.darkMode.value ? Colors.white : Colors.black,
                    fontSize: 18,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                // Check button
                GestureDetector(
                  onTap: _addSubcategory,
                  child: Image.asset(
                    'assets/images/ic_tick.png',
                    width: 28,
                    height: 28,
                    color: Colors.green,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 6),

            // Category label
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 4),
                child: Text(
                  widget.isTagMode
                      ? 'l10n_group_label_h'.tr
                      : 'l10n_group_label_c'.tr,
                  style: GoogleFonts.kumbhSans(
                    fontSize: 15,
                    color: uiController.darkMode.value ? Colors.white70 : Colors.grey[700],
                  ),
                ),
              ),
            ),

            // Category dropdown
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
              decoration: BoxDecoration(
                // color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: _isLoading
                  ? Text(
                      trKey('text_loading_widget_istagmode', [
                        widget.isTagMode
                            ? 'l10n_label_hashtag'.tr
                            : 'l10n_label_contact'.tr,
                      ]),
                      style: GoogleFonts.kumbhSans(
                        color: Colors.grey.shade600,
                        fontSize: 16,
                      ),
                    )
                  : DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _selectedCategoryId,
                        hint: Text(
                          trKey('text_select_prefixchar_widget_istagmode', [
                            prefixChar,
                            widget.isTagMode
                                ? 'l10n_label_hashtag'.tr
                                : 'l10n_label_contact'.tr,
                          ]),
                          style: GoogleFonts.kumbhSans(
                            color: (uiController.darkMode.value) ?  Colors.white :  Colors.black,
                            fontSize: 16,
                          ),
                        ),
                        isExpanded: true,
                        icon: Icon(
                          Icons.keyboard_arrow_down,
                          color: Colors.grey.shade600,
                        ),
                        items: [
                          ..._categories.map((category) {
                            return DropdownMenuItem<String>(
                              value: category['id'],
                              child: Text(
                                category['name'],
                                style: GoogleFonts.kumbhSans(
                            color: (uiController.darkMode.value) ?  Colors.white :  Colors.black,
                                  fontSize: 16,
                                ),
                              ),
                            );
                          }),
                          // Add "Add New Category" option
                          DropdownMenuItem<String>(
                            value: 'add_new_category',
                            child: Text(
                              trKey('text_add_new_widget_istagmode', [
                                widget.isTagMode
                                    ? 'l10n_label_hashtag'.tr
                                    : 'l10n_label_contact'.tr,
                              ]),
                              style: GoogleFonts.kumbhSans(
                                color: widget.isTagMode ? Colors.green : Colors.blue,
                                fontSize: 16,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                        onChanged: (String? newValue) {
                          setState(() {
                            _selectedCategoryId = newValue;
                            _showNewCategoryInput = newValue == 'add_new_category';
                            if (!_showNewCategoryInput) {
                              _newCategoryController.clear();
                            }
                          });
                        },
                      ),
                    ),
            ),

            // New category input field (shown when "Add New Category" is selected)
            if (_showNewCategoryInput) ...[
              const SizedBox(height: 6),
              // New Group Name label
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 4),
                  child: Text(
                    widget.isTagMode
                        ? 'l10n_group_name_label_h'.tr
                        : 'l10n_group_name_label_c'.tr,
                    style: GoogleFonts.kumbhSans(
                      fontSize: 15,
                      color: uiController.darkMode.value ? Colors.white70 : Colors.grey[700],
                    ),
                  ),
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  // color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: TextSelectionTheme(
                  data: TextSelectionThemeData(
                    cursorColor: uiController.currentMainColor,
                    selectionColor: uiController.currentMainColor.withValues(alpha: 0.3),
                    selectionHandleColor: uiController.currentMainColor,
                  ),
                  child: TextField(
                    controller: _newCategoryController,
                    inputFormatters: [
                      FilteringTextInputFormatter.deny(RegExp(r'\s')), // Deny all whitespace
                    ],
                    decoration: InputDecoration(
                      hintText: widget.isTagMode
                          ? 'l10n_hint_new_group_h'.tr
                          : 'l10n_hint_new_group_c'.tr,
                      hintStyle: GoogleFonts.kumbhSans(
                        color: Colors.grey.shade600,
                        fontSize: 16,
                      ),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 12,
                      ),
                    ),
                    style: GoogleFonts.kumbhSans(
                            color: (uiController.darkMode.value) ?  Colors.white :  Colors.black,
                      fontSize: 16,
                    ),
                  ),
                ),
              ),
            ],

            const SizedBox(height: 6),

            // Subcategory label
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 4),
                child: Text(
                  widget.isTagMode
                      ? trForLang('l10n_item_name_label_h', lang)
                      : trForLang('l10n_item_name_label_c', lang),
                  style: GoogleFonts.kumbhSans(
                    fontSize: 15,
                    color: uiController.darkMode.value ? Colors.white70 : Colors.grey[700],
                  ),
                ),
              ),
            ),

            // Name input field
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
              decoration: BoxDecoration(
                // color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: TextSelectionTheme(
                data: TextSelectionThemeData(
                  cursorColor: uiController.currentMainColor,
                  selectionColor: uiController.currentMainColor.withValues(alpha: 0.3),
                  selectionHandleColor: uiController.currentMainColor,
                ),
                child: TextField(
                  controller: _nameController,
                  inputFormatters: [
                    FilteringTextInputFormatter.deny(RegExp(r'\s')), // Deny all whitespace
                  ],
                  style: GoogleFonts.kumbhSans(
                            color: (uiController.darkMode.value) ?  Colors.white :  Colors.black,
                    fontSize: 16,
                  ),
                  decoration: InputDecoration(
                    hintText: widget.isTagMode
                        ? trForLang('l10n_item_name_label_h', lang)
                        : trForLang('l10n_item_name_label_c', lang),
                    hintStyle: GoogleFonts.kumbhSans(
                      color: Colors.grey.shade400,
                      fontSize: 16,
                    ),
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
          ],
        ), // Column
      ), // Container
    ); // Dialog
  }

  /// Update all memories that contain the old mention with the new mention
  Future<void> _updateMemoriesWithMention(String oldMention, String newMention) async {
    try {
      debugPrint('🔄 ========================================');
      debugPrint('🔄 UPDATING MEMORIES WITH MENTION');
      debugPrint('🔄 Old mention: "$oldMention"');
      debugPrint('🔄 New mention: "$newMention"');
      debugPrint('🔄 ========================================');

      final databaseHelper = DatabaseHelper.instance;
      final allMemories = await databaseHelper.queryAllMemories();

      debugPrint('📊 Total memories in database: ${allMemories.length}');

      int updatedCount = 0;
      int checkedCount = 0;

      for (final memory in allMemories) {
        final memoryId = memory['id'] as int;
        final mentionsString = memory['mentions'] as String?;
        final descriptionText = memory['description'] as String?;  // ✅ FIXED: Read from 'description' not 'text'

        debugPrint('🔍 Checking memory #$memoryId');
        debugPrint('   mentions field: "$mentionsString"');
        debugPrint('   description: "$descriptionText"');

        if (mentionsString != null && mentionsString.isNotEmpty) {
          // Split mentions by comma
          final mentions = mentionsString.split(',').map((m) => m.trim()).toList();

          debugPrint('   📝 Parsed mentions: $mentions');
          debugPrint('   🔎 Looking for: "$oldMention"');
          debugPrint('   ❓ Contains old mention: ${mentions.contains(oldMention)}');

          // Check if this memory contains the old mention
          if (mentions.contains(oldMention)) {
            checkedCount++;

            // Replace old mention with new mention in the mentions field
            final updatedMentions = mentions.map((m) => m == oldMention ? newMention : m).toList();

            // Also replace in the description text
            String updatedDescription = descriptionText ?? '';
            if (updatedDescription.isNotEmpty) {
              // Replace @oldMention with @newMention in the description text
              // Use word boundary to avoid partial replacements
              updatedDescription = updatedDescription.replaceAll('@$oldMention', '@$newMention');
            }

            debugPrint('   🔄 Updating mentions from: $mentions');
            debugPrint('   🔄 Updating mentions to: $updatedMentions');
            debugPrint('   🔄 Old description: "$descriptionText"');
            debugPrint('   🔄 New description: "$updatedDescription"');

            // Update the memory with both mentions field AND description text
            await databaseHelper.updateMemory({
              'id': memoryId,
              'mentions': updatedMentions.join(','),
              'description': updatedDescription,  // ✅ FIXED: Use 'description' not 'text'
            });

            updatedCount++;
            debugPrint('   ✅ Updated memory #$memoryId');
          }
        }
      }

      debugPrint('🔄 ========================================');
      debugPrint('✅ SUMMARY:');
      debugPrint('   Total memories checked: ${allMemories.length}');
      debugPrint('   Memories with mentions: $checkedCount');
      debugPrint('   Memories updated: $updatedCount');
      debugPrint('🔄 ========================================');

      // Update recently selected mentions
      await _updateRecentMentions(oldMention, newMention);

      // Refresh the memories list in AddMemoriesController
      try {
        final addMemoriesController = Get.find<AddMemoriesController>();
        addMemoriesController.onAgainInit();
        debugPrint('✅ Refreshed AddMemoriesController');
      } catch (e) {
        debugPrint('⚠️ Could not refresh AddMemoriesController: $e');
      }
    } catch (e) {
      debugPrint('❌ Error updating memories with mention: $e');
      rethrow;
    }
  }

  /// Update all memories that contain the old tag with the new tag
  Future<void> _updateMemoriesWithTag(String oldTag, String newTag) async {
    try {
      debugPrint('🔄 ========================================');
      debugPrint('🔄 UPDATING MEMORIES WITH TAG');
      debugPrint('🔄 Old tag: "$oldTag"');
      debugPrint('🔄 New tag: "$newTag"');
      debugPrint('🔄 ========================================');

      final databaseHelper = DatabaseHelper.instance;
      final allMemories = await databaseHelper.queryAllMemories();

      debugPrint('📊 Total memories in database: ${allMemories.length}');

      int updatedCount = 0;
      int checkedCount = 0;

      for (final memory in allMemories) {
        final memoryId = memory['id'] as int;
        final tagsString = memory['tags'] as String?;
        final descriptionText = memory['description'] as String?;  // ✅ FIXED: Read from 'description' not 'text'

        debugPrint('🔍 Checking memory #$memoryId');
        debugPrint('   tags field: "$tagsString"');
        debugPrint('   description: "$descriptionText"');

        if (tagsString != null && tagsString.isNotEmpty) {
          // Split tags by comma
          final tags = tagsString.split(',').map((t) => t.trim()).toList();

          debugPrint('   📝 Parsed tags: $tags');
          debugPrint('   🔎 Looking for: "$oldTag"');
          debugPrint('   ❓ Contains old tag: ${tags.contains(oldTag)}');

          // Check if this memory contains the old tag
          if (tags.contains(oldTag)) {
            checkedCount++;

            // Replace old tag with new tag in the tags field
            final updatedTags = tags.map((t) => t == oldTag ? newTag : t).toList();

            // Also replace in the description text
            String updatedDescription = descriptionText ?? '';
            if (updatedDescription.isNotEmpty) {
              // Replace #oldTag with #newTag in the description text
              // Use word boundary to avoid partial replacements
              updatedDescription = updatedDescription.replaceAll('#$oldTag', '#$newTag');
            }

            debugPrint('   🔄 Updating tags from: $tags');
            debugPrint('   🔄 Updating tags to: $updatedTags');
            debugPrint('   🔄 Old description: "$descriptionText"');
            debugPrint('   🔄 New description: "$updatedDescription"');

            // Update the memory with both tags field AND description text
            await databaseHelper.updateMemory({
              'id': memoryId,
              'tags': updatedTags.join(','),
              'description': updatedDescription,  // ✅ FIXED: Use 'description' not 'text'
            });

            updatedCount++;
            debugPrint('✅ Updated memory #$memoryId');
          }
        }
      }

      debugPrint('🔄 ========================================');
      debugPrint('✅ SUMMARY:');
      debugPrint('   Total memories checked: ${allMemories.length}');
      debugPrint('   Memories with tags: $checkedCount');
      debugPrint('   Memories updated: $updatedCount');
      debugPrint('🔄 ========================================');

      // Update recently selected tags
      await _updateRecentTags(oldTag, newTag);

      // Refresh the memories list in AddMemoriesController
      try {
        final addMemoriesController = Get.find<AddMemoriesController>();
        addMemoriesController.onAgainInit();
        debugPrint('✅ Refreshed AddMemoriesController');
      } catch (e) {
        debugPrint('⚠️ Could not refresh AddMemoriesController: $e');
      }
    } catch (e) {
      debugPrint('❌ Error updating memories with tag: $e');
      rethrow;
    }
  }

  /// Update recently selected mentions in SharedPreferences
  Future<void> _updateRecentMentions(String oldMention, String newMention) async {
    try {
      await TagMentionStorage.editMention(oldMention, newMention);
      debugPrint('✅ Updated recent mentions');
    } catch (e) {
      debugPrint('⚠️ Error updating recent mentions: $e');
    }
  }

  /// Update recently selected tags in SharedPreferences
  Future<void> _updateRecentTags(String oldTag, String newTag) async {
    try {
      await TagMentionStorage.editTag(oldTag, newTag);
      debugPrint('✅ Updated recent tags');
    } catch (e) {
      debugPrint('⚠️ Error updating recent tags: $e');
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _newCategoryController.dispose();
    super.dispose();
  }
}
