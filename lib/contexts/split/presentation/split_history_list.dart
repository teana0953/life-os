import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/widgets/ledge_card.dart';
import '../domain/split_history.dart';
import 'split_history_controller.dart';

class SplitHistoryList extends StatelessWidget {
  const SplitHistoryList({
    super.key,
    required this.controller,
    required this.header,
    required this.rowBuilder,
    required this.padding,
    this.physics,
  });

  final SplitHistoryController controller;
  final List<Widget> header;
  final Widget Function(SplitHistoryEntry) rowBuilder;
  final EdgeInsets padding;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context) {
    final entries = controller.history;
    final decoration = LedgeCard.decoration(context);
    return CustomScrollView(
      physics: physics,
      slivers: [
        SliverPadding(
          padding: padding,
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverList.list(children: header),
              if (entries.isNotEmpty)
                DecoratedSliver(
                  decoration: decoration,
                  sliver: SliverPadding(
                    padding: decoration.padding.add(const EdgeInsets.symmetric(vertical: 4)),
                    sliver: SliverList.builder(
                      itemCount: entries.length,
                      itemBuilder: (_, index) => rowBuilder(entries[index]),
                    ),
                  ),
                ),
              if (controller.hasMore)
                SliverLayoutBuilder(
                  builder: (_, constraints) => SliverToBoxAdapter(
                    child: constraints.remainingCacheExtent > 0 ? _HistoryFooter(controller: controller) : null,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HistoryFooter extends StatelessWidget {
  final SplitHistoryController controller;

  const _HistoryFooter({required this.controller});

  @override
  Widget build(BuildContext context) {
    if (controller.paging == HistoryPaging.failed) {
      final loc = AppLocalizations.of(context)!;
      return Column(
        children: [
          Text(loc.splitActivityLoadMoreFailed),
          OutlinedButton(onPressed: controller.loadMore, child: Text(loc.retry)),
        ],
      );
    }
    if (controller.paging == HistoryPaging.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && controller.paging == HistoryPaging.idle) {
          controller.loadMore();
        }
      });
    }
    return const Center(child: CircularProgressIndicator());
  }
}
