import 'package:community_package/community_package.dart';
import 'package:flutter/material.dart';

/// Puts a blue dot on the top-right corner of [child] (the settings icon)
/// while the user's own community feedback has news: comments from someone
/// else or a status change.
class CommunityUnreadDot extends StatelessWidget {
  const CommunityUnreadDot({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: CommunityPackage.hasUnread,
      builder: (context, unread, child) => Stack(
        clipBehavior: Clip.none,
        children: [
          child!,
          if (unread)
            const Positioned(
              top: -5.5,
              right: -5.5,
              child: IgnorePointer(
                child: SizedBox.square(
                  dimension: 11,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color(0xFF0088FF),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      child: child,
    );
  }
}
