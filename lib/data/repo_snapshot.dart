import '../core/version.dart';
import 'db.dart';
import 'repo.dart';

/// 生成给云端 / Muse 读取的只读快照。
///
/// 约定：金额一律用「分」；时间是 UTC 毫秒 + ISO 字符串；同时给出手机本地
/// 日期 / 月份，方便按本地自然日做统计。字段只增不改，旧字段含义不变。
extension RepoSnapshot on Repo {
  Future<Map<String, Object?>> buildSyncSnapshot() async {
    final DateTime now = DateTime.now();
    final DateTime nowUtc = now.toUtc();

    final List<Map<String, Object?>> accountRows = await db.query(
      'accounts',
      orderBy: 'sort ASC, id ASC',
    );
    final List<Map<String, Object?>> categoryRows = await db.query(
      'categories',
      orderBy: 'kind ASC, sort ASC, id ASC',
    );
    final List<Map<String, Object?>> txnRows = await db.query(
      'txns',
      where: 'deleted_at IS NULL',
      orderBy: 'occurred_at ASC, id ASC',
    );
    final List<Map<String, Object?>> budgetRows = await db.query(
      'budgets',
      orderBy: 'id ASC',
    );
    final List<Map<String, Object?>> recurringRows = await db.query(
      'recurring_rules',
      orderBy: 'id ASC',
    );
    final List<Map<String, Object?>> wishRows = await db.query(
      'wishes',
      orderBy: 'sort ASC, id ASC',
    );
    final List<Map<String, Object?>> typeRows = await db.query(
      'account_types',
      orderBy: 'sort ASC, id ASC',
    );

    final Map<int, String> accountNames = <int, String>{};
    for (final Map<String, Object?> r in accountRows) {
      accountNames[(r['id']! as num).toInt()] = (r['name'] as String?) ?? '';
    }

    final Map<int, Map<String, Object?>> catById =
        <int, Map<String, Object?>>{};
    for (final Map<String, Object?> r in categoryRows) {
      catById[(r['id']! as num).toInt()] = r;
    }

    String catPath(int? id) {
      if (id == null) return '';
      final Map<String, Object?>? c = catById[id];
      if (c == null) return '';
      final int? parentId = (c['parent_id'] as num?)?.toInt();
      final String name = (c['name'] as String?) ?? '';
      if (parentId == null) return name;
      final String p = (catById[parentId]?['name'] as String?) ?? '';
      return p.isEmpty ? name : '$p · $name';
    }

    String catName(int? id) {
      if (id == null) return '';
      return (catById[id]?['name'] as String?) ?? '';
    }

    int? topCatId(int? id) {
      if (id == null) return null;
      final Map<String, Object?>? c = catById[id];
      if (c == null) return id;
      return (c['parent_id'] as num?)?.toInt() ?? id;
    }

    // 账户当前余额：初始余额 + 所有未删除流水的影响。
    final Map<int, int> balanceDeltas = <int, int>{};
    for (final Map<String, Object?> r in txnRows) {
      final String kind = (r['kind'] as String?) ?? 'expense';
      final int amount = (r['amount'] as num?)?.toInt() ?? 0;
      final int fromId = (r['account_id'] as num?)?.toInt() ?? 0;
      final int? toId = (r['to_account_id'] as num?)?.toInt();
      if (kind == 'income') {
        balanceDeltas[fromId] = (balanceDeltas[fromId] ?? 0) + amount;
      } else {
        balanceDeltas[fromId] = (balanceDeltas[fromId] ?? 0) - amount;
        if (kind == 'transfer' && toId != null) {
          balanceDeltas[toId] = (balanceDeltas[toId] ?? 0) + amount;
        }
      }
    }

    String two(int v) => v.toString().padLeft(2, '0');
    String isoOf(int utcMs) =>
        DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true)
            .toIso8601String();

    final List<Map<String, Object?>> accounts = <Map<String, Object?>>[];
    for (final Map<String, Object?> r in accountRows) {
      final int id = (r['id']! as num).toInt();
      final int initial = (r['initial_balance'] as num?)?.toInt() ?? 0;
      accounts.add(<String, Object?>{
        'id': id,
        'name': (r['name'] as String?) ?? '',
        'type': (r['type'] as String?) ?? '',
        'note': r['note'],
        'initialBalanceCents': initial,
        'balanceCents': initial + (balanceDeltas[id] ?? 0),
        'isLiability': ((r['is_liability'] as num?)?.toInt() ?? 0) == 1,
        'includeInTotal': ((r['include_in_total'] as num?)?.toInt() ?? 1) == 1,
        'archived': ((r['archived'] as num?)?.toInt() ?? 0) == 1,
        'sort': (r['sort'] as num?)?.toInt() ?? 0,
        'createdAtMs': (r['created_at'] as num?)?.toInt() ?? 0,
      });
    }

    final List<Map<String, Object?>> categories = <Map<String, Object?>>[];
    for (final Map<String, Object?> r in categoryRows) {
      final int id = (r['id']! as num).toInt();
      final int? parentId = (r['parent_id'] as num?)?.toInt();
      categories.add(<String, Object?>{
        'id': id,
        'name': (r['name'] as String?) ?? '',
        'kind': (r['kind'] as String?) ?? '',
        'parentId': parentId,
        'parentName': catName(parentId),
        'path': catPath(id),
        'topCategoryId': topCatId(id),
        'topCategoryName': catName(topCatId(id)),
        'sort': (r['sort'] as num?)?.toInt() ?? 0,
        'archived': ((r['archived'] as num?)?.toInt() ?? 0) == 1,
      });
    }

    final List<Map<String, Object?>> transactions = <Map<String, Object?>>[];
    for (final Map<String, Object?> r in txnRows) {
      final int id = (r['id']! as num).toInt();
      final int occurredAtMs = (r['occurred_at'] as num?)?.toInt() ?? 0;
      final DateTime local =
          DateTime.fromMillisecondsSinceEpoch(occurredAtMs, isUtc: true)
              .toLocal();
      final int? categoryId = (r['category_id'] as num?)?.toInt();
      final int? topId = topCatId(categoryId);
      final int? accountId = (r['account_id'] as num?)?.toInt();
      final int? toAccountId = (r['to_account_id'] as num?)?.toInt();
      transactions.add(<String, Object?>{
        'id': id,
        'kind': (r['kind'] as String?) ?? 'expense',
        'amountCents': (r['amount'] as num?)?.toInt() ?? 0,
        'occurredAt': isoOf(occurredAtMs),
        'occurredAtMs': occurredAtMs,
        'localDate': '${local.year}-${two(local.month)}-${two(local.day)}',
        'localMonth': '${local.year}-${two(local.month)}',
        'localYear': local.year,
        'accountId': accountId,
        'accountName': accountNames[accountId] ?? '',
        'toAccountId': toAccountId,
        'toAccountName': accountNames[toAccountId] ?? '',
        'categoryId': categoryId,
        'categoryName': catName(categoryId),
        'categoryPath': catPath(categoryId),
        'topCategoryId': topId,
        'topCategoryName': catName(topId),
        'note': r['note'],
        'merchant': r['merchant'],
        'source': (r['source'] as String?) ?? 'manual',
        'inBudget': ((r['in_budget'] as num?)?.toInt() ?? 1) == 1,
        'mood': (r['mood'] as num?)?.toInt() ?? 0,
        'workState': r['work_state'],
        'createdAtMs': (r['created_at'] as num?)?.toInt() ?? 0,
        'updatedAtMs': (r['updated_at'] as num?)?.toInt() ?? 0,
      });
    }

    final List<Map<String, Object?>> budgets = <Map<String, Object?>>[];
    for (final Map<String, Object?> r in budgetRows) {
      final int? categoryId = (r['category_id'] as num?)?.toInt();
      budgets.add(<String, Object?>{
        'id': (r['id'] as num?)?.toInt(),
        'scope': (r['scope'] as String?) ?? 'all',
        'categoryId': categoryId,
        'categoryName': catName(categoryId),
        'amountCents': (r['amount'] as num?)?.toInt() ?? 0,
        'active': ((r['active'] as num?)?.toInt() ?? 1) == 1,
        'createdAtMs': (r['created_at'] as num?)?.toInt() ?? 0,
      });
    }

    final List<Map<String, Object?>> recurring = <Map<String, Object?>>[];
    for (final Map<String, Object?> r in recurringRows) {
      final int? categoryId = (r['category_id'] as num?)?.toInt();
      final int? fromId = (r['from_account_id'] as num?)?.toInt();
      final int? toId = (r['to_account_id'] as num?)?.toInt();
      recurring.add(<String, Object?>{
        'id': (r['id'] as num?)?.toInt(),
        'name': (r['name'] as String?) ?? '',
        'amountCents': (r['amount'] as num?)?.toInt() ?? 0,
        'dayOfMonth': (r['day_of_month'] as num?)?.toInt() ?? 1,
        'fromAccountId': fromId,
        'fromAccountName': accountNames[fromId] ?? '',
        'toAccountId': toId,
        'toAccountName': accountNames[toId] ?? '',
        'categoryId': categoryId,
        'categoryName': catName(categoryId),
        'note': r['note'],
        'active': ((r['active'] as num?)?.toInt() ?? 1) == 1,
        'lastRunAtMs': (r['last_run_at'] as num?)?.toInt(),
        'createdAtMs': (r['created_at'] as num?)?.toInt() ?? 0,
      });
    }

    final List<Map<String, Object?>> wishes = <Map<String, Object?>>[];
    for (final Map<String, Object?> r in wishRows) {
      final int? targetAtMs = (r['target_at'] as num?)?.toInt();
      wishes.add(<String, Object?>{
        'id': (r['id'] as num?)?.toInt(),
        'name': (r['name'] as String?) ?? '',
        'priceCents': (r['price'] as num?)?.toInt() ?? 0,
        'targetAtMs': targetAtMs,
        'targetAt': targetAtMs == null ? null : isoOf(targetAtMs),
        'note': r['note'],
        'bought': ((r['bought'] as num?)?.toInt() ?? 0) == 1,
        'sort': (r['sort'] as num?)?.toInt() ?? 0,
        'createdAtMs': (r['created_at'] as num?)?.toInt() ?? 0,
        'updatedAtMs': (r['updated_at'] as num?)?.toInt() ?? 0,
      });
    }

    final List<Map<String, Object?>> accountTypes = <Map<String, Object?>>[];
    for (final Map<String, Object?> r in typeRows) {
      accountTypes.add(<String, Object?>{
        'id': (r['id'] as num?)?.toInt(),
        'name': (r['name'] as String?) ?? '',
        'sort': (r['sort'] as num?)?.toInt() ?? 0,
        'archived': ((r['archived'] as num?)?.toInt() ?? 0) == 1,
      });
    }

    final String budgetType = (await getSetting('budget_type')) ?? 'month';
    final int budgetStartDay =
        int.tryParse((await getSetting('budget_start_day')) ?? '') ?? 1;

    return <String, Object?>{
      'apiVersion': 1,
      'generatedAt': nowUtc.toIso8601String(),
      'generatedAtMs': nowUtc.millisecondsSinceEpoch,
      'appVersion': kAppVersion,
      'appBuild': kAppBuild,
      'dbSchema': kDbVersion,
      'currency': 'CNY',
      'timezoneOffsetMinutes': now.timeZoneOffset.inMinutes,
      'budgetType': budgetType,
      'budgetStartDay': budgetStartDay,
      'counts': <String, int>{
        'transactions': transactions.length,
        'accounts': accounts.length,
        'categories': categories.length,
        'budgets': budgets.length,
        'wishes': wishes.length,
        'recurring': recurring.length,
      },
      'accounts': accounts,
      'accountTypes': accountTypes,
      'categories': categories,
      'transactions': transactions,
      'budgets': budgets,
      'recurring': recurring,
      'wishes': wishes,
    };
  }
}
